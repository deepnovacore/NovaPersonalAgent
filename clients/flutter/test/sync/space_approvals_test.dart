import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/sync/op_log.dart';
import 'package:nova_mobile/sync/space_approvals.dart';
import 'package:nova_mobile/sync/work_log.dart';

import '../support/sync_fake_hub.dart';

// 15 §P5 on the phone: approvals across devices on the work log, three devices
// over the in-process hub. Mirrors runtime/test/space-approvals.test.ts.

class _Device {
  _Device(
    this.hub,
    Keyring keys,
    this.name, {
    Duration hold = approvalHold,
    DateTime Function()? now,
    WorkModel? model,
    Set<String>? Function()? members,
  }) : model = model ?? WorkModel(name),
       approvals = SpaceApprovals(hold: hold, now: now, members: members) {
    log = OpLog.open(
      name: 'work',
      space: hub.space,
      model: this.model,
      options: OpLogOptions(
        identity: FakeIdentity(name, keys),
        save: (_) {},
        maxEntryBytes: hub.maxEntryBytes,
      ),
    );
    approvals.bind(this.model);
  }
  final FakeHub hub;
  final String name;
  final WorkModel model;
  final SpaceApprovals approvals;
  late final OpLog log;
  Future<void> round() => log.sync(hub.as(name));
}

const _ask = (
  summary: '运行命令',
  title: '升级 nova-site 依赖',
  detail: 'npm install -D vitest@3',
);
const _critical = (summary: '删除 12 个文件', title: null, detail: null);

/// The outcome if it has completed by now.
Future<ApprovalOutcome?> _settled(Future<ApprovalOutcome> f) async {
  ApprovalOutcome? out;
  unawaited(f.then((v) => out = v));
  await Future<void>.delayed(Duration.zero);
  return out;
}

