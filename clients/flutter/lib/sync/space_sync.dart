import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show AppLifecycleState, WidgetsBinding;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../ledger/ledger.dart';
import '../ledger/sync.dart';
import '../space/push_client.dart';
import 'background_owner.dart';
import 'device_calls.dart';
import 'device_identity.dart';
import 'hub_client.dart';
import 'live_channel.dart';
import 'member_chain.dart';
import 'owner_prefs.dart';
import 'op_log.dart';
import 'sync_crypto.dart';
import 'task_mode.dart';
import '../telemetry/telemetry.dart';

// One Space's link to its hub (11, 12): the device's keys, the member chain,
// the content keys, and the sync rounds of its logs. Holds no ledger state of
// its own: the ledger file is the engine's.

/// The hub a new Space uses unless the user enters another: deployment
/// configuration, empty in public source.
final configuredHub = const String.fromEnvironment(
  'NOVA_HUB_URL',
).trim().replaceFirst(RegExp(r'/+$'), '');

/// Where a binding is kept: the device keychain, this device only.
abstract interface class BindingStore {
  Future<String?> read(String key);
  Future<void> write(String key, String? value);
}

class KeychainBindingStore implements BindingStore {
  const KeychainBindingStore();
  static const _storage = FlutterSecureStorage(
    iOptions: IOSOptions(
      accessibility: KeychainAccessibility.unlocked_this_device,
    ),
  );
  @override
  Future<String?> read(String key) => _storage.read(key: key);
  @override
  Future<void> write(String key, String? value) => value == null
      ? _storage.delete(key: key)
      : _storage.write(key: key, value: value);
}

/// What a QR code carries for a new device (12 §1.3).
class JoinInvitation {
  const JoinInvitation({
    required this.hub,
    required this.space,
    required this.id,
    required this.secret,
  });
  final String hub, space, id, secret;

  String encode() => jsonEncode({
    'v': 1,
    'hub': hub,
    'space': space,
    'id': id,
    'secret': secret,
  });

  static JoinInvitation? decode(String text) {
    try {
      final v = jsonDecode(text);
      if (v is! Map || v['v'] != 1) return null;
      return JoinInvitation(
        hub: v['hub'] as String,
        space: v['space'] as String,
        id: v['id'] as String,
        secret: v['secret'] as String,
      );
    } catch (_) {
      return null;
    }
  }
}

/// 12 §1.3: both ends compute six digits from the invitation secret and the
/// new device's public keys; the hub never compares them.
String joinCode(String secret, Json signingPublic, Json encryptionPublic) {
  final digest = sha256b64u(
    utf8.encode(
      '$secret|${signingPublic['x']}|${encryptionPublic['x']}|${encryptionPublic['y']}',
    ),
  );
  final n = unb64u(digest).take(4).fold<int>(0, (a, b) => (a << 8) | b);
  return (n % 1000000).toString().padLeft(6, '0');
}

class _FileCounters implements CounterStore {
  _FileCounters(this.file);
  final File file;
  @override
  ({int n, int t})? read() {
    try {
      if (!file.existsSync()) return null;
      final v = jsonDecode(file.readAsStringSync()) as Map;
      return (n: v['n'] as int, t: v['t'] as int);
    } catch (_) {
      return null;
    }
  }

  @override
  void write(({int n, int t}) value) {
    file.parent.createSync(recursive: true);
    final temporary = File('${file.path}.writing');
    temporary.writeAsStringSync(
      jsonEncode({'n': value.n, 't': value.t}),
      flush: true,
    );
    temporary.renameSync(file.path);
  }
}

enum SyncHealth { local, syncing, synced, offline, failed }

class SpaceSync extends ChangeNotifier implements LedgerSyncSetup {
  SpaceSync._({
    required this.localSpace,
    required this.store,
    required this.directory,
    required this.hubUrl,
    required this.hubSpace,
    required this.device,
    required this.keys,
    required MemberChain chain,
    required Map<int, Uint8List> contentKeys,
    HttpClient? http,
  }) : client = HubClient(Uri.parse(hubUrl), http: http),
       identity = DeviceSyncIdentity(
         device: device,
         keys: keys,
         chain: chain,
         contentKeys: contentKeys,
       );

  final String localSpace;
  final BindingStore store;
  final Directory directory;
  final String hubUrl;
  @override
  final String hubSpace;
  @override
  final String device;
  final KeyPairs keys;
  final HubClient client;
  final DeviceSyncIdentity identity;
  late final session = HubSession(
    client,
    space: hubSpace,
    device: device,
    keys: keys,
    kind: Platform.isIOS || Platform.isAndroid ? 'phone' : 'desktop',
  );

  MemberChain get chain => identity.chain;
  SyncHealth health = SyncHealth.synced;
  String? lastError;
  DateTime? lastSynced;

  /// Optional logs ([optionalHubLogs]) the hub refused as unknown: a hub
  /// older than this app. The round still reads as synced and only those
  /// features wait, so this is their only trace; a log leaves it once it
  /// syncs.
  List<String> hubMissingLogs = const [];

  static String _key(String localSpace) => 'nova.sync.binding.$localSpace';

  /// The keychain entry holding a Space's credentials engine file (17 §5):
  /// one per device, since joining a Space again on this phone makes a second
  /// local Space with its own device id, and each keeps its own baselines.
  static String credentialsStorageKey(String hubSpace, String device) =>
      'nova.space-credentials.v1.$hubSpace.$device';

  /// Before files were kept per device; cleared on unbind.
  static String legacyCredentialsStorageKey(String hubSpace) =>
      'nova.space-credentials.v1.$hubSpace';

  // ---- persistence ----

