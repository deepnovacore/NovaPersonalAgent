import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/sync/settings_sync.dart';
import 'package:nova_mobile/ui/usage_page.dart';
import 'package:nova_mobile/usage/device_usage.dart';
import 'package:nova_mobile/usage/usage_ledger.dart';
import 'package:nova_mobile/usage/usage_pricing.dart';
import 'package:nova_mobile/usage/usage_record.dart';
import 'package:nova_mobile/usage/usage_share.dart';

UsageRecord _r(
  DateTime at, {
  String provider = 'deepseek',
  String host = 'api.deepseek.com',
  String model = 'deepseek-flash',
  UsageFeature feature = UsageFeature.chat,
  int input = 1000000,
  int output = 0,
  UsageBilling billing = UsageBilling.metered,
}) => UsageRecord(
  at: at,
  provider: provider,
  host: host,
  service: UsageService.llm,
  model: model,
  feature: feature,
  outcome: UsageOutcome.success,
  source: UsageSource.reported,
  billing: billing,
  inputTokens: input,
  outputTokens: output,
);

Map<String, Object?> _valid() => {
  'v': 1,
  'updatedAt': '2026-12-12T10:00:00.000Z',
  'priceDate': '2026-12-11',
  'months': [
    {
      'month': '2026-12',
      'cny': 1.5,
      'usd': 0,
      'calls': 3,
      'unpriced': 1,
      'vendors': [
        {
          'id': 'deepseek',
          'cny': 1.5,
          'usd': 0,
          'calls': 3,
          'unpriced': 1,
          'models': [
            {
              'id': 'deepseek-flash',
              'cny': 1.5,
              'usd': 0,
              'calls': 3,
              'unpriced': 1,
            },
          ],
        },
      ],
      'features': [
        {'id': 'chat', 'cny': 1.5, 'usd': 0, 'calls': 3, 'unpriced': 1},
      ],
    },
  ],
};

