import 'space/space_storage.dart';
import 'space/native_scope.dart';
import 'package:flutter/material.dart';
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
  registerDocumentFontLicense();
  try {
    NovaAppearance.load(Preferences(await SharedPreferences.getInstance()));
  } catch (_) {
    // Unreadable preferences fall back to following the system.
  }
  runApp(const NovaApp());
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
