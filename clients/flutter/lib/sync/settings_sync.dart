import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart' show debugPrint, setEquals;

import '../connectors/feishu/collection.dart';
import '../ledger/replay.dart' show Json;
import '../persona/persona.dart';
import '../persona/user_name.dart';
import '../space/notice_prefs.dart';
import 'background_owner.dart';
import 'feishu_sync.dart';
import 'op_log.dart';
import 'owner_prefs.dart';
import 'task_mode.dart';
import '../usage/device_usage.dart';

// 14-conversation-sync-spec.md §3: the `settings` log. One op, `setting.set`;
// per key the later one in hub order wins.

/// 14 §3.1. Everything else stays on the device (§3.2).
const syncedSettings = {
  'user_name',
  'assistant_name',
  'persona',
  'quiet_hours',
  'briefing',
  'proactive_daily_cap',
  'voice_message_frequency',
  'diary_enabled',
  'discovery',
  'news_rank_fallback',
  backgroundOwnerKey,
  extractionOwnerKey,
  taskModeKey,
  feishuChatsKey,
  feishuSyncKey,
  feishuEstimateKey,
};

/// space-source-sync §2.1: which Feishu chats the Space collects,
/// `{chats: [chat_id…]}`, on whichever device pulls; how far back is
/// `feishu.sync`'s ([feishuSyncKey]). With
/// `all_accessible: true` it is every chat the login reads, `chats` being
/// those found so far: the device that pulls takes up chats joined later
/// too, except the `excluded` ones (removed or paused).
const feishuChatsKey = 'feishu.chats';

/// The chats of a `feishu.chats` value; null for a shape this phone cannot
/// read. An older value's `all_history` is ignored.
/// A Feishu chat id as the desktop takes it (runtime feishuSyncedChats).
final feishuChatId = RegExp(r'^oc_[A-Za-z0-9_-]{1,128}$');

({List<String> chats, bool allAccessible, List<String> excluded})?
feishuChatsFrom(Object? v) {
  if (v is! Map || v['chats'] is! List) return null;
  bool ids(Object? list) =>
      list is List &&
      list.length <= 1000 &&
      list.every((c) => c is String && feishuChatId.hasMatch(c));
  final all = v['all_accessible'], excluded = v['excluded'] ?? const [];
  if (!ids(v['chats']) || (all != null && all is! bool) || !ids(excluded)) {
    return null;
  }
  return (
    chats: (v['chats'] as List).cast<String>(),
    allAccessible: all == true,
    excluded: (excluded as List).cast<String>(),
  );
}

/// S7 owner chooser: `auto` or a member device id. This one covers the
/// diary, schedules, news and profile.
const backgroundOwnerKey = 'background.owner';

/// The same for memory extraction alone.
const extractionOwnerKey = 'background.owner.extraction';

bool _ownerKey(Object? key) =>
    key == backgroundOwnerKey || key == extractionOwnerKey;

/// Per-device entries `device.<id>` = `{name, model, joinedAt}`, written only
/// by that device (14 §3.1).
const deviceKeyPrefix = 'device.';

class DeviceInfo {
  const DeviceInfo({
    required this.name,
    required this.model,
    this.joinedAt,
    this.extraction = true,
    this.extractionReason,
    this.feishu = false,
  });
  final String name, model;
  final String? joinedAt;

  /// False (`extraction: false`) on a device that learns no memories, such
  /// as a desktop without memory models: it never owns extraction (S7).
  final bool extraction;

  /// Why [extraction] is false, as the device said it: `no_memory_key`,
  /// `memory_off`, `memory_remote`, `memory_config` or `memory_unavailable`
  /// (runtime settings-sync.ts). Null when it did not say.
  final String? extractionReason;

  /// True (`feishu: true`) on a computer that pulls Feishu with the Space's
  /// token family: while it owns background work, phones leave Feishu to it
  /// (space-source-sync §2.3).
  final bool feishu;

