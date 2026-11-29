import Flutter
import UIKit

/// Liquid Glass backdrops for Nova's floating chrome on iOS 26 and later:
/// the tab bar, the composer, the header keys, segments and the add button.
/// A view draws only the material (and, for the tab bar, the selection
/// droplet); Flutter paints the content above it, so every platform keeps
/// one set of controls.
@MainActor enum NovaGlass {
  static func register(_ registrar: FlutterPluginRegistrar) {
    registrar.register(NovaGlassFactory(messenger: registrar.messenger()), withId: "nova/glass")
  }
}

private final class NovaGlassFactory: NSObject, FlutterPlatformViewFactory {
  private let messenger: FlutterBinaryMessenger
  init(messenger: FlutterBinaryMessenger) { self.messenger = messenger }

  func createArgsCodec() -> FlutterMessageCodec & NSObjectProtocol { FlutterStandardMessageCodec.sharedInstance() }

  func create(withFrame frame: CGRect, viewIdentifier viewId: Int64, arguments args: Any?) -> FlutterPlatformView {
    MainActor.assumeIsolated {
      let surface = NovaGlassSurface(frame: frame)
      surface.apply(args as? [String: Any] ?? [:], animated: false)
      let channel = FlutterMethodChannel(name: "nova/glass/\(viewId)", binaryMessenger: messenger)
      channel.setMethodCallHandler { [weak surface] call, reply in
        guard call.method == "update", let args = call.arguments as? [String: Any] else {
          reply(FlutterMethodNotImplemented)
          return
        }
        MainActor.assumeIsolated { surface?.apply(args, animated: true) }
        reply(nil)
      }
      return NovaGlassPlatformView(surface, channel)
    }
  }
}

private final class NovaGlassPlatformView: NSObject, FlutterPlatformView {
  private let surface: UIView
  private let channel: FlutterMethodChannel
  init(_ surface: UIView, _ channel: FlutterMethodChannel) {
    self.surface = surface
    self.channel = channel
  }
  deinit { channel.setMethodCallHandler(nil) }
  func view() -> UIView { surface }
}

/// One glass shape. `radius` < 0 means a capsule; `tint` makes it the
/// prominent, coloured glass of a primary action. With `count` > 0 it also
/// draws the tab bar's droplet under key `selected`, laid out like the
/// Flutter keys: 6 pt side padding, 3 pt inside the key, 5 pt from the edges.
final class NovaGlassSurface: UIView {
  private let glass = UIVisualEffectView(effect: nil)
  private let droplet = UIView()
  private var radius: CGFloat = -1
  /// Top-left, top-right, bottom-left, bottom-right; overrides `radius`.
  private var corners: [CGFloat]?
  private var tint: UIColor?
  private var count = 0
  private var selected = 0
  private var accent = UIColor.systemBlue
  private var dark = false
  private let inset: CGFloat = 6

  override init(frame: CGRect) {
    super.init(frame: frame)
    backgroundColor = .clear
    isUserInteractionEnabled = false
    addSubview(glass)
    droplet.isUserInteractionEnabled = false
    droplet.layer.cornerCurve = .continuous
    glass.contentView.addSubview(droplet)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

  func apply(_ args: [String: Any], animated: Bool) {
    if let value = args["radius"] as? Double { radius = CGFloat(value) }
    if args.keys.contains("corners") {
      corners = (args["corners"] as? [Double]).flatMap { $0.count == 4 ? $0.map { CGFloat($0) } : nil }
    }
    if args.keys.contains("tint") { tint = (args["tint"] as? Int).map { UIColor(argb: $0) } }
    if let value = args["count"] as? Int { count = max(value, 0) }
    if let value = args["selected"] as? Int { selected = value }
    if let value = args["dark"] as? Bool { dark = value }
    if let value = args["accent"] as? Int { accent = UIColor(argb: value) }
    overrideUserInterfaceStyle = dark ? .dark : .light
    applyMaterial()
    droplet.isHidden = count == 0
    droplet.backgroundColor = accent.withAlphaComponent(dark ? 0.16 : 0.10)
    droplet.layer.borderColor = UIColor.white.withAlphaComponent(dark ? 0.25 : 0.7).cgColor
    droplet.layer.borderWidth = 1 / max(traitCollection.displayScale, 1)
    guard animated, count > 0, !UIAccessibility.isReduceMotionEnabled, window != nil else {
      setNeedsLayout()
      return
    }
    // Same 180 ms ease-out as the Flutter keys' colour change.
    UIView.animate(withDuration: 0.18, delay: 0, options: [.curveEaseOut, .beginFromCurrentState]) {
      self.layoutDroplet()
    }
  }

  private func applyMaterial() {
    if #available(iOS 26.0, *) {
      let effect = UIGlassEffect(style: .regular)
      effect.isInteractive = false
      effect.tintColor = tint
      glass.effect = effect
      if let c = corners {
        glass.cornerConfiguration = .corners(
          topLeftRadius: .fixed(c[0]), topRightRadius: .fixed(c[1]),
          bottomLeftRadius: .fixed(c[2]), bottomRightRadius: .fixed(c[3]))
      } else {
        glass.cornerConfiguration = radius < 0 ? .capsule() : .corners(radius: .fixed(radius))
      }
    } else {
      // Flutter only asks for this view on iOS 26; keep a sane material anyway.
      glass.effect = UIBlurEffect(style: .systemThinMaterial)
      glass.clipsToBounds = true
      glass.layer.cornerCurve = .continuous
    }
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    glass.frame = bounds
    if glass.clipsToBounds { glass.layer.cornerRadius = corners?.max() ?? (radius < 0 ? bounds.height / 2 : radius) }
    layoutDroplet()
  }

  private func layoutDroplet() {
    guard count > 0, bounds.width > 0 else { return }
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
