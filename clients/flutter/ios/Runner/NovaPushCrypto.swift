import UserNotifications
import Foundation
import Security
import CryptoKit

// Standard compact JWE dir/A256GCM. No custom cryptographic primitives or plaintext persistence.
enum NovaPushCrypto {
  static func bytes(_ text: String) -> Data? {
    let base = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
    return Data(base64Encoded: base + String(repeating: "=", count: (4 - base.count % 4) % 4))
  }
  static func query(_ handle: String) -> [String: Any] {
    var q: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: "nova.space.push.v1", kSecAttrAccount as String: handle]
    if let group = Bundle.main.object(forInfoDictionaryKey: "NovaPushKeychainGroup") as? String, !group.isEmpty {
      q[kSecAttrAccessGroup as String] = group
    }
    return q
  }
  static func save(handle: String, encoded: String) throws {
    guard handle.count <= 128, let data = bytes(encoded), data.count == 32 else { throw Failure.invalid }
    var q = query(handle)
    SecItemDelete(q as CFDictionary)
    q[kSecValueData as String] = data
    q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
    guard SecItemAdd(q as CFDictionary, nil) == errSecSuccess else { throw Failure.invalid }
  }
  static func remove(handle: String) { SecItemDelete(query(handle) as CFDictionary) }
  /// A notice for [handle] (12-hub-spec §2.7.1), opened with that Space's key from the shared keychain.
  static func decrypt(handle: String, compact: String) throws -> [String: String] {
    var q = query(handle); q[kSecReturnData as String] = true; q[kSecMatchLimit as String] = kSecMatchLimitOne
    var result: CFTypeRef?
    guard SecItemCopyMatching(q as CFDictionary, &result) == errSecSuccess, let key = result as? Data, key.count == 32 else { throw Failure.invalid }
    return try open(key: key, compact: compact)
  }
  /// `{kind, title, body}`, plus `tag`, `conversation` and `message` when the sender sealed them; shared vectors in
  /// tests/fixtures/push-notice/v1 (tool/push_notice_test.swift).
  static func open(key: Data, compact: String) throws -> [String: String] {
    guard key.count == 32, compact.utf8.count <= 3000 else { throw Failure.invalid }
    let parts = compact.components(separatedBy: ".")
    guard parts.count == 5, parts[1].isEmpty, let header = bytes(parts[0]),
      let object = try JSONSerialization.jsonObject(with: header) as? [String: Any], object.count == 2,
      object["alg"] as? String == "dir", object["enc"] as? String == "A256GCM",
      let iv = bytes(parts[2]), iv.count == 12, let ciphertext = bytes(parts[3]), let tag = bytes(parts[4]), tag.count == 16 else { throw Failure.invalid }
    let sealed = try AES.GCM.SealedBox(nonce: AES.GCM.Nonce(data: iv), ciphertext: ciphertext, tag: tag)
    let plaintext = try AES.GCM.open(sealed, using: SymmetricKey(data: key), authenticating: Data(parts[0].utf8))
    // Limits in UTF-16 units, as the senders clip.
    guard let notification = try JSONSerialization.jsonObject(with: plaintext) as? [String: String],
      let kind = notification["kind"], ["result", "approval", "reminder", "message"].contains(kind),
      let title = notification["title"], title.utf16.count <= 120, let body = notification["body"], body.utf16.count <= 1024 else { throw Failure.invalid }
    var opened = ["kind": kind, "title": title, "body": body]
    if let tag = notification["tag"] { guard NovaReminders.valid(tag) else { throw Failure.invalid }; opened["tag"] = tag }
    for field in ["conversation", "message"] {
      guard let id = notification[field] else { continue }
      guard validID(id) else { throw Failure.invalid }
      opened[field] = id
    }
    return opened
  }
  /// A conversation or message id: 1–128 printable ASCII characters other than `"` and `\`.
  static func validID(_ id: String) -> Bool {
    (1...128).contains(id.unicodeScalars.count) && id.unicodeScalars.allSatisfy { (0x21...0x7E).contains($0.value) && $0 != "\"" && $0 != "\\" }
  }

  // ---- What this phone shows (T3, quiet hours): set by the app, read by the extension ----

  struct Prefs: Codable, Equatable { var showContent = true; var quietStart: String?; var quietEnd: String? }
  static func prefsQuery() -> [String: Any] {
    var q = query("prefs"); q[kSecAttrService as String] = "nova.space.push.prefs.v1"; return q
  }
  static func savePrefs(_ prefs: Prefs) throws {
    // Updated in place: the extension never sees a gap with no item (which reads as the default, content shown).
    let data = try JSONEncoder().encode(prefs)
    let updated = SecItemUpdate(prefsQuery() as CFDictionary, [kSecValueData as String: data] as CFDictionary)
    if updated == errSecSuccess { return }
    guard updated == errSecItemNotFound else { throw Failure.invalid }
    var q = prefsQuery()
    q[kSecValueData as String] = data
    q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
    guard SecItemAdd(q as CFDictionary, nil) == errSecSuccess else { throw Failure.invalid }
  }
  static func prefs() -> Prefs {
    var q = prefsQuery(); q[kSecReturnData as String] = true; q[kSecMatchLimit as String] = kSecMatchLimitOne
    var result: CFTypeRef?
    guard SecItemCopyMatching(q as CFDictionary, &result) == errSecSuccess, let data = result as? Data,
      let prefs = try? JSONDecoder().decode(Prefs.self, from: data) else { return Prefs() }
    return prefs
  }
  /// Whether [minute] (minutes after local midnight) falls in `start..<end`, which may wrap midnight.
  static func quiet(_ prefs: Prefs, minute: Int) -> Bool {
    func parse(_ text: String?) -> Int? {
      guard let parts = text?.split(separator: ":"), parts.count == 2, let h = Int(parts[0]), let m = Int(parts[1]), (0..<24).contains(h), (0..<60).contains(m) else { return nil }
      return h * 60 + m
    }
    guard let start = parse(prefs.quietStart), let end = parse(prefs.quietEnd), start != end else { return false }
    return start < end ? (start <= minute && minute < end) : (minute >= start || minute < end)
  }
  /// The generic text for a kind (board B ⑤), shown when content is off or the notice cannot be opened.
  static func generic(_ kind: String?, chinese: Bool) -> (String, String) {
    let open = chinese ? "打开 NearSide 查看" : "Open NearSide to view"
    switch kind {
    case "approval": return (chinese ? "需要你确认" : "Needs your confirmation", open)
    case "reminder": return (chinese ? "到点了" : "It's time", open)
    case "result": return (chinese ? "有新结果" : "New result", open)
    case "message": return (chinese ? "NearSide 有新消息" : "New message from NearSide", open)
    default: return ("NearSide", open)
    }
  }
  enum Failure: Error { case invalid }
}

