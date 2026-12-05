import Flutter
import UIKit
import UserNotifications

final class NovaSpacePush: NSObject, FlutterStreamHandler {
  static let shared = NovaSpacePush()
  private var token: String?
  private var events: FlutterEventSink?
  private var pending: [[String: Any]] = []
  private var method: FlutterMethodChannel?
  /// The open background window of a "new data" wakeup (12-hub-spec §2.7).
  private var wakeCompletion: ((UIBackgroundFetchResult) -> Void)?
  /// Which wakeup the open window belongs to: a late answer or timer for an earlier one never closes it.
  private var wakeID = 0
  private var stream: FlutterEventChannel?
  func install(_ messenger: FlutterBinaryMessenger) {
    method = FlutterMethodChannel(name: "nova/space_push", binaryMessenger: messenger)
    method?.setMethodCallHandler { [weak self] call, reply in
      guard let self else { reply(nil); return }
      let args = call.arguments as? [String: Any] ?? [:]
      switch call.method {
      case "requestPermission":
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { allowed, _ in
          DispatchQueue.main.async { if allowed { UIApplication.shared.registerForRemoteNotifications() }; reply(allowed) }
        }
      case "getToken":
        UIApplication.shared.registerForRemoteNotifications()
        reply(self.token.map { ["provider": "apns", "token": $0] })
      case "configureSpace":
        guard let handle = args["handle"] as? String else { reply(FlutterError(code: "invalid_push_config", message: nil, details: nil)); return }
        do { if let key = args["notificationKey"] as? String { try NovaPushCrypto.save(handle: handle, encoded: key) }; reply(nil) }
        catch { reply(FlutterError(code: "push_key_unavailable", message: nil, details: nil)) }
      case "wakeDone":
        if let id = args["id"] as? Int, id == self.wakeID { self.finishWake(args["synced"] as? Bool == true ? .newData : .failed) }
        reply(nil)
      case "setNoticePrefs":
        // T3 and quiet hours: the notification service extension reads these (12-hub-spec §2.7.1).
        let prefs = NovaPushCrypto.Prefs(showContent: args["showContent"] as? Bool ?? true,
          quietStart: args["quietStart"] as? String, quietEnd: args["quietEnd"] as? String)
        do { try NovaPushCrypto.savePrefs(prefs); reply(nil) } catch { reply(FlutterError(code: "push_prefs_unavailable", message: nil, details: nil)) }
      case "removeSpace":
        if let handle = args["handle"] as? String { NovaPushCrypto.remove(handle: handle) }; reply(nil)
      default: reply(FlutterMethodNotImplemented)
      }
    }
    stream = FlutterEventChannel(name: "nova/space_push/events", binaryMessenger: messenger)
    stream?.setStreamHandler(self)
  }
  func registered(_ data: Data) {
    token = data.map { String(format: "%02x", $0) }.joined()
    emit(["type": "token", "provider": "apns", "token": token!])
  }
  func opened(_ info: [AnyHashable: Any]) {
    guard let notificationID = info["notificationId"] as? String else { return }
    var event: [String: Any] = ["type": "open", "notificationId": notificationID]
    if let handle = info["handle"] as? String { event["handle"] = handle }
    emit(event)
  }
  /// A silent push: Dart runs one sync round and answers `wakeDone`. With no
  /// Dart listener (the process was started in the background, no scene and
  /// no Flutter engine) nothing syncs now; opening the app does.
  func wake(_ completion: @escaping (UIBackgroundFetchResult) -> Void) {
    guard events != nil else { completion(.noData); return }
    finishWake(.noData)
    wakeID += 1
    let id = wakeID
    wakeCompletion = completion
    emit(["type": "wake", "id": id])
    // iOS allows about 30 seconds.
    DispatchQueue.main.asyncAfter(deadline: .now() + 25) { [weak self] in
      if let self, self.wakeID == id { self.finishWake(.failed) }
    }
  }
  private func finishWake(_ result: UIBackgroundFetchResult) {
    let done = wakeCompletion; wakeCompletion = nil; done?(result)
  }
  private func emit(_ event: [String: Any]) {
    if let events { events(event) } else { pending.append(event); if pending.count > 32 { pending.removeFirst() } }
  }
  func onListen(withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink) -> FlutterError? {
    self.events = events; pending.forEach { events($0) }; pending.removeAll(); return nil
  }
  func onCancel(withArguments arguments: Any?) -> FlutterError? { events = nil; return nil }
}
