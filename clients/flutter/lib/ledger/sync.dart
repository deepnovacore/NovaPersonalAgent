import 'dart:convert';
import 'dart:typed_data';

import 'replay.dart';

// 11-sync-spec.md: one Space ledger kept in step with the others through a
// blind hub log. Mirrors runtime/src/ledger-v2/sync.ts; both run the shared
// vectors in tests/fixtures/personal-agent/v1/contract/sync. The hub, the keys
// and the storage are injected.

// ---- hub contract (11 §1, §13) ----

/// `{v: 1, space, id, from, epoch, body, sig}`.
typedef HubEntry = Json;

/// `{v: 1, space, snapshotSeq, from, epoch, parts, sig}`.
typedef HubSnapshot = Json;

class AppendResult {
  const AppendResult(this.status, {this.seq = 0, this.overQuota = false});

  /// ok, duplicate, compacted, conflict, capacity or rate.
  final String status;
  final int seq;
  final bool overQuota;

  bool get stored => status == 'ok' || status == 'duplicate';
}

class HubPage {
  const HubPage(this.entries, this.lastSeq, this.hasMore);
  final List<({int seq, HubEntry entry})> entries;
  final int lastSeq;
  final bool hasMore;
}

class HubStatus {
  const HubStatus({
    required this.lastSeq,
    required this.floorSeq,
    required this.snapshotSeq,
    required this.maxT,
    required this.tailBytes,
    required this.overQuota,
  });
  final int lastSeq;
  final int floorSeq;
  final int snapshotSeq;
  final Map<String, int> maxT;

  /// Bytes of the records after the snapshot (11 §7).
  final int tailBytes;

  /// Over capacity, inside the grace allowance or past it (11 §13).
  final bool overQuota;
}

abstract interface class Hub {
  Future<AppendResult> append(HubEntry entry);

  /// null means `cursor_expired`.
  Future<HubPage?> read(int after, int limit);
  Future<HubStatus> status();
  Future<HubSnapshot?> getSnapshot();

  /// `ok` or `stale`.
  Future<String> putSnapshot(HubSnapshot snapshot, int compactThrough);

  /// `ok`, `changed` or `not_sole`.
  Future<String> deleteSpace(int expectLastSeq);
}

/// Thrown by [SyncIdentity.open] when the key for an epoch has not arrived
/// yet: reading stops before that record.
class MissingKey implements Exception {
  const MissingKey(this.message);
  final String message;
  @override
  String toString() => 'MissingKey: $message';
}

abstract interface class SyncIdentity {
  /// The member-chain device id; equals HubEntry.from for this device.
  String get device;

  /// The member-chain creator: the only device whose genesis parts count
  /// (11 §1).
  String creator();
  int epoch();
  String seal(int epoch, String ad, String plaintext);

  /// null when the body can never be opened (wrong key, tampered). Throws
  /// [MissingKey] when the key is not here yet.
  String? open(int epoch, String ad, String body);
  String sign(Json unsignedEntry);
  String signSnapshot(Json unsignedSnapshot);
  bool verify(HubEntry entry);

  /// Whether the chain holds [device]'s signing key (a current or removed
  /// member): a bad signature from it is permanently bad, not early.
  bool knows(String device);
  bool verifySnapshot(HubSnapshot snapshot);
}

/// 11 §8: counters reserved outside the ledger file, in non-migratable
/// storage next to the device key.
abstract interface class CounterStore {
  ({int n, int t})? read();
  void write(({int n, int t}) value);
}

class SyncOptions {
  const SyncOptions({
    required this.identity,
    required this.counters,
    required this.save,
    this.maxEntryBytes = 64 * 1024,
    this.owner = false,
    this.ownerNow,
    this.foldAt = 128,
    this.snapshotEvery = 512,
    this.snapshotBytes = 1024 * 1024,
    this.capacity = defaultCapacity,
    this.pageSize = 256,
  });

  final SyncIdentity identity;
  final CounterStore counters;
  final void Function(Json file) save;

  /// Hub single-record limit in bytes, measured on the signed record JSON
  /// (11 §1).
  final int maxEntryBytes;

  /// Background-work owner: writes the periodic snapshot (11 §7).
  final bool owner;

  /// Asked at each snapshot duty instead of [owner] when set: ownership
  /// can move while the ledger is open (S7).
  final bool Function()? ownerNow;
  bool get isOwner => ownerNow?.call() ?? owner;

  /// Fold `confirmed` into the checkpoint at this length (09 §7.1).
  final int foldAt;

  /// Periodic snapshot thresholds, in records and in bytes after the last
  /// snapshot.
  final int snapshotEvery;
  final int snapshotBytes;

  /// Space capacity on the hub; a single payload may use at most a quarter
  /// of it (11 §1).
  final int capacity;
  final int pageSize;
}

// ---- local file (11 §2) ----

const _erases = {'entry.forget', 'diary.delete'};

/// Own confirmed ops that leave compaction debt (11 §7).
const _owedTypes = {'entry.forget', 'diary.delete', 'diary.drop'};
const _reserve = 64;

/// An erase replay would accept: only those may blank anything early (11 §9).
bool _isErase(Json op) => _erases.contains(op['type']) && isValidOp(op);

T _clone<T>(T value) => jsonDecode(jsonEncode(value)) as T;
List<Json> _cloneList(List<Json> value) => [
  for (final item in jsonDecode(jsonEncode(value)) as List) item as Json,
];

int _bytes(Object? value) => utf8.encode(jsonEncode(value)).length;
bool _same(Object? a, Object? b) => jsonEncode(a) == jsonEncode(b);

/// Base64 size of [n] raw bytes.
int _b64Size(int n) => 4 * ((n + 2) ~/ 3);

/// 11 §13: the Space capacity on the hub unless the options say otherwise.
const defaultCapacity = 256 * 1024 * 1024;

/// 11 §1: whether a payload is over a quarter of the Space capacity, base64
/// encoded (refused at write time).
bool payloadTooLarge(Object? payload, {int capacity = defaultCapacity}) =>
    _b64Size(_bytes(payload)) > capacity / 4;

final _base64 = RegExp(
  r'^(?:[A-Za-z0-9+/]{4})*(?:[A-Za-z0-9+/]{2}==|[A-Za-z0-9+/]{3}=)?$',
);

/// Strict base64: canonical padding only, so every engine decodes the same
/// bytes.
Uint8List? _decodeBase64(String data) {
  if (!_base64.hasMatch(data)) return null;
  try {
    final raw = base64Decode(data);
    return base64Encode(raw) == data ? raw : null;
  } catch (_) {
    return null;
  }
}

List<Object?> _ranges(Json checkpoint, String device) =>
    ((checkpoint['seen'] as Map)[device] as List?) ?? const [];

int _opMaxN(Json checkpoint, String device) {
  final ranges = _ranges(checkpoint, device);
  return ranges.isEmpty ? 0 : ((ranges.last as List)[1] as num).toInt();
}

bool _inSeen(Json checkpoint, String device, int n) => _ranges(
  checkpoint,
  device,
).any((r) => n >= ((r as List)[0] as num) && n <= (r[1] as num));

(String, int) _splitId(String id) {
  final at = id.lastIndexOf(':');
  return (id.substring(0, at), int.parse(id.substring(at + 1)));
}

/// Ids of the envelope-valid ops in [ops].
Iterable<String> _validIds(Iterable<Object?> ops) sync* {
  for (final raw in ops) {
    final op = opEnvelope(raw);
    if (op != null) yield op['id'] as String;
  }
}

