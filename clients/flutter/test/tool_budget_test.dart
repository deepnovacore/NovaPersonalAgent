// The tools the main chat offers in a turn's first request, before any
// skill is loaded. Rarely used groups wait behind a skill (skills.dart), so
// this set stays small; the byte budget catches it growing back.
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/agent_core/skills.dart';
import 'package:nova_mobile/agent_core/system_prompt.dart';
import 'package:nova_mobile/agent_core/tool_registry.dart';

/// The main chat as `app.dart` builds it, without the workspace (a skill
/// anyway) and the standalone memory store. [android] swaps the iPhone's
/// photos and scoped chat task for phone calls and app control.
ToolRegistry _mainChat({required bool android}) => ToolRegistry(
  snapshot: () => {},
  mutate: (input, {required operationId}) async => {},
  hasConflict: () => false,
  fetch: (_) async => {},
  guardedFetch: (_, {allowHop}) async => {},
  search: (query, count) async => {},
  readProfile: (args, model) async => {},
  readPhotos: android ? null : (args) async => {},
  readWeather: () async => {},
  queryNative: (input) async => {},
  writeNative: (input) async => {},
  runChatTask: android ? null : (input, id) async => {},
  cancelChatTask: android ? null : ({owner}) async {},
  requestDeviceTask: android ? (input, id) async => {} : null,
  listDeviceApps: android ? () async => {} : null,
  placeCall: android ? (input) async => {} : null,
  findNumber: android ? (input, id) async => {} : null,
  schedules: (tool, args) async => {},
  setUserName: (name) async => {},
  browser: (tool, args, _, _) async => {},
  automaticExecution: true,
  skills: SkillCatalog(),
);

List<Map<String, dynamic>> _firstRequest(ToolRegistry registry) {
  final locked = registry.lockedTools(const {});
  return [
    for (final t in registry.definitions)
      if (!locked.contains(t.wireName)) t.wire,
  ];
}

List<String> _names(List<Map<String, dynamic>> wire) => [
  for (final t in wire) t['function']['name'] as String,
];

const _everyday = [
  'profile_read',
  'weather_now',
  'schedule_list',
  'schedule_create',
  'schedule_set_enabled',
  'schedule_delete',
  'profile_set_user_name',
  'calendar_list',
  'reminders_list',
  'calendar_save',
  'life_list',
  'life_get',
  'life_create',
  'life_update',
  'web_search',
  'web_fetch',
  'skill_read',
];

void main() {
  tearDown(() => debugDefaultTargetPlatformOverride = null);

  test('iPhone: the first request offers only everyday tools', () {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    final registry = _mainChat(android: false);
    final wire = _firstRequest(registry);
    expect(_names(wire), _everyday);
    // 14.7 KB (19 tools) before photos and the chat task became skills.
    final bytes = utf8.encode(jsonEncode(wire)).length;
    debugPrint('first request: ${wire.length} tools, $bytes bytes');
    expect(bytes, lessThan(13 * 1024));
    expect(
      [for (final s in registry.availableSkills) s.id],
      ['browser', 'photos', 'device'],
    );
    // Without the tool offered, the prompt leaves the phone-task sentences
    // to the Device skill's body.
    expect(
      buildSystemPrompt(PromptFeatures.fromTools(wire)),
      isNot(contains('device_run_task')),
    );
  });

  test('Android: calls and app control wait behind their skills', () {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    final registry = _mainChat(android: true);
    final wire = _firstRequest(registry);
    expect(_names(wire), _everyday);
    final bytes = utf8.encode(jsonEncode(wire)).length;
    debugPrint('first request: ${wire.length} tools, $bytes bytes');
    expect(bytes, lessThan(13 * 1024));
    expect(
      [for (final s in registry.availableSkills) s.id],
      ['browser', 'device', 'phone'],
    );
    expect(
      registry.lockedTools({'device', 'phone'}),
      isNot(
        anyOf(
          contains('device_run_task'),
          contains('device_list_apps'),
          contains('phone_call'),
          contains('phone_find_number'),
        ),
      ),
    );
  });

  test('the Device skill body follows the platform', () {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    final android = builtInSkills.firstWhere((s) => s.id == 'device');
    expect(android.body, contains('installed Android app'));
    expect(android.body, contains('device_list_apps'));
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    final ios = builtInSkills.firstWhere((s) => s.id == 'device');
    expect(ios.body, contains('calendar/reminder changes'));
    expect(ios.body, isNot(contains('device_list_apps')));
  });
}
