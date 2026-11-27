import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'strings.dart';
import '../personal/local_news.dart';
import 'theme.dart';

/// Inline only: updating news preferences never records personal facts.
class NewsInterests extends StatefulWidget {
  const NewsInterests({
    super.key,
    required this.news,
    required this.configure,
    this.available = true,
    this.language = 'en',
  });
  final Map news;
  final Future<void> Function(List<String>) configure;
  final bool available;
  final String language;

  @override
  State<NewsInterests> createState() => _NewsInterestsState();
}

class _NewsInterestsState extends State<NewsInterests> {
  final _word = TextEditingController();
  bool _busy = false, _failed = false;
  String t(String text) => tr(widget.language, text);
  List<String> get _interests => (widget.news['interests'] as List? ?? [])
      .map((i) => i is Map ? '${i['text']}' : '$i')
      .toList();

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

  void _add() {
    final word = _word.text.trim(), interests = _interests;
    if (word.isEmpty || interests.contains(word) || interests.length >= 8) {
      return;
    }
    _save([...interests, word], added: true);
  }

  @override
  Widget build(BuildContext context) {
    final interests = _interests, active = widget.available && !_busy;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
      child: Wrap(
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 6,
        runSpacing: 2,
        children: [
          Text(t('Interests'), style: Theme.of(context).textTheme.labelSmall),
          for (final word in interests)
            InputChip(
              label: Text(word),
              visualDensity: VisualDensity.compact,
              onDeleted: active
                  ? () => _save(interests.where((i) => i != word).toList())
                  : null,
              deleteButtonTooltipMessage: t('Remove interest'),
            ),
          SizedBox(
            width: 140,
            child: TextField(
              key: const ValueKey('news.interest.word'),
              controller: _word,
              enabled: active && interests.length < 8,
              maxLength: 100,
              style: Theme.of(context).textTheme.bodySmall,
              decoration: InputDecoration(
                isDense: true,
                counterText: '',
                hintText: t('Add interest'),
                suffixIcon: IconButton(
                  tooltip: t('Add interest'),
                  onPressed: active && interests.length < 8 ? _add : null,
                  icon: const Icon(LucideIcons.plus, size: 18),
                ),
              ),
              onSubmitted: (_) => _add(),
            ),
          ),
          if (_failed) Text(t('Could not save news. Please try again.')),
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
    this.language = 'en',
  });
  final List<String> interests;
  final String? selected;
  final ValueChanged<String?> onSelect;
  final VoidCallback? onAdd;
  final String language;

  @override
  Widget build(BuildContext context) {
    String t(String text) => tr(language, text);
    Widget chip(String label, String? value) {
      final on = selected == value;
      return Padding(
        padding: const EdgeInsets.only(right: 8),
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
            color: on ? Nova.page : Nova.text,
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
        ],
      ),
    );
  }
}
