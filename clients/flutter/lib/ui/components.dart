import '../ui/motion.dart';
import 'dart:async';

import 'dart:math' as math;
import 'package:flutter/cupertino.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'local_dialog.dart';
import 'nova_menu.dart';
import 'strings.dart';
import 'glass.dart';
import 'home_header.dart' show novaPageBar, novaPageBody;
import 'theme.dart';
import 'nova_notice.dart';
import 'date_words.dart';

/// iOS inset-grouped section in NearSide colours.
/// Runs [onHold] once [child] is held still for [duration]. Nothing shows
/// while it is held; a null [onHold] leaves [child] as it is.
class LongHold extends StatelessWidget {
  const LongHold({super.key, required this.child, this.onHold});
  static const duration = Duration(seconds: 5);
  final Widget child;
  final VoidCallback? onHold;

  @override
  Widget build(BuildContext context) {
    final hold = onHold;
    if (hold == null) return child;
    return RawGestureDetector(
      behavior: HitTestBehavior.opaque,
      gestures: {
        LongPressGestureRecognizer:
            GestureRecognizerFactoryWithHandlers<LongPressGestureRecognizer>(
              () => LongPressGestureRecognizer(duration: duration),
              (recognizer) => recognizer.onLongPress = () {
                unawaited(HapticFeedback.mediumImpact());
                hold();
              },
            ),
      },
      child: child,
    );
  }
}

class NovaSection extends StatefulWidget {
  const NovaSection({
    super.key,
    required this.children,
    this.header,
    this.footer,
    this.trailing,
    this.onHeaderTap,
    this.onHeaderHold,
    this.surface,
    this.margin = const EdgeInsets.fromLTRB(16, 0, 16, 10),
    this.raised,
    this.infoLabel,
  });
  final List<Widget> children;

  /// With it, [footer] is an explanation that waits behind an ⓘ in the
  /// header row, labelled so (board ui-polish-1209). Once opened it stays
  /// open while the app runs.
  final String? infoLabel;

  /// Lifts the rows off a non-white ground ([novaBackground]) as a
  /// [NovaLevel.resting] card, its header a step bolder. The list clips its
  /// rows, which would clip a shadow too, so the card is drawn around it.
  /// Null raises it on a [NovaPage]'s ground.
  final bool? raised;
  final String? header, footer;
  final Widget? trailing;
  final VoidCallback? onHeaderTap;

  /// Runs after the header is held for [LongHold.duration], with no cue
  /// while held: a way in that is not shown.
  final VoidCallback? onHeaderHold;
  final EdgeInsetsGeometry margin;

  /// Row background, [Nova.cell] by default; use [Nova.sheetCell] when the
  /// section sits on [Nova.sheet].
  final Color? surface;

  @override
  State<NovaSection> createState() => _NovaSectionState();
}

class _NovaSectionState extends State<NovaSection> {
  /// Explanations opened since launch, by their text.
  static final _opened = <String>{};

  List<Widget> get children => widget.children;
  bool? get raisedSetting => widget.raised;
  String? get header => widget.header;
  Widget? get trailing => widget.trailing;
  VoidCallback? get onHeaderTap => widget.onHeaderTap;
  EdgeInsetsGeometry get margin => widget.margin;
  Color? get surface => widget.surface;

  bool get _explained =>
      widget.infoLabel == null || _opened.contains(widget.footer);

  String? get footer => _explained ? widget.footer : null;

  void _toggle() => setState(() {
    final text = widget.footer;
    if (text == null) return;
    if (!_opened.remove(text)) _opened.add(text);
  });

  @override
  Widget build(BuildContext context) {
    final info = widget.infoLabel != null && widget.footer != null
        ? InfoKey(
            key: const ValueKey('section.info'),
            on: _explained,
            label: widget.infoLabel!,
            size: 15,
            onPressed: _toggle,
          )
        : null;
    final ground = NovaGround.of(context) != null;
    final raised = raisedSetting ?? ground;
    final rows = surface ?? (ground ? Nova.sheetCell : Nova.cell);
    final headerWidget = header == null && info == null
        ? null
        : LongHold(
            onHold: widget.onHeaderHold,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: onHeaderTap,
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      header ?? '',
                      style: TextStyle(
                        color: Nova.secondary,
                        fontSize: 13,
                        fontWeight: raised ? FontWeight.w600 : FontWeight.w500,
                      ),
                    ),
                  ),
                  ?trailing,
                  // Tucked into the header's own height.
                  if (info != null)
                    SizedBox(
                      width: 36,
                      height: 20,
                      child: OverflowBox(maxHeight: 36, child: info),
                    ),
                ],
              ),
            ),
          );
    final footerWidget = footer == null
        ? null
        : Text(footer!, style: TextStyle(color: Nova.secondary, fontSize: 13));
    Widget list() => CupertinoListSection.insetGrouped(
      backgroundColor: Colors.transparent,
      decoration: BoxDecoration(
        color: rows,
        borderRadius: BorderRadius.circular(NovaRadius.panel),
      ),
      separatorColor: Nova.separator,
      margin: raised ? EdgeInsets.zero : margin,
      header: raised ? null : headerWidget,
      footer: raised ? null : footerWidget,
      children: children,
    );
    if (!raised) return list();
    final contrast = MediaQuery.highContrastOf(context);
    return Padding(
      padding: margin,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // The list's own inset-grouped header margin, less [margin].
          if (headerWidget != null)
            Padding(
              padding: const EdgeInsetsDirectional.fromSTEB(4, 16, 4, 6),
              child: headerWidget,
            ),
          // Nothing to list yet: the header and footer alone, no empty card.
          if (children.isNotEmpty)
            DecoratedBox(
              decoration: novaSurface(
                context,
                level: NovaLevel.resting,
                radius: BorderRadius.circular(NovaRadius.panel),
              ),
              // Inside the hairline, so the rows don't paint over it.
              child: Padding(
                padding: EdgeInsets.all(contrast ? 1 : .6),
                child: list(),
              ),
            ),
          if (footerWidget != null)
            Padding(
              padding: const EdgeInsetsDirectional.fromSTEB(4, 6, 4, 0),
              child: footerWidget,
            ),
        ],
      ),
    );
  }
}

