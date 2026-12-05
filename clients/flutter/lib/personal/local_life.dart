import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import '../ledger/ledger.dart';
import '../ledger/private_ledger.dart';
import '../protocol/request_id.dart';
import 'life_reducer.dart';

abstract interface class LifePersistence {
  Future<String?> read();
  Future<void> write(String value);
}

/// Atomic replacement keeps each local state and its idempotency receipts together.
/// The owning store serializes writes; an incomplete temporary file is never
/// treated as an empty store or promoted on restart.
class FileLifePersistence implements LifePersistence {
  FileLifePersistence(this.file);
  final File file;
  final String _pendingId = requestId();
  static final _inFlightPending = <String>{};
  String get _pendingPath => '${file.path}.$_pendingId.pending';

  /// Identify the directory entry, not its spelling or the current file inode
  /// (atomic rename replaces that inode). Missing parents inherit the identity
  /// of their deepest existing ancestor. Ownership and pending cleanup must use
  /// this same rule, including before the first write creates the directory.
  static Future<String> canonicalIdentity(File file) async {
    var ancestor = file.absolute.parent;
    final remaining = <String>[file.uri.pathSegments.last];
    while (await FileSystemEntity.type(ancestor.path) ==
        FileSystemEntityType.notFound) {
      remaining.insert(
        0,
        ancestor.uri.pathSegments.where((s) => s.isNotEmpty).last,
      );
      final parent = ancestor.parent;
      if (parent.path == ancestor.path) {
        throw const FileSystemException('missing_storage_ancestor');
      }
      ancestor = parent;
    }
    final resolved = Directory(await ancestor.resolveSymbolicLinks());
    final identity = File(
      [resolved.path, ...remaining].join(Platform.pathSeparator),
    ).absolute.uri.normalizePath().toFilePath();
    return await _caseInsensitive(resolved) ? identity.toLowerCase() : identity;
  }

  static Future<bool> _caseInsensitive(Directory directory) async {
    var probe = directory;
    while (probe.parent.path != probe.path) {
      final name = probe.uri.pathSegments.where((s) => s.isNotEmpty).last;
      final alternate = name.replaceFirstMapped(
        RegExp('[a-zA-Z]'),
        (m) => m[0] == m[0]!.toLowerCase()
            ? m[0]!.toUpperCase()
            : m[0]!.toLowerCase(),
      );
      if (alternate != name) {
        final alias = '${probe.parent.path}/$alternate';
        try {
          final type = await FileSystemEntity.type(alias, followLinks: false);
          if (type == FileSystemEntityType.notFound) {
            return false; // An existing name has no case alias: proven sensitive.
          }
          if (type == FileSystemEntityType.link) break; // Not a case probe.
          return await FileSystemEntity.identical(probe.path, alias);
        } on FileSystemException {
          break; // Cannot probe: fail conservatively on Apple volumes.
        }
      }
      probe = probe.parent;
    }
    return Platform.isIOS || Platform.isMacOS;
  }

  /// Bytes that are no UTF-8 throw [FormatException]; an I/O failure
  /// throws [FileSystemException].
  @override
  Future<String?> read() async =>
      await file.exists() ? utf8.decode(await file.readAsBytes()) : null;
  @override
  Future<void> write(String value) async {
    final temporary = File(_pendingPath);
    final pendingKey = await canonicalIdentity(temporary);
    _inFlightPending.add(pendingKey);
    try {
      await file.parent.create(recursive: true);
      await temporary.writeAsString(value, flush: true);
      await replacePending(temporary);
    } catch (_) {
      try {
        await temporary.delete();
      } catch (_) {
        // Preserve the write failure; abandoned files are purged on recovery.
      }
      rethrow;
    } finally {
      _inFlightPending.remove(pendingKey);
    }
  }

  /// The same atomic replacement, synchronously (the sync engine's saves).
  void writeSync(String value) {
    final temporary = File('$_pendingPath.sync');
    file.parent.createSync(recursive: true);
    final handle = temporary.openSync(mode: FileMode.write);
    try {
      handle.writeStringSync(value);
      handle.flushSync();
    } finally {
      handle.closeSync();
    }
    temporary.renameSync(file.path);
  }

