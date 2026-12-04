import UserNotifications

final class NotificationService: UNNotificationServiceExtension {
  private var handler: ((UNNotificationContent) -> Void)?
  private var content: UNMutableNotificationContent?
  override func didReceive(_ request: UNNotificationRequest, withContentHandler contentHandler: @escaping (UNNotificationContent) -> Void) {
    handler = contentHandler
    guard let copy = request.content.mutableCopy() as? UNMutableNotificationContent else { contentHandler(request.content); handler = nil; return }
    content = copy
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
    // Quiet hours (synced `quiet_hours`, this phone's wall clock): delivered silently, into Notification Center only.
    let now = Calendar.current.dateComponents([.hour, .minute], from: Date())
    if NovaPushCrypto.quiet(prefs, minute: (now.hour ?? 0) * 60 + (now.minute ?? 0)) {
      copy.sound = nil
      if #available(iOS 15.0, *) { copy.interruptionLevel = .passive }
    }
    finish()
  }
  override func serviceExtensionTimeWillExpire() { finish() }
  private func finish() { guard let handler, let content else { return }; self.handler = nil; handler(content) }
}