  Json _binding() => {
    'v': 1,
    'hub': hubUrl,
    'space': hubSpace,
    'device': device,
    'keys': {'signing': keys.signing, 'encryption': keys.encryption},
    'content_keys': {
      for (final e in identity.contentKeys.entries) '${e.key}': b64u(e.value),
    },
    'chain': chain.records,
  };

  Future<void> _persist() async {
    await store.write(_key(localSpace), jsonEncode(_binding()));
    await _rewriteOwners();
  }

  /// After the members changed, before the next election: a sole member
  /// keeps everything, anyone else keeps only an election's result. Never
  /// fails the caller; a missing file errs on the side of a local Space.
  Future<void> _rewriteOwners() async {
    try {
      await _writeOwners({
        for (final w in BackgroundWork.values)
          w.name: chain.members.length <= 1 || (_decidedAt != null && owns(w)),
      });
    } catch (_) {}
  }

  /// How many devices share [localSpace], from the stored member chain;
  /// null for a local-only Space (Board C ④).
  static Future<int?> memberCount(String localSpace, BindingStore store) async {
    final raw = await store.read(_key(localSpace));
    if (raw == null) return null;
    try {
      final chain = (jsonDecode(raw) as Map<String, dynamic>)['chain'] as List;
      return MemberChain.replay(chain.cast<String>()).members.length;
    } catch (_) {
      return null;
    }
  }

  /// The binding of [localSpace], or null for a local-only Space.
  static Future<SpaceSync?> load(
    String localSpace, {
    required BindingStore store,
    required Directory directory,
    HttpClient? http,
  }) async {
    final raw = await store.read(_key(localSpace));
    if (raw == null) return null;
    final v = jsonDecode(raw) as Map<String, dynamic>;
    final k = v['keys'] as Map;
    return SpaceSync._(
      localSpace: localSpace,
      store: store,
      directory: directory,
      hubUrl: v['hub'] as String,
      hubSpace: v['space'] as String,
      device: v['device'] as String,
      keys: KeyPairs(
        signing: Map<String, dynamic>.from(k['signing'] as Map),
        encryption: Map<String, dynamic>.from(k['encryption'] as Map),
      ),
      chain: MemberChain.replay((v['chain'] as List).cast<String>()),
      contentKeys: {
        for (final e in (v['content_keys'] as Map).entries)
          int.parse(e.key as String): unb64u(e.value as String),
      },
      http: http,
    );
  }

  /// Forgets the binding (sync turned off, or this device removed); with
  /// [directory], also the owner decision and the Space's log files
  /// (space_logs.dart), so the Space is plain local again for the headless
  /// engine and a later join starts clean.
  static Future<void> unbind(
    String localSpace,
    BindingStore store, {
    Directory? directory,
  }) async {
    // The credentials engine file (17 §5) is in the keychain under the Space
    // id: read it from the binding before the binding goes.
    String? hubSpace, device;
    try {
      final raw = await store.read(_key(localSpace));
      if (raw != null) {
        final binding = jsonDecode(raw) as Map;
        hubSpace = binding['space'] as String?;
        device = binding['device'] as String?;
      }
    } catch (_) {}
    await store.write(_key(localSpace), null);
    if (hubSpace != null) {
      if (device != null) {
        await store.write(credentialsStorageKey(hubSpace, device), null);
      }
      await store.write(legacyCredentialsStorageKey(hubSpace), null);
    }
    await SpacePush.forget(localSpace, store);
    if (directory == null) return;
    await OwnerPrefsStore.forget(directory);
    await TaskModeStore.forget(directory);
    for (final name in [
      'sync-owner.json',
      'conversation-sync.json',
      'settings-sync.json',
      'settings-push',
      'work-sync.json',
      'sources-sync.json',
      'derived-sync.json',
      'schedule-sync.json',
      'space-tasks-delivered.json',
      'space-tasks-parked.json',
      'calls-seen.json',
      joinPlanFile,
    ]) {
      final file = File('${directory.path}/$name');
      if (file.existsSync()) await file.delete();
    }
  }

  // ---- LedgerSyncSetup ----

  @override
  SyncOptions options(void Function(Json file) save) => SyncOptions(
    identity: identity,
    counters: _FileCounters(File('${directory.path}/sync-counters.json')),
    save: save,
    owner: isOwner,
    ownerNow: () => owns(BackgroundWork.all),
  );

  /// Writes the periodic snapshot (11 §7); refined by the background-work
  /// owner setting (S7).
  bool get isOwner =>
      chain.creator == device ||
      chain.members.length == 1 ||
      !chain.members.containsKey(chain.creator);

  // ---- create, join, recover ----

  static String _newDevice() => b64u(randomBytes(16));

  /// A new Space on [hubUrl] from this device; the ledger's data becomes its
  /// genesis on the first round. Returns the binding and the recovery code,
  /// shown once (S2 board A).
  static Future<(SpaceSync, String)> create({
    required String localSpace,
    required String hubUrl,
    required BindingStore store,
    required Directory directory,
    String? bootstrapToken,
    HttpClient? http,
  }) async {
    final device = _newDevice();
    final keys = KeyPairs.generate();
    final code = newRecoveryCode();
    final recovery = recoveryKeys(code);
    final contentKey = randomBytes(32);
    final me = ChainMember(device, keys.signingPublic, keys.encryptionPublic);
    final genesis = MemberChain.genesis(
      creator: me,
      creatorKeys: keys,
      recovery: recovery,
      contentKey: contentKey,
    );
    final client = HubClient(Uri.parse(hubUrl), http: http);
    await client.createSpace(genesis, bootstrapToken: bootstrapToken);
    final chain = MemberChain.replay([genesis]);
    final sync = SpaceSync._(
      localSpace: localSpace,
      store: store,
      directory: directory,
      hubUrl: hubUrl,
      hubSpace: chain.space,
      device: device,
      keys: keys,
      chain: chain,
      contentKeys: {1: contentKey},
      http: http,
    );
    await sync._persist();
    return (sync, code);
  }

