import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/personal/personal_store.dart';
import 'package:nova_mobile/space/client_state.dart';
import 'package:nova_mobile/space/personal_adapter.dart';
import 'package:nova_mobile/ui/profile/profile_export.dart';
import 'package:nova_mobile/ui/profile/profile_page.dart';
import 'package:nova_mobile/ui/profile/profile_view.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'space_client_test.dart' show MemorySpacePersistence;

/// A paired phone whose Host answers each sent intent through [host].
Future<({SpaceClientState state, RemotePersonalAdapter adapter})> _space({
  required List<Map<String, dynamic>> Function(Map<String, dynamic> intent)
  host,
  List<String> capabilities = const ['profile.edit.v1', 'memory.forget.v1'],
}) async {
  final state = SpaceClientState(MemorySpacePersistence())
    ..capabilityBinding = 'host|1|relay';
  await state.open();
  await state.apply({
    'v': 1,
    'type': 'snapshot',
    'snapshot': {
      'schema_version': 1,
      'revision': 1,
      'host_capabilities': capabilities,
    },
  });
  final adapter = RemotePersonalAdapter(
    state,
    receiptTimeout: const Duration(milliseconds: 200),
    onSync: () async {
      for (final op in List<Map<String, dynamic>>.from(state.pending)) {
        if (op['status'] != 'pending') continue;
        op['envelope'] = {'epoch': 1};
        for (final event in host(state.wireIntent(op))) {
          await state.apply(event);
        }
      }
    },
  );
  addTearDown(() {
    adapter.dispose();
    state.dispose();
  });
  return (state: state, adapter: adapter);
}

Map<String, dynamic> _receipt(
  Map<String, dynamic> intent,
  String status, {
  Object? result,
  String? error,
}) => {
  'v': 1,
  'type': 'receipt',
  'op_id': intent['op_id'],
  'status': status,
  'result': ?result,
  'error': ?error,
};

Matcher _code(String code) =>
    throwsA(isA<PersonalCommandError>().having((e) => e.code, 'code', code));

final _draft = <String, dynamic>{
  'about': '我自己写的介绍',
  'about_author': 'you',
  'about_version': 2,
  'source': 'current',
  'work': [
    {'id': 'w_1', 'title': 'Orchard', 'text': 'Keeps building'},
  ],
  'interest_items': [
    {'id': 'i_1', 'label': '夜跑', 'detail': ''},
    {'id': 'i_2', 'label': '读书', 'detail': ''},
  ],
  'keywords': [
    {'id': 'k_1', 'text': '规划'},
  ],
};

