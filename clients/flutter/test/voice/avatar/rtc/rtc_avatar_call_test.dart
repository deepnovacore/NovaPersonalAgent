import 'dart:async';
import 'dart:convert';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/voice/avatar/avatar_contract.dart';
import 'package:nova_mobile/voice/avatar/rtc/rtc_avatar_call.dart';
import 'package:nova_mobile/voice/avatar/rtc/rtc_call_api.dart';
import 'package:nova_mobile/voice/avatar/rtc/rtc_engine.dart';
import 'package:nova_mobile/voice/avatar/rtc/rtc_transcript.dart';

const _id = '9e761e907acc476599128bcc47bd6649';

RtcCallTicket _ticket({Duration ttl = const Duration(minutes: 15)}) =>
    RtcCallTicket(
      callId: _id,
      botId: 'bot',
      state: 'starting',
      expiresAt: DateTime.now().add(ttl),
      sdkAppId: 1,
      roomId: 7,
      userId: 'me',
      userSig: 's',
      privateMapKey: 'm',
    );

class _Api extends RtcCallApi {
  _Api() : super(origin: Uri.parse('https://x'), token: () async => 't');
  final calls = <String>[];
  Map<String, Object?>? context;
  Object? createError;
  Completer<RtcCallTicket>? gate;
  String heartbeatState = 'active';
  RtcCallFailure? heartbeatError;

  @override
  Future<RtcCallTicket> create(
    String key, {
    Map<String, Object?>? context,
  }) async {
    calls.add('create');
    this.context = context;
    if (createError != null) throw createError!;
    if (gate != null) return gate!.future;
    return _ticket();
  }

  /// Holds `end` open, as a slow service would.
  Completer<void>? endGate;

  @override
  Future<RtcCallStatus> status(String id) async {
    calls.add('status');
    if (heartbeatError != null) throw heartbeatError!;
    return RtcCallStatus(
      callId: id,
      botId: 'bot',
      state: heartbeatState,
      expiresAt: DateTime.now(),
    );
  }

  @override
  Future<RtcCallStatus> end(String id) async {
    calls.add('end');
    await endGate?.future;
    return RtcCallStatus(
      callId: id,
      botId: 'bot',
      state: 'ended',
      expiresAt: DateTime.now(),
    );
  }
}

class _Engine implements RtcEngine {
  final _events = StreamController<RtcEngineEvent>.broadcast(sync: true);
  final log = <String>[];
  RtcCallTicket? entered;
  ValueChanged<int>? onView;
  void emit(RtcEngineEvent e) => _events.add(e);

  @override
  Stream<RtcEngineEvent> get events => _events.stream;
  @override
  void enter(RtcCallTicket ticket) {
    entered = ticket;
    log.add('enter');
  }

  @override
  void startMicrophone() => log.add('mic');
  @override
  void muteMicrophone(bool muted) => log.add('mute:$muted');
  @override
  void receiveAudio(String user, bool on) => log.add('audio:$user:$on');
  @override
  void bindVideo(String user, int? viewId) => log.add('video:$user:$viewId');
  @override
  Widget videoView(ValueChanged<int> onCreated) {
    onView = onCreated;
    return const SizedBox();
  }
  @override
  Future<void> leave() async => log.add('leave');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _Api api;
  late _Engine engine;
  late List<String?> ended;
  late List<RtcTranscriptTurn> saved;

  RtcAvatarCall call({
    bool mic = true,
    Duration heartbeat = const Duration(seconds: 5),
    Duration joinTimeout = const Duration(seconds: 25),
  }) => RtcAvatarCall(
    heartbeat: heartbeat,
    joinTimeout: joinTimeout,
    api: api,
    engine: () async => engine,
    look: const AvatarLook(name: 'NearSide'),
    requestMicrophone: () async => mic,
    context: const {'v': 1},
    onTurn: saved.add,
    onEnded: ended.add,
  );

  setUp(() {
    api = _Api();
    engine = _Engine();
    ended = [];
    saved = [];
  });