  /// A pending join: this device asked, an existing member confirms (12 §1.3).
  static Future<PendingJoin> requestJoin(
    JoinInvitation invitation, {
    HttpClient? http,
  }) async {
    final device = _newDevice();
    final keys = KeyPairs.generate();
    final client = HubClient(Uri.parse(invitation.hub), http: http);
    await client.requestJoin(
      invitationId: invitation.id,
      secret: invitation.secret,
      device: device,
      keys: keys,
    );
    return PendingJoin(invitation, device, keys, client);
  }

  /// 12 §1.1 `recover`: the recovery code admits this device and rekeys.
  static Future<SpaceSync> recover({
    required String localSpace,
    required String hubUrl,
    required String hubSpace,
    required String code,
    required BindingStore store,
    required Directory directory,
    HttpClient? http,
  }) async {
    final parsed = parseRecoveryCode(code);
    if (parsed == null) throw const ChainFailure('wrong_recovery_code');
    final recovery = recoveryKeys(parsed);
    final client = HubClient(Uri.parse(hubUrl), http: http);
    final device = _newDevice();
    final keys = KeyPairs.generate();
    final me = ChainMember(device, keys.signingPublic, keys.encryptionPublic);
    late MemberChain chain;
    // Another write may get there first (12 §1.2 chain_conflict): read the
    // chain again and retry once.
    for (var attempt = 0; ; attempt++) {
      chain = await _readChain(client, hubSpace);
      if (chain.recoverySigning['x'] != recovery.signingPublic['x']) {
        throw const ChainFailure('wrong_recovery_code');
      }
      final record = chain.recover(
        recovery: recovery,
        device: me,
        newKey: randomBytes(32),
      );
      try {
        await client.appendChain(record);
      } on HubFailure catch (failure) {
        if (failure.code != 'chain_conflict' || attempt > 0) rethrow;
        continue;
      }
      chain.apply(record);
      break;
    }
    final old = chain.keysFor(recoveryRecipient, recovery.encryption);
    final sync = SpaceSync._(
      localSpace: localSpace,
      store: store,
      directory: directory,
      hubUrl: hubUrl,
      hubSpace: hubSpace,
      device: device,
      keys: keys,
      chain: chain,
      contentKeys: {...old, ...chain.keysFor(device, keys.encryption)},
      http: http,
    );
    await sync._persist();
    return sync;
  }

  /// The chain of [space] from [client]; a chain of another Space (a hub
  /// serving its own genesis) is refused.
  static Future<MemberChain> _readChain(HubClient client, String space) async {
    final chain = MemberChain.replay(await client.readChain(space));
    if (chain.space != space) throw const ChainFailure('chain_forked');
    return chain;
  }

  // ---- members ----

  /// A QR invitation for a new device.
  Future<JoinInvitation> invite() async {
    final v = await session.createInvitation();
    return JoinInvitation(
      hub: hubUrl,
      space: hubSpace,
      id: v['id'] as String,
      secret: v['secret'] as String,
    );
  }

  Future<List<Json>> joinRequests() => session.joinRequests();

  /// Admits a requesting device after the six digits matched (12 §1.3).
  Future<void> admit(Json request) => _chainWrite(
    () => chain.add(
      signer: device,
      signerKeys: keys,
      device: ChainMember.fromJson(request),
      keys: identity.contentKeys,
    ),
  );

  /// Removes a device and rekeys (12 §1.1). Removing this device leaves the
  /// Space on this phone local-only.
  /// Every log the hub keeps for a Space (12 §2.1).
  static const hubLogs = [
    'ledger',
    'conversations',
    'settings',
    'work',
    'credentials',
    // space-source-sync §1.1: the phone's raw sources and the owner's
    // results. A hub not yet updated refuses them (`invalid_log`).
    'sources',
    'derived',
  ];

  /// Logs a hub may not know yet: its `invalid_log` skips them instead of
  /// failing the round or the erase.
  static const optionalHubLogs = {'sources', 'derived'};

  /// Deletes what the hub keeps of this Space: every log with its snapshots,
  /// and this device's push registration. Only the sole member may (12 §2.6);
  /// otherwise this fails with `not_sole`. The member chain stays: it holds
  /// public keys and wrapped keys, no content.
  Future<void> eraseHub() async {
    // A device admitted elsewhere since the last round counts here too.
    await refreshChain();
    if (chain.members.length != 1) throw const HubFailure('not_sole', 409);
    for (final name in hubLogs) {
      final log = session.log(name);
      for (var attempt = 0; ; attempt++) {
        final int lastSeq;
        try {
          lastSeq = (await log.status()).lastSeq;
        } on HubFailure catch (failure) {
          if (_optionalRefused(failure, name)) break;
          rethrow;
        }
        final status = await log.deleteSpace(lastSeq);
        if (status == 'ok') break;
        if (status == 'not_sole') throw const HubFailure('not_sole', 409);
        // A round appended between reading and deleting: read again.
        if (attempt == 4) throw HubFailure(status, 409);
      }
    }
    try {
      await session.call('DELETE', '/v1/push');
    } catch (_) {
      // Nothing registered, or no push on this hub.
    }
  }

