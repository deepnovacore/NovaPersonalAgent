import Flutter
import UIKit
import UniformTypeIdentifiers
import WebKit

/// The agent browser (docs/browser-tools.md): one WKWebView on real websites with
/// the user's own sign-ins. Pages get no native bridge; the page script runs in an
/// isolated content world and is reached only through callAsyncJavaScript.
@MainActor final class BrowserWebHost: NSObject, FlutterStreamHandler, WKNavigationDelegate, WKUIDelegate {
  // Dedicated persistent store, separate from the artifact preview and Safari.
  // ITP stays on; it is the third-party-cookie control WKWebView offers.
  private static let storeID = UUID(uuidString: "6E6F7661-6272-4F77-8365-720000000001")!
  private static var store: WKWebsiteDataStore { WKWebsiteDataStore(forIdentifier: storeID) }
  private static let world = WKContentWorld.world(name: "nova-browser")
  private static let maxResultBytes = 256 * 1024
  private static let maxScriptBytes = 2 * 1024 * 1024
  private static let navigationTimeout: TimeInterval = 20
  private static let committedWait: TimeInterval = 6
  private static let pageTimeout: TimeInterval = 10
  private static let frameInterval: TimeInterval = 1.0 / 3
  private static let frameLongEdge: CGFloat = 720

  private struct Pending {
    let token: Int
    let reply: FlutterResult
    var navigation: WKNavigation?
    var started = false
    var adopting = false
    var from: URL?
  }
  private final class Once { var done = false }

  private let channel: FlutterMethodChannel
  private let frameChannel: FlutterEventChannel
  private var web: WKWebView?
  private var source: String?
  private var name = "", secret = ""
  private var gone = false
  private var loopback = false
  /// Folder behind `nova-file:///workspace/…`, sent with each navigate.
  private var workspaceRoot: URL?
  /// The address the agent asked for last; only it, or a page of NearSide's own,
  /// may open another page of NearSide's own.
  private var requested: URL?
  /// Where the agent's own `back` goes; it lets only that history move through.
  private var returning: URL?
  private var rulesInstalled = false
  private lazy var files = WorkspaceSchemeHandler { [weak self] in self?.workspaceRoot }
  private var pending: Pending?
  private var token = 0
  private var mainStatus: Int?
  private var downloadCancelled = false
  private var takeover = false
  private weak var container: BrowserTakeoverContainer?
  private var sink: FlutterEventSink?
  private var frameTimer: Timer?
  private var capturing = false

  init(registrar: FlutterPluginRegistrar) {
    channel = FlutterMethodChannel(name: "nova/browser/v1", binaryMessenger: registrar.messenger())
    frameChannel = FlutterEventChannel(name: "nova/browser/frames", binaryMessenger: registrar.messenger())
    super.init()
    registrar.register(BrowserViewFactory(host: self), withId: "nova/browser/view")
    frameChannel.setStreamHandler(self)
    channel.setMethodCallHandler { [weak self] call, reply in
      MainActor.assumeIsolated {
        guard let self else { reply(FlutterError(code: "not_open", message: nil, details: nil)); return }
        self.handle(call.method, call.arguments as? [String: Any] ?? [:], reply)
      }
    }
  }

  private static func fail(_ code: String, _ detail: String? = nil) -> FlutterError {
    FlutterError(code: code, message: detail, details: nil)
  }

  private static func number(_ value: Any?) -> Double? {
    guard let value = value as? NSNumber, CFGetTypeID(value) != CFBooleanGetTypeID() else { return nil }
    let number = value.doubleValue
    return number.isFinite && abs(number) <= 1_000_000 ? number : nil
  }

  static func webURL(_ text: String, loopback: Bool = false) -> URL? {
    guard text.count <= 8192, let url = URL(string: text), let scheme = url.scheme?.lowercased() else { return nil }
    if scheme == WorkspaceSchemeHandler.scheme { return WorkspaceSchemeHandler.guestPath(url) == nil ? nil : url }
    guard scheme == "http" || scheme == "https", !localHost(url.host, loopback: loopback) else { return nil }
    return url
  }

  /// The same address once WebKit has spelled it its way: `http://localhost:8000` is asked
  /// for and `http://localhost:8000/` arrives. Scheme and host case, an empty path and a
  /// default port do not count.
  static func sameAddress(_ a: URL?, _ b: URL?) -> Bool {
    guard let a, let b else { return false }
    func key(_ url: URL) -> String? {
      guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
      parts.scheme = parts.scheme?.lowercased()
      parts.host = parts.host?.lowercased()
      if parts.percentEncodedPath.isEmpty, parts.host != nil { parts.percentEncodedPath = "/" }
      if (parts.scheme == "http" && parts.port == 80) || (parts.scheme == "https" && parts.port == 443) { parts.port = nil }
      return parts.string
    }
    return a == b || (key(a).map { $0 == key(b) } ?? false)
  }

  /// A page NearSide made: a workspace file, or (when allowed) a server on this device.
  static func own(_ url: URL?, loopback: Bool) -> Bool {
    guard let url, let scheme = url.scheme?.lowercased() else { return false }
    if scheme == WorkspaceSchemeHandler.scheme { return true }
    guard loopback, scheme == "http" || scheme == "https" else { return false }
    return localHost(url.host, loopback: false) && !localHost(url.host, loopback: true)
  }

