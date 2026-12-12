import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:nova_mobile/ledger/replay.dart' show Json, isWellFormed;
import 'package:nova_mobile/ledger/sync.dart';
import 'package:nova_mobile/sync/hub_client.dart' show HubFailure;

// In-process hub implementing 11-sync-spec §1 and §13, with fault injection.
// Mirrors runtime/test/support/sync-fake-hub.ts.

class NetworkError implements Exception {
  const NetworkError(this.message);
  final String message;
  @override
  String toString() => 'NetworkError: $message';
}

T _clone<T>(T value) => jsonDecode(jsonEncode(value)) as T;

class Stored {
  Stored(this.seq, this.entry, this.bytes);
  final int seq;
  final Json entry;
  final int bytes;
}

class _Sender {
  int maxT = 0;
  final kept = <int, ({String digest, int seq})>{};
}

class FakeHub {
  FakeHub(
    this.space, {
    this.quota = 256 * 1024 * 1024,
    this.grace = 1024 * 1024,
    this.maxEntryBytes = 64 * 1024,
  });

  final String space;
  final int quota;
  final int grace;
  final int maxEntryBytes;
  List<Stored> entries = [];

  /// Every record ever accepted, untouched by compaction: an independent
  /// account for tests.
  final history = <Json>[];
  int lastSeq = 0;
  int floorSeq = 0;
  Json? snapshot;
  final members = <String>{};
  final _senders = <String, _Sender>{};

  /// Devices currently unable to reach the hub.
  final offline = <String>{};

  /// Devices whose next append is stored but whose answer is lost.
  final dropAck = <String>{};

  /// Devices whose snapshots the hub refuses, as the relay refuses a
  /// `sources` snapshot from a device that is not a desktop.
  final refuseSnapshot = <String>{};

  /// Snapshot writes refused so far.
  int refusedSnapshots = 0;

  int used() => entries.fold(0, (sum, item) => sum + item.bytes);

  /// The hub as seen by one device.
  Hub as(String device) {
    members.add(device);
    return _DeviceHub(this, device);
  }

  void _guard(String device) {
    if (offline.contains(device)) throw const NetworkError('offline');
  }

  /// A new hub that accepted every record of [source] in the same order,
  /// without compaction: the full-history witness for tests.
  static FakeHub fromHistory(FakeHub source) {
    final hub = FakeHub(source.space, maxEntryBytes: source.maxEntryBytes);
    for (final entry in source.history) {
      hub.append(entry['from'] as String, entry);
    }
    return hub;
  }

  AppendResult append(String device, Json entry) {
    if (entry['from'] != device || entry['space'] != space) {
      throw StateError('unauthenticated');
    }
    final text = jsonEncode(entry);
    final size = utf8.encode(text).length;
    if (size > maxEntryBytes) throw StateError('entry_too_large $size');
    final match = RegExp(
      r'^r-([1-9][0-9]*)$',
    ).firstMatch(entry['id'] as String);
    if (match == null) throw StateError('invalid_id');
    final t = int.parse(match.group(1)!);
    final sender = _senders.putIfAbsent(device, _Sender.new);
    if (t <= sender.maxT) {
      final kept = sender.kept[t];
      if (kept == null) return const AppendResult('compacted');
      return kept.digest == text
          ? AppendResult('duplicate', seq: kept.seq)
          : const AppendResult('conflict');
    }
    final before = used();
    if (before + size > quota + grace) return const AppendResult('capacity');
    lastSeq += 1;
    entries.add(Stored(lastSeq, _clone(entry), size));
    history.add(_clone(entry));
    sender.maxT = t;
    sender.kept[t] = (digest: text, seq: lastSeq);
    return AppendResult('ok', seq: lastSeq, overQuota: before + size > quota);
  }

