import 'package:flutter/material.dart';

import 'theme.dart';

/// What the assistant says, one card per reply. How it got there (thinking,
/// tool steps) sits on top as a quiet [header]; status notes and the files it
/// made stay outside.
class ReplyBubble extends StatelessWidget {
  const ReplyBubble({super.key, required this.child, this.header});
  final Widget child;
  final Widget? header;

  @override
  Widget build(BuildContext context) => Container(
    key: const ValueKey('reply.bubble'),
    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
    // Resting: plain content that floats just off the ground.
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
    child: header == null
        ? child
        : Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [header!, const SizedBox(height: 6), child],
          ),
  );
}
