import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:nova_mobile/agent_core/agent_core_host.dart';
import 'package:nova_mobile/agent_core/agent_workspace.dart';
import 'package:nova_mobile/agent_core/model_catalog.dart';
import 'package:nova_mobile/agent_core/model_client.dart';
import 'package:nova_mobile/agent_core/model_settings.dart';
import 'package:nova_mobile/agent_core/tool_registry.dart';
import 'package:nova_mobile/agent_core/vision_support.dart';
import 'package:nova_mobile/conversation/local_chat_panel.dart';
import 'package:nova_mobile/conversation/local_conversation_store.dart';
import 'package:nova_mobile/local_models/local_model_catalog.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'agent_core_test.dart' show MemoryPersistence;
import 'agent_host_capabilities_test.dart'
    show PromptModel, authorConfiguration;

final png = Uint8List.fromList([
  ...[0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a],
  ...List.filled(24, 1),
]);

class ModelOf extends ModelSettings {
  ModelOf(this.model);
  String? model;
  @override
  Future<ModelConfiguration?> read() async => model == null
      ? null
      : ModelConfiguration(
          endpoint: 'https://model.example/v1',
          model: model!,
          key: 'k',
        );
}

class FixedSettings extends ModelSettings {
  FixedSettings(this.config);
  final ModelConfiguration config;
  @override
  Future<ModelConfiguration?> read() async => config;
}

class RefusingModel extends ModelClient {
  @override
  Stream<Map<String, dynamic>> stream(
    ModelConfiguration config,
    List<Map<String, dynamic>> messages, {
    List<Map<String, dynamic>> tools = const [],
  }) async* {
    throw const ModelRequestFailure(
      'model_http_400',
      status: 400,
      body: '{"error":{"message":"This model does not support image input"}}',
    );
  }
}