  test('connects only after the room and the bot media arrive', () async {
    final c = call();
    await c.start();
    expect(api.context, {'v': 1});
    expect(engine.entered!.roomId, 7);
    expect(c.phase.value, AvatarCallPhase.connecting);
    engine.emit(const RtcEntered(120));
    expect(engine.log, contains('mic'));
    expect(c.phase.value, AvatarCallPhase.connecting);
    engine.emit(const RtcRemoteMedia('stranger', video: false, on: true));
    expect(c.phase.value, AvatarCallPhase.connecting);
    engine.emit(const RtcRemoteMedia('bot', video: false, on: true));
    expect(engine.log, contains('audio:bot:true'));
    expect(c.phase.value, AvatarCallPhase.live);
    await c.hangUp();
    expect(api.calls.last, 'end');
    expect(engine.log.last, 'leave');
    expect(ended, [null]);
    expect(c.phase.value, AvatarCallPhase.ended);
    c.dispose();
  });

  test('video binds once both the view and the bot video exist', () async {
    final c = call();
    await c.start();
    engine.emit(const RtcEntered(1));
    engine.emit(const RtcRemoteMedia('bot', video: true, on: true));
    expect(c.videoReady.value, isFalse);
    c.buildVideo();
    engine.onView!(42);
    expect(engine.log.last, 'video:bot:42');
    expect(c.videoReady.value, isTrue);
    expect(c.phase.value, AvatarCallPhase.live);
    c.setNovaVideo(false);
    expect(engine.log.last, 'video:bot:null');
    expect(c.phase.value, AvatarCallPhase.voiceOnly);
    expect(c.videoReady.value, isFalse);
    c.setNovaVideo(true);
    expect(engine.log.last, 'video:bot:42');
    await c.hangUp();
    c.dispose();
  });

  testWidgets('the remote view is unbound when the video leaves the tree', (
    tester,
  ) async {
    final c = call();
    await tester.runAsync(c.start);
    engine.emit(const RtcEntered(1));
    engine.emit(const RtcRemoteMedia('bot', video: true, on: true));
    await tester.pumpWidget(c.buildVideo());
    engine.onView!(42);
    expect(engine.log.last, 'video:bot:42');
    await tester.pumpWidget(const SizedBox());
    expect(engine.log.last, 'video:bot:null');
    expect(c.videoReady.value, isFalse);
    await tester.runAsync(c.hangUp);
    c.dispose();
  });

  test('a refused dial throws and frees the engine', () async {
    api.createError = const RtcCallFailure('avatar_capacity', 429);
    final c = call();
    await expectLater(
      c.start(),
      throwsA(isA<RtcCallFailure>().having((e) => e.code, 'code', 'avatar_capacity')),
    );
    expect(engine.log, ['leave']);
    expect(api.calls, ['create']);
    c.dispose();
    // The singleton is free again.
    final next = call();
    api.createError = null;
    await next.start();
    await next.hangUp();
    next.dispose();
  });

  test('a new call may start while the service is still told of the last', () async {
    final first = call();
    await first.start();
    api.endGate = Completer<void>();
    final hanging = first.hangUp();
    await Future<void>.delayed(Duration.zero);
    expect(engine.log.last, 'leave');
    final second = call();
    await second.start();
    expect(api.calls.where((c) => c == 'create'), hasLength(2));
    api.endGate!.complete();
    await hanging;
    await second.hangUp();
    first.dispose();
    second.dispose();
  });

  test('a denied microphone never dials', () async {
    final c = call(mic: false);
    await expectLater(c.start(), throwsStateError);
    expect(api.calls, isEmpty);
    c.dispose();
  });

  test('hanging up mid-dial still deletes the late call', () async {
    api.gate = Completer();
    final c = call();
    final starting = c.start();
    await Future<void>.delayed(Duration.zero);
    final hang = c.hangUp();
    api.gate!.complete(_ticket());
    await expectLater(starting, throwsA(isA<RtcCallFailure>()));
    await hang;
    expect(api.calls, ['create', 'end']);
    expect(engine.log, ['leave']);
    c.dispose();
  });

