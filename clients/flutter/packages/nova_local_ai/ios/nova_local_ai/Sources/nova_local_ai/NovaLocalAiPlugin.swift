import Flutter
import UIKit

public final class NovaLocalAiPlugin: NSObject, FlutterPlugin, FlutterStreamHandler {
    private let downloads = ModelDownloads.shared
    private let llm = LlmEngine.shared
    /// Each Flutter engine (the app's, the headless schedule engine's) registers its own instance; while its event
    /// channel has a listener, the instance is one of the process-wide download and LLM observers under this token.
    private let token = UUID().uuidString
    private var sink: FlutterEventSink?

    public static func register(with registrar: FlutterPluginRegistrar) {
        let instance = NovaLocalAiPlugin()
        registrar.addMethodCallDelegate(instance, channel: FlutterMethodChannel(name: "nova/local_ai/v1", binaryMessenger: registrar.messenger()))
        FlutterEventChannel(name: "nova/local_ai/events", binaryMessenger: registrar.messenger()).setStreamHandler(instance)
        registrar.addApplicationDelegate(instance)
    }

    deinit {
        let token = token
        let stop = { ModelDownloads.shared.observeProgress(token, nil); LlmEngine.shared.observe(token, nil) }
        if Thread.isMainThread { stop() } else { DispatchQueue.main.async(execute: stop) }
    }

    /// Entry point for the app delegate: a cold background wake arrives before any Flutter engine registers this
    /// plugin, so the download session is owned by the process. Returns false for other sessions.
    @objc public static func handleBackgroundSession(identifier: String, completionHandler: @escaping () -> Void) -> Bool {
        guard identifier == ModelDownloads.identifier else { return false }
        ModelDownloads.shared.reconnect(completionHandler)
        return true
    }

    public func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String, completionHandler: @escaping () -> Void) -> Bool {
        Self.handleBackgroundSession(identifier: identifier, completionHandler: completionHandler)
    }

    public func onListen(withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink) -> FlutterError? {
        sink = events
        downloads.observeProgress(token) { [weak self] key, received in self?.sink?(["type": "download", "key": key, "receivedBytes": received]) }
        llm.observe(token) { [weak self] event in self?.sink?(event) }
        return nil
    }
    public func onCancel(withArguments arguments: Any?) -> FlutterError? { stopObserving(); return nil }
    public func detachFromEngine(for registrar: FlutterPluginRegistrar) { stopObserving() }
    private func stopObserving() {
        sink = nil
        downloads.observeProgress(token, nil)
        llm.observe(token, nil)
    }

    public func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
        let args = call.arguments as? [String: Any] ?? [:]
        func string(_ name: String) -> String? { args[name] as? String }
        func invalid() { result(FlutterError(code: "invalid_arguments", message: "Bad arguments for \(call.method)", details: nil)) }
        switch call.method {
        case "fetch":
            guard let key = string("key"), let url = string("url"), let partPath = string("partPath"), let expected = (args["expectedBytes"] as? NSNumber)?.int64Value else { return invalid() }
            let job = DownloadJob(key: key, url: url, partPath: partPath, expectedBytes: expected, allowsExpensive: args["allowExpensive"] as? Bool ?? true)
            downloads.fetch(job) { error in result(error.map(Self.flutterError)) }
        case "networkPath":
            NetworkPath.current { result($0) }
        case "cancelFetch":
            guard let key = string("key") else { return invalid() }
            downloads.cancel(key: key) { result(nil) }
        case "receivedBytes":
            guard let partPath = string("partPath") else { return invalid() }
            result(downloads.receivedBytes(partPath))
        case "sha256":
            guard let path = string("path") else { return invalid() }
            background(result) { try ModelFiles.sha256(path) }
        case "extractTarBz2":
            guard let archive = string("archive"), let directory = string("directory"), let rules = args["rules"] as? [String] else { return invalid() }
            background(result) { try ModelFiles.extractTarBz2(archive, directory, rules) }
        case "freeDiskBytes":
            guard let path = string("path") else { return invalid() }
            result(ModelFiles.freeDiskBytes(path))
        case "physicalMemoryBytes":
            result(ModelFiles.physicalMemoryBytes())
        case "excludeFromBackup":
            guard let path = string("path") else { return invalid() }
            do { try ModelFiles.excludeFromBackup(path); result(nil) } catch { result(Self.flutterError(error)) }
        case "llm.load":
            guard let directory = string("directory"), let context = (args["contextTokens"] as? NSNumber)?.intValue, context > 0 else { return invalid() }
            llm.load(directory: directory, contextTokens: context) { error in result(error.map(Self.flutterError)) }
        case "llm.generate":
            guard let id = string("id"), let raw = args["messages"] as? [[String: Any]], let maxTokens = (args["maxTokens"] as? NSNumber)?.intValue, maxTokens > 0 else { return invalid() }
            let messages = raw.compactMap { item -> LlmTurn? in
                guard let role = item["role"] as? String, let content = item["content"] as? String else { return nil }
                let images = (item["images"] as? [FlutterStandardTypedData])?.map(\.data) ?? []
                return LlmTurn(role: role, content: content, images: images)
            }
            guard messages.count == raw.count else { return invalid() }
            result(llm.generate(id: id, owner: token, messages: messages, maxTokens: maxTokens, thinking: args["thinking"] as? Bool ?? false).map(Self.flutterError))
        case "llm.cancel":
            llm.cancel(id: string("id")) { result(nil) }
        case "llm.unload":
            llm.unload(reason: "request")
            result(nil)
        default:
            result(FlutterMethodNotImplemented)
        }
    }

    private func background(_ result: @escaping FlutterResult, _ work: @escaping () throws -> Any) {
        DispatchQueue.global(qos: .userInitiated).async {
            let value: Any
            do { value = try work() } catch { value = Self.flutterError(error) }
            DispatchQueue.main.async { result(value) }
        }
    }

    private static func flutterError(_ error: Error) -> FlutterError {
        let failure = error as? LocalAiError ?? LocalAiError("io_error", error.localizedDescription)
        return FlutterError(code: failure.code, message: failure.message, details: nil)
    }
}