  Future<void> remove(String member) => _chainWrite(
    () => chain.remove(
      signer: device,
      signerKeys: keys,
      device: member,
      newKey: randomBytes(32),
    ),
  );

  /// A deleted Space: this device signs its own `remove`, so the other
  /// members drop it from their device lists, then the binding goes. Until
  /// the record is on the hub the binding stays, and is the queue: false
  /// when the hub could not be reached, to be tried again later (only that
  /// is retried; a refusal would be refused again). The sole member has no
  /// one to tell. Joining again later is a new join.
  static Future<bool> leave(
    String localSpace, {
    required BindingStore store,
    required Directory directory,
    HttpClient? http,
  }) async {
    final link = await load(
      localSpace,
      store: store,
      directory: directory,
      http: http,
    );
    if (link == null) return true;
    try {
      await link.refreshChain(persist: false);
      if (!link.removed && link.chain.members.length > 1) {
        await link.remove(link.device);
      }
    } on HubFailure catch (failure) {
      if (failure.unreachable || failure.status >= 500) return false;
    } on ChainFailure {
      // A chain this device cannot follow any more: nothing to tell it.
    } finally {
      link.dispose();
    }
    await unbind(localSpace, store, directory: directory);
    return true;
  }

  /// Reads the chain again and retries once when another write got there
  /// first (12 §1.2 chain_conflict).
  Future<void> _chainWrite(String Function() build) async {
    for (var attempt = 0; ; attempt++) {
      await refreshChain();
      try {
        await client.appendChain(build());
        break;
      } on HubFailure catch (failure) {
        if (failure.code != 'chain_conflict' || attempt > 0) rethrow;
      }
    }
    await refreshChain();
    session.forget();
  }

  /// New chain records and the content keys they carry. [persist] false:
  /// only this run knows them (a join still being read may yet be
  /// cancelled, and its binding must not be written back).
  Future<void> refreshChain({bool persist = true}) async {
    final records = await client.readChain(hubSpace);
    if (records.length < chain.length) {
      throw const ChainFailure('chain_shortened');
    }
    for (var i = 0; i < chain.length; i++) {
      if (records[i] != chain.records[i]) {
        throw const ChainFailure('chain_forked');
      }
    }
    if (records.length == chain.length) return;
    final next = MemberChain.replay(records);
    identity.update(next, next.keysFor(device, keys.encryption));
    if (persist) await _persist();
    notifyListeners();
    if (removed) {
      unawaited(_retire());
    } else {
      // A new epoch (a member removed) means a new notification key (§2.7.1).
      unawaited(_push?.refresh());
    }
  }

  bool get removed => !chain.members.containsKey(device);

  /// Set by the Space's logs: lets go of what only works while a member
  /// (the credentials log and its single-refresher gate).
  void Function()? onRemoved;
  Future<void>? _retiring;

  /// This device was removed: its local data stays, but nothing that only a
  /// member can use (the notification key and gateway handle, the synced
  /// credentials file, the refresh gate waiting on other devices) is kept.
  /// Every caller waits for the same pass: one started by [refreshChain]
  /// without waiting must not let a round report "removed" while the
  /// credentials are still there. A pass that failed is tried again.
  Future<void> _retire() => _retiring ??= () async {
    _push?.stop();
    _push = null;
    onRemoved?.call();
    onRemoved = null;
    try {
      await SpacePush.forget(localSpace, store);
      await store.write(credentialsStorageKey(hubSpace, device), null);
    } catch (_) {
      _retiring = null;
    }
  }();

  // ---- background work (S7) ----

  /// 'auto' or a member's device id, per kind of work: the Space's
  /// `background.owner` (everything but extraction) and
  /// `background.owner.extraction` settings, set from the settings log (S6).
  Map<BackgroundWork, String> ownerPreferences = const {};

  /// Members whose `device.<id>` says they learn no memories: never the
  /// extraction owner.
  Set<String> extractionOff = const {};

  /// Why each of [extractionOff] learns no memories, by device id (the
  /// devices page words it).
  Map<String, String> extractionReasons = const {};

  /// Members' own names for themselves, from the settings log (14 §3.1).
  Map<String, String> deviceNames = const {};

  /// Members whose `device.<id>` says they pull Feishu with the Space's
  /// token family (space-source-sync §2.3).
  Set<String> feishuDevices = const {};

  /// Whether the owner of background work is another member that pulls
  /// Feishu itself: this phone then leaves Feishu to it (§2.2).
  bool get feishuElsewhere {
    final owner = ownerOf(BackgroundWork.all);
    return shared &&
        owner != null &&
        owner != device &&
        feishuDevices.contains(owner);
  }

  // ---- notices with content (12 §2.7.1) ----

  /// This phone's notification key, once the native side holds it.
  String? noticeKey;

  /// Hands [noticeKey] to the settings log (set by the logs).
  void Function(String key)? noticeKeyListener;

  /// The owner of each kind of work as last decided with fresh hub data,
  /// and when.
  final _owners = <BackgroundWork, String?>{};

  /// Time since the last decision, on a monotonic clock: setting the wall
  /// clock back must not stretch the offline grace.
  Stopwatch? _decidedAt;

  File get _ownerFile => File('${directory.path}/sync-owner.json');

  /// Whether this device does [work]. A sole member always does; otherwise
  /// only after a round decided so while online. Offline, a decision lasts
  /// only as long as another device would wait before taking over, so two
  /// devices never both do the work.
  bool owns(BackgroundWork work) {
    if (removed || chain.members.length <= 1) return true;
    final at = _decidedAt;
    if (at == null) return cachedOwns(directory, work) ?? false;
    return _owners[work] == device && at.elapsed <= offlineGrace;
  }

