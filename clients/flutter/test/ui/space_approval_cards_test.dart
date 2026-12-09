import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/sync/space_approvals.dart';
import 'package:nova_mobile/sync/work_log.dart';
import 'package:nova_mobile/ui/app_layer.dart';
import 'package:nova_mobile/ui/space_approval_cards.dart';

// 15 §P5, board A ②: the phone's cross-device approval cards.

Future<(WorkModel, SpaceApprovals)> _phone(
  List<Map<String, Object?>> requests,
) async {
  final model = WorkModel('phone');
  var n = 0;
  // The task the requests belong to, running on the Mac: a card of a task
  // that ended would close.
  await model.apply([
    (
      op: {
        'type': 'task.create',
        'task': 't1',
        'executor': 'mac',
        'spec': {'goal': 'g'},
        'expires': '2099-01-01T00:00:00.000Z',
        'n': 1,
      },
      from: 'phone',
      own: true,
    ),
    (op: {'type': 'task.claim', 'task': 't1', 'n': 1}, from: 'mac', own: false),
  ]);
  await model.apply([
    for (final r in requests)
      (
        op: {
          'type': 'approval.request',
          'task': 't1',
          'critical': false,
          'ask': {
            'summary': '运行命令',
            'title': '升级 nova-site 依赖',
            'detail': 'npm install -D vitest@3',
          },
          ...r,
          'n': ++n,
          'at': DateTime.now().toUtc().toIso8601String(),
        },
        from: (r['from'] as String?) ?? 'mac',
        own: false,
      ),
  ]);
  final approvals = SpaceApprovals()..bind(model);
  return (model, approvals);
}

Future<void> _pump(WidgetTester tester, SpaceApprovals approvals) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: SpaceApprovalCards(
          approvals: approvals,
          names: () => {'mac': 'MacBook Pro', 'pad': 'iPad'},
        ),
      ),
    ),
  );
  await tester.pump();
}

void main() {
  testWidgets('an ordinary card: who asks, what, and the three answers', (
    tester,
  ) async {
    final (model, approvals) = await _phone([
      {'approval': 'a1'},
    ]);
    await _pump(tester, approvals);
    expect(find.text('MacBook Pro 想运行命令'), findsOneWidget);
    expect(find.text('升级 nova-site 依赖'), findsOneWidget);
    expect(find.text('npm install -D vitest@3'), findsOneWidget);
    expect(find.text('允许'), findsOneWidget);
    expect(find.text('不允许'), findsOneWidget);
    await tester.tap(find.text('这个任务里都允许'));
    await tester.pump();
    final [answer] = await model.changes();
    expect(answer, {
      'type': 'approval.answer',
      'approval': 'a1',
      'decision': 'approve',
      'forTask': true,
    });
    expect(find.text('正在送达…'), findsOneWidget);

    // Answered elsewhere first: the card leaves, a toast says so and goes.
    await model.apply([
      (
        op: {
          'type': 'approval.answer',
          'approval': 'a1',
          'decision': 'approve',
          'n': 1,
          'at': 'x',
        },
        from: 'pad',
        own: false,
      ),
    ]);
    await tester.pump();
    expect(find.text('MacBook Pro 想运行命令'), findsNothing);
    expect(find.byKey(const ValueKey('approval.scrim')), findsNothing);
    expect(find.text('已在iPad上允许 · 运行命令'), findsOneWidget);
    await tester.pump(const Duration(seconds: 3));
    expect(find.byKey(const ValueKey('approval.toast')), findsNothing);
  });

  testWidgets(
    'a critical card asks every time, in red, with one tap and no Face ID',
    (tester) async {
      final (model, approvals) = await _phone([
        {
          'approval': 'c1',
          'critical': true,
          'ask': {'summary': '运行命令', 'detail': 'rm -rf build'},
        },
      ]);
      await _pump(tester, approvals);
      expect(find.text('这个任务里都允许'), findsNothing);
      expect(find.text('会删除文件或改动系统，每次都会问你'), findsOneWidget);
      await tester.tap(find.text('允许'));
      await tester.pump();
      final [answer] = await model.changes();
      expect(answer['decision'], 'approve');
      expect(answer.containsKey('forTask'), isFalse);
      approvals.dispose();
    },
  );

  testWidgets('this phone\'s own critical request blocks nothing', (
    tester,
  ) async {
    final (_, approvals) = await _phone([
      {
        'approval': 'c1',
        'critical': true,
        'from': 'phone',
        'ask': {'summary': '读取照片'},
      },
    ]);
    await _pump(tester, approvals);
    // No scrim and no buttons: a quiet line while another device answers.
    expect(find.byKey(const ValueKey('approval.scrim')), findsNothing);
    expect(find.text('等另一台设备确认 · 读取照片'), findsOneWidget);
    expect(find.byType(FilledButton), findsNothing);
    approvals.dispose();
  });

  testWidgets(
    'in the app layer: over a scrim, one at a time, above routes pushed later',
    (tester) async {
      final (_, approvals) = await _phone([
        {'approval': 'a1'},
        {'approval': 'a2'},
      ]);
      final layer = NovaAppLayer.instance;
      Widget build(BuildContext context) => SpaceApprovalCards(
        approvals: approvals,
        names: () => {'mac': 'MacBook Pro'},
      );
      layer.show(build);
      final navigator = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: navigator,
          builder: (context, child) => NovaAppLayerHost(child: child),
          home: const Scaffold(body: Text('home')),
        ),
      );
      await tester.pump();
      expect(find.byKey(const ValueKey('approval.scrim')), findsOneWidget);
      expect(find.text('MacBook Pro 想运行命令'), findsOneWidget);
      expect(find.text('还有 1 条'), findsOneWidget);
      navigator.currentState!.push(
        MaterialPageRoute<void>(
          builder: (_) => const Scaffold(body: Text('pushed')),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('pushed'), findsOneWidget);
      // The card is still drawn above the pushed page and still answers.
      await tester.tap(find.text('允许'));
      await tester.pump();
      expect(find.text('正在送达…'), findsOneWidget);
      layer.hide(build);
      approvals.dispose();
    },
  );
}
