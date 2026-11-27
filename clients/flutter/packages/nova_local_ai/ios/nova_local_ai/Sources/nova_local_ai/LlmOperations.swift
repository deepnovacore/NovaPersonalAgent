import Foundation

/// What `llm.load` asked for. The context is a generation parameter, so a change of it alone reuses the weights.
struct LlmLoadRequest: Equatable { let directory: String; let contextTokens: Int }

/// Main-queue bookkeeping for `LlmEngine`, free of MLX so it can be tested: admission, which load and which generation
/// are current, and the configuration in effect. Every async completion carries the token it started with and is
/// dropped once that token is stale. Each generate id ends with exactly one terminal `llm` event (`done` or `error`),
/// sent to the plugin instance (`owner`) that started it.
final class LlmOperations {
    typealias Completion = (LocalAiError?) -> Void
    private let send: (_ owner: String, _ id: String, _ fields: [String: Any]) -> Void
    private let isForeground: () -> Bool
    init(isForeground: @escaping () -> Bool, send: @escaping (_ owner: String, _ id: String, _ fields: [String: Any]) -> Void) {
        self.isForeground = isForeground
        self.send = send
    }

    static let background = LocalAiError("background", "On-device models run only while the app is in the foreground")
    static let superseded = LocalAiError("cancelled", "A newer load of the same model replaced this one")

    /// iOS forbids GPU work in the background, so loads and generations are refused there.
    func admission() -> LocalAiError? { isForeground() ? nil : Self.background }

    // MARK: Loads

    private var load: (token: Int, request: LlmLoadRequest, waiters: [Completion])?
    private var lastToken = 0
    /// The model in memory, with the context of the most recent successful `llm.load`.
    private(set) var loaded: LlmLoadRequest?
    var isLoading: Bool { load != nil }

    enum LoadStep { case answered, start }
    /// Takes `llm.load` as far as bookkeeping can: refuses it in the background, applies a new context to the loaded
    /// model at once, or joins the running load of the same directory. On `.start` the caller releases whatever is
    /// loaded and calls `beginLoad`.
    func requestLoad(_ request: LlmLoadRequest, _ completion: @escaping Completion) -> LoadStep {
        if let error = admission() { completion(error); return .answered }
        if load == nil, loaded?.directory == request.directory { loaded = request; completion(nil); return .answered }
        guard var current = load, current.request.directory == request.directory else { return .start }
        if current.request == request { current.waiters.append(completion); load = current; return .answered }
        // Same weights, another context: the newest request is what the finished load applies, and only it succeeds.
        let superseded = current.waiters
        current.request = request
        current.waiters = [completion]
        load = current
        superseded.forEach { $0(Self.superseded) }
        return .answered
    }

    /// Starts a load; the caller must have released any previous one.
    func beginLoad(_ request: LlmLoadRequest, _ completion: @escaping Completion) -> Int {
        lastToken += 1
        load = (lastToken, request, [completion])
        loaded = nil
        return lastToken
    }

    enum LoadOutcome: Equatable { case loaded(LlmLoadRequest), failed(LocalAiError), background }
    /// Load `token` finished; nil when it was abandoned (a later load must not be answered by it). A load that
    /// completes after the app left the foreground is not kept. The caller answers the waiters.
    func finishLoad(_ token: Int, failure: LocalAiError?) -> (outcome: LoadOutcome, waiters: [Completion])? {
        guard let current = load, current.token == token else { return nil }
        load = nil
        if let failure { return (.failed(failure), current.waiters) }
        guard isForeground() else { return (.background, current.waiters) }
        loaded = current.request
        return (.loaded(current.request), current.waiters)
    }

    /// Forgets the model (unload): a running generation ends `cancelled` and the running load's waiters are returned.
    func release() -> [Completion] {
        abort()
        loaded = nil
        defer { load = nil }
        return load?.waiters ?? []
    }

    // MARK: Generations

    private struct Generation { let id: String, owner: String, serial: Int; var stop: () -> Void = {}; var cancelled = false; var acks: [() -> Void] = [] }
    private var generation: Generation?
    private var lastSerial = 0
    var isGenerating: Bool { generation != nil }

    /// Registers generation `id` for `owner`; `start` receives its serial and returns how to stop it. Refused in the
    /// background or while another generation runs, and then `start` is not called.
    func beginGeneration(id: String, owner: String, start: (Int) -> () -> Void) -> LocalAiError? {
        if let error = admission() { return error }
        guard generation == nil else { return LocalAiError("busy", "A generation is already running") }
        lastSerial += 1
        generation = Generation(id: id, owner: owner, serial: lastSerial)
        generation?.stop = start(lastSerial)
        return nil
    }

    /// Streams a chunk unless generation `serial` was cancelled or has retired.
    func deliver(_ serial: Int, _ fields: [String: Any]) {
        guard let current = generation, current.serial == serial, !current.cancelled else { return }
        send(current.owner, current.id, fields)
    }

    /// `ack` runs once the matching generation has retired and sent its terminal event; at once when none matches.
    func cancel(id: String?, ack: @escaping () -> Void) {
        guard var current = generation, id == nil || id == current.id else { return ack() }
        current.acks.append(ack)
        let stop = current.cancelled ? nil : current.stop
        current.cancelled = true
        generation = current
        stop?()
    }

    /// The task of generation `serial` finished. `onDone` runs only for a successful, uncancelled turn, before `done`.
    func retire(_ serial: Int, failure: String?, promptTokens: Int, outputTokens: Int, onDone: () -> Void) {
        guard let current = generation, current.serial == serial else { return }
        generation = nil
        if current.cancelled { send(current.owner, current.id, ["error": "cancelled"]) }
        else if let failure { send(current.owner, current.id, ["error": failure]) }
        else {
            onDone()
            send(current.owner, current.id, ["done": true, "promptTokens": promptTokens, "outputTokens": outputTokens])
        }
        current.acks.forEach { $0() }
    }

    /// Ends the running generation now (unload): one `cancelled` event; its task's late completion is then stale.
    func abort() {
        guard let current = generation else { return }
        generation = nil
        if !current.cancelled { current.stop() }
        send(current.owner, current.id, ["error": "cancelled"])
        current.acks.forEach { $0() }
    }
}
