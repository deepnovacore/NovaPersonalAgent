import 'package:flutter/material.dart';

import 'theme.dart';
import 'tight_bubble.dart';

/// What the assistant says, one card per reply. How it got there (thinking,
/// tool steps) sits just above the card as quiet pills in [header]; status
/// notes and the files it made stay outside.
class ReplyBubble extends StatefulWidget {
  const ReplyBubble({
    super.key,
    required this.child,
    this.header,
    this.measure,
    this.style,
    this.literal = false,
    this.streaming = false,
    this.reading = false,
  });
  final Widget child;

  /// Being read aloud now: a ring in the voice colour, drawn over the card
  /// so the words do not move.
  final bool reading;
  final Widget? header;

  /// The reply's markdown, set in [style]. With it the card hugs its longest
  /// line and keeps a gap on the right, so neighbouring replies end at
  /// different points instead of one hard edge.
  final String? measure;
  final TextStyle? style;

  /// [measure] is shown as written (a plain [Text]), not as markdown.
  final bool literal;

  /// The reply is still arriving: the card only widens meanwhile, so a line
  /// that wraps one word earlier or later does not make it jump back and
  /// forth.
  final bool streaming;

  static const _padding = EdgeInsets.symmetric(horizontal: 16, vertical: 12);

  /// How wide the card for [measure] is in a column [maxWidth] wide, once
  /// it has all arrived; null when it takes its whole share.
  static double? widthFor(
    BuildContext context,
    String measure, {
    required double maxWidth,
    TextStyle? style,
    bool literal = false,
  }) {
    final tight = tightReply(
      measure,
      style: DefaultTextStyle.of(context).style.merge(style),
      scaler: MediaQuery.textScalerOf(context),
      maxWidth: maxWidth * replyWidthShare - _padding.horizontal,
      literal: literal,
    );
    return tight == null ? null : tight.width + _padding.horizontal;
  }

  @override
  State<ReplyBubble> createState() => _ReplyBubbleState();
}

class _ReplyBubbleState extends State<ReplyBubble> {
  /// The widest the card has been while streaming.
  double _widest = 0;

  @override
  Widget build(BuildContext context) {
    const padding = ReplyBubble._padding;
    final child = widget.child;
    final style = widget.style;
    final literal = widget.literal;
    Widget card([double? width]) => Container(
      width: width,
      padding: padding,
      decoration: novaReplyCard(context),
      foregroundDecoration: widget.reading
          ? BoxDecoration(
              border: Border.all(color: Nova.voice, width: 2),
              borderRadius: novaReplyCard(context).borderRadius,
            )
          : null,
      child: child,
    );
    final measure = widget.measure;
    return Column(
      key: const ValueKey('reply.bubble'),
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        // The pills' own tap area leaves the gap above the card.
        ?widget.header,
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
                    constraints.maxWidth * replyWidthShare - padding.horizontal,
                literal: literal,
              );
              if (tight == null) {
                _widest = double.infinity;
                return card();
              }
              var width = tight.width + padding.horizontal;
              if (widget.streaming) {
                if (_widest == double.infinity) return card();
                width = _widest = width > _widest ? width : _widest;
              }
              // A paragraph that would end on a lonely word wraps earlier.
              return ReplyParagraphWidths(
                widths: tight.paragraphs,
                child: card(width),
              );
            },
          ),
      ],
    );
  }
}