  /// True for a host on this device or the local network, judged from its spelling alone (no
  /// DNS, so a public name that resolves to a private address is not caught). IPv6 literals and
  /// numeric spellings other than dotted decimal are refused whole. `loopback` lets `localhost`
  /// and 127.0.0.0/8 through, for tests that serve a page on this device.
  static func localHost(_ host: String?, loopback: Bool = false) -> Bool {
    guard var name = host?.lowercased() else { return true }
    while name.hasSuffix(".") { name.removeLast() }
    if loopback && (name == "::1" || name == "[::1]") { return false }
    if name.isEmpty || name.contains(":") || name.hasPrefix("[") { return true }
    if name == "localhost" || name.hasSuffix(".localhost") { return !loopback }
    if name.hasSuffix(".local") { return true }
    let labels = name.split(separator: ".", omittingEmptySubsequences: false)
    guard let last = labels.last else { return true }
    let hex = last.hasPrefix("0x") && last.dropFirst(2).allSatisfy { $0.isHexDigit }
    if !hex && !(!last.isEmpty && last.allSatisfy { $0.isASCII && $0.isNumber }) { return false }
    let parts = labels.map { $0.count <= 3 && $0.allSatisfy { $0.isASCII && $0.isNumber } ? Int($0) : nil }
    guard parts.count == 4, let a = parts[0], let b = parts[1], !parts.contains(where: { $0 == nil || $0! > 255 }) else { return true }
    if a == 127 { return !loopback }
    return a == 0 || a == 10 || a >= 224 || (a == 100 && (64...127).contains(b)) || (a == 169 && b == 254)
      || (a == 172 && (16...31).contains(b)) || (a == 192 && (b == 168 || b == 0)) || (a == 198 && (18...19).contains(b))
  }

