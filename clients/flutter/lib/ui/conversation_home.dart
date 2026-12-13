import 'package:flutter/cupertino.dart';
import 'assistant_home_page.dart' show NovaPillSegments;
import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import '../agent_core/agent_core_host.dart';
import '../agent_core/agent_workspace.dart';
import '../agent_core/scheduled_agent_runner.dart';
import '../conversation/local_conversation_store.dart';
import 'components.dart';
import 'local_schedules_page.dart';
import '../permissions/system_permissions.dart' show PermissionCoordinator;
import '../sync/schedule_view.dart' show ScheduleSpaceView;
import 'theme.dart';

/// The Tasks tab's sections; schedules are phone-only. What tasks made has
/// its own page, opened from the header's works key.
enum HomeSegment { all, schedules }

/// The Tasks tab's sections, centred under the pet in the header; keys
/// `tasks.<name>`. The same sliding control as the assistant's own page.
Widget homeSegments({
  required HomeSegment segment,
  required ValueChanged<HomeSegment> onSegment,
  String language = 'zh',
}) {
  String t(String zh, String en) => language == 'zh' ? zh : en;
  return SizedBox(
    key: const ValueKey('tasks.segments'),
    width: 200,
    child: NovaPillSegments(
      index: segment.index,
      keyPrefix: 'tasks',
      glass: true,
      names: [for (final value in HomeSegment.values) value.name],
      labels: [t('全部', 'All'), t('定时', 'Scheduled')],
      onChanged: (i) {
        FocusManager.instance.primaryFocus?.unfocus();
        onSegment(HomeSegment.values[i]);
      },
    ),
  );
}

/// Conversation metadata is derived from saved messages; opening the home page
/// never creates an empty conversation or changes the user's stored content.
class ConversationHome extends StatefulWidget {
  const ConversationHome({
    super.key,
    this.host,
    this.conversations,
    this.changes,
    this.showSchedules = true,
    required this.onOpen,
    required this.onNew,
    this.language = 'zh',
    this.activeConversationId,
    this.schedules,
    this.scheduleSpace,
    this.scheduleSpaceChanges,
    this.scheduleRunElsewhere,
    this.scheduleOpenRequest,
    this.permissions,
    this.workspace,
    this.segment,
    this.deviceOf,
    this.deviceName,
    this.deviceIcon,
    this.deviceFilter,
    this.deviceChanges,
  }) : assert(host != null || (conversations != null && changes != null));
  final AgentCoreHost? host;
  final List<Map<String, dynamic>> Function()? conversations;
  final Listenable? changes;

  /// Whether the phone-only segments (schedules and artifacts) are offered.
  final bool showSchedules;
  final ValueChanged<String> onOpen;
  final VoidCallback? onNew;
  final String language;
  final String? activeConversationId;

  /// The app-owned phone scheduler, shared with Settings → Phone schedules.
  /// It stays null until the agent core (and its scheduler) has opened.
  final ScheduledAgentRunner? schedules;
  final ScheduleSpaceView Function()? scheduleSpace;
  final Listenable? scheduleSpaceChanges;

  /// "立即执行" on another device of the Space; null outside one.
  final Future<void> Function(String device, String scheduleId)?
  scheduleRunElsewhere;

  /// A schedule to open in its own page (see
  /// [LocalSchedulesPage.openRequest]).
  final ValueNotifier<String?>? scheduleOpenRequest;
  final PermissionCoordinator? permissions;

  /// The phone agent's files; null until its tools have opened.
  final AgentWorkspace? workspace;

  /// The section, when the shell shows [homeSegments] on its page bar;
  /// otherwise the page shows its own control.
  final HomeSegment? segment;

  /// The other device a conversation's task was handed to (board
  /// cross-device-1206 ②), null when it ran here; and that device's name.
  final String? Function(String conversation)? deviceOf;
  final String Function(String device)? deviceName;
  final IconData Function(String device)? deviceIcon;

