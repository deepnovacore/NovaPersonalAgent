import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:nova_mobile/agent_core/agent_core_host.dart';
import 'package:nova_mobile/conversation/local_chat_panel.dart';
import 'package:nova_mobile/conversation/local_conversation_store.dart';
import 'package:nova_mobile/conversation/proactive_message_view.dart';
import 'package:nova_mobile/ui/components.dart';
import 'package:nova_mobile/ui/theme.dart';

import '../agent_core_test.dart' show MemoryPersistence;
import '../scheduled_agent_runner_test.dart' show FixtureSettings;

Map<String, dynamic> _envelope({
  String kind = 'task_result',
  String urgency = 'normal',
  String type = 'schedule',
  String? why,
  String? group,
  String admission = 'exempt',
}) => {
  'v': 1,
  'kind': kind,
  'source': {'type': type, 'id': 's1', 'title': '晨报'},
  'admission': admission,
  'urgency': urgency,
  'why_now': ?why,
  'group': ?group,
};

class _GatedPersistence extends MemoryPersistence {
  Completer<void>? gate;
  bool fail = false;
  @override
  Future<void> write(String data) async {
    await gate?.future;
    if (fail) throw StateError('disk unavailable');
    await super.write(data);
  }
}

const _like = ValueKey('message.feedback.like');
const _dislike = ValueKey('message.feedback.dislike');
const _regenerate = ValueKey('message.regenerate');

/// Whether the open menu shows [item] as the chosen one.
bool _chosen(ValueKey<String> item) => find
    .descendant(of: find.byKey(item), matching: find.byIcon(LucideIcons.check))
    .evaluate()
    .isNotEmpty;

Future<void> _hold(WidgetTester tester, String text) async {
  await tester.longPress(find.text(text));
  await tester.pumpAndSettle();
}

Future<void> _choose(WidgetTester tester, ValueKey<String> item) async {
  await tester.tap(find.byKey(item));
  await tester.pumpAndSettle();
}

Future<void> _closeMenu(WidgetTester tester) async {
  await tester.tapAt(const Offset(4, 4));
  await tester.pumpAndSettle();
}

Object? _feedback(ConversationStore store, String id) =>
    (store.conversation(ConversationStore.mainId)['messages'] as List)
        .cast<Map>()
        .firstWhere((m) => m['id'] == id)['feedback'];

/// The space under the row of the message reading [text].
double _rowGap(WidgetTester tester, String text) {
  final hold = find
      .ancestor(of: find.text(text), matching: find.byType(MessageHold))
      .first;
  final row = find.ancestor(of: hold, matching: find.byType(Padding)).first;
  return (tester.widget<Padding>(row).padding as EdgeInsets).bottom;
}

const _source = ValueKey('message.proactive.source');
const _open = ValueKey('message.proactive.open');
const _why = ValueKey('message.proactive.why');
const _fold = ValueKey('message.proactive.fold');

final _long = [for (var i = 0; i < 30; i++) 'line $i'].join('\n\n');

/// A system text size that grows small text more than large text.
class _Nonlinear extends TextScaler {
  const _Nonlinear();
  @override
  double scale(double fontSize) => math.min(fontSize * 2, 30);
  @override
  double get textScaleFactor => 2;
}

