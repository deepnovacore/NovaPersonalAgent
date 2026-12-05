import 'motion.dart';
import 'dart:math' as math;

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import 'components.dart';
import 'pet_avatar.dart';
import 'glass.dart';
import 'theme.dart';

/// One row of [NovaDrawer]. A null [onTap] shows the row disabled, with
/// [subtitle] saying why when it is given.
class NovaDrawerItem {
  const NovaDrawerItem({
    required this.id,
    required this.icon,
    required this.label,
    required this.onTap,
    this.subtitle,
    this.destructive = false,
    this.chevron = false,
    this.children = const [],
    this.hue,
    this.primary = false,
  });

  /// The row's [NovaHue], shown as a tinted icon well. Null keeps a bare
  /// ink icon.
  final Color? hue;

  /// The drawer's one action in Nova blue, on the accent wash.
  final bool primary;
  final String id;
  final IconData icon;
  final String label;
  final String? subtitle;
  final VoidCallback? onTap;
  final bool destructive;

  /// The row opens a page of its own rather than doing one thing.
  final bool chevron;

  /// Second-level rows. When given the row expands them in place instead of
  /// acting, and [onTap] is ignored.
  final List<NovaDrawerItem> children;
}

/// A recent task in the drawer.
typedef NovaDrawerRecent = ({String id, String title});

/// How the Space in the drawer runs: [label] is read aloud and shown on a
/// long press; [active] tints the icon (a connected computer that is online).
class NovaDrawerMode {
  const NovaDrawerMode(this.icon, this.label, {this.active = false});
  final IconData icon;
  final String label;
  final bool active;
}

/// Width of the drawer on a screen [width] wide.
double novaDrawerWidth(double width) => math.min(320, width * .84);

/// The left drawer of both shells: Nova and where this Space is, time with
/// Nova first (a call, the diary, what Nova knows of you), what Nova can do
/// a step below, recent chats, and Settings at the foot.
/// Every tap closes the drawer first, then acts.
class NovaDrawer extends StatelessWidget {
  const NovaDrawer({
    super.key,
    required this.avatar,
    required this.title,
    required this.items,
    required this.onSettings,
    this.subtitle,
    this.mode,
    this.headerActions = const [],
    this.recent = const [],
    this.onRecent,
    this.trailingItems = const [],
    this.language = 'zh',
    this.onDevice = false,
  });

  /// The chat runs on this phone's own model: the mint dot and 「本地模型」
  /// after [subtitle], as on Settings' identity card.
  final bool onDevice;
  final PetAvatarStore avatar;
  final String title;
  final String? subtitle;

  /// How this Space runs, as an icon before [subtitle].
  final NovaDrawerMode? mode;

  /// Keys beside the header, such as switching Space.
  final List<NovaDrawerItem> headerActions;
  final List<NovaDrawerItem> items;
  final List<NovaDrawerRecent> recent;
  final ValueChanged<String>? onRecent;

  /// Rows under the recent tasks, such as clearing the conversation.
  final List<NovaDrawerItem> trailingItems;
  final VoidCallback onSettings;
  final String language;

  String _t(String zh, String en) => language == 'zh' ? zh : en;

