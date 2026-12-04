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
  /// `{kind, title, body}`; shared vectors in tests/fixtures/push-notice/v1 (tool/push_notice_test.swift).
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
      let kind = notification["kind"], ["result", "approval", "reminder"].contains(kind),
      let title = notification["title"], title.utf16.count <= 120, let body = notification["body"], body.utf16.count <= 1024 else { throw Failure.invalid }
    return ["kind": kind, "title": title, "body": body]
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
    default: return ("NearSide", open)
    }
  }
  enum Failure: Error { case invalid }
}