  /// How long an owner that cannot reach the hub keeps working: no longer
  /// than the shortest takeover, so a device taking over and a returning
  /// one overlap at most this long (S7).
  static const offlineGrace = extractionTakeover;

  String? ownerOf(BackgroundWork work) => _owners[work];

  /// Synced with other members (15 §3.2: scheduled runs go by claims).
  bool get shared => !removed && chain.members.length > 1;

  /// Whether another member told the hub it is a computer, as of the last
  /// round (a member of unknown kind is not taken for one): the phone's raw
  /// sources go only where a computer can work them up.
  bool get hasComputer =>
      shared && computerAmong(chain.members.keys, device, _seenKinds);

  /// Whether a member other than [self] is a computer by [kinds].
  static bool computerAmong(
    Iterable<String> members,
    String self,
    Map<String, String?> kinds,
  ) => members.any((d) => d != self && kinds[d] == 'desktop');

  /// Whether the last decision written for [directory] found other members,
  /// at any age: a synced Space even before its logs are read.
  static bool cachedShared(Directory directory) {
    try {
      final file = File('${directory.path}/sync-owner.json');
      if (!file.existsSync()) return false;
      return (jsonDecode(file.readAsStringSync()) as Map)['sole'] == false;
    } catch (_) {
      return false;
    }
  }

  /// The owner of background work `all` and when the hub last saw it, on
  /// this phone's clock, while the last decision is fresh (planner input,
  /// 15 §3.3). Null without one.
  ({String? owner, int? ownerSeen})? get schedulePresence {
    final at = _decidedAt;
    if (at == null || at.elapsed > offlineGrace) return null;
    final owner = _owners[BackgroundWork.all];
    return (owner: owner, ownerSeen: owner == null ? null : _seenLocal[owner]);
  }

  /// When the hub last saw each member, converted to this phone's clock.
  Map<String, int> _seenLocal = const {};

  /// What kind of device each member told the hub it is (`desktop`,
  /// `phone`), from the same read as [_seenLocal]. Kept in the owner file:
  /// the logs sync before this round's read, so after a cold start or a push
  /// wake the phone's sources still go to a computer in the first round.
  late Map<String, String?> _seenKinds = _cachedKinds();

  Map<String, String?> _cachedKinds() {
    try {
      if (!_ownerFile.existsSync()) return const {};
      final v = jsonDecode(_ownerFile.readAsStringSync()) as Map;
      if (v['kinds'] case final Map kinds) {
        return {
          for (final e in kinds.entries)
            if (e.key is String && (e.value == null || e.value is String))
              e.key as String: e.value as String?,
        };
      }
    } catch (_) {}
    return const {};
  }

  /// When the hub last heard from each member (any request or an open live
  /// channel), on this phone's clock, and its kind: the 我的 tab's device
  /// card. As fresh as the last round; empty before one.
  Map<String, ({DateTime at, String? kind})> get seenDevices => {
    for (final e in _seenLocal.entries)
      e.key: (
        at: DateTime.fromMillisecondsSinceEpoch(e.value),
        kind: _seenKinds[e.key],
      ),
  };

  /// The last decision written for [directory], for the headless engine,
  /// which opens no hub link. Null when the Space has never synced.
  static bool? cachedOwns(Directory directory, BackgroundWork work) {
    try {
      final file = File('${directory.path}/sync-owner.json');
      if (!file.existsSync()) return null;
      final v = jsonDecode(file.readAsStringSync()) as Map;
      if (v[work.name] != true) return false;
      // A sole member has nobody to hand the work to.
      if (v['sole'] == true) return true;
      final at = v['at'];
      if (at is! int) return false;
      // A decision dated in the future means the clock went back: it no
      // longer says how old it is.
      final age = DateTime.now().millisecondsSinceEpoch - at;
      return age >= 0 && age <= offlineGrace.inMilliseconds;
    } catch (_) {
      // Unreadable: a synced Space errs on not doing the work.
      return false;
    }
  }

  /// A binding exists from here on: until a round decides, only a sole
  /// member does background work, for the headless engine too.
  Future<void> _writeOwners(Map<String, bool> owns) async {
    // Its own temporary file: a member change and a round may write at once.
    final temporary = File('${_ownerFile.path}.${b64u(randomBytes(6))}');
    await temporary.parent.create(recursive: true);
    await temporary.writeAsString(
      jsonEncode({
        ...owns,
        'sole': chain.members.length <= 1,
        'at': DateTime.now().millisecondsSinceEpoch,
        'kinds': _seenKinds,
      }),
      flush: true,
    );
    await temporary.rename(_ownerFile.path);
  }

  /// Never fails the round: a hub without the route, or a failed read,
  /// leaves the last decision to age out.
  Future<void> _decideOwners() async {
    final Map<String, SeenDevice> seen;
    final int hubNow;
    try {
      (seen, hubNow) = await session.seen();
    } catch (_) {
      return;
    }
    // Freshness by the hub's clock: a phone's clock may be off.
    final now = DateTime.fromMillisecondsSinceEpoch(hubNow);
    final local = DateTime.now().millisecondsSinceEpoch;
    _seenLocal = {
      for (final e in seen.entries) e.key: local - (hubNow - e.value.at),
    };
    _seenKinds = {for (final e in seen.entries) e.key: e.value.kind};
    for (final work in BackgroundWork.values) {
      _owners[work] = backgroundOwner(
        members: chain.members.keys,
        seen: seen,
        preference: ownerPreferences[work] ?? 'auto',
        now: now,
        work: work,
        extractionOff: extractionOff,
      );
    }
    _decidedAt = Stopwatch()..start();
    await _writeOwners({
      for (final w in BackgroundWork.values) w.name: owns(w),
    });
  }

