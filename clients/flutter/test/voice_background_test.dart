import 'dart:io';
import 'package:flutter/services.dart';
import 'package:nova_mobile/voice/providers/qwen_realtime_voice_provider.dart';
import 'dart:async';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/conversation/local_conversation_store.dart';
import 'package:nova_mobile/voice/phone_voice_session.dart';
import 'package:nova_mobile/voice/voice_companion.dart';
import 'agent_core_test.dart' show MemoryPersistence;
import 'package:nova_mobile/agent_core/agent_core_host.dart';
import 'package:nova_mobile/agent_core/model_settings.dart';
import 'phone_voice_session_test.dart'
    show VoiceAudio, TestVoiceProvider, settle, FactBridge;

class FakeCompanion implements VoiceCompanion {
  @override
  Future<bool> Function()? onRestore;
  final events = StreamController<String>.broadcast(sync: true);
  Completer<void>? acquiring;
  bool fail = false, failStop = false;
  Object failure = StateError('native_unavailable');
  int starts = 0, stops = 0;
  final states = <bool>[];
  final darks = <bool>[];
  @override
  Stream<String> get actions => events.stream;
  @override
  Future<void> start() async {
    starts++;
    await acquiring?.future;
    if (fail) throw failure;
  }

  @override
  Future<void> stop() async {
    stops++;
    if (failStop) throw StateError('native_stop_failed');
  }

  @override
  Future<void> update({
    required bool muted,
    String status = 'listening',
    String language = 'zh',
    bool dark = false,
  }) async {
    states.add(muted);
    darks.add(dark);
  }

