import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/dev/dev_proactive.dart';
import 'package:nova_mobile/sync/device_calls.dart';
import 'package:nova_mobile/ui/dev_test_cases.dart';

String zh(String zh, String en) => zh;

/// An owner that answers each call from [replies] in turn and records it.
DevProactiveOwner owner(List<Object? Function()> replies, List<Object?> calls) {
  var next = 0;
  return DevProactiveOwner(
    name: 'MacBook',
    call: (method, params, {required timeout}) async {
      expect(method, 'dev.proactive');
      calls.add(params);
      return replies[next++]();
    },
  );
}

void main() {
  test(
    'a run is started, asked again through lost answers, and reported',
    () async {
      final calls = <Object?>[];
      final status = await runDevProactive(
        owner([
          () => {'run': 'r1'},
          () => {'state': 'running', 'sent': 0},
          () => throw const DeviceCallError('timeout'),
          () => {'state': 'done', 'sent': 2, 'items': 3},
        ], calls),
        'digest:afternoon',
        poll: Duration.zero,
      );
      expect(calls, [
        {'action': 'digest:afternoon'},
        {'run': 'r1'},
        {'run': 'r1'},
        {'run': 'r1'},
      ]);
      expect(status['sent'], 2);
    },
  );

  test('a run that cannot start says why; a slow one times out', () async {
    expect(
      runDevProactive(
        owner([() => throw const DeviceCallError('unknown_method')], []),
        'message',
      ),
      throwsA(
        isA<DeviceCallError>().having((e) => e.code, 'code', 'unknown_method'),
      ),
    );
    final status = await runDevProactive(
      owner([
        () => {'run': 'r1'},
        for (var i = 0; i < 1000; i++) () => {'state': 'running'},
      ], []),
      'message',
      poll: const Duration(milliseconds: 1),
      limit: const Duration(milliseconds: 20),
    );
    expect(status['state'], 'timeout');
  });

  test('outcomes are told plainly', () {
    expect(
      devProactiveOutcome({'state': 'done', 'sent': 2, 'items': 3}, zh),
      '已送达 2 条（覆盖 3 项），同步到这台后出现在主对话',
    );
    expect(
      devProactiveOutcome({
        'state': 'done',
        'sent': 0,
        'note': 'nothing_waiting',
        'brief': 'failed',
      }, zh),
      '这个时段没有待说的内容；简报没写出（failed）',
    );
    expect(
      devProactiveOutcome({
        'state': 'done',
        'sent': 0,
        'note': 'nothing_found',
      }, zh),
      '这次没发现值得说的事',
    );
    expect(
      devProactiveOutcome({
        'state': 'failed',
        'note': 'discovery_disabled',
      }, zh),
      '主动发现已关闭，没有生成',
    );
  });

  testWidgets('the developer page asks the owner and tells the outcome', (
    tester,
  ) async {
    final calls = <Object?>[];
    await tester.pumpWidget(
      MaterialApp(
        home: DevTestCasesPage(
          onRun: (_) {},
          proactive: owner([
            () => {'run': 'r1'},
            () => {'state': 'done', 'sent': 1, 'items': 1, 'brief': 'success'},
          ], calls),
        ),
      ),
    );
    expect(find.text('主动消息'), findsOneWidget);
    for (final c in devProactiveCases) {
      expect(find.byKey(ValueKey('dev-proactive-${c.action}')), findsOneWidget);
    }
    await tester.tap(find.byKey(const ValueKey('dev-proactive-brief:outlook')));
    await tester.pump();
    expect(find.text('已请求 MacBook：立即生成早报（今日前瞻）'), findsOneWidget);
    expect(find.text('MacBook 正在生成…'), findsOneWidget);
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle(const Duration(seconds: 5));
    expect(calls.first, {'action': 'brief:outlook'});
    expect(find.text('立即生成早报（今日前瞻） · 已送达 1 条，同步到这台后出现在主对话'), findsOneWidget);
  });

  testWidgets('without an owner the section says why and offers nothing', (
    tester,
  ) async {
    await tester.pumpWidget(MaterialApp(home: DevTestCasesPage(onRun: (_) {})));
    expect(
      find.byKey(const ValueKey('dev-proactive-no-owner')),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('dev-proactive-message')), findsNothing);
  });

  testWidgets('a device that is no longer the owner says so', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: DevTestCasesPage(
          onRun: (_) {},
          proactive: owner([
            () => throw const DeviceCallError('not_background_owner'),
          ], []),
        ),
      ),
    );
    await tester.tap(
      find.byKey(const ValueKey('dev-proactive-digest:evening')),
    );
    await tester.pumpAndSettle(const Duration(seconds: 5));
    expect(
      find.text('MacBook 现在不负责后台工作，没有生成（主动消息只由 owner 设备生成；可在设置里把后台工作交给它）'),
      findsOneWidget,
    );
  });

  testWidgets('an owner not in development mode is named as such', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: DevTestCasesPage(
          onRun: (_) {},
          proactive: owner([
            () => throw const DeviceCallError('unknown_method'),
          ], []),
        ),
      ),
    );
    await tester.tap(find.byKey(const ValueKey('dev-proactive-message')));
    await tester.pumpAndSettle(const Duration(seconds: 5));
    expect(
      find.text(
        'MacBook 没开开发开关（需以 NEARSIDE_DEV_PROACTIVE=1 启动；App 关掉后由后台接管时不带这个开关）',
      ),
      findsOneWidget,
    );
  });
}