  /// Closes the drawer, then runs [action] once the route has settled.
  static void _closeThen(BuildContext context, VoidCallback action) {
    Navigator.of(context).pop();
    action();
  }

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final glass = novaGlassAvailable;
    final body = SafeArea(
      right: false,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 12, 8),
            child: _header(context),
          ),
          Expanded(
            child: ListView(
              padding: const EdgeInsets.fromLTRB(12, 4, 12, 12),
              children: [
                DecoratedBox(
                  key: const ValueKey('drawer.card'),
                  decoration: novaSurface(
                    context,
                    level: NovaLevel.resting,
                    radius: BorderRadius.circular(16),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.all(4),
                    child: _group(context, items),
                  ),
                ),
                if (recent.isNotEmpty) ...[
                  Padding(
                    padding: const EdgeInsets.fromLTRB(12, 18, 12, 6),
                    child: Text(
                      _t('最近聊过', 'Recently'),
                      style: TextStyle(
                        color: Nova.secondary,
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  for (final task in recent)
                    _Row(
                      key: ValueKey('drawer.recent.${task.id}'),
                      label: task.title,
                      onTap: onRecent == null
                          ? null
                          : () => _closeThen(context, () => onRecent!(task.id)),
                    ),
                ],
                if (trailingItems.isNotEmpty) ...[
                  const SizedBox(height: 14),
                  _group(context, trailingItems),
                ],
              ],
            ),
          ),
        ],
      ),
    );
    return Drawer(
      key: const ValueKey('nova.drawer'),
      width: novaDrawerWidth(media.size.width),
      // iOS 26: a floating glass panel inset from the screen's edges, as
      // the system's own sidebars are. Elsewhere the opaque sheet on the
      // home's cool-to-warm ground, so the white card reads as raised.
      backgroundColor: glass ? Colors.transparent : Nova.sheet,
      elevation: glass ? 0 : null,
      shadowColor: glass ? Colors.transparent : null,
      shape: glass
          ? const RoundedRectangleBorder()
          : const RoundedRectangleBorder(
              borderRadius: BorderRadius.horizontal(right: Radius.circular(24)),
            ),
      clipBehavior: glass ? Clip.none : Clip.antiAlias,
      child: glass
          ? Padding(
              padding: EdgeInsets.fromLTRB(
                8,
                media.padding.top > 0 ? media.padding.top - 6 : 8,
                0,
                media.padding.bottom > 0 ? media.padding.bottom - 6 : 8,
              ),
              child: NovaGlass(
                fallback: const BoxDecoration(),
                radius: 32,
                child: MediaQuery.removePadding(
                  context: context,
                  removeTop: true,
                  removeBottom: true,
                  child: Padding(
                    padding: const EdgeInsets.only(top: 6, bottom: 6),
                    child: body,
                  ),
                ),
              ),
            )
          : DecoratedBox(
              decoration: media.highContrast
                  ? BoxDecoration(color: Nova.sheet)
                  : novaBackground,
              child: body,
            ),
    );
  }

  Widget _header(BuildContext context) => Row(
    children: [
      // A white ring and a faint iris edge: the companion is the first
      // thing the eye lands on.
      DecoratedBox(
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: Nova.dark ? Nova.cell : Nova.page,
          border: Border.all(color: Nova.voice.withValues(alpha: .35)),
        ),
        child: Padding(
          padding: const EdgeInsets.all(3),
          child: PetAvatar(
            store: avatar,
            size: 52,
            borderRadius: BorderRadius.circular(26),
          ),
        ),
      ),
      const SizedBox(width: 12),
      Expanded(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: Nova.text,
                fontSize: 17,
                fontWeight: FontWeight.w600,
              ),
            ),
            if (subtitle case final line?)
              Row(
                children: [
                  if (mode case final m?) ...[
                    Tooltip(
                      message: m.label,
                      excludeFromSemantics: true,
                      child: Icon(
                        m.icon,
                        key: const ValueKey('drawer.mode'),
                        size: 14,
                        semanticLabel: m.label,
                        color: m.active ? Nova.accent : Nova.secondary,
                      ),
                    ),
                    const SizedBox(width: 4),
                  ],
                  if (onDevice) ...[
                    Container(
                      key: const ValueKey('drawer.onDevice'),
                      width: 6,
                      height: 6,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: Nova.mint,
                      ),
                    ),
                    const SizedBox(width: 5),
                  ],
                  Expanded(
                    child: Text(
                      onDevice
                          ? '$line · ${_t('本地模型', 'On-device model')}'
                          : line,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: Nova.secondary, fontSize: 13),
                    ),
                  ),
                ],
              ),
          ],
        ),
      ),
      for (final action in headerActions)
        IconButton(
          key: ValueKey('drawer.${action.id}'),
          tooltip: action.label,
          icon: Icon(action.icon, size: 20),
          onPressed: action.onTap == null
              ? null
              : () => _closeThen(context, action.onTap!),
        ),
      IconButton(
        key: const ValueKey('drawer.settings'),
        tooltip: _t('设置', 'Settings'),
        icon: const Icon(LucideIcons.settings, size: 20),
        onPressed: () => _closeThen(context, onSettings),
      ),
    ],
  );

  Widget _group(BuildContext context, List<NovaDrawerItem> rows) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      for (final item in rows)
        if (item.children.isNotEmpty)
          _ExpandableRow(
            // Keys the row itself, not the column with its children.
            rowKey: ValueKey('drawer.${item.id}'),
            item: item,
            childRows: [
              for (final child in item.children)
                _Row(
                  key: ValueKey('drawer.${child.id}'),
                  label: child.label,
                  subtitle: child.subtitle,
                  indent: 34,
                  onTap: child.onTap == null
                      ? null
                      : () => _closeThen(context, child.onTap!),
                ),
            ],
          )
        else
          _Row(
            key: ValueKey('drawer.${item.id}'),
            icon: item.icon,
            label: item.label,
            subtitle: item.subtitle,
            destructive: item.destructive,
            chevron: item.chevron,
            hue: item.hue,
            primary: item.primary,
            onTap: item.onTap == null
                ? null
                : () => _closeThen(context, item.onTap!),
          ),
    ],
  );
}