  /// Only the tasks of this device: an id, or `''` for this one; null for
  /// all. Asked again on each build, so a device removed since it was picked
  /// stops filtering.
  final String? Function()? deviceFilter;

  /// Fires when the cards, or the devices' names and members, change: the
  /// rows' device names and the filter are read again.
  final Listenable? deviceChanges;

  @override
  State<ConversationHome> createState() => _ConversationHomeState();
}

class _ConversationHomeState extends State<ConversationHome> {
  bool searching = false;
  HomeSegment segment = HomeSegment.all;
  String query = '';
  String t(String zh, String en) => widget.language == 'zh' ? zh : en;

  static String _latestTime(Map<String, dynamic> row) {
    final messages = row['messages'] as List? ?? [];
    return row['updated_at'] as String? ??
        (messages.isEmpty ? '' : (messages.last['time'] as String? ?? ''));
  }

  static String _title(Map<String, dynamic> row, String fallback) {
    // Messages deleted from the chat name and preview nothing.
    final user = shownMessages(
      row,
    ).where((m) => m['role'] == 'user').firstOrNull;
    return row['title'] as String? ?? user?['content'] as String? ?? fallback;
  }

  static String _preview(Map<String, dynamic> row, String fallback) {
    final message = shownMessages(row)
        .where(
          (m) =>
              m['role'] != 'tool' &&
              // A task's hand-over shows as its timeline, never as words.
              m['space_task'] == null &&
              (m['content'] as String).trim().isNotEmpty,
        )
        .lastOrNull;
    return row['preview'] as String? ??
        message?['content'] as String? ??
        fallback;
  }

  static bool _isToday(String? iso) {
    final time = iso == null ? null : DateTime.tryParse(iso)?.toLocal();
    return time != null && DateUtils.isSameDay(time, DateTime.now());
  }

  /// When the task last moved, as compactly as a list of messages says it.
  String _trailingLabel(Map<String, dynamic> row) {
    final at = DateTime.tryParse(_latestTime(row));
    return at == null
        ? ''
        : compactUpdatedTime(at, DateTime.now(), widget.language);
  }