/// 11 §9: blank a forgotten entry's (or deleted day's) text inside a
/// checkpoint without applying the erase itself. The local `erased` table
/// keeps the hash of what it said (once per op that wrote it), so a `merge`
/// still compares with it.
Json preErase(Json checkpoint, Json op) {
  final body = op['body'] as Json;
  final next = _clone(checkpoint);
  final state = next['state'] as Json;
  final entries = state['entries'] as Json;
  final days = (state['diary'] as Json)['entries'] as Json;
  void record(String key, String id, Json item, String Function() hash) {
    final table = (next['erased'] ??= <String, dynamic>{}) as Json;
    final map = (table[key] ??= <String, dynamic>{}) as Json;
    if ((map[id] as Json?)?['op'] == item['op']) return;
    map[id] = <String, dynamic>{'op': item['op'], 'hash': hash()};
  }

  if (op['type'] == 'entry.forget' &&
      body['entry'] is String &&
      entries.containsKey(body['entry'])) {
    final entry = entries[body['entry']] as Json;
    record(
      'memory',
      body['entry'] as String,
      entry,
      () => erasedMemoryHash(entry['content']),
    );
    entry['content'] = <String, dynamic>{};
    entry['evidence'] = [
      for (final item in (entry['evidence'] as List).cast<Json>())
        {...item}..remove('quote'),
    ];
  } else if (op['type'] == 'diary.delete' &&
      body['day'] is String &&
      days.containsKey(body['day'])) {
    final day = days[body['day']] as Json;
    record(
      'diary',
      body['day'] as String,
      day,
      () => erasedDayHash(day['text'] as String),
    );
    day['text'] = '';
  }
  return next;
}

/// 11 §9: `erased` without the items the checkpoint no longer has as blanked
/// (their erase was folded in, or another op wrote them since): a checkpoint
/// with nothing left in it has no table.
Json _pruneErased(Json checkpoint) {
  final erased = checkpoint['erased'] as Json?;
  if (erased == null) return checkpoint;
  final state = checkpoint['state'] as Json;
  Json? keep(Object? map, Json items) {
    if (map == null) return null;
    final kept = <String, dynamic>{
      for (final e in (map as Json).entries)
        if ((items[e.key] as Json?)?['op'] == (e.value as Json)['op'])
          e.key: e.value,
    };
    return kept.isEmpty ? null : kept;
  }

  final memory = keep(erased['memory'], state['entries'] as Json);
  final days = keep(
    erased['diary'],
    (state['diary'] as Json)['entries'] as Json,
  );
  final next = withoutErased(checkpoint);
  if (memory == null && days == null) return next;
  return {
    ...next,
    'erased': {'memory': ?memory, 'diary': ?days},
  };
}

// ---- record plaintext (11 §1) ----

class _Plain {
  _Plain.ops(this.ops)
    : kind = 'ops',
      of = '',
      k = 0,
      total = 0,
      gen = 0,
      data = '';
  _Plain.part(this.of, this.k, this.total, this.gen, this.data)
    : kind = 'part',
      ops = const [];
  _Plain.cut()
    : kind = 'cut',
      ops = const [],
      of = '',
      k = 0,
      total = 0,
      gen = 0,
      data = '';
  final String kind;
  final List<Object?> ops;
  final String of;
  final int k;
  final int total;
  final int gen;
  final String data;
}

final _newer = _Plain.ops(const []);

/// A JSON number that is a safe integer, also when written as `2.0`, as TS
/// reads it; null otherwise.
int? _asInt(Object? value) {
  if (value is int) return value.abs() <= 9007199254740991 ? value : null;
  if (value is double && value == value.truncateToDouble()) {
    if (value.abs() <= 9007199254740991) return value.toInt();
  }
  return null;
}

/// [_newer] for a newer ledger format, null when unreadable.
_Plain? _parsePlain(String text) {
  Object? value;
  try {
    value = jsonDecode(text);
  } catch (_) {
    return null;
  }
  final ledger = value is Map ? _asInt(value['ledger']) : null;
  if (value is! Map || _asInt(value['v']) != 1 || ledger == null) return null;
  if (ledger > ledgerVersion) return _newer;
  if (value['kind'] == 'ops' && value['ops'] is List) {
    return _Plain.ops(value['ops'] as List);
  }
  if (value['kind'] == 'cut') return _Plain.cut();
  final k = _asInt(value['k']), total = _asInt(value['total']);
  final of = value['of'];
  if (value['kind'] == 'part' &&
      (of == 'op' || of == 'genesis') &&
      value['data'] is String &&
      k != null &&
      total != null &&
      k >= 1 &&
      k <= total) {
    final gen = of == 'genesis' ? _asInt(value['gen']) : 0;
    if (gen == null) return null;
    return _Plain.part(of as String, k, total, gen, value['data'] as String);
  }
  return null;
}

String _entryAd(Json e) =>
    '${e['space']}|${e['from']}|${e['epoch']}|${e['id']}';
String _snapshotAd(Json s, int k) =>
    '${s['space']}|${s['from']}|${s['epoch']}|snapshot-${s['snapshotSeq']}|$k';

/// A snapshot's unfinished group: well-formed records of one sender, fewer
/// than its total (11 §1).
bool _isOpenGroup(String space, Object? value) {
  if (value is! Map) return false;
  final from = value['from'], t = value['t'], of = value['of'];
  final total = value['total'], records = value['records'];
  if (from is! String ||
      t is! int ||
      t < 1 ||
      (of != 'op' && of != 'genesis') ||
      total is! int ||
      value['gen'] is! int ||
      records is! List ||
      records.isEmpty ||
      records.length >= total) {
    return false;
  }
  for (var index = 0; index < records.length; index += 1) {
    final record = records[index];
    if (record is! Map ||
        record['v'] != 1 ||
        record['space'] != space ||
        record['id'] != 'r-${t + index}' ||
        record['from'] != from ||
        record['epoch'] is! int ||
        record['body'] is! String ||
        record['sig'] is! String) {
      return false;
    }
  }
  return true;
}

// ---- reading the hub log (11 §1, §5) ----

/// Everything needed to turn hub records into the formal log, shared by the
/// ledger and the in-memory rebuild of §7.
class _Reader {
  _Reader({
    required this.space,
    required this.checkpoint,
    required this.confirmed,
    required this.open,
    required this.cursor,
    required this.started,
    required this.creator,
  });
  final String space;
  Json checkpoint;
  List<Json> confirmed;

  /// `{from, t, of, total, gen, records}`.
  List<Json> open;
  int cursor;

  /// True once the genesis phase is over (11 §1).
  bool started;
  final String creator;

  _Reader copy() => _Reader(
    space: space,
    checkpoint: _clone(checkpoint),
    confirmed: _cloneList(confirmed),
    open: _cloneList(open),
    cursor: cursor,
    started: started,
    creator: creator,
  );
}

class _Expanded {
  const _Expanded(this.ops, this.dupes);
  final List<Json> ops;
  final int dupes;
}

/// A later part whose group is gone (interrupted or cut): it is never read.
const _stray = _Expanded([], 0);

class _Stop implements Exception {
  const _Stop(this.why);
  final String why;
}

final _recordId = RegExp(r'^r-([1-9][0-9]*)$');

String? _decrypt(SyncIdentity identity, HubEntry entry) => identity.open(
  entry['epoch'] as int,
  _entryAd(entry),
  entry['body'] as String,
);

/// Feed one hub record into [reader]; null when it added no ops record.
/// Throws [_Stop] or [MissingKey] when the record cannot be read yet.
_Expanded? _feed(
  _Reader reader,
  SyncIdentity identity,
  int seq,
  HubEntry entry,
) {
  final result = _feedInner(reader, identity, entry);
  reader.cursor = seq;
  return result;
}

