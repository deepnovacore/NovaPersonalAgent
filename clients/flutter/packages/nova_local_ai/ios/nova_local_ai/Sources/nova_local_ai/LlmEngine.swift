import Foundation
import MLX
import MLXLMCommon
import MLXVLM
import Tokenizers
import UIKit

private struct TokenizerBridge: MLXLMCommon.Tokenizer, @unchecked Sendable {
    let upstream: any Tokenizers.Tokenizer
    func encode(text: String, addSpecialTokens: Bool) -> [Int] { upstream.encode(text: text, addSpecialTokens: addSpecialTokens) }
    func decode(tokenIds: [Int], skipSpecialTokens: Bool) -> String { upstream.decode(tokens: tokenIds, skipSpecialTokens: skipSpecialTokens) }
    func convertTokenToId(_ token: String) -> Int? { upstream.convertTokenToId(token) }
    func convertIdToToken(_ id: Int) -> String? { upstream.convertIdToToken(id) }
    var bosToken: String? { upstream.bosToken }
    var eosToken: String? { upstream.eosToken }
    var unknownToken: String? { upstream.unknownToken }
    func applyChatTemplate(messages: [[String: any Sendable]], tools: [[String: any Sendable]]?, additionalContext: [String: any Sendable]?) throws -> [Int] {
        do { return try upstream.applyChatTemplate(messages: messages, tools: tools, additionalContext: additionalContext) }
        catch Tokenizers.TokenizerError.missingChatTemplate { throw MLXLMCommon.TokenizerError.missingChatTemplate }
    }
}

private struct TokenizerDirectory: TokenizerLoader {
    func load(from directory: URL) async throws -> any MLXLMCommon.Tokenizer {
        TokenizerBridge(upstream: try await AutoTokenizer.from(modelFolder: directory))
    }
}

/// One conversation turn. [images] are encoded pictures (JPEG, PNG, HEIC…) of a user turn.
struct LlmTurn: Equatable {
    let role: String, content: String
    var images: [Data] = []
}

private extension LlmTurn {
    var pictures: [UserInput.Image] {
        images.compactMap { data in
            CIImage(data: data, options: [.applyOrientationProperty: true]).map { image in
                let (own, size) = (image.extent, PictureShape.padded(width: image.extent.width, height: image.extent.height))
                guard size.width > own.width || size.height > own.height else { return .ciImage(image) }
                let white = CIImage(color: .white).cropped(to: CGRect(origin: own.origin, size: CGSize(width: size.width, height: size.height)))
                return .ciImage(image.composited(over: white))
            }
        }
    }
}

/// How a picture is scaled before a Qwen model reads it: to at most 512 of its 32-pixel tokens, the share of the
/// context the app budgets per picture. The session's default would shrink it to 512 pixels a side, too small to read
/// a screenshot. MiniCPM-V slices pictures itself and ignores this.
private let pictureProcessing = UserInput.Processing(maxPixels: 512 * 32 * 32)

/// The model directory's `model_type`, which decides how it is loaded.
private func modelType(of directory: String) -> String? {
    struct Config: Decodable { let model_type: String }
    let data = try? Data(contentsOf: URL(fileURLWithPath: directory).appendingPathComponent("config.json"))
    return data.flatMap { try? JSONDecoder().decode(Config.self, from: $0) }?.model_type
}

/// The process's one MLX model and at most one generation at a time, shared by every Flutter engine's plugin instance
/// (the app's and the headless schedule engine's), so a second engine never loads a second model. All state is
/// confined to the main queue. Events go to the observers registered by listening plugin instances: a generation's
/// events to the instance that started it, `llm_unloaded` to all. Which load or generation is current, and whether
/// the app may use the GPU now, is decided by `operations`.
final class LlmEngine {
    static let shared = LlmEngine()
    private var observers: [String: ([String: Any]) -> Void] = [:]
    private lazy var operations = LlmOperations(isForeground: { UIApplication.shared.applicationState != .background }) { [weak self] owner, id, fields in
        self?.observers[owner]?(fields.merging(["type": "llm", "id": id]) { current, _ in current })
    }
    private var container: ModelContainer?
    /// The loaded model is MiniCPM-V, which samples as its model card says.
    private var isMiniCPM = false
    private var loading: Task<Void, Never>?
    /// The session keeps the KV cache of `transcript`; a request that extends it only encodes the new turn.
    private var session: ChatSession?
    private var transcript: [LlmTurn] = []
    private var sessionKey = ""
    private var sessionContext = 0
    /// A memory warning arrived during the running generation: its KV cache is not kept for the next turn. Reset when a
    /// generation starts and read only by the current one's completion, so a stale completion never consumes it.
    private var shedSession = false
    /// MLX's buffer cache limit while memory is plentiful; a memory warning turns the cache off until the next load.
    private static let cacheLimit = 20 * 1024 * 1024

