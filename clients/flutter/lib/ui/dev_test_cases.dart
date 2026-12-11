import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show AssetManifest, rootBundle;
import 'package:flutter/material.dart' show ScaffoldMessenger, SnackBar;

import '../dev/demo_seed.dart';
import '../agent_core/scheduled_agent_runner.dart';
import '../dev/dev_proactive.dart';
import '../experience/get_started.dart';
import 'nova_notice.dart';
import 'assistant_text.dart';
import '../conversation/proactive_message_view.dart' show showMessageReader;
import 'components.dart';
import 'theme.dart';
import 'motion.dart';
import '../sync/schedule_view.dart' show scheduleNext;

/// Development builds only (`--dart-define=NOVA_DEV_TOOLS=true`, written by
/// `tool/dev_keys.mjs`): a Settings section of one-tap capability checks.
/// Release archives refuse every `NOVA_DEV_` define.
const devToolsEnabled = bool.fromEnvironment('NOVA_DEV_TOOLS');

/// One capability check: a self-contained prompt sent into a fresh chat. The
/// expected tools and preconditions are shown so the tester can compare them
/// with the chat's tool timeline.
class DevCase {
  const DevCase(
    this.id,
    this.category,
    this.zh,
    this.en, {
    required this.tools,
    this.needs,
    this.androidOnly = false,
  });
  final String id, category, zh, en;
  final List<String> tools;
  final (String, String)? needs;
  final bool androidOnly;
}

const devCaseCategories = <String, (String, String)>{
  'file': ('文件', 'Files'),
  'page': ('网页', 'Web page'),
  'shell': ('Shell', 'Shell'),
  'web': ('搜索与抓取', 'Search and fetch'),
  'browser': ('浏览器', 'Browser'),
  'schedule': ('定时任务', 'Schedules'),
  'memory': ('记忆', 'Memory'),
  'life': ('待办', 'To-dos'),
  'calendar': ('日历与提醒', 'Calendar and reminders'),
  'device': ('设备', 'Device'),
  'connector': ('连接器', 'Connectors'),
  'mcp': ('MCP', 'MCP'),
  'phone': ('手机', 'Phone'),
};

