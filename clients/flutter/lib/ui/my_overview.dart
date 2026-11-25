import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'components.dart';
import 'theme.dart';

/// The 「我的」 tab: what Nova knows about you first, then the four
/// collections with a count and their latest entry, then personal settings.
class MyOverview extends StatelessWidget {
  const MyOverview({
    super.key,
    required this.life,
    required this.draft,
    required this.onOpen,
    this.generatedProfile,
    this.avatar,
    this.onExperienceCode,
    this.onPetAvatar,
    this.onSettings,
    this.language = 'zh',
  });
  final Map<String, dynamic> life, draft;
  final void Function(int) onOpen;
  final Widget? generatedProfile;

  /// The pet portrait beside 「Nova 对你的了解」.
  final Widget? avatar;
  final VoidCallback? onExperienceCode, onPetAvatar, onSettings;
  final String language;
  String t(String zh, String en) => language == 'zh' ? zh : en;

  List<Map> _rows(String key, bool Function(Map) keep) =>
      (life[key] as List? ?? []).whereType<Map>().where(keep).toList()..sort(
        (a, b) =>
            '${b['updated_at'] ?? ''}'.compareTo('${a['updated_at'] ?? ''}'),
      );

  @override
  Widget build(BuildContext context) {
    final profile = life['profile'] as Map? ?? {};
    // The profile is written only by source processing. An introduction the
    // user once typed is shown until a generated profile exists (the desktop
    // profile page follows the same rule).
    final written = profile['about'] as String? ?? '';
    final generated =
        draft['source'] != 'empty' &&
        [
          draft['about'],
          draft['work'],
          draft['interests'],
          draft['keywords'],
        ].any(
          (value) => value is String
              ? value.isNotEmpty
              : value is List && value.isNotEmpty,
        );
    // A profile without an introduction still says what it holds. The Host
    // sends interests as display lines plus structured `interest_items`.
    final topics = !generated
        ? const <String>[]
        : [
            for (final section in [
              draft['keywords'],
              draft['interest_items'] ?? draft['interests'],
              draft['work'],
            ])
              for (final item in section is List ? section : const [])
                (item is Map
                        ? '${item['label'] ?? item['title'] ?? item['text'] ?? ''}'
                        : '$item')
                    .trim(),
          ].where((text) => text.isNotEmpty).take(6).toList();
    final about = generated ? draft['about'] as String? ?? '' : written;
    final confirmed = !generated && written.isNotEmpty;
    bool active(Map row) => row['status'] == 'active';
    final goals = _rows('goals', active), ideas = _rows('ideas', active);
    final todos = _rows(
      'todos',
      (row) => !const {'done', 'cancelled'}.contains(row['status']),
    );
    final links = [
      if (onExperienceCode != null)
        (LucideIcons.ticket, t('体验码', 'Experience code'), onExperienceCode!),
      if (onPetAvatar != null)
        (LucideIcons.smile, t('星核兽头像', 'Star Beast avatar'), onPetAvatar!),
      if (onSettings != null)
        (LucideIcons.settings2, t('设置', 'Settings'), onSettings!),
    ];
    return ColoredBox(
      color: Nova.page,
      child: ListView(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 28),
        children: [
          _knowledge(
            context,
            about.isEmpty && generatedProfile == null
                ? topics.join(' · ')
                : about,
            confirmed,
          ),
          const SizedBox(height: 14),
          LayoutBuilder(
            builder: (context, constraints) {
              final scale = MediaQuery.textScalerOf(context).scale(1);
              final columns = constraints.maxWidth >= 320 && scale <= 1.35
                  ? 2
                  : 1;
              const gap = 10.0;
              final width =
                  (constraints.maxWidth - gap * (columns - 1)) / columns;
              final cells = [
                _cell(
                  label: t('目标', 'Goals'),
                  icon: LucideIcons.flag,
                  count: goals.length,
                  preview: goals.firstOrNull,
                  empty: t('暂无进行中的目标', 'No active goals'),
                  destination: 4,
                ),
                _cell(
                  label: t('想法', 'Ideas'),
                  icon: LucideIcons.lightbulb,
                  count: ideas.length,
                  preview: ideas.firstOrNull,
                  empty: t('暂无记录', 'Nothing saved yet'),
                  destination: 3,
                ),
                _cell(
                  label: t('资讯', 'Feeds'),
                  icon: LucideIcons.newspaper,
                  empty: t('简报与推荐', 'Briefs and recommendations'),
                  destination: 1,
                ),
                _cell(
                  label: t('待办', 'To-dos'),
                  icon: LucideIcons.listChecks,
                  count: todos.length,
                  preview: todos.firstOrNull,
                  empty: t('查看全部', 'View all'),
                  destination: 2,
                ),
              ];
              return Wrap(
                spacing: gap,
                runSpacing: gap,
                children: [
                  for (final cell in cells) SizedBox(width: width, child: cell),
                ],
              );
            },
          ),
          if (links.isNotEmpty) ...[
            const SizedBox(height: 18),
            NovaSection(
              margin: EdgeInsets.zero,
              children: [
                for (final (icon, label, onTap) in links)
                  NovaTile(
                    leading: NovaIconTile(icon),
                    title: label,
                    trailing: const CupertinoListTileChevron(),
                    onTap: onTap,
                  ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _knowledge(BuildContext context, String about, bool confirmed) {
    return Material(
      color: Nova.cell,
      borderRadius: BorderRadius.circular(NovaRadius.panel),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => onOpen(5),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  if (avatar != null) ...[
                    SizedBox.square(dimension: 44, child: avatar),
                    const SizedBox(width: 12),
                  ],
                  Expanded(
                    child: Text(
                      t('Nova 对你的了解', 'What Nova knows about you'),
                      style: NovaText.heading,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              if (about.isNotEmpty)
                Text(
                  about,
                  maxLines: 4,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: Nova.text, fontSize: 15, height: 1.6),
                )
              else if (generatedProfile != null)
                generatedProfile!
              else
                Text(
                  t(
                    '还没有个人介绍。多聊几次，Nova 会慢慢了解你。',
                    'No introduction yet. Nova will get to know you as you chat.',
                  ),
                  style: TextStyle(
                    color: Nova.secondary,
                    fontSize: 14,
                    height: 1.5,
                  ),
                ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      about.isEmpty
                          ? ''
                          : confirmed
                          ? t('由你填写', 'Written by you')
                          : t('Nova 整理', 'Drafted by Nova'),
                      style: TextStyle(color: Nova.tertiary, fontSize: 12),
                    ),
                  ),
                  Text(
                    t('查看完整资料', 'View full profile'),
                    style: TextStyle(
                      color: Nova.accent,
                      fontSize: 13,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                  Icon(LucideIcons.chevronRight, size: 15, color: Nova.accent),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _cell({
    required String label,
    required IconData icon,
    required String empty,
    required int destination,
    int? count,
    Map? preview,
  }) => Material(
    color: Nova.cell,
    borderRadius: BorderRadius.circular(NovaRadius.panel),
    clipBehavior: Clip.antiAlias,
    child: InkWell(
      onTap: () => onOpen(destination),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 12, 12, 14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    label,
                    style: TextStyle(
                      color: Nova.secondary,
                      fontSize: 13,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
                Icon(icon, size: 16, color: Nova.secondary),
              ],
            ),
            const SizedBox(height: 6),
            // The blank keeps the row height while loading; nothing to read.
            ExcludeSemantics(
              excluding: count == null,
              child: Text(
                count == null ? ' ' : '$count',
                style: TextStyle(
                  color: Nova.text,
                  fontSize: 24,
                  height: 1.2,
                  fontWeight: FontWeight.w600,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ),
            const SizedBox(height: 2),
            Text(
              preview == null ? empty : '${preview['title'] ?? ''}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: preview == null ? Nova.tertiary : Nova.secondary,
                fontSize: 13,
              ),
            ),
          ],
        ),
      ),
    ),
  );
}
