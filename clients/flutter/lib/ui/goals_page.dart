import 'package:flutter/material.dart';

import 'home_header.dart';

/// The three collections of the Goals tab, with their [WorkbenchPage] index.
enum GoalsSection {
  goals(4),
  todos(2),
  ideas(3);

  const GoalsSection(this.page);
  final int page;
}

/// The Goals tab: what the user is working towards, what is left to do and
/// what might come next. Both shells supply their own workbench body, and
/// put [GoalsPage.segments] on their page bar, so the sections share the
/// drawer key's row instead of taking a row of their own.
class GoalsPage extends StatelessWidget {
  const GoalsPage({super.key, required this.section, required this.body});
  final GoalsSection section;
  final Widget Function(GoalsSection section) body;

  /// The sections for the page bar's centre; keys `goals.<name>`.
  static Widget segments({
    required GoalsSection section,
    required ValueChanged<GoalsSection> onSection,
    String language = 'zh',
  }) {
    String t(String zh, String en) => language == 'zh' ? zh : en;
    return NovaSegments<GoalsSection>(
      key: const ValueKey('goals.segments'),
      keyPrefix: 'goals',
      values: GoalsSection.values,
      selected: section,
      onSelect: onSection,
      label: (item) => switch (item) {
        GoalsSection.goals => t('目标', 'Goals'),
        GoalsSection.todos => t('待办', 'To-dos'),
        GoalsSection.ideas => t('想法', 'Ideas'),
      },
    );
  }

  @override
  Widget build(BuildContext context) => body(section);
}