const devCases = <DevCase>[
  DevCase(
    'file-roundtrip',
    'file',
    '在 /workspace/dev-test.txt 写三行：alpha、beta、gamma，然后读回来告诉我内容。',
    'Write three lines to /workspace/dev-test.txt: alpha, beta, gamma. Then read it back and tell me what it says.',
    tools: ['file.write', 'file.read'],
  ),
  DevCase(
    'file-edit',
    'file',
    '把 /workspace/dev-test.txt 里的 beta 改成 BETA，再读一遍确认。',
    'In /workspace/dev-test.txt change beta to BETA, then read it again to confirm.',
    tools: ['file.edit', 'file.read'],
    needs: ('先跑上一条写入', 'Run the write case first'),
  ),
  DevCase(
    'page-checklist',
    'page',
    '写一个深色风格的周末 checklist 网页：五个可勾选项，顶部显示完成进度，打开给我看。',
    'Build a dark weekend checklist page with five checkable items and a progress bar at the top, then open it for me.',
    tools: ['file.write', 'file.inspect_html'],
  ),
  DevCase(
    'shell-uname',
    'shell',
    '在本机 Linux 里运行 uname -a 和 python3 --version，把输出原样告诉我。',
    'In the local Linux, run uname -a and python3 --version and tell me the output as is.',
    tools: ['shell.execute'],
  ),
  DevCase(
    'web-search',
    'web',
    '搜一下今天的科技新闻，挑三条给我，带来源。',
    'Search today’s tech news and give me three items with sources.',
    tools: ['web.search'],
  ),
  DevCase(
    'web-fetch',
    'web',
    '读一下 https://example.com 这个网页，用一句话说它写了什么。',
    'Read https://example.com and tell me in one sentence what it says.',
    tools: ['web.fetch'],
  ),
  DevCase(
    'browser-read',
    'browser',
    '用浏览器打开 https://news.ycombinator.com ，告诉我第一条的标题。',
    'Open https://news.ycombinator.com in the browser and tell me the first headline.',
    tools: ['browser.navigate', 'browser.read'],
  ),
  DevCase(
    'browser-handoff',
    'browser',
    '用浏览器打开 https://github.com/login ，到需要输入密码的时候交给我。',
    'Open https://github.com/login in the browser and hand it to me when a password is needed.',
    tools: ['browser.navigate', 'browser.hand_to_user'],
  ),
  DevCase(
    'schedule-create',
    'schedule',
    '每天早上 8 点提醒我喝水。',
    'Remind me to drink water every day at 8 am.',
    tools: ['schedule.create'],
  ),
  DevCase(
    'schedule-list-delete',
    'schedule',
    '列出我现在的定时任务，然后把喝水提醒删掉。',
    'List my schedules, then delete the drink-water reminder.',
    tools: ['schedule.list', 'schedule.delete'],
    needs: ('先跑上一条创建', 'Run the create case first'),
  ),
  DevCase(
    'memory-remember',
    'memory',
    '记住，我对花生过敏。',
    'Remember that I’m allergic to peanuts.',
    tools: ['memory.remember'],
  ),
  DevCase(
    'memory-recall',
    'memory',
    '你还记得我对什么过敏吗？',
    'Do you remember what I’m allergic to?',
    tools: ['memory.recall'],
    needs: ('先跑「记住」', 'Run the remember case first'),
  ),
  DevCase(
    'memory-forget',
    'memory',
    '把我花生过敏这条忘掉吧。',
    'Forget that I’m allergic to peanuts.',
    tools: ['memory.forget'],
    needs: ('先跑「记住」', 'Run the remember case first'),
  ),
  DevCase(
    'life-todo',
    'life',
    '加个待办：周五前寄回快递。然后列出我所有没做完的待办。',
    'Add a to-do: send back the parcel by Friday. Then list all my open to-dos.',
    tools: ['life.create', 'life.list'],
  ),
  DevCase(
    'calendar-list',
    'calendar',
    '我这周日历上有什么安排？',
    'What’s on my calendar this week?',
    tools: ['calendar.list'],
    needs: ('需日历权限', 'Needs calendar access'),
  ),
  DevCase(
    'calendar-save',
    'calendar',
    '帮我在日历上加一条：本周六下午 2 点半，测试日程，一小时。',
    'Add to my calendar: this Saturday 2:30 pm, Test event, one hour.',
    tools: ['calendar.save'],
    needs: ('需日历权限', 'Needs calendar access'),
  ),
  DevCase(
    'reminders-list',
    'calendar',
    '看看我提醒事项里还有哪些没完成。',
    'Which of my Reminders are still open?',
    tools: ['reminders.list'],
    needs: ('需提醒事项权限', 'Needs Reminders access'),
  ),
  DevCase(
    'weather',
    'device',
    '现在外面天气怎么样？',
    'What’s the weather like outside right now?',
    tools: ['weather.now'],
    needs: ('需定位权限', 'Needs location access'),
  ),
  DevCase(
    'photos',
    'device',
    '我最近一个月拍的照片大概都是什么？',
    'What have my photos from the last month mostly been about?',
    tools: ['photos.summary'],
    needs: ('需相册权限', 'Needs photo access'),
  ),
  DevCase(
    'github-read',
    'connector',
    '在 GitHub 上找 flutter/flutter 仓库，读一下它的 README，用两句话介绍。',
    'Find the flutter/flutter repository on GitHub, read its README and sum it up in two sentences.',
    tools: ['github.search', 'github.read'],
    needs: ('需连接 GitHub', 'Needs GitHub connected'),
  ),
  DevCase(
    'notion-search',
    'connector',
    '在我的 Notion 里搜一下最近编辑过的页面，列出标题。',
    'Search my Notion for recently edited pages and list their titles.',
    tools: ['notion.search'],
    needs: ('需连接 Notion', 'Needs Notion connected'),
  ),
  DevCase(
    'mcp-tools',
    'mcp',
    '你现在接了哪些 MCP 工具？挑一个只读的调用一次给我看。',
    'Which MCP tools are connected? Call one read-only tool once to show me.',
    tools: ['mcp.*'],
    needs: ('需添加 MCP 服务', 'Needs an MCP server'),
  ),
  DevCase(
    'phone-number',
    'phone',
    '帮我查一下 12306 客服电话是多少，先别打。',
    'Look up the 12306 customer service number, but don’t call yet.',
    tools: ['phone.find_number'],
    androidOnly: true,
  ),
];

/// Lists [devCases] by category; tapping one hands its prompt to [onRun],
/// which leaves this page and Settings for the new chat.
class DevTestCasesPage extends StatelessWidget {
  const DevTestCasesPage({
    super.key,
    required this.onRun,
    this.seeds,
    this.proactive,
    this.schedules,
    this.language = 'zh',
  });
  final void Function(String prompt) onRun;

  /// This phone's scheduled tasks, each runnable now; null before they open.
  final ScheduledAgentRunner? schedules;

