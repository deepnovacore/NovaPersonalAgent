import AppIntents
import Foundation
import UniformTypeIdentifiers

/// "Send to NearSide" for Shortcuts, Spotlight, Back Tap and the Action Button.
/// It puts the content in the shared inbox and opens the app, which takes it
/// from there exactly like something shared from another app. Its English
/// strings are keys into Localizable.strings.
@available(iOS 16.0, *)
struct SendToNovaIntent: AppIntent {
  static var title: LocalizedStringResource = "Send to NearSide"
  static var description = IntentDescription("Hand NearSide a screenshot, image, file or some text.")
  static var openAppWhenRun = true

  @Parameter(title: "Content") var files: [IntentFile]?
  @Parameter(title: "Note") var note: String?

  func perform() async throws -> some IntentResult {
    var attachments: [(name: String, data: Data)] = []
    var text: String?
    for file in (files ?? []).prefix(NovaInbox.fileLimit) {
      let type = file.type ?? UTType(filenameExtension: (file.filename as NSString).pathExtension)
      if type?.conforms(to: .image) == true {
        guard let picture = NovaInbox.jpeg(file.data) else { continue }
        attachments.append((name: ((file.filename as NSString).deletingPathExtension) + ".jpg", data: picture))
      } else if type?.conforms(to: .plainText) == true, text == nil {
        text = String(data: file.data, encoding: .utf8)
      } else {
        attachments.append((name: file.filename, data: file.data))
      }
    }
    try NovaInbox.add(note: note ?? "", text: text, url: nil, files: attachments)
    return .result()
  }
}

@available(iOS 16.4, *)
struct NovaShortcuts: AppShortcutsProvider {
  static var appShortcuts: [AppShortcut] {
    AppShortcut(
      intent: SendToNovaIntent(),
      phrases: ["发给 \(.applicationName)", "Send to \(.applicationName)"],
      shortTitle: "Send to NearSide",
      systemImageName: "paperplane"
    )
  }
}
