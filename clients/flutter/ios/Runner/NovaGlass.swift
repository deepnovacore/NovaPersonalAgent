import Flutter
import UIKit

/// The Liquid Glass capsule behind the home tab bar on iOS 26 and later.
/// It draws only the material and the selection droplet; Flutter paints the
/// keys above it, so every platform keeps one set of keys.
@MainActor enum NovaGlass {
  static func register(_ registrar: FlutterPluginRegistrar) {
    registrar.register(NovaGlassFactory(messenger: registrar.messenger()), withId: "nova/glass/capsule")
  }
}

private final class NovaGlassFactory: NSObject, FlutterPlatformViewFactory {
  private let messenger: FlutterBinaryMessenger
  init(messenger: FlutterBinaryMessenger) { self.messenger = messenger }

  func createArgsCodec() -> FlutterMessageCodec & NSObjectProtocol { FlutterStandardMessageCodec.sharedInstance() }

  func create(withFrame frame: CGRect, viewIdentifier viewId: Int64, arguments args: Any?) -> FlutterPlatformView {
    MainActor.assumeIsolated {
      let capsule = NovaGlassCapsule(frame: frame)
      capsule.apply(args as? [String: Any] ?? [:], animated: false)
      let channel = FlutterMethodChannel(name: "nova/glass/capsule/\(viewId)", binaryMessenger: messenger)
      channel.setMethodCallHandler { [weak capsule] call, reply in
        guard call.method == "update", let args = call.arguments as? [String: Any] else {
          reply(FlutterMethodNotImplemented)
          return
        }
        MainActor.assumeIsolated { capsule?.apply(args, animated: true) }
        reply(nil)
      }
      return NovaGlassPlatformView(capsule, channel)
    }
  }
}

private final class NovaGlassPlatformView: NSObject, FlutterPlatformView {
  private let capsule: UIView
  private let channel: FlutterMethodChannel
  init(_ capsule: UIView, _ channel: FlutterMethodChannel) {
    self.capsule = capsule
    self.channel = channel
  }
  deinit { channel.setMethodCallHandler(nil) }
  func view() -> UIView { capsule }
}

/// Mirrors the Flutter bar's geometry: [inset] matches its horizontal
/// padding, and the droplet sits 3 pt inside its key and 5 pt from the edges.
final class NovaGlassCapsule: UIView {
  private let glass = UIVisualEffectView(effect: nil)
  private let droplet = UIView()
  private var count = 5
  private var selected = 0
  private var accent = UIColor.systemBlue
  private var dark = false
  private let inset: CGFloat = 6

  override init(frame: CGRect) {
    super.init(frame: frame)
    backgroundColor = .clear
    isUserInteractionEnabled = false
    if #available(iOS 26.0, *) {
      let effect = UIGlassEffect(style: .regular)
      effect.isInteractive = false
      glass.effect = effect
      glass.cornerConfiguration = .capsule()
    } else {
      // Flutter only asks for this view on iOS 26; keep a sane material anyway.
      glass.effect = UIBlurEffect(style: .systemThinMaterial)
      glass.clipsToBounds = true
    }
    addSubview(glass)
    droplet.isUserInteractionEnabled = false
    droplet.layer.cornerCurve = .continuous
    glass.contentView.addSubview(droplet)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

  func apply(_ args: [String: Any], animated: Bool) {
    if let value = args["count"] as? Int, value > 0 { count = value }
    if let value = args["selected"] as? Int { selected = value }
    if let value = args["dark"] as? Bool { dark = value }
    if let value = args["accent"] as? Int { accent = UIColor(argb: value) }
    overrideUserInterfaceStyle = dark ? .dark : .light
    droplet.backgroundColor = accent.withAlphaComponent(dark ? 0.16 : 0.10)
    droplet.layer.borderColor = UIColor.white.withAlphaComponent(dark ? 0.25 : 0.7).cgColor
    droplet.layer.borderWidth = 1 / max(traitCollection.displayScale, 1)
    guard animated, !UIAccessibility.isReduceMotionEnabled, window != nil else {
      setNeedsLayout()
      return
    }
    // Same 180 ms ease-out as the Flutter keys' colour change.
    UIView.animate(withDuration: 0.18, delay: 0, options: [.curveEaseOut, .beginFromCurrentState]) {
      self.layoutDroplet()
    }
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    glass.frame = bounds
    if glass.clipsToBounds { glass.layer.cornerRadius = bounds.height / 2 }
    layoutDroplet()
  }

  private func layoutDroplet() {
    guard bounds.width > 0 else { return }
    let key = (bounds.width - inset * 2) / CGFloat(count)
    let index = CGFloat(min(max(selected, 0), count - 1))
    let frame = CGRect(x: inset + key * index + 3, y: 5, width: key - 6, height: bounds.height - 10)
    droplet.frame = frame
    droplet.layer.cornerRadius = frame.height / 2
  }
}

private extension UIColor {
  convenience init(argb: Int) {
    self.init(
      red: CGFloat((argb >> 16) & 0xff) / 255,
      green: CGFloat((argb >> 8) & 0xff) / 255,
      blue: CGFloat(argb & 0xff) / 255,
      alpha: CGFloat((argb >> 24) & 0xff) / 255)
  }
}
