import 'package:flutter/cupertino.dart' show CupertinoButton;
import 'package:flutter/material.dart' show Scaffold, SelectionArea;
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../ui/home_header.dart' show HeaderKey, NovaTopFade;
import '../ui/motion.dart' show NovaMotion, NovaPresence, novaRoute;
import '../ui/theme.dart';
import 'proactive_envelope.dart';

// How a message NearSide sent on its own (one with a valid `proactive`
// envelope) is set apart in the chat: where it came from and a fold for
// long ones.

/// A proactive message's text folds past this many lines of chat text.
const proactiveFoldLines = 16;

String _t(String language, String zh, String en) => language == 'zh' ? zh : en;

/// Where a message sent on its own came from, and, when [onOpen] is set, a
/// chevron that opens it. Only a gated message (one NearSide chose to send) says
/// 「主动提醒」 with a spark, where it came from read out only; one the user
/// set up (exempt: a schedule, a task they started) names its source, a
/// schedule as 「定时任务：晨报」.
class ProactiveSource extends StatelessWidget {
  const ProactiveSource({
    super.key,
    required this.envelope,
    required this.language,
    this.onOpen,
  });
  final Map envelope;
  final String language;
  final VoidCallback? onOpen;

  @override
  Widget build(BuildContext context) {
    final source = proactiveSourceLabel(envelope, language);
    final gated = envelope['admission'] == 'gated';
    final label = gated ? _t(language, '主动提醒', 'Proactive') : source;
    final icon = gated
        ? LucideIcons.sparkles
        : (envelope['source'] as Map)['type'] == 'schedule'
        ? LucideIcons.calendarClock
        : LucideIcons.bell;
    final color = Nova.tertiary;
    final row = ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 28),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 12, color: color),
          const SizedBox(width: 4),
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: color, fontSize: 12),
            ),
          ),
          if (onOpen != null) ...[
            const SizedBox(width: 1),
            Icon(LucideIcons.chevronRight, size: 12, color: color),
          ],
        ],
      ),
    );
    return Semantics(
      key: const ValueKey('message.proactive.source'),
      // Its own node: not read, or tapped, as part of the message below.
      container: true,
      button: onOpen != null,
      label: gated ? _t(language, '$label，$source', '$label, $source') : label,
      // The tap below is excluded with the row's text: offer it here.
      onTap: onOpen,
      excludeSemantics: true,
      child: onOpen == null
          ? row
          : GestureDetector(
              key: const ValueKey('message.proactive.open'),
              behavior: HitTestBehavior.opaque,
              onTap: onOpen,
              child: row,
            ),
    );
  }
}

/// A proactive message's text, cut at [proactiveFoldLines] lines with a
/// fade and put in its [card], with 「查看更多」 inside the card under the
/// cut. The key opens the whole message full screen ([onOpen]); the card
/// itself stays folded. [card] is told the key's label while it shows, so a
/// card that hugs its text can make room for it.
class ProactiveFold extends StatefulWidget {
  const ProactiveFold({
    super.key,
    required this.onOpen,
    required this.style,
    required this.language,
    required this.card,
    required this.child,
    this.settle,
  });
  final VoidCallback onOpen;

  /// Asked once as it mounts: true when the reply was just on screen whole,
  /// streaming, so it folds from its full height down to the cut instead of
  /// appearing already cut.
  final bool Function()? settle;

  /// The style [child] is set in: its size and line height measure a line.
  final TextStyle style;
  final String language;

  /// Frames the (cut) text; [more] is the key's label while it shows.
  final Widget Function(Widget text, String? more) card;
  final Widget child;

  @override
  State<ProactiveFold> createState() => _ProactiveFoldState();
}

