import 'dart:async';

import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../personal/commands.dart';
import '../personal/personal_store.dart';
import 'motion.dart';
import 'nova_notice.dart';
import 'strings.dart';
import 'theme.dart';

/// Ideas not yet decided on: neither archived nor turned into anything.
List<Map<String, dynamic>> openIdeas(PersonalStore store) {
  final life = store.snapshot?.object('life') ?? const {};
  final converted = {
    for (final key in ['goals', 'todos'])
      for (final row in (life[key] as List? ?? const []).whereType<Map>())
        if (row['idea_id'] != null) row['idea_id'],
  };
  return [
    for (final row in (life['ideas'] as List? ?? const []).whereType<Map>())
      if (row['status'] != 'archived' && !converted.contains(row['id']))
        Map<String, dynamic>.from(row),
  ];
}

/// The Goals tab's ideas, from its header pill: a half sheet where each idea
/// can become a goal with one tap, or be swiped away.
Future<void> showIdeasSheet(
  BuildContext context, {
  required PersonalStore store,
  required String language,
}) => showNovaSheet<void>(
  context,
  isScrollControlled: true,
  showDragHandle: true,
  backgroundColor: Nova.sheetCell,
  builder: (_) => _IdeasSheet(store: store, language: language),
);

class _IdeasSheet extends StatefulWidget {
  const _IdeasSheet({required this.store, required this.language});
  final PersonalStore store;
  final String language;

  @override
  State<_IdeasSheet> createState() => _IdeasSheetState();
}

class _IdeasSheetState extends State<_IdeasSheet> {
  PersonalStore get store => widget.store;
  String t(String text) => tr(widget.language, text);

  /// Rows on their way to becoming a goal; their button shows it at once.
  final _turning = <Object?>{};

  Future<void> _toGoal(Map<String, dynamic> row) async {
    // The undo notice can outlive this sheet, so it holds the store and the
    // root overlay, never this State.
    final store = this.store;
    final language = widget.language;
    final root = Overlay.maybeOf(context, rootOverlay: true);
    setState(() => _turning.add(row['id']));
    try {
      final result = await store.mutate({
        'op': 'convert',
        'id': row['id'],
        'expected_version': row['version'],
        'target': 'goal',
      });
      if (root == null || !root.mounted) return;
      if (result is! Map || result['created'] != true) return;
      NovaFloatingNotice.showIn(
        root,
        title: '${row['title']} · ${tr(language, 'Now a goal')}',
        tone: NovaNoticeTone.success,
        actionLabel: tr(language, 'Undo'),
        onAction: () => undoOrSay(
          root,
          language,
          () => store.mutate({
            'op': 'undo_create',
            'kind': 'goal',
            'id': result['id'],
            'expected_version': 1,
          }),
        ),
      );
    } catch (_) {
      if (root != null && root.mounted) {
        NovaFloatingNotice.showIn(
          root,
          title: tr(language, "Couldn't make it a goal. Try again."),
          tone: NovaNoticeTone.error,
        );
      }
    } finally {
      if (mounted) setState(() => _turning.remove(row['id']));
    }
  }

