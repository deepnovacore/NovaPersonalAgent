import 'motion.dart';
import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'theme.dart';

/// Where the reply will appear, while it is on its way and only the reply is
/// shown: three breathing dots in a reply card. A faint line comes under it
/// once the wait runs long or a tool is at work.
class TypingBubble extends StatefulWidget {
  const TypingBubble({
    super.key,
    required this.language,
    this.tool,
    this.longWait = const Duration(seconds: 8),
  });
  final String language;

  /// What a tool is doing now, in the person's words, or null.
  final String? tool;
  final Duration longWait;

  @override
  State<TypingBubble> createState() => _TypingBubbleState();
}

class _TypingBubbleState extends State<TypingBubble>
    with SingleTickerProviderStateMixin {
  late final AnimationController _dots;
  Timer? _timer;
  var _long = false;

  String t(String zh, String en) => widget.language == 'zh' ? zh : en;

  @override
  void initState() {
    super.initState();
    _dots = AnimationController(vsync: this, duration: NovaMotion.loopBusy);
    _timer = Timer(widget.longWait, () {
      if (mounted) setState(() => _long = true);
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _dots.loop(context);
  }

  @override
  void dispose() {
    _timer?.cancel();
    _dots.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final note =
        widget.tool ?? (_long ? t('还在想，稍等一下', 'Still thinking') : null);
    return Semantics(
      liveRegion: true,
      label: t('正在回复', 'Writing a reply'),
      child: Padding(
        padding: const EdgeInsets.only(top: 4, bottom: 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ExcludeSemantics(
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 14,
                ),
                decoration: novaReplyCard(context),
                child: AnimatedBuilder(
                  animation: _dots,
                  builder: (context, _) => Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      for (var i = 0; i < 3; i++) ...[
                        if (i > 0) const SizedBox(width: 6),
                        _dot(i),
                      ],
                    ],
                  ),
                ),
              ),
            ),
            // The note under the dots opens in, and one tool's name gives
            // way to the next by crossfade.
            NovaPresence(
              visible: note != null,
              child: Padding(
                padding: const EdgeInsets.only(top: 6, left: 4),
                child: NovaSwitcher(
                  duration: NovaMotion.quick,
                  style: NovaSwitch.fade,
                  alignment: Alignment.centerLeft,
                  child: Text(
                    note ?? '',
                    key: ValueKey(note),
                    style: TextStyle(color: Nova.tertiary, fontSize: 13),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// A dot rises and brightens once per cycle, each a beat after the last.
  Widget _dot(int index) {
    final still = !_dots.isAnimating;
    final phase = (_dots.value - index * .125) % 1;
    final lift = still || phase > .5 ? 0.0 : math.sin(phase * 2 * math.pi);
    return Transform.translate(
      offset: Offset(0, -3 * lift),
      child: Container(
        width: 8,
        height: 8,
        decoration: BoxDecoration(
          color: Nova.tertiary.withValues(alpha: still ? .7 : .35 + .65 * lift),
          shape: BoxShape.circle,
        ),
      ),
    );
  }
}