  // ---- schedule ----

  Ledger? _attached;
  Timer? _debounce, _periodic;
  bool _foreground = true;
  SpacePush? _push;

  /// 12 §7: "new entry" hints start a round at once while in the foreground;
  /// the minute timer stays as the fallback.
  LiveChannel? _live;

  /// 12 §7.1: calls to and from the other online devices, over [_live].
  DeviceCalls? _calls;
  Timer? _hint;

  /// Whether the live channel is up (tests and diagnostics).
  bool get liveConnected => _live?.connected ?? false;

  /// Rounds for [ledger]: soon after a local write, on [foreground], on a
  /// hub hint, every minute while in the foreground, and on a "new data"
  /// wakeup (12 §2.7).
  void attach(Ledger ledger) {
    detach();
    // A link made while the app was backgrounded must not open a socket.
    try {
      final state = WidgetsBinding.instance.lifecycleState;
      if (state != null) _foreground = state == AppLifecycleState.resumed;
    } catch (_) {
      /* No binding (tests): keep the default. */
    }
    _attached = ledger..addListener(_written);
    _periodic = Timer.periodic(const Duration(minutes: 1), (_) {
      if (_foreground) unawaited(syncLedger(ledger));
    });
    late final DeviceCalls calls;
    late final LiveChannel live;
    live = LiveChannel(
      session,
      // A round syncs the ledger and then every other log (14).
      onLog: (_, _) => _hinted(),
      onFrame: (frame) => calls.receive(frame),
      onState: (connected) {
        if (!connected) {
          calls.disconnected();
        } else if (live.epoch != _newestKeys()?.epoch) {
          // The hub is on a newer epoch than the keys here: a round that
          // starts after this (one already running may have read the old
          // chain) fetches the rekey, so calls work at once.
          _hinted();
        }
      },
    );
    calls = DeviceCalls(
      live,
      _newestKeys,
      _served,
      seenFile: File('${directory.path}/calls-seen.json'),
    );
    _live = live;
    _calls = calls;
    if (_foreground && !removed) _live!.start();
    unawaited(syncLedger(ledger));
    // Removed before this start: let go of member-only state again rather
    // than registering a notification key for a Space it left.
    if (removed) {
      unawaited(_retire());
      return;
    }
    unawaited(
      (_push = SpacePush(
        localSpace: localSpace,
        store: store,
        setHubTarget: (target) => session.call('PUT', '/v1/push', body: target),
        getGrant: () async =>
            ((await session.call('POST', '/v1/push/grant', body: const {}))
                    as Map)['grant']
                as String?,
        onWake: () async {
          await wake();
          if (health != SyncHealth.synced) throw StateError('$lastError');
        },
        epoch: () => _newestKeys()?.epoch ?? 0,
        onNoticeKey: (key) {
          if (noticeKey == key) return;
          noticeKey = key;
          noticeKeyListener?.call(key);
          nudge();
        },
      )).start(),
    );
  }

  void detach() {
    _attached?.removeListener(_written);
    _attached = null;
    _debounce?.cancel();
    _periodic?.cancel();
    _hint?.cancel();
    _hint = null;
    _live?.stop();
    _live = null;
    _calls = null;
    _push?.stop();
    _push = null;
  }

  /// Calls [method] on another online device of this Space (12 §7.1);
  /// throws [DeviceCallError].
  Future<Object?> callDevice(
    String to,
    String method,
    Object? params, {
    Duration timeout = const Duration(seconds: 30),
  }) {
    final calls = _calls;
    if (calls == null) {
      return Future.error(const DeviceCallError('offline'));
    }
    return calls.call(to, method, params, timeout: timeout);
  }

  CallKeys? _newestKeys() {
    final keys = identity.contentKeys;
    if (keys.isEmpty) return null;
    final epoch = keys.keys.reduce((a, b) => a > b ? a : b);
    return (
      space: hubSpace,
      device: device,
      epoch: epoch,
      key: keys[epoch]!,
      seed: this.keys.seed,
      signer: (device) => chain.members[device]?.signingPublic['x'] as String?,
    );
  }

  /// Runs this device's published tools for another device (15 §P3), set by
  /// the app; calls to `tool.<name>` answer `unavailable` without it.
  Future<Object?> Function(String from, String tool, Object? args)? toolHandler;

  /// A delegated task's latest steps for its card's "查看进展" (board
  /// space-task-progress-1207), set by the app; null for a task not run here.
  List<Map<String, Object>>? Function(String task)? progressHandler;

  /// What other devices may call here: reachability, a task's progress, and
  /// the tools this device publishes (15 §P3).
  Future<Object?> _served(String from, String method, Object? params) async {
    if (method == 'ping') return const <String, Object?>{};
    if (method == 'task.progress') {
      final task = params is Map ? params['task'] : null;
      final steps = task is String ? progressHandler?.call(task) : null;
      if (steps == null) throw const DeviceCallError('unknown_task');
      return {'steps': steps};
    }
    if (method.startsWith('tool.') && method.length > 5) {
      final handler = toolHandler;
      if (handler == null) throw const DeviceCallError('unavailable');
      return handler(from, method.substring(5), params);
    }
    throw const DeviceCallError('unknown_method');
  }

  /// One round now, for a wakeup; nothing while no ledger is attached.
  Future<void> wake() {
    final ledger = _attached;
    return ledger == null ? Future.value() : syncLedger(ledger);
  }

