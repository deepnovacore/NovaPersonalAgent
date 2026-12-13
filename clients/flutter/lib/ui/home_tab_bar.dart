import 'motion.dart';
import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../persona/persona.dart' show activeAssistantName, assistantNameIn;
import '../persona/user_name.dart' show activeUserName, tabUserName;
import '../services/preferences.dart';
import 'appearance.dart' show NovaAppearance;
import 'glass.dart';
import 'nova_notice.dart';
import 'home_tab_icons.dart';
import 'pet_avatar.dart';
import 'theme.dart';

/// The five destinations of both shells, in bar order.
enum HomeTab { timeline, tasks, chat, goals, me }

extension HomeTabLabel on HomeTab {
  String label(String language) => switch (this) {
    HomeTab.timeline => language == 'zh' ? '朝暮' : 'Days',
    HomeTab.tasks => language == 'zh' ? '任务' : 'Tasks',
    HomeTab.chat => assistantNameIn(activeAssistantName, language),
    HomeTab.goals => language == 'zh' ? '目标' : 'Goals',
    // The user's own name when it is short enough; 我的 otherwise.
    HomeTab.me =>
      tabUserName(activeUserName) ?? (language == 'zh' ? '我的' : 'Me'),
  };
}

const _capsule = 62.0, _side = 16.0;

/// The capsule without the keys' names: the glyphs alone, still a full
/// thumb's height.
const _iconsOnlyCapsule = 52.0;

/// Height of the whole bar for a bottom safe area of [safe]: the capsule sits
/// beside the home indicator rather than on top of its strip. The named
/// (taller) bar, so what clears it also clears the glyphs-only one.
double homeTabBarExtent(double safe) => _capsule + _below(safe);

/// Long-pressing NearSide's key turns the keys' names off and on. Applies at
/// once; a failed save only means the next launch shows the old choice.
Future<void> toggleHomeTabLabels({Preferences? preferences}) async {
  final shown = !NovaAppearance.tabLabels.value;
  NovaAppearance.tabLabels.value = shown;
  unawaited(HapticFeedback.lightImpact());
  try {
    await (preferences ?? Preferences(await SharedPreferences.getInstance()))
        .saveHomeTabLabels(shown);
  } catch (_) {}
}

double _below(double safe) => math.max(10, safe - 14);

/// The floating bar of both shells: five equal keys, NearSide's chat in the
/// middle. The pet lives in the chat header instead. Use it with
/// `Scaffold.extendBody`, so pages scroll beneath it and find its height in
/// their bottom padding.
/// [BottomAppBarTabs] that steps aside for the keyboard, sinking and fading
/// as it rises. The inset changes on every frame of the keyboard's slide and
/// whoever reads it is rebuilt each time, so this small widget reads it
/// instead of the page that owns the bar.
class HomeTabBarSlot extends StatelessWidget {
  const HomeTabBarSlot({
    super.key,
    required this.tab,
    required this.onTap,
    this.language = 'zh',
    this.avatar,
  });
  final HomeTab tab;
  final ValueChanged<HomeTab> onTap;
  final String language;

