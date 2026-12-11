import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/ui/usage_page.dart';
import 'package:nova_mobile/usage/usage_ledger.dart';
import 'package:nova_mobile/usage/usage_record.dart';
import 'package:nova_mobile/usage/usage_summary.dart';

UsageRecord _r(
  String provider,
  String host,
  UsageService service,
  String model, {
  UsageFeature feature = UsageFeature.chat,
  int? input,
  int? output,
  int? audioMs,
  int? characters,
  double? cost,
  UsageBilling billing = UsageBilling.metered,
}) {
  final now = DateTime.now();
  return UsageRecord(
    at: DateTime(now.year, now.month, 1, 10),
    provider: provider,
    host: host,
    service: service,
    model: model,
    feature: feature,
    outcome: UsageOutcome.success,
    source: UsageSource.reported,
    billing: billing,
    inputTokens: input,
    outputTokens: output,
    audioMs: audioMs,
    characters: characters,
    reportedCostUsd: cost,
  );
}

void main() {
  late Directory dir;
  late UsageLedger ledger;
  setUp(() async {
    dir = await Directory.systemTemp.createTemp('usage_page');
    ledger = UsageLedger();
    await ledger.open(dir);
  });
  tearDown(() => dir.delete(recursive: true));

  Future<void> show(WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: UsagePage(ledger: ledger, language: 'zh'),
      ),
    );
    // The page reads files: let real I/O finish between frames.
    for (var i = 0; i < 30; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
    }
  }

  testWidgets('an empty month says so', (tester) async {
    await show(tester);
    expect(find.text('本月还没有调用'), findsOneWidget);
    expect(find.text('¥0.00'), findsOneWidget);
  });

  testWidgets('vendors, features and unpriced services', (tester) async {
    await tester.runAsync(() async {
      ledger
        ..record(
          _r(
            'volcengine',
            'openspeech.bytedance.com',
            UsageService.tts,
            'seed-tts-2.0',
            feature: UsageFeature.call,
            characters: 10000,
          ),
        )
        ..record(
          _r(
            'volcengine',
            'openspeech.bytedance.com',
            UsageService.asr,
            'volc.seedasr.sauc.duration',
            feature: UsageFeature.call,
            audioMs: 3600000,
          ),
        )
        ..record(
          _r(
            'openrouter',
            'openrouter.ai',
            UsageService.llm,
            'openai/gpt-4.1-mini',
            input: 10,
            output: 10,
            cost: .5,
          ),
        )
        ..record(
          _r(
            'moonshot-cn',
            'api.moonshot.cn',
            UsageService.llm,
            'moonshot-v1-8k',
            input: 300000,
            output: 21000,
          ),
        );
      await ledger.settle();
    });
    await show(tester);

    expect(find.byKey(const ValueKey('usage.total')), findsOneWidget);
    expect(find.text(r'¥4.00 + $0.50'), findsOneWidget);
    expect(find.text('火山引擎'), findsOneWidget);
    expect(find.text('100%'), findsOneWidget);
    expect(find.text('Kimi'), findsOneWidget);
    expect(find.text('未定价'), findsOneWidget);
    expect(find.text('32.1 万词元'), findsOneWidget);

    await tester.tap(find.text('按功能'));
    await tester.pumpAndSettle();
    expect(find.text('通话'), findsOneWidget);
    expect(find.text('对话'), findsOneWidget);
  });

  testWidgets('only unpriced services show no money at all', (tester) async {
    await tester.runAsync(() async {
      ledger.record(
        _r(
          'self_hosted',
          'asr.example',
          UsageService.asr,
          '',
          audioMs: 60000,
          billing: UsageBilling.selfHosted,
        ),
      );
      await ledger.settle();
    });
    await show(tester);
    expect(find.text('¥0.00'), findsNothing);
    expect(find.text('不计费'), findsWidgets);
  });

  test('the settings detail follows the month', () async {
    expect(await usageSettingsDetail('zh', ledger: ledger), isNull);
    ledger.record(
      _r(
        'volcengine',
        'openspeech.bytedance.com',
        UsageService.tts,
        'seed-tts-2.0',
        characters: 10000,
      ),
    );
    expect(await usageSettingsDetail('zh', ledger: ledger), '本月 ¥3.00');
  });

  test('recognition time counts recognition only, not speech made', () {
    final t = UsageTotals()
      ..add(
        _r(
          'volcengine',
          'openspeech.bytedance.com',
          UsageService.asr,
          'volc.seedasr.sauc.duration',
          audioMs: 60000,
        ),
      )
      ..add(
        _r(
          'volcengine',
          'openspeech.bytedance.com',
          UsageService.tts,
          'seed-tts-2.0',
          audioMs: 600000,
          characters: 10,
        ),
      );
    expect(t.audioMs, 60000);
    expect(usageMeters(t, 'zh'), contains('1 分钟'));
  });

  test('nothing spent in dollars reads as dollars', () {
    final t = UsageTotals()
      ..add(
        _r(
          'openrouter',
          'openrouter.ai',
          UsageService.llm,
          'free/model',
          input: 1,
          output: 1,
          cost: 0,
        ),
      );
    expect(usageAmount(t), r'$0.00');
    expect(usageAmount(UsageTotals()), '¥0.00');
  });

  testWidgets('a month of only dollar vendors still shares them out', (
    tester,
  ) async {
    await tester.runAsync(() async {
      ledger
        ..record(
          _r(
            'openai',
            'api.openai.com',
            UsageService.llm,
            'gpt-4.1',
            input: 1000000,
            output: 0,
          ),
        )
        ..record(
          _r(
            'siliconflow',
            'api.siliconflow.cn',
            UsageService.llm,
            'Qwen/Qwen3-235B-A22B-Instruct-2507',
            input: 1000000,
            output: 0,
          ),
        );
      await ledger.settle();
    });
    await show(tester);
    // $2.00 and $0.09: each its share, and the bar in two.
    expect(find.text('96%'), findsOneWidget);
    expect(find.text('4%'), findsOneWidget);
    expect(
      find.byWidgetPredicate((w) => w is Expanded && w.child is ColoredBox),
      findsNWidgets(2),
    );
  });

  testWidgets('vendor records follow the vendor they are handed', (
    tester,
  ) async {
    await tester.runAsync(() async {
      ledger
        ..record(
          _r(
            'openai',
            'api.openai.com',
            UsageService.llm,
            'gpt-4.1',
            input: 1,
            output: 1,
          ),
        )
        ..record(
          _r(
            'deepseek',
            'api.deepseek.com',
            UsageService.llm,
            'deepseek-flash',
            input: 1,
            output: 1,
          ),
        );
      await ledger.settle();
    });
    final now = DateTime.now();
    Future<void> at(String vendor) async {
      await tester.pumpWidget(
        MaterialApp(
          home: UsageMonthRecords(
            ledger: ledger,
            month: DateTime(now.year, now.month),
            vendor: vendor,
            language: 'zh',
            builder: (_, records) =>
                Text(records.map((r) => r.model).join(',')),
          ),
        ),
      );
      for (var i = 0; i < 10; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump();
      }
    }

    await at('openai');
    expect(find.text('gpt-4.1'), findsOneWidget);
    await at('deepseek');
    expect(find.text('deepseek-flash'), findsOneWidget);
    await at('groq');
    expect(find.text('这个月没有这家厂商的调用。'), findsOneWidget);
  });
}
