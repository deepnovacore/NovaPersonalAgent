import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/experience/get_started.dart';
import 'package:nova_mobile/persona/persona.dart';
import 'package:nova_mobile/space/space_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'space_client_test.dart' show MemorySpacePersistence;

class _Calls {
  PersonaPreset? preset;
  String? name;
  var connect = 0, code = 0, apiKey = 0, local = 0, finish = 0;
}

Future<_Calls> _pump(WidgetTester tester, {String language = 'zh'}) async {
  SharedPreferences.setMockInitialValues({});
  tester.view.physicalSize = const Size(800, 1800);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final calls = _Calls();
  await tester.pumpWidget(
    MaterialApp(
      home: GetStartedFlow(
        catalog: SpaceCatalog(persistence: MemorySpacePersistence()),
        language: language,
        onCreate: (preset, name) async {
          calls.preset = preset;
          calls.name = name;
        },
        onConnectComputer: () => calls.connect++,
        onExperienceCode: (_) async {
          calls.code++;
          return false;
        },
        onApiKey: () => calls.apiKey++,
        onLocalModel: () => calls.local++,
        onFinish: () => calls.finish++,
      ),
    ),
  );
  await tester.pump();
  return calls;
}

void main() {
  testWidgets('pick a preset, name the Space, create, then the model cards', (
    tester,
  ) async {
    final calls = await _pump(tester);
    expect(find.text('选一个助手'), findsOneWidget);
    expect(find.text('就选诺诺'), findsOneWidget);
    // No per-assistant tag lines.
    expect(find.text('话少，说重点'), findsNothing);
    await tester.tap(find.byKey(const ValueKey('getstarted.preset.mallow')));
    await tester.pump();
    expect(find.text('就选棉棉'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('getstarted.choose')));
    await tester.pumpAndSettle();
    expect(find.text('起个名字'), findsOneWidget);
    expect(find.text('我的 Space'), findsOneWidget);
    await tester.enterText(find.byKey(const ValueKey('space.name')), '家里');
    await tester.tap(find.widgetWithText(FilledButton, '创建'));
    await tester.pumpAndSettle();
    expect(calls.preset?.id, 'mallow');
    expect(calls.name, '家里');
    expect(find.text('接一个模型'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('getstarted.code')));
    await tester.pumpAndSettle();
    expect(calls.code, 1);
    await tester.tap(find.byKey(const ValueKey('getstarted.apikey')));
    await tester.tap(find.byKey(const ValueKey('getstarted.local')));
    expect(calls.apiKey, 1);
    expect(calls.local, 1);
    await tester.tap(find.text('先跳过'));
    expect(calls.finish, 1);
  });

  testWidgets('connect a computer leaves the flow to the pairing page', (
    tester,
  ) async {
    final calls = await _pump(tester, language: 'en');
    expect(find.text('Pick an assistant'), findsOneWidget);
    await tester.tap(find.text('Connect a computer'));
    expect(calls.connect, 1);
  });
}
