import 'motion.dart';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../persona/persona.dart' show activeAssistantName, assistantNameIn;
import '../persona/user_name.dart' show activeUserName, tabUserName;
import 'glass.dart';
import 'home_tab_icons.dart';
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

/// Height of the whole bar for a bottom safe area of [safe]: the capsule sits
/// beside the home indicator rather than on top of its strip.
double homeTabBarExtent(double safe) => _capsule + _below(safe);

double _below(double safe) => math.max(10, safe - 14);

/// The floating bar of both shells: five equal keys, Nova's chat in the
/// middle. The pet lives in the chat header instead. Use it with
/// `Scaffold.extendBody`, so pages scroll beneath it and find its height in
/// their bottom padding.
/// [BottomAppBarTabs] that steps aside for the keyboard. The inset changes on
/// every frame of the keyboard's slide and whoever reads it is rebuilt each
/// time, so this small widget reads it instead of the page that owns the bar.
class HomeTabBarSlot extends StatelessWidget {
  const HomeTabBarSlot({
    super.key,
    required this.tab,
    required this.onTap,
    this.language = 'zh',
  });
  final HomeTab tab;
  final ValueChanged<HomeTab> onTap;
  final String language;

  @override
  Widget build(BuildContext context) =>
      MediaQuery.viewInsetsOf(context).bottom > 0
      ? const SizedBox.shrink()
      // Its own layer: a page scrolling beneath does not repaint the bar,
      // and the bar's key animation does not repaint the page.
      : RepaintBoundary(
          child: BottomAppBarTabs(tab: tab, onTap: onTap, language: language),
        );
}

class BottomAppBarTabs extends StatelessWidget {
  const BottomAppBarTabs({
    super.key,
    required this.tab,
    required this.onTap,
    this.language = 'zh',
  });
  final HomeTab tab;
  final ValueChanged<HomeTab> onTap;
  final String language;

  @override
  Widget build(BuildContext context) {
    final padding = MediaQuery.paddingOf(context);
    final contrast = MediaQuery.highContrastOf(context);
    const shape = BorderRadius.all(Radius.circular(_capsule / 2));
    final keys = Padding(
      padding: const EdgeInsets.symmetric(horizontal: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final item in HomeTab.values)
            Expanded(child: _destination(context, item)),
        ],
      ),
    );
    // iOS tab bar labels keep a fixed size; Dynamic Type applies to content.
    return MediaQuery.withNoTextScaling(
      child: SizedBox(
        height: homeTabBarExtent(padding.bottom),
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

  /// Nova's key: an accent disc raised a little above the other glyphs, a ring
  /// of the bar's own surface round it, and the solid bubble on it with the
  /// star knocked out. Selected or not it is the same disc; only the opacity
  /// drops. It overflows the 27 pt glyph slot upward, so the bar stays as tall.
  Widget _chatBadge(bool selected) {
    final accent = Nova.accent;
    final top = Color.lerp(accent, Colors.white, .18)!;
    return SizedBox(
      key: const ValueKey('home-chat-badge'),
      width: 46,
      height: 27,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Positioned(
            top: -8,
            left: 0,
            child: Opacity(
              opacity: selected ? 1 : .85,
              child: Container(
                width: 46,
                height: 46,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: _surface,
                  boxShadow: [
                    BoxShadow(
                      color: accent.withValues(alpha: .3),
                      blurRadius: 10,
                      offset: const Offset(0, 4),
                    ),
                  ],
                ),
                child: Container(
                  width: 40,
                  height: 40,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [top, accent],
                    ),
                  ),
                  child: const HomeTabIcon(
                    HomeTab.chat,
                    color: Colors.white,
                    fill: 1,
                    size: 24,
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _destination(BuildContext context, HomeTab item) {
    final selected = item == tab;
    return Semantics(
      selected: selected,
      button: true,
      child: _TabKey(
        onTap: () => onTap(item),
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
                    ? _chatBadge(selected)
                    : HomeTabIcon(item, color: color, fill: value),
                const SizedBox(height: 9),
                Text(
                  item.label(language),
                  maxLines: 1,
                  softWrap: false,
                  overflow: TextOverflow.fade,
                  style: TextStyle(
                    fontSize: 10.5,
                    height: 1.2,
                    fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                    color: color,
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}

/// One key of the bar: the whole cell answers a touch, and a hardware keyboard
/// can reach it.
class _TabKey extends StatefulWidget {
  const _TabKey({required this.onTap, required this.child});
  final VoidCallback onTap;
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