class _ProactiveFoldState extends State<ProactiveFold>
    with SingleTickerProviderStateMixin {
  bool _tall = false;

  /// How much of the cut-off text still shows: 1 whole, 0 folded. A reply
  /// that just streamed starts whole and folds once it is known to be tall.
  late final bool _settle = widget.settle?.call() ?? false;

  late final AnimationController _reveal = AnimationController(
    vsync: this,
    duration: NovaMotion.base,
    value: _settle ? 1 : 0,
  );

  static const _fade = 46.0;

  void _onTall(bool tall) {
    if (!mounted || tall == _tall) return;
    setState(() => _tall = tall);
    if (!tall || _reveal.value == 0) return;
    if (NovaMotion.of(context).reduced) {
      _reveal.value = 0;
    } else {
      _reveal.animateTo(0, curve: NovaMotion.enter);
    }
  }

  @override
  void dispose() {
    _reveal.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final size = widget.style.fontSize!;
    final limit =
        MediaQuery.textScalerOf(context).scale(size) *
        (widget.style.height ?? 1) *
        proactiveFoldLines;
    final more = _t(widget.language, '查看更多', 'Show more');
    // One tree whether or not it turns out tall, so learning that never
    // rebuilds the text: the fade and the key come in over it.
    final text = AnimatedBuilder(
      animation: _reveal,
      builder: (context, child) => _BottomFade(
        key: const ValueKey('message.proactive.cut'),
        height: _fade,
        strength: _tall ? 1 - _reveal.value : 0,
        child: _Clamp(
          limit: limit,
          folded: true,
          reveal: _reveal.value,
          onTall: _onTall,
          child: child,
        ),
      ),
      child: widget.child,
    );
    return widget.card(
      Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          text,
          // A reply that just streamed opens room for its key as it folds;
          // one built from history simply has it.
          if (_settle)
            NovaPresence(visible: _tall, child: _key(more))
          else if (_tall)
            _key(more),
        ],
      ),
      _tall ? more : null,
    );
  }

  Widget _key(String more) => CupertinoButton(
    key: const ValueKey('message.proactive.fold'),
    padding: const EdgeInsets.only(top: 6, bottom: 2),
    minimumSize: const Size(0, 32),
    onPressed: widget.onOpen,
    child: Text(
      more,
      maxLines: 1,
      softWrap: false,
      style: TextStyle(
        fontSize: 15,
        fontWeight: FontWeight.w500,
        color: Nova.accent,
      ),
    ),
  );
}

/// Fades its child out toward the bottom over [height], by [strength]
/// (0 none, 1 full). At zero it paints the child directly, with no layer,
/// so a short reply costs nothing.
class _BottomFade extends SingleChildRenderObjectWidget {
  const _BottomFade({
    super.key,
    required this.height,
    required this.strength,
    super.child,
  });
  final double height;
  final double strength;

  @override
  _RenderBottomFade createRenderObject(BuildContext context) =>
      _RenderBottomFade(height, strength);

  @override
  void updateRenderObject(BuildContext context, _RenderBottomFade r) => r
    ..height = height
    ..strength = strength;
}

class _RenderBottomFade extends RenderProxyBox {
  _RenderBottomFade(this._height, this._strength);

  double _height;
  set height(double value) {
    if (value == _height) return;
    _height = value;
    markNeedsPaint();
  }

  double _strength;
  set strength(double value) {
    if (value == _strength) return;
    final layered = (_strength > 0) != (value > 0);
    _strength = value;
    if (layered) markNeedsCompositingBitsUpdate();
    markNeedsPaint();
  }

  @override
  bool get alwaysNeedsCompositing => child != null && _strength > 0;

  @override
  void paint(PaintingContext context, Offset offset) {
    if (child == null || _strength <= 0) {
      layer = null;
      return super.paint(context, offset);
    }
    final rect = offset & size;
    final from = size.height <= _height ? 0.0 : 1 - _height / size.height;
    final mask = (layer as ShaderMaskLayer?) ?? ShaderMaskLayer();
    mask
      ..shader = LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [
          const Color(0xFF000000),
          Color.fromRGBO(0, 0, 0, 1 - _strength),
        ],
        stops: [from, 1],
      ).createShader(Offset.zero & size)
      ..maskRect = rect
      ..blendMode = BlendMode.dstIn;
    layer = mask;
    context.pushLayer(mask, super.paint, offset);
  }
}

