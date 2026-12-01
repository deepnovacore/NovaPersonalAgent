import 'package:nova_mobile/agent_core/model_settings.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/agent/local_agent.dart';
import 'package:nova_mobile/ui/local_tasks.dart';

class TestAgent implements LocalAgent {
  String phase = 'verifying';
  int verifications = 0, runs = 0;
  Map<String, dynamic>? lastRun, savedModel;
  String platform = 'android';
  String target = 'com.nova.nova_mobile';
  String? reason;
  @override
  Future<dynamic> call(
    String method, [
    Map<String, dynamic> input = const {},
  ]) async {
    switch (method) {
      case 'saveModelSettings':
        savedModel = Map<String, dynamic>.from(input);
        return {};
      case 'capabilities':
        return {
          'platform': platform,
          'host_package': 'com.nova.nova_mobile',
          'accessibility': true,
          'model_runtime': true,
          'model_configured': true,
        };
      case 'tasks':
        return [
          {
            'id': 'one',
            'goal': 'Toggle fixture',
            'acceptance': 'Count is 1',
            'phase': phase,
            'target_package': target,
            if (phase == 'waiting_approval')
              'proposal': {
                'id': 'p',
                'summary': 'Return to workspace',
                'action': {'type': 'back'},
              },
            'summary': 'Count shows 1',
            'reason': reason,
            'evidence': 'The counter reads 1',
            'actions': [],
          },
        ];
      case 'modelSettings':
        return {
          'configured': true,
          'endpoint': 'https://openrouter.ai/api/v1/chat/completions',
          'model': 'vision',
        };
      case 'apps':
        return [
          {'package': 'com.example.fixture', 'label': 'Fixture App'},
        ];
      case 'run':
        runs++;
        lastRun = Map<String, dynamic>.from(input);
        return {'id': input['id'], 'phase': 'running'};
      case 'verify':
        verifications++;
        phase = 'completed';
        return {'id': 'one', 'phase': phase};
    }
    return null;
  }
}

/// Every piece of text on screen that contains Chinese.
List<String> chineseOnScreen(WidgetTester tester) => [
  for (final text in tester.widgetList<RichText>(find.byType(RichText)))
    if (RegExp(r'[\u3400-\u9fff]').hasMatch(text.text.toPlainText()))
      text.text.toPlainText(),
];

