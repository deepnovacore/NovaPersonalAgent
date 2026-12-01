import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/rendering.dart';
import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/ui/home_header.dart';
import 'package:nova_mobile/ui/home_tab_bar.dart';
import 'package:nova_mobile/ui/settings_page.dart';
import 'package:nova_mobile/ui/pet_avatar.dart';
import 'package:nova_mobile/ui/components.dart';
import 'support/space_client_fixture.dart';
import 'support/fake_audio.dart';
import 'package:nova_mobile/conversation/phone_dictation.dart';
import 'package:nova_mobile/voice/audio_owner.dart';
import 'package:nova_mobile/space/client_state.dart'
    show SpaceClientState, approvalResolveKind;
import 'package:nova_mobile/ui/settings_sheet.dart';
import 'package:nova_mobile/ui/shared_idea_suggestions.dart';
import 'package:nova_mobile/ui/conversation_home.dart';
import 'package:nova_mobile/ui/timeline_page.dart';
import 'package:nova_mobile/ui/timeline_briefs.dart';
import 'package:nova_mobile/ui/workbench_page.dart';
import 'package:nova_mobile/ui/profile/profile_page.dart';
import 'remote_model_settings_backend_test.dart' show fixture;
import 'support/mobile_navigation.dart';

/// Dictation the test drives by hand: it records, transcribes and emits text
/// only when told, so a late transcript can be delivered at any moment.
class _LongMeter extends DictationMeter {
  @override
  Duration get captured => const Duration(seconds: 2);
}

class ScriptedDictation extends PhoneDictation {
  ScriptedDictation(ValueChanged<String> onText)
    : super(
        onText: onText,
        audio: FakeAudio(),
        requestMicrophone: () async => true,
        audioOwner: AudioOwner(),
        readConfiguration: () async => null,
      );
  final _meter = _LongMeter();
  @override
  DictationMeter get meter => _meter;
  @override
  Future<void> begin(String language) async {
    recording = true;
    notifyListeners();
  }

  @override
  Future<void> finish() async {
    recording = false;
    transcribing = true;
    notifyListeners();
  }

  @override
  Future<void> cancel() async {
    recording = false;
    transcribing = false;
    notifyListeners();
  }

  /// Delivers [text] as the ASR result and ends the run.
  void emit(String text) {
    transcribing = false;
    onText(text);
    notifyListeners();
  }
}

/// Settings, through the drawer.
Future<void> openClientSettings(WidgetTester tester) async {
  await tester.tap(find.byKey(const ValueKey('home.menu')));
  await tester.pumpAndSettle();
  await tester.tap(find.byKey(const ValueKey('drawer.settings')));
  await tester.pumpAndSettle();
}

