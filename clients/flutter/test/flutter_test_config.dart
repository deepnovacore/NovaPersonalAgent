import 'dart:async';

import 'package:nova_mobile/experience/meet_assistant.dart';

/// Runs before every test file. The meeting page's floating assistant never
/// settles, which would keep pumpAndSettle busy forever.
Future<void> testExecutable(FutureOr<void> Function() testMain) async {
  MeetAssistant.float = false;
  await testMain();
}
