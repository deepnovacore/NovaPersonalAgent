import 'display_contract.dart' show profileEntryIds, profileEntryKey;
import 'profile_text.dart';

/// Appended profile sections and their display-contract id prefixes.
const profileItemSections = {
  'work': 'w',
  'interests': 'i',
  'keywords': 'k',
  'style': 's',
};

/// Sections kept only in the profile state: observed and compacted like the
/// others, never published as an entry. Style is shown only through the
/// about's second paragraph.
const profileInternalSections = {'style'};

/// Display caps; compaction converges each section to these.
const profileDisplayCaps = {
  'work': 6,
  'interests': 8,
  'keywords': 6,
  'style': 5,
};

/// Appended items kept per section between compactions. Compaction is due
/// long before this (at twice the display cap); it only bounds storage when
/// compaction keeps failing. The newest items win.
const profileStoredCap = 48;

/// Labels of the stored profile sections.
const profileSectionLabels = {
  'about': '个人概况',
  'work': '工作',
  'interests': '兴趣偏好',
  'keywords': '关键词',
  'style': '风格',
};

const _textLimits = {
  'work': {'title': 80, 'text': 500},
  'interests': {'label': 24, 'detail': 120},
  'keywords': {'text': 24},
  'style': {'text': 160},
};

/// The field whose normalized text identifies an item (runtime projection:
/// work by title, interests by label, keywords by text).
String profileItemName(String section, Map item) =>
    '${item[section == 'interests'
        ? 'label'
        : section == 'work'
        ? 'title'
        : 'text']}';

/// Base id of an item: profileEntryIds without the repeat suffix.
String profileItemBaseId(String section, String name) =>
    profileEntryIds(profileItemSections[section]!, [name]).single;

final _datePattern = RegExp(r'^\d{4}-\d{1,2}-\d{1,2}$|^\d{1,2}[/月]\d{1,2}日?$');
final _versionPattern = RegExp(r'^v?\d+(?:\.\d+)+$', caseSensitive: false);
final _countPattern = RegExp(r'^\d+(?:\s*[a-z%]+|[条个次人天周月年项])?$');

/// A model-proposed item in host shape, or null when it does not fit the
/// display contract. Over-long free text is shortened; over-long names drop
/// the item. Refs are kept as given; grounding is checked by the caller.
Map<String, dynamic>? profileCandidate(String section, Object? raw) {
  if (!profileItemSections.containsKey(section) || raw is! Map) return null;
  final limits = _textLimits[section]!;
  final result = <String, dynamic>{};
  for (final field in limits.keys) {
    final value = raw[field];
    final required = field != 'detail';
    if (value == null && !required) {
      result[field] = '';
      continue;
    }
    if (value is! String) return null;
    var text = profileSafeText(value).replaceAll(RegExp(r'\s+'), ' ').trim();
    if (text.replaceAll('[redacted]', '').trim().isEmpty) {
      if (required) return null;
      text = '';
    }
    final limit = limits[field]!;
    final name = field == 'title' || field == 'label' || section == 'keywords';
    if (text.length > limit) {
      if (name) return null;
      text = text.substring(0, limit).trimRight();
    }
    result[field] = text;
  }
  if (section == 'keywords') {
    final text = result['text'] as String;
    // Words with digits (Web3, B2B) pass; dates, versions and counts do not.
    if (text.length < 2 ||
        _datePattern.hasMatch(text) ||
        _versionPattern.hasMatch(text) ||
        _countPattern.hasMatch(text.toLowerCase())) {
      return null;
    }
  }
  final refs = raw['refs'];
  if (refs is! List || refs.isEmpty || refs.any((ref) => ref is! String)) {
    return null;
  }
  result['refs'] = refs.cast<String>().toSet().toList();
  return result;
}

/// Newest first, by `added_at`, then by position (later is newer).
List<Map<String, dynamic>> newestProfileItems(
  List<Map<String, dynamic>> items,
) {
  final indexed = items.indexed.toList()
    ..sort((a, b) {
      final time = '${b.$2['added_at'] ?? ''}'.compareTo(
        '${a.$2['added_at'] ?? ''}',
      );
      return time != 0 ? time : b.$1.compareTo(a.$1);
    });
  return [for (final item in indexed) item.$2];
}

/// Text shown for a section: the newest items within the display cap.
String profileSectionText(String section, List<Map<String, dynamic>> items) {
  final shown = newestProfileItems(items).take(profileDisplayCaps[section]!);
  final lines = [
    for (final item in shown)
      switch (section) {
        'work' =>
          '${item['title']}${'${item['text']}'.isEmpty ? '' : '：${item['text']}'}',
        'interests' =>
          '${item['label']}${'${item['detail'] ?? ''}'.isEmpty ? '' : '：${item['detail']}'}',
        _ => '${item['text']}',
      },
  ];
  final text = lines.join(section == 'keywords' ? '、' : '\n');
  return text.length <= 4000 ? text : text.substring(0, 4000);
}

/// Keys equal after normalization are the same item.
bool sameProfileItem(String section, Map a, Map b) =>
    profileEntryKey(profileItemName(section, a)) ==
    profileEntryKey(profileItemName(section, b));
