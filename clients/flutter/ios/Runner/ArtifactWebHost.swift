import Flutter
import QuickLook
import UIKit
import WebKit

/// One document shown read-only; its temporary copy goes when the preview closes.
final class DocumentPreview: NSObject, QLPreviewControllerDataSource, QLPreviewControllerDelegate {
  /// Held while on screen (the preview keeps only weak references); a second
  /// tap before the first preview appears must not orphan the first.
  static var showing: [ObjectIdentifier: DocumentPreview] = [:]
  private let file: URL, folder: URL
  init(file: URL, folder: URL) { self.file = file; self.folder = folder }
  func numberOfPreviewItems(in controller: QLPreviewController) -> Int { 1 }
  func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> QLPreviewItem { file as NSURL }
  func previewControllerDidDismiss(_ controller: QLPreviewController) {
    try? FileManager.default.removeItem(at: folder)
    Self.showing[ObjectIdentifier(self)] = nil
  }
}

/// Generated pages have no native bridge, credentials or access to NearSide data.
@MainActor final class ArtifactWebHost {
  private let channel: FlutterMethodChannel
  private var probe: ArtifactPage?
  private var shot: ArtifactPage?
  init(messenger: FlutterBinaryMessenger) {
    channel = FlutterMethodChannel(name: "nova/artifacts/v1", binaryMessenger: messenger)
    channel.setMethodCallHandler { [weak self] call, reply in
      Task { @MainActor in
        guard let self else { return }
        if call.method == "shareFile" {
          guard UIApplication.shared.applicationState == .active,
            let input = call.arguments as? [String: Any],
            let name = input["name"] as? String, !name.isEmpty, name.count <= 200,
            name != ".", name != "..", !name.contains("/"), !name.contains("\\"),
            name.rangeOfCharacter(from: .controlCharacters) == nil,
            let bytes = input["bytes"] as? FlutterStandardTypedData, bytes.data.count <= 25 * 1024 * 1024,
            let parent = Self.presenter() else {
            reply(FlutterError(code: "invalid_document", message: nil, details: nil)); return
          }
          let folder = FileManager.default.temporaryDirectory.appendingPathComponent("nova-documents/" + UUID().uuidString, isDirectory: true)
          do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let file = folder.appendingPathComponent(name)
            try bytes.data.write(to: file, options: .atomic)
            if QLPreviewController.canPreview(file as NSURL) {
              // Opened to read, with the system's own share button on top.
              let preview = QLPreviewController()
              let source = DocumentPreview(file: file, folder: folder)
              preview.dataSource = source
              preview.delegate = source
              DocumentPreview.showing[ObjectIdentifier(source)] = source
              parent.present(preview, animated: true)
            } else {
              let share = UIActivityViewController(activityItems: [file], applicationActivities: nil)
              share.popoverPresentationController?.sourceView = parent.view
              share.popoverPresentationController?.sourceRect = CGRect(x: parent.view.bounds.midX, y: parent.view.bounds.midY, width: 1, height: 1)
              share.completionWithItemsHandler = { _, _, _, _ in try? FileManager.default.removeItem(at: folder) }
              parent.present(share, animated: true)
            }
            reply(nil)
          } catch { try? FileManager.default.removeItem(at: folder); reply(FlutterError(code: "document_share_failed", message: nil, details: nil)) }
          return
        }
        guard let input = call.arguments as? [String: Any], let html = input["html"] as? String,
          !html.isEmpty, html.utf8.count <= 256 * 1024,
          let parent = Self.presenter(), (UIApplication.shared.applicationState != .background || (call.method == "inspect" && NovaBackgroundExecution.hasExecutionTime())) else {
          reply(FlutterError(code: "artifact_unavailable", message: nil, details: nil)); return
        }
        do {
          let page = try await ArtifactPage(html: html)
          switch call.method {
          case "open":
            page.title = String((input["title"] as? String ?? NSLocalizedString("Creation", comment: "Default title of a creation preview")).prefix(200))
            let navigation = UINavigationController(rootViewController: page)
            navigation.modalPresentationStyle = .fullScreen
            parent.present(navigation, animated: true)
            reply(["opened": true])
          case "inspect":
            guard self.probe == nil, let script = input["script"] as? String, script.count <= 8000 else {
              reply(FlutterError(code: "artifact_test_busy_or_invalid", message: nil, details: nil)); return
            }
            // Thumbnails only use idle time; the Agent's check never waits for one.
            self.shot?.cancelSnapshot()
            self.probe = page
            parent.addChild(page); page.view.frame = parent.view.bounds
            parent.view.insertSubview(page.view, at: 0); page.didMove(toParent: parent)
            page.inspect(script: script) { [weak self, weak page] result in
              page?.willMove(toParent: nil); page?.view.removeFromSuperview(); page?.removeFromParent()
              self?.probe = nil; reply(result)
            }
          case "snapshot":
            guard self.probe == nil, self.shot == nil, parent.presentingViewController == nil, let window = parent.view.window else {
              reply(FlutterError(code: "artifact_snapshot_busy", message: nil, details: nil)); return
            }
            self.shot = page
            // Behind the root view in its window: subviews of a FlutterView draw above Flutter's own content.
            // Below the safe area, so the page's own inset is zero and the capture keeps its ratio.
            page.view.frame = CGRect(origin: CGPoint(x: 0, y: window.safeAreaInsets.top), size: ArtifactPage.snapshotSize)
            page.view.isUserInteractionEnabled = false; page.view.accessibilityElementsHidden = true
            window.insertSubview(page.view, at: 0)
            page.snapshot { [weak self, weak page] result in
              page?.view.removeFromSuperview()
              self?.shot = nil
              if let image = result["image"] as? Data { reply(FlutterStandardTypedData(bytes: image)) }
              else { reply(FlutterError(code: (result["errors"] as? [String])?.first ?? "artifact_snapshot_failed", message: nil, details: nil)) }
            }
          default: reply(FlutterError(code: "unsupported_artifact_command", message: nil, details: nil))
          }
        } catch { reply(FlutterError(code: "artifact_preview_failed", message: nil, details: nil)) }
      }
    }
  }
  private static func presenter() -> UIViewController? {
    var view = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
      .flatMap(\.windows).first { $0.isKeyWindow }?.rootViewController
    while let shown = view?.presentedViewController { view = shown }
    return view
  }
}

