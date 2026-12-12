import EventKit
import Flutter
import Foundation
import UIKit
import UserNotifications
import os

/// Permission traces for a device run:
/// `idevicesyslog -u <udid> | grep -E 'NovaPermission|permission'`.
enum NovaPermissionLog {
  private static let log = OSLog(subsystem: Bundle.main.bundleIdentifier ?? "com.nova.novaMobile", category: "permission")
  static func info(_ message: String) { os_log("%{public}@", log: log, type: .default, message) }
  static func error(_ message: String) { os_log("%{public}@", log: log, type: .error, message) }
  @MainActor static var appState: String {
    switch UIApplication.shared.applicationState {
    case .active: return "active"
    case .inactive: return "inactive"
    default: return "background"
    }
  }
}

/// One OS permission dialog at a time. Concurrent asks for the same permission
/// share one dialog; different ones wait in order. Never asks unless NearSide is
/// on screen.
@MainActor final class NovaPermissionPrompts {
  static let shared = NovaPermissionPrompts()
  private var tail: Task<Void, Never>?
  private var pending: [String: Task<Bool, Never>] = [:]
  /// Keys whose last dialog failed in the OS call itself, so every caller that
  /// shared that dialog reports the same reason.
  private var failedKeys: Set<String> = []
  func noteFailure(_ key: String, _ failed: Bool) { if failed { failedKeys.insert(key) } else { failedKeys.remove(key) } }
  func failed(_ key: String) -> Bool { failedKeys.contains(key) }
  func prompt(_ key: String, _ body: @escaping @MainActor () async -> Bool) async -> Bool {
    if let running = pending[key] { return await running.value }
    // Registered before any wait, so a second ask for the same key joins this
    // one; the on-screen wait happens inside the task.
    guard Self.onScreenOrSettling else { return false }
    let previous = tail
    let task = Task { @MainActor () -> Bool in
      _ = await previous?.value
      // NearSide may have left the screen while the earlier dialog was up.
      guard await Self.readyToPrompt() else { return false }
      // A dialog that never answers must not hold every later one; the
      // request itself cannot be cancelled and is left to finish.
      return await Self.within(120, Task { await body() })
    }
    pending[key] = task
    tail = Task { _ = await task.value }
    let allowed = await task.value
    if pending[key] == task { pending[key] = nil }
    return allowed
  }
  func requestNotifications() async -> Bool {
    guard await Self.notificationStatus() == "not_determined" else { return false }
    return await prompt("notifications") {
      (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])) ?? false
    }
  }
  static var onScreen: Bool { UIApplication.shared.applicationState == .active }
  /// Active, or the inactive moment a just-dismissed dialog leaves behind.
  static var onScreenOrSettling: Bool { UIApplication.shared.applicationState != .background }
  /// A dismissed system dialog leaves NearSide `.inactive` until UIKit delivers
  /// didBecomeActive, which may come after the answer: wait for that
  /// notification (up to [timeout]) rather than a guess. Background never
  /// waits: nothing is asked while NearSide is not on screen.
  static func readyToPrompt(timeout: TimeInterval = 5) async -> Bool {
    let state = UIApplication.shared.applicationState
    guard state == .inactive else { return state == .active }
    let started = Date()
    NovaPermissionLog.info("waiting for the app to become active")
    let ready = await ActivationWait().run(timeout: timeout)
    NovaPermissionLog.info("wait for active ended ready=\(ready) after \(String(format: "%.2f", Date().timeIntervalSince(started)))s state=\(NovaPermissionLog.appState)")
    return ready
  }
  /// Waits for didBecomeActive. The observer is added before the last state
  /// check, so an activation in between cannot be missed. Everything here runs
  /// on the main thread (the notification queue, the main-actor timeout task
  /// and the synchronous setup), so the plain state needs no lock.
  private final class ActivationWait {
    private var done = false
    private var observer: NSObjectProtocol?
    @MainActor func run(timeout: TimeInterval) async -> Bool {
      await withCheckedContinuation { (answer: CheckedContinuation<Bool, Never>) in
        let finish: (Bool) -> Void = { [self] value in
          guard !done else { return }
          done = true
          if let observer = observer { NotificationCenter.default.removeObserver(observer) }
          answer.resume(returning: value)
        }
        observer = NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in finish(true) }
        if MainActor.assumeIsolated({ UIApplication.shared.applicationState }) == .active { finish(true); return }
        Task { @MainActor in
          try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
          finish(UIApplication.shared.applicationState == .active)
        }
      }
    }
  }
  private final class Once { var done = false }
  /// [task]'s answer, or false once [seconds] pass first.
  private static func within(_ seconds: UInt64, _ task: Task<Bool, Never>) async -> Bool {
    let once = Once()
    return await withCheckedContinuation { (answer: CheckedContinuation<Bool, Never>) in
      Task { @MainActor in
        let value = await task.value
        if !once.done { once.done = true; answer.resume(returning: value) }
      }
      Task { @MainActor in
        try? await Task.sleep(nanoseconds: seconds * 1_000_000_000)
        if !once.done { once.done = true; answer.resume(returning: false) }
      }
    }
  }
  /// Calendar and reminders share one row on the Connectors page, but each
  /// keeps its own answer so the row can say which one is off.
  static func eventStatus(_ entity: EKEntityType) -> String {
    switch EKEventStore.authorizationStatus(for: entity) {
    case .fullAccess: return "granted"
    case .notDetermined: return "not_determined"
    case .restricted: return "restricted"
    case .writeOnly: return "write_only" // add events, cannot read: not "denied"
    default: return "denied"
    }
  }
  static func statuses() async -> [String: String] {
    ["calendar": eventStatus(.event), "reminders": eventStatus(.reminder), "notifications": await notificationStatus(),
     "photos": PhotoInsight.permissionStatus(), "location": NovaWeather.shared.status,
     "music": NovaMusic.status, "alarms": NovaAlarms.shared.status]
  }
  static func notificationStatus() async -> String {
    switch await UNUserNotificationCenter.current().notificationSettings().authorizationStatus {
    case .notDetermined: return "not_determined"
    case .denied: return "denied"
    default: return "granted"
    }
  }
}

