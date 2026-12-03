import 'package:flutter/material.dart';

import 'theme.dart';
import 'tight_bubble.dart';

/// What the assistant says, one card per reply. How it got there (thinking,
/// tool steps) sits just above the card as quiet pills in [header]; status
/// notes and the files it made stay outside.
class ReplyBubble extends StatelessWidget {
  const ReplyBubble({
    super.key,
    required this.child,
    this.header,
    this.measure,
    this.style,
    this.literal = false,
  });
  final Widget child;
  final Widget? header;

  /// The reply's markdown, set in [style]. With it the card hugs its longest
  /// line and keeps a gap on the right, so neighbouring replies end at
  /// different points instead of one hard edge.
  final String? measure;
  final TextStyle? style;

  /// [measure] is shown as written (a plain [Text]), not as markdown.
  final bool literal;

  static const _padding = EdgeInsets.symmetric(horizontal: 14, vertical: 10);

  @override
  Widget build(BuildContext context) {
    Widget card([double? width]) => Container(
      width: width,
      padding: _padding,
      decoration: novaReplyCard(context),
      child: child,
    );
    final measure = this.measure;
    return Column(
      key: const ValueKey('reply.bubble'),
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        // The pills' own tap area leaves the gap above the card.
        ?header,
        if (measure == null)
          card()
        else
          LayoutBuilder(
            builder: (context, constraints) {
              if (!constraints.hasBoundedWidth) return card();
              final tight = tightReply(
                measure,
                style: DefaultTextStyle.of(context).style.merge(style),
                scaler: MediaQuery.textScalerOf(context),
                maxWidth:
                    constraints.maxWidth * replyWidthShare -
                    _padding.horizontal,
                literal: literal,
              );
              if (tight == null) return card();
              // A paragraph that would end on a lonely word wraps earlier.
              return ReplyParagraphWidths(
                widths: tight.paragraphs,
                child: card(tight.width + _padding.horizontal),
              );
            },
          ),
      ],
    );
  }
}