  Json toJson() => {
    'name': name,
    'model': model,
    if (joinedAt != null) 'joinedAt': joinedAt,
    if (!extraction) 'extraction': false,
    if (!extraction && extractionReason != null)
      'extractionReason': extractionReason,
    if (feishu) 'feishu': true,
  };

  static DeviceInfo? fromJson(Object? v) =>
      v is Map &&
          v['name'] is String &&
          v['model'] is String &&
          (v['joinedAt'] == null || v['joinedAt'] is String) &&
          (v['extraction'] == null || v['extraction'] == false) &&
          (v['extractionReason'] == null || v['extractionReason'] is String) &&
          (v['feishu'] == null || v['feishu'] == true)
      ? DeviceInfo(
          name: v['name'] as String,
          model: v['model'] as String,
          joinedAt: v['joinedAt'] as String?,
          extraction: v['extraction'] != false,
          extractionReason: v['extractionReason'] as String?,
          feishu: v['feishu'] == true,
        )
      : null;
}

/// `device.<id>.tools`: the tools other devices may call here (15 §P3),
/// written only by that device.
const deviceToolsSuffix = '.tools';

/// One tool another device may call: [name] is the call's method
/// (`tool.<name>`), [title] what the user and the model see, [readonly]
/// whether it only reads.
class PeerTool {
  const PeerTool({
    required this.name,
    required this.title,
    required this.description,
    required this.parameters,
    required this.readonly,
  });
  final String name, title, description;
  final Map<String, Object?> parameters;
  final bool readonly;

  Json toJson() => {
    'name': name,
    'title': title,
    'description': description,
    'parameters': parameters,
    'readonly': readonly,
  };

  static final _name = RegExp(r'^[a-z0-9_]{1,48}$');

  static PeerTool? fromJson(Object? v) {
    if (v is! Map) return null;
    final name = v['name'], title = v['title'], description = v['description'];
    final parameters = v['parameters'], readonly = v['readonly'];
    if (name is! String ||
        !_name.hasMatch(name) ||
        title is! String ||
        title.isEmpty ||
        title.length > 40 ||
        description is! String ||
        description.length > 1000 ||
        parameters is! Map ||
        parameters['type'] != 'object' ||
        readonly is! bool) {
      return null;
    }
    return PeerTool(
      name: name,
      title: title,
      description: description,
      parameters: Map<String, Object?>.from(parameters),
      readonly: readonly,
    );
  }
}

/// What a device publishes as `device.<id>.tools`.
class DeviceTools {
  const DeviceTools({required this.kind, required this.tools});

  /// `desktop` or `phone`: the prefix the others show ("电脑", "手机").
  final String kind;
  final List<PeerTool> tools;

  Json toJson() => {
    'kind': kind,
    'tools': [for (final t in tools) t.toJson()],
  };

  static DeviceTools? fromJson(Object? v) {
    if (v is! Map ||
        (v['kind'] != 'desktop' && v['kind'] != 'phone') ||
        v['tools'] is! List ||
        (v['tools'] as List).length > 32) {
      return null;
    }
    final tools = <PeerTool>[];
    for (final t in v['tools'] as List) {
      final tool = PeerTool.fromJson(t);
      if (tool == null || tools.any((e) => e.name == tool.name)) return null;
      tools.add(tool);
    }
    return DeviceTools(kind: v['kind'] as String, tools: tools);
  }
}

final _deviceId = RegExp(r'^[A-Za-z0-9_-]{1,256}$');

/// `device.<id>.push`: this phone's notification key (12 §2.7.1), written
/// only by that device. Senders encrypt a notice's content to it; the phone's
/// notification extension opens it. Not the Space content key.
const devicePushSuffix = '.push';

/// What a phone publishes as `device.<id>.push`: `{v: 1, key}`, the key 32
/// bytes in unpadded base64url.
class DevicePush {
  const DevicePush(this.key);
  final String key;

  Json toJson() => {'v': 1, 'key': key};

  static final _key = RegExp(r'^[A-Za-z0-9_-]{43}$');

