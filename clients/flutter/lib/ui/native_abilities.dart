import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show PlatformException;

import '../agent/local_agent.dart';

/// The iOS-anchored native abilities each platform runs. Android has the
/// system Calendar (reminders kept as events with an alert) and Weather, but
/// not Photos.
bool nativeCalendarSupported(TargetPlatform platform) =>
    platform == TargetPlatform.iOS || platform == TargetPlatform.android;

bool nativeWeatherSupported(TargetPlatform platform) =>
    platform == TargetPlatform.iOS || platform == TargetPlatform.android;

bool nativePhotosSupported(TargetPlatform platform) =>
    platform == TargetPlatform.iOS;

/// Codes the native side raises before it writes anything: the event was
/// not touched, so the model may correct the request or tell the user.
const _refusedBeforeWrite = {
  'calendar_permission_required',
  'invalid_native_action',
  'invalid_alarm',
  'invalid_title',
  'invalid_note',
  'invalid_location',
  'invalid_event_dates',
  'calendar_required',
  'calendar_not_writable',
  'invalid_native_scope',
  'invalid_due',
  'invalid_completed',
  'version_required',
  'version_conflict',
  'item_not_found',
  'permission_denied',
  'permission_required_in_settings',
  'permission_request_failed',
  'foreground_required',
  'local_runtime_unavailable',
  'space_changed',
  'save_timed_out',
};

/// The `calendar.save` and (iPhone) `reminders.save` tools: one confirmed
/// write through `nova/local_agent/v1` `save`. Returns the written event or
/// reminder in the iOS shape; a refusal before the write says nothing
/// changed, anything else stays an unknown outcome.
Future<Map<String, dynamic>> saveNativeCalendar(
  LocalAgent agent,
  Map<String, dynamic> input,
) async {
  try {
    final item = Map<String, dynamic>.from(
      await agent.call('save', input) as Map,
    );
    return {
      'status': 'completed',
      input['scope'] == 'reminders' ? 'reminder' : 'event': item,
    };
  } on PlatformException catch (error) {
    if (!_refusedBeforeWrite.contains(error.code)) rethrow;
    return {'status': 'failed', 'reason': error.code, 'effects': 'none'};
  }
}
