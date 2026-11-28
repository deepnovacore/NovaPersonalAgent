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
};

/// The photo library, as tagged on this phone: one record per day, e.g.
/// 「2026-11-20 · 西湖 · 23 张 · 湖、日落、合照」. Evidence for the profile
/// only: a day of photos is no timeline event (see [photoOnlyTimelineEntry]).
/// Reading never prompts: without access the index is simply empty.
/// Whether a timeline [entry] rests on photos alone. Such a card only says
/// where the photos were taken, so the timeline leaves it out; the days still
/// inform the profile, and 「照片里的你」 shows them. This also drops the day
/// cards earlier versions published.
bool photoOnlyTimelineEntry(Map entry) {
  final ids = entry['evidence_ids'];
  return entry['kind'] == 'timeline' &&
      ids is List &&
      ids.isNotEmpty &&
      ids.every(
        (id) => id is String && id.startsWith('${localEvidencePrefix}photos:'),
      );
}

class PhotoEvidenceSource implements EvidenceSource {
  PhotoEvidenceSource(this.index, {this.language = 'zh'});

  /// The index, or null while it is not open.
  final PhotoIndex? Function() index;
  final String language;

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
          ),
    ];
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