/// Main-actor single writer. User-started work shares the chat background lease.
@available(iOS 15.0, *)
@MainActor final class LocalAgentHost {
  private let channel: FlutterMethodChannel
  private let lifeChannel: FlutterMethodChannel
  private let journal: LocalTaskJournal
  private let settings: NativeModelSettings
  private let spaceId: String
  private var closed = false
  private let tools = LocalEventTools()
  private var active: String?
  private var worker: Task<Void, Never>?
  private var model: LocalNativeModel?
  private var approval: CheckedContinuation<Bool, Never>?
  private var approvalID: String?
  private var backgroundObserver: NSObjectProtocol?
  private var expiryObserver: NSObjectProtocol?
  private var cachedConfiguration: NativeModelConfiguration?
  private var isChinese: Bool { Locale.preferredLanguages.first?.hasPrefix("zh") ?? false }
  private func tr(_ zh: String, _ en: String) -> String { isChinese ? zh : en }
  init(messenger: FlutterBinaryMessenger, spaceId: String) throws {
    self.spaceId = spaceId
    settings = NativeModelSettings(spaceId: spaceId)
    let root = try NovaSpaceScope.supportDirectory(spaceId)
    var folder = root.appendingPathComponent("NativeTasks", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    var attributes = URLResourceValues(); attributes.isExcludedFromBackup = true
    try folder.setResourceValues(attributes)
    cachedConfiguration = try? settings.read()
    NovaAlarms.shared.bind(spaceId: spaceId)
    journal = try LocalTaskJournal(file: folder.appendingPathComponent("tasks-v1.json"))
    channel = FlutterMethodChannel(name: "nova/local_agent/v1", binaryMessenger: messenger)
    lifeChannel = FlutterMethodChannel(name: "nova/local_life/v1", binaryMessenger: messenger)
    channel.setMethodCallHandler { [weak self] call, reply in
      Task { @MainActor in
        // A host released by a Space switch still answers, or the Dart caller
        // (and every request queued behind it) would wait forever.
        guard let self = self else { reply(FlutterError(code: "local_runtime_unavailable", message: nil, details: nil)); return }
        do {
          let input = try JSONSerialization.jsonObject(with: Data((call.arguments as? String ?? "{}").utf8)) as? [String: Any] ?? [:]
          let result = try await self.command(call.method, input)
          reply(String(decoding: try JSONSerialization.data(withJSONObject: result), as: UTF8.self))
        } catch let error as LocalAgentError {
          reply(FlutterError(code: error.code, message: nil, details: error.detail))
        } catch {
          // Not ours: say which system error it was rather than swallow it.
          reply(FlutterError(code: "native_operation_failed", message: nil, details: NativeErrorText.describe(error)))
        }
      }
    }
    backgroundObserver = NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
      Task { @MainActor in
        guard let self = self, let id = self.active, !NovaBackgroundExecution.hasExecutionTime() else { return }
        try? self.stop(id, phase: "interrupted", summary: self.tr("NearSide 已进入后台，任务暂停；请核对结果后重新委托。", "NearSide moved to the background, so the task paused. Review the results before delegating again."), reason: "execution_interrupted")
      }
    }
    expiryObserver = NotificationCenter.default.addObserver(forName: NSNotification.Name("NovaAgentExecutionExpired"), object: nil, queue: .main) { [weak self] _ in
      Task { @MainActor in
        guard let self = self, let id = self.active else { return }
        try? self.stop(id, phase: "interrupted", summary: self.tr("iOS 已结束后台执行；已保存结果，未完成的操作不会自动重试。", "iOS ended background execution. Saved results are kept; unfinished actions will not retry automatically."), reason: "execution_interrupted")
      }
    }
  }
  deinit {
    if let observer = backgroundObserver { NotificationCenter.default.removeObserver(observer) }
    if let observer = expiryObserver { NotificationCenter.default.removeObserver(observer) }
  }
  func close() {
    closed = true
    if let id = active { try? stop(id, phase: "interrupted", summary: "Space changed; verify any dispatched action.", reason: "space_changed") }
    worker?.cancel(); model?.cancel(); cachedConfiguration = nil
    channel.setMethodCallHandler(nil)
  }
  private func command(_ method: String, _ input: [String: Any]) async throws -> Any {
    guard !closed, (try? NovaSpaceScope.standaloneID()) == spaceId else { throw LocalAgentError("local_runtime_unavailable") }
    switch method {
    case "capabilities": return ["platform": "ios", "model_runtime": true, "model_configured": try settings.read() != nil,
      "native_tools": ["nova", "calendar", "reminders"], "foreground_only": false, "background_execution": "system_managed"]
    case "apps": return [["package": "nova", "label": tr("NearSide 待办、想法与目标", "NearSide to-dos, ideas & goals")], ["package": "calendar", "label": tr("系统日历", "Calendar")], ["package": "reminders", "label": tr("系统提醒事项", "Reminders")]]
    case "permissionStatus":
      return await NovaPermissionPrompts.statuses()
    case "requestPermission":
      // Connectors → Connect. Prompts only while NearSide is on screen, and only
      // for what is still undecided (calendar asks for whichever of calendar
      // and reminders is); either way it replies with every current status.
      guard let name = input["permission"] as? String, ["calendar", "notifications", "photos", "location", "music", "alarms"].contains(name) else { throw LocalAgentError("invalid_permission") }
      NovaPermissionLog.info("requestPermission \(name) start state=\(NovaPermissionLog.appState)")
      // A request queued behind an earlier dialog may arrive while that one
      // still leaves NearSide inactive: wait for active, and say so if it never is.
      guard await NovaPermissionPrompts.readyToPrompt() else {
        NovaPermissionLog.error("requestPermission \(name) failed: foreground_required state=\(NovaPermissionLog.appState)")
        throw LocalAgentError("foreground_required")
      }
      do {
        // Calendar asks for calendar only; Reminders is asked for the first
        // time a reminders tool needs it.
        if name == "calendar" { try await tools.permission("calendar")
        } else if name == "photos" { await PhotoInsight.request()
        } else if name == "location" { await NovaWeather.shared.request()
        } else if name == "music" { await NovaMusic.request()
        } else if name == "alarms" { await NovaAlarms.shared.request()
        } else { _ = await NovaPermissionPrompts.shared.requestNotifications() }
      } catch let error as LocalAgentError where ["permission_denied", "permission_required_in_settings"].contains(error.code) {
        // The user's answer, not a failure: the statuses below carry it.
        NovaPermissionLog.info("requestPermission \(name) answered: \(error.code)")
      } catch {
        NovaPermissionLog.error("requestPermission \(name) failed: \((error as? LocalAgentError)?.code ?? "\(error)")")
        throw error
      }
      let statuses = await NovaPermissionPrompts.statuses()
      NovaPermissionLog.info("requestPermission \(name) result \(statuses)")
      return statuses
    case "query":
      guard let scope = input["scope"] as? String, ["calendar", "reminders"].contains(scope) else { throw LocalAgentError("invalid_native_scope") }
      do {
        // Only an explicit ask (the chat tools) may prompt, and only on
        // screen; context reads and background wakes never do.
        try await tools.permission(scope, requestIfNeeded: input["request_permission"] as? Bool == true)
        return try await tools.observe(scope, input: input)
      } catch {
        return ["scope": scope, "available": false, "error": (error as? LocalAgentError)?.code ?? "native_query_failed"]
      }
    case "save":
      // The calendar_save and reminders_save tools: one confirmed write
      // straight to EventKit, no sub-agent model. Same payload as Android:
      // {scope, action}. The user just confirmed on screen, so an undecided
      // Reminders permission is asked here.
      let scope = input["scope"] as? String ?? "calendar"
      if scope == "reminders" { try await tools.permission(scope) }
      return try tools.save(input["action"] as? [String: Any] ?? [:], scope: scope)
    case "weatherNow":
      // The weather_now tool: never prompts; Dart checks the connector first.
      return try await NovaWeather.shared.now(lastKnown: input["last_known"] as? Bool == true)
    case "appleMaps", "appleMusic", "appleAlarms":
      // The maps_*, music_* and alarms_* tools. Dart has checked the
      // connector is on and confirmed any write; nothing here prompts.
      let tool = input["tool"] as? String ?? "", args = input["args"] as? [String: Any] ?? [:]
      switch method {
      case "appleMaps": return try await NovaMaps.run(tool, args)
      case "appleMusic": return try await NovaMusic.run(tool, args)
      default: return try await NovaAlarms.shared.run(tool, args)
      }
    case "locationNow":
      // The location_now tool: never prompts; Dart checks the connector first.
      return try await NovaWeather.shared.here()
    case "weatherClear":
      NovaWeather.shared.clear()
      // A dictionary: the reply is serialized as a JSON object.
      return ["cleared": true]
    case "tasks": return journal.tasks
    case "modelSettings": return try settings.status()
    case "clearChatGptSettings":
      if let expected = input["space_id"] as? String, expected != spaceId { throw LocalAgentError("space_changed") }
      if let id = active { try stop(id, phase:"cancelled", summary:"ChatGPT account changed; verify any dispatched action.", reason: "cancelled") }
      try settings.clearChatGpt(); cachedConfiguration = try settings.read(); return try settings.status()
    case "clearModelSettings":
      guard input["space_id"] as? String == spaceId else { throw LocalAgentError("space_changed") }
      guard active == nil else { throw LocalAgentError("stop_task_before_changing_model") }
      try settings.clear(); cachedConfiguration = nil; return try settings.status()
    case "saveModelSettings":
      if let expected = input["space_id"] as? String, expected != spaceId { throw LocalAgentError("space_changed") }
      guard active == nil else { throw LocalAgentError("stop_task_before_changing_model") }
      try settings.save(input); cachedConfiguration = try settings.read(); return try settings.status()
    case "run": return try start(input)
    case "stop":
      let id = input["id"] as? String ?? ""
      try stop(id, phase: "cancelled", summary: tr("用户已停止；已派发的动作可能已生效，请核对结果。", "Stopped by user. Already dispatched actions may have taken effect; please verify the result."), reason: "cancelled")
      return journal.task(id) ?? [:]
    case "approve":
      guard let id = input["id"] as? String, id == active, let proposed = input["proposal_id"] as? String,
        proposed == approvalID, let continuation = approval,
        let pending = journal.task(id)?["proposal"] as? [String: Any], let expires = pending["expires"] as? Double,
        Date().timeIntervalSince1970 < expires else { return ["accepted": false] }
      approval = nil; approvalID = nil
      continuation.resume(returning: input["allow"] as? Bool == true)
      return ["accepted": true]
    case "verify":
      let id = input["id"] as? String ?? ""
      try journal.edit(id) { task in
        guard task["phase"] as? String == "verifying", task["evidence"] != nil else { throw LocalAgentError("task_not_ready_for_verification") }
        task["phase"] = "completed"; task["verified_by"] = "user"; task["verified_at"] = Date().timeIntervalSince1970 * 1000
      }
      return journal.task(id)!
    default: throw LocalAgentError("unsupported_command")
    }
  }
  private func start(_ input: [String: Any]) throws -> [String: Any] {
    if let id = input["id"] as? String, journal.task(id) != nil { return try journal.start(input) }
    guard active == nil, UIApplication.shared.applicationState != .background || NovaBackgroundExecution.hasExecutionTime() else { throw LocalAgentError("foreground_required") }
    let configuration = try cachedConfiguration ?? settings.read()
    guard let config = configuration else { throw LocalAgentError("model_settings_required") }
    let task = try journal.start(input), id = task["id"] as! String, scope = task["target_package"] as! String
    let chat = task["interaction_mode"] as? String == "chat"
    _ = NovaBackgroundExecution.beginLease("native-" + id)
    active = id; let client = LocalNativeModel(config); model = client
    worker = Task { [weak self] in
      guard let self = self else { return }
      do {
        // Chat or manual, first use asks while NearSide is on screen; never from the background.
        if scope != "nova" { try await tools.permission(scope) }
        try check(id)
        for _ in 0..<30 {
          let observation = try await observe(scope)
          try check(id)
          let decision = try await client.decide(task: journal.task(id)!, observation: observation, schema: schema(scope))
          try check(id)
          let summary = decision["summary"] as! String
          switch decision["kind"] as! String {
          case "complete":
            let evidence = try await observe(scope); try check(id)
            try journal.edit(id) { $0["evidence"] = evidence }
            if chat { try journal.edit(id) { $0["completed_by"] = "agent" } }
            try journal.end(id, phase: chat ? "completed" : "verifying", summary: summary); end(id); return
          case "wait": try stop(id, phase: "interrupted", summary: summary); return
          default:
            let action = decision["action"] as! [String: Any]
            try await validate(action, scope: scope); try check(id)
            let operation: String
            if chat {
              try check(id)
              operation = try journal.chatIntent(id, action: action, summary: summary)
            } else {
              let proposal = try journal.propose(id, action: action, summary: summary, now: Date().timeIntervalSince1970)
              let allow = await waitApproval(id, proposal: proposal)
              try check(id)
              guard allow else { try stop(id, phase: "interrupted", summary: self.tr("操作未获批准。请调整任务后重新委托。", "Action was not approved. Adjust the task and delegate again."), reason: "denied"); return }
              try await validate(action, scope: scope); try check(id)
              operation = try journal.consume(id, proposal: proposal, now: Date().timeIntervalSince1970)
            }
            // No suspension between final authority check and EventKit dispatch.
            let result: [String: Any]
            if scope == "nova" {
              result = try await life("mutate", ["input": action["input"]!, "operation_id": operation])
            } else { result = try tools.execute(action, scope: scope) }
            try journal.receipt(id, operation: operation, result: result)
            NovaBackgroundExecution.progressLease("native-" + id, units: Int64((journal.task(id)?["operations"] as? [Any])?.count ?? 0), phase: "device_run_task")
            try check(id)
          }
        }
        try stop(id, phase: "interrupted", summary: self.tr("已暂停：这次的步骤用完了。你可以查看进展，再决定下一步。", "Paused: step limit reached for this run. Review progress before continuing."), reason: "step_limit")
      } catch {
        if active == id {
          let code = (error as? LocalAgentError)?.code ?? "native_or_model_failed"
          let reason = [
            "task_stopped": tr("任务已停止", "Task stopped"),
            "cancelled": tr("任务已取消", "Task cancelled"),
            "foreground_required": tr("需要回到 NearSide 才能继续", "Return to NearSide to continue"),
            "permission_denied": tr("你未允许访问，操作没有执行", "Access was denied, so the action did not run"),
            "permission_required_in_settings": tr("需要在系统设置中允许访问", "Allow access in system Settings"),
            "model_settings_required": tr("请先配置模型", "Configure a model first"),
            "chatgpt_sign_in_required": tr("请先登录 ChatGPT", "Sign in to ChatGPT first"),
            "model_request_failed": tr("模型没连上", "Could not reach the model"),
            "model_stream_interrupted": tr("模型连接中断了", "Model connection was interrupted"),
            "invalid_model_response": tr("模型返回的内容暂时无法使用", "The model returned an unusable response"),
            "invalid_model_decision": tr("模型返回的操作暂时无法使用", "The model returned an unusable action"),
            "model_output_limit": tr("模型这次的回复太长了", "The model response was too long"),
            "model_admission_full": tr("模型服务正忙", "Model service is busy"),
            "model_cleanup_pending": tr("上一次模型请求还在结束中", "Previous model request is still finishing"),
            "local_runtime_unavailable": tr("本机任务服务暂时没连上", "Local task service is unavailable"),
            "life_tool_unavailable_or_conflict": tr("本机事项暂时不可用，或已被修改", "Local items are unavailable or were modified"),
            "version_conflict": tr("事项已经被修改了", "The item was modified"),
            "item_not_found": tr("没有找到要操作的事项", "Target item was not found"),
            "stale_approval": tr("这次确认已失效，请查看最新任务状态", "This approval expired; check the latest task status"),
            "space_changed": tr("当前空间已切换", "The active Space changed"),
            "action_outcome_unknown": tr("有一处操作无法确认是否生效", "Could not confirm whether an action took effect"),
            "no_progress": tr("页面反复出现，已暂停；请先在 App 里核对", "Paused after repeated screens; check the app first"),
            "device_busy": tr("手机正忙", "Phone is busy")
          ][code] ?? tr("本机服务或模型暂时没能继续", "Local service or model could not continue")
          let stopped = code == "task_stopped" || code == "cancelled"
          // No action intent recorded yet means nothing reached the device:
          // keep the code and say so, so the caller can retry cleanly.
          let dispatched = !((journal.task(id)?["operations"] as? [Any])?.isEmpty ?? true)
          end(id)
          try? journal.end(id, phase: "interrupted", summary: dispatched
            ? (stopped
              ? tr("\(reason)。请查看任务进展；我没有自动重复操作。", "\(reason). Check task progress; I did not repeat the action automatically.")
              : tr("已暂停：\(reason)。请查看任务进展；我没有自动重复操作。", "Paused: \(reason). Check task progress; I did not repeat the action automatically."))
            : tr("没有执行：\(reason)。", "Did not run: \(reason)."), reason: dispatched ? nil : code)
        }
      }
    }
    Task { [weak self] in
      try? await Task.sleep(nanoseconds: 300_000_000_000)
      guard let self = self, self.active == id else { return }
      try? self.stop(id, phase: "interrupted", summary: self.tr("已暂停：这次已经执行了 5 分钟。你可以查看进展，再决定下一步。", "Paused after 5 minutes. Check progress before deciding the next step."), reason: "time_limit")
    }
    return task
  }
  private func check(_ id: String) throws {
    try Task.checkCancellation()
    guard active == id, UIApplication.shared.applicationState != .background || NovaBackgroundExecution.hasExecutionTime() else { throw LocalAgentError("task_stopped") }
  }
  private func end(_ id: String) {
    guard active == id else { return }
    NovaBackgroundExecution.endLease("native-" + id, success: journal.task(id)?["phase"] as? String == "completed")
    active = nil; worker?.cancel(); worker = nil; model?.cancel(); model = nil
    approval?.resume(returning: false); approval = nil; approvalID = nil
  }
  /// [reason] is kept only when nothing was dispatched (see the journal).
  private func stop(_ id: String, phase: String, summary: String, reason: String? = nil) throws {
    end(id); try journal.end(id, phase: phase, summary: summary, reason: reason)
  }
  private func waitApproval(_ id: String, proposal: String) async -> Bool {
    await withCheckedContinuation { continuation in
      approval = continuation; approvalID = proposal
      Task { [weak self] in
        try? await Task.sleep(nanoseconds: 90_000_000_000)
        guard let self = self, self.active == id, self.approvalID == proposal else { return }
        self.approval?.resume(returning: false); self.approval = nil; self.approvalID = nil
      }
    }
  }
  private func life(_ method: String, _ args: [String: Any] = [:]) async throws -> [String: Any] {
    try await withCheckedThrowingContinuation { continuation in
      lifeChannel.invokeMethod(method, arguments: args) { result in
        if let value = result as? [String: Any] { continuation.resume(returning: value) }
        else { continuation.resume(throwing: LocalAgentError("life_tool_unavailable_or_conflict")) }
      }
    }
  }
  private func observe(_ scope: String) async throws -> [String: Any] {
    if scope == "nova" { return try await life("snapshot") }
    return try await tools.observe(scope)
  }
  private func validate(_ action: [String: Any], scope: String) async throws {
    if scope == "nova" {
      guard Set(action.keys) == ["tool", "input"], action["tool"] as? String == "nova", action["input"] is [String: Any] else { throw LocalAgentError("invalid_life_action") }
      _ = try await life("validate", ["input": action["input"]!])
    } else { try tools.validate(action, scope: scope) }
  }
  private func schema(_ scope: String) -> [String: Any] {
    let detail = scope == "nova"
      ? "NearSide input: op create or update; kind todo, idea or goal; title, note, importance normal/high, todo due YYYY-MM-DD, todo or idea goal_id, goal success_criteria. Update requires observed id and integer expected_version; status todo open/doing/waiting/done/cancelled, idea active/archived or goal active/paused/completed/archived."
      : "Native input: op create or update; title, note. Create requires observed calendar_id. Update requires observed id and string expected_version; cannot move calendar or edit recurring/shared attendee events. Calendar create requires ISO8601 start and end with timezone. Calendar events also take location (the place name or address as text) and alarm_minutes (whole minutes before the start to alert, 0 to 10080); set them when the request names a place or asks to be reminded. Reminders supports ISO8601 due and boolean completed."
    return ["type": "object", "additionalProperties": false, "required": ["kind", "summary"], "properties": [
      "kind": ["type": "string", "enum": ["action", "complete", "wait"]], "summary": ["type": "string"],
      "action": ["type": "object", "additionalProperties": false, "required": ["tool", "input"], "properties": [
        "tool": ["type": "string", "enum": [scope]], "input": ["type": "object", "description": detail]]]]]
  }
}