Future<ConversationStore> _pump(
  WidgetTester tester,
  List<Map<String, dynamic>> messages, {
  Set<String> Function()? scheduleIds,
  ValueChanged<String>? onOpenSchedule,
  ThemeData? theme,
  double height = 800,
  TextScaler? textScaler,
  ValueNotifier<String>? conversation,
  Future<void> Function(ConversationStore store)? prepare,
  MemoryPersistence? persistence,
  bool proactiveSource = true,
}) async {
  tester.view.physicalSize = Size(390, height);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final store = ConversationStore(persistence ?? MemoryPersistence());
  await store.open();
  await store.ensureMain();
  for (final message in messages) {
    await store.append(ConversationStore.mainId, message);
  }
  await prepare?.call(store);
  final host = AgentCoreHost(store: store, settings: FixtureSettings());
  addTearDown(host.dispose);
  final id = conversation ?? ValueNotifier(ConversationStore.mainId);
  await tester.pumpWidget(
    MaterialApp(
      theme: theme,
      builder: textScaler == null
          ? null
          : (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(textScaler: textScaler),
              child: child!,
            ),
      home: Scaffold(
        body: ValueListenableBuilder(
          valueListenable: id,
          builder: (context, id, _) => LocalChatPanel(
            host: host,
            conversationId: id,
            scheduleIds: scheduleIds,
            onOpenSchedule: onOpenSchedule,
            proactiveSource: proactiveSource,
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return store;
}

/// The cut text of the first folding message: the box the fade masks.
Finder get _cut => find
    .descendant(
      of: find
          .ancestor(of: find.byKey(_fold), matching: find.byType(ProactiveFold))
          .first,
      matching: find.byKey(const ValueKey('message.proactive.cut')),
    )
    .first;

void main() {
  testWidgets('the source line and why now show only where the envelope '
      'has them', (tester) async {
    await _pump(tester, [
      {'id': 'u', 'role': 'user', 'content': 'hi'},
      {'id': 'a', 'role': 'assistant', 'content': 'plain reply'},
      {
        'id': 'p1',
        'role': 'assistant',
        'content': 'no reason',
        'proactive': _envelope(),
      },
      {
        'id': 'p2',
        'role': 'assistant',
        'content': 'with reason',
        'proactive': _envelope(
          type: 'calendar',
          why: '30 分钟后开始',
          admission: 'gated',
        ),
      },
    ]);
    expect(find.byKey(_source), findsNWidgets(2));
    // No feedback keys under a message.
    expect(find.text('有用'), findsNothing);
    expect(find.text('没用'), findsNothing);
    // A schedule the user set up names itself; only the gated message
    // NearSide chose to send says 「主动提醒」, where it came from read out only.
    expect(find.text('定时任务：晨报'), findsOneWidget);
    expect(find.text('主动提醒'), findsOneWidget);
    expect(find.text('日历：晨报'), findsNothing);
    // One line of source only: the message says why now itself.
    expect(find.byKey(_why), findsNothing);
    expect(find.text('30 分钟后开始'), findsNothing);
    // Not openable without a schedule this phone has.
    expect(find.byKey(_open), findsNothing);
    // Read aloud with where each came from.
    for (final label in ['定时任务：晨报', '主动提醒，日历：晨报']) {
      expect(
        find.byWidgetPredicate(
          (w) => w is Semantics && w.properties.label == label,
        ),
        findsOneWidget,
      );
    }
  });

  testWidgets('a task conversation shows its result as a plain reply, '
      'without a source line (feedback 12-10)', (tester) async {
    final result = <Map<String, dynamic>>[
      {'id': 'u', 'role': 'user', 'content': '把依赖升级一下'},
      {
        'id': 'task-result:t1',
        'role': 'assistant',
        'content': '依赖都升好了，测试通过。',
        'proactive': {
          'v': 1,
          'kind': 'task_result',
          'source': {'type': 'space_task', 'id': 't1'},
          'admission': 'exempt',
          'urgency': 'low',
        },
      },
    ];
    await _pump(tester, result, proactiveSource: false);
    expect(find.text('依赖都升好了，测试通过。'), findsOneWidget);
    expect(find.byKey(_source), findsNothing);
    expect(find.text('空间任务'), findsNothing);
    // The main chat keeps its line for the same message: an exempt one
    // names its source, not 「主动提醒」.
    await _pump(tester, result);
    expect(find.text('空间任务'), findsOneWidget);
    expect(find.text('主动提醒'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a plain long reply folds too, without source or reason', (
    tester,
  ) async {
    await _pump(tester, [
      {'id': 'u', 'role': 'user', 'content': 'hi'},
      {'id': 'a', 'role': 'assistant', 'content': _long},
    ]);
    for (final key in [_source, _why]) {
      expect(find.byKey(key), findsNothing);
    }
    expect(find.byKey(_fold), findsOneWidget);
    await tester.tap(find.byKey(_fold));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('message.reader')), findsOneWidget);
  });

  testWidgets('a long user message does not fold', (tester) async {
    await _pump(tester, [
      {'id': 'u', 'role': 'user', 'content': _long},
    ], height: 2400);
    expect(find.byKey(_fold), findsNothing);
  });

  testWidgets('a source this phone schedules opens it, also by screen '
      'reader; others do not', (tester) async {
    final opened = <String>[];
    final handle = tester.ensureSemantics();
    await _pump(
      tester,
      [
        {
          'id': 'p1',
          'role': 'assistant',
          'content': 'from a schedule',
          'proactive': _envelope(),
        },
        {
          'id': 'p2',
          'role': 'assistant',
          'content': 'from the news',
          'proactive': _envelope(type: 'news'),
        },
      ],
      scheduleIds: () => {'s1'},
      onOpenSchedule: opened.add,
    );
    expect(find.byKey(_open), findsOneWidget);
    await tester.tap(find.byKey(_open));
    expect(opened, ['s1']);
    // The source is one button a screen reader can activate.
    final node = find.semantics.byLabel('定时任务：晨报');
    expect(node, findsOne);
    final data = node.evaluate().single.getSemanticsData();
    expect(data.hasAction(SemanticsAction.tap), isTrue);
    expect(data.flagsCollection.isButton, isTrue);
    tester.semantics.tap(node);
    await tester.pump();
    expect(opened, ['s1', 's1']);
    handle.dispose();
  });

  testWidgets('a deleted schedule is not openable', (tester) async {
    await _pump(
      tester,
      [
        {
          'id': 'p',
          'role': 'assistant',
          'content': 'from a schedule',
          'proactive': _envelope(),
        },
      ],
      scheduleIds: () => {},
      onOpenSchedule: (_) => fail('opened'),
    );
    expect(find.byKey(_source), findsOneWidget);
    expect(find.byKey(_open), findsNothing);
  });

  testWidgets('a schedule deleted after the line was drawn does not open', (
    tester,
  ) async {
    final ids = {'s1'};
    final opened = <String>[];
    await _pump(
      tester,
      [
        {
          'id': 'p',
          'role': 'assistant',
          'content': 'from a schedule',
          'proactive': _envelope(),
        },
      ],
      scheduleIds: () => {...ids},
      onOpenSchedule: opened.add,
    );
    expect(find.byKey(_open), findsOneWidget);
    ids.clear();
    await tester.tap(find.byKey(_open));
    await tester.pump();
    expect(opened, isEmpty);
    expect(find.byKey(_open), findsNothing);
  });

  testWidgets('schedules are read once per build, not once per message', (
    tester,
  ) async {
    var reads = 0;
    final store = await _pump(
      tester,
      [
        for (var i = 0; i < 5; i++)
          {
            'id': 'p$i',
            'role': 'assistant',
            'content': 'from a schedule $i',
            'proactive': _envelope(),
          },
      ],
      scheduleIds: () {
        reads++;
        return {'s1'};
      },
      onOpenSchedule: (_) {},
    );
    expect(find.byKey(_open), findsNWidgets(5));
    reads = 0;
    // Any store write draws the conversation again.
    await tester.runAsync(() => store.syncEdit((_) {}));
    await tester.pump();
    expect(reads, 1);
  });

  testWidgets('a long proactive message folds and opens full screen', (
    tester,
  ) async {
    await _pump(tester, [
      {
        'id': 'short',
        'role': 'assistant',
        'content': 'short',
        'proactive': _envelope(),
      },
      {
        'id': 'long',
        'role': 'assistant',
        'content': _long,
        'proactive': _envelope(),
      },
    ], height: 2400);
    // Only the long one has the fold, and its key is inside the card.
    expect(find.byKey(_fold), findsOneWidget);
    expect(find.text('查看更多'), findsOneWidget);
    final card = find.ancestor(
      of: find.byKey(_fold),
      matching: find.byKey(const ValueKey('reply.bubble')),
    );
    expect(card, findsOneWidget);
    double height() => tester.getSize(find.byType(ProactiveFold).last).height;
    final folded = height();
    // proactiveFoldLines lines of text: no fewer, no more.
    expect(
      tester.getSize(_cut).height,
      closeTo(16 * 1.6 * proactiveFoldLines, 0.5),
    );
    await tester.tap(find.byKey(_fold));
    await tester.pumpAndSettle();
    // The whole message, on a page of its own with a close key top right.
    final reader = find.byKey(const ValueKey('message.reader'));
    expect(reader, findsOneWidget);
    final close = find.byKey(const ValueKey('message.reader.close'));
    expect(
      tester.getCenter(close).dx,
      greaterThan(tester.getSize(reader).width / 2),
    );
    expect(
      find.descendant(of: reader, matching: find.textContaining('line 29')),
      findsWidgets,
    );
    expect(find.text('收起'), findsNothing);
    await tester.tap(close);
    await tester.pumpAndSettle();
    expect(reader, findsNothing);
    // The card is still folded.
    expect(find.text('查看更多'), findsOneWidget);
    expect(height(), folded);
  });

  testWidgets('the fold is proactiveFoldLines lines of the scaled text', (
    tester,
  ) async {
    const scaler = _Nonlinear();
    await _pump(
      tester,
      [
        {
          'id': 'long',
          'role': 'assistant',
          'content': _long,
          'proactive': _envelope(),
        },
      ],
      height: 2400,
      textScaler: scaler,
    );
    expect(
      tester.getSize(_cut).height,
      closeTo(scaler.scale(16) * 1.6 * proactiveFoldLines, 0.5),
    );
  });

  testWidgets('a long message of one-character lines keeps its key whole', (
    tester,
  ) async {
    await _pump(tester, [
      {
        'id': 'thin',
        'role': 'assistant',
        'content': List.filled(20, '字').join('\n\n'),
        'proactive': _envelope(),
      },
    ], height: 2400);
    expect(tester.takeException(), isNull);
    expect(find.byKey(_fold), findsOneWidget);
    // One line, as wide as its words.
    final key = tester.getSize(find.text('查看更多'));
    expect(key.height, lessThan(15 * 1.5));
    expect(key.width, greaterThan(15 * 3));
  });

  testWidgets('text cut off by the fold is not tapped', (tester) async {
    await _pump(tester, [
      {
        'id': 'long',
        'role': 'assistant',
        'content': _long,
        'proactive': _envelope(),
      },
    ], height: 2400);
    // Under the cut, inside the full text, nothing is hit.
    final cut = tester.renderObject<RenderProxyBox>(_cut).child!;
    final text = (cut as RenderProxyBox).child!;
    final below = Offset(4, cut.size.height + 40);
    expect(text.size.height, greaterThan(below.dy));
    expect(cut.hitTestChildren(BoxHitTestResult(), position: below), isFalse);
  });

  testWidgets('text cut off by the fold is not read aloud on its own', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ProactiveFold(
            onOpen: () {},
            style: const TextStyle(fontSize: 16, height: 1.45),
            language: 'zh',
            card: (text, _) => text,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [for (var i = 0; i < 30; i++) Text('line $i')],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('查看更多'), findsOneWidget);
    expect(find.semantics.byLabel('line 0'), findsOne);
    expect(find.semantics.byLabel('line 29'), findsNothing);
    handle.dispose();
  });

  testWidgets('renders in dark mode', (tester) async {
    Nova.dark = true;
    addTearDown(() => Nova.dark = false);
    await _pump(tester, [
      {
        'id': 'p',
        'role': 'assistant',
        'content': _long,
        'proactive': _envelope(why: '今天下午有雨'),
      },
    ], theme: novaTheme(Brightness.dark));
    expect(tester.takeException(), isNull);
    expect(find.byKey(_fold), findsOneWidget);
  });

  testWidgets('holding a proactive message says whether it helped: chosen, '
      'taken back and changed', (tester) async {
    final store = await _pump(tester, [
      {
        'id': 'p',
        'role': 'assistant',
        'content': 'from a schedule',
        'proactive': _envelope(),
      },
    ]);
    await _hold(tester, 'from a schedule');
    expect(find.text('有用'), findsOneWidget);
    expect(find.text('没用'), findsOneWidget);
    expect(_chosen(_like), isFalse);
    expect(_chosen(_dislike), isFalse);
    // Sent on its own: nothing to regenerate.
    expect(find.byKey(_regenerate), findsNothing);
    await _choose(tester, _like);
    expect(_feedback(store, 'p'), 'like');

    await _hold(tester, 'from a schedule');
    expect(_chosen(_like), isTrue);
    expect(_chosen(_dislike), isFalse);
    // The chosen one again takes it back.
    await _choose(tester, _like);
    expect(_feedback(store, 'p'), isNull);

    await _hold(tester, 'from a schedule');
    expect(_chosen(_like), isFalse);
    await _choose(tester, _like);
    await _hold(tester, 'from a schedule');
    // The other one changes it.
    await _choose(tester, _dislike);
    expect(_feedback(store, 'p'), 'dislike');
    await _hold(tester, 'from a schedule');
    expect(_chosen(_dislike), isTrue);
    expect(_chosen(_like), isFalse);
    await _closeMenu(tester);
  });

  testWidgets('a choice made while the last one is still being written is '
      'dropped', (tester) async {
    final persistence = _GatedPersistence();
    final store = await _pump(tester, [
      {
        'id': 'p',
        'role': 'assistant',
        'content': 'from a schedule',
        'proactive': _envelope(),
      },
    ], persistence: persistence);
    persistence.gate = Completer<void>();
    await _hold(tester, 'from a schedule');
    await _choose(tester, _like);
    // Still persisting: the menu shows nothing chosen, and the next choice
    // is dropped rather than queued behind it.
    await _hold(tester, 'from a schedule');
    await _choose(tester, _dislike);
    persistence.gate!.complete();
    persistence.gate = null;
    await tester.pumpAndSettle();
    expect(_feedback(store, 'p'), 'like');
    // Once written, choices are taken again.
    await _hold(tester, 'from a schedule');
    expect(_chosen(_like), isTrue);
    await _choose(tester, _dislike);
    expect(_feedback(store, 'p'), 'dislike');
  });

  testWidgets('a failed write keeps the stored choice', (tester) async {
    final persistence = _GatedPersistence();
    final store = await _pump(tester, [
      {
        'id': 'p',
        'role': 'assistant',
        'content': 'from a schedule',
        'proactive': _envelope(),
        'feedback': 'like',
      },
    ], persistence: persistence);
    persistence.fail = true;
    await _hold(tester, 'from a schedule');
    await _choose(tester, _dislike);
    expect(tester.takeException(), isNull);
    expect(_feedback(store, 'p'), 'like');
    persistence.fail = false;
    await _hold(tester, 'from a schedule');
    expect(_chosen(_like), isTrue);
    await _choose(tester, _dislike);
    expect(_feedback(store, 'p'), 'dislike');
  });

  testWidgets('a stored feedback that is neither word shows nothing chosen', (
    tester,
  ) async {
    final store = await _pump(
      tester,
      [
        {
          'id': 'p',
          'role': 'assistant',
          'content': 'from a schedule',
          'proactive': _envelope(),
        },
      ],
      // Written past the store's own checks, as an old or foreign row.
      prepare: (store) => store.syncEdit((rows) {
        final messages =
            rows.firstWhere(
                  (r) => r['id'] == ConversationStore.mainId,
                )['messages']
                as List;
        messages.cast<Map>().firstWhere((m) => m['id'] == 'p')['feedback'] =
            'love';
      }),
    );
    expect(_feedback(store, 'p'), 'love');
    await _hold(tester, 'from a schedule');
    expect(tester.takeException(), isNull);
    expect(_chosen(_like), isFalse);
    expect(_chosen(_dislike), isFalse);
    await _choose(tester, _like);
    expect(_feedback(store, 'p'), 'like');
  });

  testWidgets('a quiet progress note and a plain reply offer no feedback', (
    tester,
  ) async {
    await _pump(tester, [
      {'id': 'u', 'role': 'user', 'content': 'hi'},
      {'id': 'a', 'role': 'assistant', 'content': 'plain reply'},
      {
        'id': 'progress',
        'role': 'assistant',
        'content': 'halfway there',
        'proactive': _envelope(kind: 'task_progress', urgency: 'low'),
      },
    ]);
    await _hold(tester, 'halfway there');
    expect(find.text('复制'), findsOneWidget);
    expect(find.byKey(_like), findsNothing);
    expect(find.byKey(_dislike), findsNothing);
    expect(find.byKey(_regenerate), findsNothing);
    await _closeMenu(tester);
    await _hold(tester, 'plain reply');
    expect(find.text('复制'), findsOneWidget);
    expect(find.byKey(_like), findsNothing);
    expect(find.byKey(_dislike), findsNothing);
    await _closeMenu(tester);
  });

  testWidgets('messages of one group sit closer; each keeps its own source '
      'line', (tester) async {
    await _pump(tester, [
      {
        'id': 'a',
        'role': 'assistant',
        'content': 'morning 1',
        'proactive': _envelope(group: 'morning', why: 'a'),
      },
      {
        'id': 'b',
        'role': 'assistant',
        'content': 'morning 2',
        'proactive': _envelope(group: 'morning', why: 'b'),
      },
      {
        'id': 'c',
        'role': 'assistant',
        'content': 'morning 3',
        'proactive': _envelope(group: 'morning', why: 'c'),
      },
      {
        'id': 'd',
        'role': 'assistant',
        'content': 'evening 1',
        'proactive': _envelope(group: 'evening', why: 'd'),
      },
      {
        'id': 'e',
        'role': 'assistant',
        'content': 'loose 1',
        'proactive': _envelope(why: 'e'),
      },
      {
        'id': 'f',
        'role': 'assistant',
        'content': 'loose 2',
        'proactive': _envelope(why: 'f'),
      },
    ]);
    expect(find.byKey(_source), findsNWidgets(6));
    // The space under each row decides how close the next one sits.
    expect(_rowGap(tester, 'morning 1'), 8);
    expect(_rowGap(tester, 'morning 2'), 8);
    // The last of a group, before another group or none.
    expect(_rowGap(tester, 'morning 3'), 16);
    expect(_rowGap(tester, 'evening 1'), 16);
    expect(_rowGap(tester, 'loose 1'), 16);
    // As drawn: one-line messages of the same shape, 8 closer in a group.
    double top(String text) =>
        tester.getTopLeft(find.text(text, findRichText: true)).dy;
    final grouped = top('morning 2') - top('morning 1');
    expect(top('morning 3') - top('morning 2'), grouped);
    expect(top('evening 1') - top('morning 3'), grouped + 8);
    expect(top('loose 1') - top('evening 1'), grouped + 8);
    expect(top('loose 2') - top('loose 1'), grouped + 8);
  });

  testWidgets('a group split by a user message is not drawn together', (
    tester,
  ) async {
    await _pump(tester, [
      {
        'id': 'a',
        'role': 'assistant',
        'content': 'before you wrote',
        'proactive': _envelope(group: 'morning'),
      },
      {'id': 'u', 'role': 'user', 'content': 'hi'},
      {
        'id': 'b',
        'role': 'assistant',
        'content': 'after you wrote',
        'proactive': _envelope(group: 'morning'),
      },
    ]);
    expect(_rowGap(tester, 'before you wrote'), 16);
  });

  testWidgets('a scheduled message has its time above it, however soon it '
      'follows the last turn', (tester) async {
    final at = DateTime.now().toUtc();
    String time(int minutes) =>
        at.add(Duration(minutes: minutes)).toIso8601String();
    await _pump(tester, [
      {'id': 'u', 'role': 'user', 'content': 'hi', 'time': time(0)},
      {'id': 'a', 'role': 'assistant', 'content': 'hello', 'time': time(1)},
      {
        'id': 'p1',
        'role': 'assistant',
        'content': 'calendar note',
        'time': time(2),
        'proactive': _envelope(type: 'calendar'),
      },
      {
        'id': 'p2',
        'role': 'assistant',
        'content': 'quotes',
        'time': time(3),
        'proactive': _envelope(),
      },
    ]);
    // The first message's line, and the scheduled one's; not the calendar's.
    final lines = find.byWidgetPredicate(
      (w) =>
          w.key is ValueKey<String> &&
          (w.key! as ValueKey<String>).value.startsWith('time:'),
    );
    expect(lines, findsNWidgets(2));
  });
}
