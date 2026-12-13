import '../motion.dart';
import 'package:flutter/material.dart';

import '../theme.dart';
import 'profile_view.dart';
import '../../persona/persona.dart' show defaultAssistantName, named;

/// One source line under an item: where and when, and what was said.
typedef ProfileSourceRow = ({String meta, String text});

/// What the user picked in the detail sheet.
enum ProfileDetailAction { edit, forget }

/// The one detail sheet behind every tappable part of the profile: full
/// text, who wrote it, its sources, then "改一下" (introduction only) and,
/// set apart at the bottom, "忘掉这段". Buttons the item cannot use are not
/// drawn at all.
Future<ProfileDetailAction?> showProfileDetail(
  BuildContext context, {
  required ProfileItem item,
  required String title,
  required String language,
  String assistantName = defaultAssistantName,
  List<ProfileSourceRow>? sources,
  bool canEdit = false,
  bool canForget = false,
}) => showNovaSheet<ProfileDetailAction>(
  context,
  isScrollControlled: true,
  useSafeArea: true,
  backgroundColor: Nova.sheet,
  showDragHandle: true,
  shape: const RoundedRectangleBorder(
    borderRadius: BorderRadius.vertical(top: Radius.circular(NovaRadius.sheet)),
  ),
  builder: (_) => ProfileDetailSheet(
    item: item,
    title: title,
    language: language,
    assistantName: assistantName,
    sources: sources,
    canEdit: canEdit,
    canForget: canForget,
  ),
);

class ProfileDetailSheet extends StatelessWidget {
  const ProfileDetailSheet({
    super.key,
    required this.item,
    required this.title,
    required this.language,
    this.assistantName = defaultAssistantName,
    this.sources,
    this.canEdit = false,
    this.canForget = false,
  });
  final ProfileItem item;
  final String title, language;

  /// Null where sources cannot be read (Space mode); empty when none are
  /// readable any more.
  final List<ProfileSourceRow>? sources;
  final bool canEdit, canForget;
  final String assistantName;

  String t(String zh, String en) => language == 'zh' ? zh : en;

  String get _attribution {
    if (item.section == 'memory') {
      final at = DateTime.tryParse(item.addedAt ?? '')?.toLocal();
      return at == null
          ? t(
              named('NearSide 记下的', assistantName),
              'Remembered by $assistantName',
            )
          : t(
              named('NearSide 在 ${at.month} 月 ${at.day} 日记下', assistantName),
              'Remembered by $assistantName on ${at.year}-${at.month}-${at.day}',
            );
    }
    return item.author == ProfileAuthor.you
        ? t('你写的', 'Written by you')
        : t(named('NearSide 整理', assistantName), 'Organized by $assistantName');
  }

  @override
  Widget build(BuildContext context) {
    // A work item can be only its title: the title is part of what it says.
    final body =
        item.section == 'interests' ||
            item.section == 'keywords' ||
            item.section == 'work'
        ? [item.title, if (item.text.isNotEmpty) item.text].join('\n')
        : item.text;
    final rows = sources;
    return SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(
        0,
        0,
        0,
        24 + MediaQuery.paddingOf(context).bottom,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20),
            child: Text(
              title,
              style: TextStyle(
                color: Nova.text,
                fontSize: 18,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 8, 20, 0),
            child: SelectableText(
              body.isEmpty
                  ? t(
                      named('还没有介绍。写一段，NearSide 会照着认识你。', assistantName),
                      'No introduction yet. Write one and $assistantName will go by it.',
                    )
                  : body,
              style: TextStyle(
                color: body.isEmpty ? Nova.secondary : Nova.text,
                fontSize: 15,
                height: 1.65,
              ),
            ),
          ),
          if (body.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 0),
              child: Text(
                _attribution,
                style: TextStyle(color: Nova.tertiary, fontSize: 12),
              ),
            ),
          if (rows != null && rows.isNotEmpty) ...[
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 16, 20, 6),
              child: Text(
                t('来源', 'Sources'),
                style: TextStyle(
                  color: Nova.secondary,
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            Container(
              margin: const EdgeInsets.symmetric(horizontal: 16),
              decoration: BoxDecoration(
                color: Nova.sheetCell,
                borderRadius: BorderRadius.circular(NovaRadius.panel),
              ),
              child: Column(
                children: [
                  for (final (index, row) in rows.indexed) ...[
                    if (index > 0)
                      Divider(
                        height: .6,
                        thickness: .6,
                        indent: 16,
                        color: Nova.separator,
                      ),
                    _SourceRow(row: row),
                  ],
                ],
              ),
            ),
          ],
          if (canEdit)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
              child: SizedBox(
                height: 48,
                child: FilledButton(
                  style: FilledButton.styleFrom(
                    backgroundColor: Nova.sheetCell,
                    foregroundColor: Nova.text,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(NovaRadius.panel),
                    ),
                    textStyle: const TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  onPressed: () =>
                      Navigator.pop(context, ProfileDetailAction.edit),
                  child: Text(
                    body.isEmpty ? t('写一段', 'Write one') : t('改一下', 'Edit'),
                  ),
                ),
              ),
            ),
          // Losing something is a deliberate reach: last, quiet and apart.
          if (canForget && body.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 22),
              child: Center(
                child: TextButton(
                  style: TextButton.styleFrom(
                    foregroundColor: Nova.red,
                    minimumSize: const Size(44, 44),
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                  ),
                  onPressed: () =>
                      Navigator.pop(context, ProfileDetailAction.forget),
                  child: Text(
                    t('忘掉这段', 'Forget this'),
                    style: const TextStyle(fontSize: 14),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _SourceRow extends StatefulWidget {
  const _SourceRow({required this.row});
  final ProfileSourceRow row;
  @override
  State<_SourceRow> createState() => _SourceRowState();
}

class _SourceRowState extends State<_SourceRow> {
  bool _open = false;
  @override
  Widget build(BuildContext context) => InkWell(
    onTap: () => setState(() => _open = !_open),
    child: Padding(
      padding: const EdgeInsets.fromLTRB(16, 11, 16, 11),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            widget.row.meta,
            style: TextStyle(color: Nova.tertiary, fontSize: 12),
          ),
          const SizedBox(height: 3),
          AnimatedSize(
            duration: NovaMotion.of(context).reduced
                ? Duration.zero
                : NovaMotion.base,
            curve: NovaMotion.enter,
            alignment: Alignment.topLeft,
            child: Text(
              widget.row.text,
              maxLines: _open ? null : 2,
              overflow: _open ? null : TextOverflow.ellipsis,
              style: TextStyle(color: Nova.text, fontSize: 14, height: 1.5),
            ),
          ),
        ],
      ),
    ),
  );
}
