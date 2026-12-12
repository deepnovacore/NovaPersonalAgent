import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import 'components.dart' show InfoKey;
import 'glass.dart';
import 'motion.dart';
import 'theme.dart';

// The app's one pull-down menu, as on iOS: a glass panel that grows out of
// what was pressed. Every menu (a device, a row's ⋯, a message's long
// press, a choice that used to be a dropdown) opens through [showNovaMenu].

/// One row of [showNovaMenu].
class NovaMenuItem<T> {
  const NovaMenuItem({
    required this.value,
    required this.title,
    this.icon,
    this.detail,
    this.online,
    this.divider = false,
    this.color,
    this.destructive = false,
    this.key,
  });

  /// What the menu returns when this row is chosen.
  final T value;
  final IconData? icon;
  final String title;

  /// A second line, such as who 自动 means now.
  final String? detail;

  /// A presence dot after the title: filled when online, hollow when not;
  /// none for rows that are not one device.
  final bool? online;

  /// A hairline under this row, setting the rows after it apart.
  final bool divider;

  /// The icon's tint; the text colour without one.
  final Color? color;

  /// Takes something away: icon and title in red.
  final bool destructive;

  /// The row's key; `'$keyPrefix:$value'` without one.
  final Key? key;
}

/// Opens a pull-down under the widget of [anchor], or at [at] (a global
/// position, such as where a long press landed); the chosen value, or null
/// when dismissed. The row whose value is [current] is checked. [title]
/// heads the rows and [footer] notes something under them, as in an iOS
/// pull-down. With [infoLabel] the rows' details and the footer start hidden
/// behind an ⓘ beside the title, labelled so (board ui-polish-1209).
///
/// It grows from its anchor's corner, from 0.92 with a fade, over
/// [NovaMotion.quick] and leaves on [NovaMotion.exit]; under Reduce Motion
/// it only fades.
Future<T?> showNovaMenu<T>(
  BuildContext anchor, {
  required List<NovaMenuItem<T>> items,
  T? current,
  Offset? at,
  String keyPrefix = 'nova-menu',
  bool alignEnd = false,
  String? title,
  String? footer,
  String? infoLabel,
  double width = 248,
  bool shrinkWrap = false,
}) {
  final navigator = Navigator.of(anchor);
  final overlay = navigator.overlay?.context.findRenderObject() as RenderBox?;
  if (overlay == null) return Future.value();
  final Rect rect;
  if (at != null) {
    rect = overlay.globalToLocal(at) & Size.zero;
  } else {
    final box = anchor.findRenderObject() as RenderBox?;
    if (box == null) return Future.value();
    rect = Rect.fromPoints(
      box.localToGlobal(Offset.zero, ancestor: overlay),
      box.localToGlobal(box.size.bottomRight(Offset.zero), ancestor: overlay),
    );
  }
  return navigator.push<T>(
    _NovaMenuRoute<T>(
      anchor: rect,
      items: items,
      current: current,
      keyPrefix: keyPrefix,
      alignEnd: alignEnd,
      title: title,
      footer: footer,
      infoLabel: infoLabel,
      width: width,
      shrinkWrap: shrinkWrap,
      barrierLabel: MaterialLocalizations.of(anchor).modalBarrierDismissLabel,
    ),
  );
}

class _NovaMenuRoute<T> extends PopupRoute<T> {
  _NovaMenuRoute({
    required this.anchor,
    required this.items,
    required this.current,
    required this.keyPrefix,
    required this.alignEnd,
    required this.barrierLabel,
    this.title,
    this.footer,
    this.infoLabel,
    this.width = 248,
    this.shrinkWrap = false,
  });
  final Rect anchor;
  final List<NovaMenuItem<T>> items;
  final T? current;
  final String keyPrefix;
  final bool alignEnd;
  final String? title, footer, infoLabel;
  final double width;

  /// As wide as its rows need, from [minShrinkWidth] up to [width], rather
  /// than always [width] (feedback 12-12 ④).
  final bool shrinkWrap;
  static const minShrinkWidth = 200.0;

  @override
  final String barrierLabel;

  @override
  Color? get barrierColor => null;

  @override
  bool get barrierDismissible => true;

  @override
  Duration get transitionDuration => NovaMotion.quick;

  @override
  Duration get reverseTransitionDuration => NovaMotion.exit(NovaMotion.quick);

  // Made once, not in build: a CurvedAnimation made in build would stay
  // subscribed to the route's animation after every rebuild.
  CurvedAnimation? _curve;
  Size? _openedOn;
  bool _leaving = false;

  Animation<double> _curved(Animation<double> animation) =>
      _curve ??= CurvedAnimation(
        parent: animation,
        curve: NovaMotion.enter,
        reverseCurve: NovaMotion.leave,
      );

