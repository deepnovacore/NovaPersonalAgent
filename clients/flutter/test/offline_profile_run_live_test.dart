@Tags(['live'])
library;

// Opt-in: the phone's Timeline + profile run on a private experiment dataset with a real model. Skipped unless
// NOVA_PROFILE_LIVE_CONFIG and NOVA_EVIDENCE_DIR are set:
//
//   NOVA_PROFILE_LIVE_CONFIG=<dataset>/mobile-live.json NOVA_EVIDENCE_DIR=<dataset> NOVA_AS_OF=2026-10-15 \
//     flutter test --run-skipped --tags live test/offline_profile_run_live_test.dart
//
// The config names the endpoint, the model and the environment variable holding the key (never the key itself):
// {"endpoint": "https://api.deepseek.com", "model": "deepseek-flash", "key_env": "DEEPSEEK_API_KEY", "feishu_days": 30}.
// Feishu rows from <dataset>/feishu/messages are ingested as the phone's own pages, with the store's clock at
// NOVA_AS_OF (18:00 local when a bare date). PRIVATE: the output (<dataset>/runs/<label>/mobile.json) holds message
// text and generated prose; NOVA_EVIDENCE_DIR must be outside the repository.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/agent_core/model_client.dart';
import 'package:nova_mobile/agent_core/model_settings.dart';
import 'package:nova_mobile/connectors/feishu/api.dart';
import 'package:nova_mobile/connectors/feishu/auth.dart';
import 'package:nova_mobile/connectors/feishu/host.dart';
import 'package:nova_mobile/context/local_publication.dart';
import 'package:nova_mobile/context/profile_agent.dart';
import 'package:nova_mobile/context/profile_evidence.dart';
import 'package:nova_mobile/context/profile_observation_checkpoint.dart';
import 'package:nova_mobile/context/profile_pipeline_checkpoint.dart';
import 'package:nova_mobile/space/space_storage.dart';
import 'package:nova_mobile/context/source_store.dart';

import 'local_life_test.dart' show MemoryLifePersistence;

class _Models extends ModelSettings {
  _Models(this.configuration);
  final ModelConfiguration configuration;
  @override
  Future<ModelConfiguration?> read() async => configuration;
}

/// The product's transport, also handing each finished request and reply to [record] (a no-op unless the run records).
class _RecordingClient extends ModelClient {
  _RecordingClient(
    this.record, {
    required super.timeout,
    required super.collectUsage,
    required super.disableThinking,
    required super.jsonObject,
  });
  final void Function(List<Map<String, dynamic>> messages, String reply) record;

  /// Replies recorded by an earlier run, by request (NOVA_REPLAY): a replayed
  /// run reproduces that run offline and never reaches the model.
  static Map<String, List<String>>? replay;

  /// Runaway guards for a paid run. The same request sent a fourth time is a
  /// loop, not a retry (a repair changes its input), and ends the run.
  /// `NOVA_MAX_CALLS=n` stops it after n requests; a rerun of the label
  /// resumes from its saved checkpoints, so stopping costs nothing but time.
  static int sent = 0;
  static final _seen = <String, int>{};
  static final maxCalls =
      int.tryParse(Platform.environment['NOVA_MAX_CALLS'] ?? '') ?? 1 << 30;
  @override
  Stream<Map<String, dynamic>> stream(
    ModelConfiguration configuration,
    List<Map<String, dynamic>> messages, {
    List<Map<String, dynamic>> tools = const [],
  }) async* {
    if (replay == null) {
      if (sent >= maxCalls) throw StateError('call_limit_reached');
      final key = jsonEncode([configuration.model, messages]);
      final times = (_seen[key] ?? 0) + 1;
      _seen[key] = times;
      if (times > 3) throw StateError('repeated_request');
      sent++;
      if (sent % 25 == 0) {
        // ignore: avoid_print
        print('[mobile] $sent calls');
      }
    }
    if (replay != null) {
      // The same request asked again (a repair, a retry) takes the next reply
      // recorded for it, in order.
      final queue = replay![jsonEncode(messages)];
      final reply = queue == null || queue.isEmpty ? null : queue.removeAt(0);
      if (reply == null) {
        final miss = Platform.environment['NOVA_REPLAY_MISS'];
        if (miss != null) File(miss).writeAsStringSync(jsonEncode(messages));
        throw StateError('replay_missing_request');
      }
      yield {'content': reply};
      return;
    }
    var reply = '';
    await for (final delta in super.stream(
      configuration,
      messages,
      tools: tools,
    )) {
      if (delta['_nova_replace'] == true) reply = '';
      reply += delta['content'] as String? ?? '';
      yield delta;
    }
    record(messages, reply);
  }
}

