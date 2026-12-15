import Flutter
import Foundation
import Security
import UIKit
import WidgetKit

/// The app's side of the home-screen widgets (NovaWidgets): Dart writes what
/// they show into the App Group, and a widget tap comes back as a route that
/// Dart takes once it has somewhere to show it.
final class NovaWidgetBridge: NSObject, FlutterSceneLifeCycleDelegate {
  /// A tap not yet taken by Dart: its route ("timeline", "chat", "voice" or "news")
  /// and, as "space", the Space the widget showed.
  static var pendingRoute: [String: String]?
  private static var channel: FlutterMethodChannel?
  private static let shared = NovaWidgetBridge()

  /// The channel, and the scene's URLs: a widget tap arrives as a link.
  static func install(registrar: FlutterPluginRegistrar) {
    install(messenger: registrar.messenger())
    registrar.addSceneDelegate(shared)
  }

  func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions?) -> Bool {
    // A tap that launched the app.
    var handled = false
    for context in connectionOptions?.urlContexts ?? [] where Self.open(context.url) { handled = true }
    return handled
  }

  func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>) -> Bool {
    var handled = false
    for context in URLContexts where Self.open(context.url) { handled = true }
    return handled
  }

  private static var folder: URL? {
    guard let group = (Bundle.main.object(forInfoDictionaryKey: "NovaAppGroup") as? String).flatMap({ $0.isEmpty ? nil : $0 }),
          let base = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) else { return nil }
    let folder = base.appendingPathComponent("widgets", isDirectory: true)
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return folder
  }

  /// A per-install secret the widgets put in their links. Any app or page
  /// can open this scheme; only a link carrying it may start a voice call.
  private static var linkToken: String? {
    guard let folder else { return nil }
    let file = folder.appendingPathComponent("link-token")
    if let saved = try? String(contentsOf: file, encoding: .utf8), saved.count >= 32 { return saved }
    var bytes = [UInt8](repeating: 0, count: 24)
    guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else { return nil }
    let token = Data(bytes).base64EncodedString()
      .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
    try? Data(token.utf8).write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    return token
  }

  static func install(messenger: FlutterBinaryMessenger) {
    _ = linkToken
    let channel = FlutterMethodChannel(name: "nova/widget/v1", binaryMessenger: messenger)
    self.channel = channel
    channel.setMethodCallHandler { call, reply in
      switch call.method {
      case "update":
        guard let json = call.arguments as? String, let folder else { reply(nil); return }
        // Each Space keeps its own snapshot; `current` says which is open.
        // An update without a Space means none is open.
        let space = (try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])?["space"] as? String
        if let space, Self.valid(space) {
          try? Data(json.utf8).write(to: folder.appendingPathComponent("snapshot-\(space).json"), options: .atomic)
          try? Data(space.utf8).write(to: folder.appendingPathComponent("current"), options: .atomic)
        } else {
          try? FileManager.default.removeItem(at: folder.appendingPathComponent("current"))
        }
        WidgetCenter.shared.reloadAllTimelines()
        reply(nil)
      case "avatar":
        guard let folder, let args = call.arguments as? [String: Any],
              let space = args["space"] as? String, Self.valid(space) else { reply(nil); return }
        let file = folder.appendingPathComponent("avatar-\(space).png")
        if let png = (args["png"] as? FlutterStandardTypedData)?.data {
          try? png.write(to: file, options: .atomic)
        } else {
          try? FileManager.default.removeItem(at: file)
        }
        WidgetCenter.shared.reloadAllTimelines()
        reply(nil)
      case "spaces":
        guard let json = call.arguments as? String, let folder else { reply(nil); return }
        try? Data(json.utf8).write(to: folder.appendingPathComponent("spaces.json"), options: .atomic)
        // What the widgets hold of a Space that is gone goes with it.
        let list = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [[String: Any]] ?? []
        let ids = Set(list.compactMap { $0["id"] as? String })
        for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] {
          for (prefix, suffix) in [("snapshot-", ".json"), ("avatar-", ".png")] where name.hasPrefix(prefix) && name.hasSuffix(suffix) {
            let id = String(name.dropFirst(prefix.count).dropLast(suffix.count))
            if !ids.contains(id) { try? FileManager.default.removeItem(at: folder.appendingPathComponent(name)) }
          }
        }
        if let current = try? String(contentsOf: folder.appendingPathComponent("current"), encoding: .utf8), !ids.contains(current) {
          try? FileManager.default.removeItem(at: folder.appendingPathComponent("current"))
        }
        WidgetCenter.shared.reloadAllTimelines()
        reply(nil)
      case "takeRoute":
        reply(pendingRoute)
        pendingRoute = nil
      default: reply(FlutterMethodNotImplemented)
      }
    }
  }

  /// A Space id is a file-name part: letters, digits, `_` and `-` only.
  private static func valid(_ id: String) -> Bool {
    !id.isEmpty && id.count <= 200 && id.range(of: "^[A-Za-z0-9_-]+$", options: .regularExpression) != nil
  }

  /// Keeps a widget's link for Dart; true when [url] was one.
  @discardableResult
  static func open(_ url: URL) -> Bool {
    guard url.scheme?.lowercased() == Bundle.main.bundleIdentifier?.lowercased(),
          var route = url.host, ["timeline", "chat", "voice", "news"].contains(route) else { return false }
    // Without the widgets' token the link may come from anywhere: it opens
    // the chat instead of turning the microphone on.
    let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
    let token = items?.first { $0.name == "k" }?.value
    if route == "voice", token == nil || token != linkToken { route = "chat" }
    var tap = ["route": route]
    if let space = items?.first(where: { $0.name == "s" })?.value, valid(space) { tap["space"] = space }
    pendingRoute = tap
    channel?.invokeMethod("route", arguments: nil)
    return true
  }
}