  static DevicePush? fromJson(Object? v) =>
      v is Map &&
          v.length == 2 &&
          v['v'] == 1 &&
          v['key'] is String &&
          _key.hasMatch(v['key'] as String)
      ? DevicePush(v['key'] as String)
      : null;
}

/// The device of a `device.<id>.push` key, else null.
String? devicePushKey(String key) {
  // `device.push` overlaps prefix and suffix: a device named `push`.
  if (!key.startsWith(deviceKeyPrefix) ||
      !key.endsWith(devicePushSuffix) ||
      key.length <= deviceKeyPrefix.length + devicePushSuffix.length) {
    return null;
  }
  final device = key.substring(
    deviceKeyPrefix.length,
    key.length - devicePushSuffix.length,
  );
  return _deviceId.hasMatch(device) ? device : null;
}

/// `device.<id>.usage`: a device's monthly usage totals
/// (docs/specs/usage-cross-device.md), written only by that device.
const deviceUsageSuffix = '.usage';

/// The device of a `device.<id>.usage` key, else null.
String? deviceUsageKey(String key) {
  if (!key.startsWith(deviceKeyPrefix) ||
      !key.endsWith(deviceUsageSuffix) ||
      key.length <= deviceKeyPrefix.length + deviceUsageSuffix.length) {
    return null;
  }
  final device = key.substring(
    deviceKeyPrefix.length,
    key.length - deviceUsageSuffix.length,
  );
  return _deviceId.hasMatch(device) ? device : null;
}

/// The device that alone may write [key], for per-device entries.
String? keyOwner(String key) =>
    deviceKey(key)?.device ?? devicePushKey(key) ?? deviceUsageKey(key);

/// `device.<id>` or `device.<id>.tools` → the device and whether it is the
/// tools entry; null for any other key. Device ids carry no dots.
({String device, bool tools})? deviceKey(String key) {
  if (!key.startsWith(deviceKeyPrefix)) return null;
  final rest = key.substring(deviceKeyPrefix.length);
  final tools = rest.endsWith(deviceToolsSuffix);
  final device = tools
      ? rest.substring(0, rest.length - deviceToolsSuffix.length)
      : rest;
  return _deviceId.hasMatch(device) ? (device: device, tools: tools) : null;
}

bool _syncedKey(Object? key) =>
    key is String && (syncedSettings.contains(key) || keyOwner(key) != null);

/// The synced settings this device has a place for.
abstract interface class SettingsBinding {
  /// Current local values, only keys this device keeps.
  Map<String, Object?> read();

  /// Takes formal values; keys this device has no place for are ignored.
  Future<void> write(Map<String, Object?> values);
}

bool validSettingOp(Json op) {
  if (op['type'] != 'setting.set' || !_syncedKey(op['key'])) return false;
  final entry = deviceKey(op['key'] as String);
  if (devicePushKey(op['key'] as String) != null) {
    return op['value'] == null || DevicePush.fromJson(op['value']) != null;
  }
  if (deviceUsageKey(op['key'] as String) != null) {
    return op['value'] == null || DeviceUsage.fromJson(op['value']) != null;
  }
  return (entry == null ||
          op['value'] == null ||
          (entry.tools
              ? DeviceTools.fromJson(op['value']) != null
              : DeviceInfo.fromJson(op['value']) != null)) &&
      (!_ownerKey(op['key']) || op['value'] == null || op['value'] is String) &&
      (op['key'] != taskModeKey ||
          op['value'] == null ||
          TaskMode.parse(op['value']) != null) &&
      (op['key'] != feishuChatsKey ||
          op['value'] == null ||
          feishuChatsFrom(op['value']) != null) &&
      (op['key'] != feishuSyncKey ||
          op['value'] == null ||
          feishuSyncFrom(op['value']) != null) &&
      (op['key'] != feishuEstimateKey ||
          op['value'] == null ||
          feishuEstimateFrom(op['value']) != null);
}

/// Key order does not matter: both ends compare sorted JSON.
String _canon(Object? value) => jsonEncode(_sorted(value));

