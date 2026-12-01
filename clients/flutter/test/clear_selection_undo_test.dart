import 'dart:async';
import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/agent/local_agent.dart';
import 'package:nova_mobile/agent_core/chatgpt_accounts.dart';
import 'package:nova_mobile/agent_core/model_client.dart';
import 'package:nova_mobile/agent_core/model_settings.dart';
import 'package:nova_mobile/conversation/local_chat_panel.dart';
import 'package:nova_mobile/space/space_storage.dart';

class _Native implements LocalAgent {
  final calls = <(String, Map<String, dynamic>)>[];
  bool rejectSave = false;
  @override
  Future<dynamic> call(
    String method, [
    Map<String, dynamic> args = const {},
  ]) async {
    calls.add((method, Map<String, dynamic>.from(args)));
    if (rejectSave && method == 'saveModelSettings') {
      throw StateError('native_unavailable');
    }
  }

  Iterable<Map<String, dynamic>> get saved =>
      calls.where((c) => c.$1 == 'saveModelSettings').map((c) => c.$2);
}

/// Fails writes to one key on demand, for checking what a failed step leaves.
class _FailingStorage extends FlutterSecureStorage {
  _FailingStorage();
  String? failKey;
  @override
  Future<void> write({
    required String key,
    required String? value,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) {
    if (key == failKey) throw StateError('storage_unavailable');
    return super.write(
      key: key,
      value: value,
      iOptions: iOptions,
      aOptions: aOptions,
      lOptions: lOptions,
      webOptions: webOptions,
      mOptions: mOptions,
      wOptions: wOptions,
    );
  }
}

/// Holds the first read of [gateKey] until [release] completes.
class _GatedStorage extends FlutterSecureStorage {
  String? gateKey;
  final hit = Completer<void>(), release = Completer<void>();
  @override
  Future<String?> read({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    if (key == gateKey) {
      gateKey = null;
      hit.complete();
      await release.future;
    }
    return super.read(
      key: key,
      iOptions: iOptions,
      aOptions: aOptions,
      lOptions: lOptions,
      webOptions: webOptions,
      mOptions: mOptions,
      wOptions: wOptions,
    );
  }
}

Future<Map<String, dynamic>> _storedAccounts(ModelSettings settings) async =>
    jsonDecode(
          (await settings.storage.read(
            key: settings.chatGpt.resolvedStorageKey,
          ))!,
        )
        as Map<String, dynamic>;

/// Rewrites the stored accounts document, as a token refresh or a sign-out
/// elsewhere in the app would.
Future<void> _editAccounts(
  ModelSettings settings,
  void Function(Map<String, dynamic> data) edit,
) async {
  final data = await _storedAccounts(settings);
  edit(data);
  await settings.storage.write(
    key: settings.chatGpt.resolvedStorageKey,
    value: jsonEncode(data),
  );
}

Map<String, dynamic> _accounts() => {
  'active': 'test-client',
  'accounts': [
    {
      'client_id': 'test-client',
      'email': 'a@example.com',
      'model': 'gpt-test',
      'access_token': 'test-access-token',
      'refresh_token': 'test-refresh-token',
      'expires_at': DateTime.now()
          .add(const Duration(days: 1))
          .millisecondsSinceEpoch,
      'scopes': ['chatgpt.tokens.use.direct'],
    },
  ],
};

/// An API key saved earlier, while the subscription is what is in use.
Future<void> _selectBoth(ModelSettings settings) async {
  await settings.save(
    endpoint: 'https://api.deepseek.com',
    model: 'deepseek-chat',
    key: 'saved-secret',
  );
  await settings.storage.write(
    key: settings.chatGpt.resolvedStorageKey,
    value: jsonEncode(_accounts()),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SpaceStorage.active = null;
  });

  test('nothing selected: cleared with nothing to undo', () async {
    final settings = ModelSettings(native: _Native(), headless: true);
    expect(await clearConversationSelectionWithUndo(settings), isNull);
  });

