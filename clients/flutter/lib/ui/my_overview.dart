import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'components.dart';
import 'diary_page.dart';
import 'theme.dart';
import '../persona/user_name.dart' show aboutUserTitle;

/// The 「我的」 tab: Nova itself, what it knows about you, what it wrote in its
/// diary about your days together, then feeds and personal settings.
class MyOverview extends StatelessWidget {
  const MyOverview({
    super.key,
    this.diary,
    this.diaryHint,
    this.onDiary,
    required this.onOpen,
    this.profile,
    this.avatar,
    this.onExperienceCode,
    this.onNova,
    this.onSettings,
    this.language = 'zh',
    this.assistantName = 'Nova',
    this.personaSummary,
    this.onEditName,
    this.onMemory,
    this.memoryCount,
  });

  /// Opens the memory page; with it the Nova card splits into 人设 and 记忆.
  final VoidCallback? onMemory;

  /// How many things are remembered, for the 记忆 card.
  final int? memoryCount;

  /// Changes what Nova calls the user, from the pencil beside 「关于小雨」.
  final VoidCallback? onEditName;
  final void Function(int) onOpen;

  /// What Nova knows, in a few lines (usually a `ProfileSummary`).
  final Widget? profile;

  /// The newest diary entry, and what to say while there is none.
  final DiaryEntry? diary;
  final String? diaryHint;
  final VoidCallback? onDiary;

  /// Nova's portrait on the card that opens 「定制你的伙伴」.
  final Widget? avatar;
  final VoidCallback? onExperienceCode, onNova, onSettings;
  final String language;
  final String assistantName;

  /// How Nova comes across, in one line; null where this device doesn't
  /// own the persona.
  final String? personaSummary;
  String t(String zh, String en) => language == 'zh' ? zh : en;

