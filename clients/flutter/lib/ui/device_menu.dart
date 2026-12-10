import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../sync/device_targets.dart';
import 'device_picker_sheet.dart' show deviceIcon, devicePresence;
import 'components.dart' show InfoKey;
import 'glass.dart';
import 'motion.dart';
import 'theme.dart';

// Board task-entry-1207 G: one pull-down for "which device", in the same
// glass as the header it hangs from. The Tasks filter and a new task's
// device use it; their top row differs (全部设备 / 自动).

/// One row of [showDeviceMenu].
class DeviceMenuItem {
  const DeviceMenuItem({
    required this.value,
    required this.icon,
    required this.title,
    this.detail,
    this.online,
    this.divider = false,
    this.color,
  });

  /// What the menu returns when this row is chosen.
  final String value;
  final IconData icon;
  final String title;

  /// A second line, such as who 自动 means now.
  final String? detail;

  /// A presence dot after the title: filled when online, hollow when not;
  /// none for rows that are not one device.
  final bool? online;

  /// A hairline under this row, after the special first row.
  final bool divider;

  /// The icon's tint; the text colour without one.
  final Color? color;
}

/// The row for another device of the Space, with its presence.
DeviceMenuItem deviceMenuItem(SpaceDevice d, String language) => DeviceMenuItem(
  value: d.device,
  icon: deviceIcon(d.kind),
  title: d.here ? (language == 'zh' ? '本机' : 'This device') : d.name,
  online: d.here ? null : deviceOnline(d),
  detail: d.here || deviceOnline(d) ? null : devicePresence(d, language),
);

/// Opens the menu under the widget of [anchor]; the chosen value, or null
/// when dismissed. [title] heads the rows and [footer] notes something
/// under them, as in an iOS pull-down. With [infoLabel] the rows' details
/// and the footer start hidden behind an ⓘ beside the title, labelled so
/// (board ui-polish-1209).
Future<String?> showDeviceMenu(
  BuildContext anchor, {
  required List<DeviceMenuItem> items,
  required String current,
  String keyPrefix = 'device-menu',
  bool alignEnd = false,
  String? title,
  String? footer,
  String? infoLabel,
  double width = 248,
}) {
  final box = anchor.findRenderObject() as RenderBox?;
  final overlay =
      Navigator.of(anchor).overlay?.context.findRenderObject() as RenderBox?;
  if (box == null || overlay == null) return Future.value();
  final rect = Rect.fromPoints(
    box.localToGlobal(Offset.zero, ancestor: overlay),
    box.localToGlobal(box.size.bottomRight(Offset.zero), ancestor: overlay),
  );
  return Navigator.of(anchor).push<String>(
    _DeviceMenuRoute(
      anchor: rect,
      items: items,
      current: current,
      keyPrefix: keyPrefix,
      alignEnd: alignEnd,
      title: title,
      footer: footer,
      infoLabel: infoLabel,
      width: width,
      reduce: MediaQuery.disableAnimationsOf(anchor),
      barrierLabel: MaterialLocalizations.of(anchor).modalBarrierDismissLabel,
    ),
  );
}

class _DeviceMenuRoute extends PopupRoute<String> {
  _DeviceMenuRoute({
    required this.anchor,
    required this.items,
    required this.current,
    required this.keyPrefix,
    required this.alignEnd,
    required this.reduce,
    required this.barrierLabel,
    this.title,
    this.footer,
    this.infoLabel,
    this.width = 248,
  });
  final Rect anchor;
  final List<DeviceMenuItem> items;
  final String current, keyPrefix;
  final bool alignEnd, reduce;
  final String? title, footer, infoLabel;
  final double width;

  @override
  final String barrierLabel;

  @override
  Color? get barrierColor => null;

  @override
  bool get barrierDismissible => true;

  @override
  Duration get transitionDuration =>
      reduce ? Duration.zero : const Duration(milliseconds: 180);

  @override
  Duration get reverseTransitionDuration =>
      reduce ? Duration.zero : const Duration(milliseconds: 120);

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) {
    final size = MediaQuery.sizeOf(context);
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
    return Stack(
      children: [
        Positioned(
          top: up ? null : anchor.bottom + 6,
          bottom: up ? size.height - anchor.top + 6 : null,
          left: left,
          width: width,
          // Driven, not wrapped: a CurvedAnimation made in build would stay
          // subscribed to the route's animation after every rebuild.
          child: FadeTransition(
            opacity: animation.drive(CurveTween(curve: Curves.easeOut)),
            child: ScaleTransition(
              alignment: switch ((up, alignEnd)) {
                (false, false) => Alignment.topLeft,
                (false, true) => Alignment.topRight,
                (true, false) => Alignment.bottomLeft,
                (true, true) => Alignment.bottomRight,
              },
              scale: animation.drive(
                Tween(
                  begin: .92,
                  end: 1.0,
                ).chain(CurveTween(curve: NovaMotion.enter)),
              ),
              child: _DeviceMenuPanel(
                items: items,
                current: current,
                keyPrefix: keyPrefix,
                maxHeight: maxHeight,
                title: title,
                footer: footer,
                infoLabel: infoLabel,
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _DeviceMenuPanel extends StatefulWidget {
  const _DeviceMenuPanel({
    required this.items,
    required this.current,
    required this.keyPrefix,
    required this.maxHeight,
    this.title,
    this.footer,
    this.infoLabel,
  });
  final List<DeviceMenuItem> items;
  final String current, keyPrefix;
  final double maxHeight;
  final String? title, footer, infoLabel;

  @override
  State<_DeviceMenuPanel> createState() => _DeviceMenuPanelState();
}

class _DeviceMenuPanelState extends State<_DeviceMenuPanel> {
  /// Whether the details show: always without an ⓘ, else once it is on.
  late bool _explained = widget.infoLabel == null;

  List<DeviceMenuItem> get items => widget.items;
  String get current => widget.current;
  String get keyPrefix => widget.keyPrefix;
  double get maxHeight => widget.maxHeight;
  String? get title => widget.title;
  String? get footer => _explained ? widget.footer : null;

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
          constraints: BoxConstraints(maxHeight: maxHeight),
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(6),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (title case final title?)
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
                for (final item in items) ...[
                  _row(context, item),
                  if (item.divider)
                    Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 4,
                      ),
                      child: Divider(
                        height: .6,
                        thickness: .6,
                        color: Nova.separator,
                      ),
                    ),
                ],
                if (footer case final footer?) ...[
                  Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 4,
                    ),
                    child: Divider(
                      height: .6,
                      thickness: .6,
                      color: Nova.separator,
                    ),
                  ),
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

  Widget _row(BuildContext context, DeviceMenuItem item) {
    final chosen = item.value == current;
    final online = item.online;
    return Semantics(
      selected: chosen,
      button: true,
      child: InkWell(
        key: ValueKey('$keyPrefix:${item.value}'),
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
              Icon(item.icon, size: 18, color: item.color ?? Nova.text),
              const SizedBox(width: 10),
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
                              color: Nova.text,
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