    private init() {
        // iOS forbids GPU work in the background: leaving the foreground is the one thing that unloads. Registered
        // once, for the life of the process.
        NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            self?.unload(reason: "background")
        }
        NotificationCenter.default.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main) { [weak self] _ in
            self?.relieveMemory()
        }
    }

    /// A memory warning in the foreground. Unloading here ended the reply being written with `cancelled`, a "stopped"
    /// message nobody asked for, so the weights and any generation stay: what goes is MLX's buffer cache (off until the
    /// next load) and the KV cache retained between turns, at once when idle or once the running reply is done.
    private func relieveMemory() {
        MLX.Memory.cacheLimit = 0
        if operations.isGenerating { shedSession = true } else { session = nil; transcript = [] }
        MLX.Memory.clearCache()
    }

    /// Adds (or with nil removes) the event observer of one plugin instance.
    func observe(_ token: String, _ observer: (([String: Any]) -> Void)?) { observers[token] = observer }

    func load(directory: String, contextTokens: Int, completion: @escaping (LocalAiError?) -> Void) {
        #if targetEnvironment(simulator)
        // MLX needs a real Metal device; it aborts in the simulator.
        completion(LocalAiError("engine_unavailable", "On-device models need a physical device"))
        #else
        let request = LlmLoadRequest(directory: directory, contextTokens: contextTokens)
        guard operations.requestLoad(request, completion) == .start else {
            // A new context for the loaded model: the retained session was built for the old one.
            if let loaded = operations.loaded, loaded.contextTokens != sessionContext { session = nil; transcript = [] }
            return
        }
        release()
        let token = operations.beginLoad(request, completion)
        // The buffer cache is not counted against the app until it grows; keep it small on a phone.
        MLX.Memory.cacheLimit = Self.cacheLimit
        loading = Task { [weak self] in
            let outcome: Result<ModelContainer, Error>
            let folder = URL(fileURLWithPath: directory, isDirectory: true)
            let miniCPM = modelType(of: directory) == MiniCPMV.modelType
            do {
                // Every model reads pictures. A vision tower is read into memory with the first picture.
                if miniCPM {
                    outcome = .success(ModelContainer(context: try await MiniCPMV.load(from: folder, using: TokenizerDirectory())))
                } else {
                    outcome = .success(try await VLMModelFactory.shared.loadContainer(from: folder, using: TokenizerDirectory()))
                }
            } catch { outcome = .failure(error) }
            await MainActor.run { [weak self] in
                guard let self else { return }
                var failure: LocalAiError?
                if case .failure(let error) = outcome { failure = LocalAiError("load_failed", error.localizedDescription) }
                // A load that was released (unload, or a load of another directory) must not answer its successor.
                guard let finished = self.operations.finishLoad(token, failure: failure) else { return }
                self.loading = nil
                switch finished.outcome {
                case .loaded:
                    if case .success(let container) = outcome { self.container = container; self.isMiniCPM = miniCPM }
                    finished.waiters.forEach { $0(nil) }
                case .failed(let error):
                    finished.waiters.forEach { $0(error) }
                case .background:
                    // Finished after the app left the foreground: the weights are dropped, not kept for the GPU.
                    MLX.Memory.clearCache()
                    finished.waiters.forEach { $0(LlmOperations.background) }
                    self.broadcast(["type": "llm_unloaded", "reason": "background"])
                }
            }
        }
        #endif
    }

    func generate(id: String, owner: String, messages: [LlmTurn], maxTokens: Int, thinking: Bool) -> LocalAiError? {
        if let error = operations.admission() { return error }
        guard let container, let contextTokens = operations.loaded?.contextTokens else { return LocalAiError("not_loaded", "No local model is loaded") }
        guard let prompt = messages.last, prompt.role == "user" else { return LocalAiError("invalid_arguments", "The last message must be from the user") }
        let instructions = messages.first?.role == "system" ? messages.first?.content : nil
        let prior = Array(messages.dropLast().dropFirst(instructions == nil ? 0 : 1))
        let key = "\(thinking)|\(maxTokens)|\(contextTokens)|\(instructions ?? "")"
        return operations.beginGeneration(id: id, owner: owner) { serial in
            let active: ChatSession
            if let session = self.session, self.sessionKey == key, self.transcript == prior {
                active = session
            } else {
                var parameters = GenerateParameters()
                parameters.maxTokens = maxTokens
                parameters.maxKVSize = contextTokens
                if self.isMiniCPM {
                    // The model card's sampling.
                    parameters.temperature = 0.7
                    parameters.topP = 0.95
                    parameters.topK = 100
                    parameters.repetitionPenalty = 1.03
                }
                active = ChatSession(
                    container, instructions: instructions,
                    history: prior.map { $0.role == "assistant" ? Chat.Message.assistant($0.content) : Chat.Message.user($0.content, images: $0.pictures) },
                    generateParameters: parameters, processing: pictureProcessing, additionalContext: ["enable_thinking": thinking])
                self.sessionKey = key
            }
            // Until the turn completes the session's cache no longer matches any transcript we know.
            self.session = nil
            self.shedSession = false
            let task = Task { [weak self] in
                var reply = ""
                var failure: String?
                var counts = (prompt: 0, output: 0)
                do {
                    for try await item in active.streamDetails(to: prompt.content, images: prompt.pictures) {
                        if Task.isCancelled { break }
                        switch item {
                        case .chunk(let text):
                            reply += text
                            await MainActor.run { [weak self] in self?.operations.deliver(serial, ["text": text]) }
                        case .reasoning(let text):
                            await MainActor.run { [weak self] in self?.operations.deliver(serial, ["reasoning": text]) }
                        case .info(let info):
                            counts = (info.promptTokenCount, info.generationTokenCount)
                        default: break
                        }
                    }
                } catch { failure = "generation_failed" }
                // Cancellation is decided on the main queue by `operations`, not by this task's own flag.
                let (finalReply, finalFailure, finalCounts) = (reply, failure, counts)
                await MainActor.run { [weak self] in
                    guard let self else { return }
                    self.operations.retire(serial, failure: finalFailure, promptTokens: finalCounts.prompt, outputTokens: finalCounts.output) {
                        // Keep the cache only for the same weights and the context now in effect, and not after a
                        // memory warning.
                        guard !self.shedSession, self.container === container, self.operations.loaded?.contextTokens == contextTokens else { return }
                        self.session = active
                        self.sessionContext = contextTokens
                        self.transcript = prior + [prompt, LlmTurn(role: "assistant", content: finalReply)]
                    }
                }
            }
            return { task.cancel() }
        }
    }

    /// `ack` runs once the cancelled generation has sent its terminal event and a new one can start.
    func cancel(id: String?, ack: @escaping () -> Void) {
        operations.cancel(id: id, ack: ack)
    }

    /// Drops the weights, the session cache and MLX's buffer cache. `reason` is reported to every listener.
    func unload(reason: String) {
        let had = container != nil || operations.isLoading
        release()
        if had { broadcast(["type": "llm_unloaded", "reason": reason]) }
    }

    private func release() {
        let waiters = operations.release() // ends a running generation with `cancelled` first
        loading?.cancel()
        loading = nil
        waiters.forEach { $0(LocalAiError("cancelled", "The model was unloaded while loading")) }
        session = nil
        transcript = []
        shedSession = false
        container = nil
        MLX.Memory.clearCache()
    }

    private func broadcast(_ event: [String: Any]) { observers.values.forEach { $0(event) } }
}
