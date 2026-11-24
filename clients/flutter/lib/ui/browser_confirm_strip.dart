import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import '../browser/browser_view_state.dart';
import 'reason_copy.dart';
import 'theme.dart';

/// The one sentence the confirm strip asks, per [BrowserConfirm.kind].
String browserConfirmSentence(BrowserConfirm confirm, String language) {
  final zh = language == 'zh';
  final host = confirm.host, label = confirm.label;
  return switch (confirm.kind) {
    'submit' => zh ? '在 $host 提交「$label」？' : 'Submit “$label” on $host?',
    'new_site' => zh ? '打开新网站 $host？' : 'Open a new site, $host?',
    'long_query' =>
      zh ? '把一段较长的内容带到 $host？' : 'Send a long piece of text to $host?',
    _ => zh ? '允许 Nova 在 $host 继续？' : 'Let Nova continue on $host?',
  };
}

const _handover = <String, (String, String)>{
  'sign_in': ('在这个页面登录', 'sign in on this page'),
  'login': ('在这个页面登录', 'sign in on this page'),
  'payment': ('由你来完成付款', 'finish the payment yourself'),
  'sensitive_field': ('填写密码或验证码', 'enter the password or code'),
  'captcha': ('完成网站的验证', 'complete the site’s check'),
  'verification': ('完成网站的验证', 'complete the site’s check'),
};

/// Why the page waits for the user: shared copy first, then browser codes,
/// then the agent's own short sentence, else a calm fallback.
String browserHandoverCopy(String? reason, String language) {
  final zh = language == 'zh';
  final fallback = zh ? '需要你来处理这一步' : 'this step needs you';
  final text = reason?.trim() ?? '';
  if (text.isEmpty) return fallback;
  if (hasReasonCopy(text)) return reasonCopy(text, language: language);
  final known = _handover[text];
  if (known != null) return zh ? known.$1 : known.$2;
  return humanReason(text, language: language, fallback: fallback);
}

String browserWaitingLine(String? reason, String language) => language == 'zh'
    ? 'Nova 在等你：${browserHandoverCopy(reason, language)}'
    : 'Nova is waiting for you: ${browserHandoverCopy(reason, language)}';

/// Shared amber-tinted shell of the confirm and handover strips.
class _Strip extends StatelessWidget {
  const _Strip({
    super.key,
    required this.icon,
    required this.text,
    required this.secondary,
    required this.primary,
    required this.margin,
  });
  final IconData icon;
  final String text;
  final Widget secondary, primary;
  final EdgeInsetsGeometry margin;
  @override
  Widget build(BuildContext context) => Padding(
    padding: margin,
    child: Semantics(
      container: true,
      liveRegion: true,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: Nova.star.withValues(alpha: .14),
          borderRadius: BorderRadius.circular(14),
        ),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 12, 8, 4),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.only(right: 6),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(top: 1),
                      child: Icon(icon, size: 18, color: Nova.star),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        text,
                        maxLines: 3,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: Nova.text,
                          fontSize: 16,
                          height: 1.35,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [secondary, const SizedBox(width: 4), primary],
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

ButtonStyle _quiet(Color color) => TextButton.styleFrom(
  foregroundColor: color,
  minimumSize: const Size(64, 44),
  padding: const EdgeInsets.symmetric(horizontal: 14),
);

final _filled = FilledButton.styleFrom(
  minimumSize: const Size(96, 40),
  padding: const EdgeInsets.symmetric(horizontal: 20),
  tapTargetSize: MaterialTapTargetSize.padded,
  textStyle: const TextStyle(
    fontFamily: 'CupertinoSystemText',
    fontSize: 15,
    fontWeight: FontWeight.w600,
  ),
);

/// Inline "Allow once / Deny" strip above the composer. Not a modal: the chat
/// stays readable and the PiP shows the page behind the question.
class BrowserConfirmStrip extends StatelessWidget {
  const BrowserConfirmStrip({
    super.key,
    required this.state,
    this.language = 'zh',
    this.margin = const EdgeInsets.fromLTRB(16, 0, 16, 8),
  });
  final BrowserViewState state;
  final String language;
  final EdgeInsetsGeometry margin;
  String t(String zh, String en) => language == 'zh' ? zh : en;
  @override
  Widget build(BuildContext context) {
    final confirm = state.confirm;
    if (confirm == null) return const SizedBox.shrink();
    return _Strip(
      key: const ValueKey('browser-confirm-strip'),
      icon: LucideIcons.shieldCheck,
      text: browserConfirmSentence(confirm, language),
      margin: margin,
      secondary: TextButton(
        key: const ValueKey('browser-deny'),
        onPressed: state.onDeny,
        style: _quiet(Nova.secondary),
        child: Text(t('拒绝', 'Deny')),
      ),
      primary: FilledButton(
        key: const ValueKey('browser-allow-once'),
        onPressed: state.onAllowOnce,
        style: _filled,
        child: Text(t('允许一次', 'Allow once')),
      ),
    );
  }
}

/// The page needs the user's hands: sign-in, a code or a payment.
class BrowserHandoverStrip extends StatelessWidget {
  const BrowserHandoverStrip({
    super.key,
    required this.state,
    this.language = 'zh',
    this.margin = const EdgeInsets.fromLTRB(16, 0, 16, 8),
  });
  final BrowserViewState state;
  final String language;
  final EdgeInsetsGeometry margin;
  String t(String zh, String en) => language == 'zh' ? zh : en;
  @override
  Widget build(BuildContext context) => _Strip(
    key: const ValueKey('browser-handover-strip'),
    icon: LucideIcons.hand,
    text: browserWaitingLine(state.handoverReason, language),
    margin: margin,
    secondary: TextButton(
      key: const ValueKey('browser-handover-stop'),
      onPressed: state.onStop,
      style: _quiet(Nova.red),
      child: Text(t('停止', 'Stop')),
    ),
    primary: FilledButton(
      key: const ValueKey('browser-handover-take-over'),
      onPressed: state.onTakeOver,
      style: _filled,
      child: Text(t('接管', 'Take over')),
    ),
  );
}

/// Shows the confirm or handover strip for the current phase, or nothing.
class BrowserAttentionStrip extends StatelessWidget {
  const BrowserAttentionStrip({
    super.key,
    required this.state,
    this.language = 'zh',
    this.margin = const EdgeInsets.fromLTRB(16, 0, 16, 8),
  });
  final BrowserViewState state;
  final String language;
  final EdgeInsetsGeometry margin;
  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: state,
    builder: (context, _) {
      final child = switch (state.phase) {
        BrowserPhase.needsConfirm when state.confirm != null =>
          BrowserConfirmStrip(state: state, language: language, margin: margin),
        BrowserPhase.needsUser => BrowserHandoverStrip(
          state: state,
          language: language,
          margin: margin,
        ),
        _ => const SizedBox.shrink(key: ValueKey('browser-no-strip')),
      };
      final reduced = MediaQuery.disableAnimationsOf(context);
      return AnimatedSize(
        duration: reduced ? Duration.zero : const Duration(milliseconds: 200),
        curve: Curves.easeOutCubic,
        alignment: Alignment.bottomCenter,
        child: AnimatedSwitcher(
          duration: reduced ? Duration.zero : const Duration(milliseconds: 180),
          switchInCurve: Curves.easeOutCubic,
          switchOutCurve: Curves.easeOutCubic,
          child: child,
        ),
      );
    },
  );
}
