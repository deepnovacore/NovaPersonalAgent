import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/conversation/local_chat_panel.dart';
import 'package:nova_mobile/experience/persona.dart';
import 'package:nova_mobile/experience/persona_sources.dart';
import 'package:nova_mobile/ledger/ledger.dart';
import 'package:nova_mobile/memory/local_memory_store.dart';
import 'package:nova_mobile/personal/life_host.dart';
import 'package:nova_mobile/personal/life_reducer.dart' as legacy_life;
import 'package:nova_mobile/personal/local_diary.dart';
import 'package:nova_mobile/personal/local_news.dart';
import 'package:nova_mobile/services/preferences.dart';
import 'package:nova_mobile/space/space_storage.dart';
import 'package:nova_mobile/ui/app.dart';
import 'package:nova_mobile/voice/phone_voice_panel.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'experience_test.dart' show fixture;
import 'local_life_test.dart' show MemoryLifePersistence;
import 'support/fake_audio.dart';

// Production wiring of the Space ledger (09-ledger-spec.md §7, §8): one
// `ledger-v1.json` per Space, owned by LifeHost, with life, memory and diary
// as views on it.

const _space = SpaceRecord(
  id: 'ledger-wiring',
  name: 'Ledger wiring',
  mode: SpaceMode.standalone,
);

const _legacyNames = {
  'local_memory.json',
  'local-life-v2.json',
  'local-diary.json',
};

// ---- legacy files as the pre-ledger stores wrote them ----

const _liveId = '0b9f8c1e-1d2a-4c3b-9e8f-7a6b5c4d3e2f';
const _forgottenId = '2d3e4f5a-6b7c-4d8e-9f0a-1b2c3d4e5f6a';
const _memoryFile =
    '''
{"schema_version":1,"entries":[
 {"id":"$_liveId","kind":"preference","text":"喜欢绿茶","quote":"我喜欢绿茶","createdAt":"2026-11-01T08:00:00.000Z","forgottenAt":null},
 {"id":"persona:nova:rain","kind":"fact","text":"NearSide likes rain","quote":"I like rain","createdAt":"2026-10-01T00:00:00.000Z","forgottenAt":null},
 {"id":"1c2d3e4f-5a6b-4c7d-8e9f-0a1b2c3d4e5f","kind":"fact","text":"住在杭州","quote":"我住在杭州西湖边","createdAt":"2026-11-02T08:00:00.123456Z","forgottenAt":null,"origin":"observed","source":"message:c1:3"},
 {"id":"$_forgottenId","kind":"fact","text":"","quote":"","createdAt":"2026-11-03T08:00:00.000Z","forgottenAt":"2026-11-04T09:00:00.000Z","origin":"observed","source":"message:c1:5"}
]}''';

const _diaryFile = '''
{"schema_version":1,
 "entries":[
  {"id":"diary:2026-11-20","day":"2026-11-20","text":"今天和朋友去爬山，很开心。","mood":"bright","generated_at":"2026-11-21T01:00:00.000Z","sources":["message:c1:1"]},
  {"id":"diary:2026-11-18","day":"2026-11-18","text":"安静地读了一下午书。","sources":["message:c1:2"]}
 ],
 "deleted":["2026-11-19"],
 "attempts":{"2026-11-21":{"count":2,"at":"2026-11-22T00:00:00.000Z"}},
 "state":"failed"}''';

