import 'dart:convert';

import '../ledger/replay.dart' show Json;
import '../persona/persona.dart';
import '../persona/user_name.dart';
import 'op_log.dart';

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
};

/// S7 owner chooser: `auto` or a member device id.
const backgroundOwnerKey = 'background.owner';

/// Per-device entries `device.<id>` = `{name, model, joinedAt}`, written only
/// by that device (14 §3.1).
const deviceKeyPrefix = 'device.';

class DeviceInfo {
  const DeviceInfo({required this.name, required this.model, this.joinedAt});
  final String name, model;
  final String? joinedAt;

  Json toJson() => {
    'name': name,
    'model': model,
    if (joinedAt != null) 'joinedAt': joinedAt,
  };

  static DeviceInfo? fromJson(Object? v) =>
      v is Map &&
          v['name'] is String &&
          v['model'] is String &&
          (v['joinedAt'] == null || v['joinedAt'] is String)
      ? DeviceInfo(
          name: v['name'] as String,
          model: v['model'] as String,
          joinedAt: v['joinedAt'] as String?,
        )
      : null;
}

bool _syncedKey(Object? key) =>
    key is String &&
    (syncedSettings.contains(key) ||
        key.startsWith(deviceKeyPrefix) && key.length > deviceKeyPrefix.length);

/// The synced settings this device has a place for.
abstract interface class SettingsBinding {
  /// Current local values, only keys this device keeps.
  Map<String, Object?> read();

  /// Takes formal values; keys this device has no place for are ignored.
  Future<void> write(Map<String, Object?> values);
}

bool validSettingOp(Json op) =>
    op['type'] == 'setting.set' &&
    _syncedKey(op['key']) &&
    (!(op['key'] as String).startsWith(deviceKeyPrefix) ||
        op['value'] == null ||
        DeviceInfo.fromJson(op['value']) != null) &&
    (op['key'] != backgroundOwnerKey ||
        op['value'] == null ||
        op['value'] is String);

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
      if ((e.key as String).startsWith(deviceKeyPrefix))
        if (DeviceInfo.fromJson(e.value) case final info?)
          (e.key as String).substring(deviceKeyPrefix.length): info,
  };

  /// `auto` unless a member was chosen (S7, `SpaceSync.ownerPreference`).
  String get backgroundOwner => _formal[backgroundOwnerKey] is String
      ? _formal[backgroundOwnerKey] as String
      : 'auto';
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
      (pushPending && pushedKey(key) && local[key] != null ||
          _base.containsKey(key) && _canon(local[key]) != _base[key]);

  /// Whether "use this device's settings" asked for the next round to write
  /// every value of this device to the Space (14 §3.3).
  bool get pushPending => _state['push'] == true;

  /// 14 §3.3: the next round writes all of this device's values, even those
  /// equal to the Space's, and keeps them over what it reads first. Not the
  /// owner choice, not the device entries.
  void pushLocal() => _state['push'] = true;

  static bool pushedKey(String key) =>
      key != backgroundOwnerKey && !key.startsWith(deviceKeyPrefix);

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
    final push = pushPending;
    _state.remove('push');
    if (device != null && self != null) {
      local['$deviceKeyPrefix$device'] = self!.toJson();
    }
    local.forEach((key, value) {
      if (!_syncedKey(key)) return;
      // Only this device writes its own entry.
      if (key.startsWith(deviceKeyPrefix) && key != '$deviceKeyPrefix$device') {
        return;
      }
      final canon = _canon(value);
      // An unset value is not pushed: it would clear what the Space has.
      final forced = push && pushedKey(key) && value != null;
      if (_base[key] == canon && !forced) return;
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
      if (key.startsWith(deviceKeyPrefix) &&
          key != '$deviceKeyPrefix${o.from}') {
        continue;
      }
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
/// the value leaves out.
class PhoneSettingsBinding implements SettingsBinding {
  PhoneSettingsBinding(this.userName, this.persona);
  final UserNameStore userName;
  final PersonaStore persona;

  @override
  Map<String, Object?> read() {
    final p = persona.persona;
    return {
      if (userName.loaded)
        'user_name': userName.name.isEmpty ? null : userName.name,
      if (persona.loaded) ...{
        'assistant_name': p.name == defaultAssistantName ? null : p.name,
        'persona': p.style.isEmpty && p.preset == null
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