  @override
  Future<bool> minimize() async => true;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late FakeCompanion companion;
  late VoiceAudio audio;
  late TestVoiceProvider provider;
  late PhoneVoiceSession session;
  late String conversation;
  setUp(() async {
    final store = ConversationStore(MemoryPersistence());
    await store.open();
    conversation = await store.create();
    companion = FakeCompanion();
    audio = VoiceAudio();
    provider = TestVoiceProvider();
    session = PhoneVoiceSession(
      audio: audio,
      requestMicrophone: () async => true,
      store: store,
      companion: companion,
    );
  });
  tearDown(() async {
    await session.stop();
    session.dispose();
    await settle();
    await companion.events.close();
    await audio.controller.close();
    await provider.controller.close();
  });
  Future<void> start() =>
      session.start(provider: provider, conversation: conversation);
  test(
    'PiP restore opens only the active call and PiP failure does not end audio',
    () async {
      var restored = 0;
      session.onRestorePresentation = () async {
        restored++;
        return true;
      };
      await start();
      companion.events.add('pipSupported');
      companion.events.add('pipActive');
      expect(session.floatingSupported, isTrue);
      expect(session.floatingActive, isTrue);
      expect(await companion.onRestore!(), isTrue);
      expect(restored, 1);
      companion.events.add('pipFailed');
      expect(session.floatingActive, isFalse);
      expect(session.active, isTrue);
      expect(provider.closes, 0);
      await session.stop();
      expect(await companion.onRestore!(), isFalse);
      expect(restored, 1);
    },
  );
  test('background keeps capture and provider until explicit end', () async {
    await start();
    session.didChangeAppLifecycleState(AppLifecycleState.paused);
    await settle();
    expect(session.active, isTrue);
    expect(provider.closes, 0);
    await session.stop();
    expect(companion.stops, 1);
    expect(provider.closes, 1);
  });
  test('companion cleanup failure preserves the original call error', () async {
    await start();
    companion.failStop = true;
    provider.controller.addError(StateError('provider_failed'));
    await session.stop();
    expect(session.error, 'provider_failed');
    expect(session.cleanupError, 'call_stop_failed');
    expect(provider.closes, 1);
  });
  test('stop during native acquisition cannot leak a late service', () async {
    companion.acquiring = Completer<void>();
    final starting = start();
    await settle();
    final stopping = session.stop();
    companion.acquiring!.complete();
    await starting;
    await stopping;
    expect(session.active, isFalse);
    expect(companion.stops, 1);
    expect(audio.generation, isNull);
  });
  test('a running delegated task holds a realtime call open', () async {
    final previousHttp = HttpOverrides.current;
    HttpOverrides.global = null;
    addTearDown(() => HttpOverrides.global = previousHttp);
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    server.listen((request) async {
      request.response.statusCode = 503;
      await request.response.close();
    });
    final realtime = QwenRealtimeVoiceProvider(
      endpoint: 'ws://127.0.0.1:${server.port}/live',
      model: 'test-model',
      apiKey: 'test-key',
      voice: 'test-voice',
    );
    final host = AgentCoreHost(store: session.store, settings: ModelSettings());
    final bridge = FactBridge(host);
    addTearDown(() async {
      bridge.dispose();
      host.dispose();
      await bridge.facts.close();
    });
    session.attachDelegates(bridge);
    await session.start(provider: realtime, conversation: conversation);
    await settle();
    expect(realtime.holdOpen, isNotNull);
    expect(realtime.holdOpen!(), isFalse);
    bridge.id = 'running-task';
    expect(realtime.holdOpen!(), isTrue);
    bridge.id = null;
    expect(realtime.holdOpen!(), isFalse);
  });
  for (final status in [401, 403, 404, 429, 503]) {
    test('HTTP $status survives provider startup and cleanup', () async {
      final previousHttp = HttpOverrides.current;
      HttpOverrides.global = null;
      addTearDown(() => HttpOverrides.global = previousHttp);
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((request) async {
        request.response.statusCode = status;
        request.response.write('private response body');
        await request.response.close();
      });
      final realtime = QwenRealtimeVoiceProvider(
        endpoint: 'ws://127.0.0.1:${server.port}/live',
        model: 'test-model',
        apiKey: 'secret-test-key',
        voice: 'test-voice',
      );
      await session.start(provider: realtime, conversation: conversation);
      await settle();
      expect(session.error, 'connection_http_$status');
      expect(session.active, isFalse);
      expect(audio.generation, isNull);
    });
  }
  test(
    'native startup error code survives without its sensitive details',
    () async {
      companion.fail = true;
      companion.failure = PlatformException(
        code: 'call_controls_failed',
        message: 'private details',
      );
      await start();
      expect(session.error, 'native_call_controls_failed');
    },
  );
  test(
    'startup diagnostics identify the stage without exception contents',
    () async {
      final logs = <String>[];
      final originalPrint = debugPrint;
      debugPrint = (String? message, {int? wrapWidth}) {
        if (message != null) logs.add(message);
      };
      try {
        companion.fail = true;
        await start();
        expect(
          logs.join('\n'),
          contains('startup stage=companion type=StateError'),
        );
        expect(logs.join('\n'), contains('FakeCompanion.start'));
        expect(logs.join('\n'), isNot(contains('native_unavailable')));
        expect(session.active, isFalse);
        expect(companion.stops, 1);
      } finally {
        debugPrint = originalPrint;
      }
    },
  );
  test(
    'failed native acquisition cleans up and never starts capture',
    () async {
      companion.fail = true;
      await start();
      expect(session.active, isFalse);
      expect(companion.stops, 1);
      expect(audio.generation, isNull);
    },
  );
  test('the floating window follows the call screen into night', () async {
    await start();
    session.presentationDark = true;
    await settle();
    expect(companion.darks.last, isTrue);
    final sent = companion.darks.length;
    session.presentationDark = true;
    await settle();
    expect(companion.darks, hasLength(sent));
  });
  test(
    'native controls mute the same microphone and end the same call',
    () async {
      await start();
      companion.events.add('mute');
      await settle();
      expect(session.muted, isTrue);
      expect(audio.muteRequests, [true]);
      expect(companion.states.last, isTrue);
      companion.events.add('end');
      await settle();
      expect(session.active, isFalse);
      expect(companion.stops, 1);
    },
  );
  test(
    'background during provider connection cancels before microphone starts',
    () async {
      provider.connecting = Completer<void>();
      final starting = start();
      await settle();
      session.didChangeAppLifecycleState(AppLifecycleState.paused);
      await settle();
      final stillConnecting = session.connecting;
      provider.connecting!.complete();
      await starting;
      await settle();
      expect(stillConnecting, isFalse);
      expect(audio.startCount, 0);
      expect(companion.stops, 1);
    },
  );
  test('detaching the view preserves a foreground-service call', () async {
    await start();
    session.didChangeAppLifecycleState(AppLifecycleState.detached);
    await settle();
    expect(session.active, isTrue);
    expect(companion.stops, 0);
    session.didChangeAppLifecycleState(AppLifecycleState.resumed);
    expect(session.active, isTrue);
  });
}
