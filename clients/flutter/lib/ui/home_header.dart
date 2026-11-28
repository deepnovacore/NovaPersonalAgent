import 'package:flutter/cupertino.dart' show CupertinoSlidingSegmentedControl;
import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../persona/persona.dart';
import 'pet_avatar.dart';
import 'theme.dart';

/// Height of [NovaHomeHeader] below the status bar.
const novaHomeHeaderHeight = 120.0;

/// Its height in a short window, such as a phone held sideways.
const novaHomeHeaderCompactHeight = 96.0;

/// Whether a window of [size] gets the compact header.
bool novaHomeHeaderCompact(Size size) => size.height < 560;

/// Height of [NovaPageBar] below the status bar.
const novaPageBarHeight = 52.0;

/// The Nova chat's header: the drawer on the left, the pet and its name in
/// the middle, and a call to Nova on the right. Where this Space runs is
/// said in the drawer, not here.
///
/// Opaque rather than blurred: iOS keeps stale samples of the previous page
/// behind a BackdropFilter.
class NovaHomeHeader extends StatelessWidget implements PreferredSizeWidget {
  const NovaHomeHeader({
    super.key,
    required this.avatar,
    required this.onMenu,
    required this.onCall,
    this.name = 'Nova',
    this.persona,
    this.onAvatar,
    this.calling = false,
    this.callVisible = true,
    this.callAvailable = true,
    this.callUnavailableReason,
    this.language = 'zh',
    this.compact = false,
  });
  final PetAvatarStore avatar;
  final VoidCallback onMenu;

  /// A smaller pet for short windows (see [novaHomeHeaderCompact]).
  final bool compact;

  /// Starts a voice call with Nova, or returns to the one that is running.
  final VoidCallback onCall;
  final String name;

  /// The standalone persona; its name replaces [name].
  final PersonaStore? persona;

  /// Opens 「Nova 的样子」, the same page as the card in 我的.
  final VoidCallback? onAvatar;

  /// A voice call is running: the pet wears the voice ring and the call key
  /// leads back to it.
  final bool calling;

  /// False hides the call key, e.g. while the computer offers no voice.
  final bool callVisible;
  final bool callAvailable;
  final String? callUnavailableReason;
  final String language;

  String _t(String zh, String en) => language == 'zh' ? zh : en;

  @override
  Size get preferredSize => Size.fromHeight(
    compact ? novaHomeHeaderCompactHeight : novaHomeHeaderHeight,
  );

