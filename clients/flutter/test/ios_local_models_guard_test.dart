// iOS zero-regression guard for on-device models.
//
// Everything iOS shows or decides about local models is recorded here as a
// snapshot (`test/fixtures/ios_guard/*.json`) under an iOS target platform:
// the catalog entries the iOS engines run, their defaults and memory gates,
// what the runtime hands out, and which groups the voice settings page shows.
// The snapshots were taken before Android got offline voice; work for other
// platforms must leave them byte-for-byte unchanged.
//
// Regenerate only on purpose, for an intended iOS change:
//   flutter test test/ios_local_models_guard_test.dart --dart-define=UPDATE_IOS_GUARD=true
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_local_ai/nova_local_ai.dart' show NovaLocalAi;
import 'package:nova_mobile/local_models/local_model_catalog.dart';
import 'package:nova_mobile/local_models/local_model_manager.dart';
import 'package:nova_mobile/local_models/local_runtime.dart';
import 'package:nova_mobile/local_models/mirror_probe.dart';
import 'package:nova_mobile/voice/voice_settings.dart';
import 'package:nova_mobile/voice/voice_settings_sheet.dart';

import 'support/local_model_fixture.dart';

const _update = bool.fromEnvironment('UPDATE_IOS_GUARD');

void _matchesSnapshot(String name, Object? actual) {
  final file = File('test/fixtures/ios_guard/$name.json');
  final encoded = '${const JsonEncoder.withIndent('  ').convert(actual)}\n';
  if (_update) {
    file
      ..createSync(recursive: true)
      ..writeAsStringSync(encoded);
    return;
  }
  expect(
    encoded,
    file.readAsStringSync(),
    reason: 'iOS behaviour changed: $name.json',
  );
}

final _catalog = LocalModelCatalog.parse(
  File('assets/local_models/catalog.json').readAsStringSync(),
);

/// Nominal phone sizes in decimal gigabytes, as `iosFit` compares them.
const _ramGB = [3, 4, 6, 8, 12, 16];

