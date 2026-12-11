import 'package:flutter/foundation.dart';

import '../personal/local_life.dart' show LifePersistence;
import '../sync/background_owner.dart';

/// D14: in a synced Space one device owns the model work behind the Timeline
/// and the profile. Another device pauses that work and says so in one quiet
/// notice; the user may let this device update too. That choice is this
/// device's own: it lives in local storage and never enters the Space log.
class OwnerGate extends ChangeNotifier {
  OwnerGate({
    required this.persistence,
    required this.ownerName,
    String? Function()? ownerDevice,
    bool Function()? ownsHere,
  }) : ownerDevice = ownerDevice ?? (() => null),
       _ownsHere =
           ownsHere ?? (() => BackgroundGate.allows(BackgroundWork.all));

  final LifePersistence persistence;

  /// The owning device's own name, null when unknown or nobody owns.
  final String? Function() ownerName;

  /// The owning device's id, null when unknown or nobody owns: whose
  /// `derived` results this device shows (space-source-sync §3.3).
  final String? Function() ownerDevice;
  final bool Function() _ownsHere;

  bool _runHere = false, _loaded = false, _disposed = false;

  /// Whether the user chose to update the Timeline and profile here too.
  bool get runHere => _runHere;

  /// Whether this device owns background work, by the Space's decision.
  bool get ownsHere => _ownsHere();

  /// Whether model rounds for the Timeline and profile may run here.
  bool get allowsRun => _runHere || ownsHere;

  /// Whether the pages show the notice: only on a device that does not own
  /// the work. The owner sees nothing.
  bool get noticeShown => _loaded && !ownsHere;

  Future<void> load() async {
    try {
      _runHere = (await persistence.read()) == 'on';
    } catch (_) {
      _runHere = false;
    }
    _loaded = true;
    _notify();
  }

  /// Takes effect at once; the user can turn it back the same way.
  Future<void> setRunHere(bool value) async {
    if (_runHere == value) return;
    _runHere = value;
    _notify();
    try {
      await persistence.write(value ? 'on' : 'off');
    } catch (_) {
      // Unwritable now (locked device): the choice holds for this session.
    }
  }

  /// Recompute the notice after the Space decided ownership again.
  void refresh() => _notify();

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