Object? _sorted(Object? value) => switch (value) {
  Map m => {
    for (final k in (m.keys.map((k) => '$k').toList()..sort()))
      k: _sorted(m[k]),
  },
  List l => [for (final v in l) _sorted(v)],
  _ => value,
};

class SettingsSyncModel implements LogModel {
  SettingsSyncModel(this.binding, {Json? state, this.device, this.self})
    : _state = state ?? {'settings': <String, dynamic>{}} {
    _state.putIfAbsent('base', () => <String, dynamic>{});
  }

  final SettingsBinding binding;

  /// This device's member id and what it says about itself.
  final String? device;
  DeviceInfo? self;

  /// Every member's name and model, by device id (devices page).
  Map<String, DeviceInfo> get deviceNames => {
    for (final e in _formal.entries)
      if (deviceKey(e.key as String) case (:final device, tools: false))
        device: ?DeviceInfo.fromJson(e.value),
  };

  /// The members that learn no memories: never the extraction owner (S7).
  Set<String> get extractionOff => {
    for (final e in deviceNames.entries)
      if (!e.value.extraction) e.key,
  };

  /// Why each member in [extractionOff] learns no memories, for those that
  /// said.
  Map<String, String> get extractionReasons => {
    for (final e in deviceNames.entries)
      if (!e.value.extraction && e.value.extractionReason != null)
        e.key: e.value.extractionReason!,
  };

  /// What each member lets the others call, by device id (15 §P3).
  Map<String, DeviceTools> get deviceTools => {
    for (final e in _formal.entries)
      if (deviceKey(e.key as String) case (:final device, tools: true))
        device: ?DeviceTools.fromJson(e.value),
  };

  /// This device's `device.<id>.tools` (15 §P3); null leaves it alone.
  DeviceTools? tools;

  /// Each member phone's notification key, by device id (12 §2.7.1).
  Map<String, DevicePush> get devicePush => {
    for (final e in _formal.entries)
      if ((devicePushKey(e.key as String), DevicePush.fromJson(e.value)) case (
        final device?,
        final push?,
      ))
        device: push,
  };

  /// This phone's `device.<id>.push`; null leaves it alone.
  DevicePush? noticeKey;

  /// Each member's monthly usage totals, by device id.
  Map<String, DeviceUsage> get deviceUsage => {
    for (final e in _formal.entries)
      if ((deviceUsageKey(e.key as String), DeviceUsage.fromJson(e.value))
          case (final device?, final usage?))
        device: usage,
  };

  /// This device's `device.<id>.usage`; null leaves it alone.
  DeviceUsage? usage;

  /// `auto` unless a member was chosen (S7, `SpaceSync.ownerPreferences`).
  String get backgroundOwner => _choice(backgroundOwnerKey);

  /// The same for memory extraction alone.
  String get extractionOwner => _choice(extractionOwnerKey);

  String _choice(String key) =>
      _formal[key] is String ? _formal[key] as String : 'auto';
  final Json _state;

  /// The Space's values as this model last saw them.
  Map<String, Object?> get values => Map<String, Object?>.from(_formal);

  /// Formal values, including keys this device has no place for.
  Map get _formal => _state['settings'] as Map;

  /// Per key, the local value as of the last time it matched the Space
  /// (sorted JSON). A key without one was never reconciled: on joining, the
  /// Space's value wins over this device's own.
  Map get _base => _state['base'] as Map;

  bool _unsent(Map<String, Object?> local, String key) =>
      local.containsKey(key) &&
      (pushes(_state['push'], key) && local[key] != null ||
          _base.containsKey(key) && _canon(local[key]) != _base[key]);

  /// Whether the join flow asked the next round to write some of this
  /// device's values to the Space (14 §3.3).
  bool get pushPending => _state['push'] == true || _state['push'] is List;

  /// 14 §3.3: the next round writes this device's values of [keys] (all
  /// pushed keys when omitted), even those equal to the Space's, and keeps
  /// them over what it reads first. Never the owner choice or the device
  /// entries.
  void pushLocal([List<String>? keys]) => _state['push'] = keys ?? true;