void main() {
  // Plain tests set the override themselves; widget tests use a variant,
  // which also checks it is reset.
  void onIos() {
    setUp(() => debugDefaultTargetPlatformOverride = TargetPlatform.iOS);
    tearDown(() => debugDefaultTargetPlatformOverride = null);
  }

  group('catalog', () {
    onIos();
    test('catalog: entries, defaults and memory gates on iOS', () {
      _matchesSnapshot('catalog', {
        'defaults': {
          'llm': iosLocalLlmId,
          'asr': iosDefaultAsrId,
          'tts': iosDefaultTtsId,
        },
        'models': [
          for (final model in _catalog.models)
            {
              'id': model.id,
              'stage': model.stage,
              'engine': model.engine,
              'kind': model.kind,
              'runsOnIos': model.runsOnIos,
              'ios': [model.ios.minRamGB, model.ios.recommendedRamGB],
              'iosFiles': [for (final file in model.iosFiles) file.name],
              'iosDownloadBytes': model.iosDownloadBytes,
              'fit': {
                for (final gb in _ramGB)
                  '${gb}GB': model.iosFit((gb * 1e9).round()).name,
              },
              if (model.stage == 'llm')
                'contextTokens': localContextTokens(model),
            },
        ],
      });
    });
  });

  group('runtime', () {
    onIos();
    late Directory root;
    setUp(() => root = Directory.systemTemp.createTempSync('ios_guard'));
    tearDown(() => root.deleteSync(recursive: true));

    test('what the iOS runtime lists, installs and hands out', () async {
      final everything = [for (final model in _catalog.models) model.id];
      final manager = installedManager(root, installed: everything);
      final runtime = fakeRuntime(manager);
      addTearDown(runtime.dispose);

      expect(await runtime.manager(), same(manager));
      final listed = [for (final status in await manager.statuses()) status.id];
      final outcomes = <String, Object?>{};
      for (final model in _catalog.models) {
        String handed;
        try {
          final found = await runtime.installedModel(model.id, model.stage);
          handed = found.directory == manager.modelDirectory(model.id)
              ? 'ok'
              : 'wrong directory';
        } on LocalModelException catch (error) {
          handed = error.code;
        }
        String download;
        try {
          await manager.download(model.id);
          download = 'installed';
        } on LocalModelException catch (error) {
          download = error.code;
        }
        outcomes[model.id] = {
          'installed': await runtime.installed(model.id),
          'installedModel': handed,
          'download': download,
        };
      }
      _matchesSnapshot('runtime', {'listed': listed, 'models': outcomes});
    });

    test('a small iPhone is refused the models it cannot run', () async {
      final catalog = _catalog;
      final outcomes = <String, Map<String, String>>{};
      for (final gb in _ramGB) {
        final manager = LocalModelManager(
          root: root.path,
          catalog: catalog,
          transport: _RefusingTransport(),
          ramBytes: (gb * 1e9).round(),
          mirrorProber: MirrorLatencyProber(
            probe: (_, {required timeout}) async => null,
          ),
        );
        final row = outcomes['${gb}GB'] = {};
        for (final model in catalog.models.where((m) => m.runsOnIos)) {
          try {
            await manager.download(model.id);
            row[model.id] = 'started';
          } on LocalModelException catch (error) {
            row[model.id] = error.code;
          }
        }
      }
      _matchesSnapshot('memory_gate', outcomes);
    });
  });

  group('on-device chat', () {
    onIos();
    late Directory root;
    setUp(() => root = Directory.systemTemp.createTempSync('ios_guard_llm'));
    tearDown(() => root.deleteSync(recursive: true));

    test('what the iOS runtime and plugin send to the engine', () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      final llm = FakeLlm();
      final manager = installedManager(
        root,
        installed: [for (final model in _catalog.models) model.id],
      );
      final runtime = fakeRuntime(manager, llm: llm);
      addTearDown(runtime.dispose);
      final loads = <String, Object?>{};
      for (final model in _catalog.models.where((m) => m.stage == 'llm')) {
        try {
          await runtime.ensureLlm(model.id);
          final (directory, contextTokens) = llm.loads.last;
          loads[model.id] = {
            'directory': directory == manager.modelDirectory(model.id)
                ? 'ok'
                : 'wrong directory',
            'contextTokens': contextTokens,
          };
        } on LocalModelException catch (error) {
          loads[model.id] = error.code;
        }
      }

      const channel = MethodChannel('nova/local_ai/v1');
      final calls = <Object?>[];
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add({'method': call.method, 'arguments': call.arguments});
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      await NovaLocalAi.instance.llmLoad(
        directory: '/models/x',
        contextTokens: 4096,
      );
      _matchesSnapshot('llm', {'loads': loads, 'channel': calls});
    });
  });

  group('voice settings page', () {
    late Directory root;
    setUp(() {
      root = Directory.systemTemp.createTempSync('ios_guard_voice');
      FlutterSecureStorage.setMockInitialValues({});
    });
    tearDown(() => root.deleteSync(recursive: true));

    Future<List<String>> groups(
      WidgetTester tester, {
      required LocalModelManager? manager,
      bool dictationOnly = false,
      bool speechOnly = false,
    }) async {
      tester.view.physicalSize = const Size(1000, 4000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        MaterialApp(
          home: VoiceSettingsSheet(
            settings: VoiceSettings(),
            initial: null,
            dictationOnly: dictationOnly,
            speechOnly: speechOnly,
            language: 'zh',
            localModels: manager,
          ),
        ),
      );
      await tester.pumpAndSettle();
      final keys = <String>{
        for (final element in find.byWidgetPredicate((w) => true).evaluate())
          if (element.widget.key case ValueKey<String>(:final value)) value,
      };
      return keys.toList()..sort();
    }

    testWidgets(
      'groups shown for each kind of page and pack state',
      (tester) async {
        final snapshot = <String, Object?>{};
        for (final (name, installed) in [
          ('noPack', const <String>[]),
          ('packInstalled', const [iosDefaultAsrId, iosDefaultTtsId]),
        ]) {
          final dir = Directory('${root.path}/$name')..createSync();
          final manager = installedManager(dir, installed: installed);
          snapshot['calls.$name'] = await groups(tester, manager: manager);
          snapshot['dictation.$name'] = await groups(
            tester,
            manager: manager,
            dictationOnly: true,
          );
          snapshot['readAloud.$name'] = await groups(
            tester,
            manager: manager,
            speechOnly: true,
          );
        }
        snapshot['calls.noManager'] = await groups(tester, manager: null);
        _matchesSnapshot('voice_settings', snapshot);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.iOS),
    );
  });
}

/// Refuses every transfer after the manager's own checks have passed.
class _RefusingTransport implements LocalModelTransport {
  @override
  Future<void> excludeFromBackup(String path) async {}
  @override
  Future<int?> freeBytes(String path) async => 1 << 50;
  @override
  Future<int> receivedBytes(String partPath) async => 0;
  @override
  Future<void> fetch({
    required String key,
    required Uri url,
    required String partPath,
    required int expectedBytes,
    required void Function(int receivedBytes) onBytes,
    bool allowExpensive = true,
  }) async => throw const LocalModelException('download_failed', 'offline');
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('${invocation.memberName}');
}