  @override
  Widget build(BuildContext context) {
    final links = [
      (LucideIcons.newspaper, t('资讯', 'News'), () => onOpen(1)),
      if (onExperienceCode != null)
        (LucideIcons.ticket, t('体验码', 'Experience code'), onExperienceCode!),
      if (onSettings != null)
        (LucideIcons.settings2, t('设置', 'Settings'), onSettings!),
    ];
    return ColoredBox(
      color: Nova.page,
      child: ListView(
        padding: EdgeInsets.fromLTRB(
          16,
          14,
          16,
          28 + MediaQuery.paddingOf(context).bottom,
        ),
        children: [
          if (onNova != null && onMemory != null) ...[
            _companion(),
            const SizedBox(height: 14),
          ] else if (onNova != null) ...[
            _nova(),
            const SizedBox(height: 14),
          ],
          _knowledge(context),
          const SizedBox(height: 14),
          if (onDiary != null) ...[_diary(), const SizedBox(height: 18)],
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
      ),
    );
  }

  /// Nova itself, with its two ways in: who it is (人设, the persona page)
  /// and what it remembers (记忆).
  Widget _companion() => Container(
    decoration: BoxDecoration(
      color: Nova.wash,
      borderRadius: BorderRadius.circular(20),
    ),
    padding: const EdgeInsets.all(16),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            if (avatar != null) ...[
              SizedBox.square(dimension: 64, child: avatar),
              const SizedBox(width: 14),
            ],
            Expanded(
              child: Text(
                assistantName,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: NovaText.heading,
              ),
            ),
          ],
        ),
        const SizedBox(height: 14),
        IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                child: _entryCard(
                  key: const ValueKey('my-overview-nova'),
                  title: t('人设', 'Persona'),
                  detail: personaSummary ?? t('定制你的伙伴', 'Make it yours'),
                  icon: LucideIcons.heart,
                  hue: NovaHue.devices,
                  onTap: onNova!,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: _entryCard(
                  key: const ValueKey('my-overview-memory'),
                  title: t('记忆', 'Memory'),
                  detail: switch (memoryCount) {
                    null || 0 => t('还没记住什么', 'Nothing yet'),
                    final n => t('记得 $n 件事', n == 1 ? '1 thing' : '$n things'),
                  },
                  icon: LucideIcons.messageCircle,
                  hue: NovaHue.conversation,
                  onTap: onMemory!,
                ),
              ),
            ],
          ),
        ),
      ],
    ),
  );

  Widget _entryCard({
    required Key key,
    required String title,
    required String detail,
    required IconData icon,
    required Color hue,
    required VoidCallback onTap,
  }) => Semantics(
    button: true,
    child: Material(
      color: Nova.cell,
      borderRadius: BorderRadius.circular(14),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        key: key,
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 12, 12, 12),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Text(
                      title,
                      style: TextStyle(
                        color: Nova.text,
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      detail,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: Nova.secondary,
                        fontSize: 13,
                        height: 1.35,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Icon(icon, size: 22, color: hue),
            ],
          ),
        ),
      ),
    ),
  );

  /// Nova itself: the one way into its portrait, name and personality.
  Widget _nova() => Semantics(
    button: true,
    child: Material(
      color: Nova.wash,
      borderRadius: BorderRadius.circular(20),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        key: const ValueKey('my-overview-nova'),
        onTap: onNova,
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Row(
            children: [
              if (avatar != null) ...[
                SizedBox.square(dimension: 64, child: avatar),
                const SizedBox(width: 14),
              ],
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      assistantName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: NovaText.heading,
                    ),
                    if (personaSummary case final summary?) ...[
                      const SizedBox(height: 4),
                      Text(
                        summary,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: Nova.secondary,
                          fontSize: 13,
                          height: 1.4,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              Icon(LucideIcons.chevronRight, size: 18, color: Nova.secondary),
            ],
          ),
        ),
      ),
    ),
  );

  /// The whole card is one button into 「关于你」.
  Widget _knowledge(BuildContext context) => Semantics(
    button: true,
    child: Material(
      color: Nova.cell,
      borderRadius: BorderRadius.circular(NovaRadius.panel),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        key: const ValueKey('my-overview-profile'),
        onTap: () => onOpen(5),
        child: Padding(
          // Same frame as the diary card below it.
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      // Same name as the drawer entry that opens it.
                      aboutUserTitle(language),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: NovaText.heading,
                    ),
                  ),
                  // A small key, so the title row keeps the heading's height.
                  if (onEditName != null)
                    Tooltip(
                      message: t('改称呼', 'Change your name'),
                      child: InkResponse(
                        key: const ValueKey('my-overview-name'),
                        onTap: onEditName,
                        radius: 18,
                        child: SizedBox.square(
                          dimension: 24,
                          child: Icon(
                            LucideIcons.pencil,
                            size: 15,
                            color: Nova.secondary,
                          ),
                        ),
                      ),
                    ),
                  const SizedBox(width: 2),
                  Icon(
                    LucideIcons.chevronRight,
                    size: 15,
                    color: Nova.tertiary,
                  ),
                ],
              ),
              const SizedBox(height: 8),
              profile ??
                  FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: AlignmentDirectional.centerStart,
                    child: Text(
                      t(
                        '还在认识你，多聊几次就有了',
                        'Still getting to know you. Chat a bit more.',
                      ),
                      maxLines: 1,
                      softWrap: false,
                      style: TextStyle(
                        color: Nova.secondary,
                        fontSize: 14,
                        height: 1.5,
                      ),
                    ),
                  ),
            ],
          ),
        ),
      ),
    ),
  );

  Widget _diary() => Material(
    color: Nova.cell,
    borderRadius: BorderRadius.circular(NovaRadius.panel),
    clipBehavior: Clip.antiAlias,
    child: InkWell(
      onTap: onDiary,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(LucideIcons.notebookPen, size: 17, color: Nova.accent),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    t('$assistantName 的日记', '$assistantName’s diary'),
                    style: NovaText.heading,
                  ),
                ),
                if (diary case final entry?)
                  Text(
                    diaryDate(entry.day, language),
                    style: TextStyle(color: Nova.tertiary, fontSize: 12),
                  ),
                const SizedBox(width: 2),
                Icon(LucideIcons.chevronRight, size: 15, color: Nova.tertiary),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              // The preview runs on; paragraphs belong to the full entry.
              diary?.text.replaceAll(RegExp(r'\s*\n\s*'), ' ') ??
                  diaryHint ??
                  t(
                    '日记本还是新的。今天跟我聊聊，明天我把这一天写下来。',
                    'The diary is still blank. Chat with me today and I’ll write the day down tomorrow.',
                  ),
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: diary == null ? Nova.secondary : Nova.text,
                fontSize: diary == null ? 14 : 15,
                height: 1.6,
              ),
            ),
          ],
        ),
      ),
    ),
  );
}