/// A row that unfolds its [childRows] beneath it. Stays open the drawer; the
/// state lives only as long as the drawer does, so it opens collapsed.
class _ExpandableRow extends StatefulWidget {
  const _ExpandableRow({
    required this.rowKey,
    required this.item,
    required this.childRows,
  });
  final Key rowKey;
  final NovaDrawerItem item;
  final List<Widget> childRows;

  @override
  State<_ExpandableRow> createState() => _ExpandableRowState();
}

class _ExpandableRowState extends State<_ExpandableRow> {
  bool _open = false;

  @override
  Widget build(BuildContext context) {
    final still = MediaQuery.of(context).disableAnimations;
    final duration = still ? Duration.zero : NovaMotion.quick;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          expanded: _open,
          child: _Row(
            key: widget.rowKey,
            icon: widget.item.icon,
            label: widget.item.label,
            subtitle: widget.item.subtitle,
            hue: widget.item.hue,
            trailing: AnimatedRotation(
              turns: _open ? .25 : 0,
              duration: duration,
              child: const CupertinoListTileChevron(),
            ),
            onTap: () => setState(() => _open = !_open),
          ),
        ),
        AnimatedSize(
          duration: duration,
          curve: NovaMotion.enter,
          alignment: Alignment.topCenter,
          child: AnimatedOpacity(
            opacity: _open ? 1 : 0,
            duration: duration,
            child: _open
                ? Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: widget.childRows,
                  )
                : const SizedBox(width: double.infinity),
          ),
        ),
      ],
    );
  }
}

class _Row extends StatelessWidget {
  const _Row({
    super.key,
    required this.label,
    required this.onTap,
    this.icon,
    this.subtitle,
    this.chevron = false,
    this.destructive = false,
    this.trailing,
    this.indent = 0,
    this.hue,
    this.primary = false,
  });
  final double indent;
  final Color? hue;
  final bool primary;
  final Widget? trailing;
  final IconData? icon;
  final String label;
  final String? subtitle;
  final VoidCallback? onTap;
  final bool chevron, destructive;

  @override
  Widget build(BuildContext context) {
    final enabled = onTap != null;
    final lead = primary && enabled;
    final color = !enabled
        ? Nova.tertiary
        : destructive
        ? Nova.red
        : lead
        ? Nova.accentInk
        : Nova.text;
    return Material(
      color: lead ? Nova.wash : Colors.transparent,
      borderRadius: BorderRadius.circular(14),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 48),
          child: Padding(
            padding: EdgeInsets.fromLTRB(12 + indent, 8, 12, 8),
            child: Row(
              children: [
                if (icon case final glyph?)
                  if (hue case final tint?) ...[
                    NovaIconTile(glyph, color: enabled ? tint : Nova.tertiary),
                    const SizedBox(width: 12),
                  ] else ...[
                    Icon(glyph, size: 20, color: lead ? Nova.accent : color),
                    const SizedBox(width: 14),
                  ],
                Expanded(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: icon == null && enabled ? Nova.secondary : color,
                      fontSize: icon == null ? 15 : 16,
                      fontWeight: lead ? FontWeight.w600 : null,
                    ),
                  ),
                ),
                if (subtitle case final text?) ...[
                  const SizedBox(width: 8),
                  // Not Flexible: that would split the row with the label
                  // and leave the status mid-row.
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 120),
                    child: Text(
                      text,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.end,
                      style: TextStyle(color: Nova.tertiary, fontSize: 13),
                    ),
                  ),
                ],
                if (trailing case final widget?)
                  widget
                else if (chevron)
                  const CupertinoListTileChevron(),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
