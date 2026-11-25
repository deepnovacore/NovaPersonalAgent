import 'package:flutter/cupertino.dart';
import '../ui/browser_confirm_strip.dart';
import '../ui/browser_pip.dart';
import 'browser_takeover_page.dart';
import 'browser_view_state.dart';

/// Everything the agent browser shows over the app: the floating picture, the
/// strip that asks for a confirmation or a handover, and the full-screen page
/// while the user holds the browser. Fill a [Stack] with it; it takes touches
/// only on what it draws.
class BrowserOverlay extends StatefulWidget {
  const BrowserOverlay({
    super.key,
    required this.state,
    required this.webView,
    this.language = 'zh',
    this.topInset = 8,
    this.bottomInset = 8,
  });
  final BrowserViewState state;

  /// Builds the platform view shown on the takeover page.
  final WidgetBuilder webView;
  final String language;

  /// Space kept clear above (app bar) and below (composer, tab bar, call
  /// controls) the picture and the strip.
  final double topInset, bottomInset;

  @override
  State<BrowserOverlay> createState() => _BrowserOverlayState();
}

class _BrowserOverlayState extends State<BrowserOverlay> {
  Route<void>? _takeover;

  @override
  void initState() {
    super.initState();
    widget.state.addListener(_sync);
  }

  @override
  void didUpdateWidget(BrowserOverlay old) {
    super.didUpdateWidget(old);
    if (old.state != widget.state) {
      old.state.removeListener(_sync);
      widget.state.addListener(_sync);
    }
  }

  @override
  void dispose() {
    widget.state.removeListener(_sync);
    super.dispose();
  }

  void _sync() {
    if (!mounted) return;
    final held = widget.state.phase == BrowserPhase.takenOver;
    final navigator = Navigator.of(context, rootNavigator: true);
    if (held && _takeover == null) {
      final route = _takeover = CupertinoPageRoute<void>(
        fullscreenDialog: true,
        builder: (context) => BrowserTakeoverPage(
          state: widget.state,
          webView: widget.webView(context),
          language: widget.language,
        ),
      );
      navigator.push(route).whenComplete(() {
        if (_takeover == route) _takeover = null;
      });
    } else if (!held && _takeover != null) {
      // Stopped or timed out while the page was open.
      final route = _takeover!;
      _takeover = null;
      if (route.isActive) navigator.removeRoute(route);
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = widget.state;
    return ListenableBuilder(
      listenable: state,
      builder: (context, _) {
        if (state.phase == BrowserPhase.idle) return const SizedBox.shrink();
        final asking =
            state.phase == BrowserPhase.needsConfirm ||
            state.phase == BrowserPhase.needsUser;
        return Stack(
          children: [
            Positioned.fill(
              child: BrowserPip(
                state: state,
                language: widget.language,
                topInset: widget.topInset,
                // Keeps the picture clear of the strip below it.
                bottomInset: widget.bottomInset + (asking ? 104 : 0),
              ),
            ),
            if (asking)
              Positioned(
                left: 0,
                right: 0,
                bottom: widget.bottomInset,
                child: BrowserAttentionStrip(
                  state: state,
                  language: widget.language,
                ),
              ),
          ],
        );
      },
    );
  }
}