final _memory = [
  {
    'id': 'm1',
    'version': 3,
    'kind': 'goal',
    'text': '年底跑完半马',
    'created_at': '2026-11-05T00:00:00Z',
    'editable': true,
  },
  {
    'id': 'm2',
    'version': 'v1',
    'kind': 'preference',
    'text': '喜欢安静的咖啡馆',
    'created_at': '2026-11-02T00:00:00Z',
    'editable': false,
  },
  {
    'id': 'm3',
    'version': 1,
    'kind': 'something_new',
    'text': '以后才有的种类',
    'created_at': '2026-11-01T00:00:00Z',
    'editable': true,
  },
];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('adapter', () {
    test(
      'profile edits become Host intents and wait for the receipt',
      () async {
        final intents = <Map<String, dynamic>>[];
        final space = await _space(
          host: (intent) {
            intents.add(intent);
            return [
              _receipt(
                intent,
                'accepted',
                result: intent['kind'] == 'profile.about'
                    ? {'id': 'profile', 'version': 3}
                    : null,
              ),
            ];
          },
        );
        final store = space.adapter.store;
        await store.command('profile.suppress', {
          'section': 'interests',
          'names': ['夜跑'],
        });
        expect(intents.last['kind'], 'profile.suppress');
        expect(intents.last['input'], {
          'section': 'interests',
          'names': ['夜跑'],
        });
        final about = await store.command('profile.about', {
          'about': '新的介绍',
          'expected_version': 2,
        });
        expect(about, {'id': 'profile', 'version': 3});
        expect(intents.last['input'], {'about': '新的介绍'});
        expect(intents.last['base_version'], 2);
        await store.command('memory.forget', {
          'id': 'm1',
          'expected_version': 'v7',
        });
        expect(intents.last['kind'], 'memory.forget');
        expect(intents.last['input'], {'id': 'm1', 'expected_version': 'v7'});
        expect(space.state.pending, isEmpty);
      },
    );

    test('a refusal or a stale base comes back as its code', () async {
      var status = 'conflict', error = 'version_conflict';
      final space = await _space(
        host: (intent) => [_receipt(intent, status, error: error)],
      );
      await expectLater(
        space.adapter.store.command('profile.about', {
          'about': 'x',
          'expected_version': 0,
        }),
        _code('version_conflict'),
      );
      status = 'rejected';
      error = 'unsupported';
      await expectLater(
        space.adapter.store.command('profile.suppress', {
          'section': 'work',
          'names': ['Orchard'],
        }),
        _code('unsupported'),
      );
      expect(space.state.pending, isEmpty);
    });

    test('an older Host never gets the intent', () async {
      var asked = 0;
      final space = await _space(
        capabilities: const [],
        host: (intent) {
          asked++;
          return [];
        },
      );
      await expectLater(
        space.adapter.store.command('profile.suppress', {
          'section': 'work',
          'names': ['Orchard'],
        }),
        _code('computer_only'),
      );
      await expectLater(
        space.adapter.store.command('memory.forget', {
          'id': 'm1',
          'expected_version': 1,
        }),
        _code('computer_only'),
      );
      expect(asked, 0);
      expect(space.state.pending, isEmpty);
    });
  });

  group('view', () {
    test('the Host says who wrote the introduction; items carry Host ids', () {
      final view = ProfileView.space(
        _draft,
        memory: _memory,
        canEdit: true,
        canForgetMemory: true,
        canSeeSources: true,
      );
      expect(view.about!.author, ProfileAuthor.you);
      // Clearing the user's own text is an edit, not a forget.
      expect(view.about!.names, isEmpty);
      expect(view.work!.ids, ['w_1']);
      expect(view.work!.names, ['Orchard']);
      expect(view.interests.first.ids, ['i_1']);
      expect(view.canForget && view.canEditAbout && view.canSeeSources, isTrue);
      expect(
        [for (final item in view.memory) item.memoryId],
        ['m1', 'm2', 'm3'],
      );
      expect(view.memory[1].editable, isFalse);
      expect(view.memory.first.version, 3);

      final nova = ProfileView.space({
        ..._draft,
        'about': 'Nova 写的',
        'about_author': 'nova',
      });
      expect(nova.about!.author, ProfileAuthor.nova);
      expect(nova.about!.names, ['Nova 写的']);
      expect(nova.about!.ids, ['about']);
      // Without capabilities the page stays read-only.
      expect(
        nova.canForget || nova.canEditAbout || nova.canForgetMemory,
        isFalse,
      );
    });

    test('every memory kind has a group, and an unknown one the last', () {
      expect(profileMemoryGroup('goal'), 'goal');
      expect(profileMemoryGroup('something_new'), 'profile');
      final text = profileMarkdown(
        ProfileView.space(const {}, memory: _memory),
      );
      expect(text, contains('## 目标\n\n- 年底跑完半马'));
      expect(text, contains('## 偏好\n\n- 喜欢安静的咖啡馆'));
      expect(text, contains('## 关于你\n\n- 以后才有的种类'));
    });
  });

  group('page', () {
    Future<void> pump(
      WidgetTester tester,
      ProfileView view, {
      required List<ProfileItem> forgotten,
    }) async {
      await tester.pumpWidget(
        MaterialApp(
          home: ProfilePage(
            view: view,
            sourcesFor: (item) => item.ids.contains('i_1')
                ? [(meta: '飞书 · 11月20日', text: '周末去夜跑了')]
                : const [],
            onForget: (item) async => forgotten.add(item),
            onEditAbout: (_) async {},
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    testWidgets('a paired phone forgets like a local one when the Host '
        'allows it', (tester) async {
      final forgotten = <ProfileItem>[];
      await pump(
        tester,
        ProfileView.space(
          _draft,
          memory: _memory,
          canEdit: true,
          canForgetMemory: true,
          canSeeSources: true,
        ),
        forgotten: forgotten,
      );
      await tester.tap(find.text('夜跑'));
      await tester.pumpAndSettle();
      expect(find.text('周末去夜跑了'), findsOneWidget);
      await tester.tap(find.text('忘掉这段'));
      await tester.pumpAndSettle();
      expect(find.text('夜跑'), findsNothing);
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
      expect(forgotten.single.names, ['夜跑']);

      // Memory groups follow the kind; a memory the Host locks has no forget.
      await tester.scrollUntilVisible(find.text('喜欢安静的咖啡馆'), 200);
      expect(find.text('目标'), findsOneWidget);
      await tester.ensureVisible(find.text('喜欢安静的咖啡馆'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('喜欢安静的咖啡馆'));
      await tester.pumpAndSettle();
      expect(find.text('忘掉这段'), findsNothing);
      await tester.tapAt(const Offset(20, 20));
      await tester.pumpAndSettle();
      await tester.tap(find.text('年底跑完半马'));
      await tester.pumpAndSettle();
      expect(find.text('忘掉这段'), findsOneWidget);
    });

    testWidgets('a forget the Host refuses brings the item back', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          home: ProfilePage(
            view: ProfileView.space(_draft, canEdit: true),
            onForget: (_) async =>
                throw const PersonalCommandError('profile_unconfirmed'),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('夜跑'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('忘掉这段'));
      await tester.pumpAndSettle();
      expect(find.text('夜跑'), findsNothing);
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
      expect(find.text('夜跑'), findsOneWidget);
      expect(find.text('没能忘掉，再试一次？'), findsOneWidget);
    });

    testWidgets('without the capability nothing can be changed', (
      tester,
    ) async {
      await pump(
        tester,
        ProfileView.space(_draft, memory: _memory),
        forgotten: [],
      );
      await tester.tap(find.text('夜跑'));
      await tester.pumpAndSettle();
      expect(find.text('来源'), findsNothing);
      expect(find.text('忘掉这段'), findsNothing);
    });
  });
}
