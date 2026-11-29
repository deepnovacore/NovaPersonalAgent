import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:nova_mobile/main.dart' as app;

void main() {
  testWidgets(
    'fresh install starts Get started before any conversation runtime',
    (tester) async {
      FlutterSecureStorage.setMockInitialValues({});
      SharedPreferences.setMockInitialValues({'language': 'en'});
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('nova/space_scope'),
        (_) async => null,
      );
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('nova/space_push/events'),
        (_) async => null,
      );
      tester.view.physicalSize = const Size(800, 1800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      app.main();
      await tester.pumpAndSettle();
      expect(find.text('Pick an assistant'), findsOneWidget);
      expect(find.text('Go with Nova'), findsOneWidget);
      expect(find.byTooltip('Settings'), findsNothing);
    },
  );
}