  @override
  void dispose() {
    _curve?.dispose();
    super.dispose();
  }

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) {
    final size = MediaQuery.sizeOf(context);
    // The anchor was measured on the screen as it was: once the screen
    // turns or resizes, the menu goes rather than hang in the wrong place.
    final opened = _openedOn ??= size;
    if (opened != size && !_leaving) {
      _leaving = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (isActive) navigator?.removeRoute(this);
      });
    }
    final width = (size.width - 24).clamp(0.0, this.width);
    final maxLeft = (size.width - width - 12).clamp(12.0, double.infinity);
    final left = alignEnd
        ? (anchor.right - width).clamp(12.0, maxLeft)
        : anchor.left.clamp(12.0, maxLeft);
    // Room below the anchor, above the keyboard and the home indicator; when
    // too little is left there (landscape with the keyboard up), above it.
    final media = MediaQuery.of(context);
    final below =
        size.height -
        media.viewInsets.bottom -
        media.padding.bottom -
        (anchor.bottom + 6) -
        12;
    final above = anchor.top - 6 - media.padding.top - 12;
    final up = below < 120 && above > below;
    final maxHeight = (up ? above : below).clamp(0.0, size.height * .6);
    final curved = _curved(animation);
    final reduced = NovaMotion.of(context).reduced;
    Widget panel = _NovaMenuPanel<T>(
      items: items,
      current: current,
      keyPrefix: keyPrefix,
      maxHeight: maxHeight,
      title: title,
      footer: footer,
      infoLabel: infoLabel,
    );
    if (!reduced) {
      panel = ScaleTransition(
        alignment: switch ((up, alignEnd)) {
          (false, false) => Alignment.topLeft,
          (false, true) => Alignment.topRight,
          (true, false) => Alignment.bottomLeft,
          (true, true) => Alignment.bottomRight,
        },
        scale: curved.drive(Tween(begin: .92, end: 1.0)),
        child: panel,
      );
    }
    return Stack(
      children: [
        Positioned(
          top: up ? null : anchor.bottom + 6,
          bottom: up ? size.height - anchor.top + 6 : null,
          left: shrinkWrap && alignEnd ? null : left,
          // Held by its end, so a narrower menu still lines up with it.
          right: shrinkWrap && alignEnd
              ? (size.width - anchor.right).clamp(12.0, size.width - 12)
              : null,
          width: shrinkWrap ? null : width,
          child: FadeTransition(
            opacity: curved,
            child: shrinkWrap
                ? ConstrainedBox(
                    constraints: BoxConstraints(
                      minWidth: minShrinkWidth.clamp(0.0, width),
                      maxWidth: width,
                    ),
                    child: IntrinsicWidth(child: panel),
                  )
                : panel,
          ),
        ),
      ],
    );
  }
}

class _NovaMenuPanel<T> extends StatefulWidget {
  const _NovaMenuPanel({
    required this.items,
    required this.current,
    required this.keyPrefix,
    required this.maxHeight,
    this.title,
    this.footer,
    this.infoLabel,
  });
  final List<NovaMenuItem<T>> items;
  final T? current;
  final String keyPrefix;
  final double maxHeight;
  final String? title, footer, infoLabel;

  @override
  State<_NovaMenuPanel<T>> createState() => _NovaMenuPanelState<T>();
}

class _NovaMenuPanelState<T> extends State<_NovaMenuPanel<T>> {
  /// Whether the details show: always without an ⓘ, else once it is on.
  late bool _explained = widget.infoLabel == null;

  String get keyPrefix => widget.keyPrefix;
  String? get footer => _explained ? widget.footer : null;

