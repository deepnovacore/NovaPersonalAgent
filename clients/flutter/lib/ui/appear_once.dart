import 'package:flutter/material.dart';

import 'motion.dart';

/// Remembers which items a list has shown, so only items that arrive while
/// something is being written fade in, and each of them only once.
///
/// [ids] are the items shown now; null while the list has not loaded, so
/// what is already saved never counts as new. Outside [live] new items
/// just appear.
class NovaAppearScope extends StatefulWidget {
  const NovaAppearScope({
    super.key,
    required this.ids,
    required this.live,
    required this.child,
  });
  final Iterable<String>? ids;
  final bool live;
  final Widget child;

  @override
  State<NovaAppearScope> createState() => _NovaAppearScopeState();
}

class _NovaAppearScopeState extends State<NovaAppearScope> {
  Set<String>? _known;
  final _fresh = <String>{};

  void _take() {
    final ids = widget.ids?.toSet();
    if (ids == null) return;
    final known = _known;
    if (known != null && widget.live) _fresh.addAll(ids.difference(known));
    // Only what is listed now is remembered: an item that left is
    // forgotten, and comes back as new if a run brings it again.
    _fresh.removeWhere((id) => !ids.contains(id));
    _known = ids;
  }

  /// Whether [id] arrived during a run and has not faded in yet.
  bool claim(String id) => _fresh.remove(id);

  @override
  void initState() {
    super.initState();
    _take();
  }

  @override
  void didUpdateWidget(covariant NovaAppearScope oldWidget) {
    super.didUpdateWidget(oldWidget);
    _take();
  }

  @override
  Widget build(BuildContext context) =>
      _AppearScope(state: this, child: widget.child);
}

class _AppearScope extends InheritedWidget {
  const _AppearScope({required this.state, required super.child});
  final _NovaAppearScopeState state;
  @override
  bool updateShouldNotify(_AppearScope oldWidget) => false;
}

/// One item of a [NovaAppearScope]: fades in once when it is new. Rebuilds
/// and in-place updates keep it as it is.
///
/// Its state belongs to [id], not to its place in the list: a list that can
/// insert or reorder items must also key each one by the same identity
/// (as [NovaAppear.keyed] does), or a new item inherits an older one's state.
class NovaAppear extends StatefulWidget {
  const NovaAppear({super.key, required this.id, required this.child});

  /// Keyed by [id], so the item keeps its own state wherever it moves.
  NovaAppear.keyed({required this.id, required this.child})
    : super(key: ValueKey('nova-appear:$id'));
  final String id;
  final Widget child;

  static const duration = NovaMotion.base;

  @override
  State<NovaAppear> createState() => _NovaAppearState();
}

class _NovaAppearState extends State<NovaAppear>
    with SingleTickerProviderStateMixin {
  AnimationController? _fade;
  CurvedAnimation? _curve;
  Animation<double> _opacity = const AlwaysStoppedAnimation(1);
  bool _decided = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_decided) return;
    _decided = true;
    final scope = context.getInheritedWidgetOfExactType<_AppearScope>();
    final fresh = scope?.state.claim(widget.id) ?? false;
    if (!fresh || (MediaQuery.maybeDisableAnimationsOf(context) ?? false)) {
      return;
    }
    final fade = _fade = AnimationController(
      vsync: this,
      duration: NovaAppear.duration,
    )..forward();
    _opacity = _curve = CurvedAnimation(parent: fade, curve: NovaMotion.enter);
  }

  @override
  void dispose() {
    _curve?.dispose();
    _fade?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => FadeTransition(
    key: ValueKey('appear:${widget.id}'),
    opacity: _opacity,
    child: widget.child,
  );
}
