import 'motion.dart';
import 'package:flutter/cupertino.dart' show CupertinoSlidingSegmentedControl;
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../persona/persona.dart';
import 'pet_avatar.dart';
import 'glass.dart';
import 'theme.dart';
import 'nova_notice.dart';

/// Height of [NovaHomeHeader] below the status bar.
const novaHomeHeaderHeight = 120.0;

/// Its height in a short window, such as a phone held sideways.
const novaHomeHeaderCompactHeight = 96.0;

/// Whether a window of [size] gets the compact header.
bool novaHomeHeaderCompact(Size size) => size.height < 560;

/// Height of the floating [NovaHomeHeader] once the chat has scrolled: the
/// keys and a small pill with the pet and its name.
const novaHomeHeaderCollapsedHeight = 56.0;

/// Height of [NovaPageBar] below the status bar.
const novaPageBarHeight = 52.0;

/// The Nova chat's header: the drawer on the left, the pet and its name in
/// the middle, and a call to Nova on the right. Where this Space runs is
/// said in the drawer, not here.
///
/// With [collapsed] it floats over the chat: no background of its own (the
/// chat fades its messages out underneath; iOS keeps stale samples behind a
/// BackdropFilter, so nothing is blurred), and once the chat has scrolled
/// the pet folds into a small pill beside the keys. Without it, it is an
/// opaque bar.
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
    this.collapsed,
    this.onDevice,
  });
  final PetAvatarStore avatar;

  /// True while the chat runs on this phone's own model: a small mint dot
  /// beside the name says so, quietly.
  final ValueListenable<bool>? onDevice;

  /// Floats over the chat; true while its messages have scrolled up.
  final ValueListenable<bool>? collapsed;
  final VoidCallback onMenu;

  /// A smaller pet for short windows (see [novaHomeHeaderCompact]).
  final bool compact;

  /// Starts a voice call with Nova, or returns to the one that is running.
  final VoidCallback onCall;
  final String name;

  /// The standalone persona; its name replaces [name].
  final PersonaStore? persona;

  /// Opens 「定制你的伙伴」, the same page as the card in 我的.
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

  /// The persona's name as this language calls it (Nova reads 诺诺 in Chinese).
  String _shown(PersonaStore? persona, String name) =>
      assistantNameIn(persona?.persona.name ?? name, language);

  @override
  Size get preferredSize => Size.fromHeight(
    compact ? novaHomeHeaderCompactHeight : novaHomeHeaderHeight,
  );

  @override
  Widget build(BuildContext context) {
    final collapsed = this.collapsed;
    if (collapsed == null) {
      return Material(color: Nova.page, child: _bar(context, folded: false));
    }
    // No Material here: an ink layer would take the taps meant for the
    // messages scrolling underneath.
    return ValueListenableBuilder<bool>(
      valueListenable: collapsed,
      builder: (context, folded, _) => _bar(context, folded: folded),
    );
  }

  Widget _bar(BuildContext context, {required bool folded}) => SafeArea(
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
                    icon: calling ? LucideIcons.audioLines : LucideIcons.phone,
                    tooltip: calling
                        ? _t('回到通话', 'Back to the call')
                        : callAvailable
                        ? _t(
                            named('给 Nova 打电话', _shown(persona, name)),
                            'Call ${_shown(persona, name)}',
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
                  listenable: Listenable.merge([persona ?? avatar, onDevice]),
                  builder: (context, _) => AnimatedSwitcher(
                    duration: MediaQuery.disableAnimationsOf(context)
                        ? Duration.zero
                        : NovaMotion.quick,
                    layoutBuilder: (current, previous) => Stack(
                      alignment: Alignment.topCenter,
                      children: [...previous, ?current],
                    ),
                    child: folded
                        ? _Pill(
                            key: const ValueKey('home.pill'),
                            avatar: avatar,
                            name: _shown(persona, name),
                            onTap: onAvatar,
                            calling: calling,
                            language: language,
                            onDevice: onDevice?.value == true,
                          )
                        : _Presence(
                            avatar: avatar,
                            name: _shown(persona, name),
                            onTap: onAvatar,
                            calling: calling,
                            language: language,
                            size: compact ? 54 : 78,
                            onDevice: onDevice?.value == true,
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

String _presenceLabel(String name, String language, bool onDevice) {
  final zh = language == 'zh';
  final base = zh ? '定制你的伙伴' : 'Make $name yours';
  if (!onDevice) return base;
  return zh ? '$base，正在用这台手机上的模型' : '$base, using this phone’s own model';
}

/// One line saying the conversation runs on this phone.
void showOnDeviceNote(BuildContext context, String language) {
  NovaFloatingNotice.show(
    context,
    title: language == 'zh' ? '正在用这台手机上的模型' : 'Using this phone’s own model',
    duration: const Duration(seconds: 2),
  );
}

/// Marks a conversation or call running on this phone's own models: a mint
/// dot and the word 本地, so it is noticed. A tap switches the model when the
/// shell has said how ([openModels]); otherwise it explains.
class OnDeviceDot extends StatelessWidget {
  const OnDeviceDot({super.key, required this.language});
  final String language;

  /// Opens the chat model settings; set once by the app shell.
  static VoidCallback? openModels;

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    label: language == 'zh' ? '正在用本地模型，点按切换' : 'On-device model. Tap to switch',
    child: GestureDetector(
      key: const ValueKey('home.onDevice'),
      behavior: HitTestBehavior.opaque,
      onTap: () {
        final open = openModels;
        open == null ? showOnDeviceNote(context, language) : open();
      },
      // A larger target than the pill itself.
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 8),
        // A fixed-height pill with the label's leading split evenly, so the
        // CJK fallback font's taller metrics can't push 本地 below the dot
        // or past the pill's edge.
        child: Container(
          height: 18,
          padding: const EdgeInsets.fromLTRB(6, 0, 7, 0),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: Nova.inset,
            borderRadius: BorderRadius.circular(99),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Container(
                width: 6,
                height: 6,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: Nova.mint,
                ),
              ),
              const SizedBox(width: 4),
              Text(
                language == 'zh' ? '本地' : 'On-device',
                // The pill is a fixed height, so the label stays at its
                // design size rather than growing out of it.
                textScaler: TextScaler.noScaling,
                textHeightBehavior: const TextHeightBehavior(
                  leadingDistribution: TextLeadingDistribution.even,
                ),
                strutStyle: const StrutStyle(
                  fontSize: 11,
                  height: 1.2,
                  forceStrutHeight: true,
                  leadingDistribution: TextLeadingDistribution.even,
                ),
                style: TextStyle(
                  color: Nova.secondary,
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                  height: 1.2,
                  leadingDistribution: TextLeadingDistribution.even,
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

/// The folded presence: the pet and its name in a pill the height of the
/// keys either side.
class _Pill extends StatelessWidget {
  const _Pill({
    super.key,
    required this.avatar,
    required this.name,
    required this.calling,
    required this.language,
    this.onTap,
    this.onDevice = false,
  });
  final PetAvatarStore avatar;
  final String name;
  final VoidCallback? onTap;
  final bool calling;
  final String language;
  final bool onDevice;

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    label: _presenceLabel(name, language, onDevice),
    child: ConstrainedBox(
      constraints: BoxConstraints(
        maxWidth: MediaQuery.sizeOf(context).width - 2 * (16 + 44 + 10),
      ),
      child: Material(
        color: Nova.cell,
        shape: StadiumBorder(
          side: BorderSide(
            color: calling ? Nova.voice : Nova.separator,
            width: calling ? 1.5 : .6,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          onLongPress: onDevice
              ? () => showOnDeviceNote(context, language)
              : null,
          child: ExcludeSemantics(
            child: SizedBox(
              height: 44,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(4, 4, 14, 4),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    PetAvatar(
                      key: const ValueKey('home-pet'),
                      store: avatar,
                      size: 36,
                      borderRadius: BorderRadius.circular(36),
                    ),
                    const SizedBox(width: 8),
                    Flexible(
                      child: Text(
                        name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: Nova.text,
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    if (onDevice) ...[
                      const SizedBox(width: 6),
                      OnDeviceDot(language: language),
                    ],
                  ],
                ),
              ),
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
    this.onDevice = false,
  });
  final PetAvatarStore avatar;
  final String name;
  final VoidCallback? onTap;
  final bool calling;
  final String language;
  final double size;
  final bool onDevice;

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
    label: _presenceLabel(name, language, widget.onDevice),
    child: GestureDetector(
      key: const ValueKey('home.avatar'),
      behavior: HitTestBehavior.opaque,
      onTap: widget.onTap,
      onLongPress: widget.onDevice
          ? () => showOnDeviceNote(context, language)
          : null,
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
                      : NovaMotion.base,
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
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Flexible(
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
                          if (widget.onDevice) ...[
                            const SizedBox(width: 5),
                            OnDeviceDot(language: language),
                          ],
                        ],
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
  });
  final VoidCallback? onMenu;

  /// Centred on the bar, e.g. a page's [NovaSegments].
  final Widget? center;

  /// Replaces the drawer key, e.g. with a way back.
  final Widget? leading;
  final List<Widget> trailing;
  final String language;

  @override
  Size get preferredSize => const Size.fromHeight(novaPageBarHeight);

  @override
  Widget build(BuildContext context) {
    return _bar(context);
  }

  // Clear, so the ground runs unbroken from the bar into the page.
  Widget _bar(BuildContext context) => Material(
    color: Colors.transparent,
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
    final glass = novaGlassAvailable;
    final key44 = InkWell(
      onTap: onPressed,
      // Glass answers a press by swelling, not with a Material ripple.
      splashFactory: glass ? NoSplash.splashFactory : null,
      highlightColor: glass ? Colors.transparent : null,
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
    );
    return Tooltip(
      message: tooltip,
      child: Semantics(
        button: true,
        enabled: enabled,
        label: tooltip,
        child: glass
            ? NovaPressScale(
                enabled: enabled,
                highlight: const CircleBorder(),
                child: NovaGlass(
                  fallback: const BoxDecoration(),
                  tint: filled ? tint : null,
                  child: Material(
                    type: MaterialType.transparency,
                    shape: const CircleBorder(),
                    clipBehavior: Clip.antiAlias,
                    child: key44,
                  ),
                ),
              )
            : Material(
                color: filled ? tint : Nova.cell,
                shape: CircleBorder(
                  side: filled
                      ? BorderSide.none
                      : BorderSide(color: Nova.separator, width: .6),
                ),
                clipBehavior: Clip.antiAlias,
                child: key44,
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
    child: _track(
      CupertinoSlidingSegmentedControl<T>(
        groupValue: selected,
        // On glass the track is the glass itself.
        backgroundColor: novaGlassAvailable ? Colors.transparent : Nova.cell,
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
    ),
  );

  /// iOS 26: the track is Liquid Glass; elsewhere the control draws its own.
  static Widget _track(Widget control) => novaGlassAvailable
      ? NovaGlass(fallback: const BoxDecoration(), radius: 9, child: control)
      : control;
}
