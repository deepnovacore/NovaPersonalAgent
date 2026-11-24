import 'dart:convert';

import 'snapshot_item.dart';

/// One snapshot of the agent browser's page, as returned by `tree()` of
/// assets/browser/page.js (docs/browser-tools.md, section 2). Page content is
/// untrusted: parsing is bounded and never throws on a bad item.
class PageSnapshot {
  const PageSnapshot({
    required this.id,
    required this.url,
    required this.title,
    required this.viewportWidth,
    required this.viewportHeight,
    required this.scrollY,
    required this.scrollMax,
    required this.truncated,
    required this.items,
  });

  static const maxItems = 400;
  static const _roles = {
    'link',
    'button',
    'textbox',
    'searchbox',
    'checkbox',
    'radio',
    'select',
    'option',
    'tab',
    'menuitem',
    'switch',
    'frame',
    'other',
  };

  final String id, url, title;
  final double viewportWidth, viewportHeight, scrollY, scrollMax;
  final bool truncated;
  final List<SnapshotItem> items;

  /// Accepts the decoded map or its JSON text. Unknown keys and malformed
  /// items are ignored; a wrong overall shape is `browser_snapshot_invalid`.
  factory PageSnapshot.parse(Object? json) {
    const invalid = FormatException('browser_snapshot_invalid');
    if (json is String) {
      try {
        json = jsonDecode(json);
      } on FormatException {
        throw invalid;
      }
    }
    if (json is! Map) throw invalid;
    final id = json['snapshot'], raw = json['items'];
    if (id is! String || id.isEmpty || id.length > 64 || raw is! List) {
      throw invalid;
    }
    final items = <SnapshotItem>[];
    final seen = <int>{};
    for (final entry in raw) {
      if (items.length >= maxItems) break;
      final item = entry is Map ? _item(entry) : null;
      if (item != null && seen.add(item.index)) items.add(item);
    }
    final viewport = json['viewport'], scroll = json['scroll'];
    return PageSnapshot(
      id: id,
      url: _text(json['url'], 4096) ?? '',
      title: _text(json['title'], 200) ?? '',
      viewportWidth: _number(viewport is Map ? viewport['w'] : null),
      viewportHeight: _number(viewport is Map ? viewport['h'] : null),
      scrollY: _number(scroll is Map ? scroll['y'] : null),
      scrollMax: _number(scroll is Map ? scroll['max'] : null),
      truncated: json['truncated'] == true || raw.length > items.length,
      items: List.unmodifiable(items),
    );
  }

  static SnapshotItem? _item(Map<Object?, Object?> json) {
    final index = _int(json['i']), role = json['role'];
    final length = _int(json['length']), form = _int(json['form']);
    if (index == null || index < 1 || index > 100000 || role is! String) {
      return null;
    }
    final sensitive = json['sensitive'] == true;
    return SnapshotItem(
      index: index,
      role: _roles.contains(role) ? role : 'other',
      name: _text(json['name'], 120) ?? '',
      x: _number(json['x']),
      y: _number(json['y']),
      w: _number(json['w']),
      h: _number(json['h']),
      // A sensitive value is dropped even if a page script emitted one.
      value: sensitive ? null : _text(json['value'], 200),
      href: _text(json['href'], 2000),
      length: length != null && length >= 0 ? length : null,
      form: form != null && form > 0 ? form : null,
      sensitive: sensitive,
      submit: json['submit'] == true,
      inForm: json['in_form'] == true,
      crossOrigin: json['cross_origin'] == true,
      disabled: json['disabled'] == true,
      checked: _flag(json['checked']),
      selected: _flag(json['selected']),
      expanded: _flag(json['expanded']),
    );
  }

  // Whole numbers only; a platform codec may deliver them as doubles.
  static int? _int(Object? value) =>
      value is num && value.isFinite && value == value.truncateToDouble()
      ? value.toInt()
      : null;

  static bool? _flag(Object? value) => value is bool ? value : null;

  static double _number(Object? value) =>
      value is num && value.isFinite ? value.toDouble() : 0;

  static String? _text(Object? value, int max) => value is! String
      ? null
      : value.length > max
      ? value.substring(0, max)
      : value;

  /// The item a model reference names: `@e12`, `e12` or `12`.
  SnapshotItem? item(String ref) {
    final match = RegExp(r'^(?:@?e)?(\d{1,6})$').firstMatch(ref.trim());
    if (match == null) return null;
    final index = int.parse(match[1]!);
    for (final item in items) {
      if (item.index == index) return item;
    }
    return null;
  }

  /// The text the model reads: one line per item, then the scroll position.
  /// Stops at [maxChars] and says so.
  String render({int maxChars = 12000}) {
    final host = Uri.tryParse(url)?.host ?? '';
    final out = StringBuffer();
    var cut = truncated;
    for (final item in items) {
      final line = _line(item, host);
      if (out.length + line.length + 1 > maxChars) {
        cut = true;
        break;
      }
      out.writeln(line);
    }
    if (cut) out.writeln('… truncated');
    out.write('scroll ${scrollY.round()}/${scrollMax.round()}');
    return out.toString();
  }

  static String _line(SnapshotItem item, String host) {
    final out = StringBuffer(
      '${item.ref} ${item.role} "${_quote(item.name, 120)}"',
    );
    final value = item.value;
    if (value != null && value.isNotEmpty) {
      out.write(' = "${_quote(value, 80)}"');
    }
    final target = Uri.tryParse(item.href ?? '')?.host ?? '';
    if (target.isNotEmpty && target != host) out.write(' → $target');
    final flags = [
      if (item.sensitive) 'sensitive, ${item.length ?? 0} chars',
      if (item.crossOrigin) 'cross-origin, not readable',
      if (item.submit) 'submit',
      if (item.checked == true) 'checked',
      if (item.selected == true) 'selected',
      if (item.expanded != null) item.expanded! ? 'expanded' : 'collapsed',
      if (item.disabled) 'disabled',
    ];
    if (flags.isNotEmpty) out.write(' [${flags.join(', ')}]');
    return out.toString();
  }

  // Page text is data: keep it on one line and inside its quotes.
  static String _quote(String text, int max) {
    final flat = text
        .replaceAll(RegExp(r'\s+'), ' ')
        .replaceAll('"', "'")
        .trim();
    return flat.length > max ? '${flat.substring(0, max)}…' : flat;
  }
}
