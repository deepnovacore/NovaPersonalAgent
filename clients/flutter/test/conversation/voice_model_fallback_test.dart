import 'dart:async';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/agent/local_agent.dart';
import 'package:nova_mobile/agent_core/model_client.dart';
import 'package:nova_mobile/agent_core/model_settings.dart';
import 'package:nova_mobile/conversation/chat_voice.dart';
import 'package:nova_mobile/personal/local_diary.dart';
import 'package:nova_mobile/space/space_storage.dart';

class _Native implements LocalAgent {
  @override
  Future<dynamic> call(
    String method, [
    Map<String, dynamic> input = const {},
  ]) async {}
}

/// Fails on [failing] endpoints, answers 'voiced' elsewhere.
class _Client extends ModelClient {
  _Client(this.used, this.failing);
  final List<String> used;
  final Set<String> failing;
  @override
  Stream<Map<String, dynamic>> stream(
    ModelConfiguration configuration,
    List<Map<String, dynamic>> messages, {
    List<Map<String, dynamic>> tools = const [],
  }) async* {
    used.add(configuration.endpoint);
    if (failing.contains(configuration.endpoint)) {
      throw StateError('provider_failed');
    }
    yield {'content': 'voiced'};
  }
}

const _input = ChatVoiceInput(source: 'schedule', title: 't', report: 'r');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late ModelSettings models;
  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    SpaceStorage.active = null;
    models = ModelSettings(native: _Native());
    await models.save(
      endpoint: 'https://chat.example/v1',
      model: 'chat',
      key: 'chat-key',
    );
    await models.credentials.save(
      endpoint: geminiOpenAiEndpoint,
      key: 'gemini-key',
    );
  });
  tearDown(() => SpaceStorage.active = null);

  test('a failing Gemini key falls back to the support model', () async {
    final used = <String>[];
    final writer = settingsChatVoiceWriter(
      models,
      client: (_) => _Client(used, {geminiOpenAiEndpoint}),
    );
    expect(await writer(_input, const Duration(seconds: 5)), 'voiced');
    expect(used, [geminiOpenAiEndpoint, 'https://chat.example/v1']);
  });

  test('a model the grants do not name never reads the report', () async {
    final used = <String>[];
    final writer = settingsChatVoiceWriter(
      models,
      client: (_) => _Client(used, const {}),
      allowed: (model) async => model.endpoint != geminiOpenAiEndpoint,
    );
    expect(await writer(_input, const Duration(seconds: 5)), 'voiced');
    expect(used, ['https://chat.example/v1']);
    await expectLater(
      settingsChatVoiceWriter(
        models,
        client: (_) => _Client(used, const {}),
        allowed: (_) async => false,
      )(_input, const Duration(seconds: 5)),
      throwsA(
        isA<StateError>().having((e) => e.message, 'm', 'not_authorized'),
      ),
    );
  });

  test('the diary falls back to the support model too', () async {
    final used = <String>[];
    final text = await settingsDiaryModel(
      models,
      client: (_) => _Client(used, {geminiOpenAiEndpoint}),
    )(const [], Completer<void>().future);
    expect(text, 'voiced');
    expect(used, [geminiOpenAiEndpoint, 'https://chat.example/v1']);
  });
}
