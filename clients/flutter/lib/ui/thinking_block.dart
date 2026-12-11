import 'motion.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart' show SelectableText;
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'theme.dart';

/// Last non-empty line of a thinking stream; used for one-line summaries.
String thinkingSummary(String text) {
  final lines = text.split('\n');
  for (var i = lines.length - 1; i >= 0; i--) {
    final line = lines[i].trim();
    if (line.isNotEmpty) return line;
  }
  return '';
}

String _duration(Duration value) {
  final seconds = value.inSeconds.clamp(0, 86400);
  return seconds < 60 ? '${seconds}s' : '${seconds ~/ 60}m ${seconds % 60}s';
}

/// Collapsible, read-only view of the model's visible thinking process.
/// Collapsed by default: reasoning is useful context, never the answer.
class ThinkingBlock extends StatefulWidget {
  const ThinkingBlock({
    super.key,
    required this.text,
    this.language = 'zh',
    this.live = false,
    this.elapsed,
  });
  final String text, language;
  final bool live;
  final Duration? elapsed;
  @override
  State<ThinkingBlock> createState() => _ThinkingBlockState();
}

class _ThinkingBlockState extends State<ThinkingBlock> {
  bool expanded = false;

  void _toggle() => setState(() => expanded = !expanded);

  @override
  Widget build(BuildContext context) {
    final text = widget.text.trim();
    if (text.isEmpty) return const SizedBox.shrink();
    final zh = widget.language == 'zh';
    final summary = thinkingSummary(text);
    final title = widget.live
        ? (zh ? '正在思考' : 'Thinking')
        : (zh ? '思考' : 'Thought process');
    final hint = expanded
        ? (zh ? '收起思考过程' : 'Hide thinking')
        : (zh ? '查看思考过程' : 'Show thinking');
    final body = expanded
        ? Container(
            margin: const EdgeInsets.only(left: 8, top: 6),
            padding: const EdgeInsets.only(left: 10),
            decoration: BoxDecoration(
              border: Border(left: BorderSide(color: Nova.separator, width: 2)),
            ),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 320),
              child: SingleChildScrollView(
                child: SelectableText(
                  text,
                  style: TextStyle(
                    color: Nova.secondary,
                    fontSize: 13,
                    height: 1.45,
                    letterSpacing: 0,
                  ),
                ),
              ),
            ),
          )
        : const SizedBox(width: 0);
    // A quiet pill of process, not a surface of its own: it sits just above
    // the reply card, or alone on the ground while the reply has no words.
    final live = widget.live;
    return Align(
      alignment: Alignment.centerLeft,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Semantics(
            button: true,
            expanded: expanded,
            tooltip: hint,
            onTap: _toggle,
            // No Tooltip: on a phone it would take the long press that
            // opens the reply card's message menu.
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: _toggle,
              child: novaChipTarget(
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 6,
                  ),
                  decoration: novaProcessChip(),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        LucideIcons.sparkles,
                        size: 14,
                        color: live ? Nova.accent : Nova.tertiary,
                      ),
                      const SizedBox(width: 6),
                      Text(title, style: novaProcessText()),
                      if (summary.isNotEmpty) ...[
                        const SizedBox(width: 8),
                        Flexible(
                          child: Text(
                            summary,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: novaProcessText(color: Nova.tertiary),
                          ),
                        ),
                      ],
                      if (widget.elapsed != null) ...[
                        const SizedBox(width: 12),
                        Text(
                          _duration(widget.elapsed!),
                          style: novaProcessText(color: Nova.tertiary).copyWith(
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                      ],
                      const SizedBox(width: 6),
                      NovaChevron(
                        open: expanded,
                        size: 12,
                        color: Nova.tertiary,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          // A zero-length AnimatedSize asserts when its size changes, so
          // reduced motion drops the animation instead of shortening it.
          if (MediaQuery.disableAnimationsOf(context))
            body
          else
            AnimatedSize(
              duration: NovaMotion.base,
              curve: NovaMotion.enter,
              alignment: Alignment.topLeft,
              child: body,
            ),
        ],
      ),
    );
  }
}