  void _selectSegment(HomeSegment value) {
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() => segment = value);
  }

  HomeSegment get _segment =>
      widget.showSchedules ? (widget.segment ?? segment) : HomeSegment.all;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    // The list is drawn from the store alone. Listening to the host as well
    // rebuilt this page, hidden behind the chat, for every streamed token.
    listenable: Listenable.merge([
      ?widget.host?.store,
      ?widget.changes,
      ?widget.deviceChanges,
      // A schedule made or deleted moves its setup chat.
      ?widget.schedules?.repository,
    ]),
    builder: (context, _) {
      // A schedule's setup chat lives on the schedule's page, unless it is
      // the one open now.
      final setups = {
        for (final item in widget.schedules?.repository.items ?? const [])
          if (item['setup_conversation'] is String) item['setup_conversation'],
      }..remove(widget.activeConversationId);
      // Opening a composer is not yet a conversation in the history.
      // Keep empty records intact, including any active in-memory draft.
      final rows = (widget.host?.store.conversations ?? widget.conversations!())
          .where(
            (row) =>
                row['id'] != ConversationStore.mainId &&
                !setups.contains(row['id']) &&
                ((row['messages'] as List? ?? []).isNotEmpty ||
                    row['preview'] != null ||
                    row['source_todo'] != null ||
                    row['id'] == widget.activeConversationId),
          )
          .toList();
      rows.sort((a, b) => _latestTime(b).compareTo(_latestTime(a)));

      final fallbackTitle = t('新任务', 'New task');
      final fallbackPreview = t('从一句话开始', 'Start with a message');
      final filter = widget.deviceFilter?.call();
      final visible = rows
          .where(
            (row) =>
                (filter == null ||
                    (widget.deviceOf?.call(row['id'] as String) ?? '') ==
                        filter) &&
                '${_title(row, fallbackTitle)} ${_preview(row, fallbackPreview)}'
                    .toLowerCase()
                    .contains(query.toLowerCase()),
          )
          .toList();
      final body = switch (_segment) {
        HomeSegment.all => _tasksBody(rows, visible),
        HomeSegment.schedules => _schedulesBody(),
      };
      // Only the layout below reads the top inset, which glides on every
      // frame of the header changing height: the rows are not sorted and
      // built again for it.
      return Builder(
        builder: (context) => Column(
          children: [
            if (widget.showSchedules && widget.segment == null)
              Padding(
                padding: EdgeInsets.fromLTRB(
                  20,
                  6 + MediaQuery.paddingOf(context).top,
                  20,
                  2,
                ),
                child: CupertinoSlidingSegmentedControl<HomeSegment>(
                  groupValue: segment,
                  backgroundColor: Nova.cell,
                  // Dark sheetCell equals cell, which would hide the selection.
                  thumbColor: Nova.dark ? Nova.separator : Nova.sheetCell,
                  children: {
                    for (final (value, label) in [
                      (HomeSegment.all, t('全部', 'All')),
                      (HomeSegment.schedules, t('定时', 'Scheduled')),
                    ])
                      value: Text(
                        label,
                        style: TextStyle(color: Nova.text, fontSize: 13),
                      ),
                  },
                  onValueChanged: (value) =>
                      _selectSegment(value ?? HomeSegment.all),
                ),
              ),
            Expanded(
              // Below the header floating over the page, unless the segments
              // above already keep the lists clear of it.
              child: _PageMedia(
                data: MediaQuery.of(context),
                child: MediaQuery.removePadding(
                  context: context,
                  removeTop: widget.showSchedules && widget.segment == null,
                  child: body,
                ),
              ),
            ),
          ],
        ),
      );
    },
  );

  Widget _schedulesBody() {
    final runner = widget.schedules;
    if (runner == null) {
      return _notReady(
        LucideIcons.clock,
        t('定时任务尚未就绪', 'Schedules are not ready yet'),
      );
    }
    return SafeArea(
      top: false,
      child: LocalSchedulesPage(
        runner: runner,
        embedded: true,
        conversationOf: (id) {
          final rows =
              widget.host?.store.conversations ?? widget.conversations!();
          return rows.where((row) => row['id'] == id).firstOrNull;
        },
        onOpenConversation: widget.onOpen,
        language: widget.language,
        space: widget.scheduleSpace,
        spaceChanges: widget.scheduleSpaceChanges,
        runElsewhere: widget.scheduleRunElsewhere,
        openRequest: widget.scheduleOpenRequest,
        permissions: widget.permissions,
        deviceFilter: widget.deviceFilter,
      ),
    );
  }

  Widget _notReady(IconData icon, String text) => Center(
    child: Padding(
      padding: const EdgeInsets.all(
        36,
      ).add(EdgeInsets.only(top: MediaQuery.paddingOf(context).top)),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 30, color: Nova.tertiary),
          const SizedBox(height: 10),
          Text(
            text,
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 15, color: Nova.secondary),
          ),
        ],
      ),
    ),
  );

  Widget _tasksBody(
    List<Map<String, dynamic>> rows,
    List<Map<String, dynamic>> visible,
  ) {
    final today = <Map<String, dynamic>>[], earlier = <Map<String, dynamic>>[];
    for (final row in visible) {
      // An active draft has no last message yet; it belongs to today's work.
      final latest = _latestTime(row);
      (latest.isEmpty || _isToday(latest) ? today : earlier).add(row);
    }
    final groups = <Widget>[
      if (today.isNotEmpty) _taskGroup(t('今天', 'Today'), today),
      if (earlier.isNotEmpty) _taskGroup(t('更早', 'Earlier'), earlier),
    ];
    // The insets are read below, in this Builder's context: the rows above
    // are built once per change of the list, not per frame of the header.
    return Builder(
      // The task list keeps the page's own insets, as it always has, also
      // under the segments that took the top inset from their neighbour.
      builder: (context) => MediaQuery(
        data: _PageMedia.of(context) ?? MediaQuery.of(context),
        child: Builder(
          builder: (context) => Column(
            children: [
              if (searching)
                Padding(
                  padding: EdgeInsets.fromLTRB(
                    22,
                    8 + MediaQuery.paddingOf(context).top,
                    22,
                    12,
                  ),
                  child: TextField(
                    autofocus: true,
                    // A tap anywhere else puts the keyboard away.
                    onTapOutside: (_) =>
                        FocusManager.instance.primaryFocus?.unfocus(),
                    onChanged: (value) => setState(() => query = value),
                    decoration: InputDecoration(
                      hintText: t('搜索任务', 'Search tasks'),
                      prefixIcon: const Icon(LucideIcons.search, size: 19),
                    ),
                  ),
                ),
              Expanded(
                child: MediaQuery.removePadding(
                  context: context,
                  removeTop: searching,
                  child: Builder(
                    builder: (context) => rows.isEmpty
                        // Scrolls rather than overflows in a short landscape window.
                        ? LayoutBuilder(
                            builder: (context, box) => SingleChildScrollView(
                              child: ConstrainedBox(
                                constraints: BoxConstraints(
                                  minHeight: box.maxHeight,
                                ),
                                child: Center(
                                  child: Padding(
                                    padding: const EdgeInsets.all(36).add(
                                      EdgeInsets.only(
                                        top: MediaQuery.paddingOf(context).top,
                                      ),
                                    ),
                                    child: Column(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Text(
                                          t(
                                            '想专门办的事，放这儿',
                                            'Things to get done, one at a time',
                                          ),
                                          textAlign: TextAlign.center,
                                          style: const TextStyle(
                                            fontSize: 25,
                                            fontWeight: FontWeight.w500,
                                            letterSpacing: -.5,
                                          ),
                                        ),
                                        const SizedBox(height: 12),
                                        Text(
                                          t(
                                            '从待办中选择一项，或新建任务。',
                                            'Pick a to-do or start a new task.',
                                          ),
                                          textAlign: TextAlign.center,
                                          style: TextStyle(
                                            fontSize: 15,
                                            color: Nova.secondary,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          )
                        : visible.isEmpty
                        ? Padding(
                            padding: EdgeInsets.only(
                              top: MediaQuery.paddingOf(context).top,
                            ),
                            child: Center(
                              child: Text(
                                t('没有找到任务', 'No tasks found'),
                                style: TextStyle(color: Nova.secondary),
                              ),
                            ),
                          )
                        : ListView(
                            padding: EdgeInsets.fromLTRB(
                              0,
                              8 + MediaQuery.paddingOf(context).top,
                              0,
                              24,
                            ),
                            children: groups,
                          ),
                  ),
                ),
              ),
              SafeArea(
                top: false,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(20, 12, 20, 20),
                  child: Row(
                    children: [
                      IconButton(
                        tooltip: t('搜索任务', 'Search tasks'),
                        onPressed: () => setState(() {
                          searching = !searching;
                          query = '';
                        }),
                        icon: Icon(
                          searching ? LucideIcons.x : LucideIcons.search,
                        ),
                      ),
                      const Spacer(),
                      FilledButton.icon(
                        onPressed: widget.onNew,
                        icon: const Icon(LucideIcons.squarePen, size: 19),
                        label: Text(t('新建任务', 'New task')),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _taskGroup(String label, List<Map<String, dynamic>> rows) =>
      NovaSection(
        header: label,
        surface: Nova.cell,
        margin: const EdgeInsets.fromLTRB(16, 0, 16, 12),
        children: [for (final row in rows) _taskRow(row)],
      );

  Widget _taskRow(Map<String, dynamic> row) {
    final device = widget.deviceOf?.call(row['id'] as String);
    final preview = _preview(row, t('从一句话开始', 'Start with a message'));
    // How it is doing: a dot on the icon, its word read out.
    final status = switch (row['delegate_status']) {
      'dispatched' => (t('进行中', 'Running'), Nova.accent),
      'returned' => (t('已结束', 'Finished'), Nova.ok),
      'cancelled' => (t('已停止', 'Stopped'), Nova.tertiary),
      'process_interrupted_unknown' => (t('已中断', 'Interrupted'), Nova.star),
      final String _ => (t('未完成', 'Incomplete'), Nova.star),
      _ => null,
    };
    // Where it came from, or where it runs: a to-do, a task handed over
    // in a call, another device, or a chat of its own.
    final (icon, hue, kind) = row['source_todo'] != null
        ? (LucideIcons.listChecks, Nova.ok, 'todo')
        : row['delegate_status'] is String
        ? (LucideIcons.mic, Nova.voice, 'delegate')
        : device != null
        ? (
            widget.deviceIcon?.call(device) ?? LucideIcons.laptop,
            NovaHue.outside,
            'device',
          )
        : (LucideIcons.messageSquare, Nova.accent, 'chat');
    final time = _trailingLabel(row);
    return NovaTile(
      title: _title(row, t('新任务', 'New task')),
      titleLines: 1,
      // Where it runs, then the latest line.
      subtitle: Row(
        children: [
          if (device != null && kind != 'device') ...[
            Icon(
              widget.deviceIcon?.call(device) ?? LucideIcons.laptop,
              size: 13,
              color: Nova.secondary,
            ),
            const SizedBox(width: 4),
          ],
          Flexible(
            child: Text(
              device == null
                  ? preview
                  : '${widget.deviceName?.call(device) ?? device} · $preview',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ),
      leading: SizedBox.square(
        key: ValueKey('task.icon.$kind'),
        dimension: 40,
        child: Stack(
          clipBehavior: Clip.none,
          children: [
            Container(
              width: 38,
              height: 38,
              decoration: BoxDecoration(
                color: hue.withValues(alpha: Nova.dark ? .18 : .12),
                borderRadius: BorderRadius.circular(13),
              ),
              child: Icon(icon, color: hue, size: 19),
            ),
            if (status case (final label, final color))
              Positioned(
                right: -1,
                bottom: -1,
                child: Semantics(
                  label: label,
                  child: Container(
                    key: const ValueKey('task.status.dot'),
                    width: 13,
                    height: 13,
                    decoration: BoxDecoration(
                      color: color,
                      shape: BoxShape.circle,
                      border: Border.all(color: Nova.cell, width: 2),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
      trailing: time.isEmpty
          ? null
          : Text(
              time,
              style: TextStyle(
                fontSize: 12,
                color: Nova.secondary,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
      onTap: () => widget.onOpen(row['id'] as String),
    );
  }
}

/// When something last moved, compact and by distance: 14:32 today,
/// 昨天, a weekday within the week, 12/5 this year, 2025/12/5 before.
String compactUpdatedTime(DateTime at, DateTime now, String language) {
  final zh = language == 'zh';
  final local = at.toLocal();
  // Calendar days, counted in UTC so a daylight-saving night is still one.
  final day = DateTime.utc(local.year, local.month, local.day);
  final today = DateTime.utc(now.year, now.month, now.day);
  final days = today.difference(day).inDays;
  String two(int n) => n.toString().padLeft(2, '0');
  if (days <= 0) return '${two(local.hour)}:${two(local.minute)}';
  if (days == 1) return zh ? '昨天' : 'Yesterday';
  if (days < 7) {
    const zhDays = ['周一', '周二', '周三', '周四', '周五', '周六', '周日'];
    const enDays = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
    return (zh ? zhDays : enDays)[local.weekday - 1];
  }
  if (local.year == now.year) return '${local.month}/${local.day}';
  return '${local.year}/${local.month}/${local.day}';
}

/// The page's [MediaQuery] as it stood above the segments, for the task list
/// to keep its own insets under them.
class _PageMedia extends InheritedWidget {
  const _PageMedia({required this.data, required super.child});
  final MediaQueryData data;

  static MediaQueryData? of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_PageMedia>()?.data;

  @override
  bool updateShouldNotify(_PageMedia old) => data != old.data;
}
