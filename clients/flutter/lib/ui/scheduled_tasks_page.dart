import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'home_header.dart' show novaPageBar, novaPageBody;
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'theme.dart';
import '../agent_core/schedule_time.dart';
import '../personal/personal_store.dart';
import '../space/schedule_contract.dart';
import '../protocol/request_id.dart';
import 'schedule_editor.dart';
import 'strings.dart';
import 'motion.dart';
import '../persona/persona.dart' show named;
import 'disclosure.dart';
import 'nova_menu.dart';

String scheduleRuleText(Map<String, dynamic> rule, String language) {
  final days = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
  final repeat = rule['kind'] == 'once'
      ? rule['date']
      : rule['kind'] == 'daily'
      ? tr(language, 'Daily')
      : (rule['weekdays'] as List? ?? [])
            .map((day) => tr(language, days[(day as int) - 1]))
            .join(', ');
  return '$repeat · ${rule['time']} · ${rule['timezone']}';
}

class ScheduledTasksPage extends StatefulWidget {
  const ScheduledTasksPage({
    super.key,
    required this.store,
    this.language = 'en',
    this.embedded = false,
    this.initialId,
    this.onOpenTask,
    this.onOpenConversation,
    this.clock,
  });
  final PersonalStore store;
  final ScheduleClock? clock;
  final String language;
  final bool embedded;
  final String? initialId;
  final Future<void> Function(String)? onOpenTask;
  final VoidCallback? onOpenConversation;
  @override
  State<ScheduledTasksPage> createState() => _ScheduledTasksPageState();
}

class _ScheduledTasksPageState extends State<ScheduledTasksPage> {
  String? selected, error, notice;

  /// A rule just saved, shown as loading until its snapshot arrives.
  String? _expected;
  bool busy = false;
  final requests = <String, Map<String, dynamic>>{};
  String t(String value) => tr(widget.language, value);
  List<Map<String, dynamic>> rows(Object? value) => (value as List? ?? [])
      .whereType<Map>()
      .map((row) => Map<String, dynamic>.from(row))
      .toList();

  // Lists, details, history and presets all come from the Host snapshot the
  // store already holds, so they stay readable while the computer is away.
  Map<String, dynamic> get _schedules =>
      widget.store.snapshot?.object('schedules') ?? {};
  Map<String, dynamic>? get detail => rows(
    _schedules['items'],
  ).where((row) => row['id'] == selected).firstOrNull;
  List<Map<String, dynamic>> get _runs =>
      rows((_schedules['runs'] as Map?)?[selected]);

  @override
  void initState() {
    super.initState();
    widget.store.addListener(_changed);
    selected = widget.initialId;
  }