@MainActor private final class ArtifactPage: UIViewController, WKNavigationDelegate {
  private let web: WKWebView
  private let html: String
  private var loaded = false
  private var script: String?
  private var capturing = false
  private var completion: (([String: Any]) -> Void)?
  private var shareFile: URL?
  init(html: String) async throws {
    self.html = html
    let configuration = WKWebViewConfiguration()
    configuration.websiteDataStore = .nonPersistent()
    configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
    let rules = """
    [{"trigger":{"url-filter":"^https?://.*"},"action":{"type":"block"}},
     {"trigger":{"url-filter":"^wss?://.*"},"action":{"type":"block"}}]
    """
    let blocker: WKContentRuleList = try await withCheckedThrowingContinuation { continuation in
      WKContentRuleListStore.default().compileContentRuleList(forIdentifier: "nova-local-artifacts-v1", encodedContentRuleList: rules) { rule, error in
        if let rule { continuation.resume(returning: rule) }
        else { continuation.resume(throwing: error ?? NSError(domain: "Artifact", code: 1)) }
      }
    }
    configuration.userContentController.add(blocker)
    configuration.userContentController.addUserScript(WKUserScript(source: """
    window.__novaPreviewErrors=[];
    addEventListener('error', e => window.__novaPreviewErrors.push(String(e.message || 'resource_error').slice(0,500)));
    addEventListener('unhandledrejection', e => window.__novaPreviewErrors.push(String(e.reason).slice(0,500)));
    """, injectionTime: .atDocumentStart, forMainFrameOnly: true))
    web = WKWebView(frame: .zero, configuration: configuration)
    super.init(nibName: nil, bundle: nil)
    web.navigationDelegate = self
  }
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
  override func viewDidLoad() {
    super.viewDidLoad(); view.backgroundColor = .systemBackground
    web.translatesAutoresizingMaskIntoConstraints = false; view.addSubview(web)
    NSLayoutConstraint.activate([web.leadingAnchor.constraint(equalTo: view.leadingAnchor), web.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      web.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor), web.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor)])
    navigationItem.leftBarButtonItem = UIBarButtonItem(title: NSLocalizedString("Close", comment: "Closes the creation preview"), style: .plain, target: self, action: #selector(close))
    navigationItem.rightBarButtonItems = [UIBarButtonItem(barButtonSystemItem: .action, target: self, action: #selector(share)),
      UIBarButtonItem(barButtonSystemItem: .refresh, target: self, action: #selector(reload))]
    web.loadHTMLString(Self.contained(html), baseURL: nil)
  }
  @objc private func close() { dismiss(animated: true) }
  @objc private func reload() { web.loadHTMLString(Self.contained(html), baseURL: nil) }
  @objc private func share() {
    do {
      let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      let file = folder.appendingPathComponent("index.html")
      try html.write(to: file, atomically: true, encoding: .utf8); shareFile = file
      let sheet = UIActivityViewController(activityItems: [file], applicationActivities: nil)
      sheet.popoverPresentationController?.barButtonItem = navigationItem.rightBarButtonItems?.first
      sheet.completionWithItemsHandler = { _, _, _, _ in try? FileManager.default.removeItem(at: folder) }
      present(sheet, animated: true)
    } catch {
      let alert = UIAlertController(title: NSLocalizedString("Couldn’t export the creation", comment: "Export failure title"),
        message: NSLocalizedString("Please try again.", comment: "Export failure message"), preferredStyle: .alert)
      alert.addAction(UIAlertAction(title: NSLocalizedString("OK", comment: "Dismisses an alert"), style: .default)); present(alert, animated: true)
    }
  }
  func inspect(script: String, completion: @escaping ([String: Any]) -> Void) {
    self.script = script; self.completion = completion
    if loaded { evaluate() }
    DispatchQueue.main.asyncAfter(deadline: .now() + 15) { [weak self] in
      self?.finish(["loaded": false, "errors": ["preview_timeout"]])
    }
  }
  /// The Android host's policy, for every page shown, inspected or pictured: no network of any kind,
  /// frames, workers or forms. The content rules alone only match requests by URL scheme.
  static let contentPolicy = "default-src 'none'; script-src 'unsafe-inline' 'unsafe-eval'; style-src 'unsafe-inline'; img-src data: blob:; media-src data: blob:; font-src data:; connect-src 'none'; frame-src 'none'; child-src 'none'; worker-src 'none'; object-src 'none'; form-action 'none'; base-uri 'none'"
  static let snapshotSize = CGSize(width: 390, height: 430)
  static func contained(_ html: String) -> String {
    "<!doctype html><meta charset=\"utf-8\"><meta http-equiv=\"Content-Security-Policy\" content=\"\(contentPolicy)\">" + html
  }
  func snapshot(completion: @escaping ([String: Any]) -> Void) {
    capturing = true; self.completion = completion
    if loaded { capture() }
    DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak self] in
      self?.finish(["loaded": false, "errors": ["artifact_snapshot_timeout"]])
    }
  }
  func cancelSnapshot() { finish(["loaded": false, "errors": ["artifact_snapshot_preempted"]]) }
  private func capture() {
    // Longer than an inspection: first paint, fonts and entry animations should be in the picture.
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
      guard let self, self.completion != nil else { return }
      let configuration = WKSnapshotConfiguration()
      configuration.snapshotWidth = 200
      self.web.takeSnapshot(with: configuration) { [weak self] image, _ in
        if let data = image?.jpegData(compressionQuality: 0.82) { self?.finish(["loaded": true, "image": data]) }
        else { self?.finish(["loaded": true, "errors": ["artifact_snapshot_failed"]]) }
      }
    }
  }
  private func finish(_ value: [String: Any]) {
    guard let callback = completion else { return }
    completion = nil; web.stopLoading(); callback(value)
  }
  private func evaluate() {
    guard let script, completion != nil else { return }
    self.script = nil
    // Allow initialization promises and the first render to settle before checking.
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
      guard let self, self.completion != nil else { return }
      // Encode the body so syntax errors are caught inside the inspector.
      guard let encoded = try? JSONSerialization.data(withJSONObject: [script]),
        let arguments = String(data: encoded, encoding: .utf8) else {
        self.finish(["loaded": true, "errors": ["invalid_test_script"]]); return
      }
      let wrapped = """
      (()=>{try{const result=(new Function(...\(arguments)))();
      if(result&&typeof result.then==='function')throw new Error('async_test_script_unsupported: use a synchronous function body');
      if(result===undefined||typeof result==='function'||typeof result==='symbol')throw new Error('invalid_test_result: return JSON-safe checks from a synchronous function body');
      return JSON.stringify({loaded:true,title:document.title,errors:window.__novaPreviewErrors||[],result});}
      catch(e){return JSON.stringify({loaded:true,errors:[...(window.__novaPreviewErrors||[]).slice(0,19),String(e).slice(0,500)]});}})()
      """
      self.web.evaluateJavaScript(wrapped) { [weak self] value, error in
        guard let self else { return }
        if let text = value as? String, text.utf8.count <= 32768, let data = text.data(using: .utf8),
          let result = try? JSONSerialization.jsonObject(with: data) as? [String: Any] { self.finish(result) }
        else { self.finish(["loaded": error == nil, "errors": [error == nil ? "invalid_test_result" : "javascript_evaluation_failed"]]) }
      }
    }
  }
  func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { loaded = true; capturing ? capture() : evaluate() }
  func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { finish(["loaded": false, "errors": ["preview_navigation_failed"]]) }
  func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { finish(["loaded": false, "errors": ["preview_navigation_failed"]]) }
  func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { finish(["loaded": false, "errors": ["preview_process_stopped"]]) }
  func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
    decisionHandler(action.request.url?.scheme == "about" ? .allow : .cancel)
  }
}