_Expanded? _feedInner(_Reader reader, SyncIdentity identity, HubEntry entry) {
  if (entry['space'] != reader.space || !identity.verify(entry)) return null;
  final match = _recordId.firstMatch(entry['id'] as String);
  final t = match == null ? 0 : int.parse(match.group(1)!);
  final plainText = _decrypt(identity, entry); // may throw MissingKey
  final plain = plainText == null || t == 0 ? null : _parsePlain(plainText);
  if (identical(plain, _newer)) throw const _Stop('newer');
  // Any other record from this sender interrupts its open group (11 §1).
  final from = entry['from'] as String;
  final group = reader.open.where((g) => g['from'] == from).firstOrNull;
  final continues =
      plain != null &&
      plain.kind == 'part' &&
      group != null &&
      plain.k > 1 &&
      (group['t'] as int) + (group['records'] as List).length == t &&
      (group['records'] as List).length + 1 == plain.k &&
      group['total'] == plain.total &&
      group['of'] == plain.of &&
      group['gen'] == plain.gen;
  if (group != null && !continues) {
    reader.open = [...reader.open.where((g) => !identical(g, group))];
  }
  if (plain == null) return null;
  final genesisPart = plain.kind == 'part' && plain.of == 'genesis';
  if (genesisPart && (reader.started || from != reader.creator)) return null;
  if (!genesisPart) reader.started = true;
  if (plain.kind == 'cut') {
    // 11 §1, §7: a cut ends every unfinished group, so a snapshot taken right
    // here carries none.
    reader.open = [];
    return null;
  }
  if (plain.kind == 'part') {
    Json current;
    if (continues) {
      current = group;
      (current['records'] as List).add(entry);
    } else if (plain.k == 1) {
      current = {
        'from': from,
        't': t,
        'of': plain.of,
        'total': plain.total,
        'gen': plain.gen,
        'records': [entry],
      };
      reader.open = [...reader.open, current];
    } else {
      return _stray;
    }
    final records = (current['records'] as List).cast<Json>();
    if (records.length < (current['total'] as int)) return null;
    reader.open = [...reader.open.where((g) => !identical(g, current))];
    // Each part is decoded on its own, then the bytes are joined (11 §1).
    final joined = BytesBuilder(copy: false);
    for (final record in records) {
      final text = _decrypt(identity, record);
      final part = text == null ? null : _parsePlain(text);
      if (part == null || identical(part, _newer) || part.kind != 'part') {
        return null;
      }
      final raw = _decodeBase64(part.data);
      if (raw == null) return null;
      joined.add(raw);
    }
    Object? payload;
    try {
      payload = jsonDecode(utf8.decode(joined.takeBytes()));
    } catch (_) {
      return null;
    }
    if (current['of'] == 'genesis') {
      final checkpoint = checkpointOf(reader.space, payload);
      if (checkpoint == null) return null;
      // 11 §9: `erased` is local only; one read from the hub says nothing.
      reader.checkpoint = withoutErased(checkpoint);
      reader.confirmed = [];
      return null;
    }
    return _accept(reader, from, [payload]);
  }
  return _accept(reader, from, plain.ops);
}

_Expanded _accept(_Reader reader, String from, List<Object?> ops) {
  final out = <Json>[];
  var dupes = 0;
  final taken = _validIds(reader.confirmed).toSet();
  for (final raw in ops) {
    if (raw is! Map || raw['device'] != from) continue;
    final op = opEnvelope(raw);
    // Only an envelope-valid op takes its id, as in replay (09 §3 step 2).
    if (op != null) {
      final id = op['id'] as String;
      // An envelope-valid duplicate is skipped by replay anyway: keep no copy
      // of its body (11 §5 step 2).
      if (taken.contains(id) ||
          _inSeen(reader.checkpoint, from, op['n'] as int)) {
        dupes += 1;
        continue;
      }
      taken.add(id);
    }
    out.add(op ?? Map<String, dynamic>.from(raw));
  }
  reader.confirmed = [...reader.confirmed, ...out];
  return _Expanded(out, dupes);
}

// ---- the ledger ----

class SyncLedger {
  SyncLedger._(this._file, this._options) {
    _reserved = _options.counters.read();
    final reserved = _reserved;
    if (reserved != null) {
      _file['n'] = _max(_file['n'] as int, reserved.n);
      _file['t'] = _max(_file['t'] as int, reserved.t);
    }
  }

  /// The v3 file (11 §2), as a JSON map.
  final Json _file;
  final SyncOptions _options;
  SyncIdentity get _identity => _options.identity;
  CounterStore get _counters => _options.counters;
  ({int n, int t})? _reserved;

  /// 11 §8: the hub's max t, held until the log has been read to the head.
  int? _recoverT;
  Json? _cached;
  Future<void>? _running;

  /// A Space created on this device (11 §2): writes are local until the
  /// first connection.
  static SyncLedger create(String space, SyncOptions options) {
    if (options.counters.read() == null) options.counters.write((n: 0, t: 0));
    return SyncLedger._(
      _blank(space, options.identity.device, 'none'),
      options,
    );
  }

  /// A device joining an existing Space: it starts from the hub (11 §6). No
  /// counter entry is made up here: this key may have written to the Space
  /// before (11 §8).
  static SyncLedger join(String space, SyncOptions options) =>
      SyncLedger._(_blank(space, options.identity.device, 'pre'), options);

  /// 11 §2 "upgrade from v2": an existing single-device ledger, its whole
  /// state folded into the checkpoint (seen keeps every old id), local only
  /// until the first connection sends it as the genesis.
  static SyncLedger adopt(
    String space,
    Json checkpoint,
    Map<String, dynamic> local,
    SyncOptions options,
  ) {
    if (options.counters.read() == null) options.counters.write((n: 0, t: 0));
    final file = _blank(space, options.identity.device, 'none');
    final next = _clone(checkpoint);
    (next['state'] as Json)['space'] = space;
    file['checkpoint'] = next;
    file['n'] = _opMaxN(next, options.identity.device);
    file['local'] = _clone(local);
    final ledger = SyncLedger._(file, options);
    ledger._save();
    return ledger;
  }

  static SyncLedger open(Json file, SyncOptions options) {
    final ledger = SyncLedger._(_clone(file), options);
    // 11 §8: a hub-connected file whose device id is not this key's was
    // copied here.
    final state = (file['genesis'] as Json)['state'];
    if (state != 'none' && file['device'] != options.identity.device) {
      ledger._file['broken'] = 'foreign_file';
    }
    return ledger;
  }

  static Json _blank(String space, String device, String state) => {
    'schema_version': 3,
    'space': space,
    'device': device,
    'n': 0,
    't': 0,
    'checkpoint': emptyCheckpoint(space),
    'cursor': 0,
    'genesis': {'state': state, 'gen': 0},
    'acked': 0,
    'confirmed': <Json>[],
    'pending': <Json>[],
    'outbox': <Json>[],
    'inflight': <String>[],
    'parted': <String>[],
    'uncertain': <String>[],
    'voided': <int>[],
    'owed': <Json>[],
    'open': <Json>[],
    'quota': false,
    'broken': null,
    'local': <String, dynamic>{},
  };

  // ---- typed views of the file ----

  String get _space => _file['space'] as String;
  String get _device => _file['device'] as String;
  Json get _checkpoint => _file['checkpoint'] as Json;
  set _checkpoint(Json value) => _file['checkpoint'] = value;
  List<Json> get _confirmed => (_file['confirmed'] as List).cast<Json>();
  set _confirmed(List<Json> value) => _file['confirmed'] = value;
  List<Json> get _pending => (_file['pending'] as List).cast<Json>();
  set _pending(List<Json> value) => _file['pending'] = value;
  List<Json> get _outbox => (_file['outbox'] as List).cast<Json>();
  set _outbox(List<Json> value) => _file['outbox'] = value;
  List<String> get _inflight => (_file['inflight'] as List).cast<String>();
  set _inflight(List<String> value) => _file['inflight'] = value;

  /// Multipart ops whose last part the hub accepted, not read back yet. A
  /// cut may still void them, so no later own op is sealed until they are
  /// read: own ops keep their n order (11 §4).
  List<String> get _parted =>
      ((_file['parted'] as List?) ?? const []).cast<String>();
  set _parted(List<String> value) => _file['parted'] = value;
  List<String> get _uncertain => (_file['uncertain'] as List).cast<String>();
  set _uncertain(List<String> value) => _file['uncertain'] = value;
  List<int> get _voided => (_file['voided'] as List).cast<int>();
  set _voided(List<int> value) => _file['voided'] = value;
  List<Json> get _owed => (_file['owed'] as List).cast<Json>();
  set _owed(List<Json> value) => _file['owed'] = value;
  List<Json> get _open => (_file['open'] as List).cast<Json>();
  String get _genesisState => (_file['genesis'] as Json)['state'] as String;
  int get _gen => (_file['genesis'] as Json)['gen'] as int;
  void _setGenesis(String state, [int? gen]) =>
      _file['genesis'] = {'state': state, 'gen': gen ?? _gen};

