import 'dart:async';

import 'package:nova_mobile/experience/meet_assistant.dart';
import 'package:nova_mobile/sync/feishu_sync.dart';

/// Runs before every test file. The meeting page's floating assistant never
/// settles, which would keep pumpAndSettle busy forever.
Future<void> testExecutable(FutureOr<void> Function() testMain) async {
  MeetAssistant.float = false;
  // Feishu tests read as the switch was before it existed: on, organizing.
  // Tests of the switch itself give their own store.
  FeishuSyncStore.debugShared = FeishuSyncStore.memory({
    'enabled': true,
    'history_days': 14,
    'organize': true,
  });
  await testMain();
}
