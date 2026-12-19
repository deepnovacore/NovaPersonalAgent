import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/agent/local_agent.dart';
import 'package:nova_mobile/agent_core/ios_model_client.dart';
import 'package:nova_mobile/agent_core/model_client.dart';
import 'package:nova_mobile/agent_core/model_probe.dart';
import 'package:nova_mobile/agent_core/model_settings.dart';
import 'package:nova_mobile/agent_core/vision_support.dart';
import 'package:nova_mobile/local_models/local_model_catalog.dart';
import 'package:nova_mobile/settings/model_settings_backend.dart';
import 'package:nova_mobile/space/space_storage.dart';

class _Native implements LocalAgent {
  final calls = <(String, Map<String, dynamic>)>[];
  @override
  Future<dynamic> call(
    String method, [
    Map<String, dynamic> input = const {},
  ]) async => calls.add((method, input));
  Iterable<String> get methods => calls.map((c) => c.$1);
}

final _local = ModelConfiguration(
  endpoint: localModelEndpoint,
  model: iosLocalLlmId,
  key: '',
  protocol: ModelProtocol.local,
);

Matcher _code(String code) =>
    throwsA(isA<AgentFailure>().having((e) => e.code, 'code', code));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SpaceStorage.active = null;
  });

  group('ModelConfiguration', () {
    test('local needs no URL or key and never yields a request address', () {
      expect(_local.isLocal, isTrue);
      expect(_local.toJson(), {
        'endpoint': localModelEndpoint,
        'model': iosLocalLlmId,
        'key': '',
        'protocol': 'local',
      });
      expect(() => _local.requestUri, _code('local_model_unsupported'));
      expect(_local.sessionHeader, isNull);
      expect(_local.supportsJsonObject, isFalse);
      expect(_local.isExperienceGateway, isFalse);
      expect(_local.isOfficialDeepSeekFlash, isFalse);
    });

    test('local and its endpoint only come together, without a key', () {
      for (final build in [
        () => ModelConfiguration(
          endpoint: localModelEndpoint,
          model: 'm',
          key: '',
        ),
        () => ModelConfiguration(
          endpoint: 'https://model.example/v1',
          model: 'm',
          key: '',
          protocol: ModelProtocol.local,
        ),
        () => ModelConfiguration(
          endpoint: localModelEndpoint,
          model: 'm',
          key: 'secret',
          protocol: ModelProtocol.local,
        ),
        () => ModelConfiguration(
          endpoint: localModelEndpoint,
          model: ' ',
          key: '',
          protocol: ModelProtocol.local,
        ),
      ]) {
        expect(build, _code('invalid_model_settings'));
      }
    });

    test(
      'network clients and probing refuse a local configuration; it reads photos',
      () async {
        await expectLater(
          ModelClient().stream(_local, const []),
          emitsError(
            isA<AgentFailure>().having(
              (e) => e.code,
              'code',
              'local_model_unsupported',
            ),
          ),
        );
        const transfer = MethodChannel('nova/model_transfer/v1');
        final calls = <MethodCall>[];
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(
              transfer,
              (call) async => calls.add(call),
            );
        await expectLater(
          IosModelClient().stream(_local, const []),
          emitsError(
            isA<AgentFailure>().having(
              (e) => e.code,
              'code',
              'local_model_unsupported',
            ),
          ),
        );
        expect(calls, isEmpty);
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(transfer, null);
        final probe = await probeModelTool(_local);
        expect(
          probe,
          isA<ProbeFailed>().having(
            (p) => p.error.code,
            'code',
            'local_model_unsupported',
          ),
        );
        expect(await visionSupportFor(_local), VisionSupport.supported);
      },
    );
  });

  group('ModelSettings.useLocal', () {
    test(
      'reads back without credentials and clears the native projection',
      () async {
        final native = _Native();
        final settings = ModelSettings(native: native);
        await settings.save(
          endpoint: 'https://model.example/v1',
          model: 'cloud',
          key: 'secret',
        );
        expect(native.methods, contains('saveModelSettings'));
        native.calls.clear();

        await settings.useLocal(iosLocalLlmId);
        final read = (await settings.read())!;
        expect(read.toJson(), _local.toJson());
        expect((await settings.readApiKey())!.toJson(), _local.toJson());
        expect(await settings.hasConversationSelection(), isTrue);
        expect(await settings.chatGpt.active(), isNull);
        expect(native.methods, contains('clearModelSettings'));
        expect(native.methods, isNot(contains('saveModelSettings')));

        // Later projections never send the local selection to native tasks.
        await settings.syncNative();
        await settings.refreshApiKeyProjection();
        await settings.useApiKey();
        expect(native.methods, isNot(contains('saveModelSettings')));
        expect(
          native.calls.where((c) => c.$1 == 'clearModelSettings'),
          isNotEmpty,
        );
        // The cloud key is still there for when the user switches back.
        expect(await settings.credentials.list(), hasLength(1));
      },
    );

    test(
      'switching back restores the cloud model the local one replaced',
      () async {
        final native = _Native();
        final settings = ModelSettings(native: native);
        // Nothing was ever left for the local model: nothing to go back to.
        expect(await settings.useLastCloud(), isFalse);
        await settings.useLocal(iosLocalLlmId);
        expect(await settings.useLastCloud(), isFalse);
        expect((await settings.read())!.isLocal, isTrue);

        await settings.save(
          endpoint: 'https://model.example/v1',
          model: 'cloud',
          key: 'secret',
        );
        await settings.useLocal(iosLocalLlmId);
        // Choosing local again keeps the cloud model it first replaced.
        await settings.useLocal(iosLocalLlmId);
        native.calls.clear();
        expect(await settings.useLastCloud(), isTrue);
        final read = (await settings.read())!;
        expect(read.model, 'cloud');
        expect(read.key, 'secret');
        expect(read.isLocal, isFalse);
        expect(native.methods, contains('saveModelSettings'));
      },
    );

    test('a cloud model picked since is kept, not replaced', () async {
      final settings = ModelSettings(native: _Native());
      await settings.save(
        endpoint: 'https://model.example/v1',
        model: 'first',
        key: 'secret',
      );
      await settings.useLocal(iosLocalLlmId);
      await settings.save(
        endpoint: 'https://model.example/v1',
        model: 'second',
        key: 'secret',
      );
      expect(await settings.useLastCloud(), isTrue);
      expect((await settings.read())!.model, 'second');
      // A clear made since is kept too: nothing to go back to.
      await settings.useLocal(iosLocalLlmId);
      await settings.clearConversationSelection();
      expect(await settings.useLastCloud(), isFalse);
      expect(await settings.hasConversationSelection(), isFalse);
    });

    test(
      'switching back fails, changing nothing, once its key is gone',
      () async {
        final settings = ModelSettings(native: _Native());
        await settings.save(
          endpoint: 'https://model.example/v1',
          model: 'cloud',
          key: 'secret',
        );
        await settings.useLocal(iosLocalLlmId);
        final [credential] = await settings.credentials.list();
        await settings.credentials.delete(credential.id);
        expect(await settings.useLastCloud(), isFalse);
        expect((await settings.read())!.isLocal, isTrue);
      },
    );

    test('a cloud model can be chosen again after the local one', () async {
      final native = _Native();
      final settings = ModelSettings(native: native);
      await settings.useLocal(iosLocalLlmId);
      await settings.save(
        endpoint: 'https://model.example/v1',
        model: 'cloud',
        key: 'secret',
      );
      expect((await settings.read())!.model, 'cloud');
      expect(native.calls.last.$1, 'saveModelSettings');
      expect(native.calls.last.$2['protocol'], 'chatCompletions');
    });

    test('native tasks are told the session header a provider needs', () async {
      final native = _Native();
      final settings = ModelSettings(native: native);
      await settings.save(
        endpoint: 'https://opencode.ai/inference/go/v1',
        model: 'glm-5.3',
        key: 'secret',
      );
      await settings.read();
      final saved = native.calls.lastWhere((c) => c.$1 == 'saveModelSettings');
      expect(saved.$2['session_header'], 'x-opencode-session');
      // The id is per task, made natively; it is never projected.
      expect(saved.$2.containsKey('session_id'), isFalse);
      await settings.save(
        endpoint: 'https://model.example/v1',
        model: 'cloud',
        key: 'secret',
      );
      await settings.read();
      expect(
        native.calls
            .lastWhere((c) => c.$1 == 'saveModelSettings')
            .$2
            .containsKey('session_header'),
        isFalse,
      );
    });

    test('local is never stored as a provider or support route', () async {
      final settings = ModelSettings(native: _Native());
      expect(
        () => settings.save(
          endpoint: localModelEndpoint,
          model: iosLocalLlmId,
          key: '',
          protocol: ModelProtocol.local,
        ),
        _code('invalid_model_settings'),
      );
      expect(
        () => settings.saveSupport(
          endpoint: localModelEndpoint,
          model: iosLocalLlmId,
          credentialId: 'x',
          protocol: ModelProtocol.local,
        ),
        _code('invalid_model_settings'),
      );
      expect(
        () => settings.credentials.save(
          endpoint: 'https://model.example/v1',
          key: 'k',
          protocol: ModelProtocol.local,
        ),
        _code('invalid_model_settings'),
      );
      expect(await settings.credentials.list(), isEmpty);
    });

    test('support work never falls back to the local model', () async {
      final settings = ModelSettings(native: _Native());
      await settings.useLocal(iosLocalLlmId);
      expect(await settings.readForPurpose(ModelPurpose.support), isNull);
      expect(
        (await settings.readForPurpose(ModelPurpose.conversationText))!.isLocal,
        isTrue,
      );
      final credential = await settings.credentials.save(
        endpoint: 'https://support.example/v1',
        key: 'support-key',
      );
      await settings.saveSupport(
        endpoint: 'https://support.example/v1',
        model: 'helper',
        credentialId: credential.id,
      );
      final support = (await settings.readForPurpose(ModelPurpose.support))!;
      expect(support.model, 'helper');
      expect(support.isLocal, isFalse);
    });

    test('the provider editor opens as a fresh cloud choice', () async {
      final settings = ModelSettings(native: _Native());
      await settings.credentials.save(
        endpoint: 'https://api.openai.com/v1',
        key: 'k',
      );
      await settings.useLocal(iosLocalLlmId);
      final view = await LocalModelSettingsBackend(settings).load();
      expect(view.protocol, isNot(ModelProtocol.local));
      expect(view.endpoint, isNot(localModelEndpoint));
      await expectLater(
        LocalModelSettingsBackend(settings).save(
          const ModelSettingsInput(
            providerId: null,
            endpoint: localModelEndpoint,
            model: iosLocalLlmId,
            protocol: ModelProtocol.local,
          ),
        ),
        _code('invalid_model_settings'),
      );
    });
  });
}
