import UserNotifications

final class NotificationService: UNNotificationServiceExtension {
  private var handler: ((UNNotificationContent) -> Void)?
  private var content: UNMutableNotificationContent?
  override func didReceive(_ request: UNNotificationRequest, withContentHandler contentHandler: @escaping (UNNotificationContent) -> Void) {
    guard let copy = request.content.mutableCopy() as? UNMutableNotificationContent else { contentHandler(request.content); return }
    // Published together: expiry delivers whatever is there, exactly once.
    lock.lock(); handler = contentHandler; content = copy; lock.unlock()
    let prefs = NovaPushCrypto.prefs()
    let chinese = Locale.preferredLanguages.first?.hasPrefix("zh") ?? true
    // Always force safe content first; a malformed or undecryptable notice gets the generic alert (12-hub-spec §2.7.1).
    var decoded: [String: String]?
    if let handle = copy.userInfo["handle"] as? String, let encrypted = copy.userInfo["ciphertext"] as? String {
      decoded = try? NovaPushCrypto.decrypt(handle: handle, compact: encrypted)
    }
    let generic = NovaPushCrypto.generic(decoded?["kind"], chinese: chinese)
    // T3: content by default; with it switched off only the kind shows.
    if let decoded, prefs.showContent { copy.title = decoded["title"] ?? generic.0; copy.body = decoded["body"] ?? generic.1 }
    else { copy.title = generic.0; copy.body = generic.1 }
    // What opening it shows, read where the tap is handled. Only the values sealed inside the notice count: a key of
    // the same name in the payload came from the hub or gateway, so it is dropped.
    for (field, key) in [("task", "nova_task"), ("message", "nova_message"), ("conversation", "nova_conversation")] { copy.userInfo[key] = decoded?[field] }
    // Quiet hours (synced `quiet_hours`, this phone's wall clock): delivered silently, into Notification Center only.
    let now = Calendar.current.dateComponents([.hour, .minute], from: Date())
    if NovaPushCrypto.quiet(prefs, minute: (now.hour ?? 0) * 60 + (now.minute ?? 0)) {
      copy.sound = nil
      if #available(iOS 15.0, *) { copy.interruptionLevel = .passive }
    }
    // T2 (15 §3.5): a task's result withdraws the fallback "time's up" reminder this phone booked for it. Only the
    // tag sealed inside the notice counts: the one beside it is routing, open to the hub and the gateway.
    if decoded?["kind"] == "result", let tag = decoded?["tag"] {
      NovaReminders.withdraw(tag) { [weak self] in self?.finish() }
      return
    }
    finish()
  }
  override func serviceExtensionTimeWillExpire() { finish() }
  private let lock = NSLock()
  /// Delivers the content exactly once, whichever of completion and expiry comes first.
  private func finish() {
    lock.lock(); let handler = self.handler, content = self.content; self.handler = nil; lock.unlock()
    if let handler, let content { handler(content) }
  }
}
