import 'dart:async';

import '../voice/voice_settings.dart';
import 'local_model_catalog.dart';
import 'local_model_manager.dart';

/// Puts the offline voice pack to use the moment its download finishes, so
/// nobody has to find the setting: once both halves are installed it asks
/// [VoiceSettings.adoptLocalVoice], and [onAdopted] gets what changed (to
/// offer an undo). A pack that was already on the phone is left alone; only a
/// download finishing while this listens counts.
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
    if (event is! LocalModelStateEvent ||
        event.state != LocalModelState.installed ||
        !pack.contains(event.id) ||
        !pack.every(_installed)) {
      return;
    }
    // One at a time: the second of two quick events finds it already done.
    _last = _last.then((_) async {
      if (_disposed) return;
      final adoption = await settings.adoptLocalVoice();
      if (!_disposed && adoption.outcome == LocalVoiceAdoptionOutcome.adopted) {
        onAdopted(adoption);
      }
    });
  }

  /// Completes when the adoptions started so far have finished.
  Future<void> get settled => _last;

  void dispose() {
    _disposed = true;
    unawaited(_events?.cancel());
  }
}
