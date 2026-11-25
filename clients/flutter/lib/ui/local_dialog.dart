import 'package:flutter/material.dart';

/// Keep form controllers alive until the closing route has left the overlay.
/// Navigator.pop resolves before the dialog's exit animation has finished.
///
/// With [dirty], a tap outside or the system back gesture asks first while it
/// returns true; the dialog's own buttons close it as usual.
Future<T?> showLocalDialog<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  bool Function()? dirty,
  String language = 'zh',
  bool useRootNavigator = true,
}) async {
  final navigator = Navigator.of(context, rootNavigator: useRootNavigator);
  final route = DialogRoute<T>(
    context: context,
    builder: dirty == null
        ? builder
        : (context) => UnsavedGuard(
            dirty: dirty,
            language: language,
            child: Builder(builder: builder),
          ),
    themes: InheritedTheme.capture(from: context, to: navigator.context),
  );
  final result = await navigator.push(route);
  await route.completed;
  return result;
}

/// Whether any of [fields], or [extra], differs from how it is now.
bool Function() editedSince(
  List<TextEditingController> fields, [
  Object? Function()? extra,
]) {
  final texts = [for (final field in fields) field.text], other = extra?.call();
  return () {
    for (var i = 0; i < fields.length; i++) {
      if (fields[i].text != texts[i]) return true;
    }
    return extra?.call() != other;
  };
}

/// Asks before an accidental dismissal drops what the user entered.
class UnsavedGuard extends StatefulWidget {
  const UnsavedGuard({
    super.key,
    required this.dirty,
    required this.child,
    this.language = 'zh',
    this.blocked,
    this.discarded,
  });
  final bool Function() dirty;

  /// While true nothing closes the route, e.g. during a save.
  final bool Function()? blocked;

  /// The result the route closes with when nothing is kept.
  final Object? discarded;
  final String language;
  final Widget child;
  @override
  State<UnsavedGuard> createState() => _UnsavedGuardState();
}

class _UnsavedGuardState extends State<UnsavedGuard> {
  bool _asking = false;
  String t(String zh, String en) => widget.language == 'zh' ? zh : en;

  Future<void> _leave() async {
    if (_asking || widget.blocked?.call() == true) return;
    final navigator = Navigator.of(context), route = ModalRoute.of(context);
    if (widget.dirty()) {
      _asking = true;
      final discard = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(t('还没保存', 'Not saved yet')),
          actions: [
            TextButton(
              key: const ValueKey('unsaved.discard'),
              onPressed: () => Navigator.pop(context, true),
              child: Text(t('放弃修改', 'Discard')),
            ),
            FilledButton(
              key: const ValueKey('unsaved.keep'),
              onPressed: () => Navigator.pop(context, false),
              child: Text(t('继续编辑', 'Keep editing')),
            ),
          ],
        ),
      );
      _asking = false;
      if (discard != true || !mounted) return;
    }
    if (route?.isCurrent == true) navigator.pop(widget.discarded);
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: false,
    onPopInvokedWithResult: (popped, _) {
      if (!popped) _leave();
    },
    child: widget.child,
  );
}