/// An ⓘ that shows or hides the explanations next to it; tinted while
/// they show. 36 pt to tap.
class InfoKey extends StatelessWidget {
  const InfoKey({
    super.key,
    required this.on,
    required this.label,
    required this.onPressed,
    this.size = 16,
  });
  final bool on;
  final String label;
  final VoidCallback onPressed;
  final double size;

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    toggled: on,
    label: label,
    child: GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onPressed,
      child: SizedBox.square(
        dimension: 36,
        child: Center(
          child: AnimatedContainer(
            duration: MediaQuery.disableAnimationsOf(context)
                ? Duration.zero
                : NovaMotion.quick,
            curve: NovaMotion.standard,
            width: size + 8,
            height: size + 8,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: on ? Nova.accent.withValues(alpha: .12) : null,
            ),
            child: ExcludeSemantics(
              child: Icon(
                LucideIcons.info,
                size: size,
                color: on ? Nova.accent : Nova.tertiary,
              ),
            ),
          ),
        ),
      ),
    ),
  );
}

class NovaTile extends StatelessWidget {
  const NovaTile({
    super.key,
    required this.title,
    this.subtitle,
    this.leading,
    this.trailing,
    this.onTap,
    this.titleLines = 3,
    this.surface,
    this.leadingSize = 26,
    this.titleDetail,
    this.titleTag,
    this.muted = false,
    this.destructive = false,
  });
  final String title;

  /// Red title, for an action that loses something (清空主对话).
  final bool destructive;

  /// Short state after the title on the same line, in the secondary ink
  /// (「技能 · 2 个已启用」).
  final String? titleDetail;

  /// A small label after the title, such as 「自定义」.
  final String? titleTag;

  /// Greys the title out, for something switched off.
  final bool muted;
  final Widget? subtitle, leading, trailing;
  final VoidCallback? onTap;
  final int titleLines;
  final Color? surface;

  /// The box the leading widget is fitted into; [AppIconTile] rows use its
  /// own size.
  final double leadingSize;
  @override
  Widget build(BuildContext context) => CupertinoListTile(
    backgroundColor:
        surface ??
        (NovaGround.of(context) != null ? Nova.sheetCell : Nova.cell),
    backgroundColorActivated: Nova.cellPressed,
    padding: const EdgeInsetsDirectional.fromSTEB(16, 11, 14, 11),
    leadingSize: leadingSize,
    leadingToTitle: 12,
    leading: leading,
    title: Text.rich(
      TextSpan(
        text: title,
        children: [
          if (titleDetail != null)
            TextSpan(
              text: ' · $titleDetail',
              style: TextStyle(color: Nova.secondary),
            ),
          if (titleTag != null)
            WidgetSpan(
              alignment: PlaceholderAlignment.middle,
              child: Container(
                margin: const EdgeInsets.only(left: 6),
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                decoration: BoxDecoration(
                  color: Nova.inset,
                  borderRadius: BorderRadius.circular(NovaRadius.control),
                ),
                child: Text(
                  titleTag!,
                  style: TextStyle(color: Nova.secondary, fontSize: 11),
                ),
              ),
            ),
        ],
      ),
      maxLines: titleLines,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
        color: muted
            ? Nova.tertiary
            : destructive
            ? Nova.red
            : Nova.text,
        fontSize: 16,
        height: 1.3,
      ),
    ),
    subtitle: subtitle == null
        ? null
        : DefaultTextStyle.merge(
            style: TextStyle(color: Nova.secondary, fontSize: 13, height: 1.35),
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
            child: Padding(
              padding: const EdgeInsets.only(top: 3),
              child: subtitle!,
            ),
          ),
    trailing: trailing,
    onTap: onTap,
  );
}

/// Secondary line made of short parts; urgent parts render in amber.
class MetaLine extends StatelessWidget {
  const MetaLine(this.parts, {super.key, this.urgent = const {}});
  final List<String?> parts;
  final Set<String> urgent;
  @override
  Widget build(BuildContext context) {
    final visible = parts.whereType<String>().where((p) => p.isNotEmpty);
    return Text.rich(
      TextSpan(
        children: [
          for (final (i, part) in visible.indexed) ...[
            if (i > 0) const TextSpan(text: ' · '),
            TextSpan(
              text: part,
              style: urgent.contains(part)
                  ? TextStyle(color: Nova.amber)
                  : null,
            ),
          ],
        ],
      ),
    );
  }
}

class RoundCheck extends StatelessWidget {
  const RoundCheck({super.key, required this.value, this.onChanged});
  final bool value;
  final ValueChanged<bool>? onChanged;
  @override
  Widget build(BuildContext context) => Semantics(
    checked: value,
    button: true,
    enabled: onChanged != null,
    child: GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onChanged == null
          ? null
          : () {
              // Completing gets a tick under the finger; undoing stays quiet.
              if (!value) unawaited(HapticFeedback.selectionClick());
              onChanged!(!value);
            },
      child: SizedBox(
        width: 26,
        height: 26,
        child: Center(
          child: AnimatedContainer(
            duration: NovaMotion.quick,
            curve: NovaMotion.standard,
            width: 22,
            height: 22,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: value ? Nova.accent : Colors.transparent,
              border: Border.all(
                color: value
                    ? Nova.accent
                    : onChanged == null
                    ? Nova.tertiary
                    : Nova.secondary,
                width: 1.6,
              ),
            ),
            // Completing is a milestone: the mark settles in.
            child: NovaSwitcher.icon(
              child: value
                  ? Icon(
                      LucideIcons.check,
                      key: const ValueKey(true),
                      size: 15,
                      color: Nova.onAccent,
                    )
                  : const SizedBox.shrink(key: ValueKey(false)),
            ),
          ),
        ),
      ),
    ),
  );
}