/// 15 §3.5: the next run of each scheduled task as a local calendar
/// notification, "nova.remind.<tag>" (the tag is the one its result notices
/// carry, so the notification service extension can withdraw it).
enum NovaReminders {
  struct Invalid: Error {}
  static let prefix = "nova.remind."
  /// One request per occurrence: withdrawing this run's never touches a later one booked under the same tag.
  static func identifier(_ tag: String, _ at: Double) -> String { "\(prefix)\(tag).\(Int64(at))" }
  static func matches(_ id: String, _ tag: String) -> Bool { id.hasPrefix("\(prefix)\(tag).") }
  static func valid(_ tag: String) -> Bool { tag.range(of: "^[A-Za-z0-9_-]{1,64}$", options: .regularExpression) != nil }
  /// Occurrences a result already withdrew (tag → due, epoch ms), shared with the extension so a rebook
  /// from a log that has not seen the result yet does not bring them back.
  private static var shared: UserDefaults? {
    (Bundle.main.object(forInfoDictionaryKey: "NovaAppGroup") as? String).flatMap { UserDefaults(suiteName: $0) }
  }
  /// One key per tag, so the app and the extension withdrawing different tags never overwrite each other.
  private static func withdrawnKey(_ tag: String) -> String { "nova.remind.withdrawn.\(tag)" }
  private static func withdrawn(_ tag: String) -> Double? { shared?.object(forKey: withdrawnKey(tag)) as? Double }
  /// Replaces every booked reminder with [list]: {tag, title, body, at (epoch ms), todo?}; [done] once the
  /// system has every change, so a later call never reads a half-replaced set.
  /// Bookings run one at a time: a clear never reads the set before the previous booking's adds land.
  private static var queue: [() -> Void] = [], booking = false
  private static func next() {
    guard !booking, !queue.isEmpty else { return }
    booking = true; queue.removeFirst()()
  }
  static func book(_ list: [[String: Any]], done: @escaping (Error?) -> Void) throws {
    var parsed: [(String, String, String, Double, String?)] = []
    for item in list.prefix(60) {
      guard let tag = item["tag"] as? String, valid(tag), let title = item["title"] as? String, let body = item["body"] as? String, let at = item["at"] as? NSNumber else { throw Invalid() }
      // With `todo`: a reminder the owner set on a to-do (issue #44).
      let todo = item["todo"] as? String
      if let todo, todo.isEmpty || todo.count > 128 { throw Invalid() }
      parsed.append((tag, title, body, at.doubleValue, todo))
    }
    queue.append { replace(parsed) { error in booking = false; done(error); next() } }
    next()
  }
  private static func replace(_ list: [(String, String, String, Double, String?)], done: @escaping (Error?) -> Void) {
    let prefs = NovaPushCrypto.prefs()
    let chinese = Locale.preferredLanguages.first?.hasPrefix("zh") ?? true
    var utc = Calendar(identifier: .gregorian); utc.timeZone = TimeZone(identifier: "UTC")!
    var local = Calendar.current; local.timeZone = .current
    var wanted: [String: UNNotificationRequest] = [:], due: [String: Double] = [:]
    for (tag, title, body, at, todo) in list {
      let personal = todo != nil
      let date = Date(timeIntervalSince1970: at / 1000)
      guard date > Date(), withdrawn(tag) != at else { continue }
      due[tag] = at
      let content = UNMutableNotificationContent()
      // Opening it shows the to-do's day (Android passes the same id).
      if let todo { content.userInfo = ["nova_todo": todo] }
      // T3 and quiet hours, as for the Space's notices (board B ⑤).
      if prefs.showContent { content.title = String(title.prefix(120)); content.body = String(body.prefix(240)) }
      else { (content.title, content.body) = NovaPushCrypto.generic("reminder", chinese: chinese) }
      let parts = local.dateComponents([.hour, .minute], from: date)
      // A reminder the owner set by hand rings through NearSide's quiet hours.
      if !personal && NovaPushCrypto.quiet(prefs, minute: (parts.hour ?? 0) * 60 + (parts.minute ?? 0)) {
        if #available(iOS 15.0, *) { content.interruptionLevel = .passive }
      } else { content.sound = .default }
      // UTC components: an hour repeated by a daylight-saving change stays the one the scheduler chose.
      let when = utc.dateComponents([.calendar, .timeZone, .year, .month, .day, .hour, .minute, .second], from: date)
      wanted[identifier(tag, at)] = UNNotificationRequest(identifier: identifier(tag, at), content: content, trigger: UNCalendarNotificationTrigger(dateMatching: when, repeats: false))
    }
    let center = UNUserNotificationCenter.current()
    center.getPendingNotificationRequests { pending in
      let stale = pending.map(\.identifier).filter { $0.hasPrefix(prefix) && wanted[$0] == nil }
      if !stale.isEmpty { center.removePendingNotificationRequests(withIdentifiers: stale) }
      let group = DispatchGroup(), lock = NSLock()
      var failure: Error?
      for request in wanted.values {
        group.enter()
        center.add(request) { error in
          if let error { lock.lock(); failure = error; lock.unlock() }
          group.leave()
        }
      }
      group.notify(queue: .main) {
        // A result may have withdrawn one of them meanwhile: it stays withdrawn.
        let late = due.filter { withdrawn($0.key) == $0.value }.map { identifier($0.key, $0.value) }
        if !late.isEmpty { center.removePendingNotificationRequests(withIdentifiers: late) }
        done(failure)
      }
    }
  }
  /// A result for [tag] arrived: withdraws its reminder if that is due within 30 minutes, i.e. it
  /// belongs to the run just finished, not the next one, and remembers it was withdrawn.
  static func withdraw(_ tag: String, done: @escaping () -> Void) {
    guard valid(tag) else { done(); return }
    let center = UNUserNotificationCenter.current()
    center.getPendingNotificationRequests { pending in
      let soon = pending.compactMap { request -> (String, Date)? in
        guard matches(request.identifier, tag), let due = (request.trigger as? UNCalendarNotificationTrigger)?.nextTriggerDate(), due.timeIntervalSinceNow <= 30 * 60 else { return nil }
        return (request.identifier, due)
      }
      for (_, due) in soon {
        // The marker first: a rebook finishing in between then sees it and takes its add back.
        shared?.set((due.timeIntervalSince1970 * 1000).rounded(), forKey: withdrawnKey(tag))
      }
      if !soon.isEmpty { center.removePendingNotificationRequests(withIdentifiers: soon.map(\.0)) }
      done()
    }
  }
  /// Another device finished, moved or removed these to-dos: their reminders go, on screen and still pending.
  static func dismiss(_ tags: [String]) {
    let wanted = tags.filter(valid)
    guard !wanted.isEmpty else { return }
    let center = UNUserNotificationCenter.current()
    func hit(_ id: String) -> Bool { wanted.contains { matches(id, $0) } }
    center.getDeliveredNotifications { shown in
      let ids = shown.map(\.request.identifier).filter(hit)
      if !ids.isEmpty { center.removeDeliveredNotifications(withIdentifiers: ids) }
    }
    center.getPendingNotificationRequests { pending in
      let ids = pending.map(\.identifier).filter(hit)
      if !ids.isEmpty { center.removePendingNotificationRequests(withIdentifiers: ids) }
    }
  }
  /// Removes [tag]'s reminders already on screen: a result stands in for them.
  static func dismissDelivered(_ tag: String) {
    guard valid(tag) else { return }
    let center = UNUserNotificationCenter.current()
    center.getDeliveredNotifications { shown in
      let ids = shown.map(\.request.identifier).filter { matches($0, tag) }
      if !ids.isEmpty { center.removeDeliveredNotifications(withIdentifiers: ids) }
    }
  }
}