ToolRunner toolsWith(AgentWorkspace workspace) => ToolRunner(
  registry: ToolRegistry(
    snapshot: () => {},
    mutate: (_, {required operationId}) async => {},
    hasConflict: () => false,
    fetch: (_) async => {},
    workspace: workspace,
  ),
  journal: ToolJournal(MemoryPersistence()),
);

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    VisionCapabilityCache.resetForTest();
  });

  test('model names map to vision support', () {
    for (final id in [
      'gpt-4o-mini',
      'openai/gpt-5.1',
      'anthropic/claude-sonnet-4.5',
      'gemini-2.5-flash',
      'qwen3-vl-plus',
      'qwen-vl-max',
      'glm-4.5v',
      'doubao-seed-1-6-250615',
    ]) {
      expect(visionSupportByName(id), VisionSupport.supported, reason: id);
    }
    for (final id in [
      'deepseek-chat',
      'deepseek-reasoner',
      'qwen-plus',
      'glm-4.6',
      'kimi-k2-0905',
      'o3-mini',
    ]) {
      expect(visionSupportByName(id), VisionSupport.unsupported, reason: id);
    }
    expect(visionSupportByName('my-local-model'), VisionSupport.unknown);
  });

  test('on-device models read pictures only on their own phone', () async {
    ModelConfiguration local(String id) => ModelConfiguration(
      endpoint: localModelEndpoint,
      model: id,
      key: '',
      protocol: ModelProtocol.local,
    );
    for (final android in [false, true]) {
      expect(
        await visionSupportFor(local(iosLocalLlmId), android: android),
        VisionSupport.supported,
      );
    }
    for (final id in androidLocalLlmIds) {
      expect(
        await visionSupportFor(local(id), android: false),
        VisionSupport.unsupported,
        reason: 'iOS cannot run $id',
      );
      expect(
        await visionSupportFor(local(id), android: true),
        VisionSupport.supported,
      );
    }
  });

  test('a listing overrides the name and survives a restart', () async {
    final config = ModelConfiguration(
      endpoint: 'https://model.example/v1/',
      model: 'my-local-model',
      key: 'k',
    );
    expect(await visionSupportFor(config), VisionSupport.unknown);
    await VisionCapabilityCache.record('https://model.example/v1', [
      const ListedModel(id: 'my-local-model', vision: true),
      const ListedModel(id: 'silent'),
    ]);
    VisionCapabilityCache.resetForTest();
    expect(await visionSupportFor(config), VisionSupport.supported);
    expect(await visionSupportFor(null), VisionSupport.unsupported);
  });

  test('images become content parts in both protocols', () {
    final message = {
      'role': 'user',
      'content': 'What is this?',
      '_nova_images': [
        {'media_type': 'image/png', 'data': 'AAA'},
        {'media_type': 'image/jpeg', 'data': 'BBB'},
      ],
    };
    final chat = modelRequestBody(
      ModelConfiguration(
        endpoint: 'https://a.example/v1',
        model: 'm',
        key: 'k',
      ),
      [message],
      const [],
    );
    final sent = (chat['messages'] as List).single as Map;
    expect(sent.containsKey('_nova_images'), isFalse);
    expect(sent['content'], [
      {'type': 'text', 'text': 'What is this?'},
      {'type': 'text', 'text': '[image 1]'},
      {
        'type': 'image_url',
        'image_url': {'url': 'data:image/png;base64,AAA'},
      },
      {'type': 'text', 'text': '[image 2]'},
      {
        'type': 'image_url',
        'image_url': {'url': 'data:image/jpeg;base64,BBB'},
      },
    ]);
    final responses = modelRequestBody(
      ModelConfiguration(
        endpoint: 'https://a.example/v1',
        model: 'm',
        key: 'k',
        protocol: ModelProtocol.responses,
      ),
      [
        {...message, 'content': ''},
      ],
      const [],
    );
    final item = (responses['input'] as List).single as Map;
    expect((item['content'] as List).first, {
      'type': 'input_text',
      'text': '[image 1]',
    });
    expect((item['content'] as List)[1], {
      'type': 'input_image',
      'image_url': 'data:image/png;base64,AAA',
    });
  });

  group('with a workspace', () {
    late Directory root;
    late AgentWorkspace workspace;
    setUp(() async {
      root = await Directory.systemTemp.createTemp('nova-images');
      workspace = AgentWorkspace(Directory('${root.path}/ws'));
      await workspace.initialize();
    });
    tearDown(() => root.delete(recursive: true));

    test('imports only real image bytes', () async {
      final saved = await workspace.importImage(png);
      expect(saved['kind'], 'image');
      expect(saved['media_type'], 'image/png');
      expect(saved['path'], endsWith('/photo.png'));
      expect(await workspace.documentSnapshot(saved['path'] as String), png);
      await expectLater(
        workspace.importImage(Uint8List.fromList(utf8.encode('<svg/>'))),
        throwsA(isA<AgentFailure>()),
      );
    });

    test('sends photos with the turn and keeps them on the message', () async {
      final store = ConversationStore(MemoryPersistence());
      await store.open();
      final id = await store.create();
      final model = PromptModel();
      final host = AgentCoreHost(
        store: store,
        settings: ModelOf('qwen3-vl-plus'),
        clientFactory: () => model,
        tools: toolsWith(workspace),
      );
      addTearDown(host.dispose);
      final saved = await workspace.importImage(png);
      await host.send(id, '', images: [saved]);
      expect(host.error, isNull);
      final user = (store.conversation(id)['messages'] as List).firstWhere(
        (m) => m['role'] == 'user',
      );
      expect(user['images'], [
        {'path': saved['path'], 'media_type': 'image/png'},
      ]);
      final sent = model.sent.lastWhere((m) => m['role'] == 'user');
      expect(sent['_nova_images'], [
        {'media_type': 'image/png', 'data': base64Encode(png)},
      ]);
    });

    test('only the latest three photo turns stay attached', () async {
      final store = ConversationStore(MemoryPersistence());
      await store.open();
      final id = await store.create();
      final model = PromptModel();
      final host = AgentCoreHost(
        store: store,
        settings: ModelOf('gpt-4o'),
        clientFactory: () => model,
        tools: toolsWith(workspace),
      );
      addTearDown(host.dispose);
      for (var i = 0; i < 4; i++) {
        await host.send(
          id,
          'turn $i',
          images: [await workspace.importImage(png)],
        );
      }
      final users = model.sent.where((m) => m['role'] == 'user').toList();
      expect(users, hasLength(4));
      expect(users.first.containsKey('_nova_images'), isFalse);
      expect(users.first['content'], contains('no longer attached'));
      expect(users.skip(1).every((m) => m['_nova_images'] != null), isTrue);
    });

    test('a refused image names the cause and remembers it', () async {
      final store = ConversationStore(MemoryPersistence());
      await store.open();
      final id = await store.create();
      final host = AgentCoreHost(
        store: store,
        settings: ModelOf('my-local-model'),
        clientFactory: RefusingModel.new,
        tools: toolsWith(workspace),
      );
      addTearDown(host.dispose);
      await host.send(id, 'look', images: [await workspace.importImage(png)]);
      expect(host.error, 'model_vision_unsupported');
      await Future<void>.delayed(Duration.zero);
      expect(
        await visionSupportFor(
          ModelConfiguration(
            endpoint: 'https://model.example/v1',
            model: 'my-local-model',
            key: 'k',
          ),
        ),
        VisionSupport.unsupported,
      );
    });

    test('every on-device model gets the pictures', () async {
      for (final model in iosLocalLlmIds) {
        final config = ModelConfiguration(
          endpoint: localModelEndpoint,
          model: model,
          key: '',
          protocol: ModelProtocol.local,
        );
        expect(await visionSupportFor(config), VisionSupport.supported);
        final store = ConversationStore(MemoryPersistence());
        await store.open();
        final id = await store.create();
        final client = PromptModel();
        final host = AgentCoreHost(
          store: store,
          settings: FixedSettings(config),
          clientFactory: () => client,
          tools: toolsWith(workspace),
        );
        addTearDown(host.dispose);
        await host.send(id, 'look', images: [await workspace.importImage(png)]);
        expect(host.error, isNull);
        expect(client.sent.any((m) => m['_nova_images'] != null), isTrue);
      }
    });

    test('the text-only trial refuses photos', () async {
      final store = ConversationStore(MemoryPersistence());
      await store.open();
      final id = await store.create();
      final host = AgentCoreHost(
        store: store,
        settings: ModelOf(null),
        experienceModel: authorConfiguration,
        clientFactory: PromptModel.new,
        tools: toolsWith(workspace),
      );
      addTearDown(host.dispose);
      await host.send(id, 'hi', images: [await workspace.importImage(png)]);
      expect(host.error, 'experience_attachments_unsupported');
    });

    Future<(AgentCoreHost, String)> pumpPanel(
      WidgetTester tester,
      String? model,
    ) async {
      final store = ConversationStore(MemoryPersistence());
      await tester.runAsync(store.open);
      final id = (await tester.runAsync(store.create))!;
      final host = AgentCoreHost(
        store: store,
        settings: ModelOf(model),
        tools: toolsWith(workspace),
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: LocalChatPanel(
              host: host,
              conversationId: id,
              onChooseModel: () {},
            ),
          ),
        ),
      );
      await tester.pump();
      return (host, id);
    }

    testWidgets('the plus key offers camera, photos and files', (tester) async {
      final (host, _) = await pumpPanel(tester, 'gpt-4o');
      expect(find.byIcon(LucideIcons.paperclip), findsNothing);
      await tester.tap(find.byKey(const ValueKey('attach-menu')));
      await tester.pumpAndSettle();
      expect(find.text('拍照'), findsOneWidget);
      expect(find.text('相册'), findsOneWidget);
      expect(find.text('文件'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      host.dispose();
    });

    testWidgets('a text-only model greys photos in the menu, with why', (
      tester,
    ) async {
      final (host, _) = await pumpPanel(tester, 'deepseek-chat');
      await tester.tap(find.byKey(const ValueKey('attach-menu')));
      await tester.pumpAndSettle();
      expect(find.text('当前模型看不懂图片'), findsNWidgets(2));
      final photos = tester.widget<ListTile>(
        find.byKey(const ValueKey('attach-photos')),
      );
      expect(photos.enabled, isFalse);
      expect(
        tester
            .widget<ListTile>(find.byKey(const ValueKey('attach-file')))
            .enabled,
        isTrue,
      );
      await tester.tap(find.byKey(const ValueKey('attach-photos')));
      await tester.pumpAndSettle();
      // Nothing happens: the sheet stays and no dialog opens.
      expect(find.byKey(const ValueKey('vision-unsupported')), findsNothing);
      expect(find.text('文件'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      host.dispose();
    });

    testWidgets('sent photos show in the conversation and open full screen', (
      tester,
    ) async {
      final saved = (await tester.runAsync(() => workspace.importImage(png)))!;
      final (host, id) = await pumpPanel(tester, 'gpt-4o');
      await tester.runAsync(
        () => host.store.append(id, {
          'role': 'user',
          'content': 'Here',
          'images': [
            {'path': saved['path'], 'media_type': 'image/png'},
          ],
        }),
      );
      await tester.pump();
      final tile = find.byKey(ValueKey('message-image:${saved['path']}'));
      expect(tile, findsOneWidget);
      expect(find.text('Here'), findsOneWidget);
      await tester.tap(tile);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('image-viewer-close')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('image-viewer-close')));
      await tester.pumpAndSettle();
      await tester.pumpWidget(const SizedBox());
      host.dispose();
    });
  });
}
