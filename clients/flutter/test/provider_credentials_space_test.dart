import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/agent/local_agent.dart';
import 'package:nova_mobile/agent_core/model_client.dart';
import 'package:nova_mobile/agent_core/model_settings.dart';
import 'package:nova_mobile/agent_core/provider_credentials.dart';
import 'package:nova_mobile/space/space_storage.dart';

// Release builds: each Space keeps its own API keys; a device-wide registry
// an earlier build kept moves into the first Space that opens it.

const _one = SpaceRecord(id: 'one', name: 'One', mode: SpaceMode.standalone);
const _two = SpaceRecord(id: 'two', name: 'Two', mode: SpaceMode.standalone);
const _openai = 'https://api.openai.com/v1';

class _Native implements LocalAgent {
  @override
  Future<dynamic> call(
    String method, [
    Map<String, dynamic> input = const {},
  ]) async {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    ProviderCredentials.sharedByDefault = false;
    FlutterSecureStorage.setMockInitialValues({});
  });
  tearDown(() => SpaceStorage.active = null);

  test('a key saved in one Space is not there in another; deleting it there '
      'leaves this one alone', () async {
    final one = SpaceStorage.runScoped(_one, ProviderCredentials.new);
    final two = SpaceStorage.runScoped(_two, ProviderCredentials.new);
    final saved = await one.save(endpoint: _openai, key: 'key-one');
    expect(await two.resolve(_openai), isNull);
    await two.save(endpoint: _openai, key: 'key-two');
    for (final c in await two.list()) {
      await two.delete(c.id);
    }
    expect((await one.resolve(_openai))?.id, saved.id);
    expect((await one.resolve(_openai))?.key, 'key-one');
  });

  test('the device-wide registry of an earlier build moves into the first '
      'Space that opens it', () async {
    FlutterSecureStorage.setMockInitialValues({
      ProviderCredentials.storageKey: jsonEncode({
        'version': 1,
        'credentials': [
          {'id': 'c1', 'endpoint': _openai, 'label': 'Mine', 'key': 'old-key'},
        ],
      }),
    });
    final one = SpaceStorage.runScoped(_one, ProviderCredentials.new);
    expect((await one.resolve(_openai))?.key, 'old-key');
    expect(
      await const FlutterSecureStorage().read(
        key: ProviderCredentials.storageKey,
      ),
      isNull,
    );
    final two = SpaceStorage.runScoped(_two, ProviderCredentials.new);
    expect(await two.list(), isEmpty);
    expect((await one.get('c1'))?.key, 'old-key');
  });

  test('development builds share one registry', () async {
    final one = SpaceStorage.runScoped(
      _one,
      () => ProviderCredentials(shared: true),
    );
    final two = SpaceStorage.runScoped(
      _two,
      () => ProviderCredentials(shared: true),
    );
    await one.save(endpoint: _openai, key: 'shared-key');
    expect((await two.resolve(_openai))?.key, 'shared-key');
  });

  // A v1.1 registry, exactly as that build stored it (no `auth` field). Some
  // addresses it accepted now read as another preset's address.
  group('a v1.1 registry still opens after upgrade', () {
    const zenGo = 'https://opencode.ai/zen/go/v1';
    const inferenceGo = 'https://opencode.ai/inference/go/v1';
    const storage = FlutterSecureStorage();
    const spaceModel = '${ModelSettings.storageKey}.space.one';
    Map<String, dynamic> entry(String id, String endpoint) => {
      'id': id,
      'endpoint': endpoint,
      'label': id,
      'key': '$id-key',
    };
    String registry(List<Map<String, dynamic>> entries) =>
        jsonEncode({'version': 1, 'credentials': entries});
    ProviderCredentials inOne({bool readOnly = false}) =>
        SpaceStorage.runScoped(
          _one,
          () => ProviderCredentials(readOnly: readOnly),
        );

    test('the moved OpenCode Go address reads as its new address', () async {
      FlutterSecureStorage.setMockInitialValues({
        ProviderCredentials.storageKey: registry([
          entry('go', zenGo),
          entry('oa', _openai),
        ]),
        spaceModel: jsonEncode({
          'endpoint': zenGo,
          'model': 'glm-5',
          'credentialId': 'go',
        }),
      });
      final one = inOne();
      final listed = await one.list();
      expect(listed.map((e) => (e.id, e.endpoint, e.key)), [
        ('go', inferenceGo, 'go-key'),
        ('oa', _openai, 'oa-key'),
      ]);
      expect((await one.resolve(zenGo, credentialId: 'go'))?.key, 'go-key');
      expect((await one.resolve(inferenceGo))?.id, 'go');
      expect(await storage.read(key: ProviderCredentials.storageKey), isNull);
      // The saved conversation model, still on the old address, finds it.
      SpaceStorage.active = _one;
      expect(
        (await ModelSettings(native: _Native()).readApiKey())?.key,
        'go-key',
      );
      // Read again: the same, and the second Space starts empty.
      expect((await inOne().list()).map((e) => e.endpoint), [
        inferenceGo,
        _openai,
      ]);
      expect(
        await SpaceStorage.runScoped(_two, ProviderCredentials.new).list(),
        isEmpty,
      );
    });

    test(
      'full request addresses of newer presets read as the preset',
      () async {
        const kimi = 'https://api.kimi.com/coding/v1';
        const minimax = 'https://api.minimax.io/v1';
        const custom = 'https://llm.example.com/v1/chat/completions';
        FlutterSecureStorage.setMockInitialValues({
          ProviderCredentials.storageKey: registry([
            entry('k', '$kimi/chat/completions'),
            entry('m', '$minimax/responses'),
            entry('x', custom),
          ]),
        });
        expect((await inOne().list()).map((e) => (e.id, e.endpoint)), [
          ('k', kimi),
          ('m', minimax),
          ('x', custom),
        ]);
      },
    );

    test('old and new OpenCode Go keys merge; the one in use stays', () async {
      FlutterSecureStorage.setMockInitialValues({
        ProviderCredentials.storageKey: registry([
          entry('old', zenGo),
          entry('new', inferenceGo),
        ]),
        spaceModel: jsonEncode({
          'endpoint': zenGo,
          'model': 'glm-5',
          'credentialId': 'old',
        }),
      });
      final one = inOne();
      expect((await one.list()).map((e) => (e.id, e.endpoint)), [
        ('old', inferenceGo),
      ]);
      expect(
        (await one.resolve(inferenceGo, credentialId: 'new'))?.key,
        'old-key',
      );
      expect(await one.takeMergeNotice(), isTrue);
      expect(await one.takeMergeNotice(), isFalse);
    });

    test('a read-only (headless) store reads it without writing', () async {
      FlutterSecureStorage.setMockInitialValues({
        ProviderCredentials.storageKey: registry([entry('go', zenGo)]),
      });
      final before = await storage.readAll();
      expect((await inOne(readOnly: true).list()).single.endpoint, inferenceGo);
      expect(await storage.readAll(), before);
      expect((await inOne().list()).single.endpoint, inferenceGo);
    });

    test('an interrupted move with the new address converges', () async {
      FlutterSecureStorage.setMockInitialValues({
        ProviderCredentials.storageKey: registry([entry('go', zenGo)]),
        SpaceStorage.runScoped(
          _one,
          () => SpaceStorage.secureKey(ProviderCredentials.storageKey),
        ): registry([
          entry('go', inferenceGo),
        ]),
      });
      expect((await inOne().list()).map((e) => (e.id, e.endpoint)), [
        ('go', inferenceGo),
      ]);
      expect(await storage.read(key: ProviderCredentials.storageKey), isNull);
    });

    test('a registry that is really broken still fails and is kept', () async {
      for (final broken in [
        registry([entry('a', 'http://not-local.example.com/v1')]),
        registry([entry('a', _openai), entry('a', zenGo)]),
        registry([
          {...entry('a', _openai), 'key': ' '},
        ]),
        jsonEncode({
          'version': 2,
          'credentials': [entry('a', _openai)],
        }),
      ]) {
        FlutterSecureStorage.setMockInitialValues({
          ProviderCredentials.storageKey: broken,
        });
        await expectLater(inOne().list(), throwsA(isA<AgentFailure>()));
        expect(await storage.read(key: ProviderCredentials.storageKey), broken);
      }
    });
  });
}