  /// Whether a push request ([push]: true, or a list of keys) covers [key].
  static bool pushes(Object? push, String key) =>
      pushedKey(key) && (push == true || (push is List && push.contains(key)));

  // The Space's own choices (owners, task mode, the Feishu switch) are not
  // one device's settings: joining never pushes them.
  static bool pushedKey(String key) =>
      !_ownerKey(key) &&
      key != taskModeKey &&
      key != feishuSyncKey &&
      key != feishuEstimateKey &&
      !key.startsWith(deviceKeyPrefix);

  /// Runs [change]; if it fails the state is as before, so the engine can
  /// apply the same ops again.
  Future<void> _guard(Future<void> Function() change) async {
    final saved = jsonDecode(jsonEncode(_state)) as Map;
    try {
      await change();
    } catch (_) {
      _state
        ..clear()
        ..addAll(Map<String, dynamic>.from(saved));
      rethrow;
    }
  }

  /// Writes formal values and records what the device now holds.
  Future<void> _write(Map<String, Object?> out) async {
    if (out.isEmpty) return;
    await binding.write(out);
    final now = binding.read();
    for (final key in out.keys) {
      if (now.containsKey(key)) _base[key] = _canon(now[key]);
    }
  }

  @override
  Json get state => _state;

  @override
  bool valid(Json op) => validSettingOp(op);

  @override
  bool erases(Json op) => false;

  @override
  Future<List<Json>> changes() async {
    final ops = <Json>[];
    final local = binding.read();
    final push = _state.remove('push');
    if (device != null && self != null) {
      local['$deviceKeyPrefix$device'] = self!.toJson();
    }
    if (device != null && tools != null) {
      local['$deviceKeyPrefix$device$deviceToolsSuffix'] = tools!.toJson();
    }
    if (device != null && noticeKey != null) {
      local['$deviceKeyPrefix$device$devicePushSuffix'] = noticeKey!.toJson();
    }
    if (device != null && usage != null) {
      local['$deviceKeyPrefix$device$deviceUsageSuffix'] = usage!.toJson();
    }
    local.forEach((key, value) {
      if (!_syncedKey(key)) return;
      // Only this device writes its own entries.
      if (keyOwner(key) case final owner? when owner != device) return;
      final canon = _canon(value);
      // An unset value is not pushed: it would clear what the Space has.
      final forced = pushes(push, key) && value != null;
      // This device's own entries say what it is now. If the Space holds
      // something else for them (a snapshot from before the last change),
      // they go out again even though `_base` matches: nobody else may
      // correct them.
      final stale =
          keyOwner(key) != null &&
          value != null &&
          canon != _canon(_formal[key]);
      if (_base[key] == canon && !forced && !stale) return;
      _base[key] = canon;
      if (canon == _canon(_formal[key]) && !forced) return;
      ops.add({'type': 'setting.set', 'key': key, 'value': value});
      _formal[key] = value;
    });
    return ops;
  }

  @override
  Future<void> apply(List<LoggedOp> ops) => _guard(() async {
    final local = binding.read();
    final out = <String, Object?>{};
    for (final o in ops) {
      final key = o.op['key'] as String;
      final value = o.op['value'];
      if (keyOwner(key) case final owner? when owner != o.from) continue;
      // A local change not sent yet is sent next and wins.
      _formal[key] = value;
      if (!_unsent(local, key) && !o.own) out[key] = value;
    }
    await _write(out);
  });

  @override
  Json snapshot() => {'settings': Map<String, dynamic>.from(_formal)};

  @override
  Future<void> restore(Json snapshot) => _guard(() async {
    final local = binding.read();
    final next = Map<String, dynamic>.from(
      snapshot['settings'] as Map? ?? const {},
    );
    final out = <String, Object?>{};
    for (final e in next.entries) {
      if (!_unsent(local, e.key)) out[e.key] = e.value;
    }
    _formal
      ..clear()
      ..addAll(next);
    await _write(out);
  });
}

