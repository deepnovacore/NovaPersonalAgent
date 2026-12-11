import 'package:flutter/material.dart';

import 'components.dart';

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
      final discard =
          await showNovaActions(
            context,
            language: widget.language,
            title: t('还没保存', 'Not saved yet'),
            cancelLabel: t('继续编辑', 'Keep editing'),
            actions: [
              (
                value: 'discard',
                label: t('放弃修改', 'Discard'),
                destructive: true,
              ),
            ],
          ) ==
          'discard';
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