/// local-life-v2.json built with the legacy reducer, and its receipts.
({String file, Map<String, dynamic> receipts}) _lifeFile() {
  var state = legacy_life.emptyLife();
  final receipts = <String, dynamic>{};
  Map<String, dynamic> run(String id, Map<String, dynamic> input) {
    final reduced = legacy_life.reduceLife(state, input, id);
    state = reduced.state;
    receipts[id] = {
      'hash': legacy_life.lifeFingerprint(input),
      'result': reduced.result,
    };
    return reduced.result;
  }

  final goal = run('op-goal', {'op': 'create', 'kind': 'goal', 'title': '跑半马'});
  run('op-todo', {
    'op': 'create',
    'kind': 'todo',
    'title': '买跑鞋',
    'due': '2026-12-10',
    'goal_id': goal['id'],
  });
  run('op-profile', {'op': 'profile', 'about': '夜跑爱好者', 'expected_version': 0});
  return (
    file: jsonEncode({
      'schema_version': 2,
      'state': state,
      'receipts': receipts,
    }),
    receipts: receipts,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  Directory spaceDir() => Directory('${root.path}/spaces/${_space.id}');
  Set<String> names() => {
    for (final e in spaceDir().listSync()) e.uri.pathSegments.last,
  };
  Map<String, List<int>> bytes() => {
    for (final e in spaceDir().listSync().whereType<File>())
      e.uri.pathSegments.last: e.readAsBytesSync(),
  };

  setUp(() async {
    root = await Directory.systemTemp.createTemp('space-ledger-');
    SharedPreferences.setMockInitialValues({'language': 'en'});
    FlutterSecureStorage.setMockInitialValues({});
    SpaceStorage.active = _space;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          (_) async => root.path,
        );
    await spaceDir().create(recursive: true);
  });
  tearDown(() async {
    SpaceStorage.active = null;
    await root.delete(recursive: true);
  });

  LifeHost host({bool background = false}) => LifeHost(
    backgroundReader: background,
    newsRepository: background
        ? null
        : LocalNews(MemoryLifePersistence(), sources: const []),
  );

  LocalDiary diaryOn(Ledger ledger) => LocalDiary.onLedger(
    ledger,
    material: () => null,
    model: (_, _) => throw StateError('unexpected_model_call'),
  );

  void writeLegacy() {
    File('${spaceDir().path}/local_memory.json').writeAsStringSync(_memoryFile);
    File(
      '${spaceDir().path}/local-life-v2.json',
    ).writeAsStringSync(_lifeFile().file);
    File('${spaceDir().path}/local-diary.json').writeAsStringSync(_diaryFile);
  }

  /// Every file in the Space directory that still holds [text].
  List<String> holding(String text) => [
    for (final e in spaceDir().listSync(recursive: true).whereType<File>())
      if (utf8.decode(e.readAsBytesSync(), allowMalformed: true).contains(text))
        e.uri.pathSegments.last,
  ];

  test(
    'a fresh Space keeps life, memory and diary in one ledger file',
    () async {
      final life = host();
      await life.open();
      final ledger = life.ledger!;
      expect(ledger.available, isTrue);
      expect(ledger.space, _space.id);
      await life.mutate({
        'op': 'create',
        'kind': 'todo',
        'title': 'Offline',
      }, operationId: 'fresh-todo');
      final memory = LocalMemoryStore.onLedger(ledger);
      await memory.open();
      await memory.save(
        kind: 'fact',
        text: 'tea',
        quote: 'tea',
        userUtterance: 'tea',
      );
      final diary = diaryOn(ledger);
      await diary.open();
      diary.dispose();
      expect(names(), {'ledger-v1.json'});
      final stored = jsonDecode(
        File('${spaceDir().path}/ledger-v1.json').readAsStringSync(),
      );
      expect((stored['ops'] as List).map((op) => op['type']), [
        'life.apply',
        'entry.put',
      ]);
      await memory.close();
      life.dispose();
    },
  );

  test(
    'upgrade migrates the three legacy files once and the views read them',
    () async {
      writeLegacy();
      final legacyLife = _lifeFile();
      final life = host();
      await life.open();
      final ledger = life.ledger!;
      expect(ledger.available, isTrue);
      // Imported, then deleted (§8).
      expect(names(), {'ledger-v1.json'});

      // Life: rows, profile and every receipt.
      final snapshot = life.snapshot();
      expect((snapshot['todos'] as List).single['title'], '买跑鞋');
      expect((snapshot['goals'] as List).single['title'], '跑半马');
      expect(snapshot['profile']['about'], '夜跑爱好者');
      for (final id in ['op-goal', 'op-todo', 'op-profile']) {
        expect(
          life.repo!.operationReceipt(id),
          legacyLife.receipts[id]['result'],
          reason: id,
        );
      }

      // Memory: live rows, and the forgotten id still fenced.
      final memory = LocalMemoryStore.onLedger(ledger);
      await memory.open();
      expect(memory.active.map((e) => e.text), [
        '喜欢绿茶',
        'NearSide likes rain',
        '住在杭州',
      ]);
      expect(memory.active.last.source, 'message:c1:3');
      expect(memory.active.last.origin, LocalMemoryEntry.observedOrigin);
      expect(ledger.entries[_forgottenId]['deleted'], 'user');

      // Diary: entries, the closed day, attempts and state.
      final diary = diaryOn(ledger);
      await diary.open();
      expect(diary.writtenEntries.map((e) => e.id), [
        'diary:2026-11-20',
        'diary:2026-11-18',
      ]);
      expect(diary.writtenEntries.first.mood, DiaryMood.bright);
      expect(diary.state, 'failed');
      expect(ledger.diary['closed'], {'2026-11-19': true});
      expect(
        (ledger.local('diary') as Map)['attempts']['2026-11-21']['count'],
        2,
      );
      diary.dispose();
      await memory.close();
      life.dispose();

      // A second launch reads the ledger and imports nothing again.
      final before = bytes();
      final again = host();
      await again.open();
      expect(again.ledger!.available, isTrue);
      expect(again.snapshot()['todos'], hasLength(1));
      final after = bytes();
      expect(after.keys.toSet(), before.keys.toSet());
      for (final name in before.keys) {
        expect(after[name], before[name], reason: name);
      }
      final ops =
          jsonDecode(
                File('${spaceDir().path}/ledger-v1.json').readAsStringSync(),
              )['ops']
              as List;
      expect(ops.single['type'], 'import');
      again.dispose();
    },
  );

  test('forget and diary delete drop the plaintext', () async {
    writeLegacy();
    final life = host();
    await life.open();
    final ledger = life.ledger!;
    final memory = LocalMemoryStore.onLedger(ledger);
    await memory.open();
    expect(holding('喜欢绿茶'), isNotEmpty);
    await memory.forget(_liveId);
    expect(holding('喜欢绿茶'), isEmpty);
    expect(holding('我喜欢绿茶'), isEmpty);

    final diary = diaryOn(ledger);
    await diary.open();
    expect(holding('今天和朋友去爬山'), isNotEmpty);
    await diary.delete('diary:2026-11-20');
    expect(holding('今天和朋友去爬山'), isEmpty);
    // The other day's text is still kept, in the ledger only.
    expect(holding('安静地读了一下午书'), ['ledger-v1.json']);
    diary.dispose();
    await memory.close();
    life.dispose();
  });

  test(
    'a damaged ledger makes all three unavailable until an explicit reset',
    () async {
      final file = File('${spaceDir().path}/ledger-v1.json');
      file.writeAsStringSync('{"schema_version":1,"ops":[');
      final original = file.readAsBytesSync();
      final life = host();
      await expectLater(life.open(), throwsA(anything));
      final ledger = life.ledger!;
      expect(ledger.available, isFalse);
      expect(life.error, isNotNull);
      final memory = LocalMemoryStore.onLedger(ledger);
      await memory.open();
      expect(memory.available, isFalse);
      await expectLater(diaryOn(ledger).open(), throwsStateError);
      expect(file.readAsBytesSync(), original);
      expect(names(), {'ledger-v1.json'});

      var notified = 0;
      life.addListener(() => notified++);
      await memory.resetUnavailable();
      // LifeHost reopens life on the reset ledger in this session.
      for (var i = 0; i < 100 && life.repo?.ready != true; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      expect(life.repo?.ready, isTrue);
      expect(life.error, isNull);
      expect(notified, greaterThan(0));
      expect(memory.available, isTrue);
      await life.mutate({
        'op': 'create',
        'kind': 'todo',
        'title': 'After reset',
      }, operationId: 'after-reset');
      await memory.save(
        kind: 'fact',
        text: 'tea',
        quote: 'tea',
        userUtterance: 'tea',
      );
      final diary = diaryOn(ledger);
      await diary.open();
      diary.dispose();
      final corrupt = names().where((n) => n.contains('.corrupt-')).single;
      expect(File('${spaceDir().path}/$corrupt').readAsBytesSync(), original);
      await memory.close();
      life.dispose();
    },
  );

  test(
    'the background reader sees the data and writes nothing, before and after migration',
    () async {
      writeLegacy();
      // Before migration: converted in memory only.
      final early = host(background: true);
      await early.open();
      expect(early.ledger!.readOnly, isTrue);
      expect(early.snapshot()['todos'], hasLength(1));
      expect(early.ledger!.entries, contains(_liveId));
      expect(names(), _legacyNames);
      early.dispose();

      final foreground = host();
      await foreground.open();
      await foreground.mutate({
        'op': 'create',
        'kind': 'idea',
        'title': 'Foreground',
      }, operationId: 'fg-idea');
      final before = bytes();
      final background = host(background: true);
      await background.open();
      expect(background.snapshot()['ideas'], hasLength(1));
      expect(background.snapshot()['todos'], hasLength(1));
      await expectLater(
        background.mutate({
          'op': 'create',
          'kind': 'idea',
          'title': 'x',
        }, operationId: 'bg'),
        throwsStateError,
      );
      expect(
        LocalMemoryStore.onLedger(background.ledger!).active,
        hasLength(3),
      );
      background.dispose();
      final after = bytes();
      expect(after.keys.toSet(), before.keys.toSet());
      for (final name in before.keys) {
        expect(after[name], before[name], reason: name);
      }
      // The foreground writer is untouched by the reader's close.
      expect(foreground.ledger!.available, isTrue);
      await foreground.mutate({
        'op': 'create',
        'kind': 'idea',
        'title': 'Still writing',
      }, operationId: 'fg-idea-2');
      foreground.dispose();
    },
  );

  test(
    'memory writes reach the shared ledger without waking the life views',
    () async {
      final life = host();
      await life.open();
      final ledger = life.ledger!;
      var lifeChanges = 0, ledgerChanges = 0;
      life.addListener(() => lifeChanges++);
      ledger.addListener(() => ledgerChanges++);
      final revision = life.repo!.revision;
      final memory = LocalMemoryStore.onLedger(ledger);
      await memory.open();
      final saved = await memory.save(
        kind: 'preference',
        text: 'green tea',
        quote: 'green tea',
        userUtterance: 'green tea',
      );
      expect(ledgerChanges, 1);
      expect(lifeChanges, 0);
      expect(life.repo!.revision, revision);
      // A second memory view and the diary's material see it at once.
      expect(LocalMemoryStore.onLedger(ledger).active.single.id, saved.id);
      await life.mutate({
        'op': 'create',
        'kind': 'todo',
        'title': 'Brew',
      }, operationId: 'brew');
      expect(lifeChanges, 1);
      await memory.close();
      life.dispose();
    },
  );

  test(
    'a persona Space seeded before first open shows the seed once',
    () async {
      final b = fixture();
      await ExperiencePersona.loadManifest(bundle: b);
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMessageHandler('flutter/assets', (message) async {
        final key = utf8.decode(message!.buffer.asUint8List());
        final data = b.files[key];
        return data == null ? null : ByteData.sublistView(data);
      });
      addTearDown(() {
        messenger.setMockMessageHandler('flutter/assets', null);
        ExperiencePersona.choices = const [];
      });
      final space = SpaceRecord(
        id: _space.id,
        name: 'Persona',
        mode: SpaceMode.standalone,
        personaId: 'sample',
        experienceSeededAt: DateTime.utc(2026, 2, 3),
      );
      await ExperiencePersona.seed(space);
      await ExperiencePersona.seed(space);
      expect(names(), {'ledger-v1.json'});
      SpaceStorage.active = space;
      final life = host();
      await life.open();
      final seeded = life.snapshot();
      expect(seeded['todos'], hasLength(1));
      final count = (
        (seeded['todos'] as List).length,
        (seeded['goals'] as List).length,
      );
      // The app seeds again into the opened repository: nothing is added.
      await ExperiencePersona.seedInto(
        life.repo!,
        'sample',
        DateTime.utc(2030),
      );
      final memory = LocalMemoryStore.onLedger(life.ledger!);
      await memory.open();
      final sources = await ExperiencePersonaSources.load('sample');
      addTearDown(sources.snapshot.dispose);
      await sources.seedMemory(memory);
      await sources.seedMemory(memory);
      expect(memory.recall('tea'), hasLength(1));
      final again = life.snapshot();
      expect((
        (again['todos'] as List).length,
        (again['goals'] as List).length,
      ), count);
      await memory.close();
      life.dispose();
      // Re-seeding a Space that already holds its seed changes nothing.
      final before = bytes();
      await ExperiencePersona.seed(space);
      expect(bytes()['ledger-v1.json'], before['ledger-v1.json']);
    },
  );

  testWidgets('the app resets a damaged ledger and reopens all three views', (
    tester,
  ) async {
    final file = File('${spaceDir().path}/ledger-v1.json');
    await tester.runAsync(() => file.writeAsString('not a ledger'));
    final preferences = Preferences(await SharedPreferences.getInstance());
    final life = host();
    Future<void> settle() async {
      for (var i = 0; i < 100; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump();
        if (find.byType(LocalChatPanel).evaluate().isNotEmpty) break;
      }
      for (var i = 0; i < 20; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump();
      }
    }

    await tester.pumpWidget(
      NovaApp(
        audio: FakeAudio(),
        requestMicrophone: () async => false,
        preferences: preferences,
        lifeHost: life,
      ),
    );
    await settle();
    const bar =
        'Local memory is unavailable in this Space. Chat and voice still work.';
    expect(find.text(bar), findsOneWidget);
    final ledger = life.ledger!;
    expect(ledger.available, isFalse);
    expect(ledger.local('diary'), isNull);

    await tester.tap(find.byKey(const ValueKey('home.call')));
    await tester.pumpAndSettle();
    final memory = tester
        .widget<PhoneVoicePanel>(
          find.byType(PhoneVoicePanel, skipOffstage: false),
        )
        .session
        .localMemory!;
    // Started in the test zone, where the ledger's queue lives.
    var reset = false;
    unawaited(memory.resetUnavailable().then((_) => reset = true));
    for (var i = 0; i < 100 && !reset; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
    }
    expect(reset, isTrue);
    await settle();
    expect(ledger.available, isTrue);
    expect(memory.available, isTrue);
    expect(life.repo?.ready, isTrue);
    expect(find.text(bar), findsNothing);
    // The diary opened again and ran its first check on the reset ledger.
    expect((ledger.local('diary') as Map?)?['state'], 'no_material');
    await tester.pumpWidget(const SizedBox.shrink());
    await settle();
  });
}
