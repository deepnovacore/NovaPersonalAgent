import 'package:flutter/cupertino.dart';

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
      Padding(
        padding: const EdgeInsets.fromLTRB(20, 6, 20, 2),
        child: SizedBox(
          width: double.infinity,
          child: CupertinoSlidingSegmentedControl<GoalsSection>(
            groupValue: section,
            backgroundColor: Nova.cell,
            // Dark sheetCell equals cell, which would hide the selection.
            thumbColor: Nova.dark ? Nova.separator : Nova.sheetCell,
            onValueChanged: (value) {
              if (value != null) onSection(value);
            },
            children: {
              for (final item in GoalsSection.values)
                item: Text(switch (item) {
                  GoalsSection.goals => t('目标', 'Goals'),
                  GoalsSection.todos => t('待办', 'To-dos'),
                  GoalsSection.ideas => t('想法', 'Ideas'),
                }, style: TextStyle(color: Nova.text, fontSize: 13)),
            },
          ),
        ),
      ),
      Expanded(child: body(section)),
    ],
  );
}
