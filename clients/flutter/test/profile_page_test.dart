import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/conversation/local_conversation_store.dart';
import 'package:nova_mobile/memory/local_memory_store.dart';
import 'package:nova_mobile/ui/pending_delete.dart';
import 'package:nova_mobile/ui/profile/profile_page.dart';
import 'package:nova_mobile/ui/profile/profile_view.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'local_life_test.dart' show MemoryLifePersistence;

Map<String, dynamic> _value() => {
  'available_evidence_ids': ['e1'],
  'entries': [
    {
      'key': 'about',
      'kind': 'profile',
      'text': 'Nova 写的介绍',
      'evidence_ids': ['e1'],
    },
    {
      'key': 'work',
      'kind': 'profile',
      'text': '',
      'evidence_ids': ['e1'],
      'items': [
        {
          'id': 'w1',
          'title': '示例项目',
          'text': '整理接口',
          'refs': ['e1'],
        },
      ],
    },
    {
      'key': 'interests',
      'kind': 'profile',
      'text': '',
      'evidence_ids': ['e1'],
      'items': [
        for (var i = 0; i < 6; i++)
          {
            'id': 'i$i',
            'label': '兴趣$i',
            'detail': '',
            'refs': ['e1'],
            'added_at': '2026-11-0${i + 1}T00:00:00Z',
          },
      ],
    },
  ],
};

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  Future<void> pump(
    WidgetTester tester, {
    required ProfileView view,
    List<ProfileItem>? forgotten,
    List<String>? saved,
    List<ProfileAction>? actions,
    VoidCallback? onChat,
    VoidCallback? onSources,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        home: ProfilePage(
          view: view,
          sourcesFor: (item) => [(meta: '飞书 · 11月20日 · 我', text: '原文一句')],
          onForget: forgotten == null
              ? null
              : (item) async => forgotten.add(item),
          onEditAbout: saved == null ? null : (text) async => saved.add(text),
          onAction: actions?.add,
          onChat: onChat,
          onSources: onSources,
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('one layout; the detail sheet draws only usable buttons', (
    tester,
  ) async {
    final forgotten = <ProfileItem>[];
    await pump(
      tester,
      view: ProfileView.local(value: _value()),
      forgotten: forgotten,
      saved: [],
    );
    expect(find.text('关于你'), findsOneWidget);
    expect(find.text('Nova 写的介绍'), findsOneWidget);
    expect(find.text('示例项目：整理接口'), findsOneWidget);
    // Five interests and a way to the rest.
    expect(find.text('兴趣5'), findsOneWidget);
    expect(find.text('兴趣1'), findsOneWidget);
    expect(find.text('兴趣0'), findsNothing);
    expect(find.byKey(const ValueKey('profile-interests-all')), findsOneWidget);
    // None of the old status lines.
    expect(find.textContaining('来自'), findsNothing);
    expect(find.textContaining('最近成功整理'), findsNothing);

    // The introduction: sources, edit and forget.
    await tester.tap(find.byKey(const ValueKey('profile-hero')));
    await tester.pumpAndSettle();
    expect(find.text('原文一句'), findsOneWidget);
    expect(find.text('NearSide 整理'), findsOneWidget);
    expect(find.text('改一下'), findsOneWidget);
    expect(find.text('忘掉这段'), findsOneWidget);
    await tester.tapAt(const Offset(20, 20));
    await tester.pumpAndSettle();

    // An interest: no edit, forget at the bottom.
    await tester.tap(find.text('兴趣5'));
    await tester.pumpAndSettle();
    expect(find.text('改一下'), findsNothing);
    await tester.tap(find.text('忘掉这段'));
    await tester.pumpAndSettle();
    // Gone at once, with a way back; nothing written yet.
    expect(find.text('兴趣5'), findsNothing);
    expect(find.text('兴趣0'), findsOneWidget);
    expect(find.text('已忘掉“兴趣5”'), findsOneWidget);
    expect(forgotten, isEmpty);
    await tester.tap(find.text('撤销'));
    await tester.pumpAndSettle();
    expect(find.text('兴趣5'), findsOneWidget);
    await tester.pump(const Duration(seconds: 6));
    expect(forgotten, isEmpty);

    // Forget again and let the window pass: written once.
    await tester.tap(find.text('兴趣5'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('忘掉这段'));
    await tester.pumpAndSettle();
    await tester.pump(PendingDelete.defaultWindow);
    await tester.pumpAndSettle();
    expect(forgotten.single.names, ['兴趣5']);
    expect(find.text('兴趣5'), findsNothing);
  });

  testWidgets('a paired phone gets the same page, read-only', (tester) async {
    await pump(
      tester,
      view: ProfileView.space(const {'about': '电脑整理的介绍', 'source': 'current'}),
      forgotten: [],
      saved: [],
    );
    await tester.tap(find.text('电脑整理的介绍'));
    await tester.pumpAndSettle();
    expect(find.text('来源'), findsNothing);
    expect(find.text('改一下'), findsNothing);
    expect(find.text('忘掉这段'), findsNothing);
  });

  testWidgets('editing the introduction can be undone', (tester) async {
    final saved = <String>[];
    await pump(
      tester,
      view: ProfileView.local(value: _value()),
      saved: saved,
    );
    await tester.tap(find.byKey(const ValueKey('profile-hero')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('改一下'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '我自己写的介绍');
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(saved, ['我自己写的介绍']);
    await tester.tap(find.text('撤销'));
    await tester.pumpAndSettle();
    // Back to what was there: Nova's draft, so the typed text is cleared.
    expect(saved, ['我自己写的介绍', '']);
  });

  testWidgets('memories moved off this page; the export keeps them', (
    tester,
  ) async {
    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copied = (call.arguments as Map)['text'] as String;
        }
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    final forgotten = <ProfileItem>[];
    await pump(
      tester,
      view: ProfileView.local(
        value: _value(),
        memory: [
          for (var i = 0; i < 7; i++)
            LocalMemoryEntry(
              id: 'm$i',
              kind: i.isEven ? 'fact' : 'preference',
              text: '记忆$i',
              quote: '原话$i',
              createdAt: DateTime.utc(2026, 11, i + 1),
            ),
        ],
      ),
      forgotten: forgotten,
    );
    // 「Nova 记得的事」 moved to the assistant's own page.
    expect(find.text('Nova 记得的事'), findsNothing);
    expect(find.text('记忆6'), findsNothing);
    expect(find.byKey(const ValueKey('profile-memory-all')), findsNothing);

    await tester.tap(find.byKey(const ValueKey('profile-menu')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('复制为 Markdown'));
    await tester.pumpAndSettle();
    expect(copied, startsWith('# 关于我'));
    expect(copied, contains('- 记忆6'));
    expect(find.text('已复制'), findsOneWidget);
  });

  testWidgets('memories alone leave the page empty, with its guide', (
    tester,
  ) async {
    await pump(
      tester,
      view: ProfileView.local(
        memory: [
          LocalMemoryEntry(
            id: 'm1',
            kind: 'fact',
            text: '住在杭州',
            quote: '',
            createdAt: DateTime.utc(2026, 11, 1),
          ),
        ],
      ),
    );
    expect(find.byKey(const ValueKey('profile-empty')), findsOneWidget);
  });

  testWidgets('one card, one action, only when the user has to act', (
    tester,
  ) async {
    final actions = <ProfileAction>[];
    await pump(
      tester,
      view: ProfileView.local(value: _value(), code: 'source_expired'),
      actions: actions,
    );
    expect(find.byKey(const ValueKey('profile-action')), findsOneWidget);
    await tester.tap(find.text('去连接器'));
    expect(actions, [ProfileAction.connectors]);
    await pump(
      tester,
      view: ProfileView.local(value: _value(), code: 'rate_limited'),
    );
    expect(find.byKey(const ValueKey('profile-action')), findsNothing);
  });

  testWidgets('first organizing fills in place with static skeletons', (
    tester,
  ) async {
    await pump(tester, view: ProfileView.local(organizing: true));
    expect(find.byKey(const ValueKey('profile-skeleton')), findsNWidgets(2));
    expect(find.byKey(const ValueKey('profile-empty')), findsNothing);
    // Static: nothing keeps animating.
    expect(tester.binding.hasScheduledFrame, isFalse);
  });

  testWidgets(
    'during a run keywords come first and the empty sections wait as skeletons',
    (tester) async {
      ProfileItem tag(String name) => ProfileItem(
        section: 'keywords',
        title: name,
        text: '',
        names: [name],
      );
      // Built the way the app builds it: the run's activity goes through
      // the production factory, whatever content already exists.
      Widget page(List<String> keywords, {required bool running}) =>
          MaterialApp(
            home: ProfilePage(
              view: ProfileView.local(
                value: {
                  'entries': [
                    {
                      'key': 'keywords',
                      'kind': 'profile',
                      'text': '',
                      'evidence_ids': ['e1'],
                      'items': [
                        for (final (i, word) in keywords.indexed)
                          {
                            'id': 'k$i',
                            'text': word,
                            'refs': ['e1'],
                            'added_at': '2026-11-0${i + 1}T00:00:00Z',
                          },
                      ],
                    },
                  ],
                },
                running: running,
              ),
              progress: const Text('正在看你的对话…', key: ValueKey('line')),
            ),
          );
      await tester.pumpWidget(page(['装机'], running: true));
      expect(find.text('装机'), findsOneWidget);
      expect(find.byKey(const ValueKey('line')), findsOneWidget);
      expect(
        tester.getTopLeft(find.byKey(const ValueKey('line'))).dy,
        lessThan(tester.getTopLeft(find.text('装机')).dy),
      );
      // Work and interests have nothing yet: bars stand in their place,
      // and one more chip may still come.
      expect(find.byKey(const ValueKey('profile-skeleton')), findsNWidgets(2));
      expect(
        find.byKey(const ValueKey('profile-tag-skeleton')),
        findsOneWidget,
      );
      double opacity(ProfileItem item) => tester
          .widget<FadeTransition>(find.byKey(ValueKey('appear:${item.key}')))
          .opacity
          .value;
      expect(opacity(tag('装机')), 1);
      // A keyword written mid-run fades in once; the first one stays put.
      await tester.pumpWidget(page(['装机', '显卡电源'], running: true));
      expect(opacity(tag('显卡电源')), lessThan(1));
      expect(opacity(tag('装机')), 1);
      await tester.pump(const Duration(milliseconds: 400));
      expect(opacity(tag('显卡电源')), 1);
      // Run over: no placeholders are left.
      await tester.pumpWidget(page(['装机', '显卡电源'], running: false));
      // The skeletons crossfade out rather than vanish.
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.byKey(const ValueKey('profile-skeleton')), findsNothing);
      expect(find.byKey(const ValueKey('profile-tag-skeleton')), findsNothing);
      // Outside a run a new keyword simply appears.
      await tester.pumpWidget(page(['装机', '显卡电源', '散热'], running: false));
      expect(opacity(tag('散热')), 1);
    },
  );

  testWidgets(
    'paused or cut short before anything was written keeps its control',
    (tester) async {
      var taps = 0;
      Widget line(String text, String label) => Row(
        key: const ValueKey('line'),
        children: [
          Text(text),
          TextButton(onPressed: () => taps++, child: Text(label)),
        ],
      );
      // Paused: nothing to show, nothing being read, nothing to fix.
      await tester.pumpWidget(
        MaterialApp(
          home: ProfilePage(
            view: ProfileView.local(),
            progress: line('已暂停整理', '继续'),
          ),
        ),
      );
      expect(find.byKey(const ValueKey('profile-empty')), findsOneWidget);
      expect(find.text('已暂停整理'), findsOneWidget);
      await tester.tap(find.text('继续'));
      // A failure the system retries: no action card, the Retry stays.
      await tester.pumpWidget(
        MaterialApp(
          home: ProfilePage(
            view: ProfileView.local(code: 'rate_limited'),
            progress: line('这次没整理完，下次打开接着来', '重试'),
          ),
        ),
      );
      expect(find.byKey(const ValueKey('profile-empty')), findsOneWidget);
      expect(find.byKey(const ValueKey('profile-action')), findsNothing);
      await tester.tap(find.text('重试'));
      expect(taps, 2);
      expect(
        tester.getTopLeft(find.byKey(const ValueKey('line'))).dy,
        lessThan(
          tester.getTopLeft(find.byKey(const ValueKey('profile-empty'))).dy,
        ),
      );
    },
  );

  testWidgets('truly empty: Nova starts the conversation', (tester) async {
    var chats = 0, sources = 0;
    await pump(
      tester,
      view: ProfileView.local(),
      onChat: () => chats++,
      onSources: () => sources++,
    );
    expect(find.text('我还不太了解你'), findsOneWidget);
    // Nothing to export yet; the data sources stay reachable.
    await tester.tap(find.text('和 NearSide 聊聊'));
    await tester.tap(find.text('或者连接数据源'));
    expect((chats, sources), (1, 1));
  });

  test('the opener is a real assistant turn, asked once', () async {
    final store = ConversationStore(MemoryLifePersistence());
    await store.open();
    await store.ensureMain();
    expect(await store.appendProfileOpener('想多认识你一点？'), isTrue);
    expect(await store.appendProfileOpener('想多认识你一点？'), isFalse);
    final messages =
        store.conversation(ConversationStore.mainId)['messages'] as List;
    expect(messages.single['role'], 'assistant');
    expect(messages.single['content'], '想多认识你一点？');
    expect(messages.single['nova_profile_opener'], isTrue);
    expect(messages.single.containsKey('nova_welcome'), isFalse);
  });
}
