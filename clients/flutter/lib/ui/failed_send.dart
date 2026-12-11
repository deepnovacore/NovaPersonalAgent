import 'package:flutter/cupertino.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import 'motion.dart';
import 'theme.dart';

/// A message that never reached the conversation, kept where it was sent:
/// a quieter bubble with “没发出去 · 重发 · 复制” under it.
///
/// It is the same bubble throughout: one that just failed ([arrive]) starts
/// looking sent and eases into its failed look while the row opens under
/// it; a resend eases it back and the row says it is sending, so nothing is
/// swapped for something else.
class FailedSend extends StatefulWidget {
  const FailedSend({
    super.key,
    required this.text,
    required this.language,
    required this.onResend,
    required this.onCopy,
    this.attachments = const [],
    this.sending = false,
    this.arrive,
  });

  final String text;
  final String language;
  final VoidCallback onResend;
  final VoidCallback onCopy;

  /// File names going with it; they are resent too.
  final List<String> attachments;

  /// A resend is under way: the bubble returns to normal and the row rests.
  final bool sending;

  /// Asked once as it mounts: true when it failed just now, in place of the
  /// message being sent. A row scrolled away and back is not asked again.
  final bool Function()? arrive;

  @override
  State<FailedSend> createState() => _FailedSendState();
}

class _FailedSendState extends State<FailedSend> {
  /// It arrived just now: the row opens in rather than being there.
  late final bool _arriving = widget.arrive?.call() ?? false;

  /// Shown as failed; false for the first frame of an arrival.
  late bool _failed = !_arriving;

  @override
  void initState() {
    super.initState();
    if (!_failed) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) setState(() => _failed = true);
      });
    }
  }

  String t(String zh, String en) => widget.language == 'zh' ? zh : en;

  @override
  Widget build(BuildContext context) {
    final looksSent = widget.sending || !_failed;
    // The sent bubble's own ink: white on the light wash was unreadable.
    final ink = Nova.text;
    final quiet = Nova.secondary;
    final sent = novaUserBubble(context);
    final bubble = AnimatedContainer(
      duration: NovaMotion.quick,
      curve: NovaMotion.standard,
      constraints: const BoxConstraints(maxWidth: 300),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: looksSent
          ? sent.copyWith(
              // The same edge, clear: so the border fades rather than pops.
              border:
                  sent.border ??
                  Border.all(color: Nova.red.withValues(alpha: 0), width: 1),
            )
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
          if (widget.text.isNotEmpty)
            Text(
              widget.text,
              style: TextStyle(color: ink, fontSize: 16, height: 1.45),
            ),
          for (final name in widget.attachments)
            Padding(
              padding: EdgeInsets.only(top: widget.text.isEmpty ? 0 : 6),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(LucideIcons.paperclip, size: 14, color: quiet),
                  const SizedBox(width: 4),
                  Flexible(
                    child: Text(
                      name,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: quiet, fontSize: 13),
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
        NovaPresence(
          visible: _failed,
          // Only a failure happening now opens its row in.
          animateIn: _arriving,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 36),
            // Resending, the row keeps its place and says so.
            child: NovaSwitcher(
              duration: NovaMotion.quick,
              style: NovaSwitch.fade,
              alignment: Alignment.centerRight,
              child: widget.sending
                  ? Row(
                      key: const ValueKey('failed.sending'),
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        NovaSpinner(size: 12, color: Nova.tertiary),
                        const SizedBox(width: 6),
                        Text(
                          t('发送中', 'Sending'),
                          style: TextStyle(color: Nova.tertiary, fontSize: 13),
                        ),
                        const SizedBox(width: 8),
                      ],
                    )
                  : Row(
                      key: const ValueKey('failed.row'),
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          LucideIcons.circleAlert,
                          size: 14,
                          color: Nova.red,
                        ),
                        const SizedBox(width: 4),
                        Text(
                          t('没发出去', 'Not sent'),
                          style: TextStyle(color: Nova.red, fontSize: 13),
                        ),
                        const SizedBox(width: 4),
                        _Action(
                          key: const ValueKey('failed.resend'),
                          label: t('重发', 'Resend'),
                          onPressed: widget.onResend,
                        ),
                        _Action(
                          key: const ValueKey('failed.copy'),
                          label: t('复制', 'Copy'),
                          onPressed: widget.onCopy,
                        ),
                      ],
                    ),
            ),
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
