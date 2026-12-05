import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/agent_core/provider_credentials.dart';
import 'package:nova_mobile/space/space_storage.dart';

// Release builds: each Space keeps its own API keys; a device-wide registry
// an earlier build kept moves into the first Space that opens it.

const _one = SpaceRecord(id: 'one', name: 'One', mode: SpaceMode.standalone);
const _two = SpaceRecord(id: 'two', name: 'Two', mode: SpaceMode.standalone);
const _openai = 'https://api.openai.com/v1';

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
}
