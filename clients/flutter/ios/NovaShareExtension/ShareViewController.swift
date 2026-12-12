import UIKit
import UniformTypeIdentifiers
import UserNotifications

/// The share sheet's "NearSide" target: a preview of what is being shared, an
/// optional word on what to do with it, and Send. It only stores what was
/// shared and says so: an extension cannot open its app, so a notification
/// leads there.
final class ShareViewController: UIViewController, UITextViewDelegate {
  private typealias Shared = (text: String?, url: String?, files: [(name: String, data: Data)], skipped: Bool)
  private let note = UITextView()
  private let placeholder = UILabel()
  private let status = UILabel()
  private let previews = UIStackView()
  private var sendItem: UIBarButtonItem!
  /// What the host app handed over, read once when the sheet opens.
  private var shared: Shared?
  private var chinese: Bool { Locale.preferredLanguages.first?.hasPrefix("zh") ?? false }
  private func t(_ zh: String, _ en: String) -> String { chinese ? zh : en }
  /// Copy that names the assistant: it follows the name the user chose in the app.
  private func n(_ zh: String, _ en: String) -> String { NovaInbox.named(t(zh, en)) }

  /// One tap fills in a common ask; the words stay editable.
  private var intents: [(label: String, words: String)] {
    [
      (t("总结一下", "Summarize"), t("总结一下", "Summarize it")),
      (t("翻译", "Translate"), t("翻译成中文", "Translate it")),
      (t("帮我办", "Do it"), t("帮我办了", "Take care of it")),
      (t("先存着", "Keep for later"), t("先存着，之后再说", "Just keep it for later")),
    ]
  }

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = .systemGroupedBackground

