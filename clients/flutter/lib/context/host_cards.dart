import 'dart:convert';

import 'profile_observation_checkpoint.dart';
import 'profile_repository.dart';
import 'profile_writer.dart';

/// Stable key of the card the host writes for one record.
String hostCardKey(String evidenceId) =>
    'host_${ProfileObservationCheckpoint.digest(evidenceId).substring(0, 24)}';

/// Timeline cards the host writes itself, without a model, for records that
/// carry a ready-made `card` (calendar events, reminders, todos, photo days). Each card
/// cites exactly its own record and goes through the same validation as a
/// card a model wrote; one that does not pass, or falls outside the recent
/// window, is left out on its own.
///
/// [records] are source records (`created_at` in epoch milliseconds).
List<Map<String, dynamic>> hostTimelineCards(
  List<Map<String, dynamic>> records, {
  required DateTime now,
}) {
  final local = now.toLocal();
  String date(DateTime value) => value.toIso8601String().substring(0, 10);
  final today = date(DateTime(local.year, local.month, local.day));
  final recentSince = date(DateTime(local.year, local.month, local.day - 14));
  final cards = <Map<String, dynamic>>[];
  for (final record in records) {
    final card = record['card'];
    final id = record['evidence_id'];
    if (card is! Map || id is! String) continue;
    final original = <String, dynamic>{
      'evidence_id': id,
      'chat': record['chat'],
      'relation': record['relation'],
      'created_at': DateTime.fromMillisecondsSinceEpoch(
        record['created_at'] as int,
        isUtc: true,
      ).toIso8601String(),
      'local_date': record['local_date'],
      'text': record['text'],
    };
    final day = card['date'];
    try {
      final entries =
          jsonDecode(
                ProfileWriter.encodeEntries(
                  {
                    'timeline': [
                      {
                        'brief': {
                          'kind': card['kind'],
                          'category': card['category'],
                          'title': card['title'],
                          'status_label': card['status_label'] ?? '',
                          'facts': [
                            {'text': card['fact'], 'ref': id},
                          ],
                          'why_now': card['why_now'],
                          'next_steps': const [],
                          'uncertainty': '',
                          'temporal': day is String
                              ? {
                                  'kind': switch (card['role']) {
                                    'scheduled' => 'scheduled',
                                    // A day that already happened (photos).
                                    'occurred' => 'event',
                                    _ => 'deadline',
                                  },
                                  'dates': [
                                    {
                                      'role': card['role'],
                                      'date': day,
                                      'ref': id,
                                      'quote': day,
                                    },
                                  ],
                                }
                              : {'kind': 'unknown', 'dates': const []},
                        },
                        'evidence_ids': [id],
                        'time_ref': id,
                      },
                    ],
                  },
                  [original],
                  requireBrief: true,
                  localDate: today,
                  recentSince: recentSince,
                ),
              )
              as List;
      for (final entry in entries) {
        cards.add({
          ...Map<String, dynamic>.from(entry as Map),
          'key': hostCardKey(id),
        });
      }
    } catch (error) {
      // Only a card that fails validation is skipped; anything else is a bug.
      if (error is! StateError && error is! FormatException) rethrow;
    }
  }
  if (cards.isEmpty) return cards;
  validateProfileEntries(cards, {
    for (final record in records) record['evidence_id']: record,
  }, maxEntries: 10000);
  return cards;
}