class ProgressRing extends StatelessWidget {
  const ProgressRing({super.key, required this.done, required this.total});
  final num done, total;
  @override
  Widget build(BuildContext context) => SizedBox(
    width: 26,
    height: 26,
    child: CustomPaint(
      painter: _Ring(total > 0 ? (done / total).clamp(0, 1).toDouble() : 0),
    ),
  );
}

class _Ring extends CustomPainter {
  _Ring(this.value);
  final double value;
  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.6
      ..strokeCap = StrokeCap.round;
    canvas.drawArc(
      rect.deflate(2),
      0,
      math.pi * 2,
      false,
      paint..color = Nova.separator,
    );
    if (value > 0) {
      canvas.drawArc(
        rect.deflate(2),
        -math.pi / 2,
        math.pi * 2 * value,
        false,
        paint..color = Nova.accent,
      );
    }
  }

  @override
  bool shouldRepaint(_Ring old) => old.value != value;
}

/// Quiet empty state inside a grouped list. With a [title] it becomes a
/// friendlier invitation: a bigger glyph, a line in NearSide's voice, and up to
/// two [actions] (the first filled, the rest as text buttons).
class EmptyNote extends StatelessWidget {
  const EmptyNote(
    this.text, {
    super.key,
    this.icon,
    this.glyph,
    this.title,
    this.actions = const [],
  });
  final String text;
  final IconData? icon;

  /// Drawn in place of [icon].
  final Widget? glyph;
  final String? title;
  final List<({String label, VoidCallback? onPressed})> actions;

  @override
  Widget build(BuildContext context) => Padding(
    padding: title == null
        ? const EdgeInsets.fromLTRB(32, 28, 32, 24)
        : const EdgeInsets.fromLTRB(32, 40, 32, 28),
    child: Column(
      children: [
        if (glyph case final glyph?)
          glyph
        else if (icon != null)
          Icon(icon, size: 30, color: Nova.tertiary),
        if (icon != null || glyph != null)
          SizedBox(height: title == null ? 10 : 16),
        if (title case final title?) ...[
          Text(
            title,
            textAlign: TextAlign.center,
            style: TextStyle(
              color: Nova.text,
              fontSize: 18,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 6),
        ],
        Text(
          text,
          textAlign: TextAlign.center,
          style: TextStyle(color: Nova.secondary, fontSize: 14, height: 1.45),
        ),
        if (actions.isNotEmpty) ...[
          const SizedBox(height: 18),
          Wrap(
            alignment: WrapAlignment.center,
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final (i, action) in actions.indexed)
                i == 0
                    ? FilledButton(
                        onPressed: action.onPressed,
                        child: Text(action.label),
                      )
                    : TextButton(
                        onPressed: action.onPressed,
                        child: Text(action.label),
                      ),
            ],
          ),
        ],
      ],
    ),
  );
}

/// One rounded block for longer content (reminders, suggestions, summaries).
class NovaCard extends StatelessWidget {
  const NovaCard({super.key, required this.child, this.onTap});
  final Widget child;
  final VoidCallback? onTap;
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
    child: Material(
      color: NovaGround.of(context) != null ? Nova.sheetCell : Nova.cell,
      borderRadius: BorderRadius.circular(12),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(padding: const EdgeInsets.all(16), child: child),
      ),
    ),
  );
}

/// A grouped-list row with a trailing iOS switch (never a Material `Switch`).
class NovaSwitchRow extends StatelessWidget {
  const NovaSwitchRow({
    super.key,
    required this.title,
    required this.value,
    required this.onChanged,
    this.subtitle,
    this.leading,
    this.surface,
  });
  final String title;
  final String? subtitle;
  final Widget? leading;
  final Color? surface;
  final bool value;
  final ValueChanged<bool>? onChanged;
  @override
  Widget build(BuildContext context) => NovaTile(
    title: title,
    surface: surface,
    subtitle: subtitle == null ? null : Text(subtitle!),
    leading: leading,
    onTap: onChanged == null ? null : () => onChanged!(!value),
    trailing: CupertinoSwitch(
      value: value,
      activeTrackColor: Nova.accent,
      onChanged: onChanged,
    ),
  );
}

/// Quiet recessed well behind a row icon.
///
/// Icons read in body ink on [Nova.inset]. [color] tints both icon and well:
/// a meaning (danger, warning) or the row's group ([NovaHue]); on a
/// [NovaPage] it defaults to the page's hue. High contrast adds an edge in
/// the same colour.
class NovaIconTile extends StatelessWidget {
  const NovaIconTile(this.icon, {super.key, this.color});
  final IconData icon;
  final Color? color;
  @override
  Widget build(BuildContext context) {
    final color = this.color ?? NovaGround.of(context)?.hue;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: color?.withValues(alpha: Nova.dark ? .18 : .12) ?? Nova.inset,
        borderRadius: BorderRadius.circular(NovaRadius.control),
        border: color != null && MediaQuery.highContrastOf(context)
            ? Border.all(color: color)
            : null,
      ),
      child: SizedBox(
        width: 30,
        height: 30,
        child: Icon(icon, size: 17, color: color ?? Nova.text),
      ),
    );
  }
}

/// An iOS-style app icon: a continuous-corner square (22.5% radius) filled
/// with one colour, its mark taking about 55% of it. A white square gets a
/// hairline so it holds its edge on a light row. The colours are the
/// service's own and stay the same in the dark palette.
class AppIconTile extends StatelessWidget {
  const AppIconTile({
    super.key,
    required this.color,
    required this.child,
    this.size = 30,
    this.glyph = .55,
  });

