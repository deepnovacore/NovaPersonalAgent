import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/call/call_answering.dart';
import 'package:nova_mobile/call/call_controller.dart';
import 'package:nova_mobile/call/call_records.dart';
import 'package:nova_mobile/call/call_session.dart';
import 'package:nova_mobile/call/call_task.dart';
import 'package:nova_mobile/voice/voice_provider.dart';

import 'fixtures/call_fakes.dart';
import 'local_life_test.dart' show MemoryLifePersistence;

VoiceEvent _their(String text, {String id = 'i1'}) => VoiceEvent(
  VoiceEventKind.transcript,
  epoch: 1,
  itemId: id,
  text: text,
  isFinal: true,
);

VoiceEvent _ours(String text, {String id = 'r1'}) =>
    VoiceEvent(VoiceEventKind.text, epoch: 1, responseId: id, text: text);

void main() {
  group('CallAnsweringConfig', () {
    test('round-trips through JSON', () {
      const config = CallAnsweringConfig(
        enabled: true,
        keepAlive: true,
        always: ['+15555550100'],
        never: ['+15555550101'],
        note: '快递放门口',
        ownerName: '小明',
      );
      final back = CallAnsweringConfig.fromJson(config.toJson());
      expect(back.toJson(), config.toJson());
      expect(back.enabled && back.keepAlive, isTrue);
    });

    test('tolerates missing, bad and oversized fields', () {
      expect(CallAnsweringConfig.fromJson(null).enabled, isFalse);
      expect(CallAnsweringConfig.fromJson('x').note, '');
      final c = CallAnsweringConfig.fromJson({
        'enabled': 'yes',
        'always': [for (var i = 0; i < 150; i++) '+1555555${1000 + i}', 7, ''],
        'never': 'nope',
        'note': 'a' * 900,
        'ownerName': 'b' * 90,
      });
      expect(c.enabled, isFalse);
      expect(c.always, hasLength(100));
      expect(c.never, isEmpty);
      expect(c.note, hasLength(600));
      expect(c.ownerName, hasLength(40));
    });

    test('native side gets only the lists and switches', () {
      final map = const CallAnsweringConfig(
        enabled: true,
        note: 'secret',
        greeting: 'hello',
        ownerName: '小明',
      ).toNative();
      expect(map.keys, [
        'enabled',
        'keepAlive',
        'always',
        'never',
        'mode',
        'waitSeconds',
        'scope',
      ]);
      expect(map.values, isNot(contains('secret')));
      expect(map.values, isNot(contains('hello')));
    });

    test('older saved settings read as ask first, unknown numbers', () {
      final old = CallAnsweringConfig.fromJson({
        'enabled': true,
        'always': ['+15555550100'],
        'note': '快递放门口',
      });
      expect(old.mode, CallAnswerMode.ask);
      expect(old.scope, CallAnswerScope.unknown);
      expect(old.waitSeconds, 5);
      expect(old.greeting, '');
      expect(old.note, '快递放门口');
    });

    test('auto answer, scope and greeting round-trip, and bad ones fall '
        'back', () {
      const config = CallAnsweringConfig(
        mode: CallAnswerMode.auto,
        waitSeconds: 10,
        scope: CallAnswerScope.listed,
        greeting: '您好，我帮 TA 接一下',
      );
      final back = CallAnsweringConfig.fromJson(config.toJson());
      expect(back.toJson(), config.toJson());
      expect(back.toNative()['mode'], 'auto');
      expect(back.toNative()['scope'], 'listed');
      final bad = CallAnsweringConfig.fromJson({
        'mode': 'always',
        'waitSeconds': 1,
        'scope': 7,
        'greeting': 'a' * 500,
      });
      expect(bad.mode, CallAnswerMode.ask);
      expect(CallAnsweringConfig.waitChoices, contains(bad.waitSeconds));
      expect(bad.scope, CallAnswerScope.unknown);
      expect(bad.greeting, hasLength(CallAnsweringConfig.maxGreeting));
    });
  });

  group('callAnswerInstructions', () {
    test('discloses, carries the note, refuses to agree, has no goal', () {
      final zh = callAnswerInstructions(
        ownerName: '小明',
        note: '快递放门口',
        language: 'zh',
      );
      expect(zh, contains('我是 NearSide，一个 AI 小助手'));
      expect(zh, contains('快递放门口'));
      expect(zh, contains('小明'));
      expect(zh, contains('Never agree to, buy, accept, confirm'));
      expect(zh, contains('end_call'));
      expect(zh, isNot(contains('Goal of this call')));
      expect(zh, isNot(contains('placed')));
      final en = callAnswerInstructions(
        ownerName: '',
        note: '',
        language: 'en',
      );
      expect(en, contains("the person I'm assisting"));
      expect(en, contains('no standing instructions'));
      expect(en, contains('an AI assistant'));
    });

    test('an own opening line keeps the AI disclosure', () {
      final text = callAnswerInstructions(
        ownerName: '小明',
        note: '',
        language: 'zh',
        greeting: '您好，小明在开会',
      );
      expect(text, contains('您好，小明在开会'));
      expect(text, contains('AI assistant'));
      expect(text, isNot(contains('我是 NearSide，一个 AI 小助手')));
    });

    test('answer tools are only end_call', () {
      expect(callAnswerTools.map((t) => t['function']['name']), ['end_call']);
      expect(identical(callAnswerTools.single, callAgentTools.first), isTrue);
    });
  });

  group('captions', () {
    test('are pushed at most once per interval, newest line last', () async {
      final platform = FakeCallPlatform();
      final provider = FakeVoiceProvider();
      final s = CallSession(
        platform: platform,
        provider: provider,
        task: const CallTask(number: '+15555550100', goal: 'x'),
        captionInterval: const Duration(milliseconds: 80),
      );
      final done = s.run();
      await settle();
      platform.push('audio_ready');
      await settle();
      provider.push(_their('你好'));
      await settle();
      expect(platform.captions, ['对方: 你好']);
      provider.push(_ours('请讲'));
      provider.push(_ours('，我在听'));
      await settle();
      expect(platform.captions, hasLength(1));
      await Future<void>.delayed(const Duration(milliseconds: 120));
      expect(platform.captions, ['对方: 你好', 'NearSide: 请讲，我在听']);
      await s.hangup();
      platform.push('ended', {'reason': 'local_hangup'});
      await done;
    });
  });

  group('CallController answering', () {
    late FakeCallPlatform platform;
    late FakeVoiceProvider provider;
    late int presented, before;
    late List<CallOutcome> after;
    late List<String> delivered;
    late List<CallAnsweringConfig> saved;
    late CallRecordStore records;
    VoiceProvider? created;
    var enabled = true;

    CallController build({String lang = 'zh'}) => CallController(
      platform: platform,
      createProvider: () async => created,
      present: () => presented++,
      beforeCall: () async => before++,
      afterCall: (o) async => after.add(o),
      language: () => lang,
      loadAnswering: () async =>
          CallAnsweringConfig(enabled: enabled, note: '推销婉拒', ownerName: '小明'),
      saveAnswering: (c) async => saved.add(c),
      deliverMessage: (t) async => delivered.add(t),
      records: records,
      clock: () => DateTime(2026, 11, 25, 14, 30, 10),
    );

    setUp(() {
      platform = FakeCallPlatform();
      provider = FakeVoiceProvider();
      created = provider;
      presented = before = 0;
      after = [];
      delivered = [];
      saved = [];
      records = CallRecordStore(MemoryLifePersistence());
      enabled = true;
    });

    test('start loads the config and pushes it to native', () async {
      final calls = build();
      await calls.start();
      expect(calls.answering.note, '推销婉拒');
      expect(platform.configs.single.enabled, isTrue);
      await calls.setAnswering(calls.answering.copyWith(enabled: false));
      expect(saved.single.enabled, isFalse);
      expect(platform.configs.last.enabled, isFalse);
      calls.dispose();
    });

    test('an offer while disabled is declined', () async {
      enabled = false;
      final calls = build();
      await calls.start();
      platform.offer('incoming_offer', 'o1');
      await settle();
      expect(platform.calls('declineOffer'), ['declineOffer:o1']);
      expect(platform.calls('answer'), isEmpty);
      expect(calls.session, isNull);
      calls.dispose();
    });

    test('an offer while idle answers quietly and runs the agent', () async {
      final calls = build();
      await calls.start();
      platform.offer('incoming_offer', 'o1');
      await settle();
      expect(platform.calls('answer'), ['answer:o1']);
      expect(platform.calls('start'), isEmpty);
      expect(calls.session, isNotNull);
      expect(calls.idle, isFalse);
      expect(presented, 0);
      expect(before, 1);
      expect(provider.instructions, contains('推销婉拒'));
      expect(provider.instructions, contains('小明'));
      expect(provider.tools.map((t) => t['function']['name']), ['end_call']);
      platform.push('audio_ready');
      await settle();
      expect(provider.texts, [callCueAnswered]);
      calls.dispose();
    });

    test('offer_gone before answering closes the provider quietly', () async {
      final calls = build();
      await calls.start();
      platform.offer('incoming_offer', 'o1');
      platform.offer('offer_gone', 'o1');
      await settle();
      expect(platform.calls('answer'), isEmpty);
      expect(provider.closed, isTrue);
      expect(calls.idle, isTrue);
      expect(delivered, isEmpty);
      calls.dispose();
    });

    test('a pending outgoing proposal makes it busy', () async {
      final calls = build();
      await calls.start();
      final pending = calls.request({'number': '+15555550100', 'goal': '订位'});
      await settle();
      platform.offer('incoming_offer', 'o1');
      await settle();
      expect(platform.calls('declineOffer'), ['declineOffer:o1']);
      expect(calls.proposal, isNotNull);
      calls.decline();
      await pending;
      calls.dispose();
    });

    test('no voice service declines and tells the owner', () async {
      created = null;
      final calls = build();
      await calls.start();
      platform.offer('incoming_offer', 'o1');
      await settle();
      expect(platform.calls('declineOffer'), ['declineOffer:o1']);
      expect(platform.notices, hasLength(1));
      expect(platform.notices.single.$2, contains('语音服务'));
      expect(calls.idle, isTrue);
      expect(before, 0);
      calls.dispose();
    });

    test('a refused answer ends quietly without a message', () async {
      platform.answerError = PlatformException(code: 'offer_gone');
      final calls = build();
      await calls.start();
      platform.offer('incoming_offer', 'o1');
      await settle();
      expect(calls.idle, isTrue);
      expect(delivered, isEmpty);
      expect(platform.notices, isEmpty);
      expect(after.single.reason, 'offer_gone');
      calls.dispose();
    });

    test('a connected call leaves a message and a notification', () async {
      final calls = build();
      await calls.start();
      platform.offer('incoming_offer', 'o1');
      await settle();
      platform.push('audio_ready');
      await settle();
      provider.push(_ours('您好，我是 NearSide'));
      provider.push(_their('我是快递，放哪？'));
      await settle();
      provider.push(
        VoiceEvent(
          VoiceEventKind.toolCall,
          epoch: 1,
          name: 'end_call',
          callId: 'k',
          arguments: {'result': '快递员说放门口，尾号 1234', 'achieved': true},
        ),
      );
      await settle();
      platform.push('played', {'drained': true});
      await settle();
      platform.push('ended', {'reason': 'local_hangup', 'connectedMs': 42000});
      await settle(12);
      expect(delivered, hasLength(1));
      final text = delivered.single;
      expect(text, startsWith('📞 NearSide 替你接了一通电话 · 14:29 · 约 42 秒'));
      expect(text, contains('快递员说放门口'));
      // What was said stays in the encrypted log, not in the chat.
      expect(text, isNot(contains('我是快递，放哪？')));
      expect(text, contains('AI 接打电话 › 记录'));
      expect(platform.notices, hasLength(1));
      expect(platform.notices.single.$2, startsWith('快递员说放门口'));
      expect(calls.outcome, isNull);
      expect(calls.session, isNull);
      expect(after, hasLength(1));
      expect(presented, 0);
      final record = records.records.single;
      expect(record.incoming, isTrue);
      expect(record.connectedSeconds, 42);
      expect(record.result, startsWith('快递员说放门口'));
      expect(record.transcript, [(true, '您好，我是 NearSide'), (false, '我是快递，放哪？')]);
      calls.dispose();
    });

    test('an English message and a takeover hint', () async {
      final calls = build(lang: 'en');
      await calls.start();
      platform.offer('incoming_offer', 'o1');
      await settle();
      platform.push('audio_ready');
      await settle();
      provider.push(_their('hello'));
      await settle();
      platform.push('ended', {'reason': 'takeover', 'connectedMs': 3000});
      await settle(12);
      final text = delivered.single;
      expect(
        text,
        startsWith('📞 NearSide took a call for you · 14:30 · about 3 s'),
      );
      expect(text, isNot(contains('hello')));
      expect(text, contains('AI calls › Log'));
      expect(text, contains('took over'));
      calls.dispose();
    });

    test('an unconnected call leaves nothing', () async {
      final calls = build();
      await calls.start();
      platform.offer('incoming_offer', 'o1');
      await settle();
      platform.push('ended', {'reason': 'remote_hangup', 'connectedMs': 0});
      await settle(12);
      expect(delivered, isEmpty);
      expect(platform.notices, isEmpty);
      expect(calls.idle, isTrue);
      expect(calls.outcome, isNull);
      expect(records.records, isEmpty);
      calls.dispose();
    });
  });
}
