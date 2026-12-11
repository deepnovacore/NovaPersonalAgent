import 'motion.dart';
import 'dart:async';
import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart' show Tooltip;
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'theme.dart';

/// Activity is driven by real stream/tool events; elapsed time is not a percent.
class ChatActivity extends StatefulWidget {
  const ChatActivity({
    super.key,
    required this.label,
    required this.startedAt,
    required this.language,
    this.summary,
    this.details,
    this.note,
    this.noteDelay = Duration.zero,
  });
  final String label, language;
  final String? summary;
  final Widget? details;

  /// A line under the label, always visible, once [note] has been set for
  /// [noteDelay]; an activity that ends sooner never shows it.
  final String? note;
  final Duration noteDelay;
  final DateTime startedAt;
  @override
  State<ChatActivity> createState() => _ChatActivityState();
}

class _ChatActivityState extends State<ChatActivity>
    with SingleTickerProviderStateMixin {
  late final AnimationController shimmer = AnimationController(
    vsync: this,
    duration: NovaMotion.loopCalm,
  );
  Timer? timer;
  bool expanded = false;

  /// Runs while the current [ChatActivity.note] waits out its delay.
  Timer? noteTimer;
  bool noteShown = false;
  @override
  void initState() {
    super.initState();
    _scheduleNote();
    timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  void _scheduleNote() {
    noteTimer?.cancel();
    noteTimer = null;
    noteShown = false;
    if (widget.note == null) return;
    if (widget.noteDelay <= Duration.zero) {
      noteShown = true;
      return;
    }
    noteTimer = Timer(widget.noteDelay, () {
      if (mounted) setState(() => noteShown = true);
    });
  }

  @override
  void didUpdateWidget(ChatActivity oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.note != oldWidget.note) _scheduleNote();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    shimmer.loop(context);
  }

  @override
  void dispose() {
    timer?.cancel();
    noteTimer?.cancel();
    shimmer.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final seconds = DateTime.now()
        .difference(widget.startedAt)
        .inSeconds
        .clamp(0, 86400);
    final elapsed = seconds < 60
        ? '${seconds}s'
        : '${seconds ~/ 60}m ${seconds % 60}s';
    final summary = widget.summary?.trim();
    final note = widget.note;
    final showNote = note != null && noteShown;
    // A new phase ("thinking" → "writing files") crossfades in place.
    final label = NovaSwitcher(
      duration: NovaMotion.quick,
      style: NovaSwitch.fade,
      alignment: Alignment.centerLeft,
      child: Text(
        widget.label,
        key: ValueKey(widget.label),
        style: TextStyle(color: Nova.secondary, fontSize: 13),
      ),
    );
    final animate = !MediaQuery.disableAnimationsOf(context);
    void toggle() => setState(() => expanded = !expanded);
    // While a reply streams the list stays pinned to its end, so the header
    // can scroll out of reach; the open panel carries its own fold key.
    final details = expanded && widget.details != null
        ? Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                widget.details!,
                GestureDetector(
                  key: const ValueKey('chat-activity-fold'),
                  behavior: HitTestBehavior.opaque,
                  onTap: toggle,
                  child: Padding(
                    padding: const EdgeInsets.only(top: 10),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          LucideIcons.chevronUp,
                          size: 12,
                          color: Nova.tertiary,
                        ),
                        const SizedBox(width: 4),
                        Text(
                          widget.language == 'zh' ? '收起' : 'Hide',
                          style: TextStyle(color: Nova.tertiary, fontSize: 12),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          )
        : const SizedBox(width: 0);
    return Align(
      alignment: Alignment.centerLeft,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        // The reply card before it has words: same surface, a working line.
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          decoration: novaSurface(
            context,
            level: NovaLevel.resting,
            radius: const BorderRadius.only(
              topLeft: Radius.circular(NovaRadius.bubble),
              topRight: Radius.circular(NovaRadius.bubble),
              bottomRight: Radius.circular(NovaRadius.bubble),
              bottomLeft: Radius.circular(6),
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: widget.details == null ? null : toggle,
                child: Tooltip(
                  message: widget.language == 'zh'
                      ? (expanded ? '收起执行过程' : '查看执行过程')
                      : (expanded
                            ? 'Hide progress details'
                            : 'Show progress details'),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(LucideIcons.sparkles, size: 14, color: Nova.accent),
                      const SizedBox(width: 6),
                      Flexible(
                        // The shimmer runs every frame; keep its repaint
                        // to the label.
                        child: animate
                            ? RepaintBoundary(
                                child: AnimatedBuilder(
                                  animation: shimmer,
                                  builder: (context, child) => ShaderMask(
                                    blendMode: BlendMode.srcIn,
                                    shaderCallback: (rect) => LinearGradient(
                                      begin: Alignment(
                                        -3 + 6 * shimmer.value,
                                        0,
                                      ),
                                      end: Alignment(-1 + 6 * shimmer.value, 0),
                                      colors: [
                                        Nova.secondary,
                                        Nova.accent,
                                        Nova.secondary,
                                      ],
                                      stops: const [0, .5, 1],
                                    ).createShader(rect),
                                    child: child,
                                  ),
                                  child: label,
                                ),
                              )
                            : label,
                      ),
                      if (summary != null && summary.isNotEmpty) ...[
                        const SizedBox(width: 8),
                        Flexible(
                          child: Text(
                            summary,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: Nova.tertiary,
                              fontSize: 12,
                            ),
                          ),
                        ),
                      ],
                      if (widget.details != null)
                        Padding(
                          padding: EdgeInsets.only(left: 8),
                          child: NovaChevron(
                            open: expanded,
                            size: 12,
                            color: Nova.tertiary,
                          ),
                        ),
                      const SizedBox(width: 12),
                      Text(
                        elapsed,
                        // Even figures: 9s to 10s never nudges the line.
                        style: TextStyle(
                          color: Nova.tertiary,
                          fontSize: 12,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              NovaPresence(
                visible: showNote,
                child: Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text(
                    note ?? '',
                    style: TextStyle(
                      color: Nova.tertiary,
                      fontSize: 13,
                      height: 1.4,
                    ),
                  ),
                ),
              ),
              // A zero-length AnimatedSize asserts when its size changes, so
              // reduced motion drops the animation instead of shortening it.
              if (animate)
                AnimatedSize(
                  duration: NovaMotion.base,
                  curve: NovaMotion.enter,
                  alignment: Alignment.topLeft,
                  child: details,
                )
              else
                details,
            ],
          ),
        ),
      ),
    );
  }
}
