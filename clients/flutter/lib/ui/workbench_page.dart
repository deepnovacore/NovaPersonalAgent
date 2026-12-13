import '../sync/reminder_misses.dart';
import 'reminder_marks.dart';
import 'dart:async';
import 'dart:math' as math;
import 'shared_idea_suggestions.dart';
import 'scheduled_tasks_page.dart';
import 'news_interests.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:url_launcher/url_launcher.dart';
import '../personal/personal_store.dart';
import '../personal/commands.dart';
import 'components.dart';
import 'draft_examples.dart';
import 'strings.dart';
import 'reason_copy.dart';
import 'task_details.dart';
import 'glass.dart';
import 'theme.dart';
import 'todo_editor.dart';
import 'nova_notice.dart';
import 'goal_card.dart';
import 'motion.dart';
import '../persona/persona.dart' show named;

const activePhases = ['running', 'waiting', 'verifying'];

/// Opens a task's activity sheet; Discuss selects its conversation first.
Future<void> showTaskSheet(
  BuildContext context,
  PersonalStore store,
  Map<String, dynamic> task, {
  VoidCallback? onOpenConversation,
  String language = 'en',
}) => showNovaSheet<void>(
  context,
  isScrollControlled: true,
  useSafeArea: true,
  builder: (sheetContext) => TaskDetails(
    language: language,
    store: store,
    task: task,
    onDiscuss: () async {
      final trigger = task['trigger'];
      if (trigger is Map && trigger['kind'] == 'schedule') {
        await store.command('schedules.open_result', {
          'run_id': trigger['run_id'],
        });
      } else {
        await store.command('conversations.select', {
          'id': task['conversation_id'],
        });
      }

      if (sheetContext.mounted &&
          ModalRoute.of(sheetContext)?.isCurrent == true) {
        Navigator.pop(sheetContext);
        onOpenConversation?.call();
      }
    },
  ),
);

class WorkbenchPage extends StatefulWidget {
  const WorkbenchPage({
    super.key,
    required this.store,
    required this.page,
    required this.onSettings,
    this.onOpenConversation,
    this.onDelegate,
    this.onSharedIdea,
    this.showHeading = true,
    this.language = 'en',
    this.emptyGlyph,
    this.focusGoal,
    this.newsMenuRequests,
  });
  final PersonalStore store;

  /// On the news page, the host's app bar draws the sources menu button and
  /// notifies this when it is tapped; without it the page draws its own.
  final Listenable? newsMenuRequests;

  /// On the goals page, a goal id set here opens that goal's detail (from a
  /// goal card in the chat); the page clears it once opened.
  final ValueNotifier<String?>? focusGoal;

  /// Drawn over an empty to-do, idea or goal list, such as the user's avatar.
  final Widget? emptyGlyph;

  /// 0 reminders, 1 feeds, 2 todos, 3 ideas, 4 goals. The profile has its
  /// own page (`ProfilePage`).
  final int page;
  final bool showHeading;
  final String language;
  final VoidCallback onSettings;
  final VoidCallback? onOpenConversation;

  /// Hands a prepared request to the NearSide conversation.
  final ValueChanged<String>? onDelegate, onSharedIdea;
  @override
  State<WorkbenchPage> createState() => _WorkbenchPageState();
}

class _WorkbenchPageState extends State<WorkbenchPage> {
  @override
  void initState() {
    super.initState();
    _syncNewsLanguage();
    widget.focusGoal?.addListener(_focusGoal);
    widget.newsMenuRequests?.addListener(_newsMenuRequested);
    _focusGoal();
  }

  @override
  void dispose() {
    widget.focusGoal?.removeListener(_focusGoal);
    widget.newsMenuRequests?.removeListener(_newsMenuRequested);
    super.dispose();
  }

