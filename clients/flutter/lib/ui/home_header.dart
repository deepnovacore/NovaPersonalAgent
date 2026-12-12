import 'dart:math' as math;

import 'motion.dart';
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show SystemUiOverlayStyle;
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../persona/persona.dart';
import 'pet_avatar.dart';
import 'glass.dart';
import 'theme.dart';
import 'nova_notice.dart';

/// Height of [NovaHomeHeader] below the status bar.
const novaHomeHeaderHeight = 120.0;

/// Its height in a short window, such as a phone held sideways.
const novaHomeHeaderCompactHeight = 96.0;

/// Whether a window of [size] gets the compact header.
bool novaHomeHeaderCompact(Size size) => size.height < 560;

/// Height of the floating [NovaHomeHeader] once the chat has scrolled: the
/// keys and a small pill with the pet and its name.
const novaHomeHeaderCollapsedHeight = 56.0;

/// Height of a root tab's [NovaHomeHeader] (not the chat's) below the status
/// bar: the pet held still, at a size between the chat's two.
const novaTabHeaderHeight = 104.0;

/// Hero tag shared by the header's pet and the assistant's own page.
const assistantAvatarHeroTag = 'assistant-avatar';

/// Extra height a [NovaHomeHeader.bottom] row takes, e.g. a page's sections.
const novaHomeHeaderBottomHeight = 46.0;

/// The header of every root tab: the assistant in the middle, always, as a
/// large pet with its name; one key either side at most. The chat passes
/// [collapsed] so it floats over the messages and folds into a pill once
/// they scroll; every other tab keeps the pet still.
///
/// [leading] is the settings key on the chat and 我的 tabs and nothing on
/// the others; [trailing] holds the page's one action. [onCall] adds the
/// call key on the right instead.
class NovaHomeHeader extends StatelessWidget implements PreferredSizeWidget {
  const NovaHomeHeader({
    super.key,
    required this.avatar,
    this.onCall,
    this.leading,
    this.trailing,
    this.speaker,
    this.bottom,
    this.name = defaultAssistantName,
    this.persona,
    this.onAvatar,
    this.calling = false,
    this.callVisible = true,
    this.callAvailable = true,
    this.callUnavailableReason,
    this.language = 'zh',
    this.compact = false,
    this.collapsed,
    this.onDevice,
  });
  final PetAvatarStore avatar;

  /// True while the chat runs on this phone's own model: a small mint dot
  /// beside the name says so, quietly.
  final ValueListenable<bool>? onDevice;

  /// Floats over the chat; true while its messages have scrolled up.
  final ValueListenable<bool>? collapsed;

  /// Top left, e.g. [SettingsKey]; null leaves the corner empty.
  final Widget? leading;

  /// Top right, the page's own action (ignored while [onCall] shows).
  final Widget? trailing;

  /// The read-aloud key, to the right of the call key: the main chat (the
  /// Tasks tab puts its task-mode key here).
  final Widget? speaker;

  /// A row under the pet, centred, e.g. the Tasks tab's sections.
  final Widget? bottom;

  /// A smaller pet for short windows (see [novaHomeHeaderCompact]).
  final bool compact;

  /// Starts a voice call with NearSide, or returns to the one that is running;
  /// null shows no call key.
  final VoidCallback? onCall;
  final String name;

  /// The standalone persona; its name replaces [name].
  final PersonaStore? persona;

  /// Opens the assistant's own page (memories and diary).
  final VoidCallback? onAvatar;

  /// A voice call is running: the pet wears the voice ring and the call key
  /// leads back to it.
  final bool calling;

  /// False hides the call key, e.g. while the computer offers no voice.
  final bool callVisible;
  final bool callAvailable;
  final String? callUnavailableReason;
  final String language;

  String _t(String zh, String en) => language == 'zh' ? zh : en;

  /// The persona's name as this language calls it (NearSide reads NearSide in Chinese).
  String _shown(PersonaStore? persona, String name) =>
      assistantNameIn(persona?.persona.name ?? name, language);

