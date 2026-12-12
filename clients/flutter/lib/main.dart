import 'space/space_storage.dart';
import 'space/native_scope.dart';
import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'services/preferences.dart';
import 'telemetry/telemetry.dart';
import 'usage/usage_ledger.dart';
import 'sync/device_label.dart';
import 'ui/app.dart';
import 'ui/appearance.dart';
import 'ui/document_font_license.dart';
import 'agent_core/scheduled_agent_runner.dart';
import 'agent_core/model_settings.dart';
import 'experience/experience_session.dart';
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
  _countCrashes();
  // The devices page name; a missing bridge leaves the model fallback.
  await DeviceLabel.load().timeout(
    const Duration(seconds: 1),
    onTimeout: () {},
  );
  unawaited(_openTelemetry());
  unawaited(_openUsageLedger());
  runApp(const NovaApp());
}

/// Counts uncaught errors by type and this app's own frames (never the
/// message) when usage statistics are on, then handles them as before.
void _countCrashes() {
  final flutterError = FlutterError.onError;
  FlutterError.onError = (details) {
    Telemetry.instance.count(
      'crash',
      telemetryCrash(details.exception, details.stack),
    );
    flutterError?.call(details);
  };
  final platformError = PlatformDispatcher.instance.onError;
  PlatformDispatcher.instance.onError = (error, stack) {
    Telemetry.instance.count('crash', telemetryCrash(error, stack));
    return platformError?.call(error, stack) ?? false;
  };
}

/// The phone's record of paid calls; failing to open it only loses records.
Future<void> _openUsageLedger() async {
  try {
    await UsageLedger.instance.open(await getApplicationSupportDirectory());
  } catch (_) {}
}

Future<void> _openTelemetry() async {
  try {
    final prefs = await SharedPreferences.getInstance();
    await Telemetry.instance.open(
      prefs: prefs,
      directory: await getApplicationSupportDirectory(),
      language: Preferences(
        prefs,
      ).language(PlatformDispatcher.instance.locale.languageCode),
    );
    WidgetsBinding.instance.addObserver(_TelemetryResume());
    unawaited(Telemetry.instance.foreground());
  } catch (_) {}
}

class _TelemetryResume with WidgetsBindingObserver {
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(Telemetry.instance.foreground());
    }
  }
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
    debugPrint('[NearSide] debug log started');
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
      experienceModel: ExperienceSession().modelIfEnrolled,
    );
  });
}