  /// Apple's own app icons (Maps, Calendar, Photos), shown 1:1 from the
  /// bundled artwork: a flat square clipped to the continuous corner here.
  /// The artwork is Apple's; see docs/ASSET_PUBLICATION.md.
  factory AppIconTile._apple(String name, Key? key, double size) => AppIconTile(
    key: key,
    color: const Color(0x00000000),
    size: size,
    glyph: 1,
    child: Image.asset(
      'assets/apple_icons/$name.png',
      fit: BoxFit.cover,
      filterQuality: FilterQuality.high,
    ),
  );

  /// Calendar. The parameters are kept for callers; the icon is static.
  factory AppIconTile.calendar({
    Key? key,
    DateTime? now,
    String language = 'zh',
    double size = 30,
  }) => AppIconTile._apple('calendar', key, size);

  factory AppIconTile.photos({Key? key, double size = 30}) =>
      AppIconTile._apple('photos', key, size);

  factory AppIconTile.notifications({Key? key, double size = 30}) =>
      AppIconTile(
        key: key,
        color: const Color(0xffe5484d),
        size: size,
        child: const CustomPaint(painter: _GlyphPainter(_Glyph.bell)),
      );

  /// Weather: a yellow sun behind a white cloud on blue sky.
  factory AppIconTile.weather({Key? key, double size = 30}) => AppIconTile(
    key: key,
    color: const Color(0xff3d8bf2),
    size: size,
    glyph: 1,
    child: const CustomPaint(painter: _WeatherPainter()),
  );

  /// Maps is Apple's icon; Music and Alarms keep a symbol on their colour.
  factory AppIconTile.maps({Key? key, double size = 30}) =>
      AppIconTile._apple('maps', key, size);

  factory AppIconTile.music({Key? key, double size = 30}) => AppIconTile.symbol(
    LucideIcons.music,
    key: key,
    color: const Color(0xfffa2d48),
    size: size,
  );

  factory AppIconTile.alarms({Key? key, double size = 30}) =>
      AppIconTile.symbol(
        LucideIcons.alarmClock,
        key: key,
        color: const Color(0xffff9f0a),
        size: size,
      );

  factory AppIconTile.search({Key? key, double size = 30}) => AppIconTile(
    key: key,
    color: const Color(0xff2f62de),
    size: size,
    child: const CustomPaint(painter: _GlyphPainter(_Glyph.search)),
  );

  /// Location: a white arrow pointing up and right on blue.
  factory AppIconTile.location({Key? key, double size = 30}) => AppIconTile(
    key: key,
    color: const Color(0xff2f62de),
    size: size,
    child: const CustomPaint(painter: _GlyphPainter(_Glyph.locate)),
  );

  /// A custom MCP server, or adding one: a plug on grey.
  factory AppIconTile.mcp({Key? key, double size = 30}) => AppIconTile(
    key: key,
    color: const Color(0xff656e79),
    size: size,
    child: const CustomPaint(painter: _GlyphPainter(_Glyph.plug)),
  );

  /// A service's own logo on white, the ground it is drawn for.
  factory AppIconTile.asset(String asset, {Key? key, double size = 30}) =>
      AppIconTile(
        key: key,
        color: _white,
        size: size,
        glyph: .8,
        child: Image.asset(asset, filterQuality: FilterQuality.medium),
      );

  /// A service's own full-bleed app icon (Tencent Docs, DiDi), shown 1:1 and
  /// clipped to the continuous corner like Apple's.
  factory AppIconTile.appIcon(String asset, {Key? key, double size = 30}) =>
      AppIconTile(
        key: key,
        color: const Color(0x00000000),
        size: size,
        glyph: 1,
        child: Image.asset(
          asset,
          fit: BoxFit.cover,
          filterQuality: FilterQuality.high,
        ),
      );

  /// Any other row: a white symbol on [color].
  factory AppIconTile.symbol(
    IconData icon, {
    Key? key,
    Color color = const Color(0xff656e79),
    double size = 30,
  }) => AppIconTile(
    key: key,
    color: color,
    size: size,
    child: FittedBox(child: Icon(icon, color: _white)),
  );

  static const _white = Color(0xffffffff);
  final Color color;
  final Widget child;
  final double size;

  /// The share of the side the mark takes.
  final double glyph;

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: SizedBox.square(
      dimension: size,
      child: DecoratedBox(
        decoration: ShapeDecoration(
          color: color,
          shape: RoundedSuperellipseBorder(
            borderRadius: BorderRadius.circular(size * .225),
            side: color == _white
                ? const BorderSide(
                    color: Color(0xffdde2ea),
                    strokeAlign: BorderSide.strokeAlignInside,
                  )
                : BorderSide.none,
          ),
        ),
        child: ClipRSuperellipse(
          borderRadius: BorderRadius.circular(size * .225),
          child: Center(
            child: SizedBox.square(dimension: size * glyph, child: child),
          ),
        ),
      ),
    ),
  );
}

enum _Glyph { bell, search, locate, plug }

