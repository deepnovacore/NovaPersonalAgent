import 'package:flutter/widgets.dart';

/// Opens the sample people from inside a Space, on [page]'s navigator.
typedef SpaceSamples = void Function(BuildContext page);

/// Hands a Space's screens the way to the sample people; absent, or null,
/// while there are none to show.
class SpaceSamplesScope extends InheritedWidget {
  const SpaceSamplesScope({
    super.key,
    required this.open,
    required super.child,
  });
  final SpaceSamples? open;

  static SpaceSamples? read(BuildContext context) =>
      context.getInheritedWidgetOfExactType<SpaceSamplesScope>()?.open;

  @override
  bool updateShouldNotify(SpaceSamplesScope oldWidget) => false;
}