  test('an API selection round-trips through clear and restore', () async {
    final native = _Native();
    final settings = ModelSettings(native: native);
    await settings.save(
      endpoint: 'https://api.deepseek.com',
      model: 'deepseek-chat',
      key: 'saved-secret',
      protocol: ModelProtocol.responses,
    );
    final before = await settings.storage.readAll();
    final restore = await clearConversationSelectionWithUndo(settings);
    expect(await settings.hasConversationSelection(), isFalse);
    native.calls.clear();
    await restore!();
    expect(await settings.storage.readAll(), before);
    expect(await settings.chatGpt.active(), isNull);
    final config = (await settings.read())!;
    expect(config.key, 'saved-secret');
    expect(config.protocol, ModelProtocol.responses);
    expect(native.saved.single['protocol'], ModelProtocol.responses.name);
  });

  test('a ChatGPT route with a dormant API record comes back, '
      'and the API configuration is never projected', () async {
    final native = _Native();
    final settings = ModelSettings(native: native);
    await _selectBoth(settings);
    final before = await settings.storage.readAll();

    final restore = await clearConversationSelectionWithUndo(settings);
    expect(await settings.hasConversationSelection(), isFalse);
    final cleared = await _storedAccounts(settings);
    native.calls.clear();
    await restore!();

    expect(
      await settings.storage.read(key: ModelSettings.storageKey),
      before[ModelSettings.storageKey],
    );
    final restored = await _storedAccounts(settings);
    expect(restored['active'], 'test-client');
    // Only the choice came back; the accounts are the latest stored ones.
    expect(restored['accounts'], cleared['accounts']);
    expect((await settings.chatGpt.active())!['model'], 'gpt-test');
    expect(native.saved, isNotEmpty);
    for (final args in native.saved) {
      expect(args['protocol'], ModelProtocol.chatgptResponses.name);
      expect(args['key'], isNot('saved-secret'));
    }
    expect((await settings.read())!.protocol, ModelProtocol.chatgptResponses);
  });

  test('tokens rotated after the snapshot survive Undo', () async {
    final native = _Native();
    final settings = ModelSettings(native: native);
    await _selectBoth(settings);

    final restore = await clearConversationSelectionWithUndo(settings);
    // A refresh that was in flight saves its new tokens after the snapshot.
    await _editAccounts(settings, (data) {
      final account = (data['accounts'] as List).single as Map;
      account['access_token'] = 'rotated-access-token';
      account['refresh_token'] = 'rotated-refresh-token';
    });
    final latest = await _storedAccounts(settings);
    native.calls.clear();
    await restore!();

    final restored = await _storedAccounts(settings);
    expect(restored['active'], 'test-client');
    expect(restored['accounts'], latest['accounts']);
    final account = (await settings.chatGpt.active())!;
    expect(account['refresh_token'], 'rotated-refresh-token');
    expect((await settings.read())!.key, 'rotated-access-token');
    for (final args in native.saved) {
      expect(args['key'], 'rotated-access-token');
    }
  });

  for (final (name, edit) in [
    (
      'signed out',
      (Map<String, dynamic> data) {
        final account = (data['accounts'] as List).single as Map;
        account
          ..remove('access_token')
          ..remove('refresh_token');
      },
    ),
    ('removed', (Map<String, dynamic> data) => data['accounts'] = []),
  ]) {
    test('an account $name before Undo leaves the trial model', () async {
      final native = _Native();
      final settings = ModelSettings(native: native);
      await _selectBoth(settings);

      final restore = await clearConversationSelectionWithUndo(settings);
      await _editAccounts(settings, edit);
      final cleared = await settings.storage.readAll();
      native.calls.clear();

      await expectLater(restore!(), throwsA(anything));

      expect(await settings.storage.readAll(), cleared);
      expect(await settings.hasConversationSelection(), isFalse);
      expect(native.saved, isEmpty);
    });
  }

