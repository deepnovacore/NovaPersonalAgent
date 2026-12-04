import Flutter
import Foundation
import UIKit
import WidgetKit

/// The app's side of the home-screen widgets (NovaWidgets): Dart writes what
/// they show into the App Group, and a widget tap comes back as a route that
/// Dart takes once it has somewhere to show it.
final class NovaWidgetBridge: NSObject, FlutterSceneLifeCycleDelegate {
  /// A tap not yet taken by Dart: "timeline", "chat" or "voice".
  static var pendingRoute: String?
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

  static func install(messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(name: "nova/widget/v1", binaryMessenger: messenger)
    self.channel = channel
    channel.setMethodCallHandler { call, reply in
      switch call.method {
      case "update":
        guard let json = call.arguments as? String, let folder else { reply(nil); return }
        try? Data(json.utf8).write(to: folder.appendingPathComponent("snapshot.json"), options: .atomic)
        WidgetCenter.shared.reloadAllTimelines()
        reply(nil)
      case "avatar":
        guard let folder else { reply(nil); return }
        let file = folder.appendingPathComponent("avatar.png")
        if let png = (call.arguments as? FlutterStandardTypedData)?.data {
          try? png.write(to: file, options: .atomic)
        } else {
          try? FileManager.default.removeItem(at: file)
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

  /// Keeps a widget's link for Dart; true when [url] was one.
  @discardableResult
  static func open(_ url: URL) -> Bool {
    guard url.scheme?.lowercased() == Bundle.main.bundleIdentifier?.lowercased(),
          let route = url.host, ["timeline", "chat", "voice"].contains(route) else { return false }
    pendingRoute = route
    channel?.invokeMethod("route", arguments: nil)
    return true
  }
}
