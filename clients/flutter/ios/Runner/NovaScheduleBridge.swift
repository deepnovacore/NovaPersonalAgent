import Foundation
import Flutter
import UIKit
import BackgroundTasks
import UserNotifications

/// OS tasks only wake the same durable Dart scheduler. No script execution lane.
final class NovaScheduleBridge {
  static let identifier = "com.nova.mobile.schedule.refresh"
  private static var owner: String?
  private static var channel: FlutterMethodChannel?
  private static var channels: [String: FlutterMethodChannel] = [:]
  /// One `nova/device/v1` channel per engine messenger; a headless engine's goes with it.
  private static var deviceChannels: [ObjectIdentifier: FlutterMethodChannel] = [:]
  private static var headless: FlutterEngine?
  private static var workspace: NovaWorkspaceBridge?
  private static var artifactHost: ArtifactWebHost?
  private static var ownerIsHeadless = false
  /// What the notification tapped last pointed at (`task`, `conversation`,
  /// `message`), until Dart takes it.
  static var opened: [String: String]?
  private static var ready = false
  private static var completion: ((Bool) -> Void)?
  private static var waitingOwner: (() -> Void)?
  private static var wakeGeneration = 0

  static func register() {
    BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: .main) { task in
      guard UIApplication.shared.isProtectedDataAvailable else {
        UserDefaults.standard.set("foreground_unlock_required", forKey: "nova.schedule.lastWake")
        task.setTaskCompleted(success: false); schedule(); return
      }
      guard completion == nil else { task.setTaskCompleted(success: false); return }
      wakeGeneration += 1
      let generation = wakeGeneration
      completion = { success in task.setTaskCompleted(success: success); schedule() }
      task.expirationHandler = {
        DispatchQueue.main.async {
          guard wakeGeneration == generation, completion != nil else { return }
          channel?.invokeMethod("expired", arguments: nil)
          DispatchQueue.main.asyncAfter(deadline: .now() + 1) { if wakeGeneration == generation { finish(false) } }
        }
      }
      if owner == nil {
        let engine = FlutterEngine(name: "nova-schedule", project: nil, allowHeadlessExecution: true)
        headless = engine
        GeneratedPluginRegistrant.register(with: engine)
        install(messenger: engine.binaryMessenger)
        workspace = NovaWorkspaceBridge(messenger: engine.binaryMessenger, keepsJobs: false)
        artifactHost = ArtifactWebHost(messenger: engine.binaryMessenger)
        if !engine.run(withEntrypoint: "novaScheduleMain") { finish(false) }
      } else if ready { dispatch() }
      DispatchQueue.main.asyncAfter(deadline: .now() + 25) {
        if wakeGeneration == generation, completion != nil {
          channel?.invokeMethod("expired", arguments: nil)
          DispatchQueue.main.asyncAfter(deadline: .now() + 1) { if wakeGeneration == generation { finish(false) } }
        }
      }
    }
  }
  static func install(messenger: FlutterBinaryMessenger) {
    NovaSpaceScope.install(messenger: messenger)
    // What this phone is called, for the Space's devices page; Dart picks the label.
    let device = FlutterMethodChannel(name: "nova/device/v1", binaryMessenger: messenger)
    deviceChannels[ObjectIdentifier(messenger as AnyObject)] = device
    device.setMethodCallHandler { call, reply in
      guard call.method == "identity" else { reply(FlutterMethodNotImplemented); return }
      var machine = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] ?? ""
      if machine.isEmpty {
        var info = utsname()
        uname(&info)
        machine = withUnsafeBytes(of: &info.machine) { String(decoding: $0.prefix(while: { $0 != 0 }), as: UTF8.self) }
      }
      reply(["name": UIDevice.current.name, "machine": machine])
    }
    let id = UUID().uuidString
    let candidate = FlutterMethodChannel(name: "nova/schedule/v1", binaryMessenger: messenger)
    channels[id] = candidate
    candidate.setMethodCallHandler { call, reply in
      let args = call.arguments as? [String: Any] ?? [:]
      do {
        switch call.method {
        case "localTimezone": reply(TimeZone.current.identifier)
        case "localDay":
          guard let zone = args["timezone"] as? String, let instant = args["instant"] as? NSNumber else { throw Failure.invalid }
          reply(String(try NovaScheduleCalendar.format(zone).string(from: Date(timeIntervalSince1970: instant.doubleValue / 1000)).prefix(10)))
        case "resolve":
          guard let zone = args["timezone"] as? String, let day = args["date"] as? String, let time = args["time"] as? String else { throw Failure.invalid }
          reply(try NovaScheduleCalendar.resolve(zone, day, time))
        case "acquire":
          let acquire = { owner = id; channel = candidate; ready = false; ownerIsHeadless = args["headless"] as? Bool == true; reply(true) }
          if owner == nil || owner == id { acquire() }
          else if ownerIsHeadless && waitingOwner == nil { waitingOwner = acquire }
          else { reply(false) }
        case "ready":
          guard owner == id else { throw Failure.invalid }
          ready = true; reply(nil); if completion != nil { dispatch() }
        case "configure":
          guard owner == id else { throw Failure.invalid }
          UserDefaults.standard.set(args["enabled"] as? Bool == true, forKey: "nova.schedule.enabled")
          schedule(); reply(nil)
        case "release":
          if owner == id { release() }; channels.removeValue(forKey: id); reply(nil)
        case "requestNotifications":
          UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in DispatchQueue.main.async { reply(nil) } }
        case "notifyWaiting":
          // A run that reads messages waits for the app, not for an answer.
          if args["reason"] as? String == "messages_require_foreground" {
            post("nova.schedule.waiting", title: NovaInbox.named("NearSide 定时任务等你打开"), body: "需要打开应用读取消息后才能继续。")
          } else {
            post("nova.schedule.waiting", title: NovaInbox.named("NearSide 定时任务需要确认"), body: "回到前台继续：打开应用确认后才会执行，未自动批准操作。")
          }
          reply(nil)
        case "cancelNotice":
          guard let id = args["id"] as? String, !id.isEmpty else { throw Failure.invalid }
          let center = UNUserNotificationCenter.current()
          center.removeDeliveredNotifications(withIdentifiers: ["nova.task.\(id)"])
          center.removePendingNotificationRequests(withIdentifiers: ["nova.task.\(id)"])
          reply(nil)
        case "takeOpened":
          reply(opened); opened = nil
        case "notify":
          // Task outcomes: one notification per task id, a newer one replaces it.
          guard let id = args["id"] as? String, !id.isEmpty, let title = args["title"] as? String, let body = args["body"] as? String else { throw Failure.invalid }
          // A result that names its chat message opens that message; any other notice opens its task.
          let message = args["message"] as? String
          post("nova.task.\(id)", title: String(title.prefix(120)), body: String(body.prefix(240)), task: message == nil ? id : nil, message: message)
          // The result stands in for the "time's up" reminder that fired for this run (15 §3.5).
          // A reminder for this run still pending (it fires late) is withdrawn too.
          if let remind = args["remind"] as? String, NovaReminders.valid(remind) {
            NovaReminders.dismissDelivered(remind)
            NovaReminders.withdraw(remind) { DispatchQueue.main.async { reply(nil) } }
          } else { reply(nil) }
        case "remind":
          guard let list = args["reminders"] as? [[String: Any]] else { throw Failure.invalid }
          try NovaReminders.book(list) { error in
            reply(error == nil ? true : FlutterError(code: "schedule_unavailable", message: "Reminders unavailable", details: nil))
          }
        case "reminderReadiness":
          // iOS delivers calendar triggers on time: `exact` is always true.
          UNUserNotificationCenter.current().getNotificationSettings { settings in
            let state: String
            switch settings.authorizationStatus {
            case .notDetermined: state = "undecided"
            case .denied: state = "denied"
            default: state = "granted"
            }
            DispatchQueue.main.async { reply(["notifications": state, "exact": true]) }
          }
        case "openNotificationSettings":
          let page: String
          if #available(iOS 16.0, *) { page = UIApplication.openNotificationSettingsURLString } else { page = UIApplication.openSettingsURLString }
          if let url = URL(string: page) { UIApplication.shared.open(url) }
          reply(nil)
        case "dismissReminders":
          guard let tags = args["tags"] as? [String] else { throw Failure.invalid }
          NovaReminders.dismiss(tags); reply(nil)
        default: reply(FlutterMethodNotImplemented)
        }
      } catch { reply(FlutterError(code: "schedule_unavailable", message: "Schedule operation unavailable", details: nil)) }
    }
  }
  private static func post(_ identifier: String, title: String, body: String, task: String? = nil, message: String? = nil) {
    let content = UNMutableNotificationContent()
    content.title = title; content.body = body
    content.sound = .default
    if let task { content.userInfo = ["nova_task": task] }
    if let message { content.userInfo = ["nova_message": message] }
    UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: identifier, content: content, trigger: nil))
  }
  private static func schedule() {
    BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: identifier)
    guard UserDefaults.standard.bool(forKey: "nova.schedule.enabled") else { return }
    let request = BGAppRefreshTaskRequest(identifier: identifier)
    request.earliestBeginDate = Date(timeIntervalSinceNow: 15 * 60)
    do { try BGTaskScheduler.shared.submit(request) }
    catch { UserDefaults.standard.set("background_unavailable", forKey: "nova.schedule.lastWake") }
  }
  private static func dispatch() {
    let generation = wakeGeneration
    channel?.invokeMethod("wake", arguments: nil) { value in
      guard generation == wakeGeneration else { return }
      finish((value as? [String: Any])?["finished"] as? Bool == true)
    }
  }
  private static func finish(_ success: Bool) {
    guard let done = completion else { return }
    completion = nil
    UserDefaults.standard.set(success ? "wake_returned" : "interrupted", forKey: "nova.schedule.lastWake")
    done(success)
    if ownerIsHeadless || owner == nil {
      let engine = headless; headless = nil
      if let id = owner { channels.removeValue(forKey: id) }
      workspace = nil; artifactHost = nil
      if let engine {
        NovaSpaceScope.uninstall(messenger: engine.binaryMessenger)
        deviceChannels.removeValue(forKey: ObjectIdentifier(engine.binaryMessenger as AnyObject))?.setMethodCallHandler(nil)
      }
      engine?.destroyContext(); release()
    }
  }
  private static func release() {
    owner = nil; channel = nil; ready = false; ownerIsHeadless = false
    let waiting = waitingOwner; waitingOwner = nil; waiting?()
  }
  enum Failure: Error { case invalid }
}