  double get _pet => compact ? 54 : (collapsed == null ? 60 : 78);

  @override
  Size get preferredSize => Size.fromHeight(
    (compact
            ? novaHomeHeaderCompactHeight
            : collapsed == null
            ? novaTabHeaderHeight
            : novaHomeHeaderHeight) +
        (bottom == null ? 0 : novaHomeHeaderBottomHeight),
  );

  @override
  Widget build(BuildContext context) {
    final collapsed = this.collapsed;
    // No Material here: an ink layer would take the taps meant for what
    // scrolls underneath, and the ground runs on unbroken behind the pet.
    if (collapsed == null) return _bar(context, folded: false);
    return ValueListenableBuilder<bool>(
      valueListenable: collapsed,
      builder: (context, folded, _) => _bar(context, folded: folded),
    );
  }

  Widget? _right() {
    final key = _callOrTrailing();
    final speaker = this.speaker;
    if (speaker == null) return key;
    if (key == null) return speaker;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [key, const SizedBox(width: 4), speaker],
    );
  }

  Widget? _callOrTrailing() {
    if (onCall != null && (callVisible || calling)) {
      return HeaderKey(
        key: const ValueKey('home.call'),
        icon: calling ? LucideIcons.audioLines : LucideIcons.phone,
        tooltip: calling
            ? _t('回到通话', 'Back to the call')
            : callAvailable
            ? _t(
                named('给 NearSide 打电话', _shown(persona, name)),
                'Call ${_shown(persona, name)}',
              )
            : callUnavailableReason ?? _t('暂时不能通话', 'Calls are unavailable'),
        color: Nova.voice,
        // The handset faces the other way; audio lines stay.
        mirror: !calling,
        filled: calling,
        onPressed: calling || callAvailable ? onCall : null,
      );
    }
    return trailing;
  }

  Widget _bar(BuildContext context, {required bool folded}) {
    final right = _right();
    return SafeArea(
      bottom: false,
      child: MediaQuery.withClampedTextScaling(
        maxScaleFactor: 1.3,
        child: SizedBox(
          height: preferredSize.height,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 6, 16, 0),
            child: Column(
              children: [
                Expanded(
                  child: Stack(
                    children: [
                      if (leading case final leading?)
                        Align(alignment: Alignment.topLeft, child: leading),
                      if (right != null)
                        Align(
                          alignment: Alignment.topRight,
                          // A pill may be shorter than the keys; centre it
                          // on their line.
                          child: SizedBox(
                            height: 44,
                            child: Center(widthFactor: 1, child: right),
                          ),
                        ),
                      Align(
                        alignment: Alignment.topCenter,
                        child: ListenableBuilder(
                          listenable: Listenable.merge([
                            persona ?? avatar,
                            onDevice,
                          ]),
                          // The fold is a fade, quick in and quicker out,
                          // and stays a fade under Reduce Motion.
                          builder: (context, _) => AnimatedSwitcher(
                            duration: NovaMotion.quick,
                            reverseDuration: NovaMotion.exit(NovaMotion.quick),
                            switchInCurve: NovaMotion.enter,
                            switchOutCurve: NovaMotion.leave,
                            // On glass the pill buds from the middle on the
                            // glass spring as the pet fades out.
                            transitionBuilder: (child, animation) {
                              final fade = FadeTransition(
                                opacity: animation,
                                child: child,
                              );
                              if (!novaGlassAvailable ||
                                  MediaQuery.disableAnimationsOf(context) ||
                                  child.key != const ValueKey('home.pill')) {
                                return fade;
                              }
                              return ScaleTransition(
                                scale: Tween(begin: .6, end: 1.0).animate(
                                  CurvedAnimation(
                                    parent: animation,
                                    curve: _budCurve,
                                  ),
                                ),
                                child: fade,
                              );
                            },
                            layoutBuilder: (current, previous) => Stack(
                              alignment: Alignment.topCenter,
                              children: [...previous, ?current],
                            ),
                            child: folded
                                ? _Pill(
                                    key: const ValueKey('home.pill'),
                                    avatar: avatar,
                                    name: _shown(persona, name),
                                    onTap: onAvatar,
                                    calling: calling,
                                    language: language,
                                    onDevice: onDevice?.value == true,
                                    // Two keys on the right: the pill stays
                                    // clear of both on a narrow phone.
                                    side: speaker == null ? 44 : 92,
                                  )
                                : _Presence(
                                    avatar: avatar,
                                    name: _shown(persona, name),
                                    onTap: onAvatar,
                                    calling: calling,
                                    language: language,
                                    size: _pet,
                                    onDevice: onDevice?.value == true,
                                  ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                if (bottom case final bottom?)
                  SizedBox(
                    height: novaHomeHeaderBottomHeight,
                    child: Center(child: bottom),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// The settings key, top left on the chat and 我的 tabs.
class SettingsKey extends StatelessWidget {
  const SettingsKey({super.key, required this.onPressed, this.language = 'zh'});
  final VoidCallback? onPressed;
  final String language;

  @override
  Widget build(BuildContext context) => HeaderKey(
    key: const ValueKey('home.settings'),
    icon: LucideIcons.settings,
    tooltip: language == 'zh' ? '设置' : 'Settings',
    onPressed: onPressed,
  );
}

/// The Tasks tab's way to what its tasks made: two stacked cards with a
/// small star, drawn rather than borrowed, so it reads as "works".
class WorksKey extends StatelessWidget {
  const WorksKey({super.key, required this.onPressed, this.language = 'zh'});
  final VoidCallback? onPressed;
  final String language;

  @override
  Widget build(BuildContext context) => HeaderKey(
    key: const ValueKey('tasks.works'),
    glyph: Center(
      child: CustomPaint(
        size: const Size.square(22),
        painter: _WorksGlyph(onPressed == null ? Nova.tertiary : Nova.text),
      ),
    ),
    tooltip: language == 'zh' ? '作品' : 'Works',
    onPressed: onPressed,
  );
}

class _WorksGlyph extends CustomPainter {
  _WorksGlyph(this.color);
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final k = size.width / 24;
    final line = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.8 * k
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    // The front card.
    canvas.drawRRect(
      RRect.fromLTRBR(3.5 * k, 7 * k, 16 * k, 20.5 * k, Radius.circular(3 * k)),
      line,
    );
    // The one behind it, peeking out at the top right.
    canvas.drawPath(
      Path()
        ..moveTo(8 * k, 4.5 * k)
        ..lineTo(16.5 * k, 4.5 * k)
        ..arcToPoint(Offset(19.5 * k, 7.5 * k), radius: Radius.circular(3 * k))
        ..lineTo(19.5 * k, 16 * k),
      line,
    );
    // A small four-point star on the front card.
    final c = Offset(9.75 * k, 13.75 * k), r = 3.2 * k, w = 1.1 * k;
    canvas.drawPath(
      Path()
        ..moveTo(c.dx, c.dy - r)
        ..quadraticBezierTo(c.dx + w * .4, c.dy - w * .4, c.dx + r, c.dy)
        ..quadraticBezierTo(c.dx + w * .4, c.dy + w * .4, c.dx, c.dy + r)
        ..quadraticBezierTo(c.dx - w * .4, c.dy + w * .4, c.dx - r, c.dy)
        ..quadraticBezierTo(c.dx - w * .4, c.dy - w * .4, c.dx, c.dy - r)
        ..close(),
      Paint()..color = color,
    );
  }

  @override
  bool shouldRepaint(_WorksGlyph old) => old.color != color;
}

/// The Goals tab's ideas: a small pill with a bulb and how many there are,
/// or 「想法」 while there are none.
class IdeasPill extends StatelessWidget {
  const IdeasPill({
    super.key,
    required this.count,
    required this.onPressed,
    this.language = 'zh',
  });
  final int count;
  final VoidCallback? onPressed;
  final String language;

  @override
  Widget build(BuildContext context) {
    final zh = language == 'zh';
    final label = count == 0
        ? (zh ? '想法' : 'Ideas')
        : (zh ? '$count 个想法' : '$count ideas');
    return Semantics(
      button: true,
      label: label,
      // 44 pt to tap around the 36 pt pill.
      child: NovaHitArea(
        onTap: onPressed,
        child: _glass(
          InkWell(
            key: const ValueKey('goals.ideas'),
            onTap: onPressed,
            splashFactory: novaGlassAvailable ? NoSplash.splashFactory : null,
            highlightColor: novaGlassAvailable ? Colors.transparent : null,
            child: ExcludeSemantics(
              // No ideas: the bulb alone, a 36 pt circle like the other keys.
              child: Padding(
                padding: count == 0
                    ? EdgeInsets.zero
                    : const EdgeInsets.fromLTRB(10, 0, 13, 0),
                child: SizedBox(
                  height: 36,
                  width: count == 0 ? 36 : null,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(LucideIcons.lightbulb, size: 17, color: Nova.amber),
                      if (count > 0) const SizedBox(width: 5),
                      if (count > 0)
                        NovaCount(
                          count,
                          style: TextStyle(
                            color: Nova.amber,
                            fontSize: 15,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// A capsule of glass on iOS 26 that swells under the finger; elsewhere the
  /// opaque pill.
  static Widget _glass(Widget ink) => novaGlassAvailable
      ? NovaPressScale(
          highlight: const StadiumBorder(),
          child: NovaGlass(
            fallback: const BoxDecoration(),
            child: Material(
              type: MaterialType.transparency,
              shape: const StadiumBorder(),
              clipBehavior: Clip.antiAlias,
              child: ink,
            ),
          ),
        )
      : Material(
          color: Nova.cell,
          shape: StadiumBorder(
            side: BorderSide(color: Nova.separator, width: .6),
          ),
          clipBehavior: Clip.antiAlias,
          child: ink,
        );
}

String _presenceLabel(String name, String language, bool onDevice) {
  final zh = language == 'zh';
  final base = zh ? named('打开 NearSide 的主页', name) : 'Open $name\'s page';
  if (!onDevice) return base;
  return zh ? '$base，正在用这台手机上的模型' : '$base, using this phone’s own model';
}

/// One line saying the conversation runs on this phone.
void showOnDeviceNote(BuildContext context, String language) {
  NovaFloatingNotice.show(
    context,
    title: language == 'zh' ? '正在用这台手机上的模型' : 'Using this phone’s own model',
    duration: const Duration(seconds: 2),
  );
}

/// Marks a conversation or call running on this phone's own models: a mint
/// dot and the word 本地, so it is noticed. A tap switches the model when the
/// shell has said how ([openModels]); otherwise it explains.
class OnDeviceDot extends StatelessWidget {
  const OnDeviceDot({super.key, required this.language, this.compact = false});
  final String language;

  /// Inside a pill already the height of a key: no extra vertical target,
  /// which would not fit and squash the dot.
  final bool compact;

  static String _label(String language) =>
      language == 'zh' ? '本地' : 'On-device';

  static const _labelStyle = TextStyle(
    fontSize: 11,
    fontWeight: FontWeight.w600,
    height: 1.2,
    leadingDistribution: TextLeadingDistribution.even,
  );

  /// The width the dot takes in [language], target padding included.
  static double widthIn(BuildContext context, String language) {
    final painter = TextPainter(
      text: TextSpan(
        text: _label(language),
        style: DefaultTextStyle.of(context).style.merge(_labelStyle),
      ),
      textDirection: TextDirection.ltr,
      textScaler: TextScaler.noScaling,
      maxLines: 1,
    )..layout();
    final width = painter.width;
    painter.dispose();
    // Horizontal target 8+8, pill padding 6+7, the dot 6 and its gap 4.
    return width.ceilToDouble() + 39;
  }

  /// Opens the chat model settings; set once by the app shell.
  static VoidCallback? openModels;

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    label: language == 'zh' ? '正在用本地模型，点按切换' : 'On-device model. Tap to switch',
    child: GestureDetector(
      key: const ValueKey('home.onDevice'),
      behavior: HitTestBehavior.opaque,
      onTap: () {
        final open = openModels;
        open == null ? showOnDeviceNote(context, language) : open();
      },
      // A larger target than the pill itself.
      child: Padding(
        padding: EdgeInsets.symmetric(
          vertical: compact ? 0 : 12,
          horizontal: 8,
        ),
        // A fixed-height pill with the label's leading split evenly, so the
        // CJK fallback font's taller metrics can't push 本地 below the dot
        // or past the pill's edge.
        child: Container(
          height: 18,
          padding: const EdgeInsets.fromLTRB(6, 0, 7, 0),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: Nova.inset,
            borderRadius: BorderRadius.circular(99),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Container(
                width: 6,
                height: 6,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: Nova.mint,
                ),
              ),
              const SizedBox(width: 4),
              Text(
                _label(language),
                // The pill is a fixed height, so the label stays at its
                // design size rather than growing out of it.
                textScaler: TextScaler.noScaling,
                textHeightBehavior: const TextHeightBehavior(
                  leadingDistribution: TextLeadingDistribution.even,
                ),
                strutStyle: const StrutStyle(
                  fontSize: 11,
                  height: 1.2,
                  forceStrutHeight: true,
                  leadingDistribution: TextLeadingDistribution.even,
                ),
                style: TextStyle(
                  color: Nova.secondary,
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                  height: 1.2,
                  leadingDistribution: TextLeadingDistribution.even,
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

/// The glass spring as a curve, for the pill budding out.
final _budCurve = NovaSpringCurve(NovaMotion.glass);

/// The folded presence: the pet and its name in a pill the height of the
/// keys either side.
class _Pill extends StatelessWidget {
  const _Pill({
    super.key,
    required this.avatar,
    required this.name,
    required this.calling,
    required this.language,
    this.onTap,
    this.onDevice = false,
    this.side = 44,
  });
  final PetAvatarStore avatar;
  final String name;
  final VoidCallback? onTap;
  final bool calling;
  final String language;
  final bool onDevice;

  /// Width of the keys on the wider side of the header.
  final double side;

  /// Without room for the pet, a little of the name and the on-device dot
  /// (as wide as its label in this language), the pill keeps the pet and
  /// name and leaves the label to its spoken label and long press, rather
  /// than overflowing (a 320 pt phone with two keys on the right).
  /// Padding 4+14, the pet 36 and its gap 8, the dot's gap 6, 32 of name.
  static double _dotRoom(BuildContext context, String language) =>
      100 + OnDeviceDot.widthIn(context, language);

  @override
  Widget build(BuildContext context) {
    final room = math.max(
      0.0,
      MediaQuery.sizeOf(context).width - 2 * (16 + side + 10),
    );
    return Semantics(
      button: true,
      label: _presenceLabel(name, language, onDevice),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: room),
        child: _material(
          InkWell(
            onTap: onTap,
            splashFactory: novaGlassAvailable ? NoSplash.splashFactory : null,
            highlightColor: novaGlassAvailable ? Colors.transparent : null,
            onLongPress: onDevice
                ? () => showOnDeviceNote(context, language)
                : null,
            child: ExcludeSemantics(
              child: SizedBox(
                height: 44,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(4, 4, 14, 4),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      // No Hero: the pill and the pet can both be on screen
                      // while one fades into the other.
                      PetAvatar(
                        key: const ValueKey('home-pet'),
                        store: avatar,
                        size: 36,
                        borderRadius: BorderRadius.circular(36),
                      ),
                      const SizedBox(width: 8),
                      Flexible(
                        child: Text(
                          name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: Nova.text,
                            fontSize: 15,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      if (onDevice && room >= _dotRoom(context, language)) ...[
                        const SizedBox(width: 6),
                        OnDeviceDot(language: language, compact: true),
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// iOS 26: a capsule of glass that swells under the finger, ringed in
  /// the voice colour during a call; elsewhere the opaque pill.
  Widget _material(Widget ink) {
    final ring = BorderSide(
      color: calling ? Nova.voice : Nova.separator,
      width: calling ? 1.5 : .6,
    );
    if (!novaGlassAvailable) {
      return Material(
        color: Nova.cell,
        shape: StadiumBorder(side: ring),
        clipBehavior: Clip.antiAlias,
        child: ink,
      );
    }
    return NovaPressScale(
      highlight: const StadiumBorder(),
      child: DecoratedBox(
        position: DecorationPosition.foreground,
        decoration: ShapeDecoration(
          shape: StadiumBorder(side: calling ? ring : BorderSide.none),
        ),
        child: NovaGlass(
          fallback: const BoxDecoration(),
          child: Material(
            type: MaterialType.transparency,
            shape: const StadiumBorder(),
            clipBehavior: Clip.antiAlias,
            child: ink,
          ),
        ),
      ),
    );
  }
}

/// The pet with its name pill tucked under its chin.
class _Presence extends StatefulWidget {
  const _Presence({
    required this.avatar,
    required this.name,
    required this.calling,
    required this.language,
    required this.size,
    this.onTap,
    this.onDevice = false,
  });
  final PetAvatarStore avatar;
  final String name;
  final VoidCallback? onTap;
  final bool calling;
  final String language;
  final double size;
  final bool onDevice;

  @override
  State<_Presence> createState() => _PresenceState();
}

class _PresenceState extends State<_Presence> {
  PetAvatarStore get avatar => widget.avatar;
  String get name => widget.name;
  bool get calling => widget.calling;
  String get language => widget.language;
  double get size => widget.size;

  // The default portrait loops by itself; reduced motion holds it still.
  Widget _pet(BuildContext context) => Hero(
    tag: assistantAvatarHeroTag,
    child: PetAvatar(
      key: const ValueKey('home-pet'),
      store: avatar,
      size: size,
      borderRadius: BorderRadius.circular(size),
    ),
  );

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    label: _presenceLabel(name, language, widget.onDevice),
    child: GestureDetector(
      key: const ValueKey('home.avatar'),
      behavior: HitTestBehavior.opaque,
      onTap: widget.onTap,
      onLongPress: widget.onDevice
          ? () => showOnDeviceNote(context, language)
          : null,
      child: ExcludeSemantics(
        child: ConstrainedBox(
          // Clear of the two 44 pt keys either side.
          constraints: BoxConstraints(
            maxWidth: math.max(
              0,
              MediaQuery.sizeOf(context).width - 2 * (16 + 44 + 10),
            ),
          ),
          // Shrinks rather than overflows the header at the largest text.
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                AnimatedContainer(
                  duration: MediaQuery.disableAnimationsOf(context)
                      ? Duration.zero
                      : NovaMotion.base,
                  curve: NovaMotion.standard,
                  // The ring sits around the pet, not inside its size.
                  width: size + 10,
                  height: size + 10,
                  padding: const EdgeInsets.all(3),
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    border: Border.all(
                      width: 2,
                      color: calling ? Nova.voice : Colors.transparent,
                    ),
                  ),
                  child: _pet(context),
                ),
                Transform.translate(
                  offset: const Offset(0, -10),
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: Nova.cell,
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(color: Nova.page, width: 2),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 3,
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Flexible(
                            child: Text(
                              name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: Nova.text,
                                fontSize: 15,
                                fontWeight: FontWeight.w600,
                              ),
                              textAlign: TextAlign.center,
                            ),
                          ),
                          if (widget.onDevice) ...[
                            const SizedBox(width: 5),
                            OnDeviceDot(language: language),
                          ],
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  );
}

/// A 44 pt round key of the header.
class HeaderKey extends StatelessWidget {
  const HeaderKey({
    super.key,
    this.icon,
    this.glyph,
    required this.tooltip,
    required this.onPressed,
    this.color,
    this.filled = false,
    this.mirror = false,
  }) : assert((icon == null) != (glyph == null));
  final IconData? icon;

  /// A drawn glyph in place of [icon], 22 pt.
  final Widget? glyph;
  final String tooltip;
  final VoidCallback? onPressed;
  final Color? color;
  final bool filled;

  /// Flips the glyph horizontally.
  final bool mirror;

  @override
  Widget build(BuildContext context) {
    final tint = color ?? Nova.text;
    final enabled = onPressed != null;
    final glass = novaGlassAvailable;
    final key44 = InkWell(
      onTap: onPressed,
      // Glass answers a press by swelling, not with a Material ripple.
      splashFactory: glass ? NoSplash.splashFactory : null,
      highlightColor: glass ? Colors.transparent : null,
      child: SizedBox.square(
        dimension: 44,
        child: ExcludeSemantics(
          child: Transform.flip(
            flipX: mirror,
            child:
                glyph ??
                Icon(
                  icon,
                  size: 21,
                  color: filled
                      ? Nova.onAccent
                      : enabled
                      ? tint
                      : Nova.tertiary,
                ),
          ),
        ),
      ),
    );
    return Tooltip(
      message: tooltip,
      child: Semantics(
        button: true,
        enabled: enabled,
        label: tooltip,
        child: glass
            ? NovaPressScale(
                enabled: enabled,
                highlight: const CircleBorder(),
                child: NovaGlass(
                  fallback: const BoxDecoration(),
                  tint: filled ? tint : null,
                  child: Material(
                    type: MaterialType.transparency,
                    shape: const CircleBorder(),
                    clipBehavior: Clip.antiAlias,
                    child: key44,
                  ),
                ),
              )
            : Material(
                color: filled ? tint : Nova.cell,
                shape: CircleBorder(
                  side: filled
                      ? BorderSide.none
                      : BorderSide(color: Nova.separator, width: .6),
                ),
                clipBehavior: Clip.antiAlias,
                child: key44,
              ),
      ),
    );
  }
}

/// A pushed page's bar in iOS 26's grammar: no background, a round back key
/// and the page's own keys as glass (HeaderKey), the title straight on the
/// page between them. Content stops beneath it under a soft [NovaTopFade].
class NovaNavBar extends StatelessWidget implements PreferredSizeWidget {
  const NovaNavBar({
    super.key,
    this.title,
    this.trailing,
    this.leading,
    this.backKey,
    this.language = 'zh',
  });
  final String? title;
  final Widget? trailing;

  /// In place of the back key, e.g. an editor's 取消.
  final Widget? leading;
  final Key? backKey;
  final String language;

  @override
  Size get preferredSize => const Size.fromHeight(56);

  @override
  Widget build(BuildContext context) {
    final title = this.title;
    // As AppBar: a back key only where there is somewhere to go back to.
    final route = ModalRoute.of(context);
    final back = leading == null && (route?.impliesAppBarDismissal ?? false);
    // A full-screen dialog closes, as AppBar's ✕.
    final close = route is PageRoute && route.fullscreenDialog;
    // And it set the status bar's text for the page; the theme says how.
    final overlay = Theme.of(context).appBarTheme.systemOverlayStyle;
    final bar = SafeArea(
      bottom: false,
      child: MediaQuery.withClampedTextScaling(
        maxScaleFactor: 1.3,
        child: SizedBox(
          height: preferredSize.height,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
            child: NavigationToolbar(
              leading: !back
                  ? leading
                  : HeaderKey(
                      key: backKey,
                      icon: close ? LucideIcons.x : LucideIcons.chevronLeft,
                      tooltip: close
                          ? (language == 'zh' ? '关闭' : 'Close')
                          : (language == 'zh' ? '返回' : 'Back'),
                      mirror:
                          !close &&
                          Directionality.of(context) == TextDirection.rtl,
                      onPressed: () => Navigator.maybePop(context),
                    ),
              middle: title == null
                  ? null
                  : Semantics(
                      header: true,
                      namesRoute: true,
                      child: Text(
                        title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: Nova.text,
                          fontSize: 17,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
              trailing: trailing,
              middleSpacing: 10,
            ),
          ),
        ),
      ),
    );
    return overlay == null
        ? bar
        : AnnotatedRegion<SystemUiOverlayStyle>(value: overlay, child: bar);
  }
}

/// A pushed page's bar: on glass, [bar]'s title, leading and actions laid
/// out as a [NovaNavBar] (no background, the title on the page); [bar]
/// itself everywhere else.
PreferredSizeWidget novaPageBar(AppBar bar, {String language = 'zh'}) {
  if (!novaGlassAvailable) return bar;
  // A plain icon key becomes a glass one, as on the bar's other side.
  // One built for a context (a menu's anchor) is turned once it is built.
  Widget glass(Widget action) => switch (action) {
    IconButton(:final Icon icon) when icon.icon != null => HeaderKey(
      key: action.key,
      icon: icon.icon,
      tooltip: action.tooltip ?? '',
      onPressed: action.onPressed,
    ),
    Builder(:final builder) => Builder(
      key: action.key,
      builder: (context) => glass(builder(context)),
    ),
    _ => action,
  };
  final actions = [
    for (final action in bar.actions ?? const <Widget>[])
      if (action is! SizedBox) glass(action),
  ];
  final title = bar.title;
  return NovaNavBar(
    title: title is Text ? title.data ?? title.textSpan?.toPlainText() : null,
    leading: bar.leading == null ? null : glass(bar.leading!),
    trailing: actions.isEmpty
        ? null
        : Row(mainAxisSize: MainAxisSize.min, spacing: 6, children: actions),
    language: language,
  );
}

/// How far a pushed page's content takes to fade out under [novaPageBar].
const novaPageFade = 14.0;

/// A pushed page's body under [novaPageBar]: on glass the bar has no
/// background, so what scrolls up fades out at its lower edge instead of
/// stopping at a hard line. No blur, as everywhere (see [novaScrollEdgeStops]).
Widget novaPageBody(Widget body) =>
    novaGlassAvailable ? NovaTopFade(height: novaPageFade, child: body) : body;

/// How far content takes to come in under a header: NearSide's one scroll edge.
const novaScrollEdgeLength = 56.0;

/// The colours and stops of NearSide's scroll edge, for a mask over a box
/// [height] tall: content is clear above [clearUntil] and comes in over
/// [length] points on a smoothstep curve, so there is no line where it starts.
/// No blur: iOS keeps stale samples behind a BackdropFilter.
(List<Color>, List<double>) novaScrollEdgeStops(
  double height,
  double clearUntil, {
  double length = novaScrollEdgeLength,
}) {
  final h = height <= 0 ? 1.0 : height;
  final colors = <Color>[const Color(0x00000000)];
  final stops = <double>[0];
  const steps = 8;
  for (var i = 0; i <= steps; i++) {
    final t = i / steps;
    colors.add(Color.fromRGBO(0, 0, 0, t * t * (3 - 2 * t)));
    stops.add(((clearUntil + length * t) / h).clamp(0.0, 1.0));
  }
  return (colors, stops);
}

/// The scroll edge under a bar without a background: content fades out over
/// its top [height] points instead of stopping at a hard line.
class NovaTopFade extends StatelessWidget {
  const NovaTopFade({super.key, required this.child, this.height = 14});
  final Widget child;
  final double height;

  @override
  Widget build(BuildContext context) => ShaderMask(
    blendMode: BlendMode.dstIn,
    shaderCallback: (bounds) => LinearGradient(
      begin: Alignment.topCenter,
      end: Alignment.bottomCenter,
      colors: const [Color(0x00000000), Color(0xFF000000)],
      stops: [0, (height / bounds.height).clamp(0, 1)],
    ).createShader(bounds),
    child: child,
  );
}
