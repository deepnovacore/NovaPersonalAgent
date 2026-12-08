import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../ui/components.dart' show LinkAction;
import '../ui/theme.dart';
import 'proactive_envelope.dart';

// How a message Nova sent on its own (one with a valid `proactive`
// envelope) is set apart in the chat: where it came from, why now, a fold
// for long ones.

/// A proactive message's text folds past this many lines of chat text.
const proactiveFoldLines = 8;

String _t(String language, String zh, String en) => language == 'zh' ? zh : en;

/// The bell, where it came from and, when [onOpen] is set, a chevron that
/// opens it.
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
    final label = proactiveSourceLabel(envelope, language);
    final color = Nova.tertiary;
    final row = ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 28),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(LucideIcons.bell, size: 12, color: color),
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
      label: _t(language, '主动推送，$label', 'Sent on its own, $label'),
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

/// The envelope's `why_now`, one quiet line.
class ProactiveWhy extends StatelessWidget {
  const ProactiveWhy(this.text, {super.key});
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 4),
    child: Text(
      text,
      key: const ValueKey('message.proactive.why'),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(color: Nova.secondary, fontSize: 13, height: 1.4),
    ),
  );
}

/// A proactive message's text, cut at [proactiveFoldLines] lines with a
/// fade, put in its [card], and 「查看更多」 under the card; open, 「收起」
/// folds it again. The key sits outside the card, which hugs the text's
/// longest line and may be narrower than the key.
class ProactiveFold extends StatefulWidget {
  const ProactiveFold({
    super.key,
    required this.open,
    required this.onToggle,
    required this.style,
    required this.language,
    required this.card,
    required this.child,
  });
  final bool open;
  final VoidCallback onToggle;

  /// The style [child] is set in: its size and line height measure a line.
  final TextStyle style;
  final String language;

  /// Frames the (cut) text.
  final Widget Function(Widget text) card;
  final Widget child;

  @override
  State<ProactiveFold> createState() => _ProactiveFoldState();
}

class _ProactiveFoldState extends State<ProactiveFold> {
  bool _tall = false;

  static const _fade = 46.0;

  @override
  Widget build(BuildContext context) {
    final size = widget.style.fontSize!;
    final limit =
        MediaQuery.textScalerOf(context).scale(size) *
        (widget.style.height ?? 1) *
        proactiveFoldLines;
    final folded = !widget.open && _tall;
    Widget text = _Clamp(
      limit: limit,
      folded: !widget.open,
      onTall: (tall) {
        if (mounted && tall != _tall) setState(() => _tall = tall);
      },
      child: widget.child,
    );
    if (folded) {
      text = ShaderMask(
        blendMode: BlendMode.dstIn,
        shaderCallback: (rect) {
          final from = rect.height <= _fade ? 0.0 : 1 - _fade / rect.height;
          return LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: const [Color(0xFF000000), Color(0x00000000)],
            stops: [from, 1],
          ).createShader(rect);
        },
        child: text,
      );
    }
    final card = widget.card(text);
    if (!_tall) return card;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        card,
        LinkAction(
          widget.open
              ? _t(widget.language, '收起', 'Show less')
              : _t(widget.language, '查看更多', 'Show more'),
          key: const ValueKey('message.proactive.fold'),
          onPressed: widget.onToggle,
        ),
      ],
    );
  }
}

/// Lays its child out at full height and, while [folded], shows no more
/// than [limit] of it. Tells [onTall] whether the child is taller.
class _Clamp extends SingleChildRenderObjectWidget {
  const _Clamp({
    required this.limit,
    required this.folded,
    required this.onTall,
    super.child,
  });
  final double limit;
  final bool folded;
  final ValueChanged<bool> onTall;

  @override
  _RenderClamp createRenderObject(BuildContext context) =>
      _RenderClamp(limit, folded, onTall);

  @override
  void updateRenderObject(BuildContext context, _RenderClamp renderObject) {
    renderObject
      ..limit = limit
      ..folded = folded
      ..onTall = onTall;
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

  ValueChanged<bool> onTall;
  bool? _told;
  bool _cut = false;

  Size _sized(Size child, BoxConstraints constraints) => constraints.constrain(
    Size(child.width, _folded ? math.min(child.height, _limit) : child.height),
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
