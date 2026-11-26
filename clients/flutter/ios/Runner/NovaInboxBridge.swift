import Flutter
import Foundation

/// The app's side of the shared inbox: Dart lists what is waiting and removes
/// each item once it is in a conversation.
enum NovaInboxBridge {
  static func install(messenger: FlutterBinaryMessenger) {
    FlutterMethodChannel(name: "nova/inbox/v1", binaryMessenger: messenger).setMethodCallHandler { call, reply in
      switch call.method {
      case "list": reply(NovaInbox.list())
      case "remove":
        if let id = (call.arguments as? [String: Any])?["id"] as? String { NovaInbox.remove(id) }
        reply(nil)
      default: reply(FlutterMethodNotImplemented)
      }
    }
  }
}