  Future<void> _archive(Map<String, dynamic> row) async {
    final store = this.store;
    final language = widget.language;
    final root = Overlay.maybeOf(context, rootOverlay: true);
    try {
      final result = await store.updateItem(
        {...row, 'kind': 'idea'},
        {'status': 'archived'},
      );
      if (root == null || !root.mounted || result is! Map) return;
      NovaFloatingNotice.showIn(
        root,
        title: '${row['title']} · ${tr(language, 'archived')}',
        actionLabel: tr(language, 'Undo'),
        onAction: () => undoOrSay(
          root,
          language,
          () => store.updateItem(
            {...row, 'kind': 'idea', 'version': result['version']},
            {'status': row['status']},
          ),
        ),
      );
    } catch (_) {
      if (root != null && root.mounted) {
        NovaFloatingNotice.showIn(
          root,
          title: tr(language, "Couldn't archive it. Try again."),
          tone: NovaNoticeTone.error,
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: store,
    builder: (context, _) {
      final ideas = openIdeas(store);
      return ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * .62,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(22, 0, 22, 6),
              child: Text.rich(
                TextSpan(
                  text: t('Ideas'),
                  style: const TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.w700,
                  ),
                  children: [
                    TextSpan(
                      text: '  ${t('Not decided yet')}',
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w500,
                        color: Nova.tertiary,
                      ),
                    ),
                  ],
                ),
              ),
            ),
            if (ideas.isEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(22, 18, 22, 32),
                child: Text(
                  t('No ideas left'),
                  style: TextStyle(color: Nova.secondary, fontSize: 15),
                ),
              )
            else
              Flexible(
                child: ListView.separated(
                  shrinkWrap: true,
                  padding: EdgeInsets.fromLTRB(
                    0,
                    0,
                    0,
                    12 + MediaQuery.paddingOf(context).bottom,
                  ),
                  itemCount: ideas.length + 1,
                  separatorBuilder: (_, i) => i >= ideas.length - 1
                      ? const SizedBox.shrink()
                      : Divider(
                          height: .5,
                          thickness: .5,
                          indent: 22,
                          endIndent: 22,
                          color: Nova.separator,
                        ),
                  itemBuilder: (context, i) {
                    if (i == ideas.length) {
                      return Padding(
                        padding: const EdgeInsets.fromLTRB(22, 14, 22, 0),
                        child: Text(
                          t(
                            'Swipe left to archive; you can undo for a few seconds.',
                          ),
                          style: TextStyle(color: Nova.tertiary, fontSize: 13),
                        ),
                      );
                    }
                    final row = ideas[i];
                    return Dismissible(
                      key: ValueKey('idea.${row['id']}'),
                      direction: DismissDirection.endToStart,
                      confirmDismiss: (_) async {
                        if (store.available) await _archive(row);
                        return false;
                      },
                      background: ColoredBox(
                        color: Nova.secondary,
                        child: Align(
                          alignment: Alignment.centerRight,
                          child: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 22),
                            child: Icon(
                              LucideIcons.archive,
                              color: Nova.onAccent,
                            ),
                          ),
                        ),
                      ),
                      child: _IdeaRow(
                        row: row,
                        language: widget.language,
                        busy: _turning.contains(row['id']),
                        onGoal: store.available ? () => _toGoal(row) : null,
                      ),
                    );
                  },
                ),
              ),
          ],
        ),
      );
    },
  );
}

class _IdeaRow extends StatelessWidget {
  const _IdeaRow({
    required this.row,
    required this.language,
    required this.busy,
    this.onGoal,
  });
  final Map<String, dynamic> row;
  final String language;
  final bool busy;
  final VoidCallback? onGoal;

  @override
  Widget build(BuildContext context) {
    final note = '${row['note'] ?? ''}'.trim().split('\n').first.trim();
    return Padding(
      padding: const EdgeInsets.fromLTRB(22, 12, 16, 12),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '${row['title']}',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: Nova.text, fontSize: 16),
                ),
                if (note.isNotEmpty) ...[
                  const SizedBox(height: 2),
                  Text(
                    note,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: Nova.tertiary, fontSize: 13),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(width: 12),
          _MakeGoalButton(language: language, busy: busy, onPressed: onGoal),
        ],
      ),
    );
  }
}

/// A tinted pill with a flag: the one thing to do with an idea here.
class _MakeGoalButton extends StatelessWidget {
  const _MakeGoalButton({
    required this.language,
    required this.busy,
    this.onPressed,
  });
  final String language;
  final bool busy;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final label = tr(language, 'Make it a goal');
    return Semantics(
      button: true,
      label: label,
      // 44 pt to tap around the 36 pt pill.
      child: NovaHitArea(
        onTap: busy ? null : onPressed,
        child: Material(
          color: Nova.wash,
          shape: const StadiumBorder(),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: busy ? null : onPressed,
            child: ExcludeSemantics(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 13),
                child: SizedBox(
                  height: 36,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (busy)
                        NovaSpinner(size: 14, color: Nova.accentInk)
                      else
                        Icon(LucideIcons.flag, size: 15, color: Nova.accentInk),
                      const SizedBox(width: 6),
                      Text(
                        label,
                        style: TextStyle(
                          color: Nova.accentInk,
                          fontSize: 14.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
