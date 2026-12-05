import 'dart:async';

import '../personal/local_life.dart';
import 'ledger.dart';

/// The private ledgers behind the persistence constructors of the stores
/// (§8), one per file and kind within this isolate. Stores alive on the same
/// file at once use its single writer (§7) together instead of the second
/// failing to open; the last [release] closes it.
abstract final class PrivateLedgers {
  static final _shared = <(Object, LedgerLegacyKind), _Shared>{};

  /// The shared ledger for [persistence], opened. Check [Ledger.available];
  /// every acquire needs one [release].
  static Future<Ledger> acquire(
    LifePersistence persistence,
    LedgerLegacyKind kind, {
    required String space,
  }) async {
    Object key = persistence;
    if (persistence is FileLifePersistence) {
      try {
        key = await FileLifePersistence.canonicalIdentity(persistence.file);
      } catch (_) {
        // The ledger itself refuses an unknown identity.
      }
    }
    final shared = _shared[(key, kind)] ??= _Shared(
      Ledger(persistence, space: space, inlineLegacy: kind),
    );
    shared.refs++;
    await shared.ledger.open();
    return shared.ledger;
  }

  static void release(Ledger ledger) {
    for (final MapEntry(:key, :value) in _shared.entries) {
      if (!identical(value.ledger, ledger)) continue;
      if (--value.refs == 0) {
        _shared.remove(key);
        unawaited(ledger.close());
      }
      return;
    }
  }
}

final class _Shared {
  _Shared(this.ledger);
  final Ledger ledger;
  int refs = 0;
}