  @protected
  Future<void> replacePending(File temporary) async {
    await temporary.rename(file.path);
  }

  /// Call only as the sole live ledger owner, inside its idle write queue.
  /// Never follow links or delete any registered in-process pending write.
  /// [names]: a listing of [file]'s directory ([fileNames]) to use instead
  /// of listing it again.
  Future<void> purgeAbandonedPendingFiles([Set<String>? names]) async {
    if (_inFlightPending.contains(
      await canonicalIdentity(File(_pendingPath)),
    )) {
      return;
    }
    await purgePending(file, names ?? await fileNames(file.parent));
  }

  /// Deletes the abandoned `<file>.<uuid>.pending` files of [file] that
  /// [names], a listing of its directory, shows.
  static Future<void> purgePending(File file, Set<String> names) async {
    final pattern = RegExp(
      '^${RegExp.escape(file.uri.pathSegments.last)}\\.[0-9a-f]{8}-'
      '[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}\\.pending\$',
    );
    for (final name in names) {
      final entity = File('${file.parent.path}/$name');
      if (pattern.hasMatch(name) &&
          !_inFlightPending.contains(await canonicalIdentity(entity))) {
        try {
          await entity.delete();
        } on PathNotFoundException {
          // Already gone.
        }
      }
    }
  }

  /// The names of the files in [directory], links and directories left
  /// out; empty when it does not exist.
  static Future<Set<String>> fileNames(Directory directory) async {
    if (!await directory.exists()) return {};
    return {
      await for (final entity in directory.list(followLinks: false))
        if (entity is File) entity.uri.pathSegments.last,
    };
  }
}

/// The life section of a Space ledger (09-ledger-spec.md §5.5, §8). Every
/// change is one `life.apply` op; reads are projections of the ledger state.
final class LocalLife extends ChangeNotifier {
  /// A private ledger in [persistence], which may still hold a legacy
  /// `local-life-v2.json`: the first writable open migrates it in place.
  /// Live instances on the same persistence share that ledger. A [readOnly]
  /// store reads one snapshot and never writes or migrates (§7).
  LocalLife(this.persistence, {this.readOnly = false}) : _private = true;

  /// A store on a ledger owned by someone else, who opens and closes it.
  LocalLife.onLedger(Ledger ledger)
    : persistence = ledger.persistence,
      readOnly = ledger.readOnly,
      _ledger = ledger,
      _private = false;

  /// The space id of a private ledger, as LocalMemoryStore.privateSpace.
  static const _space = 'local';

  final LifePersistence persistence;
  final bool readOnly;
  final bool _private;
  Ledger? _ledger;
  bool _acquired = false;
  int _receiptCount = 0;

  /// What [life] and [operationReceipt] read once disposed.
  Map<String, dynamic>? _frozenLife, _frozenReceipts;
  Future<void> _tail = Future.value();
  bool ready = false, _disposed = false;
  int revision = 0;

  /// One mutation at a time per ledger, across instances sharing it.
  static final _locks = Expando<Future<void>>();

  Map<String, dynamic> _legacyState() {
    final frozen = _frozenLife;
    if (frozen != null) return frozen;
    final ledger = _ledger;
    if (ledger == null || !ledger.available) return emptyLife();
    // The ledger keeps no inner receipts (§5.5); the legacy shape does.
    return {...ledger.life, 'receipts': <String, dynamic>{}};
  }

  Map<String, dynamic> get life => projectLife(_legacyState());
  Map<String, dynamic>? operationReceipt(String id) {
    final receipts =
        _frozenReceipts ??
        (_ledger?.available == true ? _ledger!.lifeReceipts : const {});
    final result = (receipts[id] as Map?)?['result'] as Map?;
    return result == null ? null : copyJson(Map<String, dynamic>.from(result));
  }

  Future<T> _serial<T>(Future<T> Function() work) {
    final result = _tail.then((_) {
      if (_disposed) throw StateError('local_store_disposed');
      return work();
    });
    _tail = result.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return result;
  }