/// A long message on a page of its own: the whole text on the page's
/// ground, scrolling under a glass × at the top right that closes it.
class MessageReaderPage extends StatelessWidget {
  const MessageReaderPage({
    super.key,
    required this.language,
    required this.child,
  });
  final String language;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final top = MediaQuery.paddingOf(context).top;
    return Scaffold(
      key: const ValueKey('message.reader'),
      backgroundColor: Nova.page,
      body: Stack(
        children: [
          Positioned.fill(
            child: NovaTopFade(
              height: top + 8,
              child: SingleChildScrollView(
                padding: EdgeInsets.fromLTRB(
                  22,
                  top + 64,
                  22,
                  MediaQuery.paddingOf(context).bottom + 32,
                ),
                child: SelectionArea(child: child),
              ),
            ),
          ),
          Positioned(
            top: top + 8,
            right: 16,
            child: HeaderKey(
              key: const ValueKey('message.reader.close'),
              icon: LucideIcons.x,
              tooltip: _t(language, '关闭', 'Close'),
              onPressed: () => Navigator.of(context).maybePop(),
            ),
          ),
        ],
      ),
    );
  }
}

/// Opens [child] full screen in a [MessageReaderPage], over the tab bar.
Future<void> showMessageReader(
  BuildContext context, {
  required String language,
  required Widget child,
}) => Navigator.of(context, rootNavigator: true).push(
  novaRoute(
    (_) => MessageReaderPage(language: language, child: child),
    fullscreenDialog: true,
  ),
);

/// Lays its child out at full height and, while [folded], shows no more
/// than [limit] of it. Tells [onTall] whether the child is taller.
class _Clamp extends SingleChildRenderObjectWidget {
  const _Clamp({
    required this.limit,
    required this.folded,
    required this.onTall,
    this.reveal = 0,
    super.child,
  });
  final double limit;
  final bool folded;
  final ValueChanged<bool> onTall;

  /// Share of the cut-off part still shown, 0 to 1, while folding.
  final double reveal;

  @override
  _RenderClamp createRenderObject(BuildContext context) =>
      _RenderClamp(limit, folded, onTall)..reveal = reveal;

  @override
  void updateRenderObject(BuildContext context, _RenderClamp renderObject) {
    renderObject
      ..limit = limit
      ..folded = folded
      ..onTall = onTall
      ..reveal = reveal;
  }
}

class _RenderClamp extends RenderProxyBox {
  _RenderClamp(this._limit, this._folded, this.onTall);

  double _limit;
  set limit(double value) {
    if (value == _limit) return;
    _limit = value;
    markNeedsLayout();
  }

  bool _folded;
  set folded(bool value) {
    if (value == _folded) return;
    _folded = value;
    markNeedsLayout();
  }

  double _reveal = 0;
  set reveal(double value) {
    if (value == _reveal) return;
    _reveal = value;
    markNeedsLayout();
  }

  ValueChanged<bool> onTall;
  bool? _told;
  bool _cut = false;

  Size _sized(Size child, BoxConstraints constraints) => constraints.constrain(
    Size(
      child.width,
      _folded && child.height > _limit
          ? _limit + (child.height - _limit) * _reveal
          : child.height,
    ),
  );

  @override
  Size computeDryLayout(covariant BoxConstraints constraints) {
    final child = this.child;
    if (child == null) return constraints.smallest;
    return _sized(
      child.getDryLayout(constraints.copyWith(maxHeight: double.infinity)),
      constraints,
    );
  }

  @override
  void performLayout() {
    final child = this.child!;
    child.layout(
      constraints.copyWith(minHeight: 0, maxHeight: double.infinity),
      parentUsesSize: true,
    );
    final tall = child.size.height > _limit + .5;
    size = _sized(child.size, constraints);
    _cut = child.size.height > size.height + .5;
    if (tall != _told) {
      _told = tall;
      SchedulerBinding.instance.addPostFrameCallback((_) => onTall(tall));
    }
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    if (!_cut) return super.paint(context, offset);
    layer = context.pushClipRect(
      needsCompositing,
      offset,
      Offset.zero & size,
      super.paint,
      oldLayer: layer as ClipRectLayer?,
    );
  }

  // What is cut off is neither seen, read aloud nor tapped.
  @override
  Rect? describeApproximatePaintClip(RenderObject child) =>
      _cut ? Offset.zero & size : null;

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) {
    if (_cut && !(Offset.zero & size).contains(position)) return false;
    return super.hitTestChildren(result, position: position);
  }

  @override
  void dispose() {
    layer = null;
    super.dispose();
  }
}