  Json snapshotFile() => _clone(_file);

  String? get broken => _file['broken'] as String?;

  /// 11 §10.1: whether the last pull read the hub to its head, every record
  /// opened (none stopped at a key not here yet or a newer version).
  bool get readToHead => _complete;
  bool _complete = false;

  bool get connected => _genesisState != 'none';

  /// Own ops or records not on the hub yet.
  bool get hasUnsent =>
      _pending.isNotEmpty ||
      _outbox.isNotEmpty ||
      (_genesisState != 'done' && _genesisState != 'pre');

  /// The Space's genesis has been sent (or read) and closed.
  bool get reachedGenesis => _genesisState == 'done';

  /// The n the next own op will get.
  int get nextN => (_file['n'] as int) + 1;

  /// This file's device id (the author of its own ops).
  String get device => _device;

  /// Space capacity on the hub: a single payload may use at most a quarter
  /// of it (11 §1).
  int get payloadCapacity => _options.capacity;

  Map<String, dynamic> get local => _file['local'] as Json;

  /// One file-local value (not synced); null removes it.
  void setLocal(String key, Object? value) {
    _setLocalValue(key, value);
    _save();
  }

  /// File-local values (null removes) in one save.
  void setLocalAll(Map<String, Object?> values) {
    for (final e in values.entries) {
      _setLocalValue(e.key, e.value);
    }
    _save();
  }

  void _setLocalValue(String key, Object? value) {
    final next = {...local};
    if (value == null) {
      next.remove(key);
    } else {
      next[key] = _clone(value);
    }
    _file['local'] = next;
  }

  /// The shown state with its seen ids, as a checkpoint.
  Json head() =>
      replayFrom(_space, replayFrom(_space, _checkpoint, _confirmed), _pending);

  /// 11 §2: the state shown = checkpoint, then confirmed, then pending.
  Json state() => _cached ??=
      replayFrom(
            _space,
            replayFrom(_space, _checkpoint, _confirmed),
            _pending,
          )['state']
          as Json;

  void _save() {
    _cached = null;
    _options.save(_clone(_file));
  }

  // ---- counters (11 §8) ----

  int _allocate(String kind) {
    var reserved = _reserved;
    if (reserved == null) {
      // 11 §8: a connected ledger whose counter entry is gone waits for the
      // hub's maxima.
      if (connected) throw StateError('counter_unknown');
      reserved = (n: _file['n'] as int, t: _file['t'] as int);
      _reserved = reserved;
      _counters.write(reserved);
    }
    final next = (_file[kind] as int) + 1;
    final limit = kind == 'n' ? reserved.n : reserved.t;
    if (next > limit) {
      final raised = next + _reserve - 1;
      reserved = kind == 'n'
          ? (n: raised, t: reserved.t)
          : (n: reserved.n, t: raised);
      _reserved = reserved;
      _counters.write(reserved);
    }
    _file[kind] = next;
    return next;
  }

  void _raiseCounters(int n, int t) {
    _file['n'] = _max(_file['n'] as int, n);
    _file['t'] = _max(_file['t'] as int, t);
    final floor = (
      n: _max(_reserved?.n ?? 0, _file['n'] as int),
      t: _max(_reserved?.t ?? 0, _file['t'] as int),
    );
    _reserved = floor;
    _counters.write(floor);
  }

  // ---- writing (11 §3) ----

  /// Append one op of this device. Erases also blank earlier text right away
  /// (11 §9).
  Json write({
    required String by,
    required String type,
    required Object? body,
    required String at,
  }) => writeAll([(by: by, type: type, body: body, at: at)]).single;

  /// Appends [drafts] in order and sets the file-local values in [local]
  /// (null removes) in one save: all of it or, when an op is refused, none of
  /// it (its numbers stay used). 11 §10.1: a join's merge and its pending mark
  /// go together.
  List<Json> writeAll(
    List<({String by, String type, Object? body, String at})> drafts, {
    Map<String, Object?> local = const {},
  }) {
    if (broken != null) throw StateError('broken:$broken');
    if (_genesisState == 'disabling') throw StateError('disabling');
    final before = _clone(_file);
    final ops = <Json>[];
    try {
      for (final d in drafts) {
        ops.add(_writeOne(by: d.by, type: d.type, body: d.body, at: d.at));
      }
    } catch (_) {
      final n = _file['n'];
      _file
        ..clear()
        ..addAll(before);
      _file['n'] = n;
      _save();
      rethrow;
    }
    for (final e in local.entries) {
      _setLocalValue(e.key, e.value);
    }
    _save();
    return ops;
  }

  Json _writeOne({
    required String by,
    required String type,
    required Object? body,
    required String at,
  }) {
    final n = _allocate('n');
    final device = _device;
    final op = <String, dynamic>{
      'id': '$device:$n',
      'device': device,
      'n': n,
      'at': at,
      'by': by,
      'type': type,
      'body': _clone(body),
    };
    // A malformed envelope could never be reconciled with its echo; the
    // number stays used.
    if (opEnvelope(op) == null) throw StateError('invalid_op');
    // 11 §1: refused at write time; the number stays used.
    if (_tooLarge(op)) throw StateError('payload_too_large');
    if (!connected) {
      final erase = _isErase(op);
      _confirmed = _redact([..._confirmed, op]);
      if (_confirmed.length >= _options.foldAt ||
          (erase && _hasCheckpointContent())) {
        _fold();
      }
    } else {
      _pending = [..._pending, op];
      if (_isErase(op)) _eraseNow();
    }
    return op;
  }

  /// 11 §1: a payload may use at most a quarter of the Space capacity,
  /// base64 encoded.
  bool _tooLarge(Object? payload) =>
      payloadTooLarge(payload, capacity: _options.capacity);

  List<Json> _redact(List<Json> ops) => redact(
    ops,
    base: _checkpoint,
  ).map((op) => Map<String, dynamic>.from(op as Map)).toList();

  bool _hasCheckpointContent() =>
      !_same(withoutErased(_checkpoint), emptyCheckpoint(_space));

  void _fold() {
    _checkpoint = replayFrom(_space, _checkpoint, _confirmed);
    _confirmed = [];
    _reErase();
  }

  /// Unconfirmed erases of this device, in n order.
  List<Json> _pendingErases() => _pending.where(_isErase).toList();

  /// 11 §9: keep checkpoint, confirmed and pending free of text that an
  /// unconfirmed erase removes.
  void _reErase() {
    _checkpoint = _pruneErased(_checkpoint);
    for (final op in _pendingErases()) {
      _checkpoint = preErase(_checkpoint, op);
    }
    final count = _confirmed.length;
    final all = _redact([..._confirmed, ..._pending]);
    _confirmed = all.sublist(0, count);
    _pending = all.sublist(count);
  }

  void _eraseNow() {
    final before = {for (final op in _pending) op['id']: jsonEncode(op)};
    _reErase();
    final changed = {
      for (final op in _pending)
        if (before[op['id']] != jsonEncode(op)) op['id'] as String,
    };
    if (_genesisState == 'sealed' || _genesisState == 'closing') {
      // 11 §9: abandon this generation; the next one carries the erased
      // checkpoint.
      if (_genesisState == 'sealed') {
        _outbox = [];
        _sealGenesis(_gen + 1);
      }
      return;
    }
    final hit = _outbox.indexWhere(
      (record) => (record['ops'] as List).any(changed.contains),
    );
    // Drop the bytes from the first affected record on: order within this
    // device must hold (11 §4).
    if (hit >= 0) _markUncertain(hit);
    // 11 §9: any own unfinished group may hold the erased text; drop them all
    // and rebuild later.
    final kept = [
      for (final group in _open)
        if (group['from'] != _identity.device) group,
    ];
    if (kept.length != _open.length) _file['rebuild'] = true;
    _file['open'] = kept;
  }

