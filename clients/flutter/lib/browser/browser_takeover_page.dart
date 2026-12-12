import 'package:flutter/material.dart';
import '../persona/persona.dart' show named;
import 'package:lucide_icons_flutter/lucide_icons.dart';
import '../ui/browser_confirm_strip.dart';
import '../ui/theme.dart';
import 'browser_view_state.dart';

/// Full screen while the user holds the agent browser (sign-in, a code, a
/// payment). Leaving by back gesture or close counts as Done, never as cancel.
class BrowserTakeoverPage extends StatefulWidget {
  const BrowserTakeoverPage({
    super.key,
    required this.state,
    required this.webView,
    this.language = 'zh',
  });
  final BrowserViewState state;

  /// The platform view `nova/browser/view`; a placeholder in tests.
  final Widget webView;
  final String language;

  @override
  State<BrowserTakeoverPage> createState() => _BrowserTakeoverPageState();
}

class _BrowserTakeoverPageState extends State<BrowserTakeoverPage> {
  bool _leaving = false;
  String t(String zh, String en) => widget.language == 'zh' ? zh : en;

  void _leave(VoidCallback? action) {
    if (_leaving) return;
    setState(() => _leaving = true);
    // The action can end the takeover at once, and the overlay then closes
    // this page itself; popping again would take the page beneath with it.
    final route = ModalRoute.of(context);
    action?.call();
    if (!mounted || route == null || !route.isCurrent) return;
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final state = widget.state;
    return PopScope(
      canPop: _leaving,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _leave(state.onFinishTakeover);
      },
      child: Scaffold(
        backgroundColor: Nova.page,
        body: ListenableBuilder(
          listenable: state,
          builder: (context, _) => Column(
            children: [
              _top(context, state),
              Expanded(child: ClipRect(child: widget.webView)),
              _bottom(context, state),
            ],
          ),
        ),
      ),
    );
  }

  Widget _top(BuildContext context, BrowserViewState state) => DecoratedBox(
    decoration: BoxDecoration(
      color: Nova.page,
      border: Border(bottom: BorderSide(color: Nova.separator, width: .5)),
    ),
    child: SafeArea(
      bottom: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 8, 10),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(LucideIcons.globe, size: 15, color: Nova.secondary),
                      const SizedBox(width: 6),
                      Flexible(
                        child: Text(
                          state.host.isEmpty ? t('网页', 'Web page') : state.host,
                          key: const ValueKey('browser-takeover-host'),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: Nova.text,
                            fontSize: 17,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 2),
                  Text(
                    browserWaitingLine(state.handoverReason, widget.language),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: Nova.secondary,
                      fontSize: 13,
                      height: 1.35,
                    ),
                  ),
                ],
              ),
            ),
            IconButton(
              key: const ValueKey('browser-takeover-close'),
              tooltip: t('处理好了', 'Done'),
              onPressed: () => _leave(state.onFinishTakeover),
              constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
              icon: Icon(
                LucideIcons.chevronDown,
                size: 20,
                color: Nova.secondary,
              ),
            ),
          ],
        ),
      ),
    ),
  );

  Widget _bottom(BuildContext context, BrowserViewState state) => DecoratedBox(
    decoration: BoxDecoration(
      color: Nova.page,
      border: Border(top: BorderSide(color: Nova.separator, width: .5)),
    ),
    child: SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 10),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              t(
                named('你在这里输入的内容不会交给 NearSide'),
                named('What you type here is not shared with NearSide'),
              ),
              textAlign: TextAlign.center,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: Nova.tertiary, fontSize: 12),
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                TextButton(
                  key: const ValueKey('browser-takeover-cancel'),
                  onPressed: () => _leave(state.onStop),
                  style: TextButton.styleFrom(
                    foregroundColor: Nova.red,
                    minimumSize: const Size(64, 48),
                    padding: const EdgeInsets.symmetric(horizontal: 14),
                  ),
                  child: Text(t('取消任务', 'Cancel task')),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: FilledButton(
                    key: const ValueKey('browser-takeover-done'),
                    onPressed: () => _leave(state.onFinishTakeover),
                    style: FilledButton.styleFrom(
                      minimumSize: const Size.fromHeight(48),
                    ),
                    child: Text(t('处理好了', 'Done, continue')),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    ),
  );
}