  private func handle(_ method: String, _ args: [String: Any], _ reply: @escaping FlutterResult) {
    switch method {
    case "open":
      guard let script = args["page_script"] as? String, !script.isEmpty, script.utf8.count <= Self.maxScriptBytes else {
        reply(Self.fail("invalid_argument")); return
      }
      loopback = args["allow_loopback"] as? Bool ?? false
      open(script); reply(nil)
    case "close": close(); reply(nil)
    // Page-script input runs to completion within one call; nothing is ever queued here.
    case "cancel_input": reply(nil)
    case "sites": sites(reply)
    case "clear_site":
      let host = args["host"]
      if host == nil || host is NSNull { clear(nil, reply); return }
      guard let text = (host as? String)?.lowercased(), !text.isEmpty, text.count <= 253,
        text.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "." || $0 == "-") }) else {
        reply(Self.fail("invalid_argument")); return
      }
      clear(text, reply)
    case "set_takeover":
      guard let active = args["active"] as? Bool else { reply(Self.fail("invalid_argument")); return }
      guard web != nil else { reply(Self.fail("not_open")); return }
      takeover = active; place(); reply(nil)
    case "navigate":
      guard let text = args["url"] as? String, let url = Self.webURL(text, loopback: loopback) else { reply(Self.fail("invalid_argument")); return }
      guard let web else { reply(Self.fail("not_open")); return }
      guard pending == nil else { reply(Self.fail("busy")); return }
      let root = args["workspace_root"] as? String
      // Websites reach this device only once the rules that stop them are in place.
      Self.withLoopbackRules { [weak self] rules in
        guard let self, self.web === web else { reply(Self.fail("not_open")); return }
        guard let rules else { reply(Self.fail("unavailable", "loopback_rules")); return }
        if !self.rulesInstalled { web.configuration.userContentController.add(rules); self.rulesInstalled = true }
        guard self.pending == nil else { reply(Self.fail("busy")); return }
        // Set or cleared on every navigate: a session without a workspace serves none.
        self.workspaceRoot = root.flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true) }
        self.requested = url
        self.gone = false
        self.place()
        self.begin(reply, web.load(URLRequest(url: url)))
      }
    case "back", "state", "page", "tap", "insert_text", "key", "scroll":
      guard let web else { reply(Self.fail("not_open")); return }
      guard !gone else { reply(Self.fail("renderer_gone")); return }
      act(method, args, web, reply)
    default: reply(FlutterMethodNotImplemented)
    }
  }

  private func act(_ method: String, _ args: [String: Any], _ web: WKWebView, _ reply: @escaping FlutterResult) {
    switch method {
    case "back":
      guard pending == nil else { reply(Self.fail("busy")); return }
      guard web.canGoBack else { reply(result(loaded: false, error: "no_history")); return }
      // Read before the move: a page served from the cache changes the address at once.
      let from = web.url
      // Going back is the agent's own load, like navigate: a workspace page left for a
      // website comes back, though the website could never have linked to it. Only a
      // history move to that address counts, never a link or a redirect to it.
      returning = web.backForwardList.backItem?.url
      guard let move = web.goBack() else { returning = nil; reply(result(loaded: false, error: "no_history")); return }
      begin(reply, move, from: from)
    case "state":
      reply(["url": web.url?.absoluteString ?? "", "title": web.title ?? "", "loading": web.isLoading, "can_go_back": web.canGoBack])
    case "page":
      guard let function = args["function"] as? String, Self.validFunction(function),
        let json = args["args_json"] as? String, json.utf8.count <= Self.maxResultBytes,
        let data = json.data(using: .utf8), (try? JSONSerialization.jsonObject(with: data)) is [Any] else {
        reply(Self.fail("invalid_argument")); return
      }
      call(function, json, reply)
    case "tap":
      guard let x = Self.number(args["x"]), let y = Self.number(args["y"]) else { reply(Self.fail("invalid_argument")); return }
      input("dispatchTap", [x, y], reply)
    case "insert_text":
      guard let text = args["text"] as? String, text.count <= 20000 else { reply(Self.fail("invalid_argument")); return }
      input("insertText", [text], reply)
    case "key":
      guard let name = args["name"] as? String, ["enter", "backspace", "tab"].contains(name) else { reply(Self.fail("invalid_argument")); return }
      input("key", [name], reply)
    default:
      guard let x = Self.number(args["x"]), let y = Self.number(args["y"]),
        let dx = Self.number(args["dx"]), let dy = Self.number(args["dy"]) else { reply(Self.fail("invalid_argument")); return }
      input("scrollBy", [x, y, dx, dy], reply)
    }
  }

  static func validFunction(_ name: String) -> Bool {
    guard let first = name.first, first.isASCII, first.isLetter, name.count <= 64 else { return false }
    return name.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_") }
  }

  // iOS has no public touch or key injection: the page script dispatches untrusted DOM events.
  private func input(_ function: String, _ args: [Any], _ reply: @escaping FlutterResult) {
    guard let data = try? JSONSerialization.data(withJSONObject: args), let json = String(data: data, encoding: .utf8) else {
      reply(Self.fail("invalid_argument")); return
    }
    call(function, json) { value in reply(value is FlutterError ? value : nil) }
  }

  // MARK: Lifecycle

  private func open(_ script: String) {
    if web == nil {
      let configuration = WKWebViewConfiguration()
      configuration.websiteDataStore = Self.store
      configuration.setURLSchemeHandler(files, forURLScheme: WorkspaceSchemeHandler.scheme)
      configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
      configuration.preferences.isFraudulentWebsiteWarningEnabled = true
      configuration.allowsInlineMediaPlayback = true
      configuration.mediaTypesRequiringUserActionForPlayback = .all
      configuration.dataDetectorTypes = []
      let created = WKWebView(frame: .zero, configuration: configuration)
      created.navigationDelegate = self
      created.uiDelegate = self
      created.allowsLinkPreview = false
      created.allowsBackForwardNavigationGestures = false
      created.isInspectable = false
      created.scrollView.contentInsetAdjustmentBehavior = .never
      rulesInstalled = false
      Self.withLoopbackRules { _ in }  // compile early; navigate installs them
      web = created
      gone = false
    }
    if source != script, let web {
      source = script
      name = "_" + UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(16).lowercased()
      secret = UUID().uuidString
      let boot = Self.bootstrap(script, name: name, secret: secret)
      let controller = web.configuration.userContentController
      controller.removeAllUserScripts()
      controller.addUserScript(WKUserScript(source: boot, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: Self.world))
      // The current document predates this script; later documents get it at start.
      web.evaluateJavaScript(boot, in: nil, in: Self.world) { _ in }
    }
    place()
    updateFrames()
  }

  /// Calls the page-script function expression with the per-open name and secret.
  /// Frames cross-origin with the top document return before running it.
  static func bootstrap(_ script: String, name: String, secret: String) -> String {
    let arguments = (try? JSONSerialization.data(withJSONObject: [name, secret])).flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
    return """
    (function(){try{if(window!==window.top&&window.top.location.origin!==location.origin)return;}catch(e){return;}
    (\(script)
    ).apply(null,\(arguments));})();
    """
  }

  private func close() {
    finishPending(error: "closed")
    workspaceRoot = nil
    requested = nil; returning = nil
    guard let web else { return }
    web.stopLoading()
    web.navigationDelegate = nil
    web.uiDelegate = nil
    web.configuration.userContentController.removeAllUserScripts()
    web.removeFromSuperview()
    self.web = nil
    source = nil
    gone = false
    takeover = false
    capturing = false
    updateFrames()
  }

  // MARK: Surfaces

  /// Hidden surface: the web view is the bottom-most subview of the app window,
  /// full window size, under Flutter's opaque root view. It stays in a window and
  /// unhidden, so WebKit keeps timers, rendering and lazy loading running (an
  /// alpha-0 or detached view can be throttled and snapshots blank), while the
  /// user cannot see it, touch it or reach it through VoiceOver. takeSnapshot
  /// renders the web content itself, so being covered does not affect frames.
  private func place() {
    guard let web else { return }
    if takeover, let container, container.window != nil {
      if web.superview !== container {
        web.removeFromSuperview()
        container.addSubview(web)
      }
      web.frame = container.bounds
      web.autoresizingMask = [.flexibleWidth, .flexibleHeight]
      web.isUserInteractionEnabled = true
      web.accessibilityElementsHidden = false
      return
    }
    guard let window = Self.window() else { return }
    if web.superview !== window {
      web.removeFromSuperview()
      window.insertSubview(web, at: 0)
    } else if window.subviews.first !== web {
      window.sendSubviewToBack(web)
    }
    web.frame = window.bounds
    web.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    web.isUserInteractionEnabled = false
    web.accessibilityElementsHidden = true
    if web.isFirstResponder || web.scrollView.isFirstResponder { web.endEditing(true) }
  }

  private static func window() -> UIWindow? {
    let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
      .sorted { ($0.activationState == .foregroundActive ? 0 : 1) < ($1.activationState == .foregroundActive ? 0 : 1) }
      .flatMap(\.windows)
    return windows.first { $0.isKeyWindow } ?? windows.first
  }

  /// Either order works: a container that appears while takeover is on adopts
  /// the web view; one that leaves the window hands it back to the hidden surface.
  fileprivate func containerMoved(_ moved: BrowserTakeoverContainer) {
    if moved.window != nil { container = moved }
    else if container === moved, web?.superview === moved { container = nil }
    place()
  }

  // MARK: Navigation

  private func begin(_ reply: @escaping FlutterResult, _ navigation: WKNavigation?, from: URL? = nil) {
    token += 1
    let current = token
    downloadCancelled = false
    pending = Pending(token: current, reply: reply, navigation: navigation, from: from ?? web?.url)
    DispatchQueue.main.asyncAfter(deadline: .now() + Self.navigationTimeout) { [weak self] in
      MainActor.assumeIsolated {
        guard let self, self.pending?.token == current else { return }
        self.finishPending(error: "timeout")
        self.web?.stopLoading()
      }
    }
    // Same-document navigations (fragment, history.pushState entries) never start a load.
    DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
      MainActor.assumeIsolated {
        guard let self, let pending = self.pending, pending.token == current, !pending.started, !(self.web?.isLoading ?? false) else { return }
        self.finishPending(error: nil)
      }
    }
  }

  private func result(loaded: Bool, error: String?) -> [String: Any] {
    var value: [String: Any] = ["url": web?.url?.absoluteString ?? "", "title": web?.title ?? "", "loaded": loaded]
    if let mainStatus { value["http_status"] = mainStatus }
    if let error { value["error"] = error }
    if loaded, web?.isLoading == true { value["loading"] = true }
    return value
  }

  private func finishPending(error: String?) {
    guard let done = pending else { return }
    pending = nil
    // An issued load that never reached a policy decision leaves no permission behind.
    requested = nil; returning = nil
    done.reply(result(loaded: error == nil, error: error))
  }

  private static func errorCode(_ error: Error) -> String {
    let error = error as NSError
    if error.domain == NSURLErrorDomain {
      switch error.code {
      case NSURLErrorServerCertificateUntrusted, NSURLErrorServerCertificateHasBadDate, NSURLErrorServerCertificateHasUnknownRoot,
        NSURLErrorServerCertificateNotYetValid, NSURLErrorClientCertificateRejected, NSURLErrorClientCertificateRequired,
        NSURLErrorSecureConnectionFailed: return "tls_error"
      case NSURLErrorCannotFindHost, NSURLErrorDNSLookupFailed: return "name_not_resolved"
      case NSURLErrorNotConnectedToInternet: return "offline"
      case NSURLErrorTimedOut: return "timed_out"
      case NSURLErrorAppTransportSecurityRequiresSecureConnection: return "insecure_blocked"
      default: return "load_failed:\(error.code)"
      }
    }
    if error.domain == WKError.errorDomain || error.domain == "WebKitErrorDomain" { return "policy_cancelled:\(error.code)" }
    return "load_failed:\(error.code)"
  }

  nonisolated func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
    MainActor.assumeIsolated {
      guard webView === web else { return }
      mainStatus = nil
      if pending?.adopting == true { pending?.navigation = navigation; pending?.adopting = false }
      if let current = pending?.navigation, current === navigation { pending?.started = true }
    }
  }

  // A committed page is usable while late resources still load; some pages never finish.
  nonisolated func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
    MainActor.assumeIsolated {
      guard webView === web, let waiting = pending, let current = waiting.navigation, current === navigation else { return }
      let token = waiting.token
      DispatchQueue.main.asyncAfter(deadline: .now() + Self.committedWait) { [weak self] in
        MainActor.assumeIsolated {
          guard let self, self.pending?.token == token else { return }
          self.finishPending(error: nil)
        }
      }
    }
  }

  nonisolated func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
    MainActor.assumeIsolated {
      guard webView === web, let current = pending?.navigation, current === navigation else { return }
      finishPending(error: nil)
    }
  }

  nonisolated func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
    MainActor.assumeIsolated { failed(webView, navigation, error) }
  }

  nonisolated func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
    MainActor.assumeIsolated { failed(webView, navigation, error) }
  }

  private func failed(_ webView: WKWebView, _ navigation: WKNavigation?, _ error: Error) {
    guard webView === web, let pending, let current = pending.navigation, current === navigation else { return }
    let ns = error as NSError
    if downloadCancelled { finishPending(error: "download_cancelled"); return }
    guard ns.domain == NSURLErrorDomain, ns.code == NSURLErrorCancelled else {
      finishPending(error: Self.errorCode(error)); return
    }
    // A page-initiated navigation replaced ours: follow the one that starts next.
    self.pending?.adopting = true
    let current2 = pending.token
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
      MainActor.assumeIsolated {
        guard let self, let pending = self.pending, pending.token == current2, pending.adopting, !(self.web?.isLoading ?? false) else { return }
        // History moves served from the page cache report a cancelled load although the page changed.
        self.finishPending(error: self.web?.url != pending.from ? nil : "cancelled")
      }
    }
  }

  nonisolated func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
    MainActor.assumeIsolated {
      guard webView === web else { return }
      gone = true
      requested = nil; returning = nil
      if let done = pending { pending = nil; done.reply(Self.fail("renderer_gone")) }
    }
  }

  nonisolated func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
    MainActor.assumeIsolated {
      let scheme = action.request.url?.scheme?.lowercased() ?? ""
      if action.shouldPerformDownload { decisionHandler(.cancel); return }
      // Only web schemes load at top level; nothing is ever handed to the OS. Redirects come
      // through here too, so no frame is sent to this device or the local network.
      let url = action.request.url
      if action.targetFrame?.isMainFrame == false, scheme == WorkspaceSchemeHandler.scheme || (url.map { !Self.own($0, loopback: false) && Self.own($0, loopback: true) } ?? false) {
        // No frame inside a page loads the workspace or this device, whoever embeds it.
        decisionHandler(.cancel)
      } else if Self.own(url, loopback: loopback) {
        // Only the agent, or a page of NearSide's own, opens NearSide's own pages; a website
        // never reaches them by a link or a redirect.
        // A frame inside a page is judged by the document that started the load, not by
        // the top page it happens to sit in.
        // Authority comes from the document that started the navigation, whichever frame it
        // targets; a public iframe in a workspace page cannot borrow the page's. Only the
        // load the agent's tool issued is allowed by address, and only into the main frame.
        let from = action.sourceFrame.request.url
        // A nil target frame is a new window, never the main frame.
        let main = action.targetFrame?.isMainFrame == true
        let issued = main && Self.sameAddress(url, requested)
        let back = main && action.navigationType == .backForward && Self.sameAddress(url, returning)
        let ok = issued || back || Self.own(from, loopback: loopback)
        if issued { requested = nil }
        if back { returning = nil }
        decisionHandler(ok ? .allow : .cancel)
      } else if scheme == "http" || scheme == "https" {
        decisionHandler(Self.localHost(url?.host, loopback: false) ? .cancel : .allow)
      } else if action.targetFrame?.isMainFrame ?? true {
        decisionHandler(.cancel)
      } else {
        decisionHandler(["about", "data", "blob"].contains(scheme) ? .allow : .cancel)
      }
    }
  }

  nonisolated func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse, decisionHandler: @escaping @MainActor (WKNavigationResponsePolicy) -> Void) {
    MainActor.assumeIsolated {
      if response.isForMainFrame {
        mainStatus = (response.response as? HTTPURLResponse)?.statusCode
        if !response.canShowMIMEType { downloadCancelled = true; decisionHandler(.cancel); return }
      }
      decisionHandler(response.canShowMIMEType ? .allow : .cancel)
    }
  }

  // Certificate failures fail the load (default handling); HTTP auth prompts are refused.
  nonisolated func webView(_ webView: WKWebView, didReceive challenge: URLAuthenticationChallenge,
    completionHandler: @escaping @MainActor (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
    MainActor.assumeIsolated {
      let method = challenge.protectionSpace.authenticationMethod
      if method == NSURLAuthenticationMethodServerTrust || method == NSURLAuthenticationMethodClientCertificate {
        completionHandler(.performDefaultHandling, nil)
      } else {
        completionHandler(.cancelAuthenticationChallenge, nil)
      }
    }
  }

  // MARK: UI delegate

  // WebKit's popup blocker only calls this for user-gesture popups when
  // javaScriptCanOpenWindowsAutomatically is false; they load in this view.
  nonisolated func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
    for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
    MainActor.assumeIsolated {
      if let url = action.request.url, Self.webURL(url.absoluteString, loopback: loopback) != nil,
        !Self.own(url, loopback: loopback) || (Self.own(webView.url, loopback: loopback) && Self.own(action.sourceFrame.request.url, loopback: loopback)) {
        webView.load(action.request)
      }
      return nil
    }
  }

  nonisolated func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
    initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor () -> Void) {
    MainActor.assumeIsolated { completionHandler() }
  }

  nonisolated func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
    initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor (Bool) -> Void) {
    MainActor.assumeIsolated { completionHandler(false) }
  }

  nonisolated func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?,
    initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor (String?) -> Void) {
    MainActor.assumeIsolated { completionHandler(nil) }
  }

  nonisolated func webView(_ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin, initiatedByFrame frame: WKFrameInfo,
    type: WKMediaCaptureType, decisionHandler: @escaping @MainActor (WKPermissionDecision) -> Void) {
    MainActor.assumeIsolated { decisionHandler(.deny) }
  }

  nonisolated func webView(_ webView: WKWebView, requestDeviceOrientationAndMotionPermissionFor origin: WKSecurityOrigin,
    initiatedByFrame frame: WKFrameInfo, decisionHandler: @escaping @MainActor (WKPermissionDecision) -> Void) {
    MainActor.assumeIsolated { decisionHandler(.deny) }
  }

  // MARK: Page script

  private static let callBody = """
  const g = window[n];
  const api = typeof g === 'function' ? g(s) : undefined;
  if (!api || typeof api !== 'object') return {k: 'missing'};
  if (!Object.prototype.hasOwnProperty.call(api, f) || typeof api[f] !== 'function') return {k: 'unknown'};
  const r = api[f].apply(null, JSON.parse(a));
  const j = JSON.stringify(r === undefined ? null : r);
  if (typeof j !== 'string') return {k: 'ok', j: 'null'};
  if (j.length > \(maxResultBytes)) return {k: 'big'};
  return {k: 'ok', j: j};
  """

  /// iOS zooms the page when a field with small text takes focus. On the hidden
  /// surface that shrinks the viewport the script measures, so undo it.
  private func unzoom() {
    guard let scroll = web?.scrollView, !takeover else { return }
    if abs(scroll.zoomScale - scroll.minimumZoomScale) > 0.01 {
      scroll.setZoomScale(scroll.minimumZoomScale, animated: false)
    }
  }

  private func call(_ function: String, _ json: String, _ reply: @escaping FlutterResult) {
    guard let web else { reply(Self.fail("not_open")); return }
    unzoom()
    let once = Once()
    DispatchQueue.main.asyncAfter(deadline: .now() + Self.pageTimeout) {
      MainActor.assumeIsolated {
        guard !once.done else { return }
        once.done = true; reply(Self.fail("script_timeout"))
      }
    }
    web.callAsyncJavaScript(Self.callBody, arguments: ["n": name, "s": secret, "f": function, "a": json], in: nil, in: Self.world) { [weak self] outcome in
      MainActor.assumeIsolated {
        guard !once.done else { return }
        once.done = true
        guard let self else { reply(Self.fail("not_open")); return }
        if self.gone { reply(Self.fail("renderer_gone")); return }
        switch outcome {
        case .failure(let error):
          let ns = error as NSError
          reply(Self.fail(ns.domain == WKError.errorDomain && ns.code == WKError.javaScriptExceptionOccurred.rawValue ? "script_error" : "script_unavailable"))
        case .success(let value):
          guard let map = value as? [String: Any], let kind = map["k"] as? String else { reply(Self.fail("script_error")); return }
          switch kind {
          case "missing": reply(Self.fail("script_unavailable"))
          case "unknown": reply(Self.fail("invalid_argument", "unknown_function"))
          case "big": reply(Self.fail("result_too_large"))
          default:
            guard let text = map["j"] as? String else { reply(Self.fail("script_error")); return }
            reply(text.utf8.count > Self.maxResultBytes ? Self.fail("result_too_large") : text)
          }
        }
      }
    }
  }

  // MARK: Sites

  private func sites(_ reply: @escaping FlutterResult) {
    Self.store.fetchDataRecords(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes()) { records in
      reply(Array(Set(records.map { $0.displayName.lowercased() }.filter { !$0.isEmpty })).sorted())
    }
  }

  static func matches(_ record: String, _ host: String) -> Bool {
    let record = record.lowercased()
    return record == host || host.hasSuffix("." + record) || record.hasSuffix("." + host)
  }

  private func clear(_ host: String?, _ reply: @escaping FlutterResult) {
    let store = Self.store
    let types = WKWebsiteDataStore.allWebsiteDataTypes()
    guard let host else {
      store.removeData(ofTypes: types, modifiedSince: .distantPast) { reply(nil) }
      return
    }
    store.fetchDataRecords(ofTypes: types) { records in
      let matching = records.filter { Self.matches($0.displayName, host) }
      store.removeData(ofTypes: types, for: matching) { reply(nil) }
    }
  }

  // MARK: Frames

  nonisolated func onListen(withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink) -> FlutterError? {
    MainActor.assumeIsolated { sink = events; updateFrames() }
    return nil
  }

  nonisolated func onCancel(withArguments arguments: Any?) -> FlutterError? {
    MainActor.assumeIsolated { sink = nil; updateFrames() }
    return nil
  }

  private func updateFrames() {
    if sink != nil, web != nil {
      guard frameTimer == nil else { return }
      frameTimer = Timer.scheduledTimer(withTimeInterval: Self.frameInterval, repeats: true) { [weak self] _ in
        MainActor.assumeIsolated { self?.tick() }
      }
    } else {
      frameTimer?.invalidate(); frameTimer = nil
    }
  }

  private func tick() {
    guard let web, sink != nil, !takeover, !gone, !capturing, UIApplication.shared.applicationState == .active else { return }
    if web.window == nil { place() }
    let size = web.bounds.size
    guard size.width > 1, size.height > 1 else { return }
    let scale = web.window?.screen.scale ?? 2
    let longEdge = max(size.width, size.height) * scale
    let factor = min(1, Self.frameLongEdge / longEdge)
    let configuration = WKSnapshotConfiguration()
    configuration.rect = web.bounds
    // snapshotWidth is in points; the image is rendered at the screen scale.
    configuration.snapshotWidth = NSNumber(value: Double(floor(size.width * scale * factor) / scale))
    capturing = true
    web.takeSnapshot(with: configuration) { [weak self] image, _ in
      MainActor.assumeIsolated {
        guard let self else { return }
        guard let image, self.sink != nil, !self.takeover else { self.capturing = false; return }
        DispatchQueue.global(qos: .utility).async {
          let jpeg = image.jpegData(compressionQuality: 0.6)
          let width = Int((image.size.width * image.scale).rounded()), height = Int((image.size.height * image.scale).rounded())
          DispatchQueue.main.async {
            MainActor.assumeIsolated {
              self.capturing = false
              guard let jpeg, let sink = self.sink, !self.takeover, self.web != nil else { return }
              sink(["jpeg": FlutterStandardTypedData(bytes: jpeg), "width": width, "height": height])
            }
          }
        }
      }
    }
  }
}