  /// The device asked to write proactive messages now; null when none is
  /// (the section then says why). Absent in tests and unsynced Spaces.
  final DevProactiveOwner? proactive;

  /// Opens a seeded demo Space; absent where Spaces cannot be switched.
  final DemoSeedScope? seeds;
  final String language;
  String t(String zh, String en) => language == 'zh' ? zh : en;

  @override
  Widget build(BuildContext context) {
    final android = defaultTargetPlatform == TargetPlatform.android;
    final cases = devCases.where((c) => android || !c.androidOnly);
    return NovaPage(
      title: t('开发者测试', 'Developer tests'),
      body: ListView(
        padding: const EdgeInsets.only(top: 8, bottom: 32),
        children: [
          if (seeds case final seeds?)
            NovaSection(
              header: t('演示数据', 'Demo data'),
              children: [
                NovaTile(
                  key: const ValueKey('dev-seed-import'),
                  title: t(
                    '从 seed.json 灌入新空间',
                    'Seed a new Space from seed.json',
                  ),
                  subtitle: Text(
                    t(
                      '新建独立空间，写入对话、记忆、待办、作品、定时任务、手机日程及可选时间线/日记后切过去',
                      'Creates a standalone Space with chats, memories, to-dos, artifacts, schedules, phone calendar events, and optional timeline/diary',
                    ),
                    style: TextStyle(color: Nova.tertiary, fontSize: 12),
                  ),
                  onTap: () => unawaited(importDemoSeed(context, seeds, t)),
                ),
                _BundledSeeds(seeds: seeds, t: t),
              ],
            ),
          NovaSection(
            header: t('界面', 'Screens'),
            children: [
              NovaTile(
                key: const ValueKey('dev-preview-getstarted'),
                title: t('预览新手引导', 'Preview Get started'),
                subtitle: Text(
                  t(
                    '每一步都能走，但不建空间、不改形象和设置',
                    'Walk every step; no Space, assistant or setting changes',
                  ),
                  style: TextStyle(color: Nova.tertiary, fontSize: 12),
                ),
                onTap: () => unawaited(previewGetStarted(context, language)),
              ),
            ],
          ),
          DevProactiveSection(owner: proactive, t: t),
          if (schedules case final runner?)
            _ScheduleRunNow(runner: runner, language: language),
          for (final MapEntry(key: category, value: label)
              in devCaseCategories.entries)
            if (cases.any((c) => c.category == category))
              NovaSection(
                header: t(label.$1, label.$2),
                children: [
                  for (final c in cases.where((c) => c.category == category))
                    NovaTile(
                      key: ValueKey('dev-case-${c.id}'),
                      title: t(c.zh, c.en),
                      subtitle: Text(
                        [
                          c.tools.join(' · '),
                          if (c.needs case final needs?) t(needs.$1, needs.$2),
                        ].join('  ·  '),
                        style: TextStyle(color: Nova.tertiary, fontSize: 12),
                      ),
                      onTap: () => onRun(t(c.zh, c.en)),
                    ),
                ],
              ),
        ],
      ),
    );
  }
}

/// The demo seeds a development build carries (tool/dev_seeds.mjs copies
/// them into assets/dev_seeds); empty in any other build. Replaced in tests.
@visibleForTesting
Future<List<String>> Function() bundledDemoSeeds = () async {
  final manifest = await AssetManifest.loadFromAssetBundle(rootBundle);
  return manifest
      .listAssets()
      .where((a) => a.startsWith('assets/dev_seeds/') && a.endsWith('.json'))
      .toList()
    ..sort();
};

/// Reads one bundled seed; replaced in tests.
@visibleForTesting
Future<String> Function(String asset) loadBundledDemoSeed =
    rootBundle.loadString;

/// One tile per bundled seed: the pack's chats, memories and works
/// (docx, pdf, xlsx, html) without picking a file.
class _BundledSeeds extends StatefulWidget {
  const _BundledSeeds({required this.seeds, required this.t});
  final DemoSeedScope seeds;
  final String Function(String zh, String en) t;

  @override
  State<_BundledSeeds> createState() => _BundledSeedsState();
}

class _BundledSeedsState extends State<_BundledSeeds> {
  late final Future<List<String>> _assets = bundledDemoSeeds().catchError(
    (Object _) => const <String>[],
  );

