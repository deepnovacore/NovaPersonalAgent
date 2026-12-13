import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'strings.dart';
import '../personal/local_news.dart';
import 'components.dart' show showNovaActions;
import 'theme.dart';

/// Inline only: updating news preferences never records personal facts.
/// As a sheet ([heading]) it asks what to follow, offers [suggestions] to
/// add with a tap and says what the words do; inline it is a plain row.
class NewsInterests extends StatefulWidget {
  const NewsInterests({
    super.key,
    required this.news,
    required this.configure,
    this.available = true,
    this.language = 'en',
    this.suggestions = const [],
    this.heading = false,
  });
  final Map news;
  final Future<void> Function(List<String>) configure;
  final bool available;
  final String language;
  final List<String> suggestions;
  final bool heading;

  @override
  State<NewsInterests> createState() => _NewsInterestsState();
}

class _NewsInterestsState extends State<NewsInterests> {
  final _word = TextEditingController();
  bool _busy = false, _failed = false;
  String t(String text) => tr(widget.language, text);
  List<String> get _interests => newsInterestWords(widget.news);

  Future<void> _save(List<String> values, {bool added = false}) async {
    if (_busy || !widget.available) return;
    setState(() {
      _busy = true;
      _failed = false;
    });
    try {
      await widget.configure(values);
      if (mounted && added) _word.clear();
    } catch (_) {
      if (mounted) setState(() => _failed = true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _add([String? value]) {
    final word = (value ?? _word.text).trim(), interests = _interests;
    if (word.isEmpty ||
        interests.contains(word) ||
        interests.length >= newsInterestLimit) {
      return;
    }
    _save([...interests, word], added: value == null);
  }

  @override
  Widget build(BuildContext context) {
    final interests = _interests, active = widget.available && !_busy;
    final room = active && interests.length < newsInterestLimit;
    final suggestions = widget.suggestions
        .where((word) => !interests.contains(word))
        .toList();
    final field = TextField(
      key: const ValueKey('news.interest.word'),
      controller: _word,
      enabled: room,
      maxLength: 100,
      textInputAction: TextInputAction.done,
      style: TextStyle(fontSize: 15, color: Nova.text),
      decoration: InputDecoration(
        isDense: true,
        counterText: '',
        filled: widget.heading,
        fillColor: Nova.inset,
        hintText: t(widget.heading ? 'Add a word or phrase' : 'Add interest'),
        border: widget.heading
            ? OutlineInputBorder(
                borderRadius: BorderRadius.circular(NovaRadius.panel),
                borderSide: BorderSide.none,
              )
            : null,
        suffixIcon: IconButton(
          tooltip: t('Add interest'),
          onPressed: room ? _add : null,
          icon: const Icon(LucideIcons.plus, size: 18),
        ),
      ),
      onSubmitted: (_) => _add(),
    );
    final chips = [
      for (final word in interests)
        InputChip(
          key: ValueKey('news.interest:$word'),
          label: Text(word),
          visualDensity: VisualDensity.compact,
          onDeleted: active
              ? () => _save(interests.where((i) => i != word).toList())
              : null,
          deleteButtonTooltipMessage: t('Remove interest'),
        ),
    ];
    if (!widget.heading) {
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
        child: Wrap(
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 6,
          runSpacing: 2,
          children: [
            Text(t('Interests'), style: Theme.of(context).textTheme.labelSmall),
            ...chips,
            SizedBox(width: 140, child: field),
            if (_failed) Text(t('Could not save news. Please try again.')),
          ],
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            t('What do you want to follow?'),
            style: TextStyle(
              color: Nova.text,
              fontSize: 20,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            t('Related stories come first. Up to 8.'),
            style: TextStyle(color: Nova.secondary, fontSize: 13),
          ),
          const SizedBox(height: 14),
          field,
          if (chips.isNotEmpty) ...[
            const SizedBox(height: 12),
            Wrap(spacing: 6, runSpacing: 6, children: chips),
          ],
          if (suggestions.isNotEmpty && room) ...[
            const SizedBox(height: 18),
            Text(
              t('Worth a look'),
              style: TextStyle(color: Nova.secondary, fontSize: 13),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final word in suggestions)
                  ActionChip(
                    key: ValueKey('news.suggest:$word'),
                    avatar: Icon(LucideIcons.plus, size: 15, color: Nova.text),
                    label: Text(word),
                    visualDensity: VisualDensity.compact,
                    shape: const StadiumBorder(),
                    side: BorderSide.none,
                    backgroundColor: Nova.inset,
                    onPressed: () => _add(word),
                  ),
              ],
            ),
          ],
          if (_failed) ...[
            const SizedBox(height: 10),
            Text(
              t('Could not save news. Please try again.'),
              style: TextStyle(color: Nova.amber, fontSize: 13),
            ),
          ],
        ],
      ),
    );
  }

  @override
  void dispose() {
    _word.dispose();
    super.dispose();
  }
}

/// The most interest words news keeps.
const newsInterestLimit = 8;

const _topicsZh = [
  'AI', '芯片', '新能源', '机器人', '航天', '手机', //
  '游戏', '健康', '理财', '气候', '开源', '电影',
];
const _topicsEn = [
  'AI', 'chips', 'EVs', 'robotics', 'space', 'smartphones', //
  'games', 'health', 'personal finance', 'climate', 'open source', 'movies',
];