  void foreground(bool value) {
    _foreground = value;
    if (value) {
      // A removed phone stops logging in; the next round reports it.
      if (!removed) _live?.start();
    } else {
      _live?.stop();
      _hint?.cancel();
      _hint = null;
    }
    if (value && _attached != null) unawaited(syncLedger(_attached!));
    if (value && !removed) unawaited(_push?.refresh());
  }

  /// A hint earns a round that starts after it: if one is already running
  /// it may have read the log before the hint's entry, so wait for it to end.
  /// Cancelled with the channel (detach, background).
  void _hinted() {
    _hint ??= Timer(const Duration(milliseconds: 200), () {
      _hint = null;
      final ledger = _attached;
      if (ledger == null || !_foreground) return;
      if (_round != null) {
        _hinted();
        return;
      }
      unawaited(syncLedger(ledger));
    });
  }

  void _written() {
    final ledger = _attached;
    if (ledger?.syncLedger?.hasUnsent != true) return;
    nudge();
  }

  /// A round now, after any running one (which may have collected the queue
  /// before this): an approval answer must reach the others within seconds
  /// (15 §P5).
  void roundNow() {
    final ledger = _attached;
    if (ledger == null) return;
    _debounce?.cancel();
    _debounce = null;
    unawaited(
      (_round ?? Future<void>.value()).then((_) {
        if (identical(_attached, ledger)) return syncLedger(ledger);
      }),
    );
  }

  /// A round soon, e.g. after a conversation or setting changed (14 §5).
  void nudge() {
    final ledger = _attached;
    if (ledger == null) return;
    _debounce?.cancel();
    _debounce = Timer(
      const Duration(seconds: 2),
      () => unawaited(syncLedger(ledger)),
    );
  }

  bool _disposed = false;

  @override
  void dispose() {
    _disposed = true;
    detach();
    super.dispose();
  }

  /// A round still in flight when the link is disposed finishes silently.
  @override
  void notifyListeners() {
    if (!_disposed) super.notifyListeners();
  }

  // ---- conversations and settings (14) ----

  /// The `conversations` and `settings` logs, synced after the ledger in
  /// every round (see sync/space_logs.dart).
  final logs = <OpLog>[];

  /// Runs after the logs synced and before owners are decided, so a new
  /// owner setting counts in the same round.
  void Function()? afterLogs;

  /// One round of every log in [logs]; the first failure, or null. A copy:
  /// logs attach and detach while a round awaits (the credentials log after
  /// its keychain read). An optional log the hub does not know yet is passed
  /// over, so the round still reads as synced; [missing] gains it, and
  /// loses each log that synced.
  @visibleForTesting
  static Future<Object?> syncLogs(
    List<OpLog> logs,
    Hub Function(String name) hub, {
    Set<String>? missing,
  }) async {
    Object? stopped;
    for (final log in logs.toList()) {
      try {
        await log.sync(hub(log.name));
        missing?.remove(log.name);
      } on HubFailure catch (failure) {
        if (_optionalRefused(failure, log.name)) {
          missing?.add(log.name);
        } else {
          stopped ??= failure;
        }
      } catch (failure) {
        stopped ??= failure;
      }
    }
    return stopped;
  }

  /// Keeps [hubMissingLogs] and says once when it changes.
  @visibleForTesting
  void noteHubMissing(Set<String> missing) {
    final next = missing.toList()..sort();
    if (listEquals(next, hubMissingLogs)) return;
    hubMissingLogs = List.unmodifiable(next);
    debugPrint(
      next.isEmpty
          ? 'space-sync: hub_outdated cleared'
          : 'space-sync: hub_outdated logs=${next.join(',')}',
    );
    notifyListeners();
  }

  static bool _optionalRefused(HubFailure failure, String log) =>
      failure.code == 'invalid_log' && optionalHubLogs.contains(log);

  OpLogOptions logOptions(void Function(Json file) save) => OpLogOptions(
    identity: identity,
    save: save,
    owner: isOwner,
    ownerNow: () => owns(BackgroundWork.all),
  );

  // ---- rounds ----

  Future<void>? _round;

  /// Waits until no round is in flight; once [detach]ed, none starts on its
  /// own after. The `conversations`, `settings` and other logs sync inside
  /// the same round.
  Future<void> settle() async {
    while (_round != null) {
      await _round;
    }
  }

  /// One sync round of the ledger log (11 §4); concurrent calls share it.
  Future<void> syncLedger(Ledger ledger) =>
      _round ??= _syncLedger(ledger).whenComplete(() => _round = null);

  Future<void> _syncLedger(Ledger ledger) async {
    var telemetryKind = 'other';
    health = SyncHealth.syncing;
    notifyListeners();
    try {
      await refreshChain();
      if (removed) {
        _live?.stop();
        await _retire();
        throw const ChainFailure('device_removed');
      }
      final hub = session.log('ledger');
      await ledger.runSync((engine) => engine.sync(hub));
      // One log stopping (capacity, a key not fetched yet) does not hold
      // back the others or the owner decision; the round still reports it.
      Object? stopped;
      // The join's merge goes out in the round that read the genesis, not
      // one round later. One too large for an op is kept (it is this
      // device's only copy of what it brings) and the round says so, without
      // holding back the rest.
      final merge = await applyPendingMerge(ledger);
      stopped = merge.stopped;
      if (merge.wrote) await ledger.runSync((engine) => engine.sync(hub));
      if (stopped == null) {
        final missing = {...hubMissingLogs};
        stopped = await syncLogs(logs, session.log, missing: missing);
        noteHubMissing(missing);
      }
      afterLogs?.call();
      await _decideOwners();
      if (stopped != null) throw stopped;
      health = SyncHealth.synced;
      lastError = null;
      lastSynced = DateTime.now();
    } on HubFailure catch (failure) {
      health = failure.unreachable ? SyncHealth.offline : SyncHealth.failed;
      lastError = failure.code;
      telemetryKind = 'hub';
    } on OpLogStop catch (failure) {
      health = SyncHealth.failed;
      lastError = failure.reason;
      telemetryKind = 'oplog';
    } on ChainFailure catch (failure) {
      health = SyncHealth.failed;
      lastError = failure.code;
      telemetryKind = 'chain';
    } catch (error) {
      health = SyncHealth.failed;
      lastError = '$error';
      telemetryKind = 'other';
    }
    if (health == SyncHealth.offline || health == SyncHealth.failed) {
      Telemetry.instance.count('sync_error', {
        'kind': health == SyncHealth.offline ? 'offline' : telemetryKind,
      });
    }
    notifyListeners();
  }

