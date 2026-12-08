import 'dart:convert';

import 'package:flutter/material.dart';

import '../persona/persona.dart';
import '../space/notice_prefs.dart';

// 14 §3.3, 11 §10.1: when the phone joins a Space whose settings differ from
// its own, each difference is a row of the join's conflict list.

/// One differing setting: its conflict key, its name, the Space's value, this
/// phone's, and the synced keys pushed when the user keeps this phone's.
typedef JoinSettingRow = ({
  String key,
  String label,
  String space,
  String phone,
  List<String> keys,
});

Object? _sorted(Object? v) => v is List
    ? [for (final e in v) _sorted(e)]
    : v is Map
    ? {
        for (final k in (v.keys.map((k) => '$k').toList()..sort()))
          k: _sorted(v[k]),
      }
    : v;

/// Key order does not count (14 §3): both ends compare sorted JSON.
String _canon(Object? v) => jsonEncode(_sorted(v));

/// 14 §3.3: the persona's portable part, which both kinds of device keep.
Object? _portable(String key, Object? v) => key == 'persona' && v is Map
    ? {'style': v['style'], 'preset': v['preset']}
    : v;

/// The keys of [keys] both sides set, to different values: the same rule as
/// the desktop's `joinSettingConflicts`. The phone's binding reads a value it
/// never changed as null, so null is "not set" on either side.
List<String> _conflicting(
  List<String> keys,
  Map<String, Object?> space,
  Map<String, Object?> phone,
) => [
  for (final key in keys)
    if (space[key] != null &&
        phone[key] != null &&
        _canon(_portable(key, space[key])) !=
            _canon(_portable(key, phone[key])))
      key,
];

String _personaLabel(Object? persona, String language, {bool full = false}) {
  if (persona is! Map) return '';
  final preset = persona['preset'];
  for (final p in publicPersonaPresets) {
    if (p.id == preset) return presetName(p, language);
  }
  final style = (persona['style'] as String? ?? '').trim();
  if (full) return style;
  final head = style.characters.take(8).toString();
  return head.length < style.length ? '$head…' : head;
}

String _quiet(Object? value) {
  final q = quietHoursFrom(value);
  return q == null ? '—' : '${q.start}–${q.end}';
}

/// The synced settings this phone has a place for where both sides set a
/// value and the values differ. A setting only one side set is no conflict:
/// the other side takes it (14 §3).
List<JoinSettingRow> joinSettingDifferences(
  Map<String, Object?> space,
  Map<String, Object?> phone,
  String language,
) {
  String t(String zh, String en) => language == 'zh' ? zh : en;
  final rows = <JoinSettingRow>[];
  if (_conflicting(const ['user_name'], space, phone).isNotEmpty) {
    rows.add((
      key: 'setting:user_name',
      label: t('你的称呼', 'What I call you'),
      space: space['user_name'] as String? ?? '',
      phone: phone['user_name'] as String? ?? '',
      keys: const ['user_name'],
    ));
  }
  // The assistant: its name and its persona, one row on the phone, though
  // each key is decided as on the desktop. A key not in conflict ends the
  // same whichever is picked (the Space's when it has one, else this
  // phone's), so each side shows what the assistant would then be.
  final assistant = _conflicting(
    const ['assistant_name', 'persona'],
    space,
    phone,
  );
  if (assistant.isNotEmpty) {
    Object? outcome(String key, Map<String, Object?> side) =>
        assistant.contains(key) ? side[key] : space[key] ?? phone[key];
    // Unset is the default assistant, named in the language on screen.
    final fallback = t(defaultAssistantNameZh, defaultAssistantName);
    String nameOf(Object? v) => v is String && v.isNotEmpty ? v : fallback;
    final names = (
      nameOf(outcome('assistant_name', space)),
      nameOf(outcome('assistant_name', phone)),
    );
    final personas = (outcome('persona', space), outcome('persona', phone));
    final short = (
      _personaLabel(personas.$1, language),
      _personaLabel(personas.$2, language),
    );
    // Two styles that start alike are told apart in full.
    final full = short.$1 == short.$2;
    String show(String name, Object? persona) {
      if (names.$1 != names.$2) return name;
      final label = _personaLabel(persona, language, full: full);
      return label.isEmpty ? name : '$name · $label';
    }

    rows.add((
      key: 'setting:assistant',
      label: t('助手形象', 'Assistant'),
      space: show(names.$1, personas.$1),
      phone: show(names.$2, personas.$2),
      keys: assistant,
    ));
  }
  if (_conflicting(const ['quiet_hours'], space, phone).isNotEmpty) {
    rows.add((
      key: 'setting:quiet_hours',
      label: t('免打扰', 'Quiet hours'),
      space: _quiet(space['quiet_hours']),
      phone: _quiet(phone['quiet_hours']),
      keys: const ['quiet_hours'],
    ));
  }
  return rows;
}
