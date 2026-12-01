import 'package:flutter/widgets.dart';

/// What leaving the current Space would cut short. Screens add a check that
/// answers with one sentence for the user, or null when nothing is at stake.
class SpaceLeave {
  final _checks = <String? Function()>{};
  void add(String? Function() check) => _checks.add(check);
  void remove(String? Function() check) => _checks.remove(check);

  String? get loss {
    for (final check in _checks) {
      final loss = check();
      if (loss != null) return loss;
    }
    return null;
  }
}

class SpaceLeaveScope extends InheritedWidget {
  const SpaceLeaveScope({super.key, required this.leave, required super.child});
  final SpaceLeave leave;

  /// Null outside a Space. Safe to call from initState.
  static SpaceLeave? read(BuildContext context) =>
      context.getInheritedWidgetOfExactType<SpaceLeaveScope>()?.leave;

  @override
  bool updateShouldNotify(SpaceLeaveScope oldWidget) => false;
}