/// White line marks drawn on a 24-unit grid.
class _GlyphPainter extends CustomPainter {
  const _GlyphPainter(this.glyph);
  final _Glyph glyph;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.scale(size.width / 24, size.height / 24);
    Paint stroke(double width) => Paint()
      ..color = const Color(0xffffffff)
      ..style = PaintingStyle.stroke
      ..strokeWidth = width
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    final fill = Paint()..color = const Color(0xffffffff);
    switch (glyph) {
      case _Glyph.bell:
        final body = Path()
          ..moveTo(6, 8)
          ..arcToPoint(const Offset(18, 8), radius: const Radius.circular(6))
          ..cubicTo(18, 15, 21, 17, 21, 17)
          ..lineTo(3, 17)
          ..cubicTo(3, 17, 6, 15, 6, 8)
          ..close();
        canvas
          ..drawPath(body, fill)
          ..drawPath(body, stroke(1.6))
          ..drawPath(
            Path()
              ..moveTo(10.3, 21)
              ..arcToPoint(
                const Offset(13.7, 21),
                radius: const Radius.circular(1.94),
                clockwise: false,
              ),
            stroke(1.6),
          );
      case _Glyph.search:
        canvas
          ..drawCircle(const Offset(11, 11), 7, stroke(2.4))
          ..drawLine(
            const Offset(20, 20),
            const Offset(16.5, 16.5),
            stroke(2.4),
          );
      case _Glyph.locate:
        final arrow = Path()
          ..moveTo(20.5, 3.5)
          ..lineTo(13, 21)
          ..lineTo(11, 13)
          ..lineTo(3, 11)
          ..close();
        canvas.drawPath(arrow, fill);
      case _Glyph.plug:
        final line = stroke(2.2);
        canvas
          ..drawLine(const Offset(12, 22), const Offset(12, 17), line)
          ..drawLine(const Offset(9, 8), const Offset(9, 2), line)
          ..drawLine(const Offset(15, 8), const Offset(15, 2), line)
          ..drawPath(
            Path()
              ..moveTo(18, 8)
              ..lineTo(18, 13)
              ..arcToPoint(
                const Offset(14, 17),
                radius: const Radius.circular(4),
              )
              ..lineTo(10, 17)
              ..arcToPoint(
                const Offset(6, 13),
                radius: const Radius.circular(4),
              )
              ..lineTo(6, 8)
              ..close(),
            line,
          );
    }
  }

  @override
  bool shouldRepaint(_GlyphPainter old) => old.glyph != glyph;
}

/// The whole tile on a 64-unit grid: the sun up left, a cloud in front.
class _WeatherPainter extends CustomPainter {
  const _WeatherPainter();

  @override
  void paint(Canvas canvas, Size size) {
    canvas.scale(size.width / 64, size.height / 64);
    canvas.drawCircle(
      const Offset(23, 23),
      11,
      Paint()..color = const Color(0xffffd24a),
    );
    // A 24-unit cloud scaled into the box 16…58.
    canvas
      ..translate(16, 16)
      ..scale(42 / 24);
    canvas.drawPath(
      Path()
        ..moveTo(17, 19)
        ..lineTo(8, 19)
        ..arcToPoint(
          const Offset(9, 9.1),
          radius: const Radius.circular(5),
          largeArc: true,
        )
        ..arcToPoint(const Offset(19.5, 11), radius: const Radius.circular(5.5))
        ..arcToPoint(const Offset(17, 19), radius: const Radius.circular(4))
        ..close(),
      Paint()..color = const Color(0xffffffff),
    );
  }

  @override
  bool shouldRepaint(_WeatherPainter old) => false;
}

enum NovaTone { neutral, active, success, warning, danger }

/// Small rounded status label (running, waiting, done...), tinted from the palette.
class NovaStatusChip extends StatelessWidget {
  const NovaStatusChip(this.label, {super.key, this.tone = NovaTone.neutral});
  final String label;
  final NovaTone tone;
  @override
  Widget build(BuildContext context) {
    final color = switch (tone) {
      NovaTone.active || NovaTone.success => Nova.accent,
      NovaTone.warning => Nova.amber,
      NovaTone.danger => Nova.red,
      NovaTone.neutral => Nova.secondary,
    };
    return DecoratedBox(
      decoration: BoxDecoration(
        color: color.withValues(alpha: .12),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
        child: Text(
          label,
          style: TextStyle(
            color: color,
            fontSize: 12,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
    );
  }
}

/// Inline message bar for errors and warnings, replacing bare coloured text.
class NovaNotice extends StatelessWidget {
  const NovaNotice(this.text, {super.key, this.tone = NovaTone.danger});
  final String text;
  final NovaTone tone;

  @override
  Widget build(BuildContext context) {
    final color = tone == NovaTone.warning ? Nova.amber : Nova.red;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 10),
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: color.withValues(alpha: .1),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: SelectableText(
            text,
            style: TextStyle(color: color, fontSize: 14, height: 1.4),
          ),
        ),
      ),
    );
  }
}

/// What a [NovaPage] tells the sections, rows and icon wells on it: the
/// rows sit raised on [novaBackground], and an icon given no colour takes
/// [hue]. Sheets and the home tabs have none, so they keep their own look.
class NovaGround extends InheritedWidget {
  const NovaGround({super.key, required this.hue, required super.child});
  final Color hue;
  static NovaGround? of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<NovaGround>();

  @override
  bool updateShouldNotify(NovaGround old) => old.hue != hue;
}

/// Shared shell for pushed secondary screens: the settings ground (cool to
/// warm, plain sheet in high contrast), raised white groups and a centered
/// title, as on Settings itself. [hue] tints icons given no colour; the
/// accent by default.
class NovaPage extends StatelessWidget {
  const NovaPage({
    super.key,
    required this.title,
    required this.body,
    this.actions,
    this.floatingActionButton,
    this.leading,
    this.hue,
  });
  final String title;
  final Widget body;
  final Widget? leading;
  final List<Widget>? actions;
  final Widget? floatingActionButton;
  final Color? hue;
  @override
  Widget build(BuildContext context) {
    final contrast = MediaQuery.highContrastOf(context);
    return DecoratedBox(
      decoration: contrast ? BoxDecoration(color: Nova.sheet) : novaBackground,
      child: Scaffold(
        backgroundColor: Colors.transparent,
        appBar: novaPageBar(
          language: Localizations.localeOf(context).languageCode,
          AppBar(
            backgroundColor: Colors.transparent,
            surfaceTintColor: Colors.transparent,
            centerTitle: true,
            leading: leading,
            title: Text(
              title,
              style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600),
            ),
            actions: actions,
          ),
        ),
        floatingActionButton: floatingActionButton,
        body: novaPageBody(NovaGround(hue: hue ?? Nova.accent, child: body)),
      ),
    );
  }
}