  /// A file that cannot be used throws and is never overwritten.
  Future<void> open() => _serial(() async {
    if (ready) return;
    var ledger = _ledger;
    if (ledger == null) {
      if (readOnly) {
        ledger = Ledger(
          persistence,
          space: _space,
          inlineLegacy: LedgerLegacyKind.life,
          readOnly: true,
        );
        await ledger.open();
      } else {
        ledger = await PrivateLedgers.acquire(
          persistence,
          LedgerLegacyKind.life,
          space: _space,
        );
      }
      _ledger = ledger;
      _acquired = true;
    }
    if (!ledger.available) {
      final damaged = ledger.damaged;
      _release();
      throw damaged
          ? const FormatException('unsupported_local_store')
          : StateError('local_store_unavailable');
    }
    if (_disposed) {
      _release();
    } else {
      _receiptCount = ledger.lifeReceipts.length;
      ledger.addListener(_ledgerChanged);
    }
    ready = true;
    _notify();
  });

  void _release() {
    final ledger = _ledger;
    if (ledger == null) return;
    ledger.removeListener(_ledgerChanged);
    if (!_acquired) return;
    _acquired = false;
    if (_private) _ledger = null;
    if (ledger.readOnly) {
      unawaited(ledger.close());
    } else {
      PrivateLedgers.release(ledger);
    }
  }

  /// A new receipt means a new life.apply, from this store or one sharing
  /// its ledger.
  void _ledgerChanged() {
    final ledger = _ledger;
    if (ledger == null || !ledger.available) return;
    final count = ledger.lifeReceipts.length;
    if (count == _receiptCount) return;
    _receiptCount = count;
    _notify();
  }

  void _notify() {
    revision++;
    if (!_disposed) notifyListeners();
  }

  Future<Map<String, dynamic>> mutate(
    Map<String, dynamic> input, {
    String? operationId,
  }) => _serial(() async {
    if (!ready) throw StateError('local_store_not_ready');
    if (readOnly) throw StateError('local_store_read_only');
    final ledger = _ledger!;
    final id = operationId ?? requestId();
    final previous = _locks[ledger] ?? Future<void>.value();
    final result = previous.then((_) => _apply(ledger, input, id));
    _locks[ledger] = result.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    return result;
  });

  Future<Map<String, dynamic>> _apply(
    Ledger ledger,
    Map<String, dynamic> raw,
    String id,
  ) async {
    // As replay reads it (§2: an integral double is that int), so a retry
    // fingerprints the same as the receipt it stored. A migrated receipt
    // holds the legacy fingerprint of the raw input.
    final input = ledgerJson(raw) as Map<String, dynamic>;
    final earlier = ledger.lifeReceipts[id] as Map?;
    if (earlier != null) {
      if (earlier['hash'] != lifeFingerprint(input) &&
          earlier['hash'] != lifeFingerprint(raw)) {
        throw StateError('op_id_conflict');
      }
      return copyJson(Map<String, dynamic>.from(earlier['result'] as Map));
    }
    // The originating device validates in full, versions included (§5.5):
    // every error code is the legacy reducer's own.
    reduceLife(_legacyState(), input, id);
    final LedgerAppend appended;
    try {
      appended = await ledger.append(
        type: 'life.apply',
        by: 'user',
        body: {'request': id, 'input': input},
      );
    } on LedgerFailure catch (failure) {
      throw StateError(failure.code);
    }
    // From the append itself: the ledger may close right after the write.
    final stored = appended.lifeReceipt;
    if (!appended.accepted || stored == null) {
      throw StateError(appended.reason ?? 'ledger_rejected');
    }
    return copyJson(Map<String, dynamic>.from(stored['result'] as Map));
  }

  @override
  void dispose() {
    if (ready && _ledger?.available == true) {
      _frozenLife = copyJson(_legacyState());
      _frozenReceipts = copyJson(
        Map<String, dynamic>.from(_ledger!.lifeReceipts),
      );
    }
    _disposed = true;
    _release();
    super.dispose();
  }
}