/// The phone's synced settings (14 §3.1): what to call the user, the
/// assistant's name and its persona. The persona travels as its portable
/// part: `{style, preset?, summary?, strength, scopes}`; a device keeps what
/// the value leaves out. Quiet hours (`{start, end}` or null) decide how
/// notices arrive here. The Feishu chats come from and go to [feishu]'s
/// selection.
class PhoneSettingsBinding implements SettingsBinding {
  PhoneSettingsBinding(
    this.userName,
    this.persona, [
    this.notice,
    this.owners,
    this.taskMode,
    this.feishu,
    this.feishuSync,
  ]);
  final UserNameStore userName;
  final PersonaStore persona;
  final NoticePrefsStore? notice;

  /// The Space's owner choices as this phone keeps them (S7).
  final OwnerPrefsStore? owners;

  /// The Space's task mode as this phone keeps it.
  final TaskModeStore? taskMode;

  /// The Feishu collection whose chats `feishu.chats` mirrors.
  final FeishuCollection? feishu;

  /// The Space's Feishu switch and estimate as this phone keeps them.
  final FeishuSyncStore? feishuSync;

  /// A `feishu.chats` value that arrived before this phone could hold it
  /// (not signed in, or its chats not bound yet): read back as it is until
  /// then, so it does not look like a change of this phone's, and applied
  /// once Feishu is ready.
  Object? _feishuWaiting;

  /// A `feishu.chats` value being applied now: read back as it is meanwhile,
  /// since the chats half-changed would look like a change of this phone's
  /// and overwrite the Space's choice.
  Object? _feishuApplying;

  /// The last `feishu.chats` value applied here. With no chats left, it is
  /// what this phone holds when it named none: read back so the settings
  /// log's record of it stays true (a chat added again later then counts as
  /// a change).
  Object? _feishuApplied;

  /// Applies run one after another, so an older value never lands after a
  /// newer one.
  Future<void> _feishuTail = Future.value();

  Future<void> _apply(FeishuCollection f, Object? value) async {
    _feishuApplying = value;
    final run = _feishuTail.then((_) => _applyFeishu(f, value));
    _feishuTail = run.catchError((Object _) {});
    try {
      await run;
      _feishuApplied = value;
    } finally {
      if (identical(_feishuApplying, value)) _feishuApplying = null;
    }
  }

  static bool _feishuReady(FeishuCollection f) =>
      f.ingest.auth.authorized &&
      f.ingest.sources.identity == f.ingest.auth.identityKey &&
      f.ingest.sources.generation == f.ingest.auth.generation;

  /// The chats this phone collects; null with none (before the first
  /// discovery, or with the computer pulling): an empty list would clear
  /// the Space's choice.
  static Json? _feishuChats(FeishuCollection f) {
    final sources = f.ingest.sources;
    final chats = [
      for (final id in sources.sources)
        if (sources.checkpoint(id)['paused'] != true &&
            feishuChatId.hasMatch(id))
          id,
    ]..sort();
    if (chats.isEmpty) return null;
    return {
      'chats': chats,
      // Every chat: the computer that pulls finds chats joined later too,
      // never one removed or paused here.
      if (sources.allAccessible) ...{
        'all_accessible': true,
        'excluded': [
          for (final id in {
            ...sources.excludedChats,
            for (final id in sources.sources)
              if (sources.checkpoint(id)['paused'] == true) id,
          })
            if (feishuChatId.hasMatch(id)) id,
        ]..sort(),
      },
    };
  }

  /// Makes this phone collect what [value] names: those chats alone, each
  /// from the start of the Space's window (`feishu.sync`, as the computer
  /// does). A chat already held keeps what it read.
  static Future<void> _applyFeishu(FeishuCollection f, Object? value) async {
    final want = feishuChatsFrom(value);
    if (want == null) return;
    final sources = f.ingest.sources;
    if (want.allAccessible) return _applyFeishuAll(f, want);
    final active = {
      for (final id in sources.sources)
        if (sources.checkpoint(id)['paused'] != true) id,
    };
    final wanted = want.chats.toSet();
    if (setEquals(active, wanted)) return;
    final from = f.ingest.historyFrom();
    if (sources.allAccessible) await sources.setAllAccessible(false);
    for (final id in sources.sources) {
      if (!wanted.contains(id)) await sources.remove(id);
    }
    for (final id in wanted) {
      if (!sources.sources.contains(id)) {
        await sources.select(id, from);
        continue;
      }
      if (sources.checkpoint(id)['paused'] == true) {
        await sources.pause(id, false);
      }
    }
  }

