import 'package:flutter/material.dart';

import 'theme.dart';

/// What the assistant says. Thinking, tool steps, status notes and the files
/// it made stay outside.
class ReplyBubble extends StatelessWidget {
  const ReplyBubble({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) => Container(
    key: const ValueKey('reply.bubble'),
    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
    decoration: BoxDecoration(
      color: Nova.cell,
      borderRadius: const BorderRadius.only(
        topLeft: Radius.circular(NovaRadius.bubble),
        topRight: Radius.circular(NovaRadius.bubble),
        bottomRight: Radius.circular(NovaRadius.bubble),
        bottomLeft: Radius.circular(6),
      ),
    ),
    child: child,
  );
}
