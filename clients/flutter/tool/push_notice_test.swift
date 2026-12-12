import Foundation

// 12-hub-spec §2.7.1: the iPhone opens the shared notice vectors (tests/fixtures/push-notice/v1).
@main enum PushNoticeChecks {
  static func main() throws {
    let path = CommandLine.arguments[1]
    let fixture = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: path))) as! [String: Any]
    let key = NovaPushCrypto.bytes(fixture["key"] as! String)!
    for v in fixture["vectors"] as! [[String: Any]] {
      let expected = try JSONSerialization.jsonObject(with: Data((v["plaintext"] as! String).utf8)) as! [String: String]
      let opened = try NovaPushCrypto.open(key: key, compact: v["compact"] as! String)
      precondition(opened == expected, "\(v["name"]!)")
    }
    for r in fixture["rejects"] as! [[String: Any]] {
      let k = (r["key"] as? String).flatMap(NovaPushCrypto.bytes) ?? key
      precondition((try? NovaPushCrypto.open(key: k, compact: r["compact"] as! String)) == nil, "\(r["name"]!)")
    }
    var prefs = NovaPushCrypto.Prefs(showContent: true, quietStart: "23:00", quietEnd: "07:00")
    precondition(NovaPushCrypto.quiet(prefs, minute: 23 * 60) && NovaPushCrypto.quiet(prefs, minute: 6 * 60 + 59))
    precondition(!NovaPushCrypto.quiet(prefs, minute: 7 * 60) && !NovaPushCrypto.quiet(prefs, minute: 12 * 60))
    prefs.quietStart = "13:00"; prefs.quietEnd = "14:00"
    precondition(NovaPushCrypto.quiet(prefs, minute: 13 * 60 + 30) && !NovaPushCrypto.quiet(prefs, minute: 14 * 60))
    prefs.quietEnd = "13:00"
    precondition(!NovaPushCrypto.quiet(prefs, minute: 13 * 60))
    precondition(!NovaPushCrypto.quiet(NovaPushCrypto.Prefs(), minute: 0))
    precondition(NovaPushCrypto.validID("chat:main") && NovaPushCrypto.validID(String(repeating: "~", count: 128)))
    for bad in ["", String(repeating: "x", count: 129), "a\"b", "a\\b", "a b", "é"] { precondition(!NovaPushCrypto.validID(bad), bad) }
    precondition(NovaPushCrypto.generic("message", chinese: true).0 == "NearSide 有新消息")
    print("PASS iOS notice JWE: shared vectors, rejects, ids, quiet hours")
  }
}
