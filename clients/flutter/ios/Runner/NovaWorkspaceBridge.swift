import Flutter
import Foundation
import UIKit

final class NovaWorkspaceBridge {
  private let channel: FlutterMethodChannel
  private let initialization = DispatchQueue(label:"nova.workspace.initialize")
  private var spaceId: String?
  private var scopeObserver: NSObjectProtocol?
  private var jobsObserver: NSObjectProtocol?
  /// Only the app's own engine keeps jobs; the headless schedule engine never does.
  private let keepsJobs: Bool
  private var ready = false // main queue only
  private let owner = UUID().uuidString
  private var executions = Set<String>() // owned by this Flutter engine
  private func nativeID(_ id: String) -> String { owner + "-" + id }
  private var isChinese: Bool { Locale.preferredLanguages.first?.hasPrefix("zh") ?? false }
  private func tr(_ zh: String, _ en: String) -> String { isChinese ? zh : en }
  init(messenger: FlutterBinaryMessenger, keepsJobs: Bool = true) {
    self.keepsJobs = keepsJobs
    channel = FlutterMethodChannel(name:"nova/workspace/v1", binaryMessenger:messenger)
    channel.setMethodCallHandler { [weak self] call, reply in self?.handle(call, reply:reply) }
    scopeObserver = NotificationCenter.default.addObserver(forName: NovaSpaceScope.changed, object: nil, queue: .main) { [weak self] _ in
      guard let self else { return }
      self.ready = false
      self.stopWork()
    }
    if keepsJobs {
      jobsObserver = NotificationCenter.default.addObserver(forName: .NovaShellJobsChanged, object: nil, queue: .main) { [weak self] note in
        self?.channel.invokeMethod("jobs_changed", arguments: ["jobs": note.userInfo?["jobs"] ?? []])
      }
    }
  }
  deinit { close() }
  private func stopWork() {
    for id in executions { _ = NovaShellRuntime.cancelID(nativeID(id)) }
    if keepsJobs { NovaShellRuntime.stopAllJobs() }
  }
  private var closed = false
  /// The engine is going away: stop what it started and answer nothing more.
  /// The app delegate outlives its engine, so this cannot wait for deinit.
  func close() {
    guard !closed else { return }
    closed = true
    ready = false
    channel.setMethodCallHandler(nil)
    if let observer = scopeObserver { NotificationCenter.default.removeObserver(observer); scopeObserver = nil }
    if let observer = jobsObserver { NotificationCenter.default.removeObserver(observer); jobsObserver = nil }
    stopWork()
  }
  private func handle(_ call: FlutterMethodCall, reply: @escaping FlutterResult) {
    let args = call.arguments as? [String:Any] ?? [:]
    switch call.method {
    case "initialize":
      guard let selected = try? NovaSpaceScope.standaloneID() else { reply(FlutterError(code:"local_runtime_unavailable",message:nil,details:nil)); return }
      guard let root = args["root_path"] as? String,
        let support = FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask).first,
        NovaWorkspaceRequest.validRoot(root, support:support, spaceID:selected) else {
        reply(FlutterError(code:"invalid_workspace",message:"Expected the app support workspace.",details:nil)); return
      }
      guard let archive = Bundle.main.url(forResource:"NovaAlpine",withExtension:nil) else {
        reply(FlutterError(code:"runtime_resources_missing",message:"Bundled Alpine filesystem is missing.",details:nil)); return
      }
      initialization.async {
        do {
          try NovaShellRuntime.prepareArchive(archive.path, root:support.appendingPathComponent("spaces").appendingPathComponent(selected).appendingPathComponent("nova-linux-v1").path, workspace:root)
          DispatchQueue.main.async {
            guard (try? NovaSpaceScope.standaloneID()) == selected else { reply(FlutterError(code:"workspace_scope_changed",message:nil,details:nil)); return }
            self.spaceId = selected; self.ready = true; reply(["ready":true,"platform":"ios"])
          }
        } catch { DispatchQueue.main.async {
          let restart = error.localizedDescription == "space_runtime_restart_required"
          reply(FlutterError(code:restart ? "space_runtime_restart_required" : "runtime_initialization_failed",message:restart ? self.tr("切换空间后请完全退出并重新打开 App 以使用本地终端", "Fully quit and reopen NearSide after switching Spaces to use the local terminal.") : error.localizedDescription,details:nil))
        } }
      }
    case "execute":
      guard ready, spaceId == (try? NovaSpaceScope.standaloneID()) else { reply(FlutterError(code:"runtime_not_initialized",message:"Initialize the workspace first.",details:nil)); return }
      do {
        let request = try NovaWorkspaceRequest(args)
        guard !executions.contains(request.id) else { throw NovaWorkspaceRequest.Invalid() }
        let id = nativeID(request.id)
        executions.insert(request.id)
        var background = UIBackgroundTaskIdentifier.invalid
        background = UIApplication.shared.beginBackgroundTask(withName:"nova-shell") {
          _ = NovaShellRuntime.cancelID(id)
          if background != .invalid { UIApplication.shared.endBackgroundTask(background); background = .invalid }
        }
        NovaShellRuntime.executeID(id, command:request.command, cwd:request.cwd, environment:request.environment, timeout:request.timeout) { [weak self] value in
          DispatchQueue.main.async {
            self?.executions.remove(request.id)
            if background != .invalid { UIApplication.shared.endBackgroundTask(background); background = .invalid }
            reply(value)
          }
        }
      } catch { reply(FlutterError(code:"invalid_execution",message:"Invalid workspace command arguments.",details:nil)) }
    case "start_job":
      guard keepsJobs else { reply(FlutterError(code:"keep_running_unavailable",message:nil,details:nil)); return }
      guard ready, spaceId == (try? NovaSpaceScope.standaloneID()) else { reply(FlutterError(code:"runtime_not_initialized",message:"Initialize the workspace first.",details:nil)); return }
      guard let request = try? NovaWorkspaceRequest(args), let port = NovaWorkspaceRequest.port(args["port"]) else {
        reply(FlutterError(code:"invalid_execution",message:"Invalid workspace command arguments.",details:nil)); return
      }
      NovaShellRuntime.startJob(withRequestID:request.id, command:request.command, cwd:request.cwd, environment:request.environment, port:port, startup:request.timeout) { value in
        DispatchQueue.main.async { reply(value) }
      }
    case "stop_job":
      // A cancelled start names its request, so it never stops a later job.
      let jobID = args["job_id"] as? String, requestID = args["request_id"] as? String
      guard keepsJobs, jobID.map(NovaWorkspaceRequest.validID) ?? true, requestID.map(NovaWorkspaceRequest.validID) ?? true else {
        reply(["stopped":false, "status":"no_matching_job"]); return
      }
      NovaShellRuntime.stopJobID(jobID, requestID:requestID) { outcome in
        DispatchQueue.main.async { reply(["stopped":outcome == "stopped", "status":outcome]) }
      }
    case "restart_job":
      guard keepsJobs else { reply(FlutterError(code:"keep_running_unavailable",message:nil,details:nil)); return }
      // Like start_job: never restart a command in a Space other than the one initialized.
      guard ready, spaceId == (try? NovaSpaceScope.standaloneID()) else { reply(FlutterError(code:"runtime_not_initialized",message:"Initialize the workspace first.",details:nil)); return }
      NovaShellRuntime.restartLastJob { value in DispatchQueue.main.async { reply(value) } }
    case "list_jobs":
      reply(["jobs": keepsJobs ? NovaShellRuntime.jobs() : []])
    case "cancel":
      guard let id = args["id"] as? String, NovaWorkspaceRequest.validID(id) else { reply(["accepted":false]); return }
      reply(["accepted":executions.contains(id) && NovaShellRuntime.cancelID(nativeID(id))])
    default: reply(FlutterMethodNotImplemented)
    }
  }
}

/// Published on the engine's registrar so Flutter tells the bridge when the
/// engine detaches; the app delegate keeps the bridge past that.
final class NovaWorkspaceDetach: NSObject, FlutterPlugin {
  static func register(with registrar: FlutterPluginRegistrar) {}
  private let detached: () -> Void
  init(_ detached: @escaping () -> Void) { self.detached = detached }
  func detachFromEngine(for registrar: FlutterPluginRegistrar) { detached() }
}