/// A few common topics to follow, those the current [articles] already
/// cover first, leaving out what is already followed.
List<String> newsSuggestedTopics(
  List<Map> articles,
  List<String> interests, {
  String language = 'en',
  int count = 6,
}) {
  final topics = [
    for (final (index, topic)
        in (language == 'zh' ? _topicsZh : _topicsEn).indexed)
      if (!interests.contains(topic))
        (
          topic: topic,
          index: index,
          hits: articles.where((a) => newsInterestScore(a, topic) >= 1).length,
        ),
  ]..sort((a, b) => b.hits != a.hits ? b.hits - a.hits : a.index - b.index);
  return topics.take(count).map((t) => t.topic).toList();
}

/// The interest words in a news snapshot, in their saved order.
List<String> newsInterestWords(Map news) => (news['interests'] as List? ?? [])
    .map((i) => i is Map ? '${i['text']}' : '$i')
    .toList();

/// Whether [article] belongs under the interest word [topic] in [news]:
/// the match the ranking recorded for it when there is one (a desktop
/// ranking may match across languages), else the same measure the local
/// ranking uses.
bool newsArticleMatches(Map news, Map article, String topic) {
  final interest = (news['interests'] as List? ?? [])
      .whereType<Map>()
      .where((i) => '${i['text']}' == topic)
      .firstOrNull;
  final matches = (article['ranking'] as Map?)?['matches'];
  if (interest?['id'] != null && matches is List) {
    if (matches.any((m) => m is Map && m['interest_id'] == interest!['id'])) {
      return true;
    }
  }
  return newsInterestScore(article, topic) > 0;
}

/// One row of topic chips over the news: "All", each interest word, then a
/// round "+" that opens the interest editor. Scrolls sideways when long.
class NewsTopicBar extends StatelessWidget {
  const NewsTopicBar({
    super.key,
    required this.interests,
    required this.selected,
    required this.onSelect,
    required this.onAdd,
    this.onRemove,
    this.saved = false,
    this.onSaved,
    this.language = 'en',
  });
  final List<String> interests;
  final String? selected;

  /// The Saved chip at the end of the row: on, the list shows saved articles
  /// and the topic chips step back.
  final bool saved;
  final ValueChanged<bool>? onSaved;
  final ValueChanged<String?> onSelect;
  final VoidCallback? onAdd;

  /// Long-pressing an interest word offers to stop following it.
  final ValueChanged<String>? onRemove;
  final String language;

  @override
  Widget build(BuildContext context) {
    String t(String text) => tr(language, text);
    Widget chip(String label, String? value) {
      final on = !saved && selected == value;
      Future<void> remove() async {
        final choice = await showNovaActions(
          context,
          language: language,
          title: label,
          actions: [
            (value: 'remove', label: t('Stop following'), destructive: true),
          ],
        );
        if (choice == 'remove') onRemove?.call(label);
      }

      return Padding(
        padding: const EdgeInsets.only(right: 8),
        child: GestureDetector(
          onLongPress: value == null || onRemove == null ? null : remove,
          child: ChoiceChip(
            key: ValueKey('news.topic.${value ?? '*'}'),
            label: Text(label),
            selected: on,
            showCheckmark: false,
            onSelected: (_) => onSelect(value),
            visualDensity: VisualDensity.compact,
            shape: const StadiumBorder(),
            side: BorderSide.none,
            backgroundColor: Nova.inset,
            selectedColor: Nova.text,
            labelStyle: TextStyle(
              fontSize: 13,
              color: on
                  ? Nova.page
                  : saved
                  ? Nova.tertiary
                  : Nova.text,
            ),
          ),
        ),
      );
    }

    return SizedBox(
      height: 44,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 20),
        children: [
          chip(t('All'), null),
          for (final word in interests) chip(word, word),
          Center(
            child: IconButton(
              tooltip: t('Add interest'),
              onPressed: onAdd,
              style: IconButton.styleFrom(
                backgroundColor: Nova.inset,
                fixedSize: const Size(34, 34),
                minimumSize: const Size(34, 34),
              ),
              icon: Icon(LucideIcons.plus, size: 17, color: Nova.text),
            ),
          ),
          if (onSaved != null) ...[
            Center(
              child: Container(
                width: 1,
                height: 20,
                margin: const EdgeInsets.symmetric(horizontal: 10),
                color: Nova.separator,
              ),
            ),
            Center(
              child: ChoiceChip(
                key: const ValueKey('news.saved'),
                avatar: Icon(
                  saved ? LucideIcons.bookmarkCheck : LucideIcons.bookmark,
                  size: 15,
                  color: saved ? Nova.page : Nova.text,
                ),
                label: Text(t('Saved')),
                selected: saved,
                showCheckmark: false,
                onSelected: (on) => onSaved!(on),
                visualDensity: VisualDensity.compact,
                shape: const StadiumBorder(),
                side: BorderSide.none,
                backgroundColor: Nova.inset,
                selectedColor: Nova.text,
                labelStyle: TextStyle(
                  fontSize: 13,
                  color: saved ? Nova.page : Nova.text,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}
