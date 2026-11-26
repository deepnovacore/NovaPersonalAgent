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

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = .systemBackground
    let title = UILabel()
    title.text = t("交给 Nova", "Send to Nova")
    title.font = .preferredFont(forTextStyle: .headline)
    note.placeholder = t("想让 Nova 做什么？可以不填", "What should Nova do? Optional")
    note.borderStyle = .roundedRect
    note.returnKeyType = .send
    note.addTarget(self, action: #selector(submit), for: .editingDidEndOnExit)
    var filled = UIButton.Configuration.filled()
    filled.title = t("交给 Nova", "Send to Nova")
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
    send.isEnabled = false
    note.isEnabled = false
    status.text = nil
    let words = note.text ?? ""
    Task { @MainActor in
      do {
        let shared = await collect()
        let id = try NovaInbox.add(note: words, text: shared.text, url: shared.url, files: shared.files)
        await notify(id)
        extensionContext?.completeRequest(returningItems: nil)
      } catch {
        status.text = t("没能交给 Nova。打开 Nova 处理完之前的内容后再试。", "Couldn’t send to Nova. Open Nova to clear earlier items, then try again.")
        send.isEnabled = true
        note.isEnabled = true
      }
    }
  }

  private func collect() async -> (text: String?, url: String?, files: [(name: String, data: Data)]) {
    var text: String?, url: String?
    var files: [(name: String, data: Data)] = []
    let providers = (extensionContext?.inputItems as? [NSExtensionItem] ?? []).flatMap { $0.attachments ?? [] }
    for provider in providers {
      if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
        guard files.count < NovaInbox.fileLimit, let data = await data(provider, .image), let picture = NovaInbox.jpeg(data) else { continue }
        files.append((name: "image-\(files.count + 1).jpg", data: picture))
      } else if provider.hasItemConformingToTypeIdentifier(UTType.pdf.identifier) {
        guard files.count < NovaInbox.fileLimit, let data = await data(provider, .pdf) else { continue }
        let name = provider.suggestedName ?? "document"
        files.append((name: name.lowercased().hasSuffix(".pdf") ? name : name + ".pdf", data: data))
      } else if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
        if url == nil, let value = try? await provider.loadItem(forTypeIdentifier: UTType.url.identifier) as? URL, !value.isFileURL {
          url = value.absoluteString
        }
      } else if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
        if text == nil, let value = try? await provider.loadItem(forTypeIdentifier: UTType.plainText.identifier) as? String {
          text = value
        }
      }
    }
    return (text, url, files)
  }

  private func data(_ provider: NSItemProvider, _ type: UTType) async -> Data? {
    await withCheckedContinuation { continuation in
      _ = provider.loadDataRepresentation(forTypeIdentifier: type.identifier) { data, _ in continuation.resume(returning: data) }
    }
  }

  /// Shown only if the app was already allowed to notify; never asks here.
  private func notify(_ id: String) async {
    let center = UNUserNotificationCenter.current()
    guard await center.notificationSettings().authorizationStatus == .authorized else { return }
    let content = UNMutableNotificationContent()
    content.title = t("Nova 收到了", "Nova has it")
    content.body = t("点开查看。", "Tap to open.")
    content.userInfo = ["nova_inbox": id]
    try? await center.add(UNNotificationRequest(identifier: "nova.inbox.\(id)", content: content, trigger: nil))
  }
}