  /// 11 §1, §9: an own unfinished group whose next part was discarded is
  /// void (the next own record interrupts it), and it may hold erased text:
  /// drop it from this file now. Only discarded parts count: a next part
  /// missing from the outbox because the hub took it is still coming.
  void _pruneOwnOpen() {
    final voided = _voided.toSet();
    final kept = [
      for (final group in _open)
        if (group['from'] != _identity.device ||
            !voided.contains(
              (group['t'] as int) + (group['records'] as List).length,
            ))
          group,
    ];
    // A discarded part may still have landed (its answer was lost): rebuild
    // later (11 §9).
    if (kept.length != _open.length) _file['rebuild'] = true;
    _file['open'] = kept;
  }

  /// Set when an own unfinished group was dropped from this file (11 §9).
  /// Its last part may still have landed, so this file may differ from the
  /// formal log: no snapshot from it, and a resync once own erases are
  /// confirmed.
  bool get _rebuild => _file['rebuild'] == true;

  /// Remember discarded own part records (11 §9).
  void _void(Iterable<Json> records) {
    final voided = [..._voided];
    for (final record in records) {
      final t = record['t'] as int;
      if (record['kind'] == 'part' && !voided.contains(t)) voided.add(t);
    }
    _voided = voided;
  }

  /// Drop the outbox from [from] on; its ops may be on the hub already
  /// (11 §4, §9).
  void _markUncertain(int from) {
    final uncertain = [..._uncertain];
    for (final record in _outbox.sublist(from)) {
      for (final id in (record['ops'] as List).cast<String>()) {
        if (!uncertain.contains(id)) uncertain.add(id);
      }
    }
    _uncertain = uncertain;
    _void(_outbox.sublist(from));
    _outbox = _outbox.sublist(0, from);
    _pruneOwnOpen();
  }

  // ---- genesis (11 §1, §2) ----

  void _sealGenesis(int gen) {
    // 11 §9: the genesis is the Space's checkpoint as sent, blanked items and
    // all: nothing compares by hash after it.
    _checkpoint = withoutErased(_checkpoint);
    final text = jsonEncode(_checkpoint);
    _setGenesis('sealed', gen);
    _outbox = [
      for (final record in _sealParts('genesis', text, gen))
        {...record, 'kind': 'genesis'},
    ];
  }

  void _startGenesis() {
    _checkpoint = replayFrom(_space, _checkpoint, _confirmed);
    _confirmed = [];
    final device = _identity.device;
    if (_device != device) {
      _file['device'] = device;
      _file['n'] = 0;
    }
    _raiseCounters(_opMaxN(_checkpoint, device), 0);
    _sealGenesis(_gen + 1);
  }

  bool _startGenesisChecked() {
    if (_tooLarge(replayFrom(_space, _checkpoint, _confirmed))) {
      _breakFor('payload_too_large');
      return false;
    }
    _startGenesis();
    return true;
  }

  // ---- sealing (11 §1, §4) ----

  HubEntry _entry(int t, Json plain) {
    final epoch = _identity.epoch();
    final base = <String, dynamic>{
      'v': 1,
      'space': _space,
      'id': 'r-$t',
      'from': _identity.device,
      'epoch': epoch,
      'body': '',
    };
    base['body'] = _identity.seal(epoch, _entryAd(base), jsonEncode(plain));
    return {...base, 'sig': _identity.sign(base)};
  }

  Json _partPlain(String of, int k, int total, int gen, String data) => {
    'v': 1,
    'ledger': ledgerVersion,
    'kind': 'part',
    'of': of,
    'k': k,
    'total': total,
    'data': data,
    if (of == 'genesis') 'gen': gen,
  };

  /// 11 §1: split the UTF-8 bytes of [text]; each part carries its own
  /// base64 chunk.
  List<Json> _sealParts(String of, String text, int gen) {
    final raw = utf8.encode(text);
    String piece(int k, int size) => base64Encode(
      raw.sublist(_min((k - 1) * size, raw.length), _min(k * size, raw.length)),
    );
    // Find a chunk size whose signed records fit; base64 needs no JSON
    // escaping, so this converges fast.
    var chunk = _max(192, _options.maxEntryBytes ~/ 3);
    for (;;) {
      final total = _max(1, (raw.length / chunk).ceil());
      final probe = _entry(
        (_file['t'] as int) + total,
        _partPlain(of, total, total, gen, piece(1, chunk)),
      );
      if (_bytes(probe) <= _options.maxEntryBytes) break;
      chunk = (chunk * 0.8).floor();
      if (chunk < 48) throw StateError('entry_limit_too_small');
    }
    final total = _max(1, (raw.length / chunk).ceil());
    return [
      for (var k = 1; k <= total; k += 1)
        () {
          final t = _allocate('t');
          return <String, dynamic>{
            't': t,
            'entry': _entry(t, _partPlain(of, k, total, gen, piece(k, chunk))),
            'ops': <String>[],
            'kind': 'part',
          };
        }(),
    ];
  }

  Json _opsPlain(List<Json> ops) => {
    'v': 1,
    'ledger': ledgerVersion,
    'kind': 'ops',
    'ops': ops,
  };

  bool _sealNext() {
    // A multipart op not read back yet may still be cut and resent: nothing
    // of this device may overtake it.
    if (_parted.isNotEmpty) return false;
    final blocked = {..._inflight, ..._uncertain};
    var candidates = _pending
        .where((op) => !blocked.contains(op['id']))
        .toList();
    if (candidates.isEmpty) return false;
    if (_file['quota'] == true) {
      final erases = _pendingErases();
      if (erases.isEmpty) return false;
      final limit = erases.first['n'] as int;
      candidates = candidates.where((op) => (op['n'] as int) <= limit).toList();
      if (candidates.isEmpty) return false;
    }
    bool fits(int count) =>
        _bytes(
          _entry(
            (_file['t'] as int) + 1,
            _opsPlain(candidates.sublist(0, count)),
          ),
        ) <=
        _options.maxEntryBytes;
    // Largest prefix that fits: exponential probe, then binary search.
    var lo = 0, hi = 1;
    while (hi <= candidates.length && fits(hi)) {
      lo = hi;
      hi *= 2;
    }
    hi = _min(hi, candidates.length + 1);
    while (hi - lo > 1) {
      final mid = (lo + hi) >> 1;
      if (fits(mid)) {
        lo = mid;
      } else {
        hi = mid;
      }
    }
    final batch = candidates.sublist(0, lo);
    if (batch.isEmpty) {
      final op = candidates.first;
      _outbox = [
        ..._outbox,
        for (final record in _sealParts('op', jsonEncode(op), 0))
          {
            ...record,
            'ops': [op['id']],
          },
      ];
      return true;
    }
    final t = _allocate('t');
    _outbox = [
      ..._outbox,
      {
        't': t,
        'entry': _entry(t, _opsPlain(batch)),
        'ops': [for (final op in batch) op['id']],
        'kind': 'ops',
      },
    ];
    return true;
  }

  // ---- one sync step ----

  /// Run one round against the hub: finish a pending disable, start genesis,
  /// pull, send what is due, and write a snapshot when owed. Network errors
  /// propagate; the file is only saved at consistent points. One round runs
  /// at a time; writes may still land while a round waits on the network.
  Future<void> sync(Hub hub) => _exclusive(() => _round(hub));

  /// 11 §5 on its own: read to the hub head. Waits for a running round
  /// first.
  Future<void> pull(Hub hub) => _exclusive(() => _pullInner(hub));

