import UIKit
import UniformTypeIdentifiers
import UserNotifications

/// The share sheet's "Nova" target. It only stores what was shared and says
/// so: an extension cannot open its app, so a notification leads there.
final class ShareViewController: UIViewController {
  private let note = UITextField()
  private let send = UIButton(type: .system)
  private let status = UILabel()
  private var chinese: Bool { Locale.preferredLanguages.first?.hasPrefix("zh") ?? false }
  private func t(_ zh: String, _ en: String) -> String { chinese ? zh : en }
  /// Copy that names the assistant: it follows the name the user chose in the app.
  private func n(_ zh: String, _ en: String) -> String { NovaInbox.named(t(zh, en)) }

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = .systemBackground
    let title = UILabel()
    title.text = n("交给 Nova", "Send to Nova")
    title.font = .preferredFont(forTextStyle: .headline)
    note.placeholder = n("想让 Nova 做什么？可以不填", "What should Nova do? Optional")
    note.borderStyle = .roundedRect
    note.returnKeyType = .send
    note.addTarget(self, action: #selector(submit), for: .editingDidEndOnExit)
    var filled = UIButton.Configuration.filled()
    filled.title = n("交给 Nova", "Send to Nova")
    send.configuration = filled
    send.addTarget(self, action: #selector(submit), for: .touchUpInside)
    let cancel = UIButton(type: .system)
    cancel.setTitle(t("取消", "Cancel"), for: .normal)
    cancel.addTarget(self, action: #selector(dismissSheet), for: .touchUpInside)
    status.font = .preferredFont(forTextStyle: .footnote)
    status.textColor = .secondaryLabel
    status.numberOfLines = 0
    let stack = UIStackView(arrangedSubviews: [title, note, send, cancel, status])
    stack.axis = .vertical
    stack.spacing = 14
    stack.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(stack)
    NSLayoutConstraint.activate([
      stack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 24),
      stack.leadingAnchor.constraint(equalTo: view.layoutMarginsGuide.leadingAnchor),
      stack.trailingAnchor.constraint(equalTo: view.layoutMarginsGuide.trailingAnchor),
    ])
  }

  @objc private func dismissSheet() {
    extensionContext?.cancelRequest(withError: CocoaError(.userCancelled))
  }

  @objc private func submit() {
    guard send.isEnabled else { return }
    if done { extensionContext?.completeRequest(returningItems: nil); return }
    send.isEnabled = false
    note.isEnabled = false
    status.text = nil
    let words = note.text ?? ""
    Task { @MainActor in
      let shared = await collect()
      do {
        let id = try NovaInbox.add(note: words, text: shared.text, url: shared.url, files: shared.files)
        if await notify(id, shared: shared) {
          extensionContext?.completeRequest(returningItems: nil)
        } else {
          // Without a notification nothing would say it arrived: say it here and let the user close.
          done = true
          status.text = n("已交给 Nova。打开应用就能看到。", "Sent to Nova. Open the app to see it.")
          var filled = UIButton.Configuration.filled()
          filled.title = t("好", "Done")
          send.configuration = filled
          send.isEnabled = true
        }
      } catch {
        status.text = reason(error, skipped: shared.skipped)
        send.isEnabled = true
        note.isEnabled = true
      }
    }
  }

  private var done = false

  private func reason(_ error: Error, skipped: Bool) -> String {
    switch (error as? CocoaError)?.code {
    case .fileNoSuchFile?:
      return t("Nova 还没准备好接收分享。先打开 Nova 一次再试。", "Nova isn’t ready to receive shares. Open Nova once, then try again.")
    case .fileReadCorruptFile?:
      return skipped
        ? t("Nova 暂时收不了这种文件。可以分享图片、PDF、表格、CSV、文本、Markdown 或 JSON。", "Nova can’t take this kind of file yet. Share a picture, PDF, spreadsheet, CSV, text, Markdown or JSON.")
        : t("没有能交给 Nova 的内容（单个文件不能超过 25 MB）。", "Nothing here can go to Nova (each file must be under 25 MB).")
    case .fileWriteOutOfSpace?:
      return t("Nova 还有太多没看的分享。打开 Nova 处理完之前的内容后再试。", "Nova has too many unread shares. Open Nova to clear them, then try again.")
    default:
      return t("没能交给 Nova，请再试一次。", "Couldn’t send to Nova. Please try again.")
    }
  }

  /// Documents the workspace can read, by type and by extension.
  /// A type the device does not know is skipped, never widened to its parent (plain text or any spreadsheet).
  private static let documents: [(type: UTType, ext: String)] = [
    (UTType.pdf, "pdf"), (UTType.commaSeparatedText, "csv"), (UTType.json, "json"),
  ] + [
    ("org.openxmlformats.spreadsheetml.sheet", "xlsx"), ("net.daringfireball.markdown", "md"),
  ].compactMap { id, ext in UTType(id).map { (type: $0, ext: ext) } }

  private func collect() async -> (text: String?, url: String?, files: [(name: String, data: Data)], skipped: Bool) {
    var text: String?, url: String?, skipped = false
    var files: [(name: String, data: Data)] = []
    let providers = (extensionContext?.inputItems as? [NSExtensionItem] ?? []).flatMap { $0.attachments ?? [] }
    for provider in providers {
      if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
        guard files.count < NovaInbox.fileLimit, let data = await data(provider, .image), let picture = NovaInbox.jpeg(data) else { continue }
        files.append((name: "image-\(files.count + 1).jpg", data: picture))
      } else if let document = Self.documents.first(where: { provider.hasItemConformingToTypeIdentifier($0.type.identifier) }) {
        guard files.count < NovaInbox.fileLimit, let data = await data(provider, document.type) else { continue }
        let name = provider.suggestedName ?? "document"
        files.append((name: name.lowercased().hasSuffix(".\(document.ext)") ? name : name + ".\(document.ext)", data: data))
      } else if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) && !provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
        if url == nil, let value = try? await provider.loadItem(forTypeIdentifier: UTType.url.identifier) as? URL, !value.isFileURL {
          url = value.absoluteString
        }
      } else if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
        if text == nil, let value = try? await provider.loadItem(forTypeIdentifier: UTType.plainText.identifier) as? String {
          text = value
        } else if files.count < NovaInbox.fileLimit, let data = await data(provider, .plainText) {
          // A text file arrives as data rather than a string.
          let name = provider.suggestedName ?? "note"
          files.append((name: name.lowercased().hasSuffix(".txt") ? name : name + ".txt", data: data))
        }
      } else {
        skipped = true
      }
    }
    return (text, url, files, skipped)
  }

  private func data(_ provider: NSItemProvider, _ type: UTType) async -> Data? {
    await withCheckedContinuation { continuation in
      _ = provider.loadDataRepresentation(forTypeIdentifier: type.identifier) { data, _ in continuation.resume(returning: data) }
    }
  }

  /// 「啾啾收到了 报销说明.pdf」: what was kept, by name when it is one file.
  /// Only the sentence is renamed; a file called SuperNova.pdf keeps its name.
  private func received(_ shared: (text: String?, url: String?, files: [(name: String, data: Data)], skipped: Bool)) -> String {
    let files = NovaInbox.kept(shared.files).map(\.name)
    if files.count == 1 {
      let picture = files[0].range(of: "^image-\\d+\\.jpg$", options: .regularExpression) != nil
      return picture ? n("Nova 收到了一张图片", "Nova got a picture") : n("Nova 收到了", "Nova got") + " " + files[0]
    }
    if files.count > 1 {
      let pictures = files.allSatisfy { $0.hasPrefix("image-") }
      return pictures
        ? n("Nova 收到了 \(files.count) 张图片", "Nova got \(files.count) pictures")
        : n("Nova 收到了 \(files.count) 个文件", "Nova got \(files.count) files")
    }
    if shared.url != nil { return n("Nova 收到了一个链接", "Nova got a link") }
    return n("Nova 收到了一段文字", "Nova got some text")
  }

  /// Shown only if the app was already allowed to notify; never asks here. Returns whether it was shown.
  private func notify(_ id: String, shared: (text: String?, url: String?, files: [(name: String, data: Data)], skipped: Bool)) async -> Bool {
    let center = UNUserNotificationCenter.current()
    guard await center.notificationSettings().authorizationStatus == .authorized else { return false }
    let content = UNMutableNotificationContent()
    content.title = received(shared)
    content.body = t("点开，一起看看。", "Tap to go through it together.")
    content.userInfo = ["nova_inbox": id]
    do {
      try await center.add(UNNotificationRequest(identifier: "nova.inbox.\(id)", content: content, trigger: nil))
      return true
    } catch {
      return false
    }
  }
}
