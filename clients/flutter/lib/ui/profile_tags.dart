import 'dart:async';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../context/display_contract.dart' show profileEntryKey;

final _legacySeparator = RegExp(r'[：:]');

List<String>? _refs(Object? value) {
  if (value is! List) return null;
  final refs = value.whereType<String>().toList();
  return refs.isEmpty ? null : refs;
}

/// Interests in display shape `{label, detail, id?, added_at?}`. Accepts the
/// structured contract items, legacy `{text}` maps and legacy
/// "label：detail" strings; anything else is skipped.
List<Map<String, dynamic>> profileInterestItems(Object? raw) {
  Map<String, dynamic>? split(String text) {
    text = text.trim();
    if (text.isEmpty) return null;
    final at = _legacySeparator.firstMatch(text);
    return at == null || at.start == 0
        ? {'label': text, 'detail': ''}
        : {
            'label': text.substring(0, at.start).trim(),
            'detail': text.substring(at.end).trim(),
          };
  }

  Map<String, dynamic>? one(Object? item) {
    if (item is String) return split(item);
    if (item is! Map) return null;
    final label = item['label'];
    if (label is! String) {
      return item['text'] is String ? split(item['text'] as String) : null;
    }
    if (label.trim().isEmpty) return null;
    return {
      if (item['id'] is String) 'id': item['id'],
      'label': label.trim(),
      'detail': item['detail'] is String
          ? (item['detail'] as String).trim()
          : '',
      if (item['added_at'] is String) 'added_at': item['added_at'],
      'refs': ?_refs(item['refs']),
    };
  }

  return [for (final item in raw is List ? raw : const []) ?one(item)];
}

/// Keywords in display shape `{text, id?, added_at?}`; accepts plain strings.
List<Map<String, dynamic>> profileKeywordItems(Object? raw) => [
  for (final item in raw is List ? raw : const [])
    if (item is String && item.trim().isNotEmpty)
      {'text': item.trim()}
    else if (item is Map &&
        item['text'] is String &&
        (item['text'] as String).trim().isNotEmpty)
      {
        if (item['id'] is String) 'id': item['id'],
        'text': (item['text'] as String).trim(),
        if (item['added_at'] is String) 'added_at': item['added_at'],
        'refs': ?_refs(item['refs']),
      },
];

/// Read-only keyword chips and expandable interest chips. Items added since
/// the last visit (by `added_at`) carry a "new" mark; the first visit marks
/// nothing. The visit time is kept per [scope] in shared preferences.
class ProfileTags extends StatefulWidget {
  const ProfileTags({
    super.key,
    required this.scope,
    required this.keywords,
    required this.interests,
    this.language = 'zh',
    this.now,
    this.onKeywordSources,
    this.onInterestSources,
    this.onInterestSourcesFor,
  });

  /// Separates the visit time of different profiles: one per Space and
  /// profile identity, never shared between them.
  final String scope;

  /// Opens the source messages of a whole group; null hides the entry
  /// (paired phones cannot open Host originals).
  final VoidCallback? onKeywordSources, onInterestSources;

  /// Opens the source messages of one interest, shown when it is expanded.
  final void Function(Map<String, dynamic> item)? onInterestSourcesFor;
  final List<Map<String, dynamic>> keywords, interests;
  final String language;

  /// Overrides the clock for tests.
  final DateTime? now;

  @override
  State<ProfileTags> createState() => _ProfileTagsState();
}

class _ProfileTagsState extends State<ProfileTags> {
  /// Milliseconds of the previous visit; null until read or on a first visit.
  int? _seen;
  final _open = <String>{};

  String t(String zh, String en) => widget.language == 'zh' ? zh : en;

  /// A keyword that names an interest shows once, as the interest.
  List<Map<String, dynamic>> get _keywords {
    final interests = {
      for (final item in widget.interests)
        profileEntryKey(item['label'] as String),
    };
    return [
      for (final item in widget.keywords)
        if (!interests.contains(profileEntryKey(item['text'] as String))) item,
    ];
  }

  String get _key => 'profile_seen_at.${widget.scope}';

  @override
  void initState() {
    super.initState();
    unawaited(_visit());
  }

  static int? _at(Map item) => item['added_at'] is String
      ? DateTime.tryParse(item['added_at'] as String)?.millisecondsSinceEpoch
      : null;

  Future<void> _visit() async {
    try {
      // Nothing to have seen yet: the first visit with items comes later.
      if (widget.keywords.isEmpty && widget.interests.isEmpty) return;
      final storage = await SharedPreferences.getInstance();
      final previous = storage.getInt(_key);
      final now = (widget.now ?? DateTime.now()).millisecondsSinceEpoch;
      final latest = [
        now,
        for (final item in [..._keywords, ...widget.interests]) ?_at(item),
      ].reduce((a, b) => a > b ? a : b);
      await storage.setInt(_key, latest);
      if (mounted && previous != null) setState(() => _seen = previous);
    } catch (_) {
      // Without storage nothing is marked new.
    }
  }

