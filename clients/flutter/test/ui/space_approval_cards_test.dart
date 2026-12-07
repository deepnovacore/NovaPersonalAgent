import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:nova_mobile/sync/local_auth.dart';
import 'package:nova_mobile/sync/space_approvals.dart';
import 'package:nova_mobile/sync/work_log.dart';
import 'package:nova_mobile/ui/space_approval_cards.dart';

// 15 §P5, board A ②: the phone's cross-device approval cards.

class _Auth extends LocalAuth {
  _Auth(this._kind, {this.pass = true});
  final String _kind;
  final bool pass;
  final reasons = <String>[];
  @override
  Future<String> kind() async => _kind;
  @override
  Future<bool> authenticate(String reason) async {
    reasons.add(reason);
    return pass;
  }
}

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

Future<void> _pump(
  WidgetTester tester,
  SpaceApprovals approvals,
  LocalAuth auth,
) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: SpaceApprovalCards(
          approvals: approvals,
          names: () => {'mac': 'MacBook Pro', 'pad': 'iPad'},
          auth: auth,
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
    await _pump(tester, approvals, _Auth('face'));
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

    // Answered elsewhere first: one line, dismissable.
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
    expect(find.text('已在iPad上允许 · 运行命令'), findsOneWidget);
    await tester.tap(find.byIcon(LucideIcons.x));
    await tester.pump();
    expect(find.textContaining('已在'), findsNothing);
  });

  testWidgets(
    'a critical card asks for Face ID and sends only after it passes',
    (tester) async {
      final (model, approvals) = await _phone([
        {
          'approval': 'c1',
          'critical': true,
          'ask': {'summary': '删除 12 个文件'},
        },
      ]);
      final auth = _Auth('face');
      await _pump(tester, approvals, auth);
      expect(find.text('这个任务里都允许'), findsNothing);
      await tester.tap(find.text('用面容 ID 允许'));
      await tester.pump();
      expect(auth.reasons, ['允许：删除 12 个文件']);
      expect((await model.changes()).single['decision'], 'approve');
      approvals.dispose();
    },
  );

  testWidgets(
    'failed verification sends nothing; no local auth points elsewhere',
    (tester) async {
      final (model, approvals) = await _phone([
        {
          'approval': 'c1',
          'critical': true,
          'ask': {'summary': '删除 12 个文件'},
        },
      ]);
      await _pump(tester, approvals, _Auth('face', pass: false));
      await tester.tap(find.text('用面容 ID 允许'));
      await tester.pump();
      expect(await model.changes(), isEmpty);
      expect(find.text('没有通过验证，未允许'), findsOneWidget);

      final (_, other) = await _phone([
        {
          'approval': 'c2',
          'critical': true,
          'ask': {'summary': '强制推送'},
        },
      ]);
      await _pump(tester, other, _Auth('none'));
      expect(find.text('请在另一台设备上确认'), findsOneWidget);
      expect(find.text('不允许'), findsOneWidget);
      expect(find.textContaining('允许并'), findsNothing);
      approvals.dispose();
      other.dispose();
    },
  );

  testWidgets('this phone\'s own critical request has no buttons', (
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
    await _pump(tester, approvals, _Auth('face'));
    expect(find.text('这台手机 想读取照片'), findsOneWidget);
    expect(find.text('请在另一台设备上确认'), findsOneWidget);
    expect(find.byType(FilledButton), findsNothing);
    expect(find.byType(TextButton), findsNothing);
    approvals.dispose();
  });
}