void main() {
  group('the contract', () {
    test('a valid entry round-trips', () {
      final usage = DeviceUsage.fromJson(_valid())!;
      expect(usage.months.single.total.cny, 1.5);
      expect(
        usage.months.single.vendors.single.models.single.id,
        'deepseek-flash',
      );
      expect(
        DeviceUsage.fromJson(jsonDecode(jsonEncode(usage.toJson()))),
        isNotNull,
      );
    });

    test('anything off the contract drops the whole entry', () {
      Map<String, Object?> month() =>
          (_valid()['months'] as List).first as Map<String, Object?>;
      final broken = <Map<String, Object?>>[
        {..._valid(), 'v': 2},
        {..._valid(), 'updatedAt': 3},
        {..._valid(), 'months': 'x'},
        {
          ..._valid(),
          'months': [
            {...month(), 'month': '2026-13'},
          ],
        },
        {
          ..._valid(),
          'months': [
            {...month(), 'cny': -1},
          ],
        },
        {
          ..._valid(),
          'months': [
            {...month(), 'calls': 1.5},
          ],
        },
        // Oldest first, or a repeat.
        {
          ..._valid(),
          'months': [
            {...month(), 'month': '2026-10'},
            {...month(), 'month': '2026-11'},
          ],
        },
        {
          ..._valid(),
          'months': [month(), month()],
        },
        {
          ..._valid(),
          'months': [
            for (final m in ['2026-12', '2026-11', '2026-10', '2026-09'])
              {...month(), 'month': m},
          ],
        },
        {
          ..._valid(),
          'months': [
            {
              ...month(),
              'vendors': [
                {'id': '', 'cny': 0, 'usd': 0, 'calls': 0, 'unpriced': 0},
              ],
            },
          ],
        },
        // Over 8 KB.
        {..._valid(), 'priceDate': '2026-12-11', 'pad': 'x' * 9000},
      ];
      for (final v in broken) {
        expect(
          DeviceUsage.fromJson(v),
          isNull,
          reason: jsonEncode(v).substring(0, 80),
        );
      }
    });

    test('the settings log takes it only under its owner key', () {
      expect(deviceUsageKey('device.phone1.usage'), 'phone1');
      expect(keyOwner('device.phone1.usage'), 'phone1');
      // Not a device's name entry.
      expect(deviceKey('device.phone1.usage'), isNull);
      Map<String, Object?> op(Object? value) => {
        'type': 'setting.set',
        'key': 'device.phone1.usage',
        'value': value,
      };
      expect(validSettingOp(op(_valid())), isTrue);
      expect(validSettingOp(op(null)), isTrue);
      expect(validSettingOp(op({'v': 1})), isFalse);
    });
  });

  group('building', () {
    test('three newest months, shared feature ids, plans count as calls', () {
      final records = {
        for (final m in [9, 10, 11, 12])
          DateTime(2026, m): [
            _r(DateTime(2026, m, 13, 10)),
            _r(DateTime(2026, m, 13, 10), feature: UsageFeature.dictation),
            _r(
              DateTime(2026, m, 13, 10),
              provider: 'zhipu-coding',
              host: 'open.bigmodel.cn',
              model: 'glm-4.5-air',
              feature: UsageFeature.diary,
              billing: UsageBilling.plan,
            ),
          ],
      };
      final usage = DeviceUsage.build(records, now: DateTime(2026, 12, 13));
      expect(usage.months.map((m) => m.month), [
        '2026-12',
        '2026-11',
        '2026-10',
      ]);
      expect(usage.priceDate, usagePriceDate);
      final dec = usage.months.first;
      expect(dec.total.calls, 3);
      expect(dec.total.unpriced, 0);
      // Sunday: DeepSeek's half price, ¥1 per million input tokens.
      expect(dec.total.cny, closeTo(2, 1e-9));
      expect(dec.features.map((f) => f.id).toSet(), {
        'chat',
        'speech',
        'memory',
      });
      expect(dec.vendors.map((v) => v.id).toSet(), {'deepseek', 'zhipu'});
      expect(DeviceUsage.fromJson(usage.toJson()), isNotNull);
    });

    test('over 8 KB, models go first, then the oldest months', () {
      final records = {
        for (final m in [10, 11, 12])
          DateTime(2026, m): [
            for (var v = 0; v < 40; v++)
              for (var k = 0; k < 5; k++)
                _r(
                  DateTime(2026, m, 13),
                  provider: 'custom',
                  host: 'vendor-$v.example',
                  model: 'model-$k-${'x' * 20}',
                ),
          ],
      };
      final usage = DeviceUsage.build(records, now: DateTime(2026, 12, 13));
      expect(
        utf8.encode(jsonEncode(usage.toJson())).length,
        lessThanOrEqualTo(8192),
      );
      expect(usage.months.first.vendors.first.models, isEmpty);
      expect(usage.months, isNotEmpty);
      expect(DeviceUsage.fromJson(usage.toJson()), isNotNull);
    });
  });

  group('review fixes', () {
    test('only the current month and the two before it, by the calendar', () {
      final usage = DeviceUsage.build({
        DateTime(2026, 12): [_r(DateTime(2026, 12, 13, 10))],
        DateTime(2026, 8): [_r(DateTime(2026, 8, 13, 10))],
      }, now: DateTime(2026, 12, 13));
      // Every month of the window, a quiet one as zeros.
      expect(usage.months.map((m) => m.month), [
        '2026-12',
        '2026-11',
        '2026-10',
      ]);
      expect(usage.months[1].total.calls, 0);
      expect(usage.months[1].vendors, isEmpty);
      expect(DeviceUsage.fromJson(usage.toJson()), isNotNull);
    });

    test('a model on this machine or the LAN stays out', () {
      for (final h in [
        '127.0.0.1',
        'localhost',
        '192.168.1.5',
        '[::1]',
        'nas.local',
      ]) {
        expect(usageLocalHost(h), isTrue, reason: h);
      }
      expect(usageLocalHost('172.32.0.1'), isFalse);
      expect(usageLocalHost('api.deepseek.com'), isFalse);
      final usage = DeviceUsage.build({
        DateTime(2026, 12): [
          _r(DateTime(2026, 12, 13, 10), provider: 'custom', host: '127.0.0.1'),
        ],
      }, now: DateTime(2026, 12, 13));
      expect(usage.months.map((m) => m.total.calls), [0, 0, 0]);
    });

    test('a long model name is cut, not the whole summary', () {
      final usage = DeviceUsage.build({
        DateTime(2026, 12): [_r(DateTime(2026, 12, 13, 10), model: 'm' * 200)],
      }, now: DateTime(2026, 12, 13));
      expect(DeviceUsage.fromJson(usage.toJson()), isNotNull);
      expect(usage.months.first.vendors.single.models.single.id.length, 128);
    });

    test('counts as the computer writes them, models only on vendors', () {
      Map<String, Object?> month() =>
          (_valid()['months'] as List).first as Map<String, Object?>;
      expect(
        DeviceUsage.fromJson({
          ..._valid(),
          'months': [
            {...month(), 'calls': 3.0},
          ],
        }),
        isNotNull,
      );
      for (final bad in [
        {...month(), 'calls': 9007199254740993},
        {
          ...month(),
          'vendors': [
            {
              'id': 'x',
              'cny': 0,
              'usd': 0,
              'calls': 0,
              'unpriced': 0,
              'models': null,
            },
          ],
        },
        {
          ...month(),
          'features': [
            {
              'id': 'chat',
              'cny': 0,
              'usd': 0,
              'calls': 0,
              'unpriced': 0,
              'models': [],
            },
          ],
        },
      ]) {
        expect(
          DeviceUsage.fromJson({
            ..._valid(),
            'months': [bad],
          }),
          isNull,
        );
      }
    });

    test('Qwen bills a thinking request as thinking', () {
      UsageRecord q({bool thinking = false}) => UsageRecord(
        at: DateTime(2026, 12, 13, 10),
        provider: 'qwen',
        host: 'dashscope.aliyuncs.com',
        service: UsageService.llm,
        model: 'qwen-plus',
        feature: UsageFeature.chat,
        outcome: UsageOutcome.success,
        source: UsageSource.reported,
        inputTokens: 1000,
        outputTokens: 100,
        thinking: thinking,
      );
      expect(priceUsage(q())!.cny, closeTo(.001, 1e-9));
      expect(priceUsage(q(thinking: true))!.cny, closeTo(.0016, 1e-9));
      final back = UsageRecord.fromJson(q(thinking: true).toJson())!;
      expect(back.thinking, isTrue);
    });
  });

  group('publishing', () {
    late Directory dir;
    late UsageLedger ledger;
    setUp(() async {
      dir = await Directory.systemTemp.createTemp('device_usage');
      ledger = UsageLedger();
      await ledger.open(dir);
    });
    tearDown(() => dir.delete(recursive: true));

    test('only changed totals, at most every half hour', () async {
      var now = DateTime(2026, 12, 13, 10);
      final sent = <DeviceUsage>[];
      DeviceUsage? space;
      final publisher = UsagePublisher(
        ledger: ledger,
        now: () => now,
        publish: (u) => sent.add(space = u),
        published: () => space,
      );
      // Nothing recorded: nothing to say.
      await publisher.check();
      expect(sent, isEmpty);

      ledger.record(_r(now));
      await ledger.settle();
      await publisher.check();
      expect(sent, hasLength(1));

      // Changed within half an hour of the last write: later.
      final first = now;
      ledger.record(_r(now));
      await ledger.settle();
      now = first.add(const Duration(minutes: 10));
      await publisher.check();
      expect(sent, hasLength(1));
      now = first.add(const Duration(minutes: 31));
      await publisher.check();
      expect(sent, hasLength(2));

      // The same totals again, long after: no write.
      now = first.add(const Duration(hours: 3));
      await publisher.check();
      expect(sent, hasLength(2));
      // Twelve hours on, the same totals go out again with a new time.
      now = first.add(const Duration(hours: 13));
      await publisher.check();
      expect(sent, hasLength(3));
      expect(sent.last.content, sent[1].content);
      expect(sent.last.months.first.total.calls, 2);
      publisher.stop();
    });

    test(
      'after a restart, the last write in the log still holds the half hour',
      () async {
        final now = DateTime(2026, 12, 13, 10);
        ledger.record(_r(now));
        await ledger.settle();
        final sent = <DeviceUsage>[];
        final earlier = DeviceUsage.build(
          {},
          now: now.subtract(const Duration(minutes: 5)),
        );
        final publisher = UsagePublisher(
          ledger: ledger,
          now: () => now,
          publish: sent.add,
          published: () => earlier,
        );
        await publisher.check();
        expect(sent, isEmpty);
        publisher.stop();
      },
    );

    test('a ledger not yet open publishes nothing', () async {
      final sent = <DeviceUsage>[];
      final publisher = UsagePublisher(
        ledger: UsageLedger(),
        now: () => DateTime(2026, 12, 13, 10),
        publish: sent.add,
        published: () => DeviceUsage.build({}, now: DateTime(2026, 12, 1)),
      );
      await publisher.check();
      expect(sent, isEmpty);
      publisher.stop();
    });

    test(
      'a month the ledger lost keeps what was shown, until a clear',
      () async {
        var now = DateTime(2026, 12, 13, 10);
        final sent = <DeviceUsage>[];
        // The Space shows November and December; November's file is gone.
        DeviceUsage? space = DeviceUsage.build({
          DateTime(2026, 12): [_r(DateTime(2026, 12, 2))],
          DateTime(2026, 11): [
            _r(DateTime(2026, 11, 2)),
            _r(DateTime(2026, 11, 3)),
          ],
        }, now: now.subtract(const Duration(hours: 13)));
        final publisher = UsagePublisher(
          ledger: ledger,
          now: () => now,
          publish: (u) => sent.add(space = u),
          published: () => space,
        );
        ledger.record(_r(DateTime(2026, 12, 2)));
        ledger.record(_r(DateTime(2026, 12, 4)));
        await ledger.settle();
        await publisher.check();
        expect(sent, hasLength(1));
        expect(sent.last.month('2026-12')!.total.calls, 2);
        expect(sent.last.month('2026-11')!.total.calls, 2);

        // A clear that cannot read back first: the clear still syncs.
        ledger.failed = true;
        expect(await ledger.clear(), isTrue);
        expect(ledger.failed, isFalse);
        now = now.add(const Duration(hours: 1));
        await publisher.check();
        expect(sent, hasLength(2));
        expect(sent.last.months.map((m) => m.total.calls), [0, 0, 0]);
        publisher.stop();
      },
    );

    test(
      'a month that cannot be read and was never shown skips the publish',
      () async {
        final now = DateTime(2026, 12, 13, 10);
        final sent = <DeviceUsage>[];
        ledger.record(_r(DateTime(2026, 12, 2)));
        await ledger.settle();
        // A month's file this app may not read.
        final nov = File('${dir.path}/usage/2026-11.jsonl');
        await nov.writeAsString('');
        await Process.run('chmod', ['000', nov.path]);
        final publisher = UsagePublisher(
          ledger: ledger,
          now: () => now,
          publish: sent.add,
          published: () => null,
        );
        await publisher.check();
        expect(sent, isEmpty);
        publisher.stop();
      },
    );

    test('a clear survives a restart until the log shows it', () async {
      var now = DateTime(2026, 12, 13, 10);
      final sent = <DeviceUsage>[];
      // What the settings log holds: one call this month.
      DeviceUsage? written = DeviceUsage.build({
        DateTime(2026, 12): [_r(DateTime(2026, 12, 2))],
      }, now: now.subtract(const Duration(hours: 1)));
      ledger.record(_r(DateTime(2026, 12, 2)));
      await ledger.settle();
      expect(await ledger.clear(), isTrue);

      // The zeros are handed over, but the app quits before the round
      // writes them: the log still holds one call.
      final first = UsagePublisher(
        ledger: ledger,
        now: () => now,
        publish: sent.add,
        published: () => written,
      );
      await first.check();
      first.stop();
      expect(sent, hasLength(1));
      expect(sent.last.months.map((m) => m.total.calls), [0, 0, 0]);
      expect(ledger.clearPending, isTrue);

      // Reopened: the zeros go out again instead of the old call staying.
      final reopened = UsageLedger(now: () => now);
      await reopened.open(dir);
      expect(reopened.clearPending, isTrue);
      final second = UsagePublisher(
        ledger: reopened,
        now: () => now,
        publish: (u) => sent.add(written = u),
        published: () => written,
      );
      await second.check();
      expect(sent, hasLength(2));
      expect(sent.last.months.map((m) => m.total.calls), [0, 0, 0]);
      // Written to the log now; the next check drops the mark.
      now = now.add(const Duration(minutes: 31));
      await second.check();
      expect(sent, hasLength(2));
      expect(reopened.clearPending, isFalse);
      second.stop();

      final again = UsageLedger(now: () => now);
      await again.open(dir);
      expect(again.clearPending, isFalse);
    });

    test('the mark stays until the hub has the zeros', () async {
      var now = DateTime(2026, 12, 13, 10);
      var delivered = false;
      final sent = <DeviceUsage>[];
      DeviceUsage? written = DeviceUsage.build({
        DateTime(2026, 12): [_r(DateTime(2026, 12, 2))],
      }, now: now.subtract(const Duration(hours: 1)));
      ledger.record(_r(DateTime(2026, 12, 2)));
      await ledger.settle();
      await ledger.clear();
      final publisher = UsagePublisher(
        ledger: ledger,
        now: () => now,
        // The log's memory takes the zeros at once; its file may not.
        publish: (u) => sent.add(written = u),
        published: () => written,
        delivered: () => delivered,
      );
      await publisher.check();
      expect(sent, hasLength(1));
      now = now.add(const Duration(minutes: 31));
      await publisher.check();
      expect(ledger.clearPending, isTrue, reason: 'offline: not on the hub');
      delivered = true;
      now = now.add(const Duration(minutes: 31));
      await publisher.check();
      expect(ledger.clearPending, isFalse);
      expect(sent, hasLength(1));
      publisher.stop();
    });

    test(
      'a clear before any write lands replaces what was handed over',
      () async {
        final now = DateTime(2026, 12, 13, 10);
        DeviceUsage? staged;
        DeviceUsage? written;
        final publisher = UsagePublisher(
          ledger: ledger,
          now: () => now,
          // Offline: handed over, never written.
          publish: (u) => staged = u,
          published: () => written,
        );
        ledger.record(_r(DateTime(2026, 12, 2)));
        await ledger.settle();
        await publisher.check();
        expect(staged!.months.first.total.calls, 1);
        await ledger.clear();
        var at = now.add(const Duration(minutes: 31));
        final later = UsagePublisher(
          ledger: ledger,
          now: () => at,
          publish: (u) => staged = u,
          published: () => written,
        );
        await later.check();
        expect(staged!.months.map((m) => m.total.calls), [0, 0, 0]);
        expect(ledger.clearPending, isTrue);
        // Back online, the zeros are written: the mark goes.
        written = staged;
        at = at.add(const Duration(minutes: 31));
        await later.check();
        expect(ledger.clearPending, isFalse);
        publisher.stop();
        later.stop();
      },
    );

    test(
      'a second clear replaces totals handed over since the first',
      () async {
        var now = DateTime(2026, 12, 13, 10);
        // The log shows the zeros of an earlier clear, on the hub already.
        DeviceUsage? written = DeviceUsage.build(
          {},
          now: now.subtract(const Duration(hours: 1)),
        );
        DeviceUsage? staged;
        final publisher = UsagePublisher(
          ledger: ledger,
          now: () => now,
          // Offline: handed over, not collected by a round yet.
          publish: (u) => staged = u,
          published: () => written,
        );
        ledger.record(_r(DateTime(2026, 12, 2)));
        await ledger.settle();
        await publisher.check();
        expect(staged!.months.first.total.calls, 1);

        // Cleared again before the round: the log still reads zeros.
        await ledger.clear();
        now = now.add(const Duration(minutes: 5));
        await publisher.check();
        expect(staged!.months.map((m) => m.total.calls), [0, 0, 0]);
        expect(ledger.clearPending, isTrue);
        // The zeros reach the log and the hub: now the mark goes.
        written = staged;
        now = now.add(const Duration(minutes: 31));
        await publisher.check();
        expect(ledger.clearPending, isFalse);
        publisher.stop();
      },
    );

    test('undoing a clear leaves nothing to share as cleared', () async {
      ledger.record(_r(DateTime(2026, 12, 2)));
      await ledger.settle();
      await ledger.clear();
      expect(ledger.clearPending, isTrue);
      await ledger.undoClear();
      expect(ledger.clearPending, isFalse);
      final reopened = UsageLedger();
      await reopened.open(dir);
      expect(reopened.clearPending, isFalse);
      expect(await reopened.month(DateTime(2026, 12)), hasLength(1));
    });

    test('the totals are checked again once the ledger opens', () async {
      final late = UsageLedger();
      var seen = 0;
      late.revision.addListener(() => seen++);
      await late.open(dir);
      expect(seen, 1);
    });

    test('a write cut short is not a call and spoils no other', () async {
      ledger.record(_r(DateTime(2026, 12, 2)));
      await ledger.settle();
      final file = File('${dir.path}/usage/2026-12.jsonl');
      // Cut inside a character of a Chinese model name.
      final cut = utf8.encode('{"at":"2026-12-02T00:00:00.000","model":"深度');
      await file.writeAsBytes(
        cut.sublist(0, cut.length - 1),
        mode: FileMode.append,
      );
      final read = await ledger.monthRead(DateTime(2026, 12));
      expect(read.failed, isFalse);
      expect(read.records, hasLength(1));
      ledger.record(_r(DateTime(2026, 12, 3)));
      await ledger.settle();
      expect(await ledger.month(DateTime(2026, 12)), hasLength(2));
    });

    test('undoing a clear keeps the first call after a cut write', () async {
      ledger.record(_r(DateTime(2026, 12, 2)));
      await ledger.settle();
      final file = File('${dir.path}/usage/2026-12.jsonl');
      await file.writeAsString('{"at":', mode: FileMode.append);
      await ledger.clear();
      ledger.record(_r(DateTime(2026, 12, 3)));
      await ledger.settle();
      await ledger.undoClear();
      final read = await ledger.monthRead(DateTime(2026, 12));
      expect(read.failed, isFalse);
      expect(read.records, hasLength(2));
    });

    test('a broken ledger only skips the publish', () async {
      final publisher = UsagePublisher(
        ledger: ledger,
        publish: (_) => throw StateError('log closed'),
        published: () => null,
      );
      ledger.record(_r(DateTime.now()));
      await ledger.settle();
      await publisher.check();
      publisher.stop();
    });
  });

  test('totals speak for their own month and the two before', () {
    final usage = DeviceUsage.build({}, now: DateTime(2026, 12, 12, 10));
    expect(usage.covers('2026-12'), isTrue);
    expect(usage.covers('2026-10'), isTrue);
    expect(usage.covers('2026-09'), isFalse);
    expect(usage.covers('2027-01'), isFalse);
    // Read from what was sent, not the reader's clock: a month trimmed
    // for size is not covered.
    final trimmed = DeviceUsage.fromJson({
      ...usage.toJson(),
      'months': [for (final m in usage.months.take(2)) m.toJson()],
    })!;
    expect(trimmed.covers('2026-11'), isTrue);
    expect(trimmed.covers('2026-10'), isFalse);
  });

  group('the page', () {
    late Directory dir;
    late UsageLedger ledger;
    setUp(() async {
      dir = await Directory.systemTemp.createTemp('device_usage_page');
      ledger = UsageLedger();
      await ledger.open(dir);
    });
    tearDown(() => dir.delete(recursive: true));

    Future<void> show(
      WidgetTester tester,
      UsageShare share,
      DateTime now,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          home: UsagePage(
            ledger: ledger,
            language: 'zh',
            share: share,
            now: () => now,
          ),
        ),
      );
      for (var i = 0; i < 30; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump();
      }
    }

    DeviceUsage peer(DateTime updated, String month) => DeviceUsage(
      updatedAt: updated,
      priceDate: usagePriceDate,
      months: [
        DeviceUsageMonth(
          month: month,
          total: const DeviceUsageLine(id: 'total', cny: 3, usd: 1.5, calls: 9),
          vendors: const [
            DeviceUsageLine(id: 'deepseek', cny: 3, calls: 5),
            DeviceUsageLine(id: 'openrouter', usd: 1.5, calls: 4),
          ],
          features: const [
            DeviceUsageLine(id: 'background', cny: 3, usd: 1.5, calls: 9),
          ],
        ),
      ],
    );

    testWidgets('without another device the page is this one alone', (
      tester,
    ) async {
      await show(tester, UsageShare.detached(), DateTime.now());
      expect(find.byKey(const ValueKey('usage.scope')), findsNothing);
    });

    testWidgets(
      'all devices add up, a stale one is flagged, an old one listed',
      (tester) async {
        final now = DateTime.now();
        final month = DeviceUsageMonth.key(DateTime(now.year, now.month));
        await tester.runAsync(() async {
          // This device: ¥2 on DeepSeek (or ¥1 off peak; either way listed).
          ledger.record(_r(DateTime(now.year, now.month, 1, 10)));
          await ledger.settle();
        });
        final share = UsageShare.detached()
          ..adopt(
            self: 'me',
            names: {'me': 'iPhone', 'mac': 'MacBook', 'old': 'Mac mini'},
            usage: {'mac': peer(now.subtract(const Duration(days: 2)), month)},
          );
        await show(tester, share, now);
        expect(find.byKey(const ValueKey('usage.scope')), findsOneWidget);
        expect(find.byKey(const ValueKey('usage.shared')), findsOneWidget);
        final mine = DeviceUsageMonth.of(DateTime(now.year, now.month), [
          _r(DateTime(now.year, now.month, 1, 10)),
        ]).total.cny;
        final total = tester.widget<Text>(
          find.byKey(const ValueKey('usage.total')),
        );
        expect(total.data, '${usageMoney(mine + 3)} + \$1.50');
        expect(find.byKey(const ValueKey('usage.stale')), findsOneWidget);
        expect(find.text('未开启用量记录'), findsOneWidget);
        expect(
          find.byKey(const ValueKey('usage.shared.deepseek')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('usage.shared.openrouter')),
          findsOneWidget,
        );

        // The MacBook alone: read only.
        await tester.tap(find.text('MacBook').first);
        await tester.pump();
        expect(
          tester.widget<Text>(find.byKey(const ValueKey('usage.total'))).data,
          '¥3.00 + \$1.50',
        );
        expect(find.textContaining('只读'), findsOneWidget);
      },
    );

    testWidgets('a month a device never synced is not ¥0 and adds nothing', (
      tester,
    ) async {
      final now = DateTime.now();
      // Last synced two months back: this month is unknown for it.
      final then = DateTime(now.year, now.month - 2, 15);
      final share = UsageShare.detached()
        ..adopt(
          self: 'me',
          names: {'me': 'iPhone', 'mac': 'MacBook'},
          usage: {
            'mac': peer(
              then,
              DeviceUsageMonth.key(DateTime(then.year, then.month)),
            ),
          },
        );
      await show(tester, share, now);
      expect(
        tester.widget<Text>(find.byKey(const ValueKey('usage.total'))).data,
        usageMoney(0),
      );
      expect(find.byKey(const ValueKey('usage.stale')), findsNothing);
      expect(find.text('该月未同步'), findsOneWidget);
      expect(find.text('本月还没有调用'), findsOneWidget);

      await tester.tap(find.text('MacBook').first);
      await tester.pump();
      expect(
        tester.widget<Text>(find.byKey(const ValueKey('usage.total'))).data,
        '该月未同步',
      );
      expect(find.text('本月还没有调用'), findsNothing);
    });
  });
}