void main() {
  test(
    'every device sees the card; the first answer in hub order wins and the requester acts only on it read back',
    () async {
      final hub = FakeHub('space-1'), keys = Keyring();
      final mac = _Device(hub, keys, 'mac'),
          phone = _Device(hub, keys, 'phone'),
          pad = _Device(hub, keys, 'pad');
      final r = mac.approvals.request(task: null, critical: false, ask: _ask);
      await mac.round();
      await phone.round();
      await pad.round();
      for (final d in [phone, pad]) {
        final card = d.approvals.cards().single;
        expect(card.state, ApprovalCardState.pending);
        expect(card.from, 'mac');
        expect(card.ask, _ask);
        expect(card.answerable, isTrue);
        expect(card.standing, isNull);
      }

      expect(phone.approvals.answer(r.approval, 'deny'), isNull);
      expect(
        pad.approvals.answer(r.approval, 'approve', forTask: true),
        isNull,
      );
      expect(phone.approvals.cards().single.standing, ClaimStanding.pending);
      expect(await _settled(r.outcome), isNull);
      await pad.round();
      await phone.round();
      expect(
        await _settled(r.outcome),
        isNull,
        reason: 'the requester has not read the answer back yet',
      );
      await mac.round();
      expect(await r.outcome, (decision: 'approve', forTask: true));

      final lost = phone.approvals.cards().single,
          won = pad.approvals.cards().single;
      expect(lost.state, ApprovalCardState.answered);
      expect(lost.standing, ClaimStanding.lost);
      expect(lost.answeredBy, 'pad');
      expect(lost.decision, 'approve');
      expect(won.standing, ClaimStanding.won);
      expect(phone.approvals.answer(r.approval, 'approve'), 'answered');
      expect(mac.model.snapshot(), phone.model.snapshot());
    },
  );

  test(
    'a critical approval: never answered by its requester; approving needs local authentication; no blanket allow',
    () async {
      final hub = FakeHub('space-1'), keys = Keyring();
      final mac = _Device(hub, keys, 'mac'),
          phone = _Device(hub, keys, 'phone');
      final r = mac.approvals.request(
        task: null,
        critical: true,
        ask: _critical,
      );
      await mac.round();
      await phone.round();
      expect(mac.approvals.cards().single.answerable, isFalse);
      expect(
        mac.approvals.answer(r.approval, 'approve', verified: true),
        'own_critical',
      );
      expect(
        phone.approvals.answer(r.approval, 'approve'),
        'local_auth_required',
      );
      expect(
        phone.approvals.answer(
          r.approval,
          'approve',
          verified: true,
          forTask: true,
        ),
        isNull,
      );
      await phone.round();
      await mac.round();
      expect(await r.outcome, (decision: 'approve', forTask: false));

      // A requester writing its own answer past the service gets nowhere.
      final second = mac.approvals.request(critical: true, ask: _critical);
      mac.model.write({
        'type': 'approval.answer',
        'approval': second.approval,
        'decision': 'approve',
      });
      await mac.round();
      expect(mac.model.item(approvalKey(second.approval))?['state'], 'pending');
      await phone.round();
      expect(phone.approvals.answer(second.approval, 'deny'), isNull);
      await phone.round();
      await mac.round();
      expect(await second.outcome, (decision: 'deny', forTask: false));
    },
  );

  test(
    'after the hold the requester releases; a later answer comes back as late, and other devices show the card as released',
    () async {
      final hub = FakeHub('space-1'), keys = Keyring();
      var clock = DateTime.utc(2026, 12, 3, 8);
      final mac = _Device(
        hub,
        keys,
        'mac',
        hold: const Duration(milliseconds: 20),
      );
      final phone = _Device(hub, keys, 'phone', now: () => clock);
      final late = <(String, ApprovalOutcome)>[];
      mac.approvals.onLateAnswer((id, o) => late.add((id, o)));
      final r = mac.approvals.request(task: null, critical: false, ask: _ask);
      await mac.round();
      expect(await r.outcome, (decision: 'released', forTask: false));
      expect(mac.approvals.cards().single.state, ApprovalCardState.released);

      await phone.round();
      final asked = DateTime.parse(
        phone.model.item(approvalKey(r.approval))!['asked'] as String,
      );
      clock = asked.add(const Duration(minutes: 1));
      expect(phone.approvals.cards().single.state, ApprovalCardState.pending);
      clock = asked.add(approvalHold);
      expect(phone.approvals.cards().single.state, ApprovalCardState.released);
      expect(phone.approvals.answer(r.approval, 'approve'), isNull);
      await phone.round();
      await mac.round();
      expect(late, [(r.approval, (decision: 'approve', forTask: false))]);
      await mac.round();
      expect(late, hasLength(1), reason: 'reported once');
    },
  );

  test(
    'a requester that restarts reports an answer that came while it was away as late',
    () async {
      final hub = FakeHub('space-1'), keys = Keyring();
      final mac = _Device(hub, keys, 'mac'),
          phone = _Device(hub, keys, 'phone');
      final r = mac.approvals.request(critical: false, ask: _ask);
      await mac.round();
      final saved = mac.model.state;
      mac.approvals.dispose();
      final again = _Device(
        hub,
        keys,
        'mac',
        model: WorkModel('mac', state: saved),
      );
      final late = <String>[];
      again.approvals.onLateAnswer((id, _) => late.add(id));
      expect(again.approvals.cards().single.state, ApprovalCardState.released);
      await phone.round();
      phone.approvals.answer(r.approval, 'deny');
      await phone.round();
      await again.round();
      expect(late, [r.approval]);
      expect(again.approvals.outcomeOf(r.approval), (
        decision: 'deny',
        forTask: false,
      ));
      expect(again.approvals.outcomeOf('unknown'), isNull);
      // Another device's approval is never this device's outcome.
      expect(phone.approvals.outcomeOf(r.approval), isNull);
    },
  );

  test(
    'requests and answers refuse what cannot be written; leaving the Space releases waiting requests',
    () async {
      final hub = FakeHub('space-1'), keys = Keyring();
      final mac = _Device(hub, keys, 'mac'),
          phone = _Device(hub, keys, 'phone');
      expect(
        () => mac.approvals.request(
          critical: false,
          ask: (summary: ' ', title: null, detail: null),
        ),
        throwsA(isA<StateError>()),
      );
      expect(phone.approvals.answer('nope', 'approve'), 'not_found');
      expect(phone.approvals.answer('nope', 'maybe'), 'invalid');
      final r = mac.approvals.request(critical: false, ask: _ask);
      var told = 0;
      mac.approvals.addListener(() => told += 1);
      mac.approvals.bind(null);
      expect(await r.outcome, (decision: 'released', forTask: false));
      expect(told, greaterThan(0));
      expect(mac.approvals.cards(), isEmpty);
      expect(
        () => mac.approvals.request(critical: false, ask: _ask),
        throwsA(isA<StateError>()),
      );
      expect(mac.approvals.answer(r.approval, 'approve'), 'unavailable');
    },
  );

  test(
    'ids are always fresh; the request time is when it was asked, not when the queue went out',
    () async {
      final hub = FakeHub('space-1'), keys = Keyring();
      var clock = DateTime.utc(2026, 12, 3, 8);
      final mac = _Device(
        hub,
        keys,
        'mac',
        hold: const Duration(milliseconds: 5),
        now: () => clock,
      );
      final phone = _Device(hub, keys, 'phone', now: () => clock);
      final first = mac.approvals.request(critical: false, ask: _ask);
      expect(await first.outcome, (decision: 'released', forTask: false));
      expect(
        mac.approvals.request(critical: false, ask: _ask).approval,
        isNot(first.approval),
      );
      clock = clock.add(const Duration(minutes: 20));
      await mac.round();
      await phone.round();
      expect(
        phone.model.item(approvalKey(first.approval))?['asked'],
        '2026-12-03T08:00:00.000Z',
      );
      expect(
        phone.approvals.cards().map((c) => c.state),
        everyElement(ApprovalCardState.released),
      );
      phone.approvals.dispose();
      mac.approvals.dispose();
    },
  );

  test(
    'the request time is kept verbatim, with the phone\'s microseconds',
    () async {
      final model = WorkModel('x');
      await model.apply([
        (
          op: {
            'type': 'approval.request',
            'approval': 'a',
            'task': null,
            'critical': false,
            'ask': {'summary': 's'},
            'n': 1,
            'at': '2026-12-03T08:00:00.123456Z',
          },
          from: 'p',
          own: false,
        ),
      ]);
      expect(
        model.item(approvalKey('a'))?['asked'],
        '2026-12-03T08:00:00.123456Z',
      );
    },
  );

  test('a request nobody can act on closes: its task ended, or its '
      'requester left the Space', () async {
    final hub = FakeHub('space-1'), keys = Keyring();
    Set<String>? members = {'mac', 'phone'};
    final mac = _Device(hub, keys, 'mac');
    final phone = _Device(hub, keys, 'phone', members: () => members);
    expect(
      phone.model.write({
        'type': 'task.create',
        'task': 'k1',
        'executor': 'mac',
        'spec': {'goal': 'g'},
        'expires': '2027-01-01T00:00:00.000Z',
      }),
      isTrue,
    );
    await phone.round();
    await mac.round();
    expect(mac.model.write({'type': 'task.claim', 'task': 'k1'}), isTrue);
    final r = mac.approvals.request(task: 'k1', critical: false, ask: _ask);
    mac.approvals.request(
      task: null,
      critical: false,
      ask: (summary: '读取日历', title: null, detail: null),
    );
    await mac.round();
    await phone.round();
    expect(phone.approvals.cards(), hasLength(2));
    expect(
      mac.model.write({
        'type': 'task.result',
        'task': 'k1',
        'status': 'failed',
        'result': {'text': ''},
      }),
      isTrue,
    );
    await mac.round();
    await phone.round();
    expect(phone.approvals.cards().map((c) => c.ask.summary), ['读取日历']);
    expect(phone.approvals.answer(r.approval, 'approve'), 'not_found');
    members = {'phone'};
    expect(phone.approvals.cards(), isEmpty);
    members = null;
    expect(phone.approvals.cards(), hasLength(1));
  });
}
