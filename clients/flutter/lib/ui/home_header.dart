import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import 'pet_avatar.dart';
import 'theme.dart';

/// Height of [NovaHomeHeader] below the status bar.
const novaHomeHeaderHeight = 92.0;

/// Height of [NovaPageBar] below the status bar.
const novaPageBarHeight = 52.0;

/// The Nova chat's header: the drawer on the left, the pet and its name in
/// the middle, and a call to Nova on the right.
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
    this.subtitle,
    this.calling = false,
    this.callVisible = true,
    this.callAvailable = true,
    this.callUnavailableReason,
    this.language = 'zh',
  });
  final PetAvatarStore avatar;
  final VoidCallback onMenu;

  /// Starts a voice call with Nova, or returns to the one that is running.
  final VoidCallback onCall;
  final String name;

  /// A second line in the name pill, such as where this Space runs.
  final String? subtitle;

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
  Size get preferredSize => const Size.fromHeight(novaHomeHeaderHeight);

  @override
  Widget build(BuildContext context) => Material(
    color: Nova.page,
    child: SafeArea(
      bottom: false,
      child: MediaQuery.withClampedTextScaling(
        maxScaleFactor: 1.3,
        child: SizedBox(
          height: novaHomeHeaderHeight,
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
                          ? _t('和 Nova 通话', 'Call Nova')
                          : callUnavailableReason ??
                                _t('暂时不能通话', 'Calls are unavailable'),
                      color: Nova.voice,
                      filled: calling,
                      onPressed: calling || callAvailable ? onCall : null,
                    ),
                  ),
                Align(
                  alignment: Alignment.topCenter,
                  child: _Presence(
                    avatar: avatar,
                    name: name,
                    subtitle: subtitle,
                    calling: calling,
                    language: language,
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
class _Presence extends StatelessWidget {
  const _Presence({
    required this.avatar,
    required this.name,
    required this.subtitle,
    required this.calling,
    required this.language,
  });
  final PetAvatarStore avatar;
  final String name;
  final String? subtitle;
  final bool calling;
  final String language;

  static const _size = 54.0;

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    label: language == 'zh' ? '$name · 星核兽头像' : '$name · Star Beast avatar',
    child: GestureDetector(
      key: const ValueKey('home.avatar'),
      behavior: HitTestBehavior.opaque,
      onTap: () => showPetAvatarSettings(context, avatar, language: language),
      child: ExcludeSemantics(
        child: ConstrainedBox(
          // Clear of the two 44 pt keys either side.
          constraints: BoxConstraints(
            maxWidth: MediaQuery.sizeOf(context).width - 2 * (16 + 44 + 10),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              AnimatedContainer(
                duration: MediaQuery.disableAnimationsOf(context)
                    ? Duration.zero
                    : const Duration(milliseconds: 220),
                width: _size,
                height: _size,
                padding: const EdgeInsets.all(2),
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  border: Border.all(
                    width: 2,
                    color: calling ? Nova.voice : Colors.transparent,
                  ),
                ),
                child: PetAvatar(
                  key: const ValueKey('home-pet'),
                  store: avatar,
                  size: _size - 8,
                  borderRadius: BorderRadius.circular(_size),
                ),
              ),
              Transform.translate(
                offset: const Offset(0, -7),
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: Nova.cell,
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(color: Nova.page, width: 2),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 11,
                      vertical: 2,
                    ),
                    child: Text.rich(
                      TextSpan(
                        children: [
                          TextSpan(
                            text: name,
                            style: TextStyle(
                              color: Nova.text,
                              fontSize: 14,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          if (subtitle case final line?)
                            TextSpan(
                              text: '  ·  $line',
                              style: TextStyle(
                                color: Nova.secondary,
                                fontSize: 12,
                              ),
                            ),
                        ],
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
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
  );
}

/// The slim bar of every other root page: only the drawer key, since the
/// bottom bar already names the page. [trailing] holds a page's own actions.
class NovaPageBar extends StatelessWidget implements PreferredSizeWidget {
  const NovaPageBar({
    super.key,
    this.onMenu,
    this.leading,
    this.trailing = const [],
    this.language = 'zh',
  });
  final VoidCallback? onMenu;

  /// Replaces the drawer key, e.g. with a way back.
  final Widget? leading;
  final List<Widget> trailing;
  final String language;

  @override
  Size get preferredSize => const Size.fromHeight(novaPageBarHeight);

  @override
  Widget build(BuildContext context) => Material(
    color: Nova.page,
    child: SafeArea(
      bottom: false,
      child: SizedBox(
        height: novaPageBarHeight,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 10, 4),
          child: Row(
            children: [
              leading ??
                  (onMenu == null
                      ? const SizedBox.shrink()
                      : HeaderKey(
                          key: const ValueKey('home.menu'),
                          icon: LucideIcons.menu,
                          tooltip: language == 'zh' ? '菜单' : 'Menu',
                          onPressed: onMenu,
                        )),
              const Spacer(),
              ...trailing,
            ],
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
  });
  final IconData icon;
  final String tooltip;
  final VoidCallback? onPressed;
  final Color? color;
  final bool filled;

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
    );
  }
}