  @override
  void dispose() {
    widget.store.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  Future<void> _run(Future<void> Function() action) async {
    if (busy || !widget.store.connected) return;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      await action();
    } catch (e) {
      if (mounted) setState(() => error = t(scheduleErrorText(e)));
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<dynamic> _mutation(
    String operation,
    Map<String, dynamic> params,
  ) async {
    final key = '$operation:${params['id'] ?? params['run_id']}';
    final pending = requests.putIfAbsent(
      key,
      () => {'id': requestId(), 'params': jsonDecode(jsonEncode(params))},
    );
    try {
      final result = await widget.store.commandWithRequestId(
        'schedules.$operation',
        Map<String, dynamic>.from(pending['params']),
        pending['id'],
      );
      requests.remove(key);
      return result;
    } catch (e) {
      if (e is PersonalCommandError && scheduleFinalErrors.contains(e.code)) {
        requests.remove(key);
      } else {
        widget.store.refresh(force: true);
      }
      rethrow;
    }
  }

  void _load(String id) {
    if (mounted) setState(() => selected = id);
  }

  Future<void> _editor([Map<String, dynamic>? value]) async {
    await showNovaSheet<void>(
      context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (sheet) => SizedBox(
        height: MediaQuery.sizeOf(sheet).height * .91,
        child: ScheduleEditor(
          store: widget.store,
          value: value ?? {},
          language: widget.language,
          clock: widget.clock,
          // The receipt carries the id; the rule itself arrives with the
          // snapshot the Host sends right after it.
          onSaved: (saved) {
            Navigator.pop(sheet);
            _expected = saved['id'] as String;
            _load(_expected!);
          },
        ),
      ),
    );
  }

  Widget _button(
    String text,
    Future<void> Function() action, {
    IconData? icon,
    bool enabled = true,
    bool requiresConnection = true,
  }) => OutlinedButton.icon(
    onPressed:
        busy || (requiresConnection && !widget.store.connected) || !enabled
        ? null
        : () => _run(action),
    icon: Icon(icon ?? LucideIcons.chevronRight, size: 18),
    label: Text(t(text)),
  );
  Widget _card(Widget child, {Color? accent}) {
    final colors = Theme.of(context).colorScheme;
    return Container(
      margin: const EdgeInsets.only(bottom: 14),
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: colors.outlineVariant.withValues(alpha: .5)),
        gradient: accent == null
            ? null
            : LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [
                  accent.withValues(alpha: .12),
                  colors.surfaceContainerLow,
                ],
              ),
        color: accent == null ? colors.surfaceContainerLow : null,
      ),
      child: child,
    );
  }

  Widget _list() {
    final colors = Theme.of(context).colorScheme,
        items = rows(_schedules['items']),
        presets = rows(_schedules['presets']);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          named(t('Let NearSide take it from here')),
          style: Theme.of(
            context,
          ).textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w600),
        ),
        const SizedBox(height: 8),
        Text(
          t('Set a regular time for reviews and follow-ups.'),
          style: TextStyle(color: colors.onSurfaceVariant, height: 1.6),
        ),
        const SizedBox(height: 16),
        FilledButton.icon(
          onPressed: widget.store.connected ? () => _editor() : null,
          icon: const Icon(LucideIcons.plus),
          label: Text(t('Create schedule')),
        ),
        const SizedBox(height: 22),
        if (items.isEmpty)
          _card(
            Column(
              children: [
                Icon(LucideIcons.clock, size: 34, color: colors.primary),
                const SizedBox(height: 12),
                Text(
                  t('Choose a suggested task, or create your own schedule.'),
                ),
              ],
            ),
          ),
        for (final item in items)
          _card(
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(
                      LucideIcons.clock,
                      color: item['enabled'] == true
                          ? colors.primary
                          : colors.onSurfaceVariant,
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        item['title'] as String,
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Text(
                  scheduleRuleText(
                    Map<String, dynamic>.from(item['rule']),
                    widget.language,
                  ),
                  style: TextStyle(
                    color: colors.onSurfaceVariant,
                    fontSize: 12,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  item['spent'] == true
                      ? t('Ran once · finished')
                      : item['enabled'] == true
                      ? '${t('Next run')}: ${item['next_slot']?['local_date'] ?? '—'} ${item['next_slot']?['local_time'] ?? ''}'
                      : t('Paused'),
                ),
                _button('View', () async => _load(item['id'] as String)),
              ],
            ),
          ),
        const SizedBox(height: 10),
        Text(
          t('Suggested tasks'),
          style: Theme.of(context).textTheme.titleMedium,
        ),
        const SizedBox(height: 14),
        for (final (index, preset) in presets.indexed)
          _card(
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(
                  index == 0 ? LucideIcons.listChecks : LucideIcons.columns3,
                  color: index == 0 ? colors.primary : Nova.voice,
                ),
                const SizedBox(height: 12),
                Text(
                  widget.language == 'zh'
                      ? preset['input']['title']
                      : t(preset['input']['title']),
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                const SizedBox(height: 8),
                Text(
                  widget.language == 'zh'
                      ? preset['description']
                      : t(preset['description']),
                  style: TextStyle(color: colors.onSurfaceVariant, height: 1.7),
                ),
                const SizedBox(height: 12),
                Text(
                  scheduleRuleText(
                    Map<String, dynamic>.from(preset['input']['rule']),
                    widget.language,
                  ),
                  style: TextStyle(
                    color: colors.onSurfaceVariant,
                    fontSize: 12,
                  ),
                ),
                const SizedBox(height: 10),
                _button(
                  'Set up task',
                  () => _editor(Map<String, dynamic>.from(preset['input'])),
                  icon: LucideIcons.plus,
                ),
              ],
            ),
            accent: index == 0 ? colors.primary : Nova.voice,
          ),
        Text(
          t('Runs while your computer is on. Your phone can be closed.'),
          style: TextStyle(
            color: colors.onSurfaceVariant,
            fontSize: 12,
            height: 1.7,
          ),
        ),
      ],
    );
  }

  Widget _detail() {
    final item = detail;
    if (item == null) {
      // A rule saved a moment ago appears with the next snapshot; any other
      // missing rule was deleted, here or on another device.
      final waiting = selected == _expected;
      return Column(
        children: [
          _button('All schedules', () async {
            setState(() => selected = null);
          }, requiresConnection: false),
          const SizedBox(height: 12),
          if (waiting && error == null) const CircularProgressIndicator(),
          const SizedBox(height: 12),
          Text(
            t(
              waiting
                  ? 'Waiting for your computer…'
                  : 'This schedule no longer exists.',
            ),
          ),
          if (waiting)
            _button('Refresh history', () async {
              widget.store.refresh(force: true);
            }, icon: LucideIcons.rotateCw),
        ],
      );
    }
    if (_expected == selected) _expected = null;
    final snapshot = widget.store.snapshot,
        colors = Theme.of(context).colorScheme,
        current = item,
        history = _runs;
    final run = history.where((row) => row['stage'] != 'terminal').firstOrNull;
    final tasks = snapshot?.rows('tasks') ?? const <Map<String, dynamic>>[];
    final task = tasks.where((row) => row['id'] == run?['task_id']).firstOrNull;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Align(
          alignment: Alignment.centerLeft,
          child: _button(
            'All schedules',
            () async {
              setState(() {
                selected = null;
                notice = null;
              });
            },
            icon: LucideIcons.chevronLeft,
            requiresConnection: false,
          ),
        ),
        const SizedBox(height: 14),
        Text(
          item['title'] as String,
          style: Theme.of(context).textTheme.headlineSmall,
        ),
        const SizedBox(height: 10),
        Text(
          scheduleRuleText(
            Map<String, dynamic>.from(item['rule']),
            widget.language,
          ),
          style: TextStyle(color: colors.onSurfaceVariant),
        ),
        const SizedBox(height: 14),
        Text(item['goal'] as String, style: const TextStyle(height: 1.7)),
        const SizedBox(height: 14),
        Text(
          current['spent'] == true
              ? t('Ran once · finished')
              : current['enabled'] == true
              ? '${t('Next run')}: ${current['next_slot']?['local_date'] ?? '—'} ${current['next_slot']?['local_time'] ?? ''}'
              : t('Paused · Active runs continue'),
        ),
        if (item['partial'] == true)
          Text(
            t(
              'Too long to show in full. Open your computer to read or edit it.',
            ),
            style: TextStyle(color: colors.onSurfaceVariant, fontSize: 12),
          ),
        Wrap(
          spacing: 8,
          children: [
            _button(
              'Edit',
              () => _editor(Map<String, dynamic>.from(item)),
              enabled: item['partial'] != true,
              icon: LucideIcons.pencil,
            ),
            _button(
              current['enabled'] == true ? 'Pause schedule' : 'Resume schedule',
              () async {
                await _mutation(
                  current['enabled'] == true ? 'pause' : 'resume',
                  {'id': selected, 'expected_revision': current['revision']},
                );
              },
              icon: current['enabled'] == true
                  ? LucideIcons.pause
                  : LucideIcons.play,
            ),
            _button(
              'Run now',
              () async {
                await _mutation('run_now', {
                  'id': selected,
                  'expected_revision': current['revision'],
                });
                if (mounted) {
                  setState(
                    () => notice = named(
                      'NearSide is working. The result will appear here when ready.',
                    ),
                  );
                }
              },
              enabled: run == null,
              icon: LucideIcons.circlePlay,
            ),
            // Task pages need the task record; a Space snapshot has none.
            if (task != null)
              _button('View active task', () async {
                await widget.onOpenTask?.call(task['id'] as String);
              }),
            if (task != null)
              _button('Stop active task', () async {
                await widget.store.command('tasks.cancel', {
                  'task_id': task['id'],
                  'control_revision': task['control_revision'],
                  'goal_revision': task['goal_revision'],
                });
              }, icon: LucideIcons.circleStop),
          ],
        ),
        NovaDisclosure(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          title: Text(t('Success criteria')),
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final text in item['acceptance'] as List)
              ListTile(title: Text(text as String)),
          ],
        ),
        const SizedBox(height: 14),
        Row(
          children: [
            Expanded(
              child: Text(
                t('Run history'),
                style: Theme.of(context).textTheme.titleMedium,
              ),
            ),
            IconButton(
              tooltip: t('Refresh history'),
              onPressed: busy || !widget.store.connected
                  ? null
                  : () => widget.store.refresh(force: true),
              icon: const Icon(LucideIcons.rotateCw),
            ),
          ],
        ),
        if (history.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 20),
            child: Text(
              t('No results yet. Try running this task now.'),
              style: TextStyle(color: colors.onSurfaceVariant),
            ),
          ),
        for (final entry in history)
          _card(
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '${entry['slot']?['local_date'] ?? entry['claimed_at']} · ${t('phase:${entry['summary']?['outcome'] ?? 'running'}')}',
                  style: TextStyle(
                    color: colors.onSurfaceVariant,
                    fontSize: 12,
                  ),
                ),
                const SizedBox(height: 10),
                SelectableText(
                  entry['summary'] == null
                      ? t('Preparing result…')
                      : '${entry['summary']['text']}${entry['summary']['truncated'] == true ? '…' : ''}',
                  style: const TextStyle(height: 1.7),
                ),
                Wrap(
                  spacing: 8,
                  children: [
                    if (tasks.any((row) => row['id'] == entry['task_id']))
                      _button('View task', () async {
                        await widget.onOpenTask?.call(entry['task_id']);
                      }),
                    if (entry['summary']?['outcome'] == 'completed')
                      _button('Save as an item', () => _adopt(entry)),
                  ],
                ),
              ],
            ),
          ),
        if (history.length >= scheduleSnapshotRuns)
          Text(
            t('Showing the latest runs. Earlier ones are on your computer.'),
            style: TextStyle(color: colors.onSurfaceVariant, fontSize: 12),
          ),
        if (notice != null)
          Semantics(liveRegion: true, child: Text(t(notice!))),
        const SizedBox(height: 20),
        NovaDisclosure(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          childrenPadding: const EdgeInsets.symmetric(horizontal: 16),
          crossAxisAlignment: CrossAxisAlignment.center,
          title: Text(
            t('Delete schedule'),
            style: TextStyle(color: colors.error),
          ),
          children: [
            Text(t('Existing tasks and results are kept.')),
            _button('Confirm deletion', () async {
              await _mutation('delete', {
                'id': selected,
                'expected_revision': current['revision'],
              });
              if (mounted) setState(() => selected = null);
            }, icon: LucideIcons.trash2),
          ],
        ),
      ],
    );
  }

  Future<void> _adopt(Map<String, dynamic> run) async {
    final title = TextEditingController(text: detail!['title']),
        note = TextEditingController(
          text: (run['summary']['text'] as String).substring(
            0,
            (run['summary']['text'] as String).length.clamp(0, 4000),
          ),
        );
    String kind = 'todo';
    String? goal, issue;
    bool saving = false;
    final goals = widget.store.snapshot?.object('life')['goals'] as List? ?? [];
    await showNovaSheet<void>(
      context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (sheet) => StatefulBuilder(
        builder: (sheet, setSheet) => SingleChildScrollView(
          padding: EdgeInsets.fromLTRB(
            22,
            22,
            22,
            MediaQuery.viewInsetsOf(sheet).bottom + 22,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                t('Save as a personal item'),
                style: Theme.of(sheet).textTheme.titleLarge,
              ),
              const SizedBox(height: 18),
              NovaMenuField<String>(
                value: kind,
                keyPrefix: 'schedule.adopt.kind',
                items: [
                  NovaMenuItem(value: 'todo', title: t('Todo')),
                  NovaMenuItem(value: 'idea', title: t('Idea')),
                ],
                onChanged: saving ? null : (v) => setSheet(() => kind = v),
                decoration: InputDecoration(labelText: t('Item type')),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: title,
                enabled: !saving,
                maxLength: 200,
                decoration: InputDecoration(labelText: t('Title')),
              ),
              TextField(
                controller: note,
                enabled: !saving,
                maxLength: 4000,
                minLines: 3,
                maxLines: 5,
                decoration: InputDecoration(labelText: t('Note')),
              ),
              NovaMenuField<String?>(
                value: goal,
                keyPrefix: 'schedule.adopt.goal',
                items: [
                  NovaMenuItem(value: null, title: t('No linked goal')),
                  for (final row in goals)
                    NovaMenuItem(
                      value: row['id'] as String,
                      title: row['title'] as String,
                    ),
                ],
                onChanged: saving ? null : (v) => setSheet(() => goal = v),
                decoration: InputDecoration(labelText: t('Link a goal')),
              ),
              if (issue != null)
                Text(
                  issue!,
                  style: TextStyle(color: Theme.of(sheet).colorScheme.error),
                ),
              FilledButton(
                onPressed: saving || !widget.store.connected
                    ? null
                    : () async {
                        setSheet(() => saving = true);
                        try {
                          final linked = goals
                              .where((row) => row['id'] == goal)
                              .firstOrNull;
                          await _mutation('adopt_result', {
                            'run_id': run['run_id'],
                            'kind': kind,
                            'title': title.text,
                            'note': note.text,
                            if (linked != null) ...{
                              'goal_id': linked['id'],
                              'goal_version': linked['version'],
                            },
                          });
                          if (sheet.mounted) Navigator.pop(sheet);
                          if (mounted) {
                            setState(() => notice = 'Saved to personal items');
                          }
                        } catch (e) {
                          if (sheet.mounted) {
                            setSheet(() => issue = t(scheduleErrorText(e)));
                          }
                        } finally {
                          if (sheet.mounted) setSheet(() => saving = false);
                        }
                      },
                child: Text(t('Save item')),
              ),
            ],
          ),
        ),
      ),
    );
    title.dispose();
    note.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final body = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (error != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: Semantics(
              liveRegion: true,
              child: Text(
                error!,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ),
          ),
        selected == null ? _list() : _detail(),
      ],
    );
    if (widget.embedded) {
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        child: body,
      );
    }
    return Scaffold(
      appBar: novaPageBar(
        language: widget.language,
        AppBar(title: Text(t('Scheduled tasks'))),
      ),
      body: novaPageBody(
        SingleChildScrollView(padding: const EdgeInsets.all(20), child: body),
      ),
    );
  }
}