  test('heartbeat ends the call on a terminal state or a gone call', () async {
    const beat = Duration(milliseconds: 20);
    final c = call(heartbeat: beat);
    await c.start();
    await Future<void>.delayed(beat * 2);
    expect(api.calls, contains('status'));
    api.heartbeatError = const RtcCallFailure('avatar_unavailable', 503);
    await Future<void>.delayed(beat * 3);
    expect(ended, isEmpty, reason: 'a 503 beat keeps the call');
    api.heartbeatError = const RtcCallFailure('unknown_call', 404);
    await Future<void>.delayed(beat * 3);
    expect(ended, ['unknown_call']);
    expect(api.calls.last, 'end');
    c.dispose();
  });

  for (final (failure, told) in [
    (const RtcCallFailure('unauthorized', 403), 'avatar_unavailable'),
    (const RtcCallFailure('http_401', 401), 'unauthorized'),
  ]) {
    test('a heartbeat ${failure.status} ends the call as $told', () async {
      const beat = Duration(milliseconds: 20);
      final c = call(heartbeat: beat);
      await c.start();
      api.heartbeatError = failure;
      await Future<void>.delayed(beat * 3);
      expect(ended, [told]);
      expect(c.failure, told);
      c.dispose();
    });
  }

  test('no room within the join timeout fails the call', () async {
    final c = call(joinTimeout: const Duration(milliseconds: 30));
    await c.start();
    await Future<void>.delayed(const Duration(milliseconds: 80));
    expect(ended, ['rtc_join_timeout']);
    expect(engine.log.last, 'leave');
    c.dispose();
  });

  test('an SDK error or a failed entry ends the call with its code', () async {
    final c = call();
    await c.start();
    engine.emit(const RtcEntered(-100018));
    await Future<void>.delayed(Duration.zero);
    expect(ended, ['rtc_enter_-100018']);
    c.dispose();
  });

  test('mute before entry is applied once the room opens', () async {
    final c = call();
    await c.start();
    c.setMicMuted(true);
    expect(engine.log, isNot(contains('mute:true')));
    engine.emit(const RtcEntered(1));
    expect(engine.log, containsAllInOrder(['mic', 'mute:true']));
    c.setMicMuted(false);
    expect(engine.log.last, 'mute:false');
    await c.hangUp();
    c.dispose();
  });

  test('bot transcript becomes captions and final turns are saved', () async {
    final c = call();
    await c.start();
    String msg(String turn, String role, int rev, bool fin, String text) =>
        jsonEncode({
          'v': 1,
          'type': 'turn',
          'turn': turn,
          'role': role,
          'rev': rev,
          'final': fin,
          'i': 0,
          'n': 1,
          'text': text,
        });
    engine.emit(RtcCustomMessage('bot', rtcTranscriptCmdId,
        msg('1', 'user', 0, false, '你')));
    engine.emit(RtcCustomMessage('bot', rtcTranscriptCmdId,
        msg('1', 'user', 1, true, '你好')));
    engine.emit(RtcCustomMessage('bot', rtcTranscriptCmdId,
        msg('1', 'assistant', 0, true, '嗨')));
    engine.emit(RtcCustomMessage('stranger', rtcTranscriptCmdId,
        msg('2', 'user', 0, true, 'x')));
    expect(c.turns.value.map((t) => (t.role, t.text, t.isFinal)), [
      (AvatarTurnRole.user, '你好', true),
      (AvatarTurnRole.nova, '嗨', true),
    ]);
    expect(saved.map((t) => t.text), ['你好', '嗨']);
    await c.hangUp();
    c.dispose();
  });

  test('going to the background hangs up', () async {
    final c = call();
    await c.start();
    c.didChangeAppLifecycleState(AppLifecycleState.paused);
    await Future<void>.delayed(Duration.zero);
    expect(ended, ['call_paused_by_system']);
    c.dispose();
  });
}
