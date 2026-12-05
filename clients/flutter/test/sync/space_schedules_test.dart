import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/agent_core/schedule_repository.dart';
import 'package:nova_mobile/agent_core/schedule_time.dart';
import 'package:nova_mobile/sync/push_notice.dart';
import 'package:nova_mobile/sync/space_schedules.dart';
import 'package:nova_mobile/sync/work_log.dart';

import '../local_life_test.dart' show MemoryLifePersistence;

// 15 §3 (P6) on the phone: definitions mirrored through the `work` log in the
// shared shape, claim before running (foreground only), result and notice.

final slot = DateTime.utc(2026, 12, 4, 8);
const min = 60000;

Map<String, dynamic> desktopDef({String title = '晨间简报'}) => {
  'v': 1,
  'title': title,
  'goal': '说今天的日程',
  'acceptance': ['列出日程', '提醒带伞'],
  'rule': {'kind': 'daily', 'timezone': 'UTC', 'time': '08:00'},
  'context': {
    'todos': true,
    'goals': false,
    'tasks': false,
    'memory': false,
    'knowledge': true,
    'search': false,
  },
  'executor': 'auto',
  'permission': 'auto',
  'enabled': true,
};

class Fixture {
  Fixture(this.dir) {
    repository = ScheduleRepository(
      MemoryLifePersistence(),
      deviceId: 'iphone',
      clock: ScheduleClock(),
      now: () => DateTime.fromMillisecondsSinceEpoch(now, isUtc: true),
    );
    space = PhoneSpaceSchedules(
      repository: repository,
      directory: dir,
      work: () => work,
      device: () => 'iphone',
      members: () => members,
      presence: () => presence,
      notifyPhones: (notice, tag) async => notices.add((notice, tag)),
      now: () => now,
    );
  }
  final Directory dir;
  late final ScheduleRepository repository;
  late final PhoneSpaceSchedules space;
  final work = WorkModel('iphone');
  var members = {'mac', 'iphone'};
  ({String? owner, int? ownerSeen})? presence;
  var now = slot.millisecondsSinceEpoch - 10 * min;
  final notices = <(Notice, String)>[];

  /// What the hub would hand back: this device's queued ops, confirmed.
  Future<void> readBack() async {
    final ops = await work.changes();
    await work.apply([
      for (final op in ops) (op: op, from: 'iphone', own: true),
    ]);
  }

  Future<void> remote(String from, Map<String, dynamic> op) =>
      work.apply([(op: op, from: from, own: false)]);
}

Future<void> withFixture(Future<void> Function(Fixture f) body) async {
  final dir = await Directory.systemTemp.createTemp('nova-phone-schedules-');
  final f = Fixture(dir);
  try {
    await f.repository.open();
    await body(f);
  } finally {
    f.repository.dispose();
    await dir.delete(recursive: true);
  }
}