void main() {
  final env = Platform.environment;
  final configPath = env['NOVA_PROFILE_LIVE_CONFIG'];
  final dataset = env['NOVA_EVIDENCE_DIR'];
  final skip = configPath == null || dataset == null
      ? 'set NOVA_PROFILE_LIVE_CONFIG and NOVA_EVIDENCE_DIR'
      : null;

  test(
    'phone Timeline and profile on the experiment dataset',
    () async {
      final repo = Directory.current.parent.parent.resolveSymbolicLinksSync();
      final datasetDir = Directory(dataset!).resolveSymbolicLinksSync();
      if (datasetDir.startsWith('$repo/')) {
        fail('NOVA_EVIDENCE_DIR must be outside the repository');
      }
      final config =
          jsonDecode(File(configPath!).readAsStringSync())
              as Map<String, dynamic>;
      final key = env[config['key_env'] as String] ?? '';
      if (key.isEmpty) fail('missing key in \$${config['key_env']}');
      final asOfText = env['NOVA_AS_OF'] ?? '';
      final now = DateTime.parse(
        RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(asOfText)
            ? '${asOfText}T18:00:00'
            : asOfText,
      );
      final label =
          env['NOVA_RUN_LABEL'] ?? 'mobile-${asOfText.split('T').first}';
      final days = (config['feishu_days'] as num?)?.toInt() ?? 30;
      final from = now.subtract(Duration(days: days));
      final self =
          (jsonDecode(File('$datasetDir/manifest.json').readAsStringSync())
                  as Map)['self']['feishu_open_id']
              as String;

      // A rerun of a label resumes from the stage checkpoints its last run saved (the same ones the phone keeps between
      // rounds), so a failed or interrupted run never pays again for the batches it finished. NOVA_FRESH=1 starts empty.
      final checkpointFile = File('$datasetDir/runs/$label/checkpoints.json');
      final checkpointKeys = [
        SpaceStorage.secureKey(ProfileObservationCheckpoint.storageKey),
        SpaceStorage.secureKey(
          ProfileObservationCheckpoint.incrementalStorageKey,
        ),
        SpaceStorage.secureKey(ProfilePipelineCheckpoint.storageKey),
        // The published result: the next round's prior cards and input basis.
        SpaceStorage.secureKey('nova.profile.local.v1'),
        // Stable request aliases: without them a sliding window renumbers
        // every record and no stage checkpoint repeats.
        SpaceStorage.secureKey(ProfileEvidence.aliasStorageKey),
      ];
      // NOVA_REPLAY=<calls.jsonl> answers every request from a recording and
      // starts from the state that recording started with
      // (<calls>.start.json), never writing checkpoints, so it can be repeated.
      final replayFile = env['NOVA_REPLAY'];
      final replaying = replayFile != null;
      final startFile = replaying
          ? File(replayFile.replaceFirst(RegExp(r'\.jsonl$'), '.start.json'))
          : checkpointFile;
      FlutterSecureStorage.setMockInitialValues(
        env['NOVA_FRESH'] != '1' && startFile.existsSync()
            ? Map<String, String>.from(
                jsonDecode(startFile.readAsStringSync()) as Map,
              )
            : {},
      );
      Future<void> writeSnapshot(File target) async {
        const storage = FlutterSecureStorage();
        final saved = <String, String>{
          for (final key in checkpointKeys) key: ?await storage.read(key: key),
        };
        target.parent.createSync(recursive: true);
        // Written beside and renamed over, so a run stopped mid-write keeps
        // the previous complete file.
        final temporary = File('${target.path}.tmp')
          ..writeAsStringSync(jsonEncode(saved));
        Process.runSync('chmod', ['600', temporary.path]);
        temporary.renameSync(target.path);
      }

      // Saves run one after another: the last one asked for always runs
      // after any save already under way, and reads the latest state.
      var saves = Future<void>.value();
      Future<void> saveCheckpoints() {
        if (replaying) return Future.value();
        return saves = saves.then((_) => writeSnapshot(checkpointFile));
      }

      final previous = HttpOverrides.current;
      HttpOverrides.global = null;
      addTearDown(() => HttpOverrides.global = previous);
      final auth = FeishuAuth(
        MemoryLifePersistence()
          ..value = jsonEncode({
            'version': 1,
            'generation': 1,
            'app': {
              'brand': 'feishu',
              'app_id': 'experiment',
              'secret': 'unused',
            },
            'identity': {'open_id': self},
            'credential': {
              'access_token': 'unused',
              'expires_at': now
                  .add(const Duration(days: 1))
                  .millisecondsSinceEpoch,
            },
          }),
        FeishuApi(),
        now: () => now,
      );
      await auth.open();
      final sources = SourceStore(MemoryLifePersistence(), now: () => now);
      await sources.bind(auth.identityKey, auth.generation);

      // The phone reads each chat page by page; here pages of 50, as the API returns them.
      final ingest = <String, int>{};
      // In name order: the directory's own order is not stable, and the
      // aliases (and every saved stage) follow the order messages arrive.
      for (final file in Directory(
        '$datasetDir/feishu/messages',
      ).listSync()..sort((a, b) => a.path.compareTo(b.path))) {
        if (file is! File || !file.path.endsWith('.jsonl')) continue;
        final rows = <Map<String, dynamic>>[];
        // Every chat of the dataset is selected, with or without messages in
        // this window: selecting a chat renews the processing consent, which
        // scopes every saved stage, so a chat entering the window as it
        // slides would discard them all. A phone selects its chats once.
        String? chat =
            (jsonDecode(
                      file.readAsLinesSync().firstWhere(
                        (l) => l.trim().isNotEmpty,
                      ),
                    )
                    as Map)['chat_id']
                as String?;
        for (final line in file.readAsLinesSync()) {
          if (line.trim().isEmpty) continue;
          final raw = Map<String, dynamic>.from(
            (jsonDecode(line) as Map)['raw'] as Map,
          );
          final at = _time(raw['create_time']);
          if (at == null || at.isBefore(from) || at.isAfter(now)) continue;
          rows.add({...raw, 'create_time': '${at.millisecondsSinceEpoch}'});
        }
        if (chat == null) continue;
        await sources.select(chat, from);
        if (rows.isEmpty) {
          await sources.ingestPage(
            sources.fence(chat),
            const [],
            nextPage: null,
            windowEnd: now,
          );
        }
        for (var i = 0; i < rows.length; i += 50) {
          final last = i + 50 >= rows.length;
          await sources.ingestPage(
            sources.fence(chat),
            rows.sublist(i, last ? rows.length : i + 50),
            nextPage: last ? null : 'p${i + 50}',
            windowEnd: now,
          );
        }
        if (rows.isNotEmpty) ingest[chat] = rows.length;
      }

      final models = _Models(
        ModelConfiguration(
          endpoint: config['endpoint'] as String,
          model: config['model'] as String,
          key: key,
        ),
      );
      final provider =
          '${models.configuration.endpoint}|${models.configuration.model}';
      await sources.grantProcessing(provider, 'profile', true);
      // The checkpoints are scoped to the Space and device: a rerun of the
      // label must open the same ones or none of its saved stages replays.
      final publicationFile = File('$datasetDir/runs/$label/publication.json');
      final publicationStore = MemoryLifePersistence()
        ..value = publicationFile.existsSync()
            ? publicationFile.readAsStringSync()
            : null;
      final publication = LocalPublicationContext(publicationStore);
      await publication.open();
      if (!publicationFile.existsSync()) {
        publicationFile.parent.createSync(recursive: true);
        publicationFile.writeAsStringSync(
          jsonEncode({
            'space_id': publication.spaceId,
            'device_id': publication.deviceId,
          }),
        );
      }
      // Finished batches reach the file while the round runs, so a run that
      // is stopped or crashes resumes from them too.
      final flush = Timer.periodic(
        // Often enough that a stopped run loses at most a few requests.
        const Duration(seconds: 3),
        (_) => saveCheckpoints(),
      );
      final host = FeishuHost(auth: auth, sources: sources);
      addTearDown(host.dispose);

      final usage = <Map<String, Object?>>[];
      // NOVA_RECORD_FROM_ROUND=<n> (0-based) writes every request and reply from that round on to
      // <dataset>/runs/<label>/calls.jsonl (PRIVATE, 0600), to diagnose a round's failures offline.
      if (replayFile != null) {
        final replies = <String, List<String>>{};
        for (final line in File(replayFile).readAsLinesSync()) {
          if (line.isEmpty) continue;
          final call = jsonDecode(line) as Map;
          replies
              .putIfAbsent(jsonEncode(call['messages']), () => [])
              .add(call['reply'] as String);
        }
        _RecordingClient.replay = replies;
      }
      final recordFrom = replayFile != null
          ? null
          : int.tryParse(env['NOVA_RECORD_FROM_ROUND'] ?? '');
      final calls = File('$datasetDir/runs/$label/calls.jsonl');
      if (recordFrom != null) {
        calls.parent.createSync(recursive: true);
        calls.writeAsStringSync('');
        Process.runSync('chmod', ['600', calls.path]);
      }
      var round = 0;
      final agent = ProfileAgent(
        host,
        publication,
        models,
        // NOVA_PROFILE_ONLY=1: the profile alone, no Timeline stages (profile evaluation runs).
        useTimelinePipeline: Platform.environment['NOVA_PROFILE_ONLY'] != '1',
        clientFactory:
            ({
              required timeout,
              required collectUsage,
              required disableThinking,
              required jsonObject,
            }) => _RecordingClient(
              (messages, reply) {
                if (recordFrom == null || round < recordFrom) return;
                calls.writeAsStringSync(
                  '${jsonEncode({'round': round, 'messages': messages, 'reply': reply})}\n',
                  mode: FileMode.append,
                );
              },
              timeout: timeout,
              collectUsage: collectUsage,
              disableThinking: disableThinking,
              jsonObject: jsonObject,
            ),
        onUsage: (stage, value) => usage.add({
          'stage': stage,
          'input_tokens': value.promptTokens,
          'cached_tokens': value.cachedPromptTokens,
          'output_tokens': value.completionTokens,
        }),
      );
      addTearDown(agent.dispose);
      // Tear-downs run last-registered first: the timer stops before the
      // agent and storage it reads go away.
      addTearDown(flush.cancel);
      addTearDown(() => _RecordingClient.replay = null);
      final started = DateTime.now();
      Object? failure;
      // A full first build takes several rounds, scheduled as the coordinator
      // would: a partial round or a round that ran out of time is saved and
      // the next one resumes from it; a result less complete than the one
      // already published keeps the published one and ends the build. The
      // product's own no-progress check ends a build that stops advancing.
      var rounds = 0;
      String? lastProgress;
      String? failureStack;
      for (; ; rounds++) {
        round = rounds;
        if (recordFrom == rounds) {
          // What a replay of this recording starts from.
          await saveCheckpoints();
          await writeSnapshot(
            File(calls.path.replaceFirst(RegExp(r'\.jsonl$'), '.start.json')),
          );
        }
        try {
          await agent.run();
          failure = null;
        } catch (error, stack) {
          failureStack = '$stack'.split('\n').take(25).join('\n');
          // Whatever the round finished stays saved for a rerun.
          await saveCheckpoints();
          final code = '$error';
          if (code.contains('profile_result_more_complete')) {
            failure = null;
            break;
          }
          failure = code;
          if (!code.contains('partial') && !code.contains('profile_deadline')) {
            break;
          }
        }
        // A guard that tripped ends the run whatever the agent made of it.
        if (_RecordingClient.sent >= _RecordingClient.maxCalls) {
          failure = 'call_limit_reached';
          await saveCheckpoints();
          break;
        }
        await saveCheckpoints();
        if (failure == null) {
          final snapshot = await agent.inspectGeneration();
          if (snapshot == null || snapshot.complete) break;
        }
        // A round that changed nothing (the same batch failing again, a
        // partial round that finished nothing new) would only spend tokens:
        // stop, as the coordinator's no-progress check does.
        final progress = jsonEncode(agent.lastCoverage);
        if (progress == lastProgress) {
          failure ??= 'no_progress';
          break;
        }
        lastProgress = progress;
      }

      final evidence = <Map<String, Object?>>[];
      for (final chat in ingest.keys) {
        for (final message in sources.messages(chat)) {
          evidence.add({
            'evidence_id': message['evidence_id'],
            'chat_id': message['chat_id'],
            'message_id': message['message_id'],
            'created_at': message['created_at'],
            'relation': message['relation'],
            'status': message['status'],
          });
        }
      }
      final out = Directory('$datasetDir/runs/$label')
        ..createSync(recursive: true);
      final report = {
        'version': 1,
        'kind': 'mobile-profile-live',
        'private_data': true,
        'as_of': now.toIso8601String(),
        'model': config['model'],
        'rounds': rounds + 1,
        'failure': failure,
        if (failure != null) 'failure_stack': failureStack,
        'elapsed_ms': DateTime.now().difference(started).inMilliseconds,
        'ingest': {
          'chats': ingest.length,
          'rows': ingest.values.fold<int>(0, (a, b) => a + b),
        },
        'coverage': agent.lastCoverage,
        'validation': agent.lastPipelineValidation,
        'usage': usage,
        'repository': agent.repository.value,
        'evidence': evidence,
      };
      final file = File(
        '${out.path}/${replaying ? 'mobile.replay.json' : 'mobile.json'}',
      );
      file.writeAsStringSync(const JsonEncoder.withIndent(' ').convert(report));
      Process.runSync('chmod', ['600', file.path]);
      // The shared experiment cost ledger (see timeline-profile-common.mjs appendUsage).
      final ledger = env['NOVA_USAGE_LEDGER'];
      if (ledger != null &&
          ledger.isNotEmpty &&
          !File(ledger).absolute.path.startsWith('$repo/')) {
        final stages = <String, Map<String, Object?>>{};
        for (final row in usage) {
          final stage = stages.putIfAbsent(
            row['stage'] as String,
            () => {
              'calls': 0,
              'input_tokens': 0,
              'cached_tokens': 0,
              'output_tokens': 0,
            },
          );
          stage['calls'] = (stage['calls'] as int) + 1;
          for (final key in [
            'input_tokens',
            'cached_tokens',
            'output_tokens',
          ]) {
            stage[key] = (stage[key] as int) + ((row[key] as int?) ?? 0);
          }
        }
        final at = DateTime.now().toUtc().toIso8601String();
        File(ledger).writeAsStringSync(
          stages.entries
              .map(
                (entry) =>
                    '${jsonEncode({'at': at, 'script': 'offline_profile_run_live_test', 'label': label, 'as_of': now.toIso8601String(), 'side': 'mobile', 'stage': entry.key, 'model': config['model'], ...entry.value})}\n',
              )
              .join(),
          mode: FileMode.append,
        );
      }
      // ignore: avoid_print
      print(
        'mobile: ${usage.length} model calls, failure=$failure, report ${file.path}',
      );
      expect(failure, isNull);
    },
    skip: skip,
    timeout: const Timeout(Duration(minutes: 60)),
  );
}

DateTime? _time(Object? value) {
  final text = '$value'.trim();
  final numeric = int.tryParse(text);
  if (numeric != null) {
    return DateTime.fromMillisecondsSinceEpoch(
      numeric < 1000000000000 ? numeric * 1000 : numeric,
    );
  }
  return DateTime.tryParse(text);
}