void main() {
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));
  testWidgets('English tasks page and request dialog show no Chinese', (
    tester,
  ) async {
    final agent = TestAgent()
      ..platform = 'ios'
      ..phase = 'waiting_approval'
      ..target = 'nova';
    await tester.pumpWidget(
      MaterialApp(
        home: LocalTasksPage(agent: agent, language: 'en'),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Approve this step'), findsOneWidget);
    expect(chineseOnScreen(tester), isEmpty);
    await tester.tap(find.text('New task'));
    await tester.pumpAndSettle();
    expect(find.text('Run on this phone'), findsOneWidget);
    expect(chineseOnScreen(tester), isEmpty);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets('self GUI approval does not change the observed task card', (
    tester,
  ) async {
    final agent = TestAgent()..phase = 'running';
    await tester.pumpWidget(MaterialApp(home: LocalTasksPage(agent: agent)));
    await tester.pumpAndSettle();
    final before = tester.getRect(find.text('停止任务'));
    agent.phase = 'waiting_approval';
    await tester.pump(const Duration(seconds: 2));
    await tester.pumpAndSettle();
    expect(find.text('执行中'), findsOneWidget);
    expect(find.textContaining('拟执行：'), findsNothing);
    expect(tester.getRect(find.text('停止任务')), before);
    agent.phase = 'verifying';
    await tester.pump(const Duration(seconds: 2));
    await tester.pumpAndSettle();
    expect(find.text('对，已完成'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets('iOS still exposes native approval controls', (tester) async {
    final agent = TestAgent()
      ..platform = 'ios'
      ..phase = 'waiting_approval'
      ..target = 'nova';
    await tester.pumpWidget(MaterialApp(home: LocalTasksPage(agent: agent)));
    await tester.pumpAndSettle();
    expect(find.text('批准此操作'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets('dismissing focused model settings keeps tasks usable', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(800, 2600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(home: LocalTasksPage(agent: TestAgent())),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('模型设置'));
    await tester.pumpAndSettle();
    // With no key saved the page offers only the key row; leaving is plain.
    expect(find.byKey(const ValueKey('model.credentials')), findsOneWidget);
    await tester.tap(find.byType(BackButton));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(tester.takeException(), isNull);
    await tester.pumpAndSettle();
    expect(find.text('执行记录'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets('task model form shares its configuration with chat', (
    tester,
  ) async {
    final agent = TestAgent();
    await ModelSettings(native: agent).credentials.save(
      endpoint: 'https://api.deepseek.com',
      key: 'test-only-key',
    );
    tester.view.physicalSize = const Size(800, 2600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(MaterialApp(home: LocalTasksPage(agent: agent)));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('模型设置'));
    await tester.pumpAndSettle();
    expect(find.text('接口地址'), findsNothing);
    expect(find.byKey(const ValueKey('provider.key')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('model.provider')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('DeepSeek').last);
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('model.name')),
      'test-model',
    );
    await tester.tap(find.byKey(const ValueKey('model.save')));
    await tester.pumpAndSettle();
    final shared = await ModelSettings(native: agent).read();
    expect(shared!.endpoint, 'https://api.deepseek.com');
    expect(shared.model, 'test-model');
    expect(shared.key, 'test-only-key');
    expect(agent.savedModel!['endpoint'], shared.endpoint);
    expect(agent.savedModel!['protocol'], shared.protocol.name);
    expect(agent.savedModel!['model'], shared.model);
    expect(agent.savedModel!['key'], shared.key);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('cancelled local task request does not dispatch run', (
    tester,
  ) async {
    final agent = TestAgent();
    await tester.pumpWidget(MaterialApp(home: LocalTasksPage(agent: agent)));
    await tester.pumpAndSettle();
    await tester.tap(find.text('委托任务'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(agent.runs, 0);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('confirmed local task request dispatches one native run', (
    tester,
  ) async {
    final agent = TestAgent();
    await tester.pumpWidget(MaterialApp(home: LocalTasksPage(agent: agent)));
    await tester.pumpAndSettle();
    await tester.tap(find.text('委托任务'));
    await tester.pumpAndSettle();
    expect(find.textContaining('每一步操作由你确认'), findsNothing);
    expect(find.textContaining('自动执行后续操作'), findsOneWidget);
    await tester.tap(find.byType(DropdownButtonFormField<String>));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Fixture App').last);
    await tester.pumpAndSettle();
    final fields = find.byType(TextField);
    await tester.enterText(fields.at(0), 'Open the fixture');
    await tester.enterText(fields.at(1), 'Fixture is open');
    await tester.tap(find.byType(Checkbox));
    await tester.pumpAndSettle();
    await tester.tap(find.text('开始任务'));
    await tester.pumpAndSettle();
    expect(agent.runs, 1);
    expect(agent.lastRun!['id'], isNotEmpty);
    expect(agent.lastRun!['goal'], 'Open the fixture');
    expect(agent.lastRun!.containsKey('todo_ref'), isFalse);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
    'model completion remains unverified until explicit user confirmation',
    (tester) async {
      final agent = TestAgent();
      await tester.pumpWidget(MaterialApp(home: LocalTasksPage(agent: agent)));
      await tester.pumpAndSettle();
      expect(find.text('等你确认'), findsOneWidget);
      expect(find.text('等你确认：Count shows 1'), findsOneWidget);
      expect(find.text('依据：The counter reads 1'), findsOneWidget);
      expect(agent.verifications, 0);
      await tester.tap(find.text('对，已完成'));
      await tester.pumpAndSettle();
      expect(agent.verifications, 1);
      expect(find.text('已完成'), findsOneWidget);
      expect(find.text('对，已完成'), findsNothing);
      await tester.pumpWidget(const SizedBox());
    },
  );
  testWidgets('interrupted task explains the reason without raw codes', (
    tester,
  ) async {
    final agent = TestAgent()
      ..phase = 'interrupted'
      ..reason = 'accessibility_unavailable';
    await tester.pumpWidget(MaterialApp(home: LocalTasksPage(agent: agent)));
    await tester.pumpAndSettle();
    expect(find.text('系统的无障碍服务断开了'), findsOneWidget);
    expect(find.textContaining('已暂停：已暂停'), findsNothing);
    expect(find.textContaining('accessibility_unavailable'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });
}