  HubPage? _read(int after, int limit) {
    if (after < floorSeq) return null;
    final page = entries.where((item) => item.seq > after).take(limit).toList();
    final last = page.isEmpty ? after : page.last.seq;
    return HubPage(
      [for (final item in page) (seq: item.seq, entry: _clone(item.entry))],
      lastSeq,
      last < lastSeq,
    );
  }

  HubStatus status() {
    final snapshotSeq = (snapshot?['snapshotSeq'] as int?) ?? 0;
    return HubStatus(
      lastSeq: lastSeq,
      floorSeq: floorSeq,
      snapshotSeq: snapshotSeq,
      maxT: {for (final e in _senders.entries) e.key: e.value.maxT},
      tailBytes: entries
          .where((item) => item.seq > snapshotSeq)
          .fold(0, (sum, item) => sum + item.bytes),
      overQuota: used() > quota,
    );
  }

  String _putSnapshot(Json next, int compactThrough) {
    final seq = next['snapshotSeq'] as int;
    if (next['space'] != space || seq > lastSeq || compactThrough > seq) {
      throw StateError('invalid_snapshot');
    }
    for (final part in (next['parts'] as List).cast<String>()) {
      if (part.length > maxEntryBytes) throw StateError('entry_too_large');
    }
    if (snapshot != null && seq < (snapshot!['snapshotSeq'] as int)) {
      return 'stale';
    }
    snapshot = _clone(next);
    if (compactThrough > floorSeq) floorSeq = compactThrough;
    final removed = {
      for (final item in entries)
        if (item.seq <= floorSeq) item.seq,
    };
    entries = entries.where((item) => !removed.contains(item.seq)).toList();
    for (final sender in _senders.values) {
      sender.kept.removeWhere((_, kept) => removed.contains(kept.seq));
    }
    return 'ok';
  }

  String _deleteSpace(String device, int expect) {
    if (members.length != 1 || !members.contains(device)) return 'not_sole';
    if (lastSeq > expect) return 'changed';
    entries = [];
    lastSeq = 0;
    floorSeq = 0;
    snapshot = null;
    _senders.clear();
    return 'ok';
  }

  /// Every byte the hub stores, with all fake ciphertext opened.
  String plaintext() {
    final pieces = (snapshot?['parts'] as List?) ?? const [];
    final text = pieces.map((part) => _openFake(part as String) ?? '').join();
    return reveal([for (final item in entries) item.entry, text]);
  }
}

/// The plaintext inside one fake ciphertext, or null when [body] is not one.
String? _openFake(String body) {
  try {
    final value = jsonDecode(utf8.decode(base64Decode(body)));
    return value is List && value.length == 4 && value[2] is String
        ? value[2] as String
        : null;
  } catch (_) {
    return null;
  }
}

/// Everything readable in [value] (a device file, hub records, snapshot
/// text): strings, the plaintext of every fake ciphertext nested at any
/// depth, and the payload of part records joined per sender in order, so
/// text split across parts is still found.
String reveal(Object? value) {
  final out = <String>[];
  final parts = <String, List<int>>{};
  void walk(Object? node, String from) {
    if (node is String) {
      out.add(node);
      final inner = _openFake(node);
      Object? parsed;
      try {
        if (inner != null) {
          out.add(inner);
          parsed = jsonDecode(inner);
        } else if (node.startsWith('{') || node.startsWith('[')) {
          parsed = jsonDecode(node);
        }
      } catch (_) {
        parsed = null;
      }
      if (parsed != null) walk(parsed, from);
      return;
    }
    if (node is List) {
      for (final item in node) {
        walk(item, from);
      }
      return;
    }
    if (node is! Map) return;
    final sender = node['from'] is String && node['body'] is String
        ? node['from'] as String
        : from;
    if (node['kind'] == 'part' && node['data'] is String) {
      try {
        parts
            .putIfAbsent('$from|${node['of']}', () => [])
            .addAll(base64Decode(node['data'] as String));
      } catch (_) {}
    }
    for (final item in node.values) {
      walk(item, sender);
    }
  }

  walk(value, '');
  for (final bytes in parts.values) {
    out.add(utf8.decode(bytes, allowMalformed: true));
  }
  return out.join('\n');
}

