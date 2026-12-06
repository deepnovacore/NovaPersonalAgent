import 'dart:convert';

import 'package:flutter/material.dart';

import '../persona/persona.dart';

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

String _canon(Object? v) => jsonEncode(v);

String _personaLabel(Object? persona, String language) {
  if (persona is! Map) return '';
  final preset = persona['preset'];
  for (final p in publicPersonaPresets) {
    if (p.id == preset) return presetName(p, language);
  }
  final style = (persona['style'] as String? ?? '').trim();
  final head = style.characters.take(8).toString();
  return head.length < style.length ? '$head…' : head;
}

/// The synced settings where both sides have a value and the values differ.
/// A setting only one side has is no conflict: the other side takes it.
List<JoinSettingRow> joinSettingDifferences(
  Map<String, Object?> space,
  Map<String, Object?> phone,
  String language,
) {
  String t(String zh, String en) => language == 'zh' ? zh : en;
  final rows = <JoinSettingRow>[];
  final spaceName = space['user_name'], phoneName = phone['user_name'];
  if (spaceName is String && phoneName is String && spaceName != phoneName) {
    rows.add((
      key: 'setting:user_name',
      label: t('你的称呼', 'What I call you'),
      space: spaceName,
      phone: phoneName,
      keys: const ['user_name'],
    ));
  }
  // The assistant: its name, and its persona's style and template (what
  // both kinds of device keep).
  Object? portable(Object? p) =>
      p is Map ? {'style': p['style'], 'preset': p['preset']} : null;
  // Unset is the default assistant, named in the language on screen.
  final fallback = t(defaultAssistantNameZh, defaultAssistantName);
  String nameOf(Object? v) => v is String && v.isNotEmpty ? v : fallback;
  final names = (
    nameOf(space['assistant_name']),
    nameOf(phone['assistant_name']),
  );
  final personas = (portable(space['persona']), portable(phone['persona']));
  final spaceSet = space['assistant_name'] != null || space['persona'] != null;
  final phoneSet = phone['assistant_name'] != null || phone['persona'] != null;
  if (spaceSet &&
      phoneSet &&
      (names.$1 != names.$2 || _canon(personas.$1) != _canon(personas.$2))) {
    String show(String name, Object? persona) {
      if (names.$1 != names.$2) return name;
      final label = _personaLabel(persona, language);
      return label.isEmpty ? name : '$name · $label';
    }

    rows.add((
      key: 'setting:assistant',
      label: t('助手形象', 'Assistant'),
      space: show(names.$1, space['persona']),
      phone: show(names.$2, phone['persona']),
      keys: const ['assistant_name', 'persona'],
    ));
  }
  return rows;
}