  @override
  Widget build(BuildContext context) => Material(
    color: Nova.page,
    child: SafeArea(
      bottom: false,
      child: MediaQuery.withClampedTextScaling(
        maxScaleFactor: 1.3,
        child: SizedBox(
          height: preferredSize.height,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 6, 16, 0),
            child: Stack(
              children: [
                Align(
                  alignment: Alignment.topLeft,
                  child: HeaderKey(
                    key: const ValueKey('home.menu'),
                    icon: LucideIcons.menu,
                    tooltip: _t('菜单', 'Menu'),
                    onPressed: onMenu,
                  ),
                ),
                if (callVisible || calling)
                  Align(
                    alignment: Alignment.topRight,
                    child: HeaderKey(
                      key: const ValueKey('home.call'),
                      icon: calling
                          ? LucideIcons.audioLines
                          : LucideIcons.phone,
                      tooltip: calling
                          ? _t('回到通话', 'Back to the call')
                          : callAvailable
                          ? _t(
                              '给 ${persona?.persona.name ?? name} 打电话',
                              'Call ${persona?.persona.name ?? name}',
                            )
                          : callUnavailableReason ??
                                _t('暂时不能通话', 'Calls are unavailable'),
                      color: Nova.voice,
                      // The handset faces the other way; audio lines stay.
                      mirror: !calling,
                      filled: calling,
                      onPressed: calling || callAvailable ? onCall : null,
                    ),
                  ),
                Align(
                  alignment: Alignment.topCenter,
                  child: ListenableBuilder(
                    listenable: persona ?? avatar,
                    builder: (context, _) => _Presence(
                      avatar: avatar,
                      name: persona?.persona.name ?? name,
                      onTap: onAvatar,
                      calling: calling,
                      language: language,
                      size: compact ? 54 : 78,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  );
}

/// The pet with its name pill tucked under its chin.
class _Presence extends StatefulWidget {
  const _Presence({
    required this.avatar,
    required this.name,
    required this.calling,
    required this.language,
    required this.size,
    this.onTap,
  });
  final PetAvatarStore avatar;
  final String name;
  final VoidCallback? onTap;
  final bool calling;
  final String language;
  final double size;

  @override
  State<_Presence> createState() => _PresenceState();
}

class _PresenceState extends State<_Presence> {
  PetAvatarStore get avatar => widget.avatar;
  String get name => widget.name;
  bool get calling => widget.calling;
  String get language => widget.language;
  double get size => widget.size;

  // The default portrait loops by itself; reduced motion holds it still.
  Widget _pet(BuildContext context) => PetAvatar(
    key: const ValueKey('home-pet'),
    store: avatar,
    size: size,
    borderRadius: BorderRadius.circular(size),
  );

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    label: language == 'zh' ? '$name 的样子' : 'How $name shows up',
    child: GestureDetector(
      key: const ValueKey('home.avatar'),
      behavior: HitTestBehavior.opaque,
      onTap: widget.onTap,
      child: ExcludeSemantics(
        child: ConstrainedBox(
          // Clear of the two 44 pt keys either side.
          constraints: BoxConstraints(
            maxWidth: MediaQuery.sizeOf(context).width - 2 * (16 + 44 + 10),
          ),
          // Shrinks rather than overflows the header at the largest text.
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                AnimatedContainer(
                  duration: MediaQuery.disableAnimationsOf(context)
                      ? Duration.zero
                      : const Duration(milliseconds: 220),
                  // The ring sits around the pet, not inside its size.
                  width: size + 10,
                  height: size + 10,
                  padding: const EdgeInsets.all(3),
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    border: Border.all(
                      width: 2,
                      color: calling ? Nova.voice : Colors.transparent,
                    ),
                  ),
                  child: _pet(context),
                ),
                Transform.translate(
                  offset: const Offset(0, -10),
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: Nova.cell,
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(color: Nova.page, width: 2),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 3,
                      ),
                      child: Text(
                        name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: Nova.text,
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                        ),
                        textAlign: TextAlign.center,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  );
}

/// The slim bar of every other root page: only the drawer key, since the
/// bottom bar already names the page. [trailing] holds a page's own actions
/// and [center] its sections, so a page needs no second header row.
class NovaPageBar extends StatelessWidget implements PreferredSizeWidget {
  const NovaPageBar({
    super.key,
    this.onMenu,
    this.leading,
    this.center,
    this.trailing = const [],
    this.language = 'zh',
    this.wash = false,
  });
  final VoidCallback? onMenu;

  /// Centred on the bar, e.g. a page's [NovaSegments].
  final Widget? center;

  /// Paints the timeline's wash behind the bar so it continues into the page.
  final bool wash;

  /// Replaces the drawer key, e.g. with a way back.
  final Widget? leading;
  final List<Widget> trailing;
  final String language;

  @override
  Size get preferredSize => const Size.fromHeight(novaPageBarHeight);

  @override
  Widget build(BuildContext context) {
    final bar = _bar(context);
    return wash ? NovaTimelineWash(child: bar) : bar;
  }

  Widget _bar(BuildContext context) => Material(
    color: wash ? Colors.transparent : Nova.page,
    child: SafeArea(
      bottom: false,
      child: SizedBox(
        height: novaPageBarHeight,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 10, 4),
          child: NavigationToolbar(
            middleSpacing: 8,
            leading:
                leading ??
                (onMenu == null
                    ? null
                    : HeaderKey(
                        key: const ValueKey('home.menu'),
                        icon: LucideIcons.menu,
                        tooltip: language == 'zh' ? '菜单' : 'Menu',
                        onPressed: onMenu,
                      )),
            middle: center,
            trailing: trailing.isEmpty
                ? null
                : Row(mainAxisSize: MainAxisSize.min, children: trailing),
          ),
        ),
      ),
    ),
  );
}

/// A 44 pt round key of the header.
class HeaderKey extends StatelessWidget {
  const HeaderKey({
    super.key,
    required this.icon,
    required this.tooltip,
    required this.onPressed,
    this.color,
    this.filled = false,
    this.mirror = false,
  });
  final IconData icon;
  final String tooltip;
  final VoidCallback? onPressed;
  final Color? color;
  final bool filled;

  /// Flips the glyph horizontally.
  final bool mirror;

  @override
  Widget build(BuildContext context) {
    final tint = color ?? Nova.text;
    final enabled = onPressed != null;
    return Tooltip(
      message: tooltip,
      child: Semantics(
        button: true,
        enabled: enabled,
        label: tooltip,
        child: Material(
          color: filled ? tint : Nova.cell,
          shape: CircleBorder(
            side: filled
                ? BorderSide.none
                : BorderSide(color: Nova.separator, width: .6),
          ),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onPressed,
            child: SizedBox.square(
              dimension: 44,
              child: ExcludeSemantics(
                child: Transform.flip(
                  flipX: mirror,
                  child: Icon(
                    icon,
                    size: 21,
                    color: filled
                        ? Nova.onAccent
                        : enabled
                        ? tint
                        : Nova.tertiary,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// A page's sections as one segmented control, the same on every page that
/// has them (Tasks, Goals). Each segment gets the key `[keyPrefix].[name]`.
class NovaSegments<T extends Enum> extends StatelessWidget {
  const NovaSegments({
    super.key,
    required this.values,
    required this.selected,
    required this.label,
    required this.onSelect,
    this.keyPrefix,
  });
  final List<T> values;
  final T selected;
  final String Function(T value) label;
  final ValueChanged<T> onSelect;
  final String? keyPrefix;

  @override
  Widget build(BuildContext context) => ConstrainedBox(
    constraints: const BoxConstraints(maxWidth: 240),
    child: CupertinoSlidingSegmentedControl<T>(
      groupValue: selected,
      backgroundColor: Nova.cell,
      // Dark sheetCell equals cell, which would hide the selection.
      thumbColor: Nova.dark ? Nova.separator : Nova.sheetCell,
      padding: const EdgeInsets.all(3),
      children: {
        for (final value in values)
          value: Padding(
            key: keyPrefix == null
                ? null
                : ValueKey('$keyPrefix.${value.name}'),
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
            child: Text(
              label(value),
              maxLines: 1,
              overflow: TextOverflow.fade,
              softWrap: false,
              style: TextStyle(
                color: Nova.text,
                fontSize: 13,
                fontWeight: value == selected
                    ? FontWeight.w600
                    : FontWeight.normal,
              ),
            ),
          ),
      },
      onValueChanged: (value) {
        if (value == null || value == selected) return;
        FocusManager.instance.primaryFocus?.unfocus();
        onSelect(value);
      },
    ),
  );
}
