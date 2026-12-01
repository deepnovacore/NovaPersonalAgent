import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/call/call_controller.dart';
import 'package:nova_mobile/call/call_platform.dart';
import 'package:nova_mobile/call/call_task.dart';
import 'package:nova_mobile/voice/voice_provider.dart';

import 'fixtures/call_fakes.dart';

const _args = {'number': '+1 555 555 0100', 'goal': '订位', 'callee': '小店'};

void main() {
  late FakeCallPlatform platform;
  late FakeVoiceProvider provider;
  late int presented, before;
  late List<CallOutcome> after;
  VoiceProvider? created;

  CallController build({
    Duration window = const Duration(minutes: 2),
    bool withProvider = true,
    Future<CallMonitorMode?> Function()? load,
    Future<void> Function(CallMonitorMode)? save,
  }) {
    created = withProvider ? provider : null;
    return CallController(
      platform: platform,
      createProvider: () async => created,
      present: () => presented++,
      beforeCall: () async => before++,
      afterCall: (o) async => after.add(o),
      confirmWindow: window,
      loadMonitor: load,
      saveMonitor: save,
    );
  }

  setUp(() {
    platform = FakeCallPlatform();
    provider = FakeVoiceProvider();
    presented = before = 0;
    after = [];
  });

  test('invalid arguments are refused before anything is shown', () async {
    final calls = build();
    final result = await calls.request({'goal': 'x'});
    expect(result, {'status': 'refused', 'reason': 'invalid_number'});
    expect(presented, 0);
    expect(calls.proposal, isNull);
  });

  test(
    'a second request while the first is still checking is refused',
    () async {
      final calls = build();
      final first = calls.request(_args);
      final second = await calls.request(_args);
      expect(second, {'status': 'refused', 'reason': 'call_in_progress'});
      await settle();
      expect(presented, 1);
      final pending = calls.proposal;
      expect(pending, isNotNull);
      calls.decline();
      expect((await first)['status'], 'declined');
      expect(calls.idle, isTrue);
    },
  );

  test('a platform refusal code is passed through', () async {
    platform.validateError = PlatformException(code: 'emergency_number');
    final result = await build().request(_args);
    expect(result, {'status': 'refused', 'reason': 'emergency_number'});
  });

  test('unsupported devices are refused', () async {
    platform.readiness = const CallReadiness(
      supported: false,
      helper: false,
      granted: false,
      phonePermission: false,
      phase: 'none',
    );
    final result = await build().request(_args);
    expect(result['reason'], 'unsupported');
  });

  test('a proposal is presented and decline cancels without dialing', () async {
    final calls = build();
    final pending = calls.request(_args);
    await settle();
    expect(presented, 1);
    expect(calls.proposal!.task.number, '+15555550100');
    expect(calls.proposal!.task.goal, '订位');
    calls.decline();
    final result = await pending;
    expect(result['status'], 'declined');
    expect(result['callee'], '小店');
    expect(calls.proposal, isNull);
    expect(calls.session, isNull);
    expect(platform.calls('start'), isEmpty);
    expect(before, 0);
  });

  test('confirming while not ready does nothing', () async {
    platform.readiness = const CallReadiness(
      supported: true,
      helper: true,
      granted: false,
      phonePermission: false,
      phase: 'none',
    );
    final calls = build();
    final pending = calls.request(_args);
    await settle();
    calls.confirm(calls.proposal!.task);
    await settle();
    expect(calls.proposal, isNotNull);
    expect(calls.proposal!.decision.isCompleted, isFalse);
    expect(platform.calls('start'), isEmpty);

    // Setting up makes it ready, after which confirming works.
    platform.readiness = const CallReadiness(
      supported: true,
      helper: true,
      granted: true,
      phonePermission: true,
      phase: 'ready',
    );
    expect(await calls.setUp(), isNull);
    expect(calls.proposal!.readiness.ready, isTrue);
    calls.decline();
    await pending;
  });

  test('setUp reports why it failed', () async {
    final calls = build();
    platform.permissionGranted = false;
    expect(await calls.setUp(), 'phone_permission_denied');
    platform.prepareError = 'companion_not_granted';
    expect(await calls.setUp(), 'companion_not_granted');
  });

  test('confirm runs the call and returns the outcome to the model', () async {
    final calls = build();
    final pending = calls.request(_args);
    await settle();
    expect(await calls.request(_args), {
      'status': 'refused',
      'reason': 'call_in_progress',
    });

    calls.confirm(calls.proposal!.task.copyWith(goal: '改成订三位'));
    await settle();
    expect(before, 1);
    expect(calls.proposal, isNull);
    expect(calls.session, isNotNull);
    expect(provider.instructions, contains('改成订三位'));
    expect(platform.calls('start'), ['start:+15555550100']);
    // Still busy while the call runs.
    expect((await calls.request(_args))['reason'], 'call_in_progress');

    platform.push('ended', {'reason': 'remote_hangup', 'connectedMs': 3000});
    final result = await pending;
    expect(result['status'], 'completed');
    expect(result['connected_seconds'], 3);
    expect(after.single.status, CallStatus.completed);
    expect(calls.session, isNull);
    expect(calls.outcome, same(after.single));
    expect(calls.idle, isTrue);

    calls.dismissOutcome();
    expect(calls.outcome, isNull);
  });

  test('an unanswered confirmation expires as declined', () async {
    final calls = build(window: const Duration(milliseconds: 30));
    final result = await calls.request(_args);
    expect(result['status'], 'declined');
    expect(calls.proposal, isNull);
    expect(platform.calls('start'), isEmpty);
    expect((await calls.request(_args))['status'], 'declined');
  });

  test('no configured voice service fails before touching the mic', () async {
    final calls = build(withProvider: false);
    final pending = calls.request(_args);
    await settle();
    calls.confirm(calls.proposal!.task);
    final result = await pending;
    expect(result['status'], 'failed');
    expect(result['reason'], 'voice_not_configured');
    expect(before, 0);
    expect(platform.calls('start'), isEmpty);
    expect(after.single.reason, 'voice_not_configured');
  });

  test('a missing voice service blocks dialing until it is set up', () async {
    var voice = false;
    final calls = CallController(
      platform: platform,
      createProvider: () async => provider,
      present: () => presented++,
      voiceReady: () async => voice,
      openVoiceSettings: () async => voice = true,
    );
    final pending = calls.request(_args);
    await settle();
    expect(calls.proposal!.ready, isFalse);
    calls.confirm(calls.proposal!.task);
    await settle();
    expect(platform.calls('start'), isEmpty);
    await calls.setUpVoice();
    expect(calls.proposal!.ready, isTrue);
    calls.decline();
    expect((await pending)['status'], 'declined');
  });

  test('a fixable failure tells the model what the user can do', () {
    final result = const CallOutcome(
      CallStatus.failed,
      reason: 'voice_not_configured',
    ).toToolResult();
    expect(result['what_the_user_can_do'], contains('voice settings'));
    expect(
      const CallOutcome(CallStatus.completed).toToolResult(),
      isNot(contains('what_the_user_can_do')),
    );
  });

  test(
    'the saved monitor mode is loaded once, saved on change and reused',
    () async {
      final saved = <CallMonitorMode>[];
      var loads = 0;
      final calls = build(
        load: () async {
          loads++;
          return CallMonitorMode.agent;
        },
        save: (m) async => saved.add(m),
      );
      var pending = calls.request(_args);
      await settle();
      expect(calls.monitorMode, CallMonitorMode.agent);
      calls.confirm(calls.proposal!.task);
      await settle();
      expect(platform.startModes, [CallMonitorMode.agent]);

      await calls.setMonitor(CallMonitorMode.farEnd);
      expect(saved, [CallMonitorMode.farEnd]);
      expect(platform.calls('setMonitor'), isEmpty);
      expect(platform.startModes, [CallMonitorMode.agent]);

      platform.push('audio_ready');
      await settle();
      await calls.session!.hangup();
      platform.push('ended', {'reason': 'local_hangup', 'connectedMs': 1000});
      await pending;

      pending = calls.request(_args);
      await settle();
      calls.confirm(calls.proposal!.task);
      await settle();
      expect(platform.startModes.last, CallMonitorMode.farEnd);
      expect(loads, 1);
      platform.push('audio_ready');
      await settle();
      await calls.session!.hangup();
      platform.push('ended', {'reason': 'local_hangup', 'connectedMs': 1000});
      await pending;
    },
  );

  test('a failing load or save does not block the call', () async {
    final calls = build(
      load: () async => throw StateError('x'),
      save: (_) async => throw StateError('y'),
    );
    final pending = calls.request(_args);
    await settle();
    expect(calls.proposal, isNotNull);
    expect(calls.monitorMode, CallMonitorMode.farEnd);
    await calls.setMonitor(CallMonitorMode.agent);
    expect(calls.monitorMode, CallMonitorMode.agent);
    calls.decline();
    await pending;
  });

  group('candidates', () {
    const first = {'name': '小店', 'number': '+1 555 555 0100', 'address': '一号路'};
    const second = {'name': '分店', 'number': '+15555550101'};

    test(
      'are validated, dialable forms stored, invalid ones dropped',
      () async {
        platform.invalidNumbers.add('112');
        final c = build();
        final pending = c.request({
          ..._args,
          'candidates': [
            first,
            {'name': '急救', 'number': '112'},
            second,
          ],
        });
        await settle();
        expect(c.proposal!.task.candidates.map((e) => e.number), [
          '+15555550100',
          '+15555550101',
        ]);
        c.decline();
        await pending;
      },
    );

    test('the task number joins the list when it is not among them', () async {
      final c = build();
      final pending = c.request({
        ..._args,
        'number': '+15555550102',
        'candidates': [first, second],
      });
      await settle();
      final numbers = c.proposal!.task.candidates.map((e) => e.number);
      expect(numbers, ['+15555550102', '+15555550100', '+15555550101']);
      expect(c.proposal!.task.number, '+15555550102');
      c.decline();
      await pending;
    });

    test('a candidate already carrying the number is not duplicated', () async {
      final c = build();
      final pending = c.request({
        ..._args,
        'candidates': [first, second],
      });
      await settle();
      expect(c.proposal!.task.candidates.map((e) => e.number), [
        '+15555550100',
        '+15555550101',
      ]);
      expect(c.proposal!.task.candidates.first.address, '一号路');
      c.decline();
      await pending;
    });

    test('without candidates there is nothing to choose', () async {
      final c = build();
      final pending = c.request(_args);
      await settle();
      expect(c.proposal!.task.candidates, isEmpty);
      c.decline();
      await pending;
    });

    test('malformed candidates are refused', () async {
      final result = await build().request({..._args, 'candidates': 'x'});
      expect(result, {'status': 'refused', 'reason': 'invalid_candidates'});
    });
  });
}
