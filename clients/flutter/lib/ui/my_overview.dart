import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

class MyOverview extends StatelessWidget {
  const MyOverview({
    super.key,
    required this.life,
    required this.draft,
    required this.onOpen,
    this.generatedProfile,
    this.language = 'zh',
  });
  final Map<String, dynamic> life, draft;
  final void Function(int) onOpen;
  final Widget? generatedProfile;
  final String language;
  String t(String zh, String en) => language == 'zh' ? zh : en;

  @override
  Widget build(BuildContext context) {
    final profile = life['profile'] as Map? ?? {};
    final confirmed = profile['about'] as String? ?? '';
    final edited = (profile['version'] as int? ?? 0) > 0;
    final about = confirmed.isNotEmpty
        ? confirmed
        : edited
        ? ''
        : draft['about'] as String? ?? '';
    List<Map> rows(String key) =>
        (life[key] as List? ?? [])
            .whereType<Map>()
            .where((r) => r['status'] == 'active')
            .toList()
          ..sort(
            (a, b) => '${b['updated_at'] ?? ''}'.compareTo(
              '${a['updated_at'] ?? ''}',
            ),
          );
    final goals = rows('goals'), ideas = rows('ideas');
    return DecoratedBox(
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surfaceContainerLow,
      ),
      child: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
        children: [
          Container(
            decoration: BoxDecoration(
              color: Theme.of(context).colorScheme.surface,
              borderRadius: BorderRadius.circular(16),
            ),
            padding: const EdgeInsets.fromLTRB(20, 8, 20, 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Container(
                      width: 3,
                      height: 17,
                      color: Theme.of(context).colorScheme.primary,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: TextButton(
                        style: TextButton.styleFrom(
                          alignment: Alignment.centerLeft,
                          foregroundColor: Theme.of(
                            context,
                          ).colorScheme.onSurface,
                          padding: EdgeInsets.zero,
                        ),
                        onPressed: () => onOpen(5),
                        child: Text(
                          t('个人资料', 'Profile'),
                          style: const TextStyle(
                            fontSize: 17,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
                const Divider(height: 12),
                const SizedBox(height: 10),
                if (about.isNotEmpty) ...[
                  Text(
                    about,
                    maxLines: 4,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 14, height: 1.7),
                  ),
                  const SizedBox(height: 12),
                  Text(
                    confirmed.isNotEmpty
                        ? t('由你填写', 'Written by you')
                        : t('Nova 整理 · 待确认', 'Drafted by Nova · For review'),
                    style: TextStyle(
                      fontSize: 11,
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ),
                ] else if (!edited && generatedProfile != null)
                  generatedProfile!
                else
                  Text(
                    t('还没有个人介绍', 'No introduction yet'),
                    style: TextStyle(
                      fontSize: 14,
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ),
                const SizedBox(height: 12),
                InkWell(
                  onTap: () => onOpen(5),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 10),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            t('查看完整资料', 'View full profile'),
                            style: TextStyle(
                              fontSize: 12,
                              color: Theme.of(context).colorScheme.primary,
                            ),
                          ),
                        ),
                        Icon(
                          CupertinoIcons.arrow_right,
                          size: 15,
                          color: Theme.of(context).colorScheme.primary,
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),
          Container(
            decoration: BoxDecoration(
              color: Theme.of(context).colorScheme.surface,
              borderRadius: BorderRadius.circular(16),
            ),
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 4),
            child: Column(
              children: [
                _section(
                  context,
                  t('目标', 'Goals'),
                  t('暂无进行中的目标', 'No active goals'),
                  4,
                  goals,
                  CupertinoIcons.flag,
                  Theme.of(context).colorScheme.primary,
                ),
                const Divider(height: 1),
                _section(
                  context,
                  t('想法', 'Ideas'),
                  t('暂无记录', 'Nothing saved yet'),
                  3,
                  ideas,
                  CupertinoIcons.lightbulb,
                  Theme.of(context).colorScheme.tertiary,
                ),
                const Divider(height: 1),
                _section(
                  context,
                  t('资讯', 'Feeds'),
                  t('简报与推荐', 'Briefs and recommendations'),
                  1,
                  const [],
                  CupertinoIcons.news,
                  Theme.of(context).colorScheme.primary,
                ),
                const Divider(height: 1),
                _section(
                  context,
                  t('全部待办', 'To-dos'),
                  t('查看全部', 'View all'),
                  2,
                  const [],
                  CupertinoIcons.check_mark_circled,
                  Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _section(
    BuildContext context,
    String label,
    String empty,
    int destination,
    List<Map> rows,
    IconData icon,
    Color accent,
  ) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      InkWell(
        onTap: () => onOpen(destination),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 16),
          child: Row(
            children: [
              Icon(icon, color: accent, size: 19),
              const SizedBox(width: 10),
              Text(
                label,
                style: const TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Text(
                  rows.isEmpty
                      ? empty
                      : t('${rows.length} 项', '${rows.length} items'),
                  textAlign: TextAlign.right,
                  style: TextStyle(
                    fontSize: 12,
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Icon(
                CupertinoIcons.chevron_right,
                size: 12,
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ],
          ),
        ),
      ),
      for (final row in rows.take(2))
        InkWell(
          onTap: () => onOpen(destination),
          child: Padding(
            padding: const EdgeInsets.only(left: 29, bottom: 14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '${row['title'] ?? ''}',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 14, height: 1.55),
                ),
                if ('${row['note'] ?? ''}'.trim().isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Text(
                    '${row['note']}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12,
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
    ],
  );
}