  @override
  Widget build(BuildContext context) => FutureBuilder<List<String>>(
    future: _assets,
    builder: (context, snapshot) {
      final t = widget.t;
      return Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final asset in snapshot.data ?? const <String>[])
            NovaTile(
              key: ValueKey('dev-seed-bundled-$asset'),
              title: t(
                '灌入内置演示：${_pack(asset)}',
                'Seed bundled demo: ${_pack(asset)}',
              ),
              subtitle: Text(
                t(
                  '随开发包打进来的 seed，含作品文件',
                  'Shipped with this dev build, works included',
                ),
                style: TextStyle(color: Nova.tertiary, fontSize: 12),
              ),
              onTap: () => unawaited(
                importDemoSeed(
                  context,
                  widget.seeds,
                  t,
                  read: () => loadBundledDemoSeed(asset),
                ),
              ),
            ),
        ],
      );
    },
  );

  static String _pack(String asset) =>
      asset.substring(asset.lastIndexOf('/') + 1, asset.length - 5);
}

/// Which file the demo import reads; replaced in tests.
@visibleForTesting
Future<String?> Function() pickDemoSeed = () async {
  final file = await FilePicker.pickFile(
    type: FileType.custom,
    allowedExtensions: ['json'],
  );
  final path = file?.path;
  if (path == null) return null;
  final handle = File(path);
  if (await handle.length() > 2 * 1024 * 1024) {
    throw const FormatException('seed_too_large');
  }
  return handle.readAsString();
};

bool _importingDemoSeed = false;

/// Syncs optional calendar events to the system calendar; replaced in tests.
@visibleForTesting
Future<({int created, int skipped, String? error})> Function(
  List<DemoCalendarEvent> events,
)
syncDemoCalendar = syncDemoCalendarEvents;

/// Reads a seed file, compiles it for today and opens it as a new Space.
Future<void> importDemoSeed(
  BuildContext context,
  DemoSeedScope seeds,
  String Function(String zh, String en) t, {
  Future<String?> Function()? read,
}) async {
  if (_importingDemoSeed) return;
  _importingDemoSeed = true;
  try {
    final messenger = ScaffoldMessenger.of(context);
    void tell(String text) =>
        messenger.showSnackBar(SnackBar(content: Text(text)));
    final DemoSeed seed;
    try {
      final raw = await (read ?? pickDemoSeed)();
      if (raw == null) return;
      seed = DemoSeed.compile(
        jsonDecode(raw) as Map<String, dynamic>,
        DateTime.now(),
      );
    } catch (e) {
      tell(t('这个 seed 读不了：$e', 'That seed can’t be read: $e'));
      return;
    }
    try {
      if (!await openDemoSeed(seeds, seed)) return;
    } catch (e) {
      tell(t('灌入失败：$e', 'Seeding failed: $e'));
      return;
    }
    final cal = seed.calendarEvents.isEmpty
        ? (created: 0, skipped: 0, error: null)
        : await syncDemoCalendar(seed.calendarEvents);
    tell(
      [
        [
          t(
            '已打开「${seed.name}」：${seed.turns} 轮对话',
            'Opened “${seed.name}”: ${seed.turns} turns',
          ),
          if (seed.timelineCount > 0)
            t('${seed.timelineCount} 张时间线', '${seed.timelineCount} timeline'),
          if (seed.diaryCount > 0)
            t('${seed.diaryCount} 篇日记', '${seed.diaryCount} diary'),
          if (seed.artifactCount > 0)
            t('${seed.artifactCount} 件作品', '${seed.artifactCount} artifacts'),
          if (seed.scheduleCount > 0)
            t('${seed.scheduleCount} 条定时', '${seed.scheduleCount} schedules'),
          if (cal.created > 0)
            t('${cal.created} 条手机日程', '${cal.created} calendar events'),
          if (cal.skipped > 0)
            t(
              '${cal.skipped} 条日程已存在跳过',
              '${cal.skipped} calendar events already existed',
            ),
        ].join(t('、', ', ')),
        if (cal.error != null)
          t('手机日历未写入（${cal.error}）', 'calendar not written (${cal.error})'),
        if (seed.skipped > 0)
          t(
            '${seed.skipped} 轮还没到时间，没写入',
            '${seed.skipped} later today were left out',
          ),
        if (seed.weekdayMismatch case final day?)
          t('语料按 $day 写，今天不是', 'written for a $day, today isn’t'),
      ].join(t('；', '; ')),
    );
  } finally {
    _importingDemoSeed = false;
  }
}