  /// Every accessible chat: this phone keeps finding chats on its scans,
  /// takes up the ones named, and drops the ones excluded elsewhere; one it
  /// paused itself stays paused.
  static Future<void> _applyFeishuAll(
    FeishuCollection f,
    ({List<String> chats, bool allAccessible, List<String> excluded}) want,
  ) async {
    final sources = f.ingest.sources;
    if (!sources.allAccessible) await sources.setAllAccessible(true);
    final excluded = want.excluded.toSet();
    for (final id in excluded) {
      if (sources.sources.contains(id) &&
          sources.checkpoint(id)['paused'] != true) {
        await sources.remove(id);
      }
    }
    final from = f.ingest.historyFrom();
    for (final id in want.chats) {
      if (!excluded.contains(id) &&
          !sources.excluded(id) &&
          !sources.sources.contains(id)) {
        await sources.select(id, from);
      }
    }
  }

  @override
  Map<String, Object?> read() {
    final p = persona.persona;
    final feishu = this.feishu;
    Object? feishuChats;
    var hasFeishu = false;
    if (feishu != null) {
      final waiting = _feishuWaiting;
      if (waiting != null && _feishuReady(feishu)) {
        _feishuWaiting = null;
        unawaited(
          _apply(feishu, waiting).catchError((Object e) {
            debugPrint('settings: Feishu chats not applied ($e)');
          }),
        );
      }
      final applying = _feishuApplying ?? waiting;
      if (applying != null) {
        (feishuChats, hasFeishu) = (applying, true);
      } else if (_feishuReady(feishu)) {
        feishuChats = _feishuChats(feishu);
        // No chats: the Space's own empty choice reads back as it is; any
        // other empty (before discovery, the computer pulling) says nothing.
        if (feishuChats == null &&
            feishuChatsFrom(_feishuApplied)?.chats.isEmpty == true) {
          feishuChats = _feishuApplied;
        }
        hasFeishu = feishuChats != null;
      }
    }
    final sync = feishuSync;
    return {
      if (hasFeishu) feishuChatsKey: feishuChats,
      // Never set here or by the Space: nothing is sent. The estimate is the
      // reading computer's to write.
      if (sync != null && sync.loaded && sync.policyValue != null)
        feishuSyncKey: sync.policyValue,
      // Auto reads as null, so an untouched phone sends nothing.
      if (taskMode case final m?)
        taskModeKey: m.value == TaskMode.auto ? null : m.value.wire,
      if (owners case final o?) ...{
        backgroundOwnerKey: o.of(BackgroundWork.all),
        extractionOwnerKey: o.of(BackgroundWork.extraction),
      },
      if (userName.loaded)
        'user_name': userName.name.isEmpty ? null : userName.name,
      if (notice case final n? when n.loaded)
        'quiet_hours': switch (n.quietHours) {
          final q? => {'start': q.start, 'end': q.end},
          null => null,
        },
      if (persona.loaded) ...{
        'assistant_name': p.name == defaultAssistantName ? null : p.name,
        // The untouched default stays null; a strength or scope change alone
        // still travels (with no style), so every device learns it.
        'persona':
            p.style.isEmpty &&
                p.preset == null &&
                p.strength == const Persona().strength &&
                p.scopes.length == defaultPersonaScopes.length &&
                p.scopes.containsAll(defaultPersonaScopes)
            ? null
            : {
                'style': p.style,
                'preset': ?p.preset,
                'summary': ?p.summary,
                'strength': p.strength.name,
                'scopes': [
                  for (final s in PersonaScope.values)
                    if (p.scopes.contains(s)) s.name,
                ],
              },
      },
    };
  }

