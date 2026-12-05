import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/voice/avatar/avatar_contract.dart';
import 'package:nova_mobile/voice/avatar/avatar_wire.dart';
import 'package:nova_mobile/voice/avatar/avatar_sync.dart';
import 'package:nova_mobile/voice/avatar/ws_avatar_relay.dart';

void main() {
  late HttpServer server;
  late WsAvatarRelay relay;
  late Completer<WebSocket> peer;
  late List<Object?> received;
  late List<AvatarRelayEvent> events;
  Completer<void>? upgradeGate;
  var rejectHandshake = false;

  setUp(() async {
    upgradeGate = null;
    rejectHandshake = false;
    received = [];
    events = [];
    peer = Completer<WebSocket>();
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) async {
      if (rejectHandshake) {
        request.response.statusCode = HttpStatus.forbidden;
        await request.response.close();
        return;
      }
      if (upgradeGate != null) await upgradeGate!.future;
      final socket = await WebSocketTransformer.upgrade(request);
      socket.listen(received.add);
      peer.complete(socket);
    });
    relay = WsAvatarRelay(
      uri: Uri.parse('ws://127.0.0.1:${server.port}'),
      token: 'private-lease',
      character: 'test-character',
    );
    relay.events.listen(events.add);
  });

  tearDown(() async {
    if (upgradeGate != null && !upgradeGate!.isCompleted) {
      upgradeGate!.complete();
    }
    await relay.close();
    if (peer.isCompleted) {
      await (await peer.future).close().timeout(const Duration(seconds: 3));
    }
    await server.close(force: true);
  });

  Future<void> until(bool Function() predicate) async {
    final end = DateTime.now().add(const Duration(seconds: 3));
    while (!predicate()) {
      if (DateTime.now().isAfter(end)) {
        fail('Timed out waiting for local relay');
      }
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
  }

  AvatarAudioChunk chunk(int epoch) => AvatarAudioChunk(
    epoch: epoch,
    offsetMs: 0,
    sampleRate: 24000,
    pcm: Uint8List.fromList([0, 0]),
  );

  AvatarFrame frame(int epoch) => AvatarFrame(
    epoch: epoch,
    tMs: 0,
    jpeg: Uint8List.fromList([1]),
    width: 1,
    height: 1,
  );

  test('hello first, shared connect, audio and relay events', () async {
    final first = relay.connect();
    expect(identical(first, relay.connect()), isTrue);
    await first;
    relay.sendAudio(chunk(0));
    final socket = await peer.future;
    socket.add(AvatarWire.encodeControl({'type': 'ready', 'continuous': true}));
    socket.add(AvatarWire.encodeFrame(frame(0)));
    await until(() => received.length == 2 && events.length == 2);
    expect(AvatarWire.decodeControl(received.first as String)['type'], 'hello');
    expect(AvatarWire.decodeAudio(received[1] as List<int>).epoch, 0);
    expect(events[0], isA<AvatarRelayReady>());
    expect(events[1], isA<AvatarRelayFrame>());
  });

  test(
    'preliminary relay ready does not claim continuous renderer readiness',
    () async {
      await relay.connect();
      final socket = await peer.future;
      socket.add(AvatarWire.encodeControl({'type': 'ready'}));
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(events.whereType<AvatarRelayReady>(), isEmpty);
      socket.add(
        AvatarWire.encodeControl({'type': 'ready', 'continuous': true}),
      );
      await until(() => events.whereType<AvatarRelayReady>().isNotEmpty);
      expect(events.whereType<AvatarRelayReady>().single.continuous, isTrue);
    },
  );

  test('interrupt during connect is replayed after hello', () async {
    upgradeGate = Completer<void>();
    final connecting = relay.connect();
    relay.interrupt(2);
    relay.interrupt(1);
    relay.setAvatarEnabled(false);
    upgradeGate!.complete();
    await connecting;
    relay.sendAudio(chunk(2));
    await until(() => received.length == 3);
    expect(AvatarWire.decodeControl(received[0] as String)['type'], 'hello');
    expect(AvatarWire.decodeControl(received[1] as String)['epoch'], 2);
    expect(AvatarWire.decodeControl(received[2] as String)['enabled'], false);
    final socket = await peer.future;
    socket.add(AvatarWire.encodeFrame(frame(1)));
    socket.add(AvatarWire.encodeFrame(frame(2)));
    await until(() => events.isNotEmpty);
    expect(events.whereType<AvatarRelayFrame>().single.frame.epoch, 2);
  });

  test('close during connect prevents hello and later sends', () async {
    upgradeGate = Completer<void>();
    final connecting = relay.connect();
    await relay.close();
    upgradeGate!.complete();
    await connecting;
    relay.sendAudio(chunk(0));
    relay.interrupt(1);
    relay.setAvatarEnabled(true);
    await relay.connect();
    await until(() => events.isNotEmpty);
    expect(received, isEmpty);
    expect(events.whereType<AvatarRelayClosed>(), hasLength(1));
  });

  test('malformed input degrades and closes without echoing input', () async {
    await relay.connect();
    final socket = await peer.future;
    socket.add('private-lease invalid JSON');
    await until(() => events.whereType<AvatarRelayClosed>().isNotEmpty);
    expect(
      events.whereType<AvatarRelayDegraded>().single.reason,
      'relay_invalid_message',
    );
    expect(
      events.whereType<AvatarRelayClosed>().single.reason,
      'relay_invalid_message',
    );
    await relay.close();
    relay.sendAudio(chunk(0));
    expect(events.whereType<AvatarRelayClosed>(), hasLength(1));
  });

  test(
    'remote reasons do not echo lease and remote close is terminal',
    () async {
      await relay.connect();
      final socket = await peer.future;
      socket.add(
        AvatarWire.encodeControl({
          'type': 'degraded',
          'reason': 'private-lease',
        }),
      );
      socket.add(
        AvatarWire.encodeControl({'type': 'closed', 'reason': 'private-lease'}),
      );
      await until(() => events.whereType<AvatarRelayClosed>().isNotEmpty);
      expect(
        events.whereType<AvatarRelayDegraded>().single.reason,
        'relay_degraded',
      );
      expect(
        events.whereType<AvatarRelayClosed>().single.reason,
        'relay_closed',
      );
    },
  );
  test('failed handshake emits sanitized terminal event', () async {
    rejectHandshake = true;
    await relay.connect();
    await until(() => events.isNotEmpty);
    expect(
      events.whereType<AvatarRelayClosed>().single.reason,
      'relay_connect_failed',
    );
    await relay.connect();
    expect(received, isEmpty);
  });

  test(
    'reconnect keeps event stream and starts fresh epoch after disconnect',
    () async {
      await relay.connect();
      final first = await peer.future;
      await first.close();
      await until(() => events.whereType<AvatarRelayClosed>().isNotEmpty);
      peer = Completer<WebSocket>();
      relay.interrupt(1);
      await relay.reconnect();
      final second = await peer.future;
      second.add(
        AvatarWire.encodeControl({'type': 'ready', 'continuous': true}),
      );
      second.add(AvatarWire.encodeFrame(frame(0)));
      second.add(AvatarWire.encodeFrame(frame(1)));
      await until(() => events.whereType<AvatarRelayFrame>().isNotEmpty);
      expect(events.whereType<AvatarRelayFrame>().single.frame.epoch, 1);
      expect(
        received
            .whereType<String>()
            .map(AvatarWire.decodeControl)
            .where((m) => m['type'] == 'hello'),
        hasLength(2),
      );
    },
  );

  test(
    'matting desired state survives reconnect and server state reaches consumer',
    () async {
      relay.setMattingEnabled(false);
      await relay.connect();
      final first = await peer.future;
      await until(() => received.isNotEmpty);
      expect(
        received
            .whereType<String>()
            .map(AvatarWire.decodeControl)
            .where((m) => m['type'] == 'matting'),
        isEmpty,
      );
      first.add(
        AvatarWire.encodeControl({
          'type': 'ready',
          'continuous': true,
          'alpha': true,
          'matting_control': true,
        }),
      );
      await until(
        () => received
            .whereType<String>()
            .map(AvatarWire.decodeControl)
            .any((m) => m['type'] == 'matting'),
      );
      expect(received.whereType<String>().map(AvatarWire.decodeControl).last, {
        'type': 'matting',
        'enabled': false,
      });
      relay.setMattingEnabled(true);
      first.add(
        AvatarWire.encodeControl({
          'type': 'matting_state',
          'available': true,
          'enabled': true,
          'ready': false,
        }),
      );
      await until(() => events.whereType<AvatarRelayMatting>().isNotEmpty);
      expect(
        events.whereType<AvatarRelayMatting>().single.state.ready,
        isFalse,
      );
      await first.close();
      await until(() => events.whereType<AvatarRelayClosed>().isNotEmpty);
      peer = Completer<WebSocket>();
      final before = received.length;
      await relay.reconnect();
      final second = await peer.future;
      await until(() => received.length >= before + 1);
      expect(received.length, before + 1);
      second.add(
        AvatarWire.encodeControl({
          'type': 'ready',
          'continuous': true,
          'alpha': true,
          'matting_control': true,
        }),
      );
      await until(() => received.length >= before + 2);
      final messages = received
          .skip(before)
          .whereType<String>()
          .map(AvatarWire.decodeControl)
          .toList();
      expect(messages[0]['type'], 'hello');
      expect(messages[1], {'type': 'matting', 'enabled': true});
    },
  );

  test('legacy ready never receives unsupported matting control', () async {
    relay.setMattingEnabled(true);
    await relay.connect();
    final socket = await peer.future;
    socket.add(
      AvatarWire.encodeControl({
        'type': 'ready',
        'continuous': true,
        'alpha': true,
      }),
    );
    await until(() => events.whereType<AvatarRelayReady>().isNotEmpty);
    relay.setMattingEnabled(false);
    await Future<void>.delayed(const Duration(milliseconds: 30));
    expect(events.whereType<AvatarRelayReady>().single.mattingControl, isFalse);
    expect(events.whereType<AvatarRelayClosed>(), isEmpty);
    expect(
      received
          .whereType<String>()
          .map(AvatarWire.decodeControl)
          .where((m) => m['type'] == 'matting'),
      isEmpty,
    );
  });

  test('connected interrupt rejects old audio and frames', () async {
    await relay.connect();
    relay.interrupt(1);
    relay.sendAudio(chunk(0));
    relay.sendAudio(chunk(1));
    final socket = await peer.future;
    socket.add(AvatarWire.encodeFrame(frame(0)));
    socket.add(AvatarWire.encodeFrame(frame(1)));
    await until(() => events.isNotEmpty && received.length == 3);
    expect(AvatarWire.decodeControl(received[1] as String)['epoch'], 1);
    expect(AvatarWire.decodeAudio(received[2] as List<int>).epoch, 1);
    expect(events.whereType<AvatarRelayFrame>().single.frame.epoch, 1);
  });
  test(
    'a refused upgrade counts as unauthorized and renews the lease',
    () async {
      await relay.close();
      var renewals = 0;
      relay = WsAvatarRelay(
        uri: Uri.parse('ws://unused.invalid'),
        token: 'old-lease',
        expiresAt: DateTime.now().add(const Duration(minutes: 5)),
        character: 'test-character',
        connector: (_) => Future.error(const AvatarRelayRefused()),
        renewLease: () async {
          renewals++;
          return (
            token: 'new-lease',
            expiresAt: DateTime.now().add(const Duration(minutes: 5)),
          );
        },
      );
      final reasons = <String>[];
      relay.events.listen((event) {
        if (event is AvatarRelayClosed) reasons.add(event.reason);
      });
      await relay.connect();
      await until(() => reasons.isNotEmpty);
      expect(reasons, ['relay_unauthorized']);
      expect(renewals, 0);
      await relay.reconnect();
      await until(() => reasons.length == 2);
      expect(renewals, 1);
      expect(reasons.last, 'relay_auth_failed');
    },
  );

  test('injected asynchronous connector failure is sanitized', () async {
    await relay.close();
    final failure = Completer<WebSocket>();
    relay = WsAvatarRelay(
      uri: Uri.parse('ws://unused.invalid'),
      token: 'private-lease',
      character: 'test-character',
      connector: (_) => failure.future,
    );
    final terminal = relay.events.first;
    final connecting = relay.connect();
    failure.completeError(StateError('private-lease'));
    await connecting;
    expect(
      (await terminal as AvatarRelayClosed).reason,
      'relay_connect_failed',
    );
  });

  test('local WS frame releases matching sync audio and transcript', () async {
    final played = <AvatarAudioChunk>[];
    final texts = <String>[];
    final engine = AvatarSyncEngine(
      relay: relay,
      clock: () => 0,
      onAudio: played.add,
      onTranscript: (id, text) => texts.add('$id:$text'),
    );
    final subscription = relay.events.listen((event) {
      if (event is AvatarRelayFrame) engine.addFrame(event.frame);
    });
    await relay.connect();
    engine.addAudio(chunk(0), turnId: 'turn', text: 'hello');
    expect(played, isEmpty);
    expect(texts, isEmpty);
    await until(() => received.length == 2);
    final sent = AvatarWire.decodeAudio(received[1] as List<int>);
    expect(sent.offsetMs, 0);
    (await peer.future).add(AvatarWire.encodeFrame(frame(sent.epoch)));
    await until(() => played.isNotEmpty);
    expect(played.single.pcm, sent.pcm);
    expect(texts, ['turn:hello']);
    await subscription.cancel();
  });
}