/// Plain accent text action, iOS style.
class LinkAction extends StatelessWidget {
  const LinkAction(this.label, {super.key, this.onPressed, this.muted = false});
  final String label;
  final VoidCallback? onPressed;
  final bool muted;
  @override
  Widget build(BuildContext context) => CupertinoButton(
    padding: const EdgeInsets.only(right: 18, top: 6, bottom: 2),
    minimumSize: const Size(0, 30),
    onPressed: onPressed,
    child: Text(
      label,
      style: TextStyle(
        fontSize: 15,
        fontWeight: FontWeight.w500,
        color: onPressed == null
            ? Nova.tertiary
            : muted
            ? Nova.secondary
            : Nova.accent,
      ),
    ),
  );
}

String relativeTime(String? iso, String language, {DateTime? now}) {
  final time = iso == null ? null : DateTime.tryParse(iso)?.toLocal();
  if (time == null) return '';
  final current = now ?? DateTime.now(), zh = language == 'zh';
  final age = current.difference(time);
  if (age.inMinutes < 1) return zh ? '刚刚' : 'Just now';
  if (age.inHours < 1) {
    return zh ? '${age.inMinutes} 分钟前' : '${age.inMinutes}m ago';
  }
  if (age.inHours < 24 && time.day == current.day) {
    return zh ? '${age.inHours} 小时前' : '${age.inHours}h ago';
  }
  final days = DateUtils.dateOnly(
    current,
  ).difference(DateUtils.dateOnly(time)).inDays;
  if (days == 1) return zh ? '昨天' : 'Yesterday';
  if (days < 7 && days > 1) return zh ? '$days 天前' : '${days}d ago';
  return dayLabel(time, language, year: time.year != current.year);
}

/// Due date label and whether it is today or overdue.
({String text, bool urgent})? dueLabel(
  Object? due,
  String language, {
  DateTime? now,
}) {
  final day = due is String ? DateTime.tryParse(due) : null;
  if (day == null) return null;
  final today = DateUtils.dateOnly(now ?? DateTime.now());
  final diff = DateUtils.dateOnly(day).difference(today).inDays;
  final zh = language == 'zh';
  final text = diff < 0
      ? (zh
            ? '已逾期 · ${dayLabel(day, language)}'
            : 'Overdue · ${dayLabel(day, language)}')
      : diff == 0
      ? (zh ? '今天' : 'Today')
      : diff == 1
      ? (zh ? '明天' : 'Tomorrow')
      : dayLabel(day, language);
  return (text: text, urgent: diff <= 0);
}

typedef SheetAction = ({String value, String label, bool destructive});

Future<String?> showNovaActions(
  BuildContext context, {
  required String language,
  String? title,
  required List<SheetAction> actions,
  String? cancelLabel,
}) => showCupertinoModalPopup<String>(
  context: context,
  builder: (context) => CupertinoTheme(
    data: CupertinoThemeData(
      brightness: Nova.dark ? Brightness.dark : Brightness.light,
      primaryColor: Nova.accent,
    ),
    child: CupertinoActionSheet(
      title: title == null
          ? null
          : Text(title, maxLines: 10, overflow: TextOverflow.ellipsis),
      actions: [
        for (final action in actions)
          CupertinoActionSheetAction(
            isDestructiveAction: action.destructive,
            onPressed: () => Navigator.pop(context, action.value),
            child: Text(action.label),
          ),
      ],
      cancelButton: CupertinoActionSheetAction(
        isDefaultAction: true,
        onPressed: () => Navigator.pop(context),
        child: Text(cancelLabel ?? tr(language, 'Cancel')),
      ),
    ),
  ),
);