  Widget _hairline() => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
    child: Divider(height: .6, thickness: .6, color: Nova.separator),
  );

  @override
  Widget build(BuildContext context) {
    final info = widget.infoLabel;
    return NovaGlass(
      radius: 18,
      fallback: BoxDecoration(
        color: Nova.dark ? Nova.cell : Nova.page,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: Nova.separator, width: .6),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: Nova.dark ? .4 : .12),
            blurRadius: 18,
            offset: const Offset(0, 6),
          ),
        ],
      ),
      child: Material(
        type: MaterialType.transparency,
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: widget.maxHeight),
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(6),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (widget.title case final title?)
                  Padding(
                    padding: EdgeInsets.fromLTRB(
                      10,
                      info == null ? 6 : 0,
                      info == null ? 10 : 0,
                      info == null ? 4 : 0,
                    ),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            title,
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                              color: Nova.tertiary,
                            ),
                          ),
                        ),
                        if (info != null)
                          InfoKey(
                            key: ValueKey('$keyPrefix.info'),
                            on: _explained,
                            label: info,
                            onPressed: () =>
                                setState(() => _explained = !_explained),
                          ),
                      ],
                    ),
                  ),
                for (final item in widget.items) ...[
                  _row(context, item),
                  if (item.divider) _hairline(),
                ],
                if (footer case final footer?) ...[
                  _hairline(),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(10, 4, 10, 6),
                    child: Text(
                      footer,
                      key: ValueKey('$keyPrefix.footer'),
                      style: TextStyle(
                        fontSize: 12,
                        height: 1.4,
                        color: Nova.tertiary,
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _row(BuildContext context, NovaMenuItem<T> item) {
    final chosen = widget.current != null && item.value == widget.current;
    final online = item.online;
    final ink = item.destructive ? Nova.red : Nova.text;
    final icon = item.icon;
    return Semantics(
      selected: chosen,
      button: true,
      child: InkWell(
        key: item.key ?? ValueKey('$keyPrefix:${item.value}'),
        borderRadius: BorderRadius.circular(12),
        onTap: () => Navigator.pop(context, item.value),
        child: Container(
          constraints: const BoxConstraints(minHeight: 44),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          decoration: chosen
              ? BoxDecoration(
                  color: Nova.text.withValues(alpha: .06),
                  borderRadius: BorderRadius.circular(12),
                )
              : null,
          child: Row(
            children: [
              if (icon != null) ...[
                Icon(
                  icon,
                  size: 18,
                  color: item.destructive ? ink : item.color ?? ink,
                ),
                const SizedBox(width: 10),
              ],
              Expanded(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            item.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 15,
                              color: ink,
                              fontWeight: chosen
                                  ? FontWeight.w600
                                  : FontWeight.w400,
                            ),
                          ),
                        ),
                        if (online != null) ...[
                          const SizedBox(width: 6),
                          PresenceDot(online: online),
                        ],
                      ],
                    ),
                    if (item.detail case final detail? when _explained)
                      Text(
                        detail,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 12, color: Nova.tertiary),
                      ),
                  ],
                ),
              ),
              if (chosen) Icon(LucideIcons.check, size: 16, color: Nova.text),
            ],
          ),
        ),
      ),
    );
  }
}

/// Filled when online, hollow when not; the words beside it say which.
class PresenceDot extends StatelessWidget {
  const PresenceDot({super.key, required this.online});
  final bool online;

  @override
  Widget build(BuildContext context) => Container(
    width: 7,
    height: 7,
    decoration: BoxDecoration(
      shape: BoxShape.circle,
      color: online ? Nova.ok : null,
      border: online ? null : Border.all(color: Nova.tertiary, width: 1.4),
    ),
  );
}

/// A form field that picks one of [items] from a [showNovaMenu] pull-down,
/// the iOS way, in place of a Material dropdown. It looks like the text
/// fields around it ([decoration]), shows the chosen row's title, and calls
/// [onChanged] only when another row is chosen. Rows may carry a null
/// value (「默认」); without [onChanged] it is disabled.
class NovaMenuField<T> extends StatelessWidget {
  const NovaMenuField({
    super.key,
    required this.items,
    required this.value,
    required this.onChanged,
    this.decoration = const InputDecoration(),
    this.keyPrefix = 'nova-menu-field',
    this.style,
  });
  final List<NovaMenuItem<T>> items;
  final T value;
  final ValueChanged<T>? onChanged;
  final InputDecoration decoration;

  /// Each row's key is `'$keyPrefix:$value'` unless it has its own.
  final String keyPrefix;
  final TextStyle? style;

  Future<void> _open(BuildContext anchor) async {
    final chosen = items.indexWhere((item) => item.value == value);
    final picked = await showNovaMenu<int>(
      anchor,
      current: chosen < 0 ? null : chosen,
      keyPrefix: keyPrefix,
      width: (anchor.size?.width ?? 248).clamp(200.0, 320.0),
      items: [
        for (final (i, item) in items.indexed)
          NovaMenuItem<int>(
            value: i,
            title: item.title,
            icon: item.icon,
            detail: item.detail,
            divider: item.divider,
            color: item.color,
            destructive: item.destructive,
            key: item.key ?? ValueKey('$keyPrefix:${item.value}'),
          ),
      ],
    );
    if (picked == null || picked == chosen) return;
    onChanged?.call(items[picked].value);
  }

  @override
  Widget build(BuildContext context) {
    final enabled = onChanged != null;
    final chosen = items.where((item) => item.value == value).firstOrNull;
    return Builder(
      builder: (anchor) => Semantics(
        button: true,
        enabled: enabled,
        // Focusable, so a hardware keyboard reaches and opens it too.
        child: InkWell(
          splashFactory: NoSplash.splashFactory,
          highlightColor: Colors.transparent,
          onTap: enabled ? () => _open(anchor) : null,
          child: InputDecorator(
            isEmpty: chosen == null,
            decoration: decoration.copyWith(
              enabled: enabled,
              suffixIcon:
                  decoration.suffixIcon ??
                  Icon(
                    LucideIcons.chevronsUpDown,
                    size: 16,
                    color: Nova.tertiary,
                  ),
            ),
            child: chosen == null
                ? null
                : Text(
                    chosen.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: style,
                  ),
          ),
        ),
      ),
    );
  }
}
