import '../context/evidence_source.dart';
import 'photo_index.dart';

/// Every field a photo record may carry. Records go to the model as they
/// are, so nothing else may ever be added here: no pixels, thumbnails,
/// feature vectors, coordinates, screenshot text or asset identifiers.
const photoRecordFields = {
  'evidence_id',
  'source',
  'chat',
  'chat_id',
  'relation',
  'sender_type',
  'sender_id',
  'mention',
  'created_at',
  'local_date',
  'text',
  'status',
  'no_expiry',
  'card',
};

/// Every field of a photo record's host card.
const photoCardFields = {
  'kind',
  'category',
  'title',
  'status_label',
  'fact',
  'why_now',
  'date',
  'role',
};

/// The photo library, as tagged on this phone: one record per day, e.g.
/// 「2026-11-20 · 西湖 · 23 张 · 湖、日落、合照」. Days of the last two weeks
/// carry a host-written timeline card. Reading never prompts: without
/// access the index is simply empty.
class PhotoEvidenceSource implements EvidenceSource {
  PhotoEvidenceSource(
    this.index, {
    this.language = 'zh',
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now;

  /// The index, or null while it is not open.
  final PhotoIndex? Function() index;
  final String language;
  final DateTime Function() _now;

  static const cardDays = 14;

  String _t(String zh, String en) => language == 'zh' ? zh : en;

  @override
  String get id => 'photos';
  @override
  String name(String language) => language == 'zh' ? '相册' : 'Photos';
  @override
  bool get ready => index()?.opened ?? false;
  @override
  Duration? get retention => null;

  List<Map<String, dynamic>> _records(DateTime from, DateTime to) {
    final photos = index();
    if (photos == null || !photos.opened) return const [];
    final today = _now();
    final cardsSince = localDay(
      DateTime(today.year, today.month, today.day - cardDays),
    );
    return [
      for (final day in photos.days(from, to, language: language).reversed)
        if (DateTime.tryParse('${day.day}T12:00:00') case final noon?)
          localEvidenceRecord(
            source: id,
            id: 'day:${day.day}',
            chat: 'photos',
            relation: 'self',
            at: noon,
            localDate: day.day,
            text: photoDayText(day, language),
            card: day.day.compareTo(cardsSince) < 0 ? null : _card(day),
          ),
    ];
  }

  Map<String, dynamic> _card(PhotoDay day) {
    final place = day.places.firstOrNull;
    final labels = day.labels.take(3).toList();
    return {
      'kind': 'insight',
      'category': _t('相册', 'Photos'),
      // The place is where most of the day's located photos were taken; the
      // count is the whole day's, so the two are never joined.
      'title': place == null
          ? _t('拍了 ${day.count} 张照片', '${day.count} photos')
          : _t('去了$place', 'At $place'),
      'status_label': '',
      'fact': [
        day.day,
        _t('${day.count} 张', '${day.count} photos'),
        if (labels.isNotEmpty) labels.join(_t('、', ', ')),
      ].join(' · '),
      'why_now': _t('来自相册 · 只用了标签和地点', 'From Photos · labels and places only'),
      'date': day.day,
      'role': 'occurred',
    };
  }

  @override
  Future<List<Map<String, dynamic>>> read(DateTime from, DateTime to) async =>
      _records(from, to);

  @override
  List<Map<String, dynamic>> byIds(Iterable<Object?> ids) {
    final wanted = ids.whereType<String>().toSet();
    final prefix = '$localEvidencePrefix$id:day:';
    final days = [
      for (final id in wanted)
        if (id.startsWith(prefix))
          DateTime.tryParse(id.substring(prefix.length)),
    ].whereType<DateTime>();
    if (days.isEmpty) return const [];
    final from = days.reduce((a, b) => a.isBefore(b) ? a : b);
    final to = days.reduce((a, b) => a.isAfter(b) ? a : b);
    return [
      for (final row in _records(from, DateTime(to.year, to.month, to.day + 1)))
        if (wanted.contains(row['evidence_id'])) row,
    ];
  }
}

/// One day as plain text: date, places, count, labels, people and pets.
String photoDayText(PhotoDay day, String language) {
  final zh = language == 'zh';
  return [
    day.day,
    if (day.places.isNotEmpty) day.places.take(3).join(zh ? '、' : ', '),
    zh
        ? '${day.count} 张'
        : '${day.count} ${day.count == 1 ? 'photo' : 'photos'}',
    if (day.labels.isNotEmpty) day.labels.take(6).join(zh ? '、' : ', '),
    if (day.people > 0)
      zh ? '有人物 ${day.people} 张' : '${day.people} with people',
    if (day.pets > 0) zh ? '有宠物 ${day.pets} 张' : '${day.pets} with pets',
  ].join(' · ');
}
