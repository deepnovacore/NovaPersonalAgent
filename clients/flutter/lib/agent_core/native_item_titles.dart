import 'dart:collection';

/// What a Calendar event or Reminders item was called when calendar_list or
/// reminders_list last read it, so the confirm card for an update can name
/// its target. Filled only from what the phone returned, never from the
/// model's arguments; the write itself still goes by id and version. A hit
/// needs the version the update expects, so a card never names an item as
/// it was before a change made since the list.
class NativeItemTitles {
  NativeItemTitles._();

  static const _limit = 500;
  static final _items =
      <
        String,
        LinkedHashMap<String, ({String version, String title, String? list})>
      >{};

  /// Records the rows of one list result for [scope] (`calendar` or
  /// `reminders`), with the name of the calendar or list each sits in.
  static void record(String scope, Object? result) {
    if (result is! Map) return;
    final items = result['items'];
    if (items is! List) return;
    final lists = <String, String>{
      if (result['calendars'] case final List calendars)
        for (final c in calendars)
          if (c is Map && c['id'] is String && c['title'] is String)
            c['id'] as String: c['title'] as String,
    };
    final cache = _items.putIfAbsent(scope, LinkedHashMap.new);
    for (final row in items) {
      if (row is! Map) continue;
      final id = row['id'];
      final title = row['title'];
      final version = row['version'];
      if (id is! String || id.isEmpty || title is! String) continue;
      if (version is! String || version.isEmpty) continue;
      final list = lists[row['calendar_id']];
      cache
        ..remove(id)
        ..[id] = (version: version, title: title, list: list);
    }
    while (cache.length > _limit) {
      cache.remove(cache.keys.first);
    }
  }

  /// The item [id] of [scope] as listed at [version]; null when it was not
  /// listed, or listed at another version.
  static ({String title, String? list})? lookup(
    String scope,
    String id,
    Object? version,
  ) {
    final item = _items[scope]?[id];
    if (item == null || version != item.version) return null;
    return (title: item.title, list: item.list);
  }

  static void clear() => _items.clear();
}