  /// One network task at a time, so no stale read overwrites newer state;
  /// writes may still land meanwhile.
  Future<void> _exclusive(Future<void> Function() task) async {
    while (_running != null) {
      try {
        await _running;
      } catch (_) {
        // the earlier task's caller sees its error
      }
    }
    late final Future<void> run;
    run = task().whenComplete(() {
      if (identical(_running, run)) _running = null;
    });
    _running = run;
    return run;
  }

  Future<void> _round(Hub hub) async {
    if (broken != null) return;
    final state = _genesisState;
    if (state == 'disabling') return _finishDisable(hub);
    if (state == 'none') {
      final status = await hub.status();
      final snapshot = await hub.getSnapshot();
      if (status.lastSeq != 0 || snapshot != null) {
        _file['broken'] = 'hub_not_empty';
        _save();
        return;
      }
      if (!_startGenesisChecked()) return;
      _save();
    }
    if (_genesisState == 'sealed' || _genesisState == 'closing') {
      // 11 §8: a hub that lost acknowledged genesis records was reset.
      final status = await hub.status();
      final hubT = status.maxT[_identity.device] ?? 0;
      if (hubT < (_file['acked'] as int)) {
        _breakFor('hub_reset');
        return;
      }
      if (_reserved == null) {
        // 11 §8: during genesis the hub holds only the creator's genesis, so
        // both maxima are known now.
        var ownN = _opMaxN(_checkpoint, _device);
        for (final op in _pending) {
          ownN = _max(ownN, op['n'] as int);
        }
        _raiseCounters(ownN, hubT);
        _save();
      }
      await _sendGenesis(hub);
      return;
    }
    await _checkCounters(hub);
    if (broken != null) return;
    await _pullInner(hub);
    if (broken != null) return;
    // 11 §9: a dropped own group is settled once own erases are confirmed:
    // read the formal log again.
    if (_rebuild && _pendingErases().isEmpty) await _resync(hub);
    if (broken != null) return;
    await _send(hub);
    await _snapshotDuty(hub);
  }

  Future<void> _sendGenesis(Hub hub) async {
    while (_outbox.isNotEmpty) {
      var record = _outbox.first;
      if ((record['entry'] as Json)['epoch'] != _identity.epoch()) {
        // 11 §4: reseal under the new key; an abandoned generation is
        // compacted later (§7).
        if (_genesisState == 'sealed') {
          _sealGenesis(_gen + 1);
        } else {
          _outbox = [_closeRecord()];
        }
        _save();
        record = _outbox.first;
      }
      final result = await hub.append(record['entry'] as Json);
      if (!result.stored) {
        if (result.status == 'conflict') _breakFor('t_conflict');
        return;
      }
      _file['acked'] = _max(_file['acked'] as int, record['t'] as int);
      // A write during the wait may have replaced the queue: the answer then
      // belongs to an abandoned record.
      if (_outbox.isEmpty || !identical(_outbox.first, record)) {
        _save();
        continue;
      }
      _outbox = _outbox.sublist(1);
      if (record['kind'] == 'close') {
        _setGenesis('done');
        _file['cursor'] = result.seq;
        if (_gen > 1) {
          _owed = [
            ..._owed,
            {'seq': result.seq},
          ];
        }
      } else if (_outbox.isEmpty) {
        _setGenesis('closing');
        _outbox = [_closeRecord()];
      }
      _save();
    }
  }

  Json _closeRecord() {
    final t = _allocate('t');
    return {
      't': t,
      'entry': _entry(t, _opsPlain(const [])),
      'ops': <String>[],
      'kind': 'close',
    };
  }

  void _breakFor(String why) {
    _file['broken'] = why;
    _save();
  }

  /// 11 §8: counters known, not behind the hub.
  Future<void> _checkCounters(Hub hub) async {
    final status = await hub.status();
    if (status.lastSeq < (_file['cursor'] as int)) {
      _breakFor('hub_reset');
      return;
    }
    if (_file['quota'] != status.overQuota) {
      // 11 §4: compaction (by anyone) can lift the limit.
      _file['quota'] = status.overQuota;
      _save();
    }
    final hubT = status.maxT[_identity.device] ?? 0;
    if (_reserved == null) {
      // Allocation stays locked until the log has been read to the head
      // (11 §8).
      _recoverT = hubT;
      return;
    }
    if (hubT > (_file['t'] as int)) {
      // Both stores lost track: discard local state and start again from
      // the hub.
      _pending = [];
      _outbox = [];
      _inflight = [];
      _parted = [];
      _uncertain = [];
      _raiseCounters(0, hubT);
      await _resync(hub);
    }
  }

  _Reader _reader() => _Reader(
    space: _space,
    checkpoint: _checkpoint,
    confirmed: _confirmed,
    open: _open,
    cursor: _file['cursor'] as int,
    started: _genesisState != 'pre',
    creator: _identity.creator(),
  );

  Future<void> _resync(Hub hub) async {
    _checkpoint = emptyCheckpoint(_space);
    _confirmed = [];
    _file['open'] = <Json>[];
    _file['cursor'] = 0;
    _voided = [];
    _file['rebuild'] = false;
    _setGenesis('pre');
    _save();
    await _pullInner(hub, checkErases: false);
  }

  /// 11 §5: read to the hub head, reconcile, re-erase, fold, save once.
  Future<void> _pullInner(
    Hub hub, {
    bool checkErases = true,
    int? until,
  }) async {
    _complete = false;
    final reader = _reader().copy();
    final mine = {for (final op in _pending) op['id']};
    final owedNew = <Json>[];
    var failedErase = false, erased = false, reachedHead = false;
    _Reader? installed;
    try {
      for (;;) {
        final page = await hub.read(
          reader.cursor,
          until == null
              ? _options.pageSize
              : _min(_options.pageSize, until - reader.cursor),
        );
        if (page == null) {
          final snap = await _loadSnapshot(hub);
          if (snap == null) return;
          // The cursor expired, so the hub compacted past it: a snapshot not
          // past it is an old one replayed to roll this device back (11 §8).
          if (snap.cursor <= reader.cursor) {
            _breakFor('hub_reset');
            return;
          }
          reader
            ..checkpoint = snap.checkpoint
            ..confirmed = snap.confirmed
            ..open = snap.open
            ..cursor = snap.cursor
            ..started = snap.started;
          installed = snap.copy();
          // A newer snapshot already passed the bound: the caller sees the
          // cursor moved past it.
          if (until != null && reader.cursor >= until) break;
          continue;
        }
        if (page.lastSeq < reader.cursor) {
          _breakFor('hub_reset');
          return;
        }
        for (final (:seq, :entry) in page.entries) {
          // Hub sequences only grow: one not past the cursor is a replay
          // that would move it back (11 §8).
          if (seq <= reader.cursor) {
            _breakFor('hub_reset');
            return;
          }
          final before = reader.confirmed.length;
          final result = _feed(reader, _identity, seq, entry);
          if (identical(result, _stray)) {
            // 11 §7: an own part that will never be read may carry erased
            // text: compact it away.
            if (entry['from'] == _identity.device) owedNew.add({'seq': seq});
            continue;
          }
          if (result == null) continue;
          // 11 §7: a duplicate of an own op may carry text erased since:
          // compact it away.
          if (entry['from'] == _identity.device && result.dupes > 0) {
            owedNew.add({'seq': seq});
          }
          if (result.ops.any(
            (op) => _erases.contains(op['type']) || op['type'] == 'diary.drop',
          )) {
            erased = true;
          }
          for (var index = 0; index < result.ops.length; index += 1) {
            final op = result.ops[index];
            if (op['device'] != _identity.device ||
                !mine.contains(op['id']) ||
                !_owedTypes.contains(op['type'])) {
              continue;
            }
            if (checkErases &&
                _isErase(op) &&
                !_effective(reader, before + index)) {
              failedErase = true;
            }
            owedNew.add({'seq': seq, 'id': op['id']});
          }
        }
        if (until != null && reader.cursor >= until) break;
        if (!page.hasMore) {
          reachedHead = true;
          break;
        }
      }
    } on MissingKey {
      // Keep what was read before the record that cannot be opened yet.
    } on _Stop {
      // Same for a record of a newer ledger format.
    }
    if (failedErase) {
      // 11 §9: the local checkpoint no longer matches the formal log; start
      // over from the hub.
      await _resync(hub);
      return;
    }
    _checkpoint = reader.checkpoint;
    _confirmed = reader.confirmed;
    _file['open'] = reader.open;
    _file['cursor'] = reader.cursor;
    if (reader.started && _genesisState == 'pre') _setGenesis('done');
    if (installed != null) _reconcileSeen(installed.checkpoint);
    // Reconcile own ops that came back (11 §5 step 3).
    final confirmedIds = _validIds(_confirmed).toSet();
    _dropPending((id) {
      if (confirmedIds.contains(id)) return true;
      final (device, n) = _splitId(id);
      return _inSeen(_checkpoint, device, n);
    });
    _owed = [..._owed, ...owedNew];
    _complete = reachedHead;
    if (reachedHead) {
      _uncertain = [];
      // Every accepted own record has been read now: an op still unread was
      // in a group that was cut.
      _inflight = [];
      _parted = [];
      _dropCutParts();
    }
    // Own n may lag the formal log after a resync (11 §2, §8).
    var ownMax = _opMaxN(_checkpoint, _device);
    for (final raw in _confirmed) {
      final op = opEnvelope(raw);
      if (op != null && op['device'] == _device) {
        ownMax = _max(ownMax, op['n'] as int);
      }
    }
    if (_reserved == null) {
      // 11 §8: both maxima are known only once the log has been read to the
      // head.
      final recoverT = _recoverT;
      if (reachedHead && recoverT != null) {
        _raiseCounters(ownMax, recoverT);
        _recoverT = null;
      }
    } else if (ownMax > (_file['n'] as int)) {
      _raiseCounters(ownMax, 0);
    }
    // 09 §7.1 / 11 §9: an erase that arrived must not leave its text inside
    // a non-empty checkpoint.
    if (_confirmed.length >= _options.foldAt ||
        (erased && _hasCheckpointContent())) {
      _fold();
    } else {
      _reErase();
    }
    _pruneOwnOpen();
    // At the head every discarded part that reached the hub has been read
    // and its group pruned.
    if (reachedHead) _voided = [];
    _save();
  }