class _DeviceHub implements Hub {
  _DeviceHub(this.hub, this.device);
  final FakeHub hub;
  final String device;

  @override
  Future<AppendResult> append(Json entry) async {
    hub._guard(device);
    final result = hub.append(device, entry);
    if (hub.dropAck.remove(device)) throw const NetworkError('ack lost');
    return result;
  }

  @override
  Future<HubPage?> read(int after, int limit) async {
    hub._guard(device);
    return hub._read(after, limit);
  }

  @override
  Future<HubStatus> status() async {
    hub._guard(device);
    return hub.status();
  }

  @override
  Future<Json?> getSnapshot() async {
    hub._guard(device);
    return hub.snapshot == null ? null : _clone(hub.snapshot);
  }

  @override
  Future<String> putSnapshot(Json snapshot, int compactThrough) async {
    hub._guard(device);
    if (hub.refuseSnapshot.contains(device)) {
      hub.refusedSnapshots++;
      throw const HubFailure('snapshot_not_allowed', 403);
    }
    return hub._putSnapshot(snapshot, compactThrough);
  }

  @override
  Future<String> deleteSpace(int expectLastSeq) async {
    hub._guard(device);
    return hub._deleteSpace(device, expectLastSeq);
  }
}

/// Shared per Space: which content-key epochs exist, and which each device
/// holds.
class Keyring {
  int epoch = 1;

  /// The member-chain creator: the first device given a key.
  String? creator;
  final held = <String, Set<int>>{};
  void grant(String device, [int? at]) =>
      held.putIfAbsent(device, () => <int>{}).add(at ?? epoch);
}

/// Deterministic stand-in for AEAD and signatures. The "ciphertext" is
/// base64 of [epoch, ad, plaintext, nonce].
class FakeIdentity implements SyncIdentity {
  FakeIdentity(this.device, this.keys) {
    keys.grant(device);
    keys.creator ??= device;
  }

  @override
  String creator() => keys.creator!;

  @override
  final String device;
  final Keyring keys;
  var _nonce = 0;

  String _digest(Json value) =>
      sha256.convert(utf8.encode(jsonEncode(value))).toString();

  @override
  int epoch() => keys.epoch;

  @override
  String seal(int epoch, String ad, String plaintext) {
    // Real AEAD seals UTF-8 bytes: a lone surrogate would be corrupted.
    if (!isWellFormed(plaintext)) throw StateError('malformed plaintext');
    _nonce += 1;
    return base64Encode(
      utf8.encode(
        jsonEncode([
          epoch,
          ad,
          plaintext,
          '$device#${'$_nonce'.padLeft(9, '0')}',
        ]),
      ),
    );
  }

  @override
  String? open(int epoch, String ad, String body) {
    if (!(keys.held[device]?.contains(epoch) ?? false)) {
      throw MissingKey('epoch $epoch');
    }
    try {
      final value = jsonDecode(utf8.decode(base64Decode(body))) as List;
      return value[0] == epoch && value[1] == ad ? value[2] as String : null;
    } catch (_) {
      return null;
    }
  }

  @override
  String sign(Json unsignedEntry) =>
      '${unsignedEntry['from']}:${_digest(unsignedEntry)}';

  @override
  String signSnapshot(Json unsignedSnapshot) => sign(unsignedSnapshot);

  @override
  bool knows(String device) => true;

  @override
  bool verify(Json entry) => entry['sig'] == sign({...entry}..remove('sig'));

  @override
  bool verifySnapshot(Json snapshot) =>
      snapshot['sig'] == sign({...snapshot}..remove('sig'));
}

class MemoryCounters implements CounterStore {
  ({int n, int t})? value;
  @override
  ({int n, int t})? read() => value;
  @override
  void write(({int n, int t}) next) => value = next;
}
