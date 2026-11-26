import 'package:flutter/material.dart';

import 'theme.dart';

/// The three collections of the Goals tab, with their [WorkbenchPage] index.
enum GoalsSection {
  goals(4),
  todos(2),
  ideas(3);

  const GoalsSection(this.page);
  final int page;
}

/// The Goals tab: what the user is working towards, what is left to do and
/// what might come next. Both shells supply their own workbench body.
class GoalsPage extends StatelessWidget {
  const GoalsPage({
    super.key,
    required this.section,
    required this.onSection,
    required this.body,
    this.language = 'zh',
  });
  final GoalsSection section;
  final ValueChanged<GoalsSection> onSection;
  final Widget Function(GoalsSection section) body;
  final String language;
  String t(String zh, String en) => language == 'zh' ? zh : en;

  @override
  Widget build(BuildContext context) => Column(
    children: [
      // Scrolls sideways rather than overflowing at large text.
      Align(
        alignment: AlignmentDirectional.centerStart,
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.fromLTRB(12, 2, 12, 0),
          child: Row(
            children: [
              for (final item in GoalsSection.values)
                _Label(
                  key: ValueKey('goals.${item.name}'),
                  label: switch (item) {
                    GoalsSection.goals => t('目标', 'Goals'),
                    GoalsSection.todos => t('待办', 'To-dos'),
                    GoalsSection.ideas => t('想法', 'Ideas'),
                  },
                  selected: item == section,
                  onTap: () => onSection(item),
                ),
            ],
          ),
        ),
      ),
      Expanded(child: body(section)),
    ],
  );
}

/// One heading-sized label of the Goals tab, a dot under the chosen one.
class _Label extends StatelessWidget {
  const _Label({
    super.key,
    required this.label,
    required this.selected,
    required this.onTap,
  });
  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final duration = MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : const Duration(milliseconds: 180);
    return Semantics(
      container: true,
      selected: selected,
      button: true,
      inMutuallyExclusiveGroup: true,
      label: label,
      onTap: onTap,
      child: InkWell(
        // Focusable, and Enter or Space picks it, like the control it
        // replaced; no ripple on a heading.
        onTap: onTap,
        borderRadius: BorderRadius.circular(12),
        splashFactory: NoSplash.splashFactory,
        highlightColor: Colors.transparent,
        excludeFromSemantics: true,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minWidth: 44, minHeight: 48),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: ExcludeSemantics(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  AnimatedDefaultTextStyle(
                    duration: duration,
                    style: TextStyle(
                      color: selected ? Nova.text : Nova.tertiary,
                      fontSize: selected ? 20 : 17,
                      fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                      height: 1.3,
                    ),
                    child: Text(label),
                  ),
                  const SizedBox(height: 3),
                  AnimatedOpacity(
                    duration: duration,
                    opacity: selected ? 1 : 0,
                    child: Container(
                      width: 5,
                      height: 5,
                      decoration: BoxDecoration(
                        color: Nova.accent,
                        shape: BoxShape.circle,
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
}
