import 'package:flutter/material.dart';

import 'theme.dart';

/// What the assistant says, one card per reply. How it got there (thinking,
/// tool steps) sits just above the card as quiet pills in [header]; status
/// notes and the files it made stay outside.
class ReplyBubble extends StatelessWidget {
  const ReplyBubble({super.key, required this.child, this.header});
  final Widget child;
  final Widget? header;

  @override
  Widget build(BuildContext context) {
    final card = Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: novaReplyCard(context),
      child: child,
    );
    return Column(
      key: const ValueKey('reply.bubble'),
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        // The pills' own tap area leaves the gap above the card.
        ?header,
        card,
      ],
    );
  }
}
