import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/agent_core/dev_key_seed.dart';
import 'package:nova_mobile/agent_core/provider_credentials.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  const deepseek = 'https://api.deepseek.com';
  const tts = 'wss://openspeech.bytedance.com/api/v3/tts/bidirection';
  const asr = 'wss://openspeech.bytedance.com/api/v3/sauc/bigmodel';

  test('disabled builds save nothing', () async {
    final store = ProviderCredentials();
    expect(await seedDevKeys(enabled: false, keys: const [('k', deepseek)]), 0);
    expect(await store.list(), isEmpty);
  });

  test('saves missing keys, keeps existing ones, skips blanks', () async {
    final store = ProviderCredentials();
    await store.save(endpoint: deepseek, key: 'mine');
    final saved = await seedDevKeys(
      credentials: store,
      enabled: true,
      keys: const [('dev', deepseek), ('speech', tts), ('  ', asr)],
    );
    expect(saved, 1);
    expect((await store.resolve(deepseek))!.key, 'mine');
    expect((await store.resolve(tts))!.key, 'speech');
    // Doubao recognition shares the synthesis key.
    expect((await store.resolve(asr))!.key, 'speech');
  });

  test('a second launch saves nothing new', () async {
    final store = ProviderCredentials();
    const keys = [('dev', deepseek)];
    expect(await seedDevKeys(credentials: store, enabled: true, keys: keys), 1);
    expect(await seedDevKeys(credentials: store, enabled: true, keys: keys), 0);
    expect(await store.list(), hasLength(1));
  });

  test('a new dev key replaces the old dev key, never a typed one', () async {
    final store = ProviderCredentials();
    const openai = 'https://api.openai.com/v1';
    await seedDevKeys(
      credentials: store,
      enabled: true,
      keys: const [('old', deepseek), ('dev1', openai)],
    );
    await store.save(
      endpoint: deepseek,
      key: 'typed',
      id: (await store.resolve(deepseek))!.id,
    );
    final saved = await seedDevKeys(
      credentials: store,
      enabled: true,
      keys: const [('new', deepseek), ('dev2', openai)],
    );
    expect(saved, 1);
    expect((await store.resolve(deepseek))!.key, 'typed');
    expect((await store.resolve(openai))!.key, 'dev2');
    expect(await store.list(), hasLength(2));
  });
}
