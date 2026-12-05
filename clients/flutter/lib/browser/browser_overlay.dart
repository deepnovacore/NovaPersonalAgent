import 'package:flutter/cupertino.dart';
import '../ui/browser_confirm_strip.dart';
import '../ui/browser_pip.dart';
import 'browser_takeover_page.dart';
import 'browser_view_state.dart';

/// Room kept for the question strip before it has been laid out once.
const _stripEstimate = 104.0;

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
    this.reserve,
  });
  final BrowserViewState state;

  /// Receives the height the question strip covers right now (0 without
  /// one), so the page beneath can keep its last lines clear of it.
  final ValueNotifier<double>? reserve;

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
  final _strip = GlobalKey();
  double _stripHeight = 0;

  /// The strip's height depends on its sentence and the text size, so it is
  /// measured rather than assumed.
  void _measure(bool asking) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final height = asking ? _strip.currentContext?.size?.height ?? 0.0 : 0.0;
      if (height != _stripHeight) setState(() => _stripHeight = height);
      widget.reserve?.value = height;
    });
  }

  @override
  void initState() {
    super.initState();
    widget.state.addListener(_sync);
  }

  /// Read where dependencies may be taken, not in the state listener.
  bool _reduceMotion = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduceMotion = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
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
      // Slide it away as a person closing it would, not a cut; under
      // Reduce Motion it simply goes.
      if (route.isCurrent && !_reduceMotion) {
        navigator.pop();
      } else if (route.isActive) {
        navigator.removeRoute(route);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = widget.state;
    return ListenableBuilder(
      listenable: state,
      builder: (context, _) {
        final asking =
            state.phase == BrowserPhase.needsConfirm ||
            state.phase == BrowserPhase.needsUser;
        _measure(asking);
        if (state.phase == BrowserPhase.idle) return const SizedBox.shrink();
        return Stack(
          children: [
            Positioned.fill(
              child: BrowserPip(
                state: state,
                language: widget.language,
                topInset: widget.topInset,
                // Keeps the picture clear of the strip below it.
                bottomInset:
                    widget.bottomInset +
                    (!asking
                        ? 0
                        : _stripHeight > 0
                        ? _stripHeight
                        : _stripEstimate),
              ),
            ),
            if (asking)
              Positioned(
                left: 0,
                right: 0,
                bottom: widget.bottomInset,
                child: BrowserAttentionStrip(
                  key: _strip,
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
