import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

/// Whether the focused node belongs to a text field, the only focus a tap on
/// empty space should take away.
bool _textFocused() {
  final focus = FocusManager.instance.primaryFocus;
  final context = focus?.context;
  if (context == null) return false;
  return context.widget is EditableText ||
      context.findAncestorWidgetOfExactType<EditableText>() != null;
}

/// Puts the keyboard away when a tap lands where nothing else wants it.
///
/// It joins every gesture arena as the outermost tap, so a button, a field
/// or a card that takes the tap wins and this never fires; only a tap on
/// empty space (or on what merely scrolls) reaches it. Phones only: on a
/// computer a click elsewhere keeps the caret where it was.
class NovaKeyboardDismiss extends StatefulWidget {
  const NovaKeyboardDismiss({super.key, required this.child});
  final Widget child;

  static bool get _phone =>
      defaultTargetPlatform == TargetPlatform.iOS ||
      defaultTargetPlatform == TargetPlatform.android;

  /// Takes the focus off a text field, if one has it.
  static void dismiss() {
    if (_textFocused()) FocusManager.instance.primaryFocus?.unfocus();
  }

  @override
  State<NovaKeyboardDismiss> createState() => _NovaKeyboardDismissState();
}

class _NovaKeyboardDismissState extends State<NovaKeyboardDismiss> {
  bool _typing = false;

  @override
  void initState() {
    super.initState();
    FocusManager.instance.addListener(_focusChanged);
    _typing = _textFocused();
  }

  @override
  void dispose() {
    FocusManager.instance.removeListener(_focusChanged);
    super.dispose();
  }

  void _focusChanged() {
    final typing = _textFocused();
    if (typing != _typing && mounted) setState(() => _typing = typing);
  }

  // Only while a field has the focus does it join the arena at all: with
  // no keyboard up, an uncontested button presses as fast as ever. The
  // detector stays either way, so the tree under it never changes shape.
  @override
  Widget build(BuildContext context) => GestureDetector(
    behavior: HitTestBehavior.translucent,
    excludeFromSemantics: true,
    onTap: NovaKeyboardDismiss._phone && _typing
        ? NovaKeyboardDismiss.dismiss
        : null,
    child: widget.child,
  );
}