  bool _isNew(Map item) {
    final at = _at(item);
    return _seen != null && at != null && at > _seen!;
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final now = widget.now ?? DateTime.now();
    final weekAgo = now
        .subtract(const Duration(days: 7))
        .millisecondsSinceEpoch;
    final recent = [
      for (final item in widget.interests)
        if (_isNew(item) && _at(item)! >= weekAgo)
          (at: _at(item)!, name: item['label'] as String),
      for (final item in _keywords)
        if (_isNew(item) && _at(item)! >= weekAgo)
          (at: _at(item)!, name: item['text'] as String),
    ]..sort((a, b) => b.at.compareTo(a.at));
    final names = [for (final item in recent.take(2)) item.name];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (names.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: Text(
              t(
                '这周我注意到你开始关心 ${names.join('、')}',
                'This week I noticed you have started to care about ${names.join(' and ')}',
              ),
              key: const ValueKey('profile-tags-recent'),
              style: TextStyle(
                fontSize: 13,
                height: 1.5,
                color: scheme.onSurfaceVariant,
              ),
            ),
          ),
        if (widget.interests.isNotEmpty) ...[
          _heading(context, t('关注', 'Interests')),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final (index, item) in widget.interests.indexed)
                _interest(context, item, '${item['id'] ?? 'i$index'}'),
            ],
          ),
          for (final (index, item) in widget.interests.indexed)
            if (_open.contains('${item['id'] ?? 'i$index'}'))
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if ('${item['detail']}'.isNotEmpty)
                      Text(
                        '${item['detail']}',
                        key: ValueKey(
                          'profile-interest-detail-${item['id'] ?? 'i$index'}',
                        ),
                        style: TextStyle(
                          fontSize: 13,
                          height: 1.55,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    if (widget.onInterestSourcesFor != null &&
                        item['refs'] is List)
                      _sources(
                        context,
                        ValueKey(
                          'profile-interest-sources-${item['id'] ?? 'i$index'}',
                        ),
                        t(
                          '查看「${item['label']}」的来源 ›',
                          'Sources for ${item['label']} ›',
                        ),
                        () => widget.onInterestSourcesFor!(item),
                      ),
                  ],
                ),
              ),
          if (widget.onInterestSources != null)
            _sources(
              context,
              const ValueKey('profile-interests-sources'),
              t('查看关注的来源 ›', 'Sources for interests ›'),
              widget.onInterestSources!,
            ),
          const SizedBox(height: 16),
        ],
        if (_keywords.isNotEmpty) ...[
          _heading(context, t('关键词', 'Keywords')),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final (index, item) in _keywords.indexed)
                Container(
                  key: ValueKey('profile-keyword-${item['id'] ?? 'k$index'}'),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 5,
                  ),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(color: scheme.outlineVariant),
                  ),
                  child: _label(
                    context,
                    item['text'] as String,
                    scheme.onSurfaceVariant,
                    _isNew(item),
                  ),
                ),
            ],
          ),
          if (widget.onKeywordSources != null)
            _sources(
              context,
              const ValueKey('profile-keywords-sources'),
              t('查看关键词的来源 ›', 'Sources for keywords ›'),
              widget.onKeywordSources!,
            ),
        ],
      ],
    );
  }

  Widget _sources(
    BuildContext context,
    Key key,
    String label,
    VoidCallback onTap,
  ) => Align(
    alignment: Alignment.centerLeft,
    child: TextButton(
      key: key,
      style: TextButton.styleFrom(
        padding: const EdgeInsets.symmetric(vertical: 4),
        minimumSize: Size.zero,
        tapTargetSize: MaterialTapTargetSize.padded,
        textStyle: const TextStyle(fontSize: 12),
      ),
      onPressed: onTap,
      child: Text(label),
    ),
  );

  Widget _heading(BuildContext context, String text) => Padding(
    padding: const EdgeInsets.only(bottom: 8),
    child: Text(
      text,
      style: TextStyle(
        fontSize: 11,
        fontWeight: FontWeight.w600,
        color: Theme.of(context).colorScheme.onSurfaceVariant,
      ),
    ),
  );

  Widget _interest(BuildContext context, Map item, String id) {
    final scheme = Theme.of(context).colorScheme;
    final open = _open.contains(id);
    // Expands for a detail, or for its own sources.
    final detail =
        '${item['detail']}'.isNotEmpty ||
        widget.onInterestSourcesFor != null && item['refs'] is List;
    return Material(
      key: ValueKey('profile-interest-$id'),
      color: open
          ? scheme.primary.withValues(alpha: .14)
          : scheme.primary.withValues(alpha: .07),
      shape: StadiumBorder(
        side: BorderSide(color: scheme.primary.withValues(alpha: .3)),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: detail
            ? () => setState(() => open ? _open.remove(id) : _open.add(id))
            : null,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 5),
          child: _label(
            context,
            item['label'] as String,
            scheme.primary,
            _isNew(item),
            trailing: detail
                ? Icon(
                    open
                        ? CupertinoIcons.chevron_up
                        : CupertinoIcons.chevron_down,
                    size: 15,
                    color: scheme.primary,
                  )
                : null,
          ),
        ),
      ),
    );
  }

  Widget _label(
    BuildContext context,
    String text,
    Color color,
    bool fresh, {
    Widget? trailing,
  }) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Flexible(
        child: Text(
          text,
          style: TextStyle(
            fontSize: 13,
            color: color,
            fontWeight: FontWeight.w500,
          ),
        ),
      ),
      if (fresh) ...[
        const SizedBox(width: 6),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
          decoration: BoxDecoration(
            color: Theme.of(context).colorScheme.primary,
            borderRadius: BorderRadius.circular(4),
          ),
          child: Text(
            t('新', 'New'),
            style: TextStyle(
              fontSize: 10,
              fontWeight: FontWeight.w600,
              color: Theme.of(context).colorScheme.onPrimary,
            ),
          ),
        ),
      ],
      if (trailing != null) ...[const SizedBox(width: 2), trailing],
    ],
  );
}
