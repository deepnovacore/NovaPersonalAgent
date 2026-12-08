import Flutter
import UIKit
import SafariServices
import UserNotifications
import LocalAuthentication
import nova_local_ai
#if NOVA_WORKSPACE_ACCEPTANCE
import Network
#endif

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate, SFSafariViewControllerDelegate {
  private var chatGptBrowser: SFSafariViewController?
  private var chatGptBrowserChannel: FlutterMethodChannel?
  private var localAgent: AnyObject?
  private var scopeObserver: NSObjectProtocol?
  private var spaceTools: NovaSpaceTools?
  private var workspace: NovaWorkspaceBridge?
  private var artifactHost: ArtifactWebHost?
  private var browserHost: BrowserWebHost?
  private var scheduleOpened: FlutterMethodChannel?
  private var localAuth: FlutterMethodChannel?
  #if NOVA_WORKSPACE_ACCEPTANCE
  private var acceptanceNetwork: FlutterMethodChannel?
  #endif
  func safariViewControllerDidFinish(_ controller: SFSafariViewController) {
    chatGptBrowser = nil
    chatGptBrowserChannel?.invokeMethod("closed", arguments:nil)
  }
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    #if NOVA_WORKSPACE_ACCEPTANCE
    application.isIdleTimerDisabled = true
    DispatchQueue.main.asyncAfter(deadline: .now() + 600) { application.isIdleTimerDisabled = false }
    #endif
    // A device self-test (lib/voice/voice_self_test.dart) runs unattended: keep the screen on
    // so auto-lock does not suspend it while the model loads. Debug and profile builds only
    // (NOVA_SELFTEST), as the self-test itself never runs in release.
    #if NOVA_SELFTEST
    if let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first,
       FileManager.default.fileExists(atPath: documents.appendingPathComponent("selftest/run").path) {
      application.isIdleTimerDisabled = true
      DispatchQueue.main.asyncAfter(deadline: .now() + 600) { application.isIdleTimerDisabled = false }
    }
    #endif
    NovaScheduleBridge.register()
    UNUserNotificationCenter.current().delegate = self
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  override func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
    NovaSpacePush.shared.registered(deviceToken)
    super.application(application, didRegisterForRemoteNotificationsWithDeviceToken: deviceToken)
  }
  override func application(_ application: UIApplication, didReceiveRemoteNotification userInfo: [AnyHashable: Any], fetchCompletionHandler completionHandler: @escaping (UIBackgroundFetchResult) -> Void) {
    NovaSpacePush.shared.wake(completionHandler)
  }
  // A reminder the user set rings with Nova on screen too; anything else is as before.
  override func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification, withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
    // A scheduled task's "time's up" shares the prefix: only the to-do's own reminder (it carries nova_todo) rings here.
    if notification.request.identifier.hasPrefix(NovaReminders.prefix), notification.request.content.userInfo["nova_todo"] is String {
      completionHandler([.banner, .list, .sound])
      return
    }
    super.userNotificationCenter(center, willPresent: notification, withCompletionHandler: completionHandler)
  }
  override func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse, withCompletionHandler completionHandler: @escaping () -> Void) {
    NovaSpacePush.shared.opened(response.notification.request.content.userInfo)
    let request = response.notification.request
    var info = request.content.userInfo
    // A remote notice opens only what is sealed inside it (12-hub-spec §2.7.1): if the extension did not run (no
    // mutable-content, or it timed out), the routing keys beside the ciphertext came from the hub or gateway.
    if request.trigger is UNPushNotificationTrigger {
      var sealed: [String: String]?
      if let handle = info["handle"] as? String, let encrypted = info["ciphertext"] as? String {
        sealed = try? NovaPushCrypto.decrypt(handle: handle, compact: encrypted)
      }
      info = [:]
      for (field, key) in [("task", "nova_task"), ("conversation", "nova_conversation"), ("message", "nova_message")] {
        if let value = sealed?[field] { info[key] = value }
      }
    }
    var opened: [String: String] = [:]
    for (key, field) in [("nova_task", "task"), ("nova_conversation", "conversation"), ("nova_message", "message"), ("nova_todo", "todo")] {
      if let value = info[key] as? String { opened[field] = value }
    }
    if !opened.isEmpty {
      NovaScheduleBridge.opened = opened
      // Already on screen: the chat opens it now rather than on the next return.
      scheduleOpened?.invokeMethod("opened", arguments: nil)
    }
    super.userNotificationCenter(center, didReceive: response, withCompletionHandler: completionHandler)
  }

  override func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String, completionHandler: @escaping () -> Void) {
    if identifier == NativeModelTransfer.sessionID { NativeModelTransfer.shared.handleEvents(identifier: identifier, completion: completionHandler) }
    // Cold wakes arrive before the Flutter engine registers plugins, so route on-device model downloads directly.
    else if NovaLocalAiPlugin.handleBackgroundSession(identifier: identifier, completionHandler: completionHandler) {}
    else { super.application(application, handleEventsForBackgroundURLSession: identifier, completionHandler: completionHandler) }
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "NovaSpacePush") { NovaSpacePush.shared.install(registrar.messenger()) }
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "NovaScheduleOpened") {
      scheduleOpened = FlutterMethodChannel(name: "nova/schedule/opened", binaryMessenger: registrar.messenger())
    }
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "NovaSpaceTools") { spaceTools = NovaSpaceTools(registrar: registrar) }
    // 15 Q15: a critical cross-device approval is confirmed with Face ID, Touch ID or the passcode on this phone.
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "NovaLocalAuth") {
      let channel = FlutterMethodChannel(name: "nova/local_auth/v1", binaryMessenger: registrar.messenger())
      localAuth = channel
      channel.setMethodCallHandler { call, reply in
        let context = LAContext()
        var error: NSError?
        let able = context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error)
        switch call.method {
        case "kind":
          reply(!able ? "none" : context.biometryType == .faceID ? "face" : context.biometryType == .touchID ? "touch" : "passcode")
        case "authenticate":
          guard able, let reason = (call.arguments as? [String: Any])?["reason"] as? String, !reason.isEmpty else { reply(false); return }
          context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) { ok, _ in DispatchQueue.main.async { reply(ok) } }
        default:
          reply(FlutterMethodNotImplemented)
        }
      }
    }
    #if NOVA_WORKSPACE_ACCEPTANCE
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "NovaAcceptanceNetwork") {
      let channel = FlutterMethodChannel(name: "nova/acceptance_network/v1", binaryMessenger: registrar.messenger())
      acceptanceNetwork = channel
      channel.setMethodCallHandler { call, reply in
        guard call.method == "probe" else { reply(FlutterMethodNotImplemented); return }
        let monitor = NWPathMonitor()
        var pathInfo: [String: Any] = ["status": "pending"]
        monitor.pathUpdateHandler = { path in
          pathInfo = ["status": String(describing: path.status),
                      "unsatisfied_reason": String(describing: path.unsatisfiedReason),
                      "wifi": path.usesInterfaceType(.wifi),
                      "cellular": path.usesInterfaceType(.cellular),
                      "supports_dns": path.supportsDNS,
                      "supports_ipv4": path.supportsIPv4,
                      "supports_ipv6": path.supportsIPv6]
        }
        monitor.start(queue: .main)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 20
        configuration.timeoutIntervalForResource = 25
        let session = URLSession(configuration: configuration)
        var request = URLRequest(url: URL(string: "https://mirrors.tuna.tsinghua.edu.cn/alpine/v3.21/main/aarch64/APKINDEX.tar.gz")!)
        request.httpMethod = "HEAD"
        session.dataTask(with: request) { _, response, error in
          DispatchQueue.main.async {
            var result: [String: Any] = ["path": pathInfo]
            if let response = response as? HTTPURLResponse { result["http_status"] = response.statusCode }
            if let error = error as NSError? {
              result["error_domain"] = error.domain
              result["error_code"] = error.code
              result["error"] = error.localizedDescription
              if let underlying = error.userInfo[NSUnderlyingErrorKey] as? NSError {
                result["underlying_domain"] = underlying.domain
                result["underlying_code"] = underlying.code
                result["underlying"] = underlying.localizedDescription
              }
            }
            monitor.cancel()
            session.invalidateAndCancel()
            reply(result)
          }
        }.resume()
      }
    }
    #endif
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "NovaChatGptBrowser") {
      let channel = FlutterMethodChannel(name: "nova/chatgpt_browser/v1", binaryMessenger: registrar.messenger())
      chatGptBrowserChannel = channel
      channel.setMethodCallHandler { [weak self] call, reply in
        guard let self else { reply(false); return }
        if call.method == "close" {
          self.chatGptBrowser?.dismiss(animated: true); self.chatGptBrowser = nil; reply(nil); return
        }
        guard call.method == "open", let args = call.arguments as? [String:Any],
              let text = args["url"] as? String, let url = URL(string:text),
              // Only the account sign-in pages Nova starts: ChatGPT, OpenRouter,
              // Kimi Code, DeepSeek Platform and Notion's MCP consent page.
              url.scheme == "https",
              (url.host == "auth.openai.com" && url.path == "/api/accounts/authorize")
                || (url.host == "openrouter.ai" && url.path == "/auth")
                || (url.host == "www.kimi.com" && url.path == "/code/authorize_device")
                || (url.host == "platform.deepseek.com" && url.path == "/dsh/authorize")
                || (url.host == "mcp.notion.com" && url.path == "/authorize"),
              self.chatGptBrowser == nil,
              let root = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).flatMap({ $0.windows }).first(where: { $0.isKeyWindow })?.rootViewController else { reply(false); return }
        var presenter = root
        while let presented = presenter.presentedViewController { presenter = presented }
        let browser = SFSafariViewController(url:url)
        browser.delegate = self
        self.chatGptBrowser = browser
        presenter.present(browser, animated:true) { reply(true) }
      }
    }
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "NovaExecution") {
      NovaScheduleBridge.install(messenger: registrar.messenger())
      NovaInboxBridge.install(messenger: registrar.messenger())
      NovaBackgroundExecution.install(with: registrar.messenger())
      NativeModelTransfer.shared.install(messenger: registrar.messenger())
    }
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "NovaWidgets") { NovaWidgetBridge.install(registrar: registrar) }
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "NovaWorkspace") {
      let bridge = NovaWorkspaceBridge(messenger: registrar.messenger())
      workspace = bridge
      registrar.publish(NovaWorkspaceDetach { [weak self, weak bridge] in
        bridge?.close()
        if let self, self.workspace === bridge { self.workspace = nil }
      })
    }
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "NovaArtifacts") {
      artifactHost = ArtifactWebHost(messenger: registrar.messenger())
    }
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "NovaBrowser") {
      browserHost = BrowserWebHost(registrar: registrar)
    }
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "NovaGlass") {
      NovaGlass.register(registrar)
    }
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "NovaLocalAgent") {
      let messenger = registrar.messenger()
      let updateScope: () -> Void = { [weak self] in
        guard let self else { return }
        (self.localAgent as? LocalAgentHost)?.close(); self.localAgent = nil
        do {
          let id = try NovaSpaceScope.standaloneID()
          self.localAgent = try LocalAgentHost(messenger: messenger, spaceId: id)
        } catch {
          let channel = FlutterMethodChannel(name: "nova/local_agent/v1", binaryMessenger: messenger)
          channel.setMethodCallHandler { _, reply in reply(FlutterError(code: "local_runtime_unavailable", message: nil, details: nil)) }
          self.localAgent = channel
        }
      }
      if let observer = scopeObserver { NotificationCenter.default.removeObserver(observer) }
      scopeObserver = NotificationCenter.default.addObserver(forName: NovaSpaceScope.changed, object: nil, queue: .main) { _ in updateScope() }
      updateScope()
      NovaSpaceScope.install(messenger: messenger)
      PhotoInsight.shared.install(messenger: messenger)
    }
  }
}