    let bar = UINavigationBar()
    bar.translatesAutoresizingMaskIntoConstraints = false
    let item = UINavigationItem(title: n("交给 NearSide", "Send to NearSide"))
    item.leftBarButtonItem = UIBarButtonItem(systemItem: .cancel, primaryAction: UIAction { [weak self] _ in self?.dismissSheet() })
    sendItem = UIBarButtonItem(title: t("发送", "Send"), style: .done, target: self, action: #selector(submit))
    sendItem.isEnabled = false
    item.rightBarButtonItem = sendItem
    bar.items = [item]
    let appearance = UINavigationBarAppearance()
    appearance.configureWithTransparentBackground()
    bar.standardAppearance = appearance
    view.addSubview(bar)

    let strip = UIScrollView()
    strip.showsHorizontalScrollIndicator = false
    previews.axis = .horizontal
    previews.spacing = 10
    previews.alignment = .center
    previews.translatesAutoresizingMaskIntoConstraints = false
    strip.addSubview(previews)
    NSLayoutConstraint.activate([
      previews.leadingAnchor.constraint(equalTo: strip.contentLayoutGuide.leadingAnchor),
      previews.trailingAnchor.constraint(equalTo: strip.contentLayoutGuide.trailingAnchor),
      previews.topAnchor.constraint(equalTo: strip.contentLayoutGuide.topAnchor),
      previews.bottomAnchor.constraint(equalTo: strip.contentLayoutGuide.bottomAnchor),
      previews.heightAnchor.constraint(equalTo: strip.frameLayoutGuide.heightAnchor),
      strip.heightAnchor.constraint(equalToConstant: 76),
    ])
    let loading = UIActivityIndicatorView(style: .medium)
    loading.startAnimating()
    previews.addArrangedSubview(loading)

    let box = UIView()
    box.backgroundColor = .secondarySystemGroupedBackground
    box.layer.cornerRadius = 14
    note.font = .preferredFont(forTextStyle: .body)
    note.adjustsFontForContentSizeCategory = true
    note.backgroundColor = .clear
    note.delegate = self
    note.textContainerInset = UIEdgeInsets(top: 12, left: 10, bottom: 12, right: 10)
    placeholder.text = n("想让 NearSide 做什么？（可不填）", "What should NearSide do? (optional)")
    placeholder.font = note.font
    placeholder.textColor = .placeholderText
    placeholder.numberOfLines = 0
    for view in [note, placeholder] {
      view.translatesAutoresizingMaskIntoConstraints = false
      box.addSubview(view)
    }
    NSLayoutConstraint.activate([
      note.topAnchor.constraint(equalTo: box.topAnchor),
      note.bottomAnchor.constraint(equalTo: box.bottomAnchor),
      note.leadingAnchor.constraint(equalTo: box.leadingAnchor),
      note.trailingAnchor.constraint(equalTo: box.trailingAnchor),
      note.heightAnchor.constraint(greaterThanOrEqualToConstant: 104),
      placeholder.topAnchor.constraint(equalTo: box.topAnchor, constant: 12),
      placeholder.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 15),
      placeholder.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -15),
    ])

    let chips = UIStackView(arrangedSubviews: intents.map { intent in
      var style = UIButton.Configuration.gray()
      style.title = intent.label
      style.cornerStyle = .capsule
      style.buttonSize = .small
      return UIButton(configuration: style, primaryAction: UIAction { [weak self] _ in self?.fill(intent.words) })
    })
    chips.axis = .horizontal
    chips.spacing = 8
    let chipStrip = UIScrollView()
    chipStrip.showsHorizontalScrollIndicator = false
    chips.translatesAutoresizingMaskIntoConstraints = false
    chipStrip.addSubview(chips)
    NSLayoutConstraint.activate([
      chips.leadingAnchor.constraint(equalTo: chipStrip.contentLayoutGuide.leadingAnchor),
      chips.trailingAnchor.constraint(equalTo: chipStrip.contentLayoutGuide.trailingAnchor),
      chips.topAnchor.constraint(equalTo: chipStrip.contentLayoutGuide.topAnchor),
      chips.bottomAnchor.constraint(equalTo: chipStrip.contentLayoutGuide.bottomAnchor),
      chips.heightAnchor.constraint(equalTo: chipStrip.frameLayoutGuide.heightAnchor),
      chipStrip.heightAnchor.constraint(equalToConstant: 34),
    ])

    status.font = .preferredFont(forTextStyle: .footnote)
    status.textColor = .secondaryLabel
    status.numberOfLines = 0

    let stack = UIStackView(arrangedSubviews: [strip, box, chipStrip, status])
    stack.axis = .vertical
    stack.spacing = 14
    stack.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(stack)
    NSLayoutConstraint.activate([
      bar.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
      bar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      bar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      stack.topAnchor.constraint(equalTo: bar.bottomAnchor, constant: 8),
      stack.leadingAnchor.constraint(equalTo: view.layoutMarginsGuide.leadingAnchor),
      stack.trailingAnchor.constraint(equalTo: view.layoutMarginsGuide.trailingAnchor),
    ])

    Task { @MainActor in
      let collected = await collect()
      // Only what the inbox will keep stays in memory while the user writes.
      let shared: Shared = (collected.text, collected.url, NovaInbox.kept(collected.files), collected.skipped)
      self.shared = shared
      loading.removeFromSuperview()
      show(shared)
      sendItem.isEnabled = true
    }
  }

  func textViewDidChange(_ textView: UITextView) {
    placeholder.isHidden = !textView.text.isEmpty
  }

  /// An intent replaces an earlier intent or an empty note; typed words keep theirs.
  private func fill(_ words: String) {
    let current = note.text.trimmingCharacters(in: .whitespacesAndNewlines)
    note.text = current.isEmpty || intents.contains(where: { $0.words == current }) ? words : current + " " + words
    textViewDidChange(note)
  }

  /// A tile per thing shared: pictures as thumbnails, files by name, then the link or text.
  private func show(_ shared: Shared) {
    for file in NovaInbox.kept(shared.files) {
      if file.name.hasPrefix("image-"), let image = UIImage(data: file.data) {
        let picture = UIImageView(image: image)
        picture.contentMode = .scaleAspectFill
        picture.clipsToBounds = true
        picture.layer.cornerRadius = 10
        picture.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
          picture.widthAnchor.constraint(equalToConstant: 72),
          picture.heightAnchor.constraint(equalToConstant: 72),
        ])
        previews.addArrangedSubview(picture)
      } else {
        let ext = (file.name as NSString).pathExtension.lowercased()
        let symbol = ext == "pdf" ? "doc.richtext" : ["xlsx", "csv"].contains(ext) ? "tablecells" : "doc.text"
        previews.addArrangedSubview(tile(symbol, file.name, width: 156))
      }
    }
    if let url = shared.url {
      previews.addArrangedSubview(tile("link", URL(string: url)?.host ?? url, detail: url, width: 220))
    }
    if let text = shared.text, !text.isEmpty {
      previews.addArrangedSubview(tile("text.quote", String(text.prefix(120)), width: 220))
    }
    if previews.arrangedSubviews.isEmpty {
      status.text = reason(CocoaError(.fileReadCorruptFile), skipped: shared.skipped)
    }
  }

  private func tile(_ symbol: String, _ title: String, detail: String? = nil, width: CGFloat) -> UIView {
    let card = UIView()
    card.backgroundColor = .secondarySystemGroupedBackground
    card.layer.cornerRadius = 12
    let icon = UIImageView(image: UIImage(systemName: symbol))
    icon.tintColor = .secondaryLabel
    icon.setContentHuggingPriority(.required, for: .horizontal)
    let name = UILabel()
    name.text = title
    name.font = .preferredFont(forTextStyle: .subheadline)
    name.numberOfLines = detail == nil ? 3 : 1
    let lines = UIStackView(arrangedSubviews: [name])
    lines.axis = .vertical
    lines.spacing = 2
    if let detail {
      let small = UILabel()
      small.text = detail
      small.font = .preferredFont(forTextStyle: .caption1)
      small.textColor = .secondaryLabel
      small.numberOfLines = 2
      lines.addArrangedSubview(small)
    }
    let row = UIStackView(arrangedSubviews: [icon, lines])
    row.spacing = 8
    row.alignment = .center
    row.translatesAutoresizingMaskIntoConstraints = false
    card.addSubview(row)
    NSLayoutConstraint.activate([
      card.widthAnchor.constraint(equalToConstant: width),
      card.heightAnchor.constraint(equalToConstant: 72),
      row.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 12),
      row.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -10),
      row.centerYAnchor.constraint(equalTo: card.centerYAnchor),
    ])
    return card
  }

  @objc private func dismissSheet() {
    extensionContext?.cancelRequest(withError: CocoaError(.userCancelled))
  }

  @objc private func submit() {
    guard sendItem.isEnabled, let shared else { return }
    if done { extensionContext?.completeRequest(returningItems: nil); return }
    sendItem.isEnabled = false
    note.isEditable = false
    status.text = nil
    let words = note.text ?? ""
    Task { @MainActor in
      do {
        let id = try NovaInbox.add(note: words, text: shared.text, url: shared.url, files: shared.files)
        if await notify(id, shared: shared) {
          extensionContext?.completeRequest(returningItems: nil)
        } else {
          // Without a notification nothing would say it arrived: say it here and let the user close.
          done = true
          status.text = n("已交给 NearSide。打开应用就能看到。", "Sent to NearSide. Open the app to see it.")
          sendItem.title = t("好", "Done")
          sendItem.isEnabled = true
        }
      } catch {
        status.text = reason(error, skipped: shared.skipped)
        sendItem.isEnabled = true
        note.isEditable = true
      }
    }
  }

  private var done = false

  private func reason(_ error: Error, skipped: Bool) -> String {
    switch (error as? CocoaError)?.code {
    case .fileNoSuchFile?:
      return t("NearSide 还没准备好接收分享。先打开 NearSide 一次再试。", "NearSide isn’t ready to receive shares. Open NearSide once, then try again.")
    case .fileReadCorruptFile?:
      return skipped
        ? t("NearSide 暂时收不了这种文件。可以分享图片、PDF、表格、CSV、文本、Markdown 或 JSON。", "NearSide can’t take this kind of file yet. Share a picture, PDF, spreadsheet, CSV, text, Markdown or JSON.")
        : t("没有能交给 NearSide 的内容（单个文件不能超过 25 MB）。", "Nothing here can go to NearSide (each file must be under 25 MB).")
    case .fileWriteOutOfSpace?:
      return t("NearSide 还有太多没看的分享。打开 NearSide 处理完之前的内容后再试。", "NearSide has too many unread shares. Open NearSide to clear them, then try again.")
    default:
      return t("没能交给 NearSide，请再试一次。", "Couldn’t send to NearSide. Please try again.")
    }
  }

  /// Documents the workspace can read, by type and by extension.
  /// A type the device does not know is skipped, never widened to its parent (plain text or any spreadsheet).
  private static let documents: [(type: UTType, ext: String)] = [
    (UTType.pdf, "pdf"), (UTType.commaSeparatedText, "csv"), (UTType.json, "json"),
  ] + [
    ("org.openxmlformats.spreadsheetml.sheet", "xlsx"), ("net.daringfireball.markdown", "md"),
  ].compactMap { id, ext in UTType(id).map { (type: $0, ext: ext) } }

  private func collect() async -> Shared {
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
  private func received(_ shared: Shared) -> String {
    let files = NovaInbox.kept(shared.files).map(\.name)
    if files.count == 1 {
      let picture = files[0].range(of: "^image-\\d+\\.jpg$", options: .regularExpression) != nil
      return picture ? n("NearSide 收到了一张图片", "NearSide got a picture") : n("NearSide 收到了", "NearSide got") + " " + files[0]
    }
    if files.count > 1 {
      let pictures = files.allSatisfy { $0.hasPrefix("image-") }
      return pictures
        ? n("NearSide 收到了 \(files.count) 张图片", "NearSide got \(files.count) pictures")
        : n("NearSide 收到了 \(files.count) 个文件", "NearSide got \(files.count) files")
    }
    if shared.url != nil { return n("NearSide 收到了一个链接", "NearSide got a link") }
    return n("NearSide 收到了一段文字", "NearSide got some text")
  }

  /// Shown only if the app was already allowed to notify; never asks here. Returns whether it was shown.
  private func notify(_ id: String, shared: Shared) async -> Bool {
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
