import 'space/space_storage.dart';
import 'space/native_scope.dart';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'services/preferences.dart';
import 'ui/app.dart';
import 'ui/appearance.dart';
import 'ui/document_font_license.dart';
import 'agent_core/scheduled_agent_runner.dart';
import 'agent_core/model_settings.dart';
import 'personal/life_host.dart';
export 'ui/app.dart' show NovaApp;

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  if (!kReleaseMode && !Platform.environment.containsKey('FLUTTER_TEST')) {
    await _keepDebugLog();
  }
  registerDocumentFontLicense();
  try {
    NovaAppearance.load(Preferences(await SharedPreferences.getInstance()));
  } catch (_) {
    // Unreadable preferences fall back to following the system.
  }
  runApp(const NovaApp());
}

/// Debug and profile builds also append every debugPrint line to
/// Application Support/nova-debug.log, which a paired device's container can be read back
/// from: a profile build's own console is not reachable from the Mac.
Future<void> _keepDebugLog() async {
  try {
    final file = File(
      '${(await getApplicationSupportDirectory()).path}/nova-debug.log',
    );
    if (file.existsSync() && file.lengthSync() > 4 << 20) file.deleteSync();
    final print = debugPrint;
    debugPrint = (String? message, {int? wrapWidth}) {
      print(message, wrapWidth: wrapWidth);
      try {
        file.writeAsStringSync(
          '${DateTime.now().toIso8601String()} $message\n',
          mode: FileMode.append,
        );
      } catch (_) {}
    };
    debugPrint('[Nova] debug log started');
  } catch (_) {}
}

@pragma('vm:entry-point')
Future<void> novaScheduleMain() async {
  WidgetsFlutterBinding.ensureInitialized();
  final space = await SpaceStorage.readActive();
  if (space?.mode != SpaceMode.standalone || space?.personaId != null) return;
  await SpaceNativeScope.activate(space);
  await SpaceStorage.runScoped(space, () async {
    await ScheduledAgentRunner.open(
      LifeHost(backgroundReader: true),
      ModelSettings(headless: true),
      headless: true,
    );
  });
}
