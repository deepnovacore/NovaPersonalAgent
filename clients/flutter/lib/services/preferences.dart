import 'dart:ui' show PlatformDispatcher;

import 'package:shared_preferences/shared_preferences.dart';

/// The App language (`zh` or `en`) as saved in settings, else the system's. For code with no
/// widget state of its own, such as background runs; the shell holds the live value.
Future<String> savedAppLanguage() async {
  final system = PlatformDispatcher.instance.locale.languageCode;
  try {
    final saved = Preferences(await SharedPreferences.getInstance());
    return saved.language(system) == 'zh' ? 'zh' : 'en';
  } catch (_) {
    return system.startsWith('zh') ? 'zh' : 'en';
  }
}

final class Preferences {
  Preferences(this.storage);
  final SharedPreferences storage;
  String language(String system) =>
      storage.getString('language') ?? (system.startsWith('zh') ? 'zh' : 'en');
  Future<void> saveLanguage(String language) async {
    await storage.setString('language', language);
  }

  String? get callMonitor => storage.getString('call_monitor');
  Future<void> saveCallMonitor(String wire) async {
    await storage.setString('call_monitor', wire);
  }

  String? get callAnswering => storage.getString('call_answering');
  Future<void> saveCallAnswering(String json) async {
    await storage.setString('call_answering', json);
  }

  /// Whether a chat shows thinking and steps, set apart for the main chat
  /// (replies only by default) and task chats (with steps by default).
  bool showProcess({required bool mainChat}) =>
      storage.getBool(_showProcessKey(mainChat)) ?? !mainChat;
  Future<void> saveShowProcess(bool value, {required bool mainChat}) async {
    try {
      if (!await storage.setBool(_showProcessKey(mainChat), value)) {
        throw StateError('preference_save_failed');
      }
    } catch (_) {
      // SharedPreferences updates its cache before the platform write succeeds.
      await storage.reload();
      rethrow;
    }
  }

  static String _showProcessKey(bool mainChat) =>
      mainChat ? 'show_process_main' : 'show_process_task';

  /// On by default, like the desktop: the diary is written by the chat model
  /// the user already talks to.
  bool get dailyDiary => storage.getBool('daily_diary') ?? true;
  Future<void> saveDailyDiary(bool value) async {
    try {
      if (!await storage.setBool('daily_diary', value)) {
        throw StateError('preference_save_failed');
      }
    } catch (_) {
      await storage.reload();
      rethrow;
    }
  }

  /// `system`, `light` or `dark`; absent means follow the system.
  String? get themeMode => storage.getString('theme_mode');
  Future<void> saveThemeMode(String wire) => _saveString('theme_mode', wire);

  /// The accent family: `auto` (follows the persona) or a tint's name.
  String? get accentChoice => storage.getString('accent_choice');
  Future<void> saveAccentChoice(String wire) =>
      _saveString('accent_choice', wire);

  /// Whether the home tab bar names its keys under the glyphs. Long-pressing
  /// NearSide's key turns the names off and on; there is no setting for it.
  bool get homeTabLabels => storage.getBool('home_tab_labels') ?? true;
  Future<void> saveHomeTabLabels(bool value) async {
    try {
      if (!await storage.setBool('home_tab_labels', value)) {
        throw StateError('preference_save_failed');
      }
    } catch (_) {
      await storage.reload();
      rethrow;
    }
  }

  /// `small`, `medium` or `large` for the browser picture-in-picture.
  /// Where a new task in the Space [space] last went: `auto`, `''` for this
  /// device, or a device id.
  String? taskDevice(String space) => storage.getString('task_device:$space');
  Future<void> saveTaskDevice(String space, String device) =>
      _saveString('task_device:$space', device);

  String? get pipSize => storage.getString('pip_size');
  Future<void> savePipSize(String wire) => _saveString('pip_size', wire);

  Future<void> _saveString(String key, String value) async {
    try {
      if (!await storage.setString(key, value)) {
        throw StateError('preference_save_failed');
      }
    } catch (_) {
      await storage.reload();
      rethrow;
    }
  }

  /// The chat composer opens on hold-to-talk unless the user last chose the
  /// keyboard. Only the user's own choice is stored, never a fallback.
  bool get composerVoice => storage.getBool('composer_voice') ?? true;
  Future<void> saveComposerVoice(bool value) async {
    await storage.setBool('composer_voice', value);
  }

  /// The call look last chosen: a manifest character id, or absent for voice.
  String? get avatarCharacter => storage.getString('avatar_character');
  Future<void> saveAvatarCharacter(String? id) async {
    if (id == null) {
      await storage.remove('avatar_character');
    } else {
      await _saveString('avatar_character', id);
    }
  }

  /// The avatar video in a call is enlarged instead of shown whole. One
  /// choice for every look; whole is the default.
  bool get avatarZoom => storage.getBool('avatar_zoom') ?? false;
  Future<void> saveAvatarZoom(bool zoom) async {
    await storage.setBool('avatar_zoom', zoom);
  }

  /// The one-time avatar hint (notice and button dot) has been seen.
  bool get avatarHintSeen => storage.getBool('avatarHintSeen') ?? false;
  Future<void> saveAvatarHintSeen() async {
    await storage.setBool('avatarHintSeen', true);
  }

  /// Old credentials and snapshots are deliberately left untouched for recovery.
  /// This client never reads them or reconnects to a Runtime.
  Future<void> retireRuntimeConnection() async {
    await storage.remove('server');
    await storage.remove('media');
  }
}