  /// Opens the goal [WorkbenchPage.focusGoal] names, after the frame that
  /// brings this page into view.
  void _focusGoal() {
    final focus = widget.focusGoal;
    final id = focus?.value;
    if (id == null || widget.page != 4) return;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted || focus!.value != id) return;
      focus.value = null;
      // A second card tap while the sheet is up does not stack another.
      if (_focusedGoalOpen) return;
      _focusedGoalOpen = true;
      try {
        await _goalDetail(id);
      } finally {
        _focusedGoalOpen = false;
      }
    });
  }

  bool _focusedGoalOpen = false;

  void _newsMenuRequested() {
    if (mounted && widget.page == 1) unawaited(_newsMenu());
  }

  @override
  void didUpdateWidget(covariant WorkbenchPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.focusGoal != widget.focusGoal) {
      oldWidget.focusGoal?.removeListener(_focusGoal);
      widget.focusGoal?.addListener(_focusGoal);
      _focusGoal();
    }
    if (oldWidget.newsMenuRequests != widget.newsMenuRequests) {
      oldWidget.newsMenuRequests?.removeListener(_newsMenuRequested);
      widget.newsMenuRequests?.addListener(_newsMenuRequested);
    }
    if (widget.page == 1 &&
        (oldWidget.language != widget.language ||
            oldWidget.store != store ||
            oldWidget.page != 1)) {
      _syncNewsLanguage();
    }
  }

  void _syncNewsLanguage() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && widget.page == 1) {
        unawaited(store.news?.setLanguage(widget.language));
      }
    });
  }

  Future<dynamic> _runNews(Future<dynamic> Function() action) async {
    try {
      return await action();
    } catch (error) {
      if (mounted) {
        NovaFloatingNotice.show(
          context,
          title: t(
            error is StateError && error.message == 'saved_limit_100'
                ? 'Saved articles are full (100). Remove one first.'
                : 'Could not save news. Please try again.',
          ),
          tone: NovaNoticeTone.error,
        );
      }
      return null;
    }
  }

  String get _kind => widget.page == 2
      ? 'todo'
      : widget.page == 4
      ? 'goal'
      : 'idea';
  final _presented = <String>{};
  final _viewport = GlobalKey();
  final _feedKeys = <String, GlobalKey>{};
  final _evidenceOpen = <String>{};
  bool _checking = false,
      _saved = false,
      _completedOpen = false,
      _scheduled = false;
  PersonalStore get store => widget.store;
  String t(String text) => tr(widget.language, text);
  String get _colon => widget.language == 'zh' ? '：' : ': ';
  List<Map<String, dynamic>> _rows(Object? value) => (value as List? ?? [])
      .whereType<Map>()
      .map((v) => Map<String, dynamic>.from(v))
      .toList();
  Future<dynamic> _run(Future<dynamic> Function() action) async {
    try {
      return await action();
    } catch (error) {
      if (mounted) {
        NovaFloatingNotice.show(
          context,
          title: error.toString(),
          tone: NovaNoticeTone.error,
        );
      }
      return null;
    }
  }

  Future<String?> _edit(String label, String value, {int limit = 200}) =>
      editTextSheet(
        context,
        language: widget.language,
        title: t(label),
        value: value,
        limit: limit,
        lines: limit > 200 ? 4 : 1,
      );

  /// To-dos, goals and ideas all start the same way: a whole example
  /// sentence in the main chat, left for the user to change and send. The
  /// sheet is only for hosts without a chat to hand it to.
  Future<void> _create() async {
    final kind = _kind, delegate = widget.onDelegate;
    if (delegate != null) {
      delegate(DraftExamples.pick(kind, widget.language));
      return;
    }
    final title = await _edit('New $kind', '');
    if (title == null || title.isEmpty) return;
    final result = await _run(
      () => store.mutate({'op': 'create', 'kind': kind, 'title': title}),
    );
    if (!mounted || result is! Map || kind != 'todo') return;
    final held = store, language = widget.language;
    final root = Overlay.maybeOf(context, rootOverlay: true);
    NovaFloatingNotice.show(
      context,
      title: t('Todo created'),
      tone: NovaNoticeTone.success,
      actionLabel: t('Undo'),
      onAction: () => undoOrSay(
        root,
        language,
        () => held.mutate({
          'op': 'undo_create',
          'id': result['id'],
          'expected_version': 1,
        }),
      ),
    );
  }

  /// The action sheet before a goal is archived from a swipe.
  Future<bool> _confirmArchive(String title) async {
    final zh = widget.language == 'zh';
    final choice = await showNovaActions(
      context,
      language: widget.language,
      title: zh
          ? '归档目标「$title」？归档后它不再显示在目标页。'
          : 'Archive the goal “$title”? It will no longer show on the Goals page.',
      actions: [(value: 'archive', label: t('Archive'), destructive: true)],
    );
    return choice == 'archive';
  }

  Future<void> _status(Map<String, dynamic> row, String status) async {
    // The undo notice outlives this page; it keeps the store and the root
    // overlay, not this State.
    final store = this.store, language = widget.language;
    final root = Overlay.maybeOf(context, rootOverlay: true);
    final result = await _run(() => store.updateItem(row, {'status': status}));
    if (!mounted || result is! Map) return;
    NovaFloatingNotice.show(
      context,
      title: '${row['title']} · ${t(status)}',
      tone: NovaNoticeTone.info,
      actionLabel: t('Undo'),
      onAction: () => undoOrSay(
        root,
        language,
        () => store.updateItem(
          {...row, 'version': result['version']},
          {'status': row['status']},
        ),
      ),
    );
  }

  Future<void> _editTodo(Map<String, dynamic> row) async {
    final changes = await showNovaSheet<Map<String, dynamic>>(
      context,
      isScrollControlled: true,
      useSafeArea: true,
      enableDrag: false,
      builder: (_) => TodoEditor(
        row: row,
        language: widget.language,
        goals: _rows(store.snapshot?.object('life')['goals']),
        tasks: store.snapshot?.rows('tasks') ?? [],
      ),
    );
    if (changes != null) await _run(() => store.updateItem(row, changes));
  }

  Future<void> _leftSwipe(Map<String, dynamic> row) async {
    final action = await showNovaActions(
      context,
      language: widget.language,
      title: '${row['title']}',
      actions: [
        (value: 'due', label: t('Reschedule'), destructive: false),
        (value: 'cancel', label: t('Cancel todo'), destructive: true),
      ],
    );
    if (!mounted) return;
    if (action == 'due') await _editTodo(row);
    if (action == 'cancel') await _status(row, 'cancelled');
  }

  /// Turns [row], an idea, into a to-do or goal. Only a row this action made
  /// can be undone; a repeat returns the earlier row, which stays.
  Future<void> _convert(Map<String, dynamic> row, String target) async {
    final store = this.store, language = widget.language;
    final root = Overlay.maybeOf(context, rootOverlay: true);
    final result = await _run(
      () => store.mutate({
        'op': 'convert',
        'id': row['id'],
        'expected_version': row['version'],
        'target': target,
      }),
    );
    if (!mounted || result is! Map || result['created'] != true) return;
    NovaFloatingNotice.show(
      context,
      title:
          '${row['title']} · ${t(target == 'todo' ? 'Now a todo' : 'Now a goal')}',
      tone: NovaNoticeTone.success,
      actionLabel: t('Undo'),
      onAction: () => undoOrSay(
        root,
        language,
        () => store.mutate({
          'op': 'undo_create',
          'kind': target,
          'id': result['id'],
          'expected_version': 1,
        }),
      ),
    );
  }

  /// [leaving] runs before an edit is handed to the chat, so a sheet this
  /// was opened from does not cover it.
  Future<void> _rowActions(
    Map<String, dynamic> row, {
    VoidCallback? leaving,
  }) async {
    final kind = row['kind'] as String, delegate = widget.onDelegate;
    final action = await showNovaActions(
      context,
      language: widget.language,
      title: '${row['title']}',
      actions: [
        if (delegate != null)
          (value: 'edit', label: t('Edit'), destructive: false)
        else ...[
          (value: 'title', label: t('Edit title'), destructive: false),
          (value: 'note', label: t('Edit notes'), destructive: false),
        ],
        if (kind == 'idea') ...[
          (value: 'todo', label: t('Convert to todo'), destructive: false),
          (value: 'goal', label: t('Convert to goal'), destructive: false),
        ],
        if (kind == 'goal') ...[
          if (row['status'] != 'completed')
            (value: 'completed', label: t('Complete'), destructive: false),
          if (row['status'] == 'paused')
            (value: 'active', label: t('Resume'), destructive: false)
          else
            (value: 'paused', label: t('Pause'), destructive: false),
        ],
        (value: 'archived', label: t('Archive'), destructive: true),
      ],
    );
    if (!mounted || action == null) return;
    if (action == 'edit') {
      leaving?.call();
      delegate?.call(
        DraftExamples.edit(kind, '${row['title']}', widget.language),
      );
    } else if (action == 'title' || action == 'note') {
      final note = action == 'note';
      final value = await _edit(
        note ? 'Notes' : 'Title',
        '${row[note ? 'note' : 'title'] ?? ''}',
        limit: note ? 4000 : 200,
      );
      if (value == null || (!note && value.isEmpty)) return;
      await _run(() => store.updateItem(row, {note ? 'note' : 'title': value}));
    } else if (action == 'todo' || action == 'goal') {
      await _convert(row, action);
    } else {
      await _status(row, action);
    }
  }

  /// Translated enum label; unknown values stay hidden instead of leaking keys.
  String? _label(String prefix, Object? value) {
    if (value == null) return null;
    final key = '$prefix:$value', label = t(key);
    return label == key ? null : label;
  }

  String _firstLine(Object? value) =>
      '${value ?? ''}'.trim().split('\n').first.trim();

  Widget _item(Map<String, dynamic> row, {bool nested = false}) {
    final kind = row['kind'] as String? ?? _kind;
    final item = {...row, 'kind': kind};
    final progress = row['progress'] as Map?;
    final life = store.snapshot?.object('life') ?? {};
    String? titleOf(String key, Object? id) => id == null
        ? null
        : _rows(life[key]).where((r) => r['id'] == id).firstOrNull?['title']
              as String?;
    final due = kind == 'todo' ? dueLabel(row['due'], widget.language) : null;
    final converted = kind == 'idea'
        ? [
            for (final target in ['todos', 'goals'])
              for (final r in _rows(life[target]))
                if (r['idea_id'] == row['id'])
                  '${t(target == 'todos' ? 'Now a todo' : 'Now a goal')}$_colon${r['title']}',
          ]
        : const <String>[];
    final goalTitle = kind == 'todo' && !nested
        ? titleOf('goals', row['goal_id'])
        : null;
    final meta = <String?>[
      if (kind == 'todo' && row['status'] == 'waiting') t('waiting'),
      due?.text,
      if (goalTitle != null) '◎ $goalTitle',
      if (kind == 'goal') ...[
        if (row['status'] != 'active') t('${row['status']}'),
        if (progress != null && (progress['total'] as num? ?? 0) > 0)
          t('{0}/{1} todos')
              .replaceFirst('{0}', '${progress['done']}')
              .replaceFirst('{1}', '${progress['total']}'),
        _firstLine(row['success_criteria']),
      ],
      ...converted,
      _firstLine(row['note']),
    ];
    final hasMeta = meta.whereType<String>().any((m) => m.isNotEmpty);
    final done = row['status'] == 'done';
    final tile = NovaTile(
      title: '${row['title']}',
      leading: kind == 'todo'
          ? RoundCheck(
              value: done,
              onChanged: store.available
                  ? (value) => _status(item, value ? 'done' : 'open')
                  : null,
            )
          : kind == 'goal'
          ? ProgressRing(
              done: progress?['done'] as num? ?? 0,
              total: progress?['total'] as num? ?? 0,
            )
          : Icon(LucideIcons.lightbulb, size: 22, color: Nova.amber),
      subtitle: switch ((
        hasMeta
            ? MetaLine(meta, urgent: {if (due?.urgent == true) due!.text})
            : null,
        kind == 'todo' ? reminderMissLine(row, widget.language) : null,
      )) {
        (final meta?, final miss?) => Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [meta, miss],
        ),
        (final meta, final miss) => meta ?? miss,
      },
      trailing: kind == 'todo'
          ? reminderBadge(row, widget.language)
          : Icon(LucideIcons.ellipsis, size: 18, color: Nova.tertiary),
      onTap: store.available
          ? () => kind == 'todo' ? _editTodo(item) : _rowActions(item)
          : null,
    );
    return Dismissible(
      key: ValueKey('life:${row['id']}'),
      confirmDismiss: (direction) async {
        if (store.available) {
          if (kind == 'todo' && direction == DismissDirection.endToStart) {
            await _leftSwipe(item);
          } else {
            await _status(item, kind == 'todo' ? 'done' : 'archived');
          }
        }
        return false;
      },
      background: _swipe(
        Alignment.centerLeft,
        Nova.accent,
        kind == 'todo' ? LucideIcons.check : LucideIcons.archive,
      ),
      secondaryBackground: _swipe(
        Alignment.centerRight,
        kind == 'todo' ? Nova.amber : Nova.secondary,
        kind == 'todo' ? LucideIcons.calendar : LucideIcons.archive,
      ),
      child: nested
          ? Padding(padding: const EdgeInsets.only(left: 38), child: tile)
          : tile,
    );
  }

  /// The next open step of [goal]: soonest due first, then oldest.
  Map<String, dynamic>? _nextStep(
    Map<String, dynamic> goal,
    List<Map<String, dynamic>> todos,
  ) {
    final open =
        todos
            .where(
              (t) =>
                  t['goal_id'] == goal['id'] &&
                  !['done', 'cancelled'].contains(t['status']),
            )
            .toList()
          ..sort((a, b) {
            final ad = a['due'] as String?, bd = b['due'] as String?;
            if (ad != bd) {
              if (ad == null) return 1;
              if (bd == null) return -1;
              return ad.compareTo(bd);
            }
            return '${a['created_at'] ?? ''}'.compareTo(
              '${b['created_at'] ?? ''}',
            );
          });
    return open.firstOrNull;
  }

  /// One goal as a [GoalCard]: the line says the next step (and when), or
  /// why there is none; the circle ticks that step off.
  Widget _goalCard(
    Map<String, dynamic> goal,
    List<Map<String, dynamic>> todos,
  ) {
    final item = {...goal, 'kind': 'goal'};
    final status = goal['status'] as String? ?? 'active';
    final next = status == 'active' ? _nextStep(goal, todos) : null;
    final due = next == null ? null : dueLabel(next['due'], widget.language);
    final progress = goal['progress'] as Map?;
    final total = progress?['total'] as num? ?? 0;
    final line = switch (status) {
      'paused' => t('Paused. Tap to pick it up again'),
      'completed' => t('Completed'),
      _ when next != null => [
        '${t('Next')}$_colon${next['title']}',
        ?due?.text,
      ].join(' · '),
      _ when total > 0 && progress?['done'] == total => t(
        'Every step is done. Tap to finish it',
      ),
      _ =>
        _firstLine(goal['success_criteria']).isNotEmpty
            ? _firstLine(goal['success_criteria'])
            : t('No next step yet. Tap to plan one'),
    };
    final title = '${goal['title']}';
    return Dismissible(
      key: ValueKey('life:${goal['id']}'),
      confirmDismiss: (_) async {
        if (store.available && await _confirmArchive(title)) {
          await _status(item, 'archived');
        }
        return false;
      },
      background: _swipe(
        Alignment.centerLeft,
        Nova.secondary,
        LucideIcons.archive,
      ),
      secondaryBackground: _swipe(
        Alignment.centerRight,
        Nova.secondary,
        LucideIcons.archive,
      ),
      child: GoalCard(
        key: ValueKey('goal.${goal['id']}'),
        emoji: goalEmoji(title),
        title: title,
        line: line,
        quiet: status != 'active',
        onTap: () => unawaited(_goalDetail('${goal['id']}')),
        checkLabel: next == null ? null : '${t('Done')}$_colon${next['title']}',
        checkBusy: next != null && _stepsInFlight.contains(next['id']),
        onCheck: next != null && store.available
            ? () => unawaited(_checkStep(next))
            : null,
      ),
    );
  }

  /// Steps whose tick is on its way; a second tap meanwhile is ignored, so
  /// two requests never race at one version.
  final _stepsInFlight = <String>{};

  Future<void> _checkStep(Map<String, dynamic> step) async {
    final id = '${step['id']}';
    if (!_stepsInFlight.add(id)) return;
    setState(() {});
    try {
      await _status({...step, 'kind': 'todo'}, 'done');
    } finally {
      _stepsInFlight.remove(id);
      if (mounted) setState(() {});
    }
  }

  /// One goal in full: what counts as done, how far along it is, and every
  /// step under it, each one tickable; the goal's own actions sit below.
  Future<void> _goalDetail(String id) => showNovaSheet<void>(
    context,
    useSafeArea: false,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (sheet) => ListenableBuilder(
      listenable: store,
      builder: (sheet, _) {
        final life = store.snapshot?.object('life') ?? {};
        final goal = _rows(
          life['goals'],
        ).where((g) => g['id'] == id).firstOrNull;
        if (goal == null) return const SizedBox(height: 120);
        final title = '${goal['title']}';
        final steps = _rows(life['todos'])
            .where((t) => t['goal_id'] == id && t['status'] != 'cancelled')
            .toList();
        final open = <Map<String, dynamic>>[];
        for (
          var next = _nextStep(goal, steps);
          next != null;
          next = _nextStep(goal, steps)
        ) {
          open.add(next);
          steps.remove(next);
        }
        final ordered = [...open, ...steps];
        final progress = goal['progress'] as Map?;
        final done =
            progress?['done'] as num? ??
            ordered.where((t) => t['status'] == 'done').length;
        final total = progress?['total'] as num? ?? ordered.length;
        final criteria = '${goal['success_criteria'] ?? ''}'.trim();
        return ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(sheet).height * .8,
          ),
          child: Column(
            key: ValueKey('goal.detail.$id'),
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(22, 0, 22, 4),
                child: Text(
                  '${goalEmoji(title)} $title',
                  style: TextStyle(
                    color: Nova.text,
                    fontSize: 20,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              if (criteria.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.fromLTRB(22, 4, 22, 0),
                  child: Text(
                    criteria,
                    style: TextStyle(color: Nova.secondary, fontSize: 15),
                  ),
                ),
              Padding(
                padding: const EdgeInsets.fromLTRB(22, 6, 22, 12),
                child: Text(
                  t(
                    '{0}/{1} steps',
                  ).replaceFirst('{0}', '$done').replaceFirst('{1}', '$total'),
                  style: TextStyle(color: Nova.tertiary, fontSize: 13),
                ),
              ),
              if (ordered.isNotEmpty)
                Flexible(
                  child: SingleChildScrollView(
                    child: NovaSection(
                      surface: Nova.sheetCell,
                      children: [
                        for (final todo in ordered)
                          _item({...todo, 'kind': 'todo'}, nested: false),
                      ],
                    ),
                  ),
                ),
              Padding(
                padding: EdgeInsets.fromLTRB(
                  12,
                  4,
                  12,
                  8 + MediaQuery.paddingOf(sheet).bottom,
                ),
                child: Align(
                  alignment: Alignment.centerRight,
                  child: TextButton.icon(
                    key: const ValueKey('goal.detail.more'),
                    onPressed: store.available
                        ? () => unawaited(
                            _rowActions({
                              ...goal,
                              'kind': 'goal',
                            }, leaving: Navigator.of(sheet).pop),
                          )
                        : null,
                    icon: const Icon(LucideIcons.ellipsis, size: 18),
                    label: Text(t('More')),
                  ),
                ),
              ),
            ],
          ),
        );
      },
    ),
  );

  /// The Goals tab: active goals, then paused ones; completed ones fold away.
  List<Widget> _goals(
    List<Map<String, dynamic>> rows,
    List<Map<String, dynamic>> todos,
  ) {
    int rank(Map<String, dynamic> g) => switch (g['status']) {
      'active' => 0,
      'paused' => 1,
      _ => 2,
    };
    final shown = rows.where((g) => g['status'] != 'completed').toList()
      ..sort((a, b) => rank(a).compareTo(rank(b)));
    final completed = rows.where((g) => g['status'] == 'completed').toList();
    return [
      const SizedBox(height: 4),
      for (final goal in shown) _goalCard(goal, todos),
      if (completed.isNotEmpty) ...[
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 6, 20, 6),
          child: GestureDetector(
            key: const ValueKey('goals.completed'),
            behavior: HitTestBehavior.opaque,
            onTap: () => setState(() => _completedOpen = !_completedOpen),
            child: SizedBox(
              height: 44,
              child: Row(
                children: [
                  Text(
                    '${t('Completed')} (${completed.length})',
                    style: TextStyle(
                      color: Nova.secondary,
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(width: 4),
                  AnimatedRotation(
                    turns: _completedOpen ? .5 : 0,
                    duration: MediaQuery.disableAnimationsOf(context)
                        ? Duration.zero
                        : NovaMotion.quick,
                    curve: NovaMotion.standard,
                    child: Icon(
                      LucideIcons.chevronDown,
                      size: 16,
                      color: Nova.secondary,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
        // Under Reduce Motion the list just appears: no AnimatedSize.
        if (MediaQuery.disableAnimationsOf(context)) ...[
          if (_completedOpen)
            for (final goal in completed) _goalCard(goal, todos),
        ] else
          AnimatedSize(
            duration: NovaMotion.base,
            curve: NovaMotion.standard,
            alignment: Alignment.topCenter,
            child: Column(
              children: [
                if (_completedOpen)
                  for (final goal in completed) _goalCard(goal, todos),
              ],
            ),
          ),
      ],
    ];
  }

  Widget _swipe(Alignment alignment, Color color, IconData icon) => ColoredBox(
    color: color,
    child: Align(
      alignment: alignment,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 22),
        child: Icon(icon, color: Nova.onAccent),
      ),
    ),
  );

  List<Widget> _todoGroups(List<Map<String, dynamic>> todos) {
    final today = DateTime.now().toIso8601String().substring(0, 10);
    final groups = <String, List<Map<String, dynamic>>>{
      'Today / overdue': [],
      'Doing': [],
      'Waiting': [],
      'Other todos': [],
      'Completed': [],
    };
    for (final todo in todos) {
      final status = todo['status'];
      if (status == 'cancelled') continue;
      final group = status == 'done'
          ? 'Completed'
          : status == 'doing'
          ? 'Doing'
          : status == 'waiting'
          ? 'Waiting'
          : todo['due'] != null && '${todo['due']}'.compareTo(today) <= 0
          ? 'Today / overdue'
          : 'Other todos';
      groups[group]!.add(todo);
    }
    final completed = groups.remove('Completed')!;
    return [
      for (final group in groups.entries)
        if (group.value.isNotEmpty)
          NovaSection(
            header: t(group.key),
            children: [
              for (final todo in group.value) _item({...todo, 'kind': 'todo'}),
            ],
          ),
      if (completed.isNotEmpty)
        NovaSection(
          header: '${t('Completed')} (${completed.length})',
          onHeaderTap: () => setState(() => _completedOpen = !_completedOpen),
          trailing: CupertinoButton(
            padding: EdgeInsets.zero,
            minimumSize: const Size(28, 22),
            onPressed: () => setState(() => _completedOpen = !_completedOpen),
            child: Icon(
              _completedOpen ? LucideIcons.chevronUp : LucideIcons.chevronDown,
              size: 15,
              color: Nova.secondary,
            ),
          ),
          children: [
            if (_completedOpen)
              for (final todo in completed) _item({...todo, 'kind': 'todo'})
            else
              NovaTile(
                title: t('Show completed'),
                trailing: const CupertinoListTileChevron(),
                onTap: () => setState(() => _completedOpen = true),
              ),
          ],
        ),
    ];
  }

  /// Where a first goal might come from, each with a line on what it might
  /// be and a whole example goal a tap puts in the chat (the user edits it
  /// before sending); their emoji are [goalAreaEmoji].
  static const _goalAreas = [
    (
      'Health',
      'Sleep, exercise, a weight to reach',
      'I want to set a health goal: run three times a week for the next two months. Put the runs in my calendar on Monday and ask me on Sunday how many I did',
    ),
    (
      'Relationships',
      'Family, friends, the people who matter',
      'I want to set a relationships goal: call my parents every week. Remind me on Saturday evening and ask afterwards how they are',
    ),
    (
      'Money',
      'Saving, investing, a budget that holds',
      'I want to set a money goal: save 20,000 within six months. Every Sunday go over what I spent that week with me',
    ),
    (
      'Work and study',
      'A skill, an exam, the next step at work',
      'I want to set a work and study goal: hold a casual conversation in Spanish within three months. Give me a topic to practise each day and chat with me for ten minutes every weekend',
    ),
    (
      'Hobbies',
      'Something you have wanted to try',
      'I want to set a hobby goal: practise guitar for 20 minutes a day until the end of the year. Remind me after dinner and ask each week which song I learned',
    ),
  ];

  /// The area a goal already speaks to, read from the emoji it shows.
  static const _areaOfEmoji = {
    '💪': 'Health',
    '🏃': 'Health',
    '😴': 'Health',
    '⚖️': 'Health',
    '🫶': 'Relationships',
    '🏡': 'Relationships',
    '💰': 'Money',
    '📚': 'Work and study',
    '📖': 'Work and study',
    '💼': 'Work and study',
    '🎤': 'Work and study',
    '✍️': 'Work and study',
    '🔭': 'Work and study',
    '💻': 'Work and study',
    '🎨': 'Hobbies',
    '✈️': 'Hobbies',
  };

  /// With goals set, the starting directions stay within reach as a row of
  /// small cards; areas an active goal already covers go quiet and last.
  Widget _moreDirections(
    List<Map<String, dynamic>> goals,
    void Function(String) discuss,
    VoidCallback? create,
  ) {
    final covered = {
      for (final goal in goals)
        if (goal['status'] == 'active')
          ?_areaOfEmoji[goalEmoji('${goal['title'] ?? ''}')],
    };
    final areas = [
      for (final area in _goalAreas)
        if (!covered.contains(area.$1)) area,
      for (final area in _goalAreas)
        if (covered.contains(area.$1)) area,
    ];
    Widget card({
      required Key key,
      required String emoji,
      required String title,
      required String line,
      required String label,
      VoidCallback? onTap,
      bool quiet = false,
    }) => Padding(
      padding: const EdgeInsetsDirectional.only(end: 10),
      // The ink below is hidden from the screen reader, so the action lives
      // here.
      child: Semantics(
        button: true,
        enabled: onTap != null,
        label: label,
        onTap: onTap,
        child: ExcludeSemantics(
          child: Opacity(
            opacity: quiet ? .5 : 1,
            child: Material(
              key: key,
              color: Nova.sheetCell,
              borderRadius: BorderRadius.circular(20),
              clipBehavior: Clip.antiAlias,
              child: InkWell(
                onTap: onTap,
                child: SizedBox(
                  width: 140,
                  child: Padding(
                    padding: const EdgeInsets.all(14),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(emoji, style: const TextStyle(fontSize: 22)),
                        const SizedBox(height: 8),
                        Text(
                          title,
                          // A long English area takes a second line.
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: Nova.text,
                            fontSize: 14.5,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 3),
                        Text(
                          line,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: Nova.tertiary,
                            fontSize: 12,
                            height: 1.35,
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
      ),
    );
    return Column(
      key: const ValueKey('goals.more'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(32, 8, 32, 8),
          child: Text(
            t('Add another direction'),
            style: TextStyle(
              color: Nova.secondary,
              fontSize: 13,
              fontWeight: FontWeight.w500,
            ),
          ),
        ),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsetsDirectional.fromSTEB(16, 0, 6, 12),
          child: IntrinsicHeight(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final (area, line, example) in areas)
                  card(
                    key: ValueKey('goals.more.$area'),
                    emoji: goalAreaEmoji[area]!,
                    title: t(area),
                    line: t(line),
                    label: '${t('Add another direction')}$_colon${t(area)}',
                    quiet: covered.contains(area),
                    onTap: () => discuss(t(example)),
                  ),
                card(
                  key: const ValueKey('goals.more.own'),
                  emoji: '✏️',
                  title: t('Write one myself'),
                  line: t('Describe it in a sentence to split it into steps'),
                  label: t('Write one myself'),
                  onTap: create,
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  /// Mirrors the desktop workbench suggestion cards for one life tab.
  List<Widget> _suggestions(
    String tab,
    bool hasRows, {
    List<Map<String, dynamic>> goals = const [],
  }) {
    final context = store.snapshot?.object('workbench_context') ?? {};
    final cards = _rows(
      context['cards'],
    ).where((card) => card['tab'] == tab).take(3).toList();
    final recap = context['recap'] as Map? ?? {};
    final projects = _rows(recap['projects']).take(4).toList();
    final hasRecap =
        tab == 'todos' &&
        ((recap['text'] as String? ?? '').isNotEmpty || projects.isNotEmpty);
    final emptyHint = {
      'todos':
          'Todos you add yourself live here; the suggestions below are not added automatically.',
      'ideas':
          'Ideas you note yourself live here; the suggestions below are not added automatically.',
      'goals':
          'Goals you set yourself live here; the directions below are not added automatically.',
    }[tab]!;
    final emptyText = {
      'todos':
          'Anything to remember, hand it to me and I’ll remind you when it’s time.',
      'ideas':
          'Park passing thoughts here. When you want to dig into one, we’ll talk it through.',
      'goals':
          'What’s one thing you’d like to get done lately? I’ll break it into small steps.',
    }[tab]!;
    final bare = cards.isEmpty && !hasRecap;
    final create = store.available ? () => unawaited(_create()) : null;
    final discuss = widget.onDelegate;
    // A blank page asks the hardest question; a few directions to start from
    // make it easier. They only open the chat: a goal has no category.
    if (tab == 'goals' && !hasRows && bare && discuss != null) {
      return [
        EmptyNote(
          named(
            t(
              'Pick a direction and tell NearSide what you’d like to get done. I’ll break it into small steps.',
            ),
          ),
          title: t('No goals yet'),
          glyph: widget.emptyGlyph,
          icon: LucideIcons.flag,
        ),
        Column(
          key: const ValueKey('goals.starters'),
          children: [
            for (final (area, line, example) in _goalAreas)
              GoalCard(
                key: ValueKey('goals.starter.$area'),
                emoji: goalAreaEmoji[area]!,
                title: t(area),
                line: t(line),
                trailing: const GoalCardPlus(),
                onTap: () => discuss(t(example)),
              ),
            GoalCard(
              key: const ValueKey('goals.starter.own'),
              emoji: '✏️',
              title: t('Write one myself'),
              line: t('Describe it in a sentence to split it into steps'),
              trailing: const GoalCardPlus(),
              onTap: create,
            ),
          ],
        ),
      ];
    }
    return [
      if (tab == 'goals' && hasRows && discuss != null)
        _moreDirections(goals, discuss, create),
      if (!hasRows && !bare) EmptyNote(t(emptyHint)),
      if (!hasRows && bare)
        EmptyNote(
          t(emptyText),
          title: t(
            const {
              'todos': 'All clear',
              'ideas': 'No ideas yet',
              'goals': 'No goals yet',
            }[tab]!,
          ),
          glyph: widget.emptyGlyph,
          icon: const {
            'todos': LucideIcons.circleCheck,
            'ideas': LucideIcons.lightbulb,
            'goals': LucideIcons.flag,
          }[tab],
          actions: [
            (
              label: t(
                const {
                  'todos': 'Note a to-do',
                  'ideas': 'Note an idea',
                  'goals': 'Write one myself',
                }[tab]!,
              ),
              onPressed: create,
            ),
          ],
        ),
      if (hasRecap)
        NovaSection(
          header: t('Recently busy'),
          children: [
            if ((recap['text'] as String? ?? '').isNotEmpty)
              Container(
                width: double.infinity,
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
                child: Text(
                  recap['text'] as String,
                  style: TextStyle(
                    color: Nova.text,
                    fontSize: 15,
                    height: 1.45,
                  ),
                ),
              ),
            for (final project in projects)
              NovaTile(
                title: '${project['name'] ?? ''}',
                titleLines: 1,
                subtitle: Text('${project['line'] ?? ''}'),
              ),
          ],
        ),
      if (cards.isNotEmpty) ...[
        Padding(
          padding: const EdgeInsets.fromLTRB(32, 8, 32, 6),
          child: Row(
            children: [
              Icon(LucideIcons.sparkles, size: 14, color: Nova.accent),
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  named(
                    t(
                      tab == 'todos'
                          ? 'Pick up next'
                          : tab == 'goals'
                          ? 'Directions to set'
                          : 'NearSide\'s ideas',
                    ),
                  ),
                  style: TextStyle(
                    color: Nova.secondary,
                    fontSize: 13,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
            ],
          ),
        ),
        for (final card in cards) _suggestion(tab, card),
      ],
    ];
  }

  Widget _suggestion(String tab, Map<String, dynamic> card) {
    if (tab == 'goals') return _goalSuggestion(card);
    final id = card['id'] as String?;
    final body = tab == 'todos'
        ? (card['why'] as String?) ?? (card['body'] as String?)
        : card['body'] as String?;
    final next = card['next'] as String?;
    final sources = card['source_count'] as int? ?? 0;
    Future<void> hide() =>
        _run(() => store.command('context.dismiss', {'id': id}));
    return NovaCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '${card['title'] ?? ''}',
            style: const TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w600,
              height: 1.3,
            ),
          ),
          if (body != null && body.isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(
              body,
              style: TextStyle(
                color: Nova.secondary,
                fontSize: 14,
                height: 1.45,
              ),
            ),
          ],
          if (next != null && next.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text(
              '${t(tab == 'goals' ? 'Start with' : 'Next')}$_colon$next',
              style: const TextStyle(fontSize: 14, height: 1.45),
            ),
          ],
          if (sources > 0) ...[
            const SizedBox(height: 8),
            Text(
              t('Based on {0} sources').replaceFirst('{0}', '$sources'),
              style: TextStyle(color: Nova.tertiary, fontSize: 12),
            ),
          ],
          const SizedBox(height: 4),
          Wrap(
            children: [
              if (tab == 'goals')
                LinkAction(
                  t('Set as goal'),
                  onPressed: store.connected && id != null
                      ? () => _run(
                          () => store.command('context.adopt', {'id': id}),
                        )
                      : null,
                )
              else if (tab == 'todos' && next != null && next.isNotEmpty)
                LinkAction(
                  t('Help me do it'),
                  onPressed: widget.onDelegate == null
                      ? null
                      : () =>
                            widget.onDelegate!('请帮我推进「${card['title']}」：$next'),
                )
              else
                LinkAction(
                  t('Talk about this'),
                  onPressed: widget.onDelegate == null
                      ? null
                      : () => widget.onDelegate!(
                          '${card['title']}：${card['body'] ?? ''}',
                        ),
                ),
              LinkAction(
                t('Hide'),
                muted: true,
                onPressed: store.connected && id != null ? hide : null,
              ),
            ],
          ),
        ],
      ),
    );
  }

  /// A direction NearSide suggests, drawn like the goals it would become: the
  /// plus sets it; the rest is one tap away.
  Widget _goalSuggestion(Map<String, dynamic> card) {
    final id = card['id'] as String?;
    final title = '${card['title'] ?? ''}';
    final next = card['next'] as String?;
    final body = card['body'] as String?;
    final ready = store.connected && id != null;
    Future<void> adopt() =>
        _run(() => store.command('context.adopt', {'id': id}));
    return GoalCard(
      key: ValueKey('goals.suggestion.$id'),
      emoji: goalEmoji(title),
      title: title,
      line: next != null && next.isNotEmpty
          ? '${t('Start with')}$_colon$next'
          : body,
      trailing: Semantics(
        button: true,
        label: t('Set as goal'),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: ready ? adopt : null,
          child: const GoalCardPlus(),
        ),
      ),
      onTap: !ready
          ? null
          : () async {
              final action = await showNovaActions(
                context,
                language: widget.language,
                title: title,
                actions: [
                  (value: 'adopt', label: t('Set as goal'), destructive: false),
                  if (widget.onDelegate != null)
                    (
                      value: 'talk',
                      label: t('Talk about this'),
                      destructive: false,
                    ),
                  (value: 'hide', label: t('Hide'), destructive: true),
                ],
              );
              if (!mounted) return;
              switch (action) {
                case 'adopt':
                  await adopt();
                case 'talk':
                  widget.onDelegate?.call('$title：${body ?? ''}');
                case 'hide':
                  await _run(
                    () => store.command('context.dismiss', {'id': id}),
                  );
              }
            },
    );
  }

  void _checkPresented() {
    if (_checking) return;
    _checking = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _checking = false;
      if (!mounted ||
          !store.connected ||
          ModalRoute.of(context)?.isCurrent != true ||
          (WidgetsBinding.instance.lifecycleState != null &&
              WidgetsBinding.instance.lifecycleState !=
                  AppLifecycleState.resumed)) {
        return;
      }
      final viewport = _viewport.currentContext?.findRenderObject();
      if (viewport is! RenderBox || !viewport.attached) return;
      final bounds = viewport.localToGlobal(Offset.zero) & viewport.size;
      final feeds = store.snapshot?.rows('feed') ?? [];
      for (final item in feeds) {
        final id = item['id'] as String;
        if (_presented.contains(id) ||
            (item['delivery'] as Map?)?['presented_at'] != null) {
          continue;
        }
        final box = _feedKeys[id]?.currentContext?.findRenderObject();
        if (box is! RenderBox || !box.attached) continue;
        final y = box.localToGlobal(Offset.zero).dy;
        if (y < bounds.top || y + box.size.height > bounds.bottom) continue;
        _presented.add(id);
        store
            .command('feed.action', {'id': id, 'action': 'presented'})
            .catchError((Object _) {
              _presented.remove(id);
              return null;
            });
      }
    });
  }

  Widget _feed(Map<String, dynamic> row) {
    final id = row['id'] as String;
    final evidence = row['evidence_refs'] as List? ?? [];
    final prepared = (row['prepared'] as Map?)?['text'];
    Future<void> open([String? label]) => _run(() async {
      await store.command('conversations.open_feed', {
        'feed_id': id,
        'label': ?label,
      });
      if (mounted) widget.onOpenConversation?.call();
    });
    return KeyedSubtree(
      key: _feedKeys.putIfAbsent(id, () => GlobalKey()),
      child: NovaCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            MetaLine([
              _label('feed', row['kind'] ?? 'notify'),
              relativeTime(row['created_at'] as String?, widget.language),
            ]),
            const SizedBox(height: 4),
            Text(
              '${row['title']}',
              style: const TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w600,
                height: 1.3,
              ),
            ),
            if (prepared != null) ...[
              const SizedBox(height: 6),
              Text('$prepared', style: const TextStyle(height: 1.45)),
            ],
            if ((row['why_now'] as String? ?? '').isNotEmpty) ...[
              const SizedBox(height: 6),
              Text(
                row['why_now'] as String,
                style: TextStyle(
                  color: Nova.secondary,
                  fontSize: 14,
                  height: 1.45,
                ),
              ),
            ],
            if (evidence.isNotEmpty) ...[
              const SizedBox(height: 6),
              GestureDetector(
                onTap: () => setState(
                  () => _evidenceOpen.contains(id)
                      ? _evidenceOpen.remove(id)
                      : _evidenceOpen.add(id),
                ),
                child: Text(
                  '${t('Based on {0} sources').replaceFirst('{0}', '${evidence.length}')} ${_evidenceOpen.contains(id) ? '▴' : '▾'}',
                  style: TextStyle(color: Nova.tertiary, fontSize: 12),
                ),
              ),
              if (_evidenceOpen.contains(id))
                for (final ref in evidence)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text(
                      '$ref',
                      style: TextStyle(color: Nova.tertiary, fontSize: 12),
                    ),
                  ),
            ],
            const SizedBox(height: 4),
            Wrap(
              children: [
                LinkAction(
                  t('Discuss'),
                  onPressed: store.connected ? open : null,
                ),
                LinkAction(
                  t('Execute'),
                  onPressed: store.connected
                      ? () => open(row['action_label'] as String? ?? 'Execute')
                      : null,
                ),
                LinkAction(
                  t('Later'),
                  muted: true,
                  onPressed: store.connected
                      ? () => _run(
                          () => store.command('feed.action', {
                            'id': id,
                            'action': 'snooze',
                            'snooze_until': DateTime.now()
                                .toUtc()
                                .add(const Duration(hours: 1))
                                .toIso8601String(),
                          }),
                        )
                      : null,
                ),
                LinkAction(
                  t('Ignore'),
                  muted: true,
                  onPressed: store.connected
                      ? () => _run(
                          () => store.command('feed.action', {
                            'id': id,
                            'action': 'dismiss',
                          }),
                        )
                      : null,
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _task(Map<String, dynamic> task) => NovaTile(
    title: '${task['goal'] ?? task['title'] ?? t('Task')}',
    titleLines: 2,
    leading: Icon(
      task['phase'] == 'waiting'
          ? LucideIcons.circlePause
          : LucideIcons.circlePlay,
      size: 24,
      color: task['phase'] == 'waiting' ? Nova.amber : Nova.accent,
    ),
    subtitle: MetaLine([
      _label('phase', task['phase']),
      if (task['waiting_reason'] != null)
        reasonCopy(task['waiting_reason'], language: widget.language),
    ]),
    trailing: const CupertinoListTileChevron(),
    onTap: () => showTaskSheet(
      context,
      store,
      task,
      onOpenConversation: widget.onOpenConversation,
      language: widget.language,
    ),
  );

  /// The interest word the news list is narrowed to; null shows everything.
  String? _topic;

  Future<void> _configureNews(Map news, List<String> interests) async {
    await store.command('news.configure', {
      'enabled': news['enabled'] ?? true,
      'explore': news['explore'] ?? true,
      'interests': interests,
      'keep_mined': true,
      if (news['profile_version'] != null)
        'expected_version': news['profile_version'],
    });
  }

  /// Content first: a header with Latest / Saved and a menu, the topic
  /// chips, then the articles. Sources and their health live in the menu;
  /// the list only speaks up when every source fails.
  List<Widget> _newsPage(
    Map<String, dynamic> news,
    List<Map<String, dynamic>> articles,
  ) {
    final interests = newsInterestWords(news);
    final topic = !_saved && interests.contains(_topic) ? _topic : null;
    final shown = topic == null
        ? articles
        : articles.where((a) => newsArticleMatches(news, a, topic)).toList();
    final sources = _rows(news['sources']);
    final allFailing =
        sources.isNotEmpty && sources.every((s) => s['error'] != null);
    return [
      // One row of filters: All, the interest words, +, and Saved. The
      // sources menu sits in the host's app bar when there is one.
      if (widget.showHeading || widget.newsMenuRequests == null)
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 4, 8, 4),
          child: Row(
            children: [
              if (widget.showHeading)
                Expanded(
                  child: Text(
                    t('Feeds'),
                    style: const TextStyle(
                      fontSize: 28,
                      fontWeight: FontWeight.w700,
                      letterSpacing: -.5,
                    ),
                  ),
                )
              else
                const Spacer(),
              if (widget.newsMenuRequests == null)
                IconButton(
                  key: const ValueKey('news.menu'),
                  tooltip: t('News sources'),
                  icon: const Icon(LucideIcons.ellipsis),
                  onPressed: () => _newsMenu(),
                ),
            ],
          ),
        ),
      if (news['refreshing'] == true)
        const Padding(
          padding: EdgeInsets.fromLTRB(20, 0, 20, 8),
          child: LinearProgressIndicator(minHeight: 2),
        ),
      NewsTopicBar(
        interests: interests,
        selected: topic,
        saved: _saved,
        onSaved: (saved) => setState(() => _saved = saved),
        language: widget.language,
        onSelect: (word) => setState(() {
          _saved = false;
          _topic = word;
        }),
        onAdd: store.available ? _editInterests : null,
        onRemove: store.available
            ? (word) => _runNews(
                () => _configureNews(
                  news,
                  interests.where((i) => i != word).toList(),
                ),
              )
            : null,
      ),
      if (!store.available)
        _notice(t('Offline · cached data. Reconnect to make changes.')),
      if (store.error != null)
        _notice(store.error!, icon: LucideIcons.circleAlert),
      if (news['error'] != null)
        _notice(
          t('Could not save news. Please try again.'),
          icon: LucideIcons.circleAlert,
        ),
      // Cached articles still show when every source fails, so the failure
      // is said above them, with a way to retry.
      if (allFailing && !_saved && shown.isNotEmpty)
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 8, 0),
          child: Row(
            children: [
              Icon(LucideIcons.wifiOff, size: 16, color: Nova.amber),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  t('Sources are unreachable right now. Showing saved news.'),
                  style: TextStyle(color: Nova.amber, fontSize: 13),
                ),
              ),
              TextButton(
                onPressed: store.available
                    ? () => _runNews(() => store.command('news.refresh'))
                    : null,
                child: Text(t('Retry')),
              ),
            ],
          ),
        ),
      const SizedBox(height: 8),
      if (shown.isEmpty)
        _newsEmpty(news, interests, topic: topic, allFailing: allFailing)
      else
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Column(
            children: [
              for (final (i, article) in shown.indexed)
                Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: _article(article, lead: i == 0 && !_saved),
                ),
            ],
          ),
        ),
    ];
  }

  Widget _newsEmpty(
    Map<String, dynamic> news,
    List<String> interests, {
    required String? topic,
    required bool allFailing,
  }) {
    if (_saved) {
      return EmptyNote(t('No saved articles yet'), icon: LucideIcons.bookmark);
    }
    if (news['refreshing'] == true) {
      return EmptyNote(t('Loading public news…'), icon: LucideIcons.newspaper);
    }
    void retry() => _runNews(() => store.command('news.refresh'));
    if (allFailing) {
      return EmptyNote(
        t('Sources are unreachable right now. Try again in a moment.'),
        icon: LucideIcons.wifiOff,
        actions: [
          (label: t('Retry'), onPressed: store.available ? retry : null),
        ],
      );
    }
    if (topic != null) {
      return EmptyNote(
        t('Nothing new under this topic yet'),
        icon: LucideIcons.newspaper,
      );
    }
    if (interests.isEmpty) {
      return EmptyNote(
        named(t('Add a topic and NearSide picks a few stories each day.')),
        title: t('What would you like to read?'),
        icon: LucideIcons.rss,
        actions: [
          (
            label: t('Add a topic'),
            onPressed: store.available ? _editInterests : null,
          ),
        ],
      );
    }
    return EmptyNote(
      t('No articles yet. Pull down to retry.'),
      icon: LucideIcons.newspaper,
    );
  }

  /// Interest words, edited in a sheet so the page stays about reading.
  Future<void> _editInterests() => showNovaSheet<void>(
    context,
    useSafeArea: false,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (context) => Padding(
      padding: EdgeInsets.only(
        bottom: MediaQuery.viewInsetsOf(context).bottom + 24,
      ),
      child: ListenableBuilder(
        listenable: store,
        builder: (context, _) {
          final news = store.snapshot?.object('news') ?? {};
          // Scrolls once many long words and the keyboard leave little room.
          return SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                NewsInterests(
                  news: news,
                  heading: true,
                  language: widget.language,
                  available: store.available,
                  suggestions: newsSuggestedTopics(
                    _rows(news['items']),
                    newsInterestWords(news),
                    language: widget.language,
                  ),
                  configure: (interests) => _configureNews(news, interests),
                ),
              ],
            ),
          );
        },
      ),
    ),
  );

  /// Where the news comes from and how each source is doing, plus the
  /// interest words: everything that is set once and rarely looked at.
  Future<void> _newsMenu() => showNovaSheet<void>(
    context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (sheet) => ListenableBuilder(
      listenable: store,
      builder: (sheet, _) {
        final news = store.snapshot?.object('news') ?? {};
        final interests = newsInterestWords(news);
        return SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(0, 0, 0, 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                NovaSection(
                  header: t('News sources'),
                  children: [
                    for (final source in _rows(news['sources']))
                      NovaTile(
                        title:
                            source['name'] as String? ??
                            source['id'] as String? ??
                            '',
                        trailing: Text(
                          source['error'] != null
                              ? t('Temporarily unavailable')
                              : source['last_success'] == null
                              ? t('Waiting for first update')
                              : relativeTime(
                                  source['last_success'] as String?,
                                  widget.language,
                                ),
                          style: TextStyle(
                            fontSize: 13,
                            color: source['error'] != null
                                ? Nova.amber
                                : Nova.secondary,
                          ),
                        ),
                      ),
                  ],
                ),
                NovaSection(
                  children: [
                    NovaTile(
                      title: t('Interests'),
                      subtitle: interests.isEmpty
                          ? null
                          : Text(
                              interests.join('、'),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                      onTap: store.available
                          ? () {
                              Navigator.of(sheet).pop();
                              unawaited(_editInterests());
                            }
                          : null,
                    ),
                  ],
                ),
              ],
            ),
          ),
        );
      },
    ),
  );

  /// A card per article; the first of the latest list leads, bigger and with
  /// a longer summary. Read articles step back in colour.
  Widget _article(Map<String, dynamic> article, {bool lead = false}) {
    final read = article['read'] == true, saved = article['saved'] == true;
    final summary = article['summary'] as String? ?? '';
    return Material(
      color: Nova.sheetCell,
      borderRadius: BorderRadius.circular(16),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () async {
          if (store.available) {
            await _runNews(
              () => store.command('news.action', {
                'action': 'read',
                'id': article['id'],
                'value': true,
              }),
            );
          }
          if (mounted) await _openArticle(article);
        },
        child: Padding(
          padding: EdgeInsets.fromLTRB(16, lead ? 14 : 10, 4, lead ? 16 : 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: MetaLine([
                      article['source_name'] as String? ??
                          article['source_id'] as String?,
                      relativeTime(
                        article['published_at'] as String?,
                        widget.language,
                      ),
                    ]),
                  ),
                  IconButton(
                    tooltip: t(saved ? 'Unsave article' : 'Save article'),
                    visualDensity: VisualDensity.compact,
                    icon: Icon(
                      saved ? LucideIcons.bookmarkCheck : LucideIcons.bookmark,
                      size: 19,
                      color: saved ? Nova.accent : Nova.tertiary,
                    ),
                    onPressed: !store.available
                        ? null
                        : () => _runNews(
                            () => store.command('news.action', {
                              'action': 'save',
                              'id': article['id'],
                              'value': !saved,
                            }),
                          ),
                  ),
                ],
              ),
              Padding(
                padding: const EdgeInsets.only(right: 12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      article['title'] as String? ?? 'Article',
                      maxLines: lead ? 3 : 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: lead ? 19 : 16,
                        height: 1.35,
                        fontWeight: FontWeight.w600,
                        color: read ? Nova.secondary : Nova.text,
                      ),
                    ),
                    if (summary.isNotEmpty) ...[
                      const SizedBox(height: 6),
                      Text(
                        summary,
                        maxLines: lead ? 3 : 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 14,
                          height: 1.45,
                          color: Nova.secondary,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _openArticle(Map<String, dynamic> article) =>
      showNovaSheet<void>(
        context,
        isScrollControlled: true,
        useSafeArea: true,
        builder: (context) => DraggableScrollableSheet(
          expand: false,
          initialChildSize: .6,
          maxChildSize: .92,
          builder: (context, controller) => ListView(
            controller: controller,
            padding: const EdgeInsets.fromLTRB(20, 10, 20, 32),
            children: [
              Center(
                child: Container(
                  width: 36,
                  height: 5,
                  decoration: BoxDecoration(
                    color: Nova.tertiary,
                    borderRadius: BorderRadius.circular(3),
                  ),
                ),
              ),
              const SizedBox(height: 18),
              DefaultTextStyle.merge(
                style: TextStyle(color: Nova.secondary, fontSize: 13),
                child: MetaLine([
                  article['source_name'] as String? ??
                      article['source_id'] as String?,
                  relativeTime(
                    article['published_at'] as String?,
                    widget.language,
                  ),
                ]),
              ),
              const SizedBox(height: 8),
              Text(
                article['title'] as String? ?? '',
                style: const TextStyle(
                  fontSize: 22,
                  fontWeight: FontWeight.w700,
                  height: 1.3,
                ),
              ),
              const SizedBox(height: 14),
              Text(
                article['summary'] as String? ?? '',
                style: const TextStyle(fontSize: 16, height: 1.6),
              ),
              if (Uri.tryParse(article['url'] as String? ?? '') case final url?
                  when url.scheme == 'http' || url.scheme == 'https') ...[
                const SizedBox(height: 24),
                FilledButton.icon(
                  style: FilledButton.styleFrom(
                    minimumSize: const Size.fromHeight(48),
                  ),
                  onPressed: () =>
                      launchUrl(url, mode: LaunchMode.externalApplication),
                  icon: const Icon(LucideIcons.squareArrowOutUpRight),
                  label: Text(t('Open original')),
                ),
              ],
            ],
          ),
        ),
      );

  Widget _notice(String text, {IconData icon = LucideIcons.wifiOff}) => Padding(
    padding: const EdgeInsets.fromLTRB(32, 0, 32, 12),
    child: Row(
      children: [
        Icon(icon, size: 14, color: Nova.amber),
        const SizedBox(width: 6),
        Expanded(
          child: Text(text, style: TextStyle(color: Nova.amber, fontSize: 13)),
        ),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([store, ReminderMisses.shared]),
    builder: (context, _) {
      final snapshot = store.snapshot, life = snapshot?.object('life') ?? {};
      final todos = _rows(life['todos']);
      final feeds =
          (snapshot?.rows('feed') ?? [])
              .where(
                (f) =>
                    f['lifecycle'] == 'active' &&
                    !['dismissed', 'snoozed'].contains(f['user_state']),
              )
              .toList()
            ..sort((a, b) {
              final priority = (b['priority'] as num? ?? 0).compareTo(
                a['priority'] as num? ?? 0,
              );
              return priority != 0
                  ? priority
                  : '${b['created_at'] ?? ''}'.compareTo(
                      '${a['created_at'] ?? ''}',
                    );
            });
      final tasks = (snapshot?.rows('tasks') ?? [])
          .where((t) => activePhases.contains(t['phase']))
          .toList();
      final news = snapshot?.object('news') ?? {};
      final articles = _rows(news[_saved ? 'saved' : 'items']);
      final rows = widget.page == 3 || widget.page == 4
          ? _rows(
              life[_kind == 'goal' ? 'goals' : 'ideas'],
            ).where((r) => r['status'] != 'archived').toList()
          : const <Map<String, dynamic>>[];
      _checkPresented();
      return Scaffold(
        backgroundColor: Colors.transparent,
        floatingActionButton: widget.page >= 2 && widget.page <= 3
            ? Padding(
                // Clear of a bar the page extends beneath; Scaffold already
                // keeps the button above the system inset.
                padding: EdgeInsets.only(
                  bottom: math.max(
                    0,
                    MediaQuery.paddingOf(context).bottom -
                        MediaQuery.viewPaddingOf(context).bottom,
                  ),
                ),
                child: novaGlassAvailable
                    ? GlassFab(
                        tooltip: t('New $_kind'),
                        onPressed: store.available ? _create : null,
                        icon: LucideIcons.plus,
                      )
                    : FloatingActionButton(
                        // The Goals tab stays mounted beside other tabs'
                        // buttons.
                        heroTag: null,
                        tooltip: t('New $_kind'),
                        onPressed: store.available ? _create : null,
                        backgroundColor: store.available
                            ? Nova.accent
                            : Nova.accent.withValues(alpha: .25),
                        child: const Icon(LucideIcons.plus, size: 26),
                      ),
              )
            : null,
        body: NotificationListener<ScrollNotification>(
          onNotification: (_) {
            _checkPresented();
            return false;
          },
          child: CustomScrollView(
            key: _viewport,
            physics: const AlwaysScrollableScrollPhysics(
              parent: BouncingScrollPhysics(),
            ),
            slivers: [
              // Pulled down from under the status bar: the spinner opens
              // below it, where the old Material one sat.
              CupertinoSliverRefreshControl(
                refreshTriggerPullDistance:
                    100 + MediaQuery.paddingOf(context).top,
                refreshIndicatorExtent: 60 + MediaQuery.paddingOf(context).top,
                builder: (context, mode, pulled, trigger, extent) => Padding(
                  padding: EdgeInsets.only(
                    top: MediaQuery.paddingOf(context).top,
                  ),
                  child: CupertinoSliverRefreshControl.buildRefreshIndicator(
                    context,
                    mode,
                    pulled,
                    trigger,
                    extent,
                  ),
                ),
                onRefresh: () async {
                  if (widget.page == 1) {
                    await _runNews(() => store.command('news.refresh'));
                  } else {
                    store.refresh(force: true);
                  }
                },
              ),
              SliverPadding(
                padding: EdgeInsets.only(
                  top: 4 + MediaQuery.paddingOf(context).top,
                  bottom: 104 + MediaQuery.paddingOf(context).bottom,
                ),
                sliver: SliverList(
                  delegate: SliverChildListDelegate([
                    // The news page draws its own header, with its controls.
                    if (widget.showHeading && widget.page != 1)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(20, 4, 20, 12),
                        child: Text(
                          t(
                            const [
                              'Reminders',
                              'Feeds',
                              'Todos',
                              'Ideas',
                              'Goals',
                              'Profile',
                            ][widget.page],
                          ),
                          style: const TextStyle(
                            fontSize: 28,
                            fontWeight: FontWeight.w700,
                            letterSpacing: -.5,
                          ),
                        ),
                      ),
                    // The news page shows these under its own header.
                    if (!store.available && widget.page != 1)
                      _notice(
                        t('Offline · cached data. Reconnect to make changes.'),
                      ),
                    if (store.error != null && widget.page != 1)
                      _notice(store.error!, icon: LucideIcons.circleAlert),
                    if (widget.page == 0 &&
                        snapshot?.object('capabilities')['schedules'] ==
                            true) ...[
                      Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 12,
                        ),
                        child: SegmentedButton<bool>(
                          segments: [
                            ButtonSegment(
                              value: false,
                              label: Text(t('Tasks')),
                            ),
                            ButtonSegment(
                              value: true,
                              label: Text(t('Scheduled tasks')),
                            ),
                          ],
                          selected: {_scheduled},
                          onSelectionChanged: (value) =>
                              setState(() => _scheduled = value.first),
                        ),
                      ),
                      if (_scheduled)
                        ScheduledTasksPage(
                          store: store,
                          language: widget.language,
                          embedded: true,
                          onOpenConversation: widget.onOpenConversation,
                          onOpenTask: (id) async {
                            final task =
                                store.snapshot
                                    ?.rows('tasks')
                                    .where((row) => row['id'] == id)
                                    .firstOrNull ??
                                Map<String, dynamic>.from(
                                  await store.command('tasks.get', {
                                    'task_id': id,
                                  }),
                                );
                            if (context.mounted) {
                              await showTaskSheet(
                                context,
                                store,
                                task,
                                onOpenConversation: widget.onOpenConversation,
                                language: widget.language,
                              );
                            }
                          },
                        ),
                    ],
                    if (widget.page == 0 &&
                        !(_scheduled &&
                            snapshot?.object('capabilities')['schedules'] ==
                                true)) ...[
                      if (tasks.isNotEmpty)
                        NovaSection(
                          header: t('In progress'),
                          children: tasks.map(_task).toList(),
                        ),
                      if (feeds.isEmpty)
                        EmptyNote(
                          t('No active reminders'),
                          icon: LucideIcons.bell,
                        ),
                      ...feeds.map(_feed),
                    ],
                    if (widget.page == 1) ..._newsPage(news, articles),
                    if (widget.page == 2) ...[
                      ..._todoGroups(todos),
                      ..._suggestions(
                        'todos',
                        todos.any((t) => t['status'] != 'cancelled'),
                      ),
                    ],
                    if (widget.page == 3) ...[
                      if (rows.isNotEmpty)
                        NovaSection(children: rows.map(_item).toList()),
                      ..._suggestions('ideas', rows.isNotEmpty),
                      if (widget.onSharedIdea case final onSend?)
                        SharedIdeaSuggestions(
                          language: widget.language,
                          onSend: onSend,
                        ),
                    ],
                    if (widget.page == 4) ...[
                      ..._goals(rows, todos),
                      ..._suggestions('goals', rows.isNotEmpty, goals: rows),
                    ],
                  ]),
                ),
              ),
            ],
          ),
        ),
      );
    },
  );
}
