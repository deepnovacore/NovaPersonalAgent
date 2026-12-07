import 'package:flutter/cupertino.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import 'theme.dart';

/// A message that never reached the conversation, kept where it was sent:
/// a quieter bubble with “没发出去 · 重发 · 复制” under it.
class FailedSend extends StatelessWidget {
  const FailedSend({
    super.key,
    required this.text,
    required this.language,
    required this.onResend,
    required this.onCopy,
    this.attachments = const [],
    this.sending = false,
  });

  final String text;
  final String language;
  final VoidCallback onResend;
  final VoidCallback onCopy;

  /// File names going with it; they are resent too.
  final List<String> attachments;

  /// A resend is under way: the bubble returns to normal and the row rests.
  final bool sending;

  String t(String zh, String en) => language == 'zh' ? zh : en;

  @override
  Widget build(BuildContext context) {
    final bubble = Container(
      constraints: const BoxConstraints(maxWidth: 300),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: sending
          ? novaUserBubble(context)
          : BoxDecoration(
              color: Nova.dark ? Nova.inset : Nova.cell,
              borderRadius: const BorderRadius.only(
                topLeft: Radius.circular(NovaRadius.bubble),
                topRight: Radius.circular(NovaRadius.bubble),
                bottomLeft: Radius.circular(NovaRadius.bubble),
                bottomRight: Radius.circular(6),
              ),
              border: Border.all(
                color: Nova.red.withValues(alpha: .35),
                width: 1,
              ),
            ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (text.isNotEmpty)
            Text(
              text,
              style: TextStyle(
                color: sending ? Nova.onAccent : Nova.text,
                fontSize: 16,
                height: 1.45,
              ),
            ),
          for (final name in attachments)
            Padding(
              padding: EdgeInsets.only(top: text.isEmpty ? 0 : 6),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    LucideIcons.paperclip,
                    size: 14,
                    color: sending ? Nova.onAccent : Nova.secondary,
                  ),
                  const SizedBox(width: 4),
                  Flexible(
                    child: Text(
                      name,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: sending ? Nova.onAccent : Nova.secondary,
                        fontSize: 13,
                      ),
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.end,
      mainAxisSize: MainAxisSize.min,
      children: [
        bubble,
        AnimatedOpacity(
          opacity: sending ? 0 : 1,
          duration: const Duration(milliseconds: 160),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(LucideIcons.circleAlert, size: 14, color: Nova.red),
              const SizedBox(width: 4),
              Text(
                t('没发出去', 'Not sent'),
                style: TextStyle(color: Nova.red, fontSize: 13),
              ),
              const SizedBox(width: 4),
              _Action(
                key: const ValueKey('failed.resend'),
                label: t('重发', 'Resend'),
                onPressed: sending ? null : onResend,
              ),
              _Action(
                key: const ValueKey('failed.copy'),
                label: t('复制', 'Copy'),
                onPressed: sending ? null : onCopy,
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _Action extends StatelessWidget {
  const _Action({super.key, required this.label, required this.onPressed});
  final String label;
  final VoidCallback? onPressed;
  @override
  Widget build(BuildContext context) => CupertinoButton(
    minimumSize: const Size(44, 36),
    padding: const EdgeInsets.symmetric(horizontal: 8),
    onPressed: onPressed,
    child: Text(
      label,
      style: TextStyle(
        color: Nova.accent,
        fontSize: 13,
        fontWeight: FontWeight.w600,
      ),
    ),
  );
}