/// Platform view `nova/browser/view`: an empty container that holds the shared
/// web view while takeover is on.
final class BrowserTakeoverContainer: UIView {
  fileprivate weak var host: BrowserWebHost?
  override func didMoveToWindow() {
    super.didMoveToWindow()
    host?.containerMoved(self)
  }
}

private final class BrowserPlatformView: NSObject, FlutterPlatformView {
  private let container: BrowserTakeoverContainer
  init(_ container: BrowserTakeoverContainer) { self.container = container }
  func view() -> UIView { container }
}

private final class BrowserViewFactory: NSObject, FlutterPlatformViewFactory {
  private weak var host: BrowserWebHost?
  init(host: BrowserWebHost) { self.host = host }
  func create(withFrame frame: CGRect, viewIdentifier viewId: Int64, arguments args: Any?) -> FlutterPlatformView {
    MainActor.assumeIsolated {
      let container = BrowserTakeoverContainer(frame: frame)
      container.backgroundColor = .systemBackground
      container.host = host
      return BrowserPlatformView(container)
    }
  }
}

extension BrowserWebHost {
  /// Top URLs whose own loads may reach this device: http(s), no userinfo, the host is
  /// loopback exactly, then an optional port and the end of the authority. Anchored so
  /// `https://localhost:x@evil.com/` (colon inside userinfo) cannot match.
  static let loopbackExemptions: [String] = {
    let hosts = [#"localhost\.?"#, #"[a-z0-9.-]+\.localhost\.?"#, #"127\.[0-9]+\.[0-9]+\.[0-9]+\.?"#, #"\[::1\]"#]
    let ends = [#"[/?#]"#, "$", #":[0-9]+[/?#]"#, #":[0-9]+$"#]
    return hosts.flatMap { host in ends.map { "^https?://\(host)\($0)" } }
  }()

  /// Websites never reach a server on this device: requests to it are blocked unless the
  /// top page is itself one of NearSide's own. (Navigations are judged in decidePolicyFor.)
  private static var loopbackRules: WKContentRuleList?
  private static var loopbackWaiting: [(WKContentRuleList?) -> Void]?

  /// Calls back with the compiled rules, or nil when WebKit could not compile them (then no
  /// page loads, rather than one without them). A failure is retried on the next call.
  static func withLoopbackRules(_ use: @escaping (WKContentRuleList?) -> Void) {
    if let rules = loopbackRules { use(rules); return }
    if loopbackWaiting != nil { loopbackWaiting!.append(use); return }
    loopbackWaiting = [use]
    // WebKit's rule regexes have no alternation, so each spelling is its own pattern. These
    // block wide (any userinfo before a loopback host still blocks).
    let hosts = [
      #"^[a-z]+://localhost\.?[:/?#]"#,
      #"^[a-z]+://[^/?#]*[.@]localhost\.?[:/?#]"#,
      #"^[a-z]+://127\.[0-9]+\.[0-9]+\.[0-9]+\.?[:/?#]"#,
      #"^[a-z]+://[^/?#]*@127\.[0-9]+\.[0-9]+\.[0-9]+\.?[:/?#]"#,
      #"^[a-z]+://[^/?#]*\[::1\]"#,
      // Every spelling of ::1 and ::, and any IPv4-mapped address ([::ffff:127.0.0.1],
      // [::ffff:7f00:1], [0:0:0:0:0:ffff:7f00:1]); and 0.0.0.0.
      #"^[a-z]+://[^/?#]*\[[0:]*1?\]"#,
      #"^[a-z]+://[^/?#]*\[[0-9a-f:]*:ffff:"#,
      #"^[a-z]+://0\.0\.0\.0\.?[:/?#]"#,
      #"^[a-z]+://[^/?#]*@0\.0\.0\.0\.?[:/?#]"#,
    ]
    let unless = loopbackExemptions + ["^nova-file:"]
    // nova-file requests carry no frame to the scheme handler, so no child frame may load
    // them at all: a public iframe cannot read the workspace. This also stops a workspace
    // page's own iframes from loading nova-file; its main-frame subresources still load.
    let workspaceRule: [String: Any] = ["trigger": ["url-filter": "^nova-file:", "load-context": ["child-frame"]], "action": ["type": "block"]]
    // The top page's exemption covers its own loads only: anything a frame inside it asks for
    // is blocked, so a public iframe in a workspace page cannot reach this device.
    let rules = hosts.flatMap { host -> [[String: Any]] in [
      ["trigger": ["url-filter": host, "unless-top-url": unless, "load-context": ["top-frame"]], "action": ["type": "block"]],
      ["trigger": ["url-filter": host, "load-context": ["child-frame"]], "action": ["type": "block"]],
    ] } + [workspaceRule]
    let json = (try? JSONSerialization.data(withJSONObject: rules)).flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
    WKContentRuleListStore.default().compileContentRuleList(forIdentifier: "nova-browser-loopback-v5", encodedContentRuleList: json) { list, _ in
      MainActor.assumeIsolated {
        let waiting = loopbackWaiting ?? []
        loopbackWaiting = nil
        loopbackRules = list
        waiting.forEach { $0(list) }
      }
    }
  }
}

/// Serves `nova-file:///workspace/<path>` from the agent workspace, read-only, to pages that
/// are themselves workspace pages; a website cannot embed or fetch a workspace file.
final class WorkspaceSchemeHandler: NSObject, WKURLSchemeHandler {
  static let scheme = "nova-file"
  private static let maxBytes = 32 * 1024 * 1024
  private let root: @MainActor () -> URL?
  init(root: @escaping @MainActor () -> URL?) { self.root = root }

  /// The path below /workspace, or nil for anything outside it or with dot segments.
  static func guestPath(_ url: URL) -> [String]? {
    guard url.scheme?.lowercased() == scheme, (url.host ?? "").isEmpty, url.user == nil, url.query == nil else { return nil }
    let parts = url.path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
    guard parts.first == "workspace", parts.allSatisfy(validComponent) else { return nil }
    return Array(parts.dropFirst())
  }

  /// A component is a filesystem name: non-empty, not a dot segment, and free of `/` and NUL.
  /// Foundation decodes `%00`, and openat would read the name only up to the NUL.
  static func validComponent(_ name: String) -> Bool {
    !name.isEmpty && name != "." && name != ".." && !name.utf8.contains(where: { $0 == 0 || $0 == 0x2f })
  }

  /// The same directory URL with exactly one trailing slash on its encoded path, or nil when
  /// it already has one. (`URL.path` drops the slash, so it cannot be asked.)
  static func slashed(_ url: URL) -> URL? {
    guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false),
      !components.percentEncodedPath.hasSuffix("/") else { return nil }
    components.percentEncodedPath += "/"
    return components.url
  }

  func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
    let request = task.request
    guard let url = request.url, let parts = Self.guestPath(url),
      request.mainDocumentURL?.scheme?.lowercased() == Self.scheme,
      let base = root()?.resolvingSymlinksInPath().standardizedFileURL else {
      return task.didFailWithError(URLError(.fileDoesNotExist))
    }
    // Walk from the workspace root one component at a time through held descriptors, never
    // following a link, so a path component swapped after the check cannot lead out of it.
    guard let opened = Self.open(base: base, parts: parts) else {
      let missing = HTTPURLResponse(url: url, statusCode: 404, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "text/plain"])!
      task.didReceive(missing); task.didReceive(Data("Not found".utf8)); task.didFinish(); return
    }
    if opened.directory, let target = Self.slashed(url) {
      // Relative assets of site/index.html must resolve against site/, so move the document
      // to the slashed address before rendering it.
      close(opened.fd)
      let attribute = target.absoluteString.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "\"", with: "&quot;")
        .replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "'", with: "&#39;")
      let page = "<!doctype html><meta charset=utf-8><meta http-equiv=refresh content=\"0;url=\(attribute)\">"
      let data = Data(page.utf8)
      let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
        headerFields: ["Content-Type": "text/html; charset=utf-8", "Content-Length": String(data.count), "Cache-Control": "no-store"])!
      task.didReceive(response); task.didReceive(data); task.didFinish(); return
    }
    guard let data = Self.read(opened.fd) else {
      let missing = HTTPURLResponse(url: url, statusCode: 404, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "text/plain"])!
      task.didReceive(missing); task.didReceive(Data("Not found".utf8)); task.didFinish(); return
    }
    let type = UTType(filenameExtension: (opened.name as NSString).pathExtension)?.preferredMIMEType ?? "application/octet-stream"
    let mime = type.hasPrefix("text/") || type == "application/javascript" ? "\(type); charset=utf-8" : type
    let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
      headerFields: ["Content-Type": mime, "Content-Length": String(data.count), "Cache-Control": "no-store"])!
    task.didReceive(response); task.didReceive(data); task.didFinish()
  }

  /// Opens `parts` below `base` with openat and O_NOFOLLOW at every step. O_NONBLOCK keeps a
  /// FIFO without a writer from hanging the open. Returns the descriptor of a regular file
  /// (a directory resolves to its index.html, reported with `directory`), or nil.
  private static func open(base: URL, parts: [String]) -> (fd: Int32, directory: Bool, name: String)? {
    guard parts.allSatisfy(validComponent) else { return nil }
    var dir = Darwin.open(base.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
    guard dir >= 0 else { return nil }
    let flags = O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC
    for part in parts.dropLast() {
      let next = openat(dir, part, flags | O_DIRECTORY)
      close(dir)
      guard next >= 0 else { return nil }
      dir = next
    }
    guard let last = parts.last else {
      // The workspace root itself.
      let index = openat(dir, "index.html", flags); close(dir)
      return index >= 0 ? (index, true, "index.html") : nil
    }
    let fd = openat(dir, last, flags)
    guard fd >= 0 else { close(dir); return nil }
    var info = stat()
    guard fstat(fd, &info) == 0 else { close(fd); close(dir); return nil }
    if (info.st_mode & S_IFMT) == S_IFDIR {
      close(dir)
      let index = openat(fd, "index.html", flags); close(fd)
      return index >= 0 ? (index, true, "index.html") : nil
    }
    close(dir)
    if (info.st_mode & S_IFMT) == S_IFREG { return (fd, false, last) }
    close(fd)
    return nil
  }

  /// Reads an opened regular file in chunks, failing once it passes maxBytes (a file that
  /// grows while being read cannot exceed the limit); closes the descriptor.
  private static func read(_ fd: Int32) -> Data? {
    defer { close(fd) }
    var info = stat()
    guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, Int(info.st_size) <= maxBytes else { return nil }
    var data = Data()
    var chunk = [UInt8](repeating: 0, count: 64 * 1024)
    while true {
      let n = chunk.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
      if n < 0 { if errno == EINTR || errno == EAGAIN { continue }; return nil }
      if n == 0 { return data }
      if n > maxBytes - data.count { return nil }
      data.append(contentsOf: chunk[0..<n])
    }
  }

  func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {}
}