/// iOS-style sheet with Cancel · title · Save for one text field.
Future<String?> editTextSheet(
  BuildContext context, {
  required String language,
  required String title,
  String value = '',
  String? hint,
  int limit = 200,
  int lines = 1,
}) async {
  final controller = TextEditingController(text: value);
  final dirty = editedSince([controller]);
  final result = await showNovaSheet<String>(
    context,
    isScrollControlled: true,
    useSafeArea: true,
    enableDrag: false,
    builder: (context) => _DisposesWithSheet(
      controller: controller,
      child: UnsavedGuard(
        dirty: dirty,
        language: language,
        child: Padding(
          padding: EdgeInsets.only(
            bottom: MediaQuery.viewInsetsOf(context).bottom,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              SheetHeader(
                title: title,
                cancel: tr(language, 'Cancel'),
                done: tr(language, 'Save'),
                onDone: () => Navigator.pop(context, controller.text.trim()),
              ),
              // Header stays pinned; the field scrolls when the keyboard leaves little room.
              Flexible(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 20),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      TextField(
                        controller: controller,
                        autofocus: true,
                        maxLength: limit,
                        minLines: lines,
                        maxLines: math.max(lines, 6),
                        style: const TextStyle(fontSize: 16, height: 1.4),
                        decoration: InputDecoration(
                          hintText: hint,
                          counterStyle: TextStyle(
                            color: Nova.tertiary,
                            fontSize: 12,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );
  return result;
}

/// Disposes [controller] when the sheet's content leaves the tree: only then
/// has its closing animation stopped reading it. A keyboard that is still
/// going down keeps that animation running well past the next frame.
class _DisposesWithSheet extends StatefulWidget {
  const _DisposesWithSheet({required this.controller, required this.child});
  final TextEditingController controller;
  final Widget child;

  @override
  State<_DisposesWithSheet> createState() => _DisposesWithSheetState();
}

class _DisposesWithSheetState extends State<_DisposesWithSheet> {
  @override
  void dispose() {
    widget.controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

class SheetHeader extends StatelessWidget {
  const SheetHeader({
    super.key,
    required this.title,
    required this.cancel,
    required this.done,
    this.onDone,
    this.busy = false,
    this.doneKey,
  });
  final String title, cancel, done;
  final VoidCallback? onDone;

  /// Finds the done action (in tests).
  final Key? doneKey;

  /// While true the done action spins and cancel waits.
  final bool busy;
  @override
  Widget build(BuildContext context) => Column(
    children: [
      Container(
        margin: const EdgeInsets.only(top: 6),
        width: 36,
        height: 5,
        decoration: BoxDecoration(
          color: Nova.tertiary,
          borderRadius: BorderRadius.circular(3),
        ),
      ),
      SizedBox(
        height: 48,
        child: Row(
          children: [
            CupertinoButton(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              onPressed: busy ? null : () => Navigator.pop(context),
              child: Text(
                cancel,
                style: TextStyle(
                  color: busy ? Nova.tertiary : Nova.accent,
                  fontSize: 17,
                ),
              ),
            ),
            Expanded(
              child: Text(
                title,
                textAlign: TextAlign.center,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            CupertinoButton(
              key: doneKey,
              padding: const EdgeInsets.symmetric(horizontal: 16),
              onPressed: busy ? null : onDone,
              child: busy
                  ? const CupertinoActivityIndicator(
                      key: ValueKey('sheet.busy'),
                    )
                  : Text(
                      done,
                      style: TextStyle(
                        color: onDone == null ? Nova.tertiary : Nova.accent,
                        fontSize: 17,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
            ),
          ],
        ),
      ),
    ],
  );
}

/// The composer's send key, shown only while there is something to send or
/// stop: an empty composer leaves the row to typing and holding to talk.
class ComposerSendKey extends StatelessWidget {
  const ComposerSendKey({
    super.key,
    required this.visible,
    required this.child,
  });
  final bool visible;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final motion = NovaMotion.of(context);
    // On glass the key buds out of the pill's right end and draws back into
    // it; elsewhere, and under Reduce Motion, it only fades. Either way it is
    // tappable from the frame it appears.
    if (!novaGlassAvailable || motion.reduced) {
      return NovaSwitcher(
        duration: NovaMotion.quick,
        style: NovaSwitch.fade,
        child: visible
            ? KeyedSubtree(key: const ValueKey('send.visible'), child: child)
            : const SizedBox.shrink(key: ValueKey('send.hidden')),
      );
    }
    final grow = springDuration(NovaMotion.glass);
    return AnimatedSwitcher(
      duration: grow,
      reverseDuration: NovaMotion.exit(NovaMotion.base),
      switchInCurve: NovaSpringCurve(NovaMotion.glass),
      switchOutCurve: NovaMotion.leave,
      // On its way out the key is gone: no taps, focus or announcements.
      layoutBuilder: (current, previous) => Stack(
        alignment: Alignment.centerRight,
        clipBehavior: Clip.none,
        // The same wrapper in and out, keyed like the key it holds, so
        // leaving never remounts it (nor its native glass).
        children: [
          for (final old in previous) _leaving(old, true),
          if (current != null) _leaving(current, false),
        ],
      ),
      transitionBuilder: (child, animation) => FadeTransition(
        // The spring overshoots one; the fade only needs its first part.
        opacity: animation.drive(
          Animatable<double>.fromCallback((v) => (v / .4).clamp(0.0, 1.0)),
        ),
        child: ScaleTransition(
          scale: Tween(begin: .2, end: 1.0).animate(animation),
          alignment: Alignment.centerRight,
          child: SlideTransition(
            position: Tween(
              begin: const Offset(.35, 0),
              end: Offset.zero,
            ).animate(animation),
            child: child,
          ),
        ),
      ),
      child: visible
          ? KeyedSubtree(key: const ValueKey('send.visible'), child: child)
          : const SizedBox.shrink(key: ValueKey('send.hidden')),
    );
  }
}

Widget _leaving(Widget child, bool gone) => IgnorePointer(
  key: child.key,
  ignoring: gone,
  child: ExcludeFocus(
    excluding: gone,
    child: ExcludeSemantics(excluding: gone, child: child),
  ),
);

/// The send key's own material: on iOS 26 a drop of NearSide-blue glass under a
/// clear [IconButton]; elsewhere the button keeps its solid fill.
class ComposerSendGlass extends StatelessWidget {
  const ComposerSendGlass({super.key, required this.child});
  final IconButton child;

  @override
  Widget build(BuildContext context) {
    if (!novaGlassAvailable) return child;
    final button = child;
    return NovaGlass(
      fallback: const BoxDecoration(),
      tint: Nova.accent,
      child: IconButton(
        key: button.key,
        tooltip: button.tooltip,
        onPressed: button.onPressed,
        icon: button.icon,
        style: IconButton.styleFrom(
          backgroundColor: Colors.transparent,
          foregroundColor: Nova.onAccent,
          disabledBackgroundColor: Colors.transparent,
          disabledForegroundColor: Nova.onAccent.withValues(alpha: .5),
        ),
      ),
    );
  }
}

/// A chat message that offers copy, and regenerate where [onRegenerate] is
/// given, when held. Messages carry no row of keys of their own.
class MessageHold extends StatelessWidget {
  const MessageHold({
    super.key,
    required this.copy,
    required this.language,
    required this.child,
    this.onRegenerate,
    this.feedback,
    this.onFeedback,
    this.onDelete,
    this.onReadAloud,
    this.readingAloud = false,
  });

  /// Offers 「朗读」 when set, or 「停止朗读」 while [readingAloud].
  final VoidCallback? onReadAloud;
  final bool readingAloud;

  /// The text 「复制」 copies; empty offers no copy.
  final String copy;
  final String language;
  final VoidCallback? onRegenerate;

  /// The feedback shown as chosen: `like`, `dislike` or null.
  final String? feedback;

  /// Offers 「有用 / 没用」 when set, and gets the value to store: the item
  /// chosen, or null when it is the one shown as chosen.
  final ValueChanged<String?>? onFeedback;

  /// Offers 「删除」 when set: hides the message from this chat.
  final VoidCallback? onDelete;
  final Widget child;

  String _t(String zh, String en) => language == 'zh' ? zh : en;

  Future<void> _menu(BuildContext context, Offset at) async {
    unawaited(HapticFeedback.mediumImpact());
    final items = [
      if (copy.isNotEmpty)
        NovaMenuItem(
          key: const ValueKey('message.copy'),
          value: 'copy',
          title: _t('复制', 'Copy'),
          icon: LucideIcons.copy,
        ),
      if (onReadAloud != null)
        NovaMenuItem(
          key: const ValueKey('message.read'),
          value: 'read',
          title: readingAloud
              ? _t('停止朗读', 'Stop reading')
              : _t('朗读', 'Read aloud'),
          icon: readingAloud ? LucideIcons.square : LucideIcons.volume2,
        ),
      if (onRegenerate != null)
        NovaMenuItem(
          key: const ValueKey('message.regenerate'),
          value: 'regenerate',
          title: _t('重新生成', 'Regenerate'),
          icon: LucideIcons.rotateCw,
        ),
      if (onFeedback != null) ...[
        NovaMenuItem(
          key: const ValueKey('message.feedback.like'),
          value: 'like',
          title: _t('有用', 'Helpful'),
          icon: LucideIcons.thumbsUp,
        ),
        NovaMenuItem(
          key: const ValueKey('message.feedback.dislike'),
          value: 'dislike',
          title: _t('没用', 'Not helpful'),
          icon: LucideIcons.thumbsDown,
        ),
      ],
    ];
    if (onDelete != null) {
      // Set apart from the rest: the one item that takes something away.
      if (items.isNotEmpty) {
        final last = items.removeLast();
        items.add(
          NovaMenuItem(
            key: last.key,
            value: last.value,
            title: last.title,
            icon: last.icon,
            divider: true,
          ),
        );
      }
      items.add(
        NovaMenuItem(
          key: const ValueKey('message.delete'),
          value: 'delete',
          title: _t('删除', 'Delete'),
          icon: LucideIcons.trash2,
          destructive: true,
        ),
      );
    }
    final choice = await showNovaMenu<String>(
      context,
      at: at,
      items: items,
      current: feedback,
      keyPrefix: 'message',
    );
    if (!context.mounted) return;
    switch (choice) {
      case 'copy':
        await Clipboard.setData(ClipboardData(text: copy));
        if (!context.mounted) return;
        NovaHaptics.selection();
        NovaFloatingNotice.show(
          context,
          title: _t('已复制', 'Copied'),
          tone: NovaNoticeTone.success,
          duration: const Duration(milliseconds: 1500),
        );
      case 'read':
        onReadAloud?.call();
      case 'regenerate':
        onRegenerate?.call();
      case 'like' || 'dislike':
        // Decided by what the menu showed: the chosen one is taken back.
        onFeedback?.call(choice == feedback ? null : choice);
      case 'delete':
        onDelete?.call();
    }
  }

  /// The menu from the keyboard: beside the message's centre.
  void _menuHere(BuildContext context) {
    final box = context.findRenderObject();
    if (box is! RenderBox || !box.hasSize) return;
    unawaited(_menu(context, box.localToGlobal(box.size.center(Offset.zero))));
  }

  @override
  Widget build(BuildContext context) => FocusableActionDetector(
    // Enter and Space activate by default; the menu key too.
    shortcuts: const {
      SingleActivator(LogicalKeyboardKey.contextMenu): ActivateIntent(),
      SingleActivator(LogicalKeyboardKey.f10, shift: true): ActivateIntent(),
    },
    actions: {
      ActivateIntent: CallbackAction<ActivateIntent>(
        onInvoke: (_) {
          _menuHere(context);
          return null;
        },
      ),
    },
    child: Semantics(
      onLongPressHint: [
        if (copy.isNotEmpty) _t('复制', 'Copy'),
        if (onReadAloud != null)
          readingAloud ? _t('停止朗读', 'stop reading') : _t('朗读', 'read aloud'),
        if (onRegenerate != null) _t('重新生成', 'regenerate'),
        if (onFeedback != null) _t('评价是否有用', 'say if it helped'),
        if (onDelete != null) _t('删除', copy.isEmpty ? 'Delete' : 'delete'),
      ].join(_t('或', ' or ')),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onLongPressStart: (details) =>
            unawaited(_menu(context, details.globalPosition)),
        child: child,
      ),
    ),
  );
}

/// Under a reply being read aloud: 「正在朗读 · 停止」, a tap stops it
/// (board read-aloud-1212 A).
class ReadingPill extends StatelessWidget {
  const ReadingPill({super.key, required this.language, required this.onStop});
  final String language;
  final VoidCallback onStop;

  @override
  Widget build(BuildContext context) {
    String t(String zh, String en) => language == 'zh' ? zh : en;
    return Semantics(
      button: true,
      label: t('停止朗读', 'Stop reading'),
      onTap: onStop,
      excludeSemantics: true,
      child: GestureDetector(
        key: const ValueKey('message.reading.stop'),
        behavior: HitTestBehavior.opaque,
        onTap: onStop,
        // 44 high to tap; the pill itself is smaller.
        child: SizedBox(
          height: 44,
          child: Align(
            alignment: Alignment.centerLeft,
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: Nova.voice,
                borderRadius: BorderRadius.circular(999),
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 6,
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(LucideIcons.volume2, size: 14, color: Nova.onAccent),
                    const SizedBox(width: 6),
                    Text(
                      t('正在朗读 · 停止', 'Reading · Stop'),
                      style: TextStyle(
                        color: Nova.onAccent,
                        fontSize: 13,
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
    );
  }
}
