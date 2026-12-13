import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import 'motion.dart';
import 'theme.dart';

/// One emoji for a goal, read from its title so the same goal always gets
/// the same one. Goals carry no icon of their own; this keeps it that way.
String goalEmoji(String title) {
  final text = title.toLowerCase();
  for (final (words, emoji) in _goalEmojis) {
    if (words.any(text.contains)) return emoji;
  }
  return '🎯';
}

/// The starting directions of an empty Goals tab, as [goalEmoji] draws them.
const goalAreaEmoji = {
  'Health': '💪',
  'Relationships': '🫶',
  'Money': '💰',
  'Work and study': '📚',
  'Hobbies': '🎨',
};

const _goalEmojis = [
  (['体重', '减肥', '瘦', 'kg', 'weight'], '⚖️'),
  (['跑', '马拉松', 'run', '健身', '运动', 'gym', 'workout'], '🏃'),
  (['睡', 'sleep'], '😴'),
  (['健康', 'health', '饮食', 'diet'], '💪'),
  (['存', '理财', '投资', '财', '钱', 'save', 'money', 'invest', 'budget'], '💰'),
  (['读', '书', 'read', 'book'], '📖'),
  (['学', '考', '课', '英语', 'learn', 'study', 'exam', 'course'], '📚'),
  (['演讲', '分享', 'talk', 'speech', 'present'], '🎤'),
  (['写', 'write', 'blog'], '✍️'),
  (['研究', '行业', 'research'], '🔭'),
  (['项目', '工作', '事业', '产品', 'project', 'work', 'career', 'launch'], '💼'),
  (['爸妈', '家人', '父母', '孩子', 'family', 'parents', 'kids'], '🏡'),
  (['朋友', '关系', '陪', 'friend', 'partner'], '🫶'),
  (['旅行', '旅游', '去一趟', 'travel', 'trip'], '✈️'),
  (['画', '琴', '音乐', '摄影', '木工', 'draw', 'paint', 'music', 'photo'], '🎨'),
  (['代码', '编程', 'code', 'coding'], '💻'),
];

/// A goal, as the Goals tab lists it: white on the page's grey, a bold title
/// with its emoji, and one line saying what matters now. [onCheck] ticks off
/// the next step shown in that line; without it there is no circle. The
/// Tasks tab's schedules use the same card with an [icon] in place of the
/// emoji, so both tabs speak one card language.
class GoalCard extends StatelessWidget {
  const GoalCard({
    super.key,
    this.emoji = '',
    this.icon,
    required this.title,
    required this.line,
    this.below,
    this.onTap,
    this.onLongPress,
    this.onCheck,
    this.trailing,
    this.quiet = false,
    this.checkLabel,
    this.checkBusy = false,
    this.surface,
    this.margin = const EdgeInsets.fromLTRB(16, 0, 16, 12),
  });

  /// The card's fill: [Nova.sheetCell] on the Goals tab's grey; the chat,
  /// white itself, passes [Nova.cell].
  final Color? surface;
  final EdgeInsetsGeometry margin;
  final String emoji, title;

  /// Drawn in place of [emoji] when set.
  final IconData? icon;

  /// Under the line, e.g. a red note that the last run failed.
  final Widget? below;

  /// The one thing to know now: the next step, when, or that it is paused.
  final String? line;
  final VoidCallback? onTap;

  /// Holding the card, e.g. to delete a scheduled task.
  final VoidCallback? onLongPress;

  /// Ticks off the next step; null shows no circle.
  final VoidCallback? onCheck;

  /// Replaces the circle, e.g. the plus of a starting direction.
  final Widget? trailing;

  /// Paused or completed: the title and emoji go grey.
  final bool quiet;
  final String? checkLabel;

  /// The tick is on its way: the circle dims and the tap does nothing.
  final bool checkBusy;

  @override
  Widget build(BuildContext context) {
    final right =
        trailing ??
        (onCheck == null
            ? null
            : Semantics(
                button: true,
                label: checkLabel,
                enabled: !checkBusy,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: checkBusy ? null : onCheck,
                  // 44 pt to tap, a 26 pt ring to see.
                  child: SizedBox.square(
                    dimension: 44,
                    child: Center(
                      child: AnimatedOpacity(
                        opacity: checkBusy ? .4 : 1,
                        duration: NovaMotion.quick,
                        curve: NovaMotion.standard,
                        child: Container(
                          width: 26,
                          height: 26,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            border: Border.all(
                              color: Nova.tertiary,
                              width: 1.6,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ));
    return Padding(
      padding: margin,
      child: Material(
        color: surface ?? Nova.sheetCell,
        borderRadius: BorderRadius.circular(24),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          onLongPress: onLongPress,
          child: Padding(
            padding: EdgeInsets.fromLTRB(20, 18, right == null ? 20 : 8, 18),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          ExcludeSemantics(
                            child: SizedBox(
                              width: 30,
                              child: Opacity(
                                opacity: quiet ? .5 : 1,
                                child: icon != null
                                    ? Icon(
                                        icon,
                                        size: 22,
                                        color: Nova.secondary,
                                      )
                                    : Text(
                                        emoji,
                                        textAlign: TextAlign.center,
                                        style: const TextStyle(
                                          fontSize: 24,
                                          height: 1.1,
                                        ),
                                      ),
                              ),
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text(
                              title,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: quiet ? Nova.tertiary : Nova.text,
                                fontSize: 18,
                                fontWeight: FontWeight.w700,
                                letterSpacing: -.2,
                                height: 1.25,
                              ),
                            ),
                          ),
                        ],
                      ),
                      if (line case final line? when line.isNotEmpty) ...[
                        const SizedBox(height: 7),
                        // The line changes when a step is ticked off.
                        NovaSwitcher(
                          style: NovaSwitch.fade,
                          alignment: Alignment.centerLeft,
                          child: Text(
                            line,
                            key: ValueKey(line),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: quiet ? Nova.tertiary : Nova.secondary,
                              fontSize: 15,
                              height: 1.4,
                            ),
                          ),
                        ),
                      ],
                      if (below != null) ...[
                        const SizedBox(height: 4),
                        DefaultTextStyle.merge(
                          style: const TextStyle(fontSize: 14, height: 1.4),
                          child: below!,
                        ),
                      ],
                    ],
                  ),
                ),
                ?right,
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// The plus of a goal card that starts something rather than ticks it off.
class GoalCardPlus extends StatelessWidget {
  const GoalCardPlus({super.key});

  @override
  Widget build(BuildContext context) => SizedBox.square(
    dimension: 44,
    child: Icon(LucideIcons.plus, size: 24, color: Nova.tertiary),
  );
}