  /// NearSide's portrait for its key; the default bear without one.
  final PetAvatarStore? avatar;

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    // The keyboard eats the bottom safe area as it rises: the bar keeps the
    // one it had, or its height would fall (and the composer with it)
    // before the keyboard even reaches it.
    final safe = math.max(media.padding.bottom, media.viewPadding.bottom);
    final bar = MediaQuery(
      data: media.copyWith(padding: media.padding.copyWith(bottom: safe)),
      child: BottomAppBarTabs(
        tab: tab,
        onTap: onTap,
        language: language,
        avatar: avatar,
      ),
    );
    final extent = homeTabBarExtent(safe);
    final reduced = NovaMotion.of(context).reduced;
    // How far the keyboard has risen over the bar: the bar sinks and fades
    // by as much, frame by frame with the keyboard. It keeps its height,
    // so what stands on it (the composer) only ever moves up: the page's
    // bottom is the higher of the keyboard and the bar.
    final covered = (MediaQuery.viewInsetsOf(context).bottom / extent).clamp(
      0.0,
      1.0,
    );
    // One tree whether the keyboard is up or not, so the bar never
    // remounts; at rest an opacity of one and a zero offset add no layer.
    return SizedBox(
      height: extent,
      child: IgnorePointer(
        ignoring: covered > 0,
        child: ExcludeFocus(
          excluding: covered > 0,
          child: ExcludeSemantics(
            excluding: covered > 0,
            child: Opacity(
              key: const ValueKey('home-tabs.keyboard'),
              opacity: 1 - covered,
              // Under Reduce Motion it only fades.
              child: Transform.translate(
                offset: Offset(0, reduced ? 0 : extent * covered),
                // Its own layer: a page scrolling beneath does not repaint
                // the bar, and the bar's key animation does not repaint
                // the page.
                child: RepaintBoundary(child: bar),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class BottomAppBarTabs extends StatelessWidget {
  const BottomAppBarTabs({
    super.key,
    required this.tab,
    required this.onTap,
    this.language = 'zh',
    this.avatar,
  });
  final HomeTab tab;
  final ValueChanged<HomeTab> onTap;
  final String language;

  /// See [HomeTabBarSlot.avatar].
  final PetAvatarStore? avatar;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<bool>(
    valueListenable: NovaAppearance.tabLabels,
    builder: (context, shown, _) => TweenAnimationBuilder<double>(
      tween: Tween(end: shown ? 1 : 0),
      duration: MediaQuery.disableAnimationsOf(context)
          ? Duration.zero
          : NovaMotion.quick,
      curve: NovaMotion.enter,
      builder: (context, labels, _) => _bar(context, labels),
    ),
  );

  /// The bar with its keys' names shown by [labels], 0 (glyphs alone) to 1.
  Widget _bar(BuildContext context, double labels) {
    final padding = MediaQuery.paddingOf(context);
    final contrast = MediaQuery.highContrastOf(context);
    final capsule = _iconsOnlyCapsule + (_capsule - _iconsOnlyCapsule) * labels;
    final shape = BorderRadius.all(Radius.circular(capsule / 2));
    final keys = Padding(
      padding: const EdgeInsets.symmetric(horizontal: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final item in HomeTab.values)
            Expanded(child: _destination(context, item, labels)),
        ],
      ),
    );
    // iOS tab bar labels keep a fixed size; Dynamic Type applies to content.
    return MediaQuery.withNoTextScaling(
      child: SizedBox(
        height: capsule + _below(padding.bottom),
        child: Padding(
          padding: EdgeInsets.fromLTRB(
            math.max(_side, padding.left),
            0,
            math.max(_side, padding.right),
            _below(padding.bottom),
          ),
          child: Center(
            child: ConstrainedBox(
              // Landscape keeps the five keys within one thumb's reach.
              constraints: const BoxConstraints(maxWidth: 480),
              child: novaGlassAvailable
                  ? _glass(shape, contrast, keys)
                  : DecoratedBox(
                      decoration: BoxDecoration(
                        borderRadius: shape,
                        boxShadow: [
                          BoxShadow(
                            color: Colors.black.withValues(
                              alpha: Nova.dark ? .42 : .11,
                            ),
                            blurRadius: 24,
                            offset: const Offset(0, 8),
                          ),
                        ],
                      ),
                      // Opaque instead of blurred: iOS keeps stale samples of the
                      // previous tab behind a BackdropFilter.
                      child: DecoratedBox(
                        key: const ValueKey('home-capsule'),
                        decoration: BoxDecoration(
                          borderRadius: shape,
                          color: _surface,
                          border: Border.all(
                            color: Nova.separator.withValues(
                              alpha: contrast ? 1 : .7,
                            ),
                            width: contrast ? 1 : .6,
                          ),
                        ),
                        child: keys,
                      ),
                    ),
            ),
          ),
        ),
      ),
    );
  }

  /// iOS 26: native Liquid Glass under the same Flutter keys, with the
  /// selection droplet. The glass casts its own shadow.
  /// The native view counts keys from its left edge; in RTL the row runs
  /// the other way, so the droplet goes under the mirrored slot.
  Widget _glass(BorderRadius shape, bool contrast, Widget keys) => Builder(
    builder: (context) {
      final count = HomeTab.values.length;
      final rtl = Directionality.of(context) == TextDirection.rtl;
      return NovaGlass(
        key: const ValueKey('home-capsule'),
        fallback: const BoxDecoration(),
        keys: count,
        selected: rtl ? count - 1 - tab.index : tab.index,
        child: SizedBox.expand(child: keys),
      );
    },
  );

  /// Lifted a step above the page in the dark, where a shadow says little.
  /// The composer above shares it (see [novaFloating]).
  static Color get _surface => Nova.dark ? Nova.cell : Nova.page;

  /// NearSide's key is NearSide's own face: the portrait from Settings, 23 pt, in
  /// the same glyph slot as the other keys so the selection droplet holds it
  /// and its label whole. Selected, an accent ring [value] fades in round it.
  /// At this size the portrait holds still (see [petAvatarAnimatedMinSize]).
  Widget _novaFace(double value) {
    // Ring included it fills the 27 pt slot exactly, as tall as the glyphs.
    const face = 23.0, ring = 2.0;
    final avatar = this.avatar;
    final portrait = avatar == null
        ? ClipOval(
            child: Image.asset(
              petAvatarAsset,
              width: face,
              height: face,
              fit: BoxFit.cover,
              filterQuality: FilterQuality.medium,
            ),
          )
        : PetAvatar(
            store: avatar,
            size: face,
            borderRadius: BorderRadius.circular(face / 2),
          );
    return SizedBox(
      key: const ValueKey('home-chat-badge'),
      width: face + 2 * ring,
      height: 27,
      child: Center(
        child: Container(
          key: const ValueKey('home-chat-face'),
          // No padding of its own: Container already insets the child by
          // the inside border's width, so the ring hugs the face.
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            border: Border.all(
              color: Nova.accent.withValues(alpha: value),
              width: ring,
              strokeAlign: BorderSide.strokeAlignInside,
            ),
          ),
          // The key's label already names NearSide.
          child: ExcludeSemantics(child: portrait),
        ),
      ),
    );
  }

  /// The long-press toggle, saying where to turn the names back on when it
  /// hides them (board todo-actions-1213).
  Future<void> _toggleLabels(BuildContext context) async {
    await toggleHomeTabLabels();
    if (NovaAppearance.tabLabels.value || !context.mounted) return;
    final zh = language == 'zh';
    NovaFloatingNotice.show(
      context,
      title: zh
          ? '已隐藏底部文字，可在 设置 › 外观 恢复'
          : 'Tab names hidden. Turn them back on in Settings › Appearance.',
      actionLabel: zh ? '撤销' : 'Undo',
      onAction: () => unawaited(toggleHomeTabLabels()),
    );
  }

  Widget _destination(BuildContext context, HomeTab item, double labels) {
    final selected = item == tab;
    return Semantics(
      selected: selected,
      button: true,
      // Named here rather than by the text, which the glyphs-only bar hides.
      label: item.label(language),
      child: _TabKey(
        onTap: () => onTap(item),
        onLongPress: item == HomeTab.chat
            ? () => unawaited(_toggleLabels(context))
            : null,
        child: ExcludeSemantics(
          child: TweenAnimationBuilder<double>(
            tween: Tween(end: selected ? 1 : 0),
            duration: MediaQuery.disableAnimationsOf(context)
                ? Duration.zero
                : NovaMotion.quick,
            curve: NovaMotion.enter,
            builder: (_, value, _) {
              final color = Color.lerp(Nova.tertiary, Nova.accent, value)!;
              return Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  item == HomeTab.chat
                      ? _novaFace(value)
                      : HomeTabIcon(item, color: color, fill: value),
                  // Glyph and label read as one key (board ui-polish-1209).
                  // The name folds away under the glyph as [labels] goes to 0.
                  if (labels > 0)
                    ClipRect(
                      child: Align(
                        alignment: Alignment.topCenter,
                        heightFactor: labels,
                        child: Opacity(
                          opacity: labels,
                          child: Padding(
                            padding: const EdgeInsets.only(top: 3),
                            child: Text(
                              item.label(language),
                              maxLines: 1,
                              softWrap: false,
                              overflow: TextOverflow.fade,
                              style: TextStyle(
                                fontSize: 10.5,
                                height: 1.2,
                                fontWeight: selected
                                    ? FontWeight.w600
                                    : FontWeight.w500,
                                color: color,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}

/// One key of the bar: the whole cell answers a touch, and a hardware keyboard
/// can reach it.
class _TabKey extends StatefulWidget {
  const _TabKey({required this.onTap, this.onLongPress, required this.child});
  final VoidCallback onTap;
  final VoidCallback? onLongPress;
  final Widget child;

  @override
  State<_TabKey> createState() => _TabKeyState();
}

class _TabKeyState extends State<_TabKey> {
  bool _focused = false;

  @override
  Widget build(BuildContext context) => FocusableActionDetector(
    mouseCursor: SystemMouseCursors.click,
    onShowFocusHighlight: (value) => setState(() => _focused = value),
    actions: {
      ActivateIntent: CallbackAction<ActivateIntent>(
        onInvoke: (_) {
          widget.onTap();
          return null;
        },
      ),
    },
    child: GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: widget.onTap,
      onLongPress: widget.onLongPress,
      child: DecoratedBox(
        position: DecorationPosition.foreground,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(16),
          border: _focused ? Border.all(color: Nova.accent, width: 2) : null,
        ),
        child: widget.child,
      ),
    ),
  );
}