  test('a turn read during Undo never takes the dormant API key', () async {
    final storage = _GatedStorage();
    final native = _Native();
    final settings = ModelSettings(storage: storage, native: native);
    await _selectBoth(settings);
    final restore = await clearConversationSelectionWithUndo(settings);

    // The turn sees no active account, then stalls reading the API record.
    storage.gateKey = ModelSettings.storageKey;
    final turn = settings.read();
    await storage.hit.future;
    // Undo restores the account, then the API record, while it waits.
    await restore!();
    storage.release.complete();

    final config = await turn;
    expect(config!.protocol, ModelProtocol.chatgptResponses);
    expect(config.key, isNot('saved-secret'));
  });

  test(
    'a failed second write leaves the trial model, not a third state',
    () async {
      final storage = _FailingStorage();
      final native = _Native();
      final settings = ModelSettings(storage: storage, native: native);
      await _selectBoth(settings);

      final restore = await clearConversationSelectionWithUndo(settings);
      final cleared = await storage.readAll();
      storage.failKey = ModelSettings.storageKey;
      native.calls.clear();

      await expectLater(restore!(), throwsStateError);

      expect(await storage.readAll(), cleared);
      expect(await settings.hasConversationSelection(), isFalse);
      expect(native.saved, isEmpty);
    },
  );

  test('Undo never overwrites a model picked after the clear', () async {
    final native = _Native();
    final settings = ModelSettings(native: native);
    await settings.save(
      endpoint: 'https://api.deepseek.com',
      model: 'deepseek-chat',
      key: 'old-secret',
      protocol: ModelProtocol.responses,
    );
    final restore = await clearConversationSelectionWithUndo(settings);
    await settings.save(
      endpoint: 'https://api.moonshot.cn/v1',
      model: 'kimi-k2',
      key: 'new-secret',
      protocol: ModelProtocol.responses,
    );
    final picked = await settings.storage.readAll();
    await expectLater(
      restore!(),
      throwsA(
        isA<StateError>().having(
          (e) => e.message,
          'message',
          'conversation_selection_changed',
        ),
      ),
    );
    expect(await settings.storage.readAll(), picked);
    expect((await settings.read())!.key, 'new-secret');
  });

  test('a failed projection puts the trial model back', () async {
    final native = _Native();
    final settings = ModelSettings(native: native);
    await _selectBoth(settings);

    final restore = await clearConversationSelectionWithUndo(settings);
    final cleared = await settings.storage.readAll();
    native.rejectSave = true;

    await expectLater(restore!(), throwsA(anything));

    expect(await settings.storage.readAll(), cleared);
    expect(await settings.hasConversationSelection(), isFalse);
    expect(native.calls.last.$1, 'clearModelSettings');
  });

  test('Undo writes to the Space it was cleared in', () async {
    const first = SpaceRecord(
      id: 'local-one',
      name: 'One',
      mode: SpaceMode.standalone,
    );
    const second = SpaceRecord(
      id: 'local-two',
      name: 'Two',
      mode: SpaceMode.standalone,
    );
    final native = _Native();
    final settings = SpaceStorage.runScoped(
      first,
      () => ModelSettings(native: native),
    );
    await _selectBoth(settings);
    final before = await settings.storage.readAll();
    expect(
      before.keys,
      contains('${ModelSettings.storageKey}.space.local-one'),
    );
    expect(
      before.keys,
      contains('${ChatGptAccounts.storageKey}.space.local-one'),
    );

    final restore = await SpaceStorage.runScoped(
      first,
      () => clearConversationSelectionWithUndo(settings),
    );
    native.calls.clear();
    await SpaceStorage.runScoped(second, () => restore!());

    final after = await settings.storage.readAll();
    expect(after.keys.toSet(), before.keys.toSet());
    expect(
      after['${ModelSettings.storageKey}.space.local-one'],
      before['${ModelSettings.storageKey}.space.local-one'],
    );
    expect((await settings.chatGpt.active())!['client_id'], 'test-client');
    expect(after.keys.where((k) => k.contains('local-two')), isEmpty);
    expect(native.saved.single['space_id'], first.id);
  });
}
