import Flutter
import UIKit

/// Liquid Glass backdrops for NearSide's floating chrome on iOS 26 and later:
/// the tab bar, the composer, the header keys, segments and the add button.
/// A view draws only the material (and, for the tab bar, the selection
/// droplet); Flutter paints the content above it, so every platform keeps
/// one set of controls.
@MainActor enum NovaGlass {
  static func register(_ registrar: FlutterPluginRegistrar) {
    registrar.register(NovaGlassFactory(messenger: registrar.messenger()), withId: "nova/glass")
    NovaHaptics.install(messenger: registrar.messenger())
  }
}

/// The notification haptics Flutter's HapticFeedback lacks: an outcome
/// (success, warning, error) felt the way system apps play it.
enum NovaHaptics {
  private static var channel: FlutterMethodChannel?

  static func install(messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(name: "nova/haptics", binaryMessenger: messenger)
    self.channel = channel
    channel.setMethodCallHandler { call, result in
      let type: UINotificationFeedbackGenerator.FeedbackType
      switch call.method {
      case "success": type = .success
      case "warning": type = .warning
      case "error": type = .error
      default: result(FlutterMethodNotImplemented); return
      }
      UINotificationFeedbackGenerator().notificationOccurred(type)
      result(nil)
    }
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
  private var tint: UIColor?
  private var count = 0
  private var selected = 0
  private var accent = UIColor.systemBlue
  private var dark = false
  /// The spring the droplet moves on, as Flutter's `NovaMotion.glass`
  /// converted by `springForUIKit`.
  private var response: CGFloat = 0.36
  private var bounce: CGFloat = 0.28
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
    let oldTint = tint
    let oldSelected = selected
    let oldRadius = radius
    let oldDark = dark
    if let value = args["radius"] as? Double { radius = CGFloat(value) }
    if args.keys.contains("tint") { tint = (args["tint"] as? Int).map { UIColor(argb: $0) } }
    if let value = args["count"] as? Int { count = max(value, 0) }
    if let value = args["selected"] as? Int { selected = value }
    if let value = args["dark"] as? Bool { dark = value }
    if let value = args["accent"] as? Int { accent = UIColor(argb: value) }
    if let value = args["spring"] as? [Double], value.count == 2 {
      response = CGFloat(value[0])
      bounce = CGFloat(value[1])
    }
    overrideUserInterfaceStyle = dark ? .dark : .light
    let still = !animated || window == nil || UIAccessibility.isReduceMotionEnabled
    // A new key alone (a tab switch) leaves the material as it is: building
    // a fresh glass effect would cost a frame just as the droplet moves.
    let materialChanged =
      !materialApplied || tint != oldTint || radius != oldRadius || dark != oldDark
    if !materialChanged {
      // Nothing to redo.
    } else if still || tint == oldTint {
      applyMaterial()
    } else {
      // A tint change (the composer going red while recording) fades.
      UIView.animate(withDuration: 0.24, delay: 0, options: [.beginFromCurrentState]) {
        self.applyMaterial()
      }
    }
    droplet.isHidden = count == 0
    droplet.backgroundColor = accent.withAlphaComponent(dark ? 0.16 : 0.10)
    droplet.layer.borderColor = UIColor.white.withAlphaComponent(dark ? 0.25 : 0.7).cgColor
    droplet.layer.borderWidth = 1 / max(traitCollection.displayScale, 1)
    // Before its first layout there is nowhere to travel: layout places it.
    guard count > 0, !still, selected != oldSelected, hasRoomForDroplet,
          !droplet.frame.isEmpty else {
      setNeedsLayout()
      return
    }
    moveDroplet(from: oldSelected)
  }

  /// The droplet travels like a drop of the glass: it reaches toward the new
  /// key first (stretching over the gap), then settles on the shared spring.
  private func moveDroplet(from old: Int) {
    let start = droplet.layer.presentation()?.frame ?? droplet.frame
    let end = dropletFrame(selected)
    let reach = CGRect(
      x: min(start.minX, end.minX) + abs(end.minX - start.minX) * 0.35,
      y: end.minY,
      width: max(start.maxX, end.maxX) - min(start.minX, end.minX) - abs(end.minX - start.minX) * 0.7,
      height: end.height)
    droplet.layer.removeAllAnimations()
    droplet.frame = start
    droplet.layer.cornerRadius = end.height / 2
    UIView.animate(withDuration: 0.1, delay: 0, options: [.curveEaseIn, .beginFromCurrentState]) {
      self.droplet.frame = reach
    } completion: { finished in
      guard finished else { return }
      UIView.animate(springDuration: self.response, bounce: self.bounce, options: [.beginFromCurrentState]) {
        self.droplet.frame = self.dropletFrame(self.selected)
      }
    }
  }

  /// Whether [applyMaterial] has run once.
  private var materialApplied = false

  private func applyMaterial() {
    materialApplied = true
    // Built with an SDK that has Liquid Glass (Xcode 26, Swift 6.2); older
    // toolchains keep the blur below.
    #if compiler(>=6.2)
    if #available(iOS 26.0, *) {
      let effect = UIGlassEffect(style: .regular)
      effect.isInteractive = false
      effect.tintColor = tint
      glass.effect = effect
      glass.cornerConfiguration = radius < 0 ? .capsule() : .corners(radius: .fixed(radius))
      return
    }
    #endif
    // Flutter only asks for this view on iOS 26; keep a sane material anyway.
    glass.effect = UIBlurEffect(style: .systemThinMaterial)
    glass.clipsToBounds = true
    glass.layer.cornerCurve = .continuous
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    glass.frame = bounds
    if glass.clipsToBounds { glass.layer.cornerRadius = radius < 0 ? bounds.height / 2 : radius }
    layoutDroplet()
  }

  private func layoutDroplet() {
    guard count > 0, hasRoomForDroplet else { return }
    // A droplet on its way keeps travelling; layout only places it at rest.
    if droplet.layer.animationKeys()?.isEmpty == false { return }
    let frame = dropletFrame(selected)
    droplet.frame = frame
    droplet.layer.cornerRadius = frame.height / 2
  }

  /// The droplet sits 5 pt inside top and bottom: a bar shorter than that
  /// (or not laid out yet) has no droplet to place or move.
  private var hasRoomForDroplet: Bool { bounds.width > inset * 2 && bounds.height > 10 }

  private func dropletFrame(_ index: Int) -> CGRect {
    let key = (bounds.width - inset * 2) / CGFloat(max(count, 1))
    let i = CGFloat(min(max(index, 0), max(count - 1, 0)))
    return CGRect(x: inset + key * i + 3, y: 5, width: key - 6, height: bounds.height - 10)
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
