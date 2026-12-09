import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

/// Board 12-09: what the app draws above every route — today the Space's
/// approval cards, so a request is never interleaved with a page and stays
/// on top of pages pushed later. The home screen [show]s a builder; the
/// MaterialApp builder lays [NovaAppLayerHost] over the navigator.
class NovaAppLayer extends ChangeNotifier {
  NovaAppLayer._();
  static final instance = NovaAppLayer._();

  WidgetBuilder? _builder;
  WidgetBuilder? get builder => _builder;

  void show(WidgetBuilder builder) {
    _builder = builder;
    _notify();
  }

  /// Clears only the builder its owner set, so a newer owner keeps its own.
  void hide(WidgetBuilder builder) {
    if (_builder != builder) return;
    _builder = null;
    _notify();
  }

  /// The owner's inputs changed (e.g. the app language): build it again.
  void refresh() => _notify();

  bool _pending = false;

  /// Owners show and hide from initState and dispose, which may run while
  /// the host itself is building: the host then rebuilds after the frame.
  void _notify() {
    final phase = SchedulerBinding.instance.schedulerPhase;
    if (phase != SchedulerPhase.persistentCallbacks &&
        phase != SchedulerPhase.midFrameMicrotasks) {
      notifyListeners();
      return;
    }
    if (_pending) return;
    _pending = true;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      _pending = false;
      notifyListeners();
    });
  }
}

class NovaAppLayerHost extends StatelessWidget {
  const NovaAppLayerHost({super.key, required this.child, this.layer});
  final Widget? child;
  final NovaAppLayer? layer;

  @override
  Widget build(BuildContext context) {
    final layer = this.layer ?? NovaAppLayer.instance;
    return Stack(
      children: [
        Positioned.fill(child: child ?? const SizedBox.shrink()),
        // Empty, it lets every touch through to the page below.
        Positioned.fill(
          child: ListenableBuilder(
            listenable: layer,
            builder: (context, _) =>
                layer.builder?.call(context) ?? const SizedBox.shrink(),
          ),
        ),
      ],
    );
  }
}