void main() {
  test('a desktop definition comes in and goes back out unchanged', () async {
    await withFixture((f) async {
      await f.remote('mac', {
        'type': 'schedule.define',
        'schedule': 's1',
        'def': desktopDef(),
      });
      await f.space.sync();
      final item = f.repository.items.single;
      expect(item['id'], 's1');
      expect(item['acceptance'], '列出日程\n提醒带伞');
      // Only todos (and knowledge, which the phone has not): the phone's
      // all-records scope would be wider, so it is not granted.
      expect(item['context'], {'life': false, 'web': false});
      expect(item['permission'], 'auto');
      expect(item['provider'], ScheduleRepository.spaceProvider);
      expect(sharedDefinition(item), desktopDef());
      // Nothing to send back.
      await f.space.sync();
      expect(await f.work.changes(), isEmpty);
      // An edit here goes out in the shared shape, what the phone cannot
      // hold kept from the last shared version.
      await f.repository.update('s1', item['revision'] as int, {
        'title': '早报',
        'goal': item['goal'],
        'acceptance': item['acceptance'],
        'rule': item['rule'],
        'provider': item['provider'],
        'context': item['context'],
        'permission': 'confirm',
      });
      await f.space.sync();
      final sent = await f.work.changes();
      expect(sent.single['type'], 'schedule.define');
      expect(sent.single['def'], {
        ...desktopDef(title: '早报'),
        // `confirm` is unattended read_only to the others.
        'permission': 'read_only',
      });
      // The hub hands it back.
      await f.work.apply([
        for (final op in sent) (op: op, from: 'iphone', own: true),
      ]);
      // Turning the web on changes only `search`.
      final edited = f.repository.items.single;
      await f.repository.update('s1', edited['revision'] as int, {
        for (final k in [
          'title',
          'goal',
          'acceptance',
          'rule',
          'provider',
          'permission',
        ])
          k: edited[k],
        'context': {'life': false, 'web': true},
      });
      await f.space.sync();
      final web = await f.work.changes();
      expect(web.single['def']['context'], {
        ...desktopDef()['context'] as Map,
        'search': true,
      });
      await f.work.apply([
        for (final op in web) (op: op, from: 'iphone', own: true),
      ]);
      // "在哪台做" (board B ④) goes out as the executor.
      final latest = f.repository.items.single;
      await f.repository.setExecutor('s1', latest['revision'] as int, 'iphone');
      await f.space.sync();
      expect((await f.work.changes()).last['def']['executor'], 'iphone');
    });
  });

  test('a phone schedule is published; a removal there deletes it here; '
      'an unreadable shape is left alone', () async {
    await withFixture((f) async {
      final made = await f.repository.create({
        'title': '每日英语',
        'goal': '一个单词',
        'acceptance': '给出例句',
        'rule': {'kind': 'daily', 'timezone': 'UTC', 'time': '09:00'},
        'provider': 'https://example.test|m',
        'context': {'life': false, 'web': true},
      });
      await f.space.sync();
      await f.readBack();
      final def = f.work.item(definitionKey(made['id']))!['def'] as Map;
      expect(def['context'], {
        'todos': false,
        'goals': false,
        'tasks': false,
        'memory': false,
        'knowledge': false,
        'search': true,
      });
      expect(def['permission'], 'read_only');
      // A newer shape for it: not taken for a removal.
      await f.remote('mac', {
        'type': 'schedule.define',
        'schedule': made['id'],
        'def': {...def, 'future': 1},
      });
      await f.space.sync();
      expect(f.repository.items.single['title'], '每日英语');
      await f.remote('mac', {
        'type': 'schedule.remove',
        'schedule': made['id'],
      });
      await f.space.sync();
      expect(f.repository.items, isEmpty);
    });
  });

  test('gate: claims only in the foreground and runs once the claim is won; '
      'skips a slot another device won; missed past the window', () async {
    await withFixture((f) async {
      await f.remote('mac', {
        'type': 'schedule.define',
        'schedule': 's1',
        'def': {...desktopDef(), 'executor': 'iphone'},
      });
      await f.space.sync();
      f.now = slot.millisecondsSinceEpoch + min;
      final run = (await f.repository.claimDue()).single;
      // No fresh owner decision: nothing is claimed.
      expect(await f.space.gate(run, foreground: true), 'wait');
      f.presence = (owner: 'mac', ownerSeen: f.now);
      // Pinned to this phone, but in the background: wait for the user.
      expect(await f.space.gate(run, foreground: false), 'wait');
      expect(await f.work.changes(), isEmpty);
      expect(await f.space.gate(run, foreground: true), 'wait');
      expect(await f.space.gate(run, foreground: true), 'wait');
      await f.readBack();
      expect(await f.space.gate(run, foreground: true), 'run');
      // Settled: result to the log, notice to the other phones.
      final done = {...run, 'status': 'completed'};
      await f.space.finished(done, () async => '今天 3 个日程');
      await f.space.finished(done, () async => '今天 3 个日程');
      await f.readBack();
      final key = scheduleKey('s1', run['slot']['scheduled_at']);
      expect(f.work.item(key)!['status'], 'done');
      expect(f.notices, [
        (const Notice(NoticeKind.result, '晨间简报', '今天 3 个日程'), noticeTag('s1')),
      ]);
      // Another slot the desktop won is skipped; a stale one is missed.
      final next = {
        ...run,
        'slot': {...run['slot'], 'scheduled_at': '2026-12-05T08:00:00.000Z'},
      };
      await f.remote('mac', {
        'type': 'schedule.claim',
        'schedule': 's1',
        'slot': '2026-12-05T08:00:00.000Z',
      });
      f.now = DateTime.utc(2026, 12, 5, 8, 1).millisecondsSinceEpoch;
      expect(await f.space.gate(next, foreground: true), 'skip');
      final later = {
        ...run,
        'slot': {...run['slot'], 'scheduled_at': '2026-12-06T08:00:00.000Z'},
      };
      f.now = DateTime.utc(2026, 12, 6, 10, 1).millisecondsSinceEpoch;
      expect(await f.space.gate(later, foreground: true), 'missed');
      // Alone in the Space: runs as before.
      f.members = {'iphone'};
      expect(await f.space.gate(later, foreground: false), 'run');
    });
  });

  test('auto: the desktop owner runs it; the phone takes over after 30 '
      'minutes when the owner is away (T7)', () async {
    await withFixture((f) async {
      await f.remote('mac', {
        'type': 'schedule.define',
        'schedule': 's1',
        'def': desktopDef(),
      });
      await f.space.sync();
      f.now = slot.millisecondsSinceEpoch + min;
      final run = (await f.repository.claimDue()).single;
      f.presence = (owner: 'mac', ownerSeen: slot.millisecondsSinceEpoch);
      expect(await f.space.gate(run, foreground: true), 'wait');
      f.now = slot.millisecondsSinceEpoch + 31 * min;
      expect(await f.space.gate(run, foreground: true), 'wait');
      expect((await f.work.changes()).single['type'], 'schedule.claim');
      // Remembered as a takeover: "补做" in the detail.
      expect(f.repository.run(run['run_id'])['took_over'], isTrue);
      // Paused in the log (the local copy not updated yet): not claimed.
      final next = {
        ...run,
        'slot': {...run['slot'], 'scheduled_at': '2026-12-05T08:00:00.000Z'},
      };
      await f.remote('mac', {
        'type': 'schedule.define',
        'schedule': 's1',
        'def': {...desktopDef(), 'enabled': false},
      });
      f.now = DateTime.utc(2026, 12, 5, 8, 31).millisecondsSinceEpoch;
      expect(await f.space.gate(next, foreground: true), 'skip');
    });
  });
}
