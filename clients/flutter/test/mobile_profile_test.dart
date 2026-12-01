import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/context/source_store.dart';
import 'package:nova_mobile/context/profile_repository.dart';
import 'package:nova_mobile/context/local_publication.dart';

import 'local_life_test.dart' show MemoryLifePersistence;

void main() {
  test(
    'model can correct pre-write validation only, never storage or consent failures',
    () {
      expect(
        profileRepairReason(StateError('timeline_time_not_grounded')),
        'timeline_time_not_grounded',
      );
      expect(
        profileRepairReason(const FormatException('sensitive body')),
        'invalid_projection',
      );
      for (final code in [
        'stale_inputs',
        'processing_not_allowed',
        'source_expired',
        'storage_failed',
        'secret',
      ]) {
        expect(profileRepairReason(StateError(code)), isNull);
      }
    },
  );
  test(
    'reopening unchanged source data preserves its profile and clears legacy corrections',
    () async {
      final disk = MemoryLifePersistence(), now = DateTime.utc(2026, 10, 17);
      final sources = SourceStore(disk, now: () => now);
      await sources.open();
      await sources.bind('self', 1);
      await sources.select('c', now);
      await sources.ingestPage(
        sources.fence('c'),
        [
          {
            'message_id': 'm',
            'sender': {'id_type': 'open_id', 'id': 'self'},
            'create_time': '1792195200000',
            'msg_type': 'text',
            'body': {'content': '{"text":"concise please"}'},
          },
        ],
        nextPage: null,
        windowEnd: now,
      );
      await sources.grantProcessing('p', 'profile', true);
      final publication = LocalPublicationContext(MemoryLifePersistence());
      await publication.open();
      // Removed manual corrections: whatever an older build stored is
      // cleared on open and never shown.
      final correctionDisk = MemoryLifePersistence()
        ..value = jsonEncode({
          'v': 1,
          'values': {'about': 'Legacy manual text'},
        });
      final projectionDisk = MemoryLifePersistence(),
          profile = ProfileRepository(
            projectionDisk,
            publication,
            sources,
            legacyCorrections: correctionDisk,
          );
      await profile.open();
      await profile.publish(
        jsonEncode([
          {
            'key': 'about',
            'text': 'Concise replies',
            'evidence_ids': [sources.messages('c').single['evidence_id']],
          },
        ]),

        sourceRevision: sources.revision,
        consentRevision: sources.processingRevision,
        provider: 'p',
        incompleteBatches: 2,
      );
      expect(correctionDisk.value, 'null');
      expect(profile.value!['entries'].single['text'], 'Concise replies');
      final reopened = SourceStore(disk, now: () => now);
      await reopened.open();
      final restored = ProfileRepository(
        projectionDisk,
        publication,
        reopened,
        legacyCorrections: correctionDisk,
      );
      await restored.open();
      expect(restored.value, isNotNull);
      expect(restored.value!['incomplete_batches'], 2);
      expect(restored.value!['entries'].single['text'], 'Concise replies');
      expect(jsonEncode(restored.value), isNot(contains('Legacy manual')));
    },
  );
  test(
    'timeline dates cite observed messages; other speakers cannot become personal traits',
    () async {
      final sources = SourceStore(
        MemoryLifePersistence(),
        now: () => DateTime.utc(2026, 10, 17),
      );
      await sources.open();
      await sources.bind('self', 1);
      await sources.select('chat', DateTime.utc(2026, 10, 1));
      await sources.ingestPage(
        sources.fence('chat'),
        [
          {
            'message_id': 'm',
            'sender': {'id_type': 'open_id', 'id': 'other'},
            'create_time': '1792195200000',
            'msg_type': 'text',
            'body': {'content': '{"text":"I finished my presentation"}'},
          },
        ],
        nextPage: null,
        windowEnd: DateTime.utc(2026, 10, 17),
      );
      await sources.grantProcessing('p', 'profile', true);
      final publication = LocalPublicationContext(MemoryLifePersistence());
      await publication.open();
      final repo = ProfileRepository(
        MemoryLifePersistence(),
        publication,
        sources,
      );
      await repo.open();
      final evidence = sources.messages('chat').single['evidence_id'];
      Future<dynamic> publish(Map<String, dynamic> entry) => repo.publish(
        jsonEncode([entry]),

        sourceRevision: sources.revision,
        consentRevision: sources.processingRevision,
        provider: 'p',
      );
      await expectLater(
        publish({
          'key': 'about',
          'text': 'User writes presentations',
          'evidence_ids': [evidence],
        }),
        throwsStateError,
      );
      await expectLater(
        publish({
          'key': 'event',
          'kind': 'timeline',
          'policy_revision': 2,
          'observed_at': '2026-10-16T00:00:00Z',
          'text': 'Another participant reported completion',
          'evidence_ids': [evidence],
        }),
        throwsStateError,
      );
      await publish({
        'key': 'event',
        'kind': 'timeline',
        'policy_revision': 2,
        'observed_at': '2026-10-17T00:00:00Z',
        'text': 'Another participant reported completion',
        'evidence_ids': [evidence],
      });
      expect(repo.value!['entries'].single['kind'], 'timeline');
    },
  );
  test(
    'a grounded local projection cannot publish after its local Space scope closes',
    () async {
      final sources = SourceStore(
        MemoryLifePersistence(),
        now: () => DateTime.utc(2026, 10, 17),
      );
      await sources.open();
      await sources.bind('identity', 1);
      await sources.select('chat', DateTime.utc(2026, 10, 1));
      await sources.ingestPage(
        sources.fence('chat'),
        [
          {
            'message_id': 'm',
            'sender': {'id_type': 'open_id', 'id': 'identity'},
            'create_time': '1792195200000',
            'msg_type': 'text',
            'body': {'content': '{"text":"I prefer concise responses"}'},
          },
        ],
        nextPage: null,
        windowEnd: DateTime.utc(2026, 10, 17),
      );
      await sources.grantProcessing('provider', 'profile', true);
      final publication = LocalPublicationContext(MemoryLifePersistence());
      await publication.open();
      final profile = ProfileRepository(
        MemoryLifePersistence(),
        publication,
        sources,
      );
      await profile.open();
      final entries = jsonEncode([
        {
          'key': 'about',
          'text': 'Concise',
          'evidence_ids': [sources.messages('chat').single['evidence_id']],
        },
      ]);
      Future<dynamic> publish() => profile.publish(
        entries,

        sourceRevision: sources.revision,
        consentRevision: sources.processingRevision,
        provider: 'provider',
      );
      await publish();
      expect(profile.value?['revision'], 1);
      publication.dispose();
      await expectLater(publish(), throwsStateError);
      await expectLater(publish(), throwsStateError);
      expect(profile.value, null);
      await sources.grantProcessing('provider', 'profile', false);
      expect(profile.value, null);
    },
  );
  test(
    'expired originals keep saved history but are unavailable as evidence',
    () async {
      var now = DateTime.utc(2026, 10, 17);
      final sources = SourceStore(MemoryLifePersistence(), now: () => now);
      await sources.open();
      await sources.bind('i', 1);
      await sources.select('c', now);
      await sources.ingestPage(
        sources.fence('c'),
        [
          {
            'message_id': 'm',
            'sender': {'id_type': 'open_id', 'id': 'i'},
            'create_time': '1792195200000',
            'msg_type': 'text',
            'body': {'content': '{"text":"hello"}'},
          },
        ],
        nextPage: null,
        windowEnd: now,
      );
      await sources.grantProcessing('p', 'profile', true);
      final publication = LocalPublicationContext(MemoryLifePersistence());
      await publication.open();
      final profile = ProfileRepository(
        MemoryLifePersistence(),
        publication,
        sources,
      );
      await profile.open();
      await profile.publish(
        jsonEncode([
          {
            'key': 'about',
            'text': 't',
            'evidence_ids': [sources.messages('c').single['evidence_id']],
          },
        ]),

        sourceRevision: sources.revision,
        consentRevision: sources.processingRevision,
        provider: 'p',
      );
      now = now.add(const Duration(days: 31));
      expect(profile.value!['entries'], isNotEmpty);
      expect(profile.value!['available_evidence_ids'], isEmpty);
      expect(profile.value!['historical'], true);
    },
  );
}