  /// 11 §10.1: the Space's ledger read once, read only, before this device's
  /// ledger joins it: the engine file to start from (so it is not downloaded
  /// again), the state to compare with, and whether the Space has its genesis.
  /// Throws when the hub cannot be read to the end (offline, a key not here
  /// yet, a newer ledger version, a broken read): then nothing is merged.
  /// Writes nothing here, the counters included. A Space with no genesis (its
  /// content deleted from the server, or the creator's genesis unfinished)
  /// reads as empty with `genesis: false`.
  Future<({Json file, Json state, bool genesis})> peekLedger() async {
    // Keys handed out since the admission are on chain records not read yet;
    // not saved, as a peek only reads.
    await refreshChain(persist: false);
    Json? file;
    final base = options((next) => file = next);
    // Never the snapshot writer, and counters kept in memory: a peek only reads.
    final peek = SyncOptions(
      identity: base.identity,
      counters: _MemoryCounters(),
      save: base.save,
      maxEntryBytes: base.maxEntryBytes,
      owner: false,
      ownerNow: () => false,
      foldAt: base.foldAt,
      snapshotEvery: base.snapshotEvery,
      snapshotBytes: base.snapshotBytes,
      capacity: base.capacity,
      pageSize: base.pageSize,
    );
    final engine = SyncLedger.join(hubSpace, peek);
    await engine.sync(session.log('ledger'));
    if (engine.broken != null) {
      throw StateError('join_read_broken:${engine.broken}');
    }
    if (!engine.readToHead) throw StateError('join_read_incomplete');
    return (
      file: file ?? engine.snapshotFile(),
      state: engine.state(),
      genesis: engine.reachedGenesis,
    );
  }
}

class _MemoryCounters implements CounterStore {
  ({int n, int t})? _value;
  @override
  ({int n, int t})? read() => _value;
  @override
  void write(({int n, int t}) value) => _value = value;
}

/// 11 §10.1: once the Space joined has been read, this device's own data goes
/// in as one `merge` op, as the user decided; then the deletions the user
/// chose, as the user's own forget and delete ops. One write with the pending
/// mark cleared, so a stop halfway never sends the merge twice. `wrote` when
/// it wrote. A merge too large for one op (11 §1) is found before any number
/// is taken: the plan stays pending (this device's only copy of what it
/// brings) and `stopped` is `merge_too_large`, so the round goes on and
/// reports it.
@visibleForTesting
Future<({bool wrote, String? stopped})> applyPendingMerge(Ledger ledger) async {
  final engine = ledger.syncLedger;
  final pending = engine?.local['pending_merge'];
  if (engine == null || pending is! Map || !engine.reachedGenesis) {
    return (wrote: false, stopped: null);
  }
  final plan = JoinPlan.fromJson(Map<String, dynamic>.from(pending));
  if (plan.merge != null &&
      mergeTooLarge(
        engine.device,
        plan.merge!,
        capacity: engine.payloadCapacity,
      )) {
    return (wrote: false, stopped: 'merge_too_large');
  }
  await ledger.appendAll(
    [
      if (plan.merge != null)
        (type: 'merge', by: 'system', body: plan.merge!, at: null),
      for (final entry in plan.forget)
        (
          type: 'entry.forget',
          by: 'user',
          body: <String, dynamic>{'entry': entry},
          at: null,
        ),
      for (final day in plan.days)
        (
          type: 'diary.delete',
          by: 'user',
          body: <String, dynamic>{'day': day},
          at: null,
        ),
    ],
    local: const {'pending_merge': null},
  );
  return (wrote: true, stopped: null);
}

/// A device waiting for a member to admit it.
class PendingJoin {
  PendingJoin(this.invitation, this.device, this.keys, this.client);
  final JoinInvitation invitation;
  final String device;
  final KeyPairs keys;
  final HubClient client;

  /// The six digits this device shows.
  String get code =>
      joinCode(invitation.secret, keys.signingPublic, keys.encryptionPublic);

  /// The binding once admitted; null while still waiting. [beforeBind] runs
  /// once admitted, before the binding is saved: what must go to make room
  /// for it goes only when the join has really happened.
  Future<SpaceSync?> poll({
    required String localSpace,
    required BindingStore store,
    required Directory directory,
    HttpClient? http,
    Future<void> Function()? beforeBind,
  }) async {
    final chain = await SpaceSync._readChain(client, invitation.space);
    if (!chain.members.containsKey(device)) return null;
    await beforeBind?.call();
    final sync = SpaceSync._(
      localSpace: localSpace,
      store: store,
      directory: directory,
      hubUrl: invitation.hub,
      hubSpace: invitation.space,
      device: device,
      keys: keys,
      chain: chain,
      contentKeys: chain.keysFor(device, keys.encryption),
      http: http,
    );
    await sync._persist();
    return sync;
  }
}
