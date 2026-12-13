import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/agent_core/schedule_repository.dart';
import 'package:nova_mobile/conversation/local_conversation_store.dart';
import 'package:nova_mobile/conversation/proactive_inbox.dart';
import 'package:nova_mobile/sync/background_owner.dart';
import 'package:nova_mobile/agent_core/schedule_time.dart';
import 'package:nova_mobile/sync/push_notice.dart';
import 'package:nova_mobile/sync/space_schedules.dart';
import 'package:nova_mobile/ui/local_schedules_page.dart'
    show schedulePresets, schedulePresetInput;
import 'package:nova_mobile/sync/work_log.dart';

import '../agent_core_test.dart' show MemoryPersistence;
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
    'messages': true,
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
      readsMessages: () => readsMessages,
      now: () => now,
    );
  }
  final Directory dir;
  late final ScheduleRepository repository;
  late final PhoneSpaceSchedules space;
  final work = WorkModel('iphone');
  var members = {'mac', 'iphone'};
  var readsMessages = true;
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
  test('a definition saved before the messages scope reads as not reading '
      'messages; an unknown scope is still refused', () {
    final old = desktopDef();
    (old['context'] as Map).remove('messages');
    expect(validSharedDefinition(old), isTrue);
    final unknown = desktopDef();
    (unknown['context'] as Map)['mail'] = true;
    expect(validSharedDefinition(unknown), isFalse);
  });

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
      // Only todos: the phone's all-records scope would be wider, so it is
      // not granted. Connected messages map one to one; files (knowledge)
      // stay as shared.
      expect(item['context'], {'life': false, 'web': false, 'messages': true});
      expect(item['permission'], 'auto');
      expect(item['provider'], ScheduleRepository.spaceProvider);
      expect(sharedDefinition(item), desktopDef());
      // "立即执行" elsewhere sends this; the desktop hashes the log's
      // definition alike (runtime space-schedules.test.ts defHash).
      expect(
        sharedDefinitionHash(item),
        'V7OC7A1KSxkeamAthFd5T_VaM-hSAmV1FKq36bANz5Q',
      );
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
        'context': {'life': false, 'web': true, 'messages': true},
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
        'messages': false,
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

  test('a task that reads connected messages is not taken over by a phone '
      'that cannot read them (board connector-read-1211)', () async {
    await withFixture((f) async {
      await f.remote('mac', {
        'type': 'schedule.define',
        'schedule': 's1',
        'def': desktopDef(),
      });
      await f.space.sync();
      // Past the takeover time, the computer unseen for 40 minutes.
      f.now = slot.millisecondsSinceEpoch + 31 * min;
      f.presence = (
        owner: 'mac',
        ownerSeen: slot.millisecondsSinceEpoch - 40 * min,
      );
      final run = (await f.repository.claimDue()).single;
      f.readsMessages = false;
      expect(await f.space.gate(run, foreground: true), 'wait');
      expect(await f.work.changes(), isEmpty);
      // Once it can read them (it collects Feishu itself), it takes over.
      f.readsMessages = true;
      expect(await f.space.gate(run, foreground: true), 'wait');
      expect((await f.work.changes()).single['type'], 'schedule.claim');
    });
  });

  test(
    'the Feishu preset shares messages, and a later edit keeps it',
    () async {
      await withFixture((f) async {
        final preset = schedulePresets(
          'zh',
        ).firstWhere((p) => p.name == '飞书周报');
        final item = await f.repository.create(
          schedulePresetInput(
            preset,
            time: '18:00',
            timezone: 'UTC',
            provider: 'https://api.example.com/v1|m1',
          ),
        );
        expect((item['context'] as Map)['messages'], true);
        expect((sharedDefinition(item)['context'] as Map)['messages'], true);
        // Turned off in the form: off in the Space too, even with the last
        // shared version still on.
        final off = {
          ...item,
          'context': {...item['context'] as Map}..remove('messages'),
          'space': {
            'context': {
              'todos': false,
              'goals': false,
              'tasks': false,
              'memory': false,
              'knowledge': false,
              'messages': true,
              'search': false,
            },
          },
        };
        expect((sharedDefinition(off)['context'] as Map)['messages'], false);
      });
    },
  );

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
        (
          Notice(
            NoticeKind.result,
            '晨间简报',
            '今天 3 个日程',
            message: 'scheduled-result:${run['run_id']}',
          ),
          noticeTag('s1'),
        ),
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

  test('a completed run without a stored answer reports no text and a '
      'not-done notice', () async {
    await withFixture((f) async {
      await f.remote('mac', {
        'type': 'schedule.define',
        'schedule': 's1',
        'def': {...desktopDef(), 'executor': 'iphone'},
      });
      await f.space.sync();
      f.now = slot.millisecondsSinceEpoch + min;
      final run = (await f.repository.claimDue()).single;
      f.presence = (owner: 'mac', ownerSeen: f.now);
      expect(await f.space.gate(run, foreground: true), 'wait');
      await f.readBack();
      expect(await f.space.gate(run, foreground: true), 'run');
      await f.space.finished({...run, 'status': 'completed'}, () async => null);
      await f.readBack();
      final item = f.work.item(scheduleKey('s1', run['slot']['scheduled_at']))!;
      expect(item['result'], {'outcome': 'completed', 'text': ''});
      expect(f.notices.single.$1.body, '本次未完成，点按查看详情。');
    });
  });

  test('a push points at a message only when this phone writes one for the '
      'run: not for a cancelled run or a missed slot', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    BackgroundGate.shared = () => true;
    addTearDown(BackgroundGate.reset);
    for (final status in [
      'completed',
      'failed',
      'outcome_unknown',
      'cancelled',
      'missed',
    ]) {
      await withFixture((f) async {
        await f.remote('mac', {
          'type': 'schedule.define',
          'schedule': 's1',
          'def': {...desktopDef(), 'executor': 'iphone'},
        });
        await f.space.sync();
        f.now = slot.millisecondsSinceEpoch + min;
        final run = (await f.repository.claimDue()).single;
        f.presence = (owner: 'mac', ownerSeen: f.now);
        expect(await f.space.gate(run, foreground: true), 'wait');
        await f.readBack();
        expect(await f.space.gate(run, foreground: true), 'run');
        final done = {...run, 'status': status};
        await f.space.finished(done, () async => '今天 3 个日程');
        final notice = f.notices.single.$1;

        // What the inbox makes of the same run on this phone, opened for the
        // first time only after the run ended (the notice came first).
        final store = ConversationStore(MemoryPersistence());
        await store.open();
        await store.ensureMain();
        f.now += 5 * min;
        final inbox = ScheduledResultsInbox(
          File('${f.dir.path}/proactive-delivered-v1.json'),
          now: () => DateTime.fromMillisecondsSinceEpoch(f.now, isUtc: true),
        );
        Future<String> result(String _) async => '今天 3 个日程';
        await inbox.sync(store, [done], result);
        final ids = {
          for (final m
              in store.conversation(ConversationStore.mainId)['messages']
                  as List)
            m['id'],
        };
        if (status == 'cancelled' || status == 'missed') {
          expect(notice.message, isNull, reason: status);
        } else {
          expect(notice.message, isNotNull, reason: status);
        }
        if (notice.message != null) {
          expect(ids, contains(notice.message), reason: status);
        }
      });
    }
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

  test('an upgrade alone is not an edit: a definition synced before the '
      'messages scope does not undo a pause from another device', () async {
    await withFixture((f) async {
      final legacy = desktopDef()
        ..['context'] = ({...desktopDef()['context'] as Map}
          ..remove('messages'));
      await f.remote('mac', {
        'type': 'schedule.define',
        'schedule': 's1',
        'def': legacy,
      });
      await f.space.sync();
      expect(await f.work.changes(), isEmpty);
      // What an older phone recorded: the hash of the shape without messages.
      final file = File('${f.dir.path}/schedule-sync.json');
      final saved = jsonDecode(await file.readAsString()) as Map;
      (saved['synced'] as Map)['s1'] = definitionHash(legacy);
      await file.writeAsString(jsonEncode(saved));
      final upgraded = PhoneSpaceSchedules(
        repository: f.repository,
        directory: f.dir,
        work: () => f.work,
        device: () => 'iphone',
        members: () => f.members,
        presence: () => f.presence,
        notifyPhones: (notice, tag) async {},
      );
      // The computer pauses it; the upgraded phone adopts the pause rather
      // than sending its unedited copy back.
      await f.remote('mac', {
        'type': 'schedule.define',
        'schedule': 's1',
        'def': {...legacy, 'enabled': false},
      });
      await upgraded.sync();
      expect(await f.work.changes(), isEmpty);
      expect(f.repository.items.single['enabled'], isFalse);
    });
  });

  test('a long title is clipped, then trimmed, as the desktop reads it', () {
    final title = '${'a' * 199} bcd';
    final def = sharedDefinition({
      'title': title,
      'goal': 'g',
      'acceptance': 'ok',
      'rule': {'kind': 'daily', 'timezone': 'UTC', 'time': '08:00'},
      'context': {'life': false, 'web': false},
      'enabled': true,
    });
    expect(def['title'], 'a' * 199);
  });

  test('an edit of ours the hub took, then changed back by another device '
      'to where it started, is news rather than ours on its way', () async {
    await withFixture((f) async {
      await f.remote('mac', {
        'type': 'schedule.define',
        'schedule': 's1',
        'def': desktopDef(),
      });
      await f.space.sync();
      final item = f.repository.items.single;
      // This phone stops reading messages; the hub takes it, then the
      // computer turns them back on, and this phone reads both in one round.
      await f.repository.update('s1', item['revision'] as int, {
        for (final k in [
          'title',
          'goal',
          'acceptance',
          'rule',
          'provider',
          'permission',
        ])
          k: item[k],
        'context': {'life': false, 'web': false},
      });
      await f.space.sync();
      final ours = await f.work.changes();
      expect(ours.single['def']['context']['messages'], false);
      await f.work.apply([
        for (final op in ours) (op: op, from: 'iphone', own: true),
        (
          op: {
            'type': 'schedule.define',
            'schedule': 's1',
            'def': desktopDef(),
          },
          from: 'mac',
          own: false,
        ),
      ]);
      await f.space.sync();
      expect((f.repository.items.single['context'] as Map)['messages'], isTrue);
      expect(await f.work.changes(), isEmpty);
    });
  });

  test('an edit of ours still on its way, then changed back here, is sent '
      'again once it is read back rather than adopted', () async {
    await withFixture((f) async {
      await f.remote('mac', {
        'type': 'schedule.define',
        'schedule': 's1',
        'def': desktopDef(),
      });
      await f.space.sync();
      Future<void> retitle(String title) async {
        final item = f.repository.items.single;
        await f.repository.update('s1', item['revision'] as int, {
          for (final k in [
            'goal',
            'acceptance',
            'rule',
            'provider',
            'context',
            'permission',
          ])
            k: item[k],
          'title': title,
        });
      }

      await retitle('早报');
      await f.space.sync();
      // Sent, not read back yet.
      final ours = await f.work.changes();
      expect(ours.single['def']['title'], '早报');
      // Changed back here meanwhile: the log agrees for now, nothing goes out.
      await retitle('晨间简报');
      await f.space.sync();
      expect(await f.work.changes(), isEmpty);
      // Ours read back: the later edit here goes out after it.
      await f.work.apply([
        for (final op in ours) (op: op, from: 'iphone', own: true),
      ]);
      await f.space.sync();
      expect(f.repository.items.single['title'], '晨间简报');
      final again = await f.work.changes();
      expect(again.single['def']['title'], '晨间简报');
    });
  });

  test('"立即执行": paused in the log it is refused; otherwise its claim goes '
      'out under the moment asked and the result follows it', () async {
    await withFixture((f) async {
      await f.remote('mac', {
        'type': 'schedule.define',
        'schedule': 's1',
        'def': {...desktopDef(), 'enabled': false},
      });
      expect(await f.space.beforeManual('s1'), 'schedule_paused');
      await f.remote('mac', {
        'type': 'schedule.define',
        'schedule': 's1',
        'def': desktopDef(),
      });
      expect(await f.space.beforeManual('s1'), isNull);
      final run = await f.repository.claimManual('s1');
      f.space.claimManual(run);
      final at = run['slot']['scheduled_at'] as String;
      final key = scheduleKey('s1', at);
      expect(f.work.claim(key).standing, ClaimStanding.pending);
      // Reported before the claim is read back: the result is queued after it.
      await f.space.finished({...run, 'status': 'completed'}, () async => '好');
      await f.readBack();
      expect(f.work.item(key)!['claimer'], 'iphone');
      expect(f.work.item(key)!['status'], 'done');
      expect(f.notices.single.$1.body, '好');
      await f.remote('mac', {'type': 'schedule.remove', 'schedule': 's1'});
      expect(await f.space.beforeManual('s1'), 'schedule_not_found');
    });
  });

  test('a manual run whose claim never went out claims when it reports, '
      'recent ones only', () async {
    await withFixture((f) async {
      await f.remote('mac', {
        'type': 'schedule.define',
        'schedule': 's1',
        'def': desktopDef(),
      });
      await f.space.sync();
      final run = await f.repository.claimManual('s1');
      f.now += 25 * 60 * min;
      await f.space.finished({...run, 'status': 'completed'}, () async => '旧');
      expect(await f.work.changes(), isEmpty);
      f.now -= 2 * 60 * min;
      await f.space.finished({...run, 'status': 'completed'}, () async => '新');
      await f.readBack();
      final key = scheduleKey('s1', run['slot']['scheduled_at'] as String);
      expect(f.work.item(key)!['status'], 'done');
    });
  });

  test('a desktop goal past 8,000 characters imports here, so the scopes '
      'it revokes hold for "立即执行"', () async {
    await withFixture((f) async {
      await f.remote('mac', {
        'type': 'schedule.define',
        'schedule': 's1',
        'def': desktopDef(),
      });
      await f.space.sync();
      expect(f.repository.items.single['permission'], 'auto');
      await f.remote('mac', {
        'type': 'schedule.define',
        'schedule': 's1',
        'def': {
          ...desktopDef(),
          'goal': 'x' * 8001,
          'context': {...desktopDef()['context'] as Map, 'messages': false},
          'permission': 'read_only',
        },
      });
      expect(await f.space.beforeManual('s1'), isNull);
      final item = f.repository.items.single;
      expect((item['goal'] as String).length, 8001);
      expect((item['context'] as Map)['messages'], isNot(true));
      expect(item['permission'], 'read_only');
    });
  });

  test('a log version this phone could not take in is not run from the old '
      'copy: "立即执行" is refused and no slot is claimed', () async {
    await withFixture((f) async {
      await f.remote('mac', {
        'type': 'schedule.define',
        'schedule': 's1',
        'def': {...desktopDef(), 'executor': 'iphone'},
      });
      await f.space.sync();
      // A rule this phone refuses: the import fails, the old copy stays.
      await f.remote('mac', {
        'type': 'schedule.define',
        'schedule': 's1',
        'def': {
          ...desktopDef(),
          'executor': 'iphone',
          'permission': 'read_only',
          'rule': {'kind': 'daily', 'timezone': 'UTC', 'time': '8am'},
        },
      });
      expect(await f.space.beforeManual('s1'), 'schedule_version_changed');
      expect(f.repository.items.single['permission'], 'auto');
      f.now = slot.millisecondsSinceEpoch + min;
      f.presence = (owner: 'mac', ownerSeen: f.now);
      final run = (await f.repository.claimDue()).single;
      expect(await f.space.gate(run, foreground: true), 'wait');
      expect(await f.work.changes(), isEmpty);
      // Another device's newer shape: refused too.
      await f.remote('mac', {
        'type': 'schedule.define',
        'schedule': 's1',
        'def': {...desktopDef(), 'extra': 1},
      });
      expect(await f.space.beforeManual('s1'), 'schedule_unsupported');
    });
  });

  test('a claim of ours whose run is gone (removed before it was bound) is '
      'settled as failed, not left running', () async {
    await withFixture((f) async {
      await f.remote('mac', {
        'type': 'schedule.define',
        'schedule': 's1',
        'def': desktopDef(),
      });
      await f.space.sync();
      final run = await f.repository.claimManual('s1');
      f.space.claimManual(run);
      await f.readBack();
      final key = scheduleKey('s1', run['slot']['scheduled_at'] as String);
      expect(f.work.item(key)!['state'], 'running');
      // The process ended here; on restart the removal comes in and the
      // unbound run goes with the task.
      await f.remote('mac', {'type': 'schedule.remove', 'schedule': 's1'});
      await f.space.sync();
      expect(f.repository.runs, isEmpty);
      await f.readBack();
      expect(f.work.item(key)!['state'], 'finished');
      expect(f.work.item(key)!['status'], 'failed');
      // Once only.
      await f.space.sync();
      expect(await f.work.changes(), isEmpty);
    });
  });

  test('a result queued before a restart is not queued or noticed again '
      'before it is read back', () async {
    await withFixture((f) async {
      await f.remote('mac', {
        'type': 'schedule.define',
        'schedule': 's1',
        'def': desktopDef(),
      });
      await f.space.sync();
      final run = await f.repository.claimManual('s1');
      f.space.claimManual(run);
      await f.readBack();
      final done = {...run, 'status': 'completed'};
      await f.space.finished(done, () async => '好');
      // Sent, not read back yet; then the app restarts.
      expect((await f.work.changes()).single['type'], 'schedule.result');
      final again = PhoneSpaceSchedules(
        repository: f.repository,
        directory: f.dir,
        work: () => f.work,
        device: () => 'iphone',
        members: () => f.members,
        presence: () => f.presence,
        notifyPhones: (notice, tag) async => f.notices.add((notice, tag)),
        now: () => f.now,
      );
      await again.finished(done, () async => '好');
      expect(await f.work.changes(), isEmpty);
      expect(f.notices, hasLength(1));
      // Manual: the notice points at no conversation message.
      expect(f.notices.single.$1.message, isNull);
    });
  });
}