  @override
  Future<void> write(Map<String, Object?> values) async {
    if (feishu case final f? when values.containsKey(feishuChatsKey)) {
      final value = values[feishuChatsKey];
      // Unset, or a shape this phone cannot read: it keeps its own chats.
      if (feishuChatsFrom(value) != null) {
        if (_feishuReady(f)) {
          _feishuWaiting = null;
          await _apply(f, value);
        } else {
          _feishuWaiting = value;
        }
      }
    }
    if (feishuSync case final f?) {
      if (values.containsKey(feishuSyncKey)) {
        await f.setPolicy(values[feishuSyncKey]);
      }
      if (values.containsKey(feishuEstimateKey)) {
        await f.setEstimate(values[feishuEstimateKey]);
      }
    }
    if (taskMode case final m? when values.containsKey(taskModeKey)) {
      await m.set(TaskMode.parse(values[taskModeKey]) ?? TaskMode.auto);
    }
    if (owners case final o?) {
      for (final (key, work) in [
        (backgroundOwnerKey, BackgroundWork.all),
        (extractionOwnerKey, BackgroundWork.extraction),
      ]) {
        if (!values.containsKey(key)) continue;
        final v = values[key];
        await o.set(work, v is String ? v : 'auto');
      }
    }
    if (values.containsKey('user_name')) {
      final name = values['user_name'];
      try {
        if (name is String && name.trim().isNotEmpty) {
          await userName.set(name);
        } else if (name == null || name is String) {
          await userName.set('');
        }
      } on ArgumentError {
        // A name another device allows but this one cannot hold (longer,
        // other characters) stays in the formal state only.
      }
    }
    if (notice != null && values.containsKey('quiet_hours')) {
      final value = values['quiet_hours'];
      final quiet = quietHoursFrom(value);
      // A shape this phone cannot read stays in the formal state only.
      if (value == null || quiet != null) await notice!.setQuietHours(quiet);
    }
    if (!values.containsKey('assistant_name') &&
        !values.containsKey('persona')) {
      return;
    }
    // What is not written keeps this device's value, so it must be read.
    if (!persona.loaded) await persona.load();
    final current = persona.persona;
    final name = values.containsKey('assistant_name')
        ? values['assistant_name']
        : current.name;
    final next = values.containsKey('persona')
        ? values['persona']
        : current.toJson();
    final Map? shape = next is Map ? next : null;
    final style = shape?['style'], preset = shape?['preset'];
    final summary = shape?['summary'];
    final newName = name == null
        ? defaultAssistantName
        : name is String && personaNameValid(name)
        ? name
        : current.name;
    try {
      await persona.apply(
        name: newName,
        style: style is String ? style : '',
        summary: summary is String ? summary : null,
        preset: preset is String ? preset : null,
      );
    } on ArgumentError {
      // A persona this device cannot hold stays in the formal state only;
      // the name beside it is its own key and is still taken.
      if (newName != current.name) {
        await persona.apply(
          name: newName,
          style: current.style,
          summary: current.summary,
          preset: current.preset,
        );
      }
      return;
    }
    // An unset persona is the default one, strength and scopes included, so a
    // reset on another device reaches this one too.
    if (values.containsKey('persona') && next == null) {
      await persona.updateStrength(
        strength: const Persona().strength,
        scopes: defaultPersonaScopes,
      );
      return;
    }
    // A name alone leaves strength and scopes as this device has them.
    if (!values.containsKey('persona')) return;
    final strength = PersonaStrength.values
        .where((s) => s.name == shape?['strength'])
        .firstOrNull;
    final scopes = shape?['scopes'];
    if (strength != null || scopes is List) {
      await persona.updateStrength(
        strength: strength,
        scopes: scopes is List
            ? {
                for (final s in PersonaScope.values)
                  if (scopes.contains(s.name)) s,
              }
            : null,
      );
    }
  }
}