void main() {
  setUpAll(
    () => loadSpaceTestFonts(cjk: Platform.environment['NOVA_CLIENT_CJK_FONT']),
  );
  testWidgets(
    'Timeline contains real dated progress only; task notifications stay in Tasks',
    (tester) async {
      final state = seededState();
      state.snapshot['notifications'] = [
        {'id': 'event', 'title': '任务处理完成', 'body': '来自电脑的真实执行回执'},
      ];
      state.snapshot['timeline_entries'] = [
        for (final day in [1, 2, 3, 4, 5, 6, 7, 8, 9])
          {
            'key': 'p$day',
            'kind': 'timeline',
            'text': '真实进展$day',
            'observed_at':
                '2026-11-${day.toString().padLeft(2, '0')}T10:00:00+08:00',
            'evidence_ids': <String>[],
            'brief': {
              'title': '真实进展$day',
              'facts': [
                {'text': '来自原始时间线'},
              ],
              'next_steps': <Map>[],
            },
          },
      ];
      await pumpClient(
        tester,
        state,
        wrap: (app) => RepaintBoundary(
          key: const ValueKey('client-timeline-preview'),
          child: app,
        ),
      );
      await tester.tap(find.text('时间线'));
      await tester.pumpAndSettle();
      expect(find.text('真实进展9'), findsOneWidget);
      expect(find.text('来自电脑的真实执行回执'), findsNothing);
      expect(find.text('今日简报'), findsNothing);
      expect(find.byType(TimelinePage), findsOneWidget);
      expect(find.byType(TimelineBriefs), findsOneWidget);
      expect(find.text('真实进展1'), findsNothing);
      expect(find.textContaining('原文请在电脑上查看'), findsWidgets);
      expect(find.textContaining('条原文 ›'), findsNothing);
      final previewPath = Platform.environment['NOVA_CLIENT_TIMELINE_PREVIEW'];
      if (previewPath != null && previewPath.isNotEmpty) {
        final boundary = tester.renderObject<RenderRepaintBoundary>(
          find.byKey(const ValueKey('client-timeline-preview')),
        );
        await tester.runAsync(() async {
          final image = await boundary.toImage(pixelRatio: 2);
          try {
            final png = await image.toByteData(format: ui.ImageByteFormat.png);
            final file = File(previewPath);
            await file.parent.create(recursive: true);
            await file.writeAsBytes(png!.buffer.asUint8List(), flush: true);
          } finally {
            image.dispose();
          }
        });
      }
      await tester.scrollUntilVisible(
        find.textContaining('继续查看进展').hitTestable(),
        500,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(find.textContaining('继续查看进展'));
      await tester.pumpAndSettle();
      expect(find.text('真实进展1'), findsOneWidget);
      await tester.tap(find.text('任务'));
      await tester.pumpAndSettle();
      expect(find.byType(ConversationHome), findsOneWidget);
      expect(find.text('来自电脑的真实执行回执'), findsNothing);
      await tester.tap(find.byKey(const ValueKey('home.menu')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('drawer.abilities')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('执行动态'));
      await tester.pumpAndSettle();
      expect(find.text('任务处理完成'), findsOneWidget);
      expect(find.text('来自电脑的真实执行回执'), findsOneWidget);
    },
  );
  testWidgets('pending approval is not presented as an offline Host', (
    tester,
  ) async {
    final state = seededState(online: false)..waitingForApproval = true;
    await pumpClient(tester, state);
    expect(find.textContaining('配对中，等待电脑确认绑定。'), findsOneWidget);
    expect(find.textContaining('电脑不在线 ·'), findsNothing);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(find.byTooltip('复制手机指纹'), findsOneWidget);
    expect(find.text('等电脑那边确认配对…'), findsOneWidget);
  });
  testWidgets(
    'generated Host profile is displayed without replacing editable manual state',
    (tester) async {
      final state = seededState();
      await state.apply({
        'v': 1,
        'type': 'snapshot',
        'snapshot': {
          ...state.snapshot,
          'schema_version': 1,
          'revision': 2,
          'profile': {'about': '', 'version': 0},
          'profile_presentation': {
            'about': '电脑整理的介绍',
            'source': 'current',
            'work': [
              {'title': '当前项目', 'text': '项目进展'},
            ],
            'interests': ['天文摄影'],
          },
        },
      });
      await pumpClient(tester, state);
      await tester.tap(find.text('我的'));
      await tester.pumpAndSettle();
      expect(find.text('电脑整理的介绍'), findsOneWidget);
      await tester.tap(find.text('关于你'));
      await tester.pumpAndSettle();
      expect(find.text('当前项目：项目进展'), findsOneWidget);
      expect(find.text('天文摄影'), findsOneWidget);
      // Read-only on a paired phone: the sheet shows the text, nothing else.
      await tester.tap(find.text('电脑整理的介绍'));
      await tester.pumpAndSettle();
      expect(find.text('改一下'), findsNothing);
      expect(find.text('忘掉这段'), findsNothing);
      expect(find.text('来源'), findsNothing);
      expect(state.snapshot['profile'], {'about': '', 'version': 0});
    },
  );
  testWidgets(
    'structured Host interests and new contract fields are read without breaking older views',
    (tester) async {
      final state = seededState();
      await state.apply({
        'v': 1,
        'type': 'snapshot',
        'snapshot': {
          ...state.snapshot,
          'schema_version': 1,
          'revision': 2,
          'profile': {'about': '', 'version': 0},
          'timeline_opening': '这周整体平稳。',
          'profile_presentation': {
            'about': '电脑整理的介绍',
            'source': 'current',
            'work': [
              {'id': 'w_1', 'title': '当前项目', 'text': '项目进展'},
            ],
            'interests': [
              {'id': 'i_1', 'label': '天文摄影', 'detail': ''},
              {
                'id': 'i_2',
                'label': '读书',
                'detail': '每周记笔记',
                'added_at': '2026-03-02T08:00:00Z',
              },
            ],
            'keywords': [
              {'id': 'k_1', 'text': '摄影'},
            ],
          },
        },
      });
      await pumpClient(tester, state);
      await tester.tap(find.text('我的'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('关于你'));
      await tester.pumpAndSettle();
      expect(find.text('当前项目：项目进展'), findsOneWidget);
      expect(find.text('天文摄影'), findsOneWidget);
      expect(find.text('读书'), findsOneWidget);
      expect(find.text('摄影'), findsOneWidget);
      await tester.tap(find.text('读书'));
      await tester.pumpAndSettle();
      expect(find.textContaining('每周记笔记'), findsOneWidget);
      expect(state.snapshot['timeline_opening'], '这周整体平稳。');
    },
  );
  testWidgets(
    'routine edits stay queued in the background without internal request labels',
    (tester) async {
      final state = seededState();
      await state.enqueue('life.mutate', {
        'op': 'update',
        'kind': 'todo',
        'id': 't1',
        'status': 'done',
      });
      await pumpClient(tester, state);
      await tester.tap(find.text('任务'));
      await tester.pump();
      expect(state.pending, hasLength(1));
      expect(find.textContaining('life.mutate'), findsNothing);
      expect(find.text('等待电脑确认'), findsNothing);
      expect(find.text('待处理请求'), findsNothing);
    },
  );
  testWidgets(
    'conflicts and rejected edits remain actionable with ordinary labels',
    (tester) async {
      final state = seededState();
      await state.enqueue('life.mutate', {
        'op': 'update',
        'kind': 'todo',
        'id': 't1',
        'status': 'done',
      });
      state.pending.single.addAll({
        'status': 'conflict',
        'error': 'internal_version_conflict',
      });
      await pumpClient(tester, state);
      await tester.tap(find.text('任务'));
      await tester.pump();
      expect(find.text('编辑冲突 · 修改已保留'), findsOneWidget);
      expect(find.textContaining('life.mutate'), findsNothing);
      expect(find.textContaining('internal_version_conflict'), findsNothing);
      state.pending.single['status'] = 'rejected';
      state.changed();
      await tester.pump();
      expect(find.text('修改未能保存'), findsOneWidget);
      expect(state.pending, hasLength(1));
    },
  );
  testWidgets('phone-width header: drawer left, pet centred, call right', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await pumpClient(tester, seededState());
    expect(find.byType(NovaHomeHeader), findsOneWidget);
    final pet = find.byKey(const ValueKey('home-pet'));
    expect(tester.getCenter(pet).dx, closeTo(195, 1));
    expect(
      tester.getCenter(find.byKey(const ValueKey('home.menu'))).dx,
      lessThan(100),
    );
    // Only the name under the pet; where the Space runs is in the drawer.
    expect(find.textContaining('电脑在线'), findsNothing);
    // Refresh moved into the drawer, beside switching Space.
    expect(find.byTooltip('刷新'), findsNothing);
    await tester.tap(find.byKey(const ValueKey('home.menu')));
    await tester.pumpAndSettle();
    // Where it runs is the icon before the Space name, read aloud.
    expect(find.textContaining('电脑在线'), findsNothing);
    expect(find.bySemanticsLabel('电脑在线'), findsOneWidget);
    expect(
      tester.widget<Icon>(find.byKey(const ValueKey('drawer.mode'))).icon,
      LucideIcons.monitorSmartphone,
    );
    expect(find.byKey(const ValueKey('drawer.refresh')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
  testWidgets('every Client tab offers the same quick Space switch', (
    tester,
  ) async {
    var switched = 0;
    await pumpClient(tester, seededState(), onSwitchSpace: () => switched++);
    for (final label in ['诺诺', '任务', '时间线', '目标', '我的']) {
      await tester.tap(homeTab(label));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('home.menu')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('drawer.switch_space')));
      await tester.pumpAndSettle();
    }
    expect(switched, 5);
  });

  testWidgets('bottom tabs match the local app: five equal keys', (
    tester,
  ) async {
    await pumpClient(tester, seededState());
    expect(find.byType(NavigationBar), findsNothing);
    final bar = find.byType(BottomAppBarTabs);
    final labels = tester
        .widgetList<Text>(find.descendant(of: bar, matching: find.byType(Text)))
        .map((text) => text.data);
    expect(labels, ['时间线', '任务', '诺诺', '目标', '我的']);
    // The pet sits in the header now.
    expect(
      find.descendant(of: bar, matching: find.byType(PetAvatar)),
      findsNothing,
    );
    expect(tester.widget<BottomAppBarTabs>(bar).tab, HomeTab.chat);
  });

  testWidgets('the first message goes below the opening at once', (
    tester,
  ) async {
    final state = seededState();
    final rows = [...state.messages];
    state
      ..messages.clear()
      ..opening = {
        'opening': {
          'intro': '晚上好。',
          'topics': [
            {'id': 'one', 'text': '聊聊今天'},
          ],
          'index': 0,
        },
      };
    await pumpClient(tester, state);
    final opening = find.byType(NovaOpeningMessage);
    expect(opening, findsOneWidget);
    state.messages.add(rows.first);
    state.changed();
    // One frame, before the place it took is stored.
    await tester.pump(null, EnginePhase.paint);
    void above() => expect(
      tester.getTopLeft(opening).dy,
      lessThan(tester.getTopLeft(find.text('hi?')).dy),
    );
    above();
    await tester.pumpAndSettle();
    expect(state.opening?['before'], 'a');
    above();
  });

  testWidgets('the owner reads the diary its computer wrote', (tester) async {
    final state = seededState();
    await pumpClient(tester, state);
    await tester.tap(find.text('我的'));
    await tester.pumpAndSettle();
    // An older Host, or a device that is not the owner's, sends none.
    expect(find.text('Nova 的日记'), findsNothing);
    await state.apply({
      'v': 1,
      'type': 'snapshot',
      'snapshot': {
        ...state.snapshot,
        'schema_version': 1,
        'revision': 2,
        'owner': true,
        'diaries': [
          {'id': 'd1', 'version': 1, 'day': '2026-11-24', 'text': '我替你松了口气。'},
          {'id': 'broken', 'day': 'someday', 'text': '坏数据'},
          {'id': 'd0', 'version': 1, 'day': '2026-11-23', 'text': '你累坏了。'},
        ],
      },
    });
    await tester.pumpAndSettle();
    expect(find.text('11月24日 周二'), findsOneWidget);
    await tester.tap(find.text('我替你松了口气。'));
    await tester.pumpAndSettle();
    expect(find.text('你累坏了。'), findsOneWidget);
    expect(find.text('坏数据'), findsNothing);
    // The entries live on the computer.
    expect(find.byTooltip('删除日记'), findsNothing);
    // The cached snapshot outlives a revocation; the open page does not show it.
    state.markFailure('device_revoked');
    state.changed();
    await tester.pumpAndSettle();
    expect(find.text('你累坏了。'), findsNothing);
  });

  testWidgets('the pet header is Nova\'s; other tabs get the slim bar', (
    tester,
  ) async {
    await pumpClient(tester, seededState());
    for (final label in ['任务', '时间线', '目标', '我的', '诺诺']) {
      await tester.tap(homeTab(label));
      await tester.pump();
      final home = label == '诺诺';
      expect(find.byType(NovaHomeHeader), home ? findsOneWidget : findsNothing);
      expect(find.byType(NovaPageBar), home ? findsNothing : findsOneWidget);
      expect(find.byKey(const ValueKey('home.menu')), findsOneWidget);
    }
  });

  testWidgets('offline notice appears only on chat and tasks', (tester) async {
    await pumpClient(tester, seededState(online: false));
    expect(find.byType(NovaNotice), findsOneWidget);
    expect(find.textContaining('电脑不在线 · 展示上次缓存'), findsOneWidget);
    expect(find.byType(ListTile), findsNothing);
    await tester.tap(find.text('任务'));
    await tester.pump();
    expect(find.byType(NovaNotice), findsOneWidget);
    await tester.tap(find.text('时间线'));
    await tester.pump();
    expect(find.byType(NovaNotice), findsNothing);
    await tester.tap(find.text('我的'));
    await tester.pump();
    expect(find.byType(NovaNotice), findsNothing);
  });

  testWidgets('online shows no banner at all', (tester) async {
    await pumpClient(tester, seededState());
    expect(find.byType(NovaNotice), findsNothing);
    expect(find.textContaining('电脑在线'), findsNothing);
  });

  testWidgets(
    'Client task tab uses the shared task home without treating Life items as conversations',
    (tester) async {
      await pumpClient(tester, seededState());
      await tester.tap(find.text('任务'));
      await tester.pumpAndSettle();
      expect(find.byType(ConversationHome), findsOneWidget);
      expect(find.text('想专门办的事，放这儿'), findsOneWidget);
      expect(find.text('把空间客户端做漂亮'), findsNothing);
      expect(
        tester
            .widget<FilledButton>(find.widgetWithText(FilledButton, '新建任务'))
            .onPressed,
        isNull,
      );
    },
  );

  testWidgets(
    'a todo uses the shared editor and versioned completion control',
    (tester) async {
      final state = seededState();
      await pumpClient(tester, state);
      await tester.tap(find.text('目标'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('待办'));
      await tester.pumpAndSettle();
      expect(find.byType(WorkbenchPage), findsOneWidget);
      final check = find.byType(RoundCheck).first;
      await tester.tap(check);
      await tester.pumpAndSettle();
      expect(state.pending.single['input'], containsPair('status', 'done'));
      expect(state.pending.single['base_version'], 1);
    },
  );

  testWidgets(
    'Host task metadata uses shared history and plan tasks remain read-only',
    (tester) async {
      final state = seededState();
      await state.apply({
        'v': 1,
        'type': 'snapshot',
        'snapshot': {
          ...state.snapshot,
          'schema_version': 1,
          'revision': 2,
          'conversations': [
            {
              'id': 'topic:1',
              'kind': 'topic',
              'mode': 'chat',
              'title': '远程任务',
              'preview': '远程任务预览',
              'updated_at': '2026-11-01T10:00:00Z',
            },
            {
              'id': 'plan:1',
              'kind': 'chat',
              'mode': 'plan',
              'title': '电脑计划',
              'preview': '计划预览',
              'updated_at': '2026-11-01T09:00:00Z',
            },
          ],
        },
      });
      state.messages.add({
        'id': 'topic-message',
        'conversation_id': 'topic:1',
        'role': 'assistant',
        'text': '此任务的真实回复',
        'status': 'completed',
      });
      await pumpClient(tester, state);
      await tester.tap(find.text('任务'));
      await tester.pumpAndSettle();
      expect(find.byType(ConversationHome), findsOneWidget);
      await tester.tap(find.text('远程任务'));
      await tester.pumpAndSettle();
      expect(find.text('此任务的真实回复'), findsOneWidget);
      expect(find.text('hi?'), findsNothing);
      await tester.tap(find.byTooltip('返回任务'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('电脑计划'));
      await tester.pumpAndSettle();
      expect(find.textContaining('请在电脑上继续处理此任务'), findsOneWidget);
      expect(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.byType(TextField),
        ),
        findsNothing,
      );
      expect(state.pending, isEmpty);
    },
  );

  testWidgets('chat input is disabled with an explanation while offline', (
    tester,
  ) async {
    await pumpClient(tester, seededState(online: false));
    expect(find.text('电脑离线了，连上后再聊'), findsOneWidget);
    // Nothing to send: no send key at all.
    expect(find.byTooltip('发送'), findsNothing);
  });

  testWidgets(
    'settings groups Space, Host and authorisation, and switches Space',
    (tester) async {
      var switched = 0;
      await pumpClient(tester, seededState(), onSwitchSpace: () => switched++);
      await tester.tap(find.text('我的'));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('home.menu')));
      await tester.pumpAndSettle();
      // Time with Nova first; what Nova does is a step below.
      for (final id in ['about_you', 'news', 'abilities']) {
        expect(find.byKey(ValueKey('drawer.$id')), findsOneWidget);
      }
      for (final id in ['activity', 'connectors', 'assistant']) {
        expect(find.byKey(ValueKey('drawer.$id')), findsNothing);
      }
      await tester.tap(find.byKey(const ValueKey('drawer.abilities')));
      await tester.pumpAndSettle();
      for (final label in ['执行动态', '连接器', '助手设置']) {
        expect(find.text(label), findsOneWidget);
      }
      // The rows unfold in place: the drawer is still open.
      await tester.tap(find.byKey(const ValueKey('drawer.settings')));
      await tester.pumpAndSettle();
      expect(find.byType(SettingsGroup), findsAtLeastNWidgets(2));
      // The portrait lives on the Nova card in 我的, not in Settings.
      expect(
        find.descendant(
          of: find.byType(SettingsPage),
          matching: find.text('头像'),
        ),
        findsNothing,
      );
      for (final title in ['模型服务', 'API 密钥', '设备']) {
        expect(
          find.descendant(
            of: find.byType(SettingsPage),
            matching: find.text(title),
          ),
          findsOneWidget,
        );
      }
      expect(find.text('电脑模型密钥'), findsNothing);
      await tester.tap(find.text('设备'));
      await tester.pumpAndSettle();
      expect(find.text('电脑连接'), findsOneWidget);

      // SelectableText carries its own Scrollable; scroll the page list.
      await tester.scrollUntilVisible(
        find.text('手机工具'),
        300,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(find.text('手机工具'));
      await tester.pumpAndSettle();
      expect(find.textContaining('iOS 支持日历读取'), findsOneWidget);
      Navigator.of(tester.element(find.byType(AlertDialog))).pop();
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.text('切换或新建空间'),
        -500,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(find.text('切换或新建空间'));
      await tester.pumpAndSettle();
      expect(switched, 1);
    },
  );

  testWidgets(
    'Client connectors reuse the shared cards and keep phone consent separate',
    (tester) async {
      await pumpClient(tester, seededState());
      await tester.tap(find.byKey(const ValueKey('home.menu')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('drawer.abilities')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('连接器'));
      await tester.pumpAndSettle();
      expect(find.text('飞书'), findsOneWidget);
      expect(find.text('日历与提醒事项'), findsNothing);
      expect(find.text('手动提交内容，管理上传与处理授权。'), findsOneWidget);
      await tester.tap(find.text('手机采集与授权'));
      await tester.pumpAndSettle();
      expect(
        find.descendant(
          of: find.byType(AppBar),
          matching: find.text('手机采集与授权'),
        ),
        findsOneWidget,
      );
      expect(find.text('发送采集输入'), findsOneWidget);
    },
  );

  testWidgets(
    'personal overview opens profile and feeds without connection details',
    (tester) async {
      final state = seededState();
      state.snapshot['profile'] = {'about': '我喜欢徒步', 'version': 2};
      await pumpClient(tester, state);
      await tester.tap(find.text('我的'));
      await tester.pumpAndSettle();
      expect(find.text('我喜欢徒步'), findsOneWidget);
      expect(find.text('电脑连接'), findsNothing);
      await tester.tap(find.text('关于你'));
      await tester.pumpAndSettle();
      expect(find.text('我喜欢徒步'), findsOneWidget);
      expect(find.byType(ProfilePage), findsOneWidget);
      // A paired phone cannot edit the profile.
      await tester.tap(find.text('我喜欢徒步'));
      await tester.pumpAndSettle();
      expect(find.text('改一下'), findsNothing);
      await tester.tapAt(const Offset(20, 20));
      await tester.pumpAndSettle();
      state.snapshot['profile'] = {'about': '电脑更新后的介绍', 'version': 3};
      state.notifyListeners();
      await tester.pump();
      expect(find.text('电脑更新后的介绍'), findsOneWidget);
      await tester.pageBack();
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('资讯'));
      await tester.tap(find.text('资讯'));
      await tester.pumpAndSettle();
      expect(find.text('今日简报'), findsOneWidget);
      expect(find.text('电脑已完成处理'), findsNothing);
      state.snapshot['feed'] = <Map<String, dynamic>>[];
      state.notifyListeners();
      await tester.pump();
      expect(find.text('还没有资讯，我在帮你留意着'), findsOneWidget);
    },
  );

  testWidgets(
    'Client API keys have their own provider-labelled settings page',
    (tester) async {
      final state = seededState();
      state.snapshot.addAll(fixture().snapshot);
      state.snapshot['host_credentials'] = {
        'credentials': [
          {'name': 'DEEPSEEK_API_KEY', 'configured': false},
        ],
      };
      await pumpClient(tester, state);
      await openClientSettings(tester);
      await tester.tap(find.text('API 密钥'));
      await tester.pumpAndSettle();
      expect(find.text('DeepSeek'), findsOneWidget);
      expect(find.text('DEEPSEEK_API_KEY'), findsNothing);
      expect(find.text('对话模型'), findsNothing);
      await tester.tap(find.text('DeepSeek'));
      await tester.pumpAndSettle();
      expect(find.text('DeepSeek API 密钥'), findsOneWidget);
      expect(
        tester.widget<TextField>(find.byType(TextField)).obscureText,
        true,
      );
      await tester.enterText(find.byType(TextField), 'private-key');
      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();
      expect(state.pending.single['kind'], 'secret.put');
      expect(state.pending.single['input'], {
        'name': 'DEEPSEEK_API_KEY',
        'value': 'private-key',
      });
    },
  );

  testWidgets(
    'Client model editor uses the shared form and sends writes to Host',
    (tester) async {
      final state = seededState();
      state.snapshot.addAll(fixture().snapshot);
      await pumpClient(tester, state);
      await openClientSettings(tester);
      await tester.tap(find.text('模型服务'));
      await tester.pumpAndSettle();
      expect(find.text('DeepSeek · current'), findsOneWidget);
      expect(find.text('模型密钥'), findsNothing);
      expect(find.text('API 密钥'), findsNothing);
      await tester.tap(find.text('对话模型'));
      await tester.pumpAndSettle();
      expect(find.text('API 地址'), findsNothing);
      expect(find.text('API 密钥'), findsNothing);
      expect(find.byKey(const ValueKey('model.credentials')), findsNothing);
      final model = find.byWidgetPredicate(
        (w) => w is TextField && w.controller?.text == 'current',
      );
      await tester.enterText(model, 'phone-selected');
      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();
      expect(state.pending, hasLength(1));
      expect(state.pending.single['kind'], 'settings.patch');
      expect(state.pending.single['input'], {
        'method': 'models.configure',
        'params': {
          'expected_version': 7,
          'routes': {
            'conversationText': {
              'provider': 'deepseek',
              'model': 'phone-selected',
            },
          },
        },
      });
      expect(find.textContaining('等待电脑'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('Client pet opens the same Nova page as standalone, portrait '
      'only', (tester) async {
    await pumpClient(tester, seededState());
    expect(find.byType(NovaHomeHeader), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('home.avatar')));
    await tester.pumpAndSettle();
    expect(find.text('定制你的伙伴'), findsOneWidget);
    expect(find.text('换形象'), findsOneWidget);
    // The Host owns the persona: nothing here rewrites it.
    expect(find.byKey(const ValueKey('persona.idea')), findsNothing);
    expect(find.text('导入人设文件'), findsNothing);
  });

  testWidgets('keyboard hides the tab bar like the local app', (tester) async {
    await pumpClient(tester, seededState());
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    addTearDown(tester.view.resetViewInsets);
    await tester.pump();
    expect(find.byType(BottomAppBarTabs), findsNothing);
  });

  Map<String, dynamic> approval(String id, {int? expiresInMs = 60000}) => {
    'id': id,
    'conversation_id': 'chat:main',
    'summary': 'Run npm test in the project',
    'kind': 'command_execution',
    'allowed_decisions': ['accept', 'acceptForSession', 'decline'],
    'expires_at': expiresInMs == null
        ? null
        : DateTime.now().millisecondsSinceEpoch + expiresInMs,
  };

  testWidgets(
    'Host approval card renders from the snapshot and sends approval.resolve',
    (tester) async {
      final state = seededState()
        ..snapshot['owner'] = true
        ..snapshot['pending_approvals'] = [approval('ap1')];
      await pumpClient(tester, state);
      expect(find.text('Run npm test in the project'), findsOneWidget);
      expect(find.text('需要你的确认 · 运行命令'), findsOneWidget);
      // acceptForSession is not offered: the Host only resolves once.
      expect(find.text('允许'), findsOneWidget);
      expect(find.text('拒绝'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('space.approval.ap1.accept')));
      await tester.pump();
      await tester.pump();
      final intent = state.pending.singleWhere(
        (p) => p['kind'] == approvalResolveKind,
      );
      expect(intent['input'], {
        'conversation_id': 'chat:main',
        'approval_id': 'ap1',
        'approved': true,
      });
      // While the decision is in flight the buttons cannot send it twice.
      expect(
        tester
            .widget<FilledButton>(
              find.byKey(const ValueKey('space.approval.ap1.accept')),
            )
            .onPressed,
        isNull,
      );
      await state.apply({
        'v': 1,
        'type': 'receipt',
        'op_id': intent['op_id'],
        'status': 'rejected',
        'error': 'approval_expired',
      });
      await tester.pump();
      expect(find.text('确认已过期，电脑未执行该操作。'), findsOneWidget);
      await tester.pump();
      expect(
        state.pending.where((p) => p['op_id'] == intent['op_id']),
        isEmpty,
      );
    },
  );

  testWidgets('a denied approval reports the Host answer and the card leaves', (
    tester,
  ) async {
    final state = seededState()
      ..snapshot['owner'] = true
      ..snapshot['schema_version'] = 1
      ..snapshot['pending_approvals'] = [approval('ap2')];
    await pumpClient(tester, state);
    await tester.tap(find.byKey(const ValueKey('space.approval.ap2.decline')));
    await tester.pump();
    final intent = state.pending.singleWhere(
      (p) => p['kind'] == approvalResolveKind,
    );
    expect((intent['input'] as Map)['approved'], isFalse);
    await state.apply({
      'v': 1,
      'type': 'receipt',
      'op_id': intent['op_id'],
      'status': 'accepted',
      'snapshot': {
        ...state.snapshot,
        'revision': 99,
        'pending_approvals': <Object>[],
      },
    });
    await tester.pump();
    expect(find.text('已拒绝'), findsOneWidget);
    expect(find.text('Run npm test in the project'), findsNothing);
  });

  testWidgets('an expired approval card cannot be decided', (tester) async {
    final state = seededState()
      ..snapshot['owner'] = true
      ..snapshot['pending_approvals'] = [approval('ap3', expiresInMs: -1000)];
    await pumpClient(tester, state);
    expect(find.text('已过期，电脑不会执行。'), findsOneWidget);
    expect(
      tester
          .widget<FilledButton>(
            find.byKey(const ValueKey('space.approval.ap3.accept')),
          )
          .onPressed,
      isNull,
    );
  });

  testWidgets('task approvals also appear on the tasks tab', (tester) async {
    final state = seededState()
      ..snapshot['owner'] = true
      ..snapshot['pending_approvals'] = [
        {...approval('ap4'), 'conversation_id': 'topic:other'},
      ];
    await pumpClient(tester, state);
    expect(find.text('Run npm test in the project'), findsNothing);
    await tester.tap(find.text('任务').last);
    await tester.pump();
    expect(find.text('Run npm test in the project'), findsOneWidget);
  });

  testWidgets('dictation is wired into the Client Space composer', (
    tester,
  ) async {
    final audio = FakeAudio();
    var asked = 0;
    await pumpClient(
      tester,
      seededState(),
      audio: audio,
      requestMicrophone: () async {
        asked++;
        return false;
      },
    );
    final toggle = find.byKey(const ValueKey('space.dictation.toggle'));
    final mic = find.byKey(const ValueKey('space.dictation.mic'));
    final status = find.byKey(const ValueKey('space.dictation.status'));
    expect(
      find.descendant(
        of: find.ancestor(of: toggle, matching: find.byType(Row)).first,
        matching: find.byType(TextField),
      ),
      findsOneWidget,
    );
    expect(mic, findsNothing);
    await tester.tap(toggle);
    await tester.pump();
    expect(find.byType(TextField), findsNothing);
    await tester.tap(mic);
    await tester.pump(const Duration(milliseconds: 400));
    expect(
      find.descendant(of: status, matching: find.text('按住说话，松开转文字')),
      findsOneWidget,
    );
    final gesture = await tester.startGesture(tester.getCenter(mic));
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pump();
    await tester.pump();
    // Holding the pad starts a dictation run in the composer.
    expect(find.text('松开转文字 · 上滑取消'), findsOneWidget);
    await gesture.up();
    await tester.pump();
    // Releasing before capture began cancels it: no audio, no microphone prompt.
    expect(find.text('松开转文字 · 上滑取消'), findsNothing);
    expect(find.text('说话时间太短'), findsOneWidget);
    expect(audio.startCount, 0);
    expect(asked, 0);
  });

  testWidgets('without audio inputs the composer shows no microphone', (
    tester,
  ) async {
    await pumpClient(tester, seededState());
    expect(find.byKey(const ValueKey('space.dictation.toggle')), findsNothing);
  });

  Future<ScriptedDictation> pumpDictation(
    WidgetTester tester,
    SpaceClientState state,
  ) async {
    late ScriptedDictation dictation;
    await pumpClient(
      tester,
      state,
      createDictation: (onText) => dictation = ScriptedDictation(onText),
    );
    return dictation;
  }

  Future<TestGesture> holdMic(WidgetTester tester) async {
    final mic = find.byKey(const ValueKey('space.dictation.mic'));
    if (mic.evaluate().isEmpty) {
      await tester.tap(find.byKey(const ValueKey('space.dictation.toggle')));
      await tester.pump();
    }
    final gesture = await tester.startGesture(tester.getCenter(mic));
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pump();
    return gesture;
  }

  IconButton sendButton(WidgetTester tester) => tester.widget<IconButton>(
    find.widgetWithIcon(IconButton, LucideIcons.arrowUp),
  );

  testWidgets('Send stays disabled while dictating and a late transcript '
      'never restores sent text', (tester) async {
    final state = seededState();
    final dictation = await pumpDictation(tester, state);
    await tester.enterText(find.byType(TextField), 'draft');
    await tester.pump();
    expect(sendButton(tester).onPressed, isNotNull);
    final gesture = await holdMic(tester);
    expect(dictation.recording, isTrue);
    expect(sendButton(tester).onPressed, isNull, reason: 'recording');
    await gesture.up();
    await tester.pump();
    expect(dictation.transcribing, isTrue);
    expect(sendButton(tester).onPressed, isNull, reason: 'transcribing');
    dictation.emit('spoken words');
    await tester.pump();
    expect(find.text('draft\nspoken words'), findsOneWidget);
    expect(sendButton(tester).onPressed, isNotNull);
    await tester.tap(find.widgetWithIcon(IconButton, LucideIcons.arrowUp));
    await tester.pump();
    await tester.pump();
    final afterSend = tester
        .widget<TextField>(find.byType(TextField))
        .controller!
        .text;
    // A stale ASR callback after sending must not put the old text back.
    dictation.emit('late duplicate');
    await tester.pump();
    final composer = tester
        .widget<TextField>(find.byType(TextField))
        .controller!;
    expect(composer.text, afterSend);
    expect(composer.text, isNot(contains('late duplicate')));
  });

  testWidgets('a draft stays with its conversation and survives the screen', (
    tester,
  ) async {
    final state = seededState()
      ..snapshot['conversations'] = [
        {'id': 'chat:main', 'kind': 'main', 'mode': 'chat'},
        {
          'id': 'topic:a',
          'kind': 'topic',
          'mode': 'chat',
          'title': 'Task A',
          'preview': 'Preview A',
          'updated_at': '2026-11-01T10:00:01Z',
        },
      ];
    String text() =>
        tester.widget<TextField>(find.byType(TextField)).controller!.text;
    final kept = <String, String>{};
    await pumpClient(tester, state, drafts: kept);
    await tester.enterText(find.byType(TextField), 'main draft');
    await tester.tap(find.text('任务').last);
    await tester.pump();
    await tester.tap(find.text('Task A'));
    await tester.pump();
    expect(text(), isEmpty);
    await tester.enterText(find.byType(TextField), 'task draft');
    await tester.tap(find.byTooltip('返回任务'));
    await tester.pump();
    await tester.tap(homeTab('诺诺'));
    await tester.pump();
    expect(text(), 'main draft');
    await tester.pumpWidget(const SizedBox());
    expect(kept, {'chat:main': 'main draft', 'topic:a': 'task draft'});
    await pumpClient(tester, seededState(), drafts: kept);
    expect(text(), 'main draft');
  });

  testWidgets('recent chats sit in the drawer and open in place', (
    tester,
  ) async {
    final state = seededState()
      ..snapshot['conversations'] = [
        {'id': 'chat:main', 'kind': 'main', 'mode': 'chat'},
        {
          'id': 'topic:a',
          'kind': 'topic',
          'mode': 'chat',
          'title': 'Task A',
          'preview': 'Preview A',
          'updated_at': '2026-11-01T10:00:01Z',
        },
        {
          'id': 'plan:b',
          'kind': 'topic',
          'mode': 'plan',
          'title': 'Plan B',
          'preview': 'Preview B',
          'updated_at': '2026-11-01T10:00:02Z',
        },
      ];
    await pumpClient(tester, state);
    await tester.tap(find.byKey(const ValueKey('home.menu')));
    await tester.pumpAndSettle();
    expect(find.text('最近聊过'), findsOneWidget);
    // A plan stays on the computer: the drawer says so instead of opening it.
    await tester.tap(find.byKey(const ValueKey('drawer.recent.plan:b')));
    await tester.pumpAndSettle();
    expect(find.textContaining('请在电脑上继续处理此任务。'), findsOneWidget);
    await tester.tap(find.text('完成'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('home.menu')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('drawer.recent.topic:a')));
    await tester.pumpAndSettle();
    expect(find.byTooltip('返回任务'), findsOneWidget);
  });

  testWidgets('a transcript started in one task never lands in another', (
    tester,
  ) async {
    final state = seededState()
      ..snapshot['conversations'] = [
        {'id': 'chat:main', 'kind': 'main', 'mode': 'chat'},
        {
          'id': 'topic:a',
          'kind': 'topic',
          'mode': 'chat',
          'title': 'Task A',
          'preview': 'Preview A',
          'updated_at': '2026-11-01T10:00:01Z',
        },
        {
          'id': 'topic:b',
          'kind': 'topic',
          'mode': 'chat',
          'title': 'Task B',
          'preview': 'Preview B',
          'updated_at': '2026-11-01T10:00:02Z',
        },
      ];
    final dictation = await pumpDictation(tester, state);
    await tester.tap(find.text('任务').last);
    await tester.pump();
    await tester.tap(find.text('Task A'));
    await tester.pump();
    final gesture = await holdMic(tester);
    await gesture.up();
    await tester.pump();
    expect(dictation.transcribing, isTrue);
    // Leaving A ends its dictation run before B opens.
    await tester.tap(find.byTooltip('返回任务'));
    await tester.pump();
    expect(dictation.busy, isFalse);
    await tester.tap(find.text('Task B'));
    await tester.pump();
    dictation.emit('meant for A');
    await tester.pump();
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      isEmpty,
    );
  });

  testWidgets('32 long approval cards on the tasks tab stay reachable', (
    tester,
  ) async {
    final summary = List.filled(
      12,
      'Run a long verification command',
    ).join(' ');
    final state = seededState()
      ..snapshot['owner'] = true
      ..snapshot['pending_approvals'] = [
        for (var i = 0; i < 32; i++)
          {
            ...approval('bulk$i'),
            'conversation_id': 'topic:$i',
            'summary': '$i $summary',
          },
      ];
    await pumpClient(tester, state);
    await tester.tap(find.text('任务').last);
    await tester.pump();
    expect(tester.takeException(), isNull, reason: 'no overflow');
    final last = find.byKey(const ValueKey('space.approval.bulk31.accept'));
    await tester.scrollUntilVisible(
      last,
      300,
      scrollable: find.descendant(
        of: find.byKey(const ValueKey('space.tasks.approvals')),
        matching: find.byType(Scrollable),
      ),
    );
    await tester.pump();
    await tester.tap(last);
    await tester.pump();
    expect(
      state.pending
          .where((p) => p['kind'] == approvalResolveKind)
          .map((p) => (p['input'] as Map)['approval_id']),
      ['bulk31'],
    );
    expect(tester.takeException(), isNull);
  });
}
