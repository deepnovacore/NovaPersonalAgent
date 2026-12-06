import 'dart:convert';

import 'package:flutter/material.dart';

import '../persona/persona.dart';
import 'theme.dart';
import 'motion.dart';

// Board C ③ (S6): when the phone joins a Space whose settings differ from its
// own, it asks once which side to keep (14 §3.3).

/// One differing setting: its name, the Space's value, this phone's.
typedef JoinSettingRow = ({String label, String space, String phone});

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
      label: t('你的称呼', 'What I call you'),
      space: spaceName,
      phone: phoneName,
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
      label: t('助手形象', 'Assistant'),
      space: show(names.$1, space['persona']),
      phone: show(names.$2, phone['persona']),
    ));
  }
  return rows;
}

/// Asks which side's settings to keep; true for this phone's. No sheet, and
/// false, when nothing differs.
Future<bool> chooseJoinSettings(
  BuildContext context, {
  required String language,
  required List<JoinSettingRow> rows,
}) async {
  if (rows.isEmpty) return false;
  final usePhone = await showNovaSheet<bool>(
    context,
    isDismissible: false,
    enableDrag: false,
    isScrollControlled: true,
    backgroundColor: Nova.sheet,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
    ),
    builder: (_) => _JoinSettingsSheet(language: language, rows: rows),
  );
  return usePhone == true;
}

class _JoinSettingsSheet extends StatefulWidget {
  const _JoinSettingsSheet({required this.language, required this.rows});
  final String language;
  final List<JoinSettingRow> rows;
  @override
  State<_JoinSettingsSheet> createState() => _JoinSettingsSheetState();
}

class _JoinSettingsSheetState extends State<_JoinSettingsSheet> {
  bool usePhone = false;
  String t(String zh, String en) => widget.language == 'zh' ? zh : en;

  Widget _row(
    List<Widget> cells, {
    bool last = false,
    bool header = false,
  }) => Container(
    padding: EdgeInsets.symmetric(horizontal: 16, vertical: header ? 10 : 12),
    decoration: BoxDecoration(
      border: last ? null : Border(bottom: BorderSide(color: Nova.separator)),
    ),
    child: Row(children: [for (final c in cells) Expanded(child: c)]),
  );

  Widget _option(bool value, String label, {bool last = false}) => InkWell(
    onTap: () => setState(() => usePhone = value),
    child: Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
      decoration: BoxDecoration(
        border: last ? null : Border(bottom: BorderSide(color: Nova.separator)),
      ),
      child: Row(
        children: [
          Radio<bool>(
            key: ValueKey('join.settings.${value ? 'phone' : 'space'}'),
            value: value,
            activeColor: Nova.accent,
          ),
          const SizedBox(width: 4),
          Expanded(child: Text(label, style: NovaText.body)),
        ],
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final header = TextStyle(color: Nova.tertiary, fontSize: 12);
    final cell = TextStyle(color: Nova.text, fontSize: 15);
    final rows = widget.rows;
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 12, 20, 12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Center(
              child: Container(
                width: 36,
                height: 5,
                decoration: BoxDecoration(
                  color: Nova.separator,
                  borderRadius: BorderRadius.circular(3),
                ),
              ),
            ),
            const SizedBox(height: 16),
            Text(
              t('这两处设置不一样', 'These settings differ'),
              style: TextStyle(
                color: Nova.text,
                fontSize: 20,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 16),
            ClipRRect(
              borderRadius: BorderRadius.circular(12),
              child: ColoredBox(
                color: Nova.sheetCell,
                child: Column(
                  children: [
                    _row(header: true, [
                      const SizedBox.shrink(),
                      Text(t('Space 里', 'In the Space'), style: header),
                      Text(t('这部手机', 'This phone'), style: header),
                    ]),
                    for (var i = 0; i < rows.length; i++)
                      _row(last: i == rows.length - 1, [
                        Text(
                          rows[i].label,
                          style: cell.copyWith(color: Nova.secondary),
                        ),
                        Text(rows[i].space, style: cell),
                        Text(rows[i].phone, style: cell),
                      ]),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 16),
            ClipRRect(
              borderRadius: BorderRadius.circular(12),
              child: ColoredBox(
                color: Nova.sheetCell,
                child: RadioGroup<bool>(
                  groupValue: usePhone,
                  onChanged: (v) => setState(() => usePhone = v ?? false),
                  child: Column(
                    children: [
                      _option(false, t('用 Space 里的', 'Use the Space’s')),
                      _option(
                        true,
                        t('用这部手机的', 'Use this phone’s'),
                        last: true,
                      ),
                    ],
                  ),
                ),
              ),
            ),
            const SizedBox(height: 16),
            SizedBox(
              height: 52,
              child: FilledButton(
                key: const ValueKey('join.settings.continue'),
                style: FilledButton.styleFrom(
                  backgroundColor: Nova.accent,
                  foregroundColor: Nova.onAccent,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14),
                  ),
                  textStyle: const TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                onPressed: () => Navigator.pop(context, usePhone),
                child: Text(t('继续', 'Continue')),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
