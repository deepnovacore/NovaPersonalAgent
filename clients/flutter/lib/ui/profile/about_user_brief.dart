import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../persona/user_name.dart' show activeUserName, tabUserName;
import '../components.dart';
import '../theme.dart';
import 'profile_view.dart';

/// How many things 「关于阿哲」 shows: the introduction, each work item,
/// interest and core keyword.
int aboutUserCount(ProfileView view) =>
    (view.about == null ? 0 : 1) +
    view.workItems.length +
    view.interests.length +
    view.coreTags.length;

/// 「关于阿哲」 on the assistant's page (board persona-page, about tab): the
/// user as the assistant sees them, read-only and short — its remark, the
/// introduction and core keywords, then what it calls them, their work and
/// interests. The whole profile stays on the bottom bar's own tab.
class AboutUserBrief extends StatelessWidget {
  const AboutUserBrief({
    super.key,
    required this.view,
    required this.language,
    required this.assistantName,
    this.onEditName,
  });
  final ProfileView view;
  final String language, assistantName;

  /// Changes what the assistant calls the user; the name row is plain text
  /// without it.
  final VoidCallback? onEditName;

  String t(String zh, String en) => language == 'zh' ? zh : en;

  @override
  Widget build(BuildContext context) {
    final name = activeUserName.trim();
    if (view.isEmpty && name.isEmpty && onEditName == null) {
      return EmptyNote(
        t('还不太了解你，多聊几句我就记下来了。', 'Nothing yet. Talk with me and I’ll learn.'),
        icon: LucideIcons.userRound,
      );
    }
    final work = [
      for (final item in view.workItems)
        ProfileView.workLine(item, english: language != 'zh'),
    ];
    final interests = [
      for (final item in view.interests.take(ProfileView.shownInterests))
        item.title,
    ];
    final tab = tabUserName(activeUserName) ?? t('我的', 'Me');
    return ListView(
      key: const ValueKey('about-user'),
      padding: EdgeInsets.fromLTRB(
        16,
        12,
        16,
        24 + MediaQuery.paddingOf(context).bottom,
      ),
      children: [
        _hero(context),
        const SizedBox(height: 10),
        // Material, not a box: the name row's ink shows on it.
        Material(
          color: Nova.cell,
          borderRadius: BorderRadius.circular(20),
          clipBehavior: Clip.antiAlias,
          child: Column(
            children: [
              _fact(
                key: const ValueKey('about-user.name'),
                label: t('称呼', 'Name'),
                value: name.isEmpty ? t('还没告诉我', 'Not set') : name,
                muted: name.isEmpty,
                onTap: onEditName,
              ),
              if (work.isNotEmpty) ...[
                _divider(),
                _fact(label: t('工作', 'Work'), value: work.join(t('；', '; '))),
              ],
              if (interests.isNotEmpty) ...[
                _divider(),
                _fact(
                  label: t('兴趣', 'Interests'),
                  value: interests.join(' · '),
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: 10),
        Text(
          t('完整画像在底栏「$tab」里。', 'The full profile is under “$tab”.'),
          textAlign: TextAlign.center,
          style: TextStyle(color: Nova.tertiary, fontSize: 12),
        ),
      ],
    );
  }

  Widget _hero(BuildContext context) {
    final about = view.about;
    return Container(
      key: const ValueKey('about-user.hero'),
      decoration: novaSurface(
        context,
        level: NovaLevel.resting,
        radius: BorderRadius.circular(20),
      ),
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(LucideIcons.sparkles, size: 14, color: Nova.accent),
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  t('$assistantName 眼中的你', 'You, as $assistantName sees you'),
                  style: TextStyle(color: Nova.secondary, fontSize: 12),
                ),
              ),
            ],
          ),
          if (view.remark case final remark?) ...[
            const SizedBox(height: 10),
            Text(
              remark,
              style: TextStyle(
                color: Nova.text,
                fontSize: 16,
                height: 1.45,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
          const SizedBox(height: 8),
          if (about != null)
            Text(
              about.text,
              maxLines: 4,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: Nova.text, fontSize: 15, height: 1.6),
            )
          else if (view.fillingIn)
            ExcludeSemantics(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (final (i, width) in const [1.0, .7].indexed) ...[
                    if (i > 0) const SizedBox(height: 10),
                    FractionallySizedBox(
                      widthFactor: width,
                      child: Container(
                        height: 12,
                        decoration: BoxDecoration(
                          color: Nova.cellPressed,
                          borderRadius: BorderRadius.circular(6),
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            )
          else
            Text(
              t('还没有介绍，多聊几句我就会写一段。', 'No introduction yet.'),
              style: TextStyle(color: Nova.tertiary, fontSize: 15, height: 1.6),
            ),
          if (view.coreTags.isNotEmpty) ...[
            const SizedBox(height: 12),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final tag in view.coreTags)
                  DecoratedBox(
                    decoration: BoxDecoration(
                      color: Nova.wash,
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 11,
                        vertical: 5,
                      ),
                      child: Text(
                        tag.title,
                        style: TextStyle(
                          color: Nova.accentInk,
                          fontSize: 13,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _divider() => Divider(
    height: .6,
    thickness: .6,
    indent: 14,
    endIndent: 14,
    color: Nova.separator,
  );

  Widget _fact({
    Key? key,
    required String label,
    required String value,
    bool muted = false,
    VoidCallback? onTap,
  }) {
    final row = ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 52),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // At least 56 so short labels line up; longer ones (large
            // text, "Interests") widen it instead of breaking, up to 140.
            ConstrainedBox(
              constraints: const BoxConstraints(minWidth: 56, maxWidth: 140),
              child: Text(
                label,
                style: TextStyle(
                  color: Nova.secondary,
                  fontSize: 13,
                  height: 1.6,
                ),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                value,
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: muted ? Nova.tertiary : Nova.text,
                  fontSize: 15,
                  height: 1.45,
                ),
              ),
            ),
            if (onTap != null)
              Padding(
                padding: const EdgeInsetsDirectional.only(start: 8, top: 3),
                child: Icon(LucideIcons.pencil, size: 15, color: Nova.tertiary),
              ),
          ],
        ),
      ),
    );
    if (onTap == null) {
      return MergeSemantics(key: key, child: row);
    }
    return Semantics(
      key: key,
      button: true,
      hint: t('改称呼', 'Change your name'),
      child: InkWell(onTap: onTap, child: row),
    );
  }
}
