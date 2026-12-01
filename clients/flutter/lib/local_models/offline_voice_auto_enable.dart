import 'dart:async';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:shared_preferences/shared_preferences.dart';

import '../voice/voice_settings.dart';
import 'local_model_catalog.dart';
import 'local_model_manager.dart';

/// Puts the offline voice pack to use the moment its download finishes, so
/// nobody has to find the setting: once both halves are installed it asks
/// [VoiceSettings.adoptLocalVoice], and [onAdopted] gets what changed (to
/// offer an undo). A pack that was already on the phone before this feature
/// existed is picked up once by [adoptInstalled], which the app calls at launch.
/// Either way, a user who has undone an adoption is never switched again.
class OfflineVoiceAutoEnable {
  OfflineVoiceAutoEnable({
    required this.manager,
    required this.settings,
    required this.onAdopted,
  }) {
    _events = manager.events.listen(_onEvent);
  }

  final LocalModelManager manager;
  final VoiceSettings settings;
  final void Function(LocalVoiceAdoption adoption) onAdopted;
  static const pack = [iosDefaultAsrId, iosDefaultTtsId];

  /// Saved once the user undoes an adoption: from then on it is their choice.
  static const declinedKey = 'nova.voice.offlineAdoption.declined.v1';

  /// Also remembered for this run, in case the write below fails.
  static bool _declinedThisRun = false;

  /// True when the user declined, or when that cannot be read: an unknown
  /// answer is never taken as permission to switch.
  static Future<bool> declined() async {
    if (_declinedThisRun) return true;
    try {
      return (await SharedPreferences.getInstance()).getBool(declinedKey) ??
          false;
    } catch (_) {
      return true;
    }
  }

  static Future<void> markDeclined() async {
    _declinedThisRun = true;
    try {
      await (await SharedPreferences.getInstance()).setBool(declinedKey, true);
    } catch (_) {}
  }

  @visibleForTesting
  static void resetDeclined() => _declinedThisRun = false;

  StreamSubscription<LocalModelEvent>? _events;
  Future<void> _last = Future.value();
  bool _disposed = false;

  bool _installed(String id) {
    try {
      return manager.installed(id);
    } catch (_) {
      return false;
    }
  }

  void _onEvent(LocalModelEvent event) {
    // An on-device LLM arriving later also lets calls think offline.
    if (event is! LocalModelStateEvent ||
        event.state != LocalModelState.installed ||
        !(pack.contains(event.id) || iosLocalLlmIds.contains(event.id)) ||
        !pack.every(_installed)) {
      return;
    }
    _queue();
  }

  /// Both halves of the pack are already installed (a launch): it is put to
  /// use the same way as after a download, unless the user declined that.
  Future<void> adoptInstalled() {
    if (pack.every(_installed)) _queue();
    return _last;
  }

  /// One at a time: the second of two quick events finds it already done.
  void _queue() {
    _last = _last.then((_) async {
      if (_disposed || await declined() || _disposed) return;
      final adoption = await settings.adoptLocalVoice();
      if (adoption.outcome != LocalVoiceAdoptionOutcome.adopted) return;
      if (_disposed) {
        // Nobody is left to offer the undo: put it back as it was.
        await settings.undoLocalVoice(adoption);
        return;
      }
      onAdopted(adoption);
    });
  }

  /// Completes when the adoptions started so far have finished.
  Future<void> get settled => _last;

  void dispose() {
    _disposed = true;
    unawaited(_events?.cancel());
  }
}