  /// 11 §7: at the head every own record sent so far has been read. If the
  /// next queued record continues a group that is no longer open, the group
  /// was cut: discard the rest and reseal the whole op later.
  void _dropCutParts() {
    final index = _outbox.indexWhere((record) => record['kind'] == 'part');
    if (index < 0) return;
    final record = _outbox[index];
    var k = 1;
    try {
      final text = _decrypt(_identity, record['entry'] as Json);
      final plain = text == null ? null : _parsePlain(text);
      if (plain != null && plain.kind == 'part') k = plain.k;
    } on MissingKey {
      return;
    }
    if (k == 1) return;
    final t = record['t'] as int;
    final open = _open.any(
      (group) =>
          group['from'] == _identity.device &&
          (group['t'] as int) + (group['records'] as List).length == t,
    );
    if (!open) _markUncertain(index);
  }

  void _reconcileSeen(Json checkpoint) {
    // 11 §6 step 2: pending ops the snapshot already contains are confirmed.
    _dropPending((id) {
      final (device, n) = _splitId(id);
      return _inSeen(checkpoint, device, n);
    });
  }

  void _dropPending(bool Function(String id) gone) {
    final removed = {
      for (final op in _pending)
        if (gone(op['id'] as String)) op['id'] as String,
    };
    if (removed.isEmpty) return;
    _pending = _pending.where((op) => !removed.contains(op['id'])).toList();
    _inflight = _inflight.where((id) => !removed.contains(id)).toList();
    _parted = _parted.where((id) => !removed.contains(id)).toList();
    final uncertain = _uncertain.where((id) => !removed.contains(id)).toList();
    // A sealed record holding a confirmed op was delivered: drop it; its
    // other ops may be on the hub too.
    final hit = _outbox.indexWhere(
      (record) => (record['ops'] as List).any(removed.contains),
    );
    if (hit >= 0) {
      for (final record in _outbox.sublist(hit)) {
        for (final id in (record['ops'] as List).cast<String>()) {
          if (!removed.contains(id) && !uncertain.contains(id)) {
            uncertain.add(id);
          }
        }
      }
      _void(_outbox.sublist(hit));
      _outbox = _outbox.sublist(0, hit);
    }
    _uncertain = uncertain;
  }

  /// Did the op at [index] of reader.confirmed take effect (first
  /// occurrence, not refused)?
  bool _effective(_Reader reader, int index) {
    final head = replayFrom(
      _space,
      reader.checkpoint,
      reader.confirmed.sublist(0, index),
    );
    final op = reader.confirmed[index];
    if (_inSeen(head, op['device'] as String, op['n'] as int)) return false;
    final next = replayFrom(_space, head, [op]);
    return (next['state'] as Json)['dropped'] ==
        (head['state'] as Json)['dropped'];
  }

  Future<_Reader?> _loadSnapshot(Hub hub) async {
    final snapshot = await hub.getSnapshot();
    if (snapshot == null ||
        snapshot['space'] != _space ||
        !_identity.verifySnapshot(snapshot)) {
      return null;
    }
    final text = StringBuffer();
    final parts = (snapshot['parts'] as List).cast<String>();
    for (var k = 0; k < parts.length; k += 1) {
      final plain = _identity.open(
        snapshot['epoch'] as int,
        _snapshotAd(snapshot, k + 1),
        parts[k],
      );
      if (plain == null) return null;
      text.write(plain);
    }
    Object? value;
    try {
      value = jsonDecode(text.toString());
    } catch (_) {
      return null;
    }
    final ledger = value is Map ? _asInt(value['ledger']) : null;
    if (value is! Map || _asInt(value['v']) != 1 || ledger == null) {
      return null;
    }
    if (ledger > ledgerVersion) throw const _Stop('newer');
    final checkpoint = checkpointOf(_space, value['checkpoint']);
    final open = value['open'];
    if (_asInt(value['seq']) != snapshot['snapshotSeq'] ||
        checkpoint == null ||
        open is! List ||
        !open.every((group) => _isOpenGroup(_space, group))) {
      return null;
    }
    return _Reader(
      space: _space,
      checkpoint: withoutErased(checkpoint),
      confirmed: [],
      open: [for (final group in open) Map<String, dynamic>.from(group as Map)],
      cursor: snapshot['snapshotSeq'] as int,
      started: true,
      creator: _identity.creator(),
    );
  }

  // ---- sending (11 §4) ----

  Future<void> _send(Hub hub) async {
    if (_genesisState != 'done') return;
    for (;;) {
      if (_outbox.isEmpty) {
        if (_uncertain.isNotEmpty || !_sealNext()) return;
        _save();
      }
      final record = _outbox.first;
      if ((record['entry'] as Json)['epoch'] != _identity.epoch()) {
        // 11 §4: reseal under the new key once possibly delivered ops are
        // reconciled.
        _markUncertain(0);
        _save();
        return;
      }
      final result = await hub.append(record['entry'] as Json);
      if (result.stored || result.status == 'compacted') {
        _file['quota'] = result.stored && result.overQuota;
        // A write during the wait may have dropped this record; its ops are
        // then uncertain already.
        if (_outbox.isNotEmpty && identical(_outbox.first, record)) {
          _outbox = _outbox.sublist(1);
          // A multipart op is in flight only once its last part is accepted.
          final inflight = [..._inflight], parted = [..._parted];
          for (final id in (record['ops'] as List).cast<String>()) {
            if (inflight.contains(id) ||
                _outbox.any((other) => (other['ops'] as List).contains(id))) {
              continue;
            }
            inflight.add(id);
            if (record['kind'] == 'part') parted.add(id);
          }
          _inflight = inflight;
          _parted = parted;
        }
        _save();
        continue;
      }
      if (result.status == 'conflict') {
        _breakFor('t_conflict');
        return;
      }
      if (result.status == 'capacity') {
        _file['quota'] = true;
        _save();
        if (_pendingErases().isNotEmpty) await _emergencyCompact(hub);
        return;
      }
      return; // rate limited: try again later
    }
  }