/// Get started as a new person sees it, with every effect left out: the
/// assistant, its name, the Space and the model choice are all discarded.
Future<void> previewGetStarted(BuildContext context, String language) async {
  String t(String zh, String en) => language == 'zh' ? zh : en;
  final navigator = Navigator.of(context);
  void leave(BuildContext page) {
    if (!page.mounted) return;
    Navigator.of(page).pop();
    NovaFloatingNotice.show(
      context,
      title: t('预览结束，没有改动', 'Preview over; nothing changed'),
    );
  }

  await navigator.push(
    novaRoute<void>(
      fullscreenDialog: true,
      (page) => GetStartedFlow(
        language: language,
        onCreate: (_, _) async {},
        onScanToJoin: () => leave(page),
        onExperienceCode: (_) async => false,
        onApiKey: () => leave(page),
        onLocalModel: () => leave(page),
        onFinish: () => leave(page),
      ),
    ),
  );
}

/// Every scheduled task on this phone, each run once now on tap. The run is
/// recorded under the task's 「每次结果」 like a scheduled one.
class _ScheduleRunNow extends StatefulWidget {
  const _ScheduleRunNow({required this.runner, required this.language});
  final ScheduledAgentRunner runner;
  final String language;

  @override
  State<_ScheduleRunNow> createState() => _ScheduleRunNowState();
}

class _ScheduleRunNowState extends State<_ScheduleRunNow> {
  String t(String zh, String en) => widget.language == 'zh' ? zh : en;
  final _running = <String>{};

  Future<void> _run(Map<String, dynamic> item) async {
    final id = item['id'] as String, title = '${item['title'] ?? item['goal']}';
    setState(() => _running.add(id));
    final overlay = Overlay.of(context, rootOverlay: true);
    // The notices outlive this page: they keep these, never `widget`.
    final runner = widget.runner, language = widget.language;
    String say(String zh, String en) => language == 'zh' ? zh : en;
    NovaFloatingNotice.showIn(
      overlay,
      title: t('开始运行：$title', 'Running: $title'),
    );
    try {
      final runId = await runner.runNow(id);
      final run = runner.repository.run(runId);
      final status = '${run['status']}';
      final answer = await runner.storedResult(runId);
      if (!overlay.mounted) return;
      final full = answer ?? (run['reason'] as String?);
      final shown = full == null ? null : noticeLine(full);
      NovaFloatingNotice.showIn(
        overlay,
        title:
            '$title · ${switch (status) {
              'completed' => say('已完成', 'Done'),
              'failed' => say('没完成', 'Did not finish'),
              'missed' => say('已错过', 'Missed'),
              'outcome_unknown' => say('结果未知', 'Outcome unknown'),
              'waiting_approval' => say('等你确认', 'Waiting for you'),
              'deferred' => say('打开 App 后继续', 'Continues when you open the app'),
              'cancelled' => say('已取消', 'Cancelled'),
              _ => say('处理中', 'In progress'),
            }}',
        detail: shown,
        tone: status == 'completed'
            ? NovaNoticeTone.success
            : NovaNoticeTone.warning,
        duration: const Duration(seconds: 8),
        // The whole result, on a page of its own.
        onTap: full == null || full.trim().isEmpty
            ? null
            : () {
                if (!overlay.mounted) return;
                unawaited(
                  showMessageReader(
                    overlay.context,
                    language: language,
                    child: AssistantText(full),
                  ),
                );
              },
      );
    } catch (e) {
      if (!overlay.mounted) return;
      NovaFloatingNotice.showIn(
        overlay,
        title: say('没有运行：$title', 'Did not run: $title'),
        detail: e is StateError ? e.message : '$e',
        tone: NovaNoticeTone.error,
      );
    } finally {
      if (mounted) setState(() => _running.remove(id));
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.runner.repository,
    builder: (context, _) {
      final items = widget.runner.repository.items;
      return NovaSection(
        header: t('定时任务 · 立即运行', 'Scheduled tasks · run now'),
        children: [
          if (items.isEmpty)
            NovaTile(title: t('还没有定时任务', 'No scheduled tasks yet')),
          for (final item in items)
            NovaTile(
              key: ValueKey('dev-schedule-run:${item['id']}'),
              title: '${item['title'] ?? item['goal']}',
              subtitle: Text(
                _running.contains(item['id'])
                    ? t('运行中…', 'Running…')
                    : t(
                        '下次 ${scheduleNext(item, DateTime.now(), widget.language)} · 点一下立即在这台手机上运行',
                        'Next ${scheduleNext(item, DateTime.now(), widget.language)} · tap to run on this phone now',
                      ),
                style: TextStyle(color: Nova.tertiary, fontSize: 12),
              ),
              onTap: _running.contains(item['id'])
                  ? null
                  : () => unawaited(_run(item)),
            ),
        ],
      );
    },
  );
}
