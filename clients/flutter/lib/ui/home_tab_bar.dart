import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'home_tab_icons.dart';
import 'pet_avatar.dart';
import 'theme.dart';

/// The five destinations of both shells, in bar order.
enum HomeTab { timeline, tasks, chat, goals, me }

extension HomeTabLabel on HomeTab {
  String label(String language) => switch (this) {
    HomeTab.timeline => language == 'zh' ? '时间线' : 'Timeline',
    HomeTab.tasks => language == 'zh' ? '任务' : 'Tasks',
    HomeTab.chat => 'Nova',
    HomeTab.goals => language == 'zh' ? '目标' : 'Goals',
    HomeTab.me => language == 'zh' ? '我的' : 'Me',
  };
}

/// How far the pet looks out over the capsule.
const homeTabBarRise = 18.0;
const _capsule = 62.0, _pet = 64.0, _side = 16.0;

/// Height of the whole bar for a bottom safe area of [safe]: the capsule sits
/// beside the home indicator rather than on top of its strip.
double homeTabBarExtent(double safe) =>
    homeTabBarRise + _capsule + _below(safe);

double _below(double safe) => math.max(10, safe - 14);

/// The floating bar of both shells: two destinations either side of the pet,
/// which opens the main chat. Use it with `Scaffold.extendBody`, so pages
/// scroll beneath it and find its height in their bottom padding.
class BottomAppBarTabs extends StatelessWidget {
  const BottomAppBarTabs({
    super.key,
    required this.tab,
    required this.onTap,
    required this.avatar,
    this.language = 'zh',
    this.calling = false,
  });
  final HomeTab tab;
  final ValueChanged<HomeTab> onTap;
  final PetAvatarStore avatar;
  final String language;

  /// A voice call is running: the pet wears the voice ring on every tab.
  final bool calling;

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context), contrast = media.highContrast;
    const shape = BorderRadius.all(Radius.circular(_capsule / 2));
    // iOS tab bar labels keep a fixed size; Dynamic Type applies to content.
    return MediaQuery.withNoTextScaling(
      child: SizedBox(
        height: homeTabBarExtent(media.padding.bottom),
        child: Padding(
          padding: EdgeInsets.fromLTRB(
            math.max(_side, media.padding.left),
            0,
            math.max(_side, media.padding.right),
            _below(media.padding.bottom),
          ),
          child: Center(
            child: ConstrainedBox(
              // Landscape keeps the five keys within one thumb's reach.
              constraints: const BoxConstraints(maxWidth: 480),
              child: Stack(
                children: [
                  Positioned.fill(
                    top: homeTabBarRise,
                    child: DecoratedBox(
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
                      // Opaque instead of blurred: iOS keeps stale samples of
                      // the previous tab behind a BackdropFilter.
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
                      ),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 6),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        for (final item in HomeTab.values)
                          Expanded(
                            flex: item == HomeTab.chat ? 12 : 10,
                            child: item == HomeTab.chat
                                ? _PetKey(
                                    avatar: avatar,
                                    selected: tab == item,
                                    ring: calling
                                        ? Nova.voice
                                        : tab == item
                                        ? Nova.accent
                                        : Colors.transparent,
                                    onTap: () => onTap(item),
                                  )
                                : Padding(
                                    padding: const EdgeInsets.only(
                                      top: homeTabBarRise,
                                    ),
                                    child: _destination(context, item),
                                  ),
                          ),
                      ],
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

  /// Lifted a step above the page in the dark, where a shadow says little.
  static Color get _surface => Nova.dark ? Nova.cell : Nova.page;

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
              : const Duration(milliseconds: 180),
          curve: Curves.easeOutCubic,
          builder: (_, value, _) {
            final color = Color.lerp(Nova.tertiary, Nova.accent, value)!;
            return Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                HomeTabIcon(item, color: color, fill: value),
                const SizedBox(height: 3),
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

/// The pet, looking out over the capsule; it gives a little when touched.
class _PetKey extends StatefulWidget {
  const _PetKey({
    required this.avatar,
    required this.selected,
    required this.ring,
    required this.onTap,
  });
  final PetAvatarStore avatar;
  final bool selected;
  final Color ring;
  final VoidCallback onTap;

  @override
  State<_PetKey> createState() => _PetKeyState();
}

class _PetKeyState extends State<_PetKey> with SingleTickerProviderStateMixin {
  late final _press = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 180),
  );

  @override
  void dispose() {
    _press.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Semantics(
    label: 'Nova',
    selected: widget.selected,
    button: true,
    child: _TabKey(
      onTap: () {
        if (!MediaQuery.disableAnimationsOf(context)) _press.forward(from: 0);
        widget.onTap();
      },
      child: Align(
        alignment: Alignment.topCenter,
        child: AnimatedBuilder(
          animation: _press,
          builder: (_, child) => Transform.scale(
            scale: 1 - .08 * math.sin(math.pi * _press.value),
            child: child,
          ),
          child: ExcludeSemantics(
            child: Container(
              width: _pet,
              height: _pet,
              padding: const EdgeInsets.all(2),
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: BottomAppBarTabs._surface,
              ),
              child: Container(
                key: const ValueKey('home-pet'),
                padding: const EdgeInsets.all(2),
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  border: Border.all(width: 2, color: widget.ring),
                ),
                child: PetAvatar(
                  store: widget.avatar,
                  size: _pet - 12,
                  borderRadius: BorderRadius.circular(_pet),
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
}
