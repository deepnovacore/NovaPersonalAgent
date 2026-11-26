import Flutter
import Foundation

/// The app's side of the shared inbox: Dart lists what is waiting and removes
/// each item once it is in a conversation. It also lends Dart the inbox's
/// JPEG encoder, which Dart itself does not have.
enum NovaInboxBridge {
  static func install(messenger: FlutterBinaryMessenger) {
    FlutterMethodChannel(name: "nova/inbox/v1", binaryMessenger: messenger).setMethodCallHandler { call, reply in
      switch call.method {
      case "list": reply(NovaInbox.list())
      case "jpeg":
        // A picked picture made small for sending; nil when it is not a picture.
        reply((call.arguments as? FlutterStandardTypedData).flatMap { NovaInbox.jpeg($0.data) }.map { FlutterStandardTypedData(bytes: $0) })
      case "remove":
        if let id = (call.arguments as? [String: Any])?["id"] as? String { NovaInbox.remove(id) }
        reply(nil)
      default: reply(FlutterMethodNotImplemented)
      }
    }
  }
}