  // ---- snapshots (11 §7) ----

  Future<void> _snapshotDuty(Hub hub) async {
    if (_genesisState != 'done' || _pendingErases().isNotEmpty || _rebuild) {
      return;
    }
    final status = await hub.status();
    _settleOwed(status);
    final due =
        _owed.isNotEmpty ||
        (_options.isOwner &&
            (status.lastSeq - status.snapshotSeq > _options.snapshotEvery ||
                status.tailBytes > _options.snapshotBytes));
    if (!due) return;
    await _pullInner(hub);
    if (broken != null || _pendingErases().isNotEmpty) return;
    if (_open.isNotEmpty) {
      // 11 §7: a snapshot never carries an unfinished group; cut them all,
      // read up to the cut, snapshot there.
      final cut = await _sendCut(hub);
      if (cut == null) return;
      await _pullInner(hub, until: cut);
      if (broken != null ||
          _pendingErases().isNotEmpty ||
          _file['cursor'] != cut ||
          _open.isNotEmpty) {
        return;
      }
    }
    _fold();
    _save();
    await _putSnapshot(hub, _checkpoint, const [], _file['cursor'] as int);
    _settleOwed(await hub.status());
    _save();
  }

  /// Append a cut record (11 §1); its hub sequence, or null when it cannot
  /// go out now.
  Future<int?> _sendCut(Hub hub) async {
    // Own records keep their order: only cut behind an empty outbox.
    if (_outbox.isNotEmpty) return null;
    final t = _allocate('t');
    final record = <String, dynamic>{
      't': t,
      'entry': _entry(t, {'v': 1, 'ledger': ledgerVersion, 'kind': 'cut'}),
      'ops': <String>[],
      'kind': 'cut',
    };
    _outbox = [..._outbox, record];
    _save();
    final result = await hub.append(record['entry'] as Json);
    if (result.status == 'conflict') {
      _breakFor('t_conflict');
      return null;
    }
    if (result.status == 'capacity') {
      // No room even for a cut: take it back (it never landed) and compact
      // what can be compacted (11 §7).
      if (_outbox.isNotEmpty && identical(_outbox.first, record)) {
        _outbox = _outbox.sublist(1);
      }
      _file['quota'] = true;
      _save();
      await _emergencyCompact(hub);
      return null;
    }
    if (!result.stored) return null;
    if (_outbox.isNotEmpty && identical(_outbox.first, record)) {
      _outbox = _outbox.sublist(1);
    }
    _save();
    return result.seq;
  }

  void _settleOwed(HubStatus status) {
    _owed = _owed.where((item) {
      final seq = item['seq'] as int;
      return !(status.snapshotSeq >= seq && status.floorSeq >= seq);
    }).toList();
  }

  Future<String> _putSnapshot(
    Hub hub,
    Json checkpoint,
    List<Json> open,
    int cursor,
  ) {
    final text = jsonEncode({
      'v': 1,
      'ledger': ledgerVersion,
      'seq': cursor,
      'checkpoint': withoutErased(checkpoint),
      'open': open,
    });
    final epoch = _identity.epoch();
    final head = <String, dynamic>{
      'v': 1,
      'space': _space,
      'snapshotSeq': cursor,
      'from': _identity.device,
      'epoch': epoch,
    };
    // Cut the UTF-8 bytes on code point boundaries; every sealed part must
    // fit the hub's record limit.
    final raw = utf8.encode(text);
    var size = _max(1024, _options.maxEntryBytes ~/ 2);
    final parts = <String>[];
    var start = 0;
    do {
      for (;;) {
        var end = _min(start + size, raw.length);
        while (end < raw.length &&
            end > start + 1 &&
            (raw[end] & 0xc0) == 0x80) {
          end -= 1;
        }
        final sealed = _identity.seal(
          epoch,
          _snapshotAd(head, parts.length + 1),
          utf8.decode(raw.sublist(start, end)),
        );
        if (sealed.length <= _options.maxEntryBytes) {
          parts.add(sealed);
          start = end;
          break;
        }
        size = (size * 0.8).floor();
        if (size < 64) throw StateError('entry_limit_too_small');
      }
    } while (start < raw.length);
    final unsigned = {...head, 'parts': parts};
    return hub.putSnapshot({
      ...unsigned,
      'sig': _identity.signSnapshot(unsigned),
    }, cursor);
  }

  /// 11 §7: over quota with an erase stuck behind: rebuild the formal
  /// checkpoint in memory, snapshot it, compact.
  Future<void> _emergencyCompact(Hub hub) async {
    // No record can be appended now, so no cut: snapshot at the last point
    // where no group was unfinished.
    Future<({_Reader reader, int clean})?> rebuild(int? until) async {
      var reader = _Reader(
        space: _space,
        checkpoint: emptyCheckpoint(_space),
        confirmed: [],
        open: [],
        cursor: 0,
        started: false,
        creator: _identity.creator(),
      );
      var clean = 0;
      while (until == null || reader.cursor < until) {
        final page = await hub.read(
          reader.cursor,
          until == null
              ? _options.pageSize
              : _min(_options.pageSize, until - reader.cursor),
        );
        if (page == null) {
          final snap = await _loadSnapshot(hub);
          if (snap == null ||
              snap.open.isNotEmpty ||
              snap.cursor <= reader.cursor) {
            return null;
          }
          reader = snap;
          clean = snap.cursor;
          continue;
        }
        for (final (:seq, :entry) in page.entries) {
          if (until != null && seq > until) break;
          if (seq <= reader.cursor) return null;
          _feed(reader, _identity, seq, entry);
          if (reader.open.isEmpty) clean = seq;
        }
        if (!page.hasMore) break;
      }
      return (reader: reader, clean: clean);
    }

    final scan = await rebuild(null);
    if (scan == null || scan.clean == 0) return;
    final at = scan.clean == scan.reader.cursor
        ? scan
        : await rebuild(scan.clean);
    if (at == null ||
        at.reader.cursor != scan.clean ||
        at.reader.open.isNotEmpty) {
      return;
    }
    final checkpoint = replayFrom(
      _space,
      at.reader.checkpoint,
      at.reader.confirmed,
    );
    await _putSnapshot(hub, checkpoint, const [], at.reader.cursor);
    // Nothing of the rebuilt plaintext is kept.
  }

  // ---- disabling sync (11 §2) ----

  void disable() {
    if (_genesisState != 'done') throw StateError('not_connected');
    _setGenesis('disabling');
    _save();
  }

  Future<void> _finishDisable(Hub hub) async {
    // The delete is conditional on the cursor and idempotent, so it is tried
    // first: a lost answer must not leave the device reading an emptied hub.
    // The file stays 'disabling' throughout.
    var result = await hub.deleteSpace(_file['cursor'] as int);
    if (result == 'changed') {
      // Newer records (own echoes or another device's writes): read them so
      // none is lost, then retry once.
      await _pullInner(hub);
      if (broken != null) return;
      result = await hub.deleteSpace(_file['cursor'] as int);
      if (result == 'changed') return;
    }
    if (result == 'not_sole') {
      _setGenesis('done');
      _save();
      return;
    }
    _confirmed = [..._confirmed, ..._pending];
    _pending = [];
    _outbox = [];
    _inflight = [];
    _parted = [];
    _uncertain = [];
    _voided = [];
    _owed = [];
    _file['open'] = <Json>[];
    _file['cursor'] = 0;
    _file['acked'] = 0;
    _file['quota'] = false;
    _setGenesis('none');
    _save();
  }
}

int _max(int a, int b) => a > b ? a : b;
int _min(int a, int b) => a < b ? a : b;
