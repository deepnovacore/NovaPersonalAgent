import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/agent_core/agent_core_host.dart';
import 'package:nova_mobile/agent_core/model_settings.dart';
import 'package:nova_mobile/conversation/local_conversation_store.dart';
import 'package:nova_mobile/services/preferences.dart';
import 'package:nova_mobile/ui/app.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'agent_core_test.dart' show MemoryPersistence;
import 'support/fake_audio.dart';

/// Launches the standalone shell and records every permission-shaped native
/// call it makes.
Future<List<String>> _launch(
  WidgetTester tester,
  TargetPlatform platform,
) async {
  debugDefaultTargetPlatformOverride = platform;
  addTearDown(() => debugDefaultTargetPlatformOverride = null);
  SharedPreferences.setMockInitialValues({'language': 'en'});
  FlutterSecureStorage.setMockInitialValues({});
  final calls = <String>[];
  const notificationChannel = MethodChannel('nova/schedule/v1');
  tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
    notificationChannel,
    (call) async {
      if (call.method == 'requestNotifications') calls.add(call.method);
      return null;
    },
  );
  addTearDown(
    () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      notificationChannel,
      null,
    ),
  );
  const channel = MethodChannel('nova/local_agent/v1');
  tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
    call,
  ) async {
    calls.add(call.method);
    return jsonEncode({});
  });
  addTearDown(
    () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      channel,
      null,
    ),
  );
  final store = ConversationStore(MemoryPersistence());
  await store.open();
  final host = AgentCoreHost(store: store, settings: ModelSettings());
  addTearDown(host.dispose);
  await tester.pumpWidget(
    NovaApp(
      agentCore: host,
      audio: FakeAudio(),
      requestMicrophone: () async => false,
      preferences: Preferences(await SharedPreferences.getInstance()),
    ),
  );
  for (var i = 0; i < 5; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
  return calls;
}

void main() {
  for (final platform in [TargetPlatform.iOS, TargetPlatform.android]) {
    testWidgets('a fresh ${platform.name} install asks for nothing at launch', (
      tester,
    ) async {
      final calls = await _launch(tester, platform);
      expect(find.text('Continue'), findsNothing);
      for (final method in [
        'requestNotifications',
        'preparePermissions',
        'requestPermission',
      ]) {
        expect(calls, isNot(contains(method)), reason: method);
      }
      await tester.pumpWidget(const SizedBox());
      debugDefaultTargetPlatformOverride = null;
    });
  }
}
