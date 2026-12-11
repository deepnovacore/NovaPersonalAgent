import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../agent_core/background_execution.dart';
import '../agent_core/model_client.dart';
import '../agent_core/model_settings.dart';
import '../context/local_publication.dart';
import '../space/space_storage.dart';
import '../connectors/feishu/host.dart';
import 'profile_repository.dart';
import 'secure_persistence.dart';
import 'profile_evidence.dart';
import 'profile_writer.dart';
import 'timeline_pipeline.dart';
import 'profile_pipeline_checkpoint.dart';
import 'profile_budget.dart';
import 'profile_observation_checkpoint.dart';
import 'profile_generation_coordinator.dart';
import 'evidence_source.dart';
import 'host_cards.dart';
import 'profile_stage_events.dart';
export 'profile_stage_events.dart';

/// Distinguish a planned pause from provider/network and permission failures.
class ProfileRunFailure extends AgentFailure {
  const ProfileRunFailure.deadline() : super('profile_deadline');
  const ProfileRunFailure.cancelled() : super('profile_cancelled');
}

/// Only fixed diagnostic codes may be persisted; provider text is untrusted.
String profileRunErrorCode(Object error) {
  if (error is ProfileGenerationTerminalFailure) {
    return profileRunErrorCode(error.cause);
  }
  final code = error is AgentFailure
      ? error.code
      : error is StateError
      ? error.message
      : null;
  const allowed = {
    'profile_deadline',
    'profile_cancelled',
    'cancelled',
    'model_required',
    'connector_unavailable',
    'source_expired',
    'model_request_failed',
    'model_timeout',
    'model_output_limit',
    'model_response_too_large',
    'model_stream_interrupted',
    'model_stream_required',
    'invalid_model_response',
    'invalid_model_settings',
    'invalid_chatgpt_endpoint',
    'invalid_tool_calls',
    'unsupported_model_output',
    'invalid_profile_json',
    'profile_output_invalid',
    'profile_not_published',
    'profile_no_saved_observations',
    'profile_round_no_observations',
    'profile_no_progress',
    'profile_running',
    'profile_result_more_complete',
    'partial_profile_todo_unsupported',
    // Legacy only: hard-cap acceptance builds could stop here. New failures
    // never emit it; retained so old receipts stay diagnostic-stable.
    'profile_budget_exhausted',
    'profile_budget_model_unsupported',
    'profile_budget_request_unsupported',
    'profile_budget_unavailable',
    'profile_budget_usage_exceeds_reservation',
    'profile_budget_usage_invalid',
    'profile_checkpoint_storage_full',
    'invalid_profile_observations',
    'invalid_profile_observation_text',
    'invalid_profile_observation_refs',
    'observation_refs_not_list',
    'observation_refs_empty',
    'observation_refs_too_many',
    'observation_ref_outside_batch',
    'invalid_profile_review',
    'insufficient_profile_evidence',
    'profile_context_too_large',
    'profile_selection_invalid',
    'profile_timeline_checkpoint_invalid',
    'invalid_profile_pipeline_checkpoint',
    'profile_timeline_invalid',
    'profile_timeline_partial',
    'profile_timeline_deferred',
    'profile_result_capacity',
    'authorization_changed',
    'provider_changed',
    'stale_inputs',
    'processing_not_allowed',
    'processing_consent_required',
    'local_host_required',
    'invalid_projection',
    'ungrounded_projection',
    'invalid_projection_kind',
    'invalid_profile_category',
    'profile_requires_self_evidence',
    'timeline_time_not_grounded',
    'invalid_profile_time',
    'unread_context',
    'missing_timeline',
    // Provider error codes worth telling apart from a bare HTTP status.
    'insufficient_quota',
    'rate_limit_exceeded',
    'invalid_api_key',
    'kimi_code_plan_required',
  };
  if (code is String && allowed.contains(code)) return code;
  if (code is String && RegExp(r'^model_http_[1-5]\d{2}$').hasMatch(code)) {
    return code;
  }
  if (error is ModelRequestFailure &&
      error.status != null &&
      error.status! >= 400 &&
      error.status! <= 599) {
    return 'model_http_${error.status}';
  }
  return 'profile_run_failed';
}

/// Completed provider usage describes an incurred cost even if JSON or permission
/// validation subsequently fails. Missing/incomplete usage supplies no callback.
Future<Map<String, dynamic>> decodeCompletedProfileResponse(
  String content, {
  Future<void> Function()? settleUsage,
  String? collection,
  required Future<void> Function() validate,
}) async {
  await settleUsage?.call();
  await validate();
  // Match desktop transport handling without extracting JSON from prose.
  final trimmed = content.trim();
  final fence = RegExp(
    r'^```(?:json)?\s*\n([\s\S]*?)\n```$',
    caseSensitive: false,
  ).firstMatch(trimmed);
  final Object? value;
  try {
    value = jsonDecode(fence?.group(1) ?? trimmed);
  } on FormatException {
    throw const ProfileResponseFormatFailure();
  }
  if (value is List && collection == 'topics') {
    return {collection!: value};
  }
  if (value is! Map<String, dynamic>) {
    throw const ProfileResponseFormatFailure();
  }
  return value;
}

/// Phone-owned orchestration; desktop's observation/write/review recipe in Dart.
class ProfileAgent extends ChangeNotifier {
  ProfileAgent(
    this.connector,
    this.publication,
    this.models, {
    this.onProgress,
    this.localSources,
    this.language = 'zh',
    this.clientFactory,
    this.onUsage,
    this.execution,
    this.yieldTo,
    this.yieldPoll = const Duration(milliseconds: 500),
    this.useTimelinePipeline = true,
    this.maxDuration = const Duration(minutes: 15),
  });
  final _spaceScope = SpaceStorage.scope;

  /// This agent's own phone sources; unset reads [EvidenceHub.localSources].
  final List<EvidenceSource>? localSources;
  final String language;

  /// The transport for model requests. On iOS the native one, which keeps a
  /// request alive while the app is in the background.
  final ModelClient Function({
    required Duration timeout,
    required bool collectUsage,
    required bool disableThinking,
    required bool jsonObject,
  })?
  clientFactory;

  /// Token usage of each finished request, by stage. Set, it makes every
  /// transport collect usage (evaluation and diagnostics).
  final void Function(String stage, CompletedModelUsage usage)? onUsage;

  /// Lets a round already under way finish after the app leaves the
  /// foreground.
  final BackgroundExecution? execution;

  /// True while something with priority (a reply streaming to the user) is
  /// using the model; no new request starts until it is false.
  final bool Function()? yieldTo;
  final Duration yieldPoll;

  final _events = StreamController<ProfileStageEvent>.broadcast();

  /// What the run is doing, for a progress line: stage, batch counts, and
  /// source names, dates and labels or titles that already passed
  /// validation. Never model output that did not, and never message text.
  Stream<ProfileStageEvent> get events => _events.stream;
  void _emit(ProfileStageEvent event) {
    if (!_disposed && !_events.isClosed) _events.add(event);
  }

  EvidenceHub get hub => repository.hub;
  final Duration maxDuration;
  final bool useTimelinePipeline;
  bool _timedOut = false;
  bool _userCancelled = false;
  Object? _invalidationFailure;
  static const receiptKey = 'nova.profile.task.receipt.v1';
  final VoidCallback? onProgress;
  String status = '';
  bool _disposed = false;
  Map<String, int> lastCoverage = {};
  Map<String, dynamic>? lastPipelineValidation;

  /// Apply the configured model's default, preserving explicit user stops.
  Future<ProfileGenerationSnapshot?> inspectGeneration() =>
      SpaceStorage.runScoped(_spaceScope, _inspectGeneration);

  Future<ProfileGenerationSnapshot?> _inspectGeneration() async {
    if (_disposed || busy || !publication.canPublish) return null;
    // Feishu takes part only while it is connected; a sync in progress is
    // waited for so its messages are read once it settles.
    if (connector.ready && connector.collection.running) return null;
    if (budget != null) {
      final raw = await SecureContextPersistence(receiptKey).read();
      var receipt = raw == null ? null : jsonDecode(raw);
      if (receipt is Map<String, dynamic>) {
        // One-time migration: hard-cap acceptance builds could stop with this
        // legacy code. Accounting-only builds clear it so the run resumes
        // instead of waiting forever for a manual cap upgrade.
        if (receipt['error_code'] == 'profile_budget_exhausted') {
          receipt = {...receipt}..remove('error_code');
          await SecureContextPersistence(receiptKey).write(jsonEncode(receipt));
        }
      }
      final failure = receipt is Map ? receipt['error_code'] : null;
      if (failure is String &&
          profileRunErrorCode(
            AgentFailure(failure),
          ).startsWith('profile_budget_')) {
        throw AgentFailure(failure);
      }
    }
    await repository.open();
    final localRecords = await hub.readLocal();
    if (_disposed || busy) return null;
    // Cards the host can write itself need no model: they are there as soon
    // as the records are.
    await _publishHostCards(localRecords);
    final feishuConfigured =
        connector.ready && connector.sources.sources.isNotEmpty;
    if (!feishuConfigured && localRecords.isEmpty) return null;
    final model = await models.readForPurpose(ModelPurpose.support);
    if (model == null) throw const AgentFailure('model_required');
    final provider = '${model.endpoint}|${model.model}';
    if (feishuConfigured) {
      await connector.sources.enableDefaultProcessing(provider);
    }
    // Without the user's consent for Feishu the phone's own sources still
    // run; with nothing else to read the missing consent is the answer.
    final useFeishu =
        feishuConfigured &&
        (hub.feishuGranted(provider) || localRecords.isEmpty);
    final consent = connector.sources.processingRevision;
    final generation = connector.auth.generation,
        authorizationEpoch = connector.auth.authorizationEpoch;
    if (useFeishu) {
      connector.sources.validateProcessing(provider, 'profile', consent);
    }
    final evidence = await ProfileEvidence.build(
      await hub.read(
        provider,
        withFeishu: useFeishu,
        localRecords: localRecords,
      ),
      validThrough: connector.sources.now().add(maxDuration),
      aliases: ProfileEvidence.decodeAliases(
        await SecureContextPersistence(ProfileEvidence.aliasStorageKey).read(),
      ),
    );
    if (_disposed || busy || (useFeishu && connector.collection.running)) {
      return null;
    }
    publication.requireCurrent();
    if (useFeishu) {
      if (!connector.ready) return null;
      connector.sources.validateProcessing(provider, 'profile', consent);
      if (connector.auth.generation != generation ||
          connector.auth.authorizationEpoch != authorizationEpoch) {
        throw StateError('authorization_changed');
      }
    }
    if (evidence.expired(connector.sources.now())) {
      throw const AgentFailure('source_expired');
    }
    if (evidence.records.isEmpty) return null;
    final scope = _generationScope(model, evidence);
    final value = repository.value;
    final sameScope = value?['generation_scope'] == scope;
    final coverage = sameScope ? (value?['coverage'] as Map?) : null;
    // An explicit compaction request, or items appended on an earlier local
    // day, is owed work even with no new input.
    final profileState = value?['profile_state'];
    final compactionDue =
        sameScope &&
        ProfileWriter.compactionDue(
          profileState is Map ? Map<String, dynamic>.from(profileState) : null,
          _localDay(connector.sources.now()),
          requested: _compactionRequested,
        );
    final pendingOutput =
        (coverage?['timeline_pending_batches'] as int? ?? 0) > 0 ||
        (coverage?['profile_pending'] as int? ?? 0) > 0 ||
        (coverage?['timeline_pending'] as int? ?? 0) > 0 ||
        compactionDue;
    return ProfileGenerationSnapshot(
      pendingOutput: pendingOutput,
      outputBatches: coverage?['timeline_completed_batches'] as int? ?? 0,
      scope: scope,
      hasResult: value != null && value['generation_scope'] == scope,
      complete:
          value != null &&
          value['generation_scope'] == scope &&
          !pendingOutput &&
          value['partial'] != true &&
          (value['incomplete_batches'] as int? ?? 0) == 0,
      covered: value?['generation_scope'] == scope
          ? value?['coverage']?['validated_observation_records'] as int? ?? 0
          : 0,
      total: evidence.records.length,
    );
  }

  /// Publishes the host-written cards on their own, without a model. Used
  /// while another device owns background work, so local calendar, reminder
  /// and to-do cards never wait for a model round.
  Future<void> refreshHostCards() =>
      SpaceStorage.runScoped(_spaceScope, () async {
        if (_disposed || busy || !publication.canPublish) return;
        await repository.open();
        final localRecords = await hub.readLocal();
        if (_disposed || busy) return;
        await _publishHostCards(localRecords);
      });

  /// Publishes host-written cards for records no current card covers yet.
  /// Never fails an inspection or a run: the cards are a head start only.
  Future<void> _publishHostCards(List<Map<String, dynamic>> records) async {
    try {
      final current = repository.value;
      final available = {
        ...current?['available_evidence_ids'] as List? ?? const [],
      };
      final covered = {
        for (final entry in current?['entries'] as List? ?? const [])
          if (entry is Map &&
              entry['kind'] == 'timeline' &&
              (entry['evidence_ids'] as List).every(available.contains))
            ...entry['evidence_ids'] as List,
      };
      final fresh = [
        for (final record in records)
          if (record['card'] is Map && !covered.contains(record['evidence_id']))
            record,
      ];
      if (fresh.isEmpty) return;
      final cards = hostTimelineCards(fresh, now: hub.now());
      if (cards.isEmpty) return;
      await repository.publishHostCards(cards, localRecords: records);
      final names = <String, int>{};
      for (final record in fresh) {
        final name = hub.sourceName(record, language);
        names[name] = (names[name] ?? 0) + 1;
      }
      for (final entry in names.entries) {
        _emit(
          ProfileStageEvent(
            'host_cards',
            source: entry.key,
            count: entry.value,
            labels: [
              for (final card in cards.take(6))
                card['brief']['title'] as String,
            ],
          ),
        );
      }
      if (!_disposed) notifyListeners();
    } catch (_) {
      // The model run that follows covers these records anyway.
    }
  }

  static String _localDay(DateTime now) =>
      now.toLocal().toIso8601String().substring(0, 10);

  String _generationScope(ModelConfiguration model, ProfileEvidence evidence) {
    return ProfileObservationCheckpoint.digest({
      'result_recipe': useTimelinePipeline
          ? 'timeline-batched-v8'
          : 'profile-append-v1',
      'provider': '${model.endpoint}|${model.model}',
      'protocol': model.protocol.name,
      'account': connector.sources.identity,
      'auth_generation': connector.auth.generation,
      'source_generation': connector.sources.generation,
      'source_revision': connector.sources.revision,
      'consent_revision': connector.sources.processingRevision,
      'space': publication.spaceId,
      'publisher_device': publication.deviceId,
      'evidence': evidence.checkpointDigest,
    });
  }

  /// What saved pipeline stages belong to: the model, the account and the
  /// consent, never the messages themselves. Each stage is already keyed by
  /// a digest of its own input, so new messages reuse every unchanged stage.
  String _checkpointScope(ModelConfiguration model) =>
      ProfileObservationCheckpoint.digest({
        'result_recipe': useTimelinePipeline
            ? 'timeline-batched-v9'
            : 'profile-append-v1',
        'provider': '${model.endpoint}|${model.model}',
        'protocol': model.protocol.name,
        'account': connector.sources.identity,
        'auth_generation': connector.auth.generation,
        'source_generation': connector.sources.generation,
        'consent_revision': connector.sources.processingRevision,
        'space': publication.spaceId,
        'publisher_device': publication.deviceId,
      });

  static const budgetId = String.fromEnvironment('NOVA_PROFILE_BUDGET_ID');
  final budget = budgetId.isEmpty
      ? null
      : ProfileBudget(
          SecureContextPersistence('nova.profile.budget.$budgetId'),
        );
  Map<String, dynamic> get _budgetMetadata =>
      budget == null ? {} : {'budget_id': budgetId};

  String _t(String zh, String en) => language == 'zh' ? zh : en;

  void _report(String value) {
    final spent = budget == null
        ? ''
        : (budget!.reservedMicroyuan / 1000000).toStringAsFixed(3);
    status =
        '$value${budget == null ? '' : _t('\n已记账（保守估算）¥$spent；实际费用以账单为准', '\nCharged (conservative estimate) ¥$spent; your bill has the actual cost')}';
    if (!_disposed) {
      onProgress?.call();
      notifyListeners();
    }
  }

  final FeishuHost connector;
  final LocalPublicationContext publication;
  final ModelSettings models;
  late final repository = ProfileRepository(
    SecureContextPersistence('nova.profile.local.v1'),
    publication,
    connector.sources,
    // Removed manual corrections: cleared on open, never read.
    legacyCorrections: SecureContextPersistence('nova.profile.corrections.v1'),
    localSources: localSources,
  );
  int _compactionRequests = 0, _compactionServed = 0;
  bool get _compactionRequested => _compactionRequests != _compactionServed;

  /// The next run compacts the profile even if it already did so today
  /// (an explicit user retry).
  void requestCompaction() => _compactionRequests++;
  final _clients = <ModelClient>{};
  bool _cancelled = false;
  static bool _running = false;
  bool get busy => _running;
  Future<void> run({bool savedObservationsOnly = false, int? maxNewBatches}) =>
      SpaceStorage.runScoped(
        _spaceScope,
        () => _runInSpace(
          savedObservationsOnly: savedObservationsOnly,
          maxNewBatches: maxNewBatches,
        ),
      );

  Future<void> _runInSpace({
    required bool savedObservationsOnly,
    int? maxNewBatches,
  }) async {
    if (_disposed) throw StateError('profile_disposed');
    lastCoverage = {};
    if (busy) throw StateError('profile_running');
    _running = true;
    _cancelled = false;
    _timedOut = false;
    _userCancelled = false;
    _invalidationFailure = null;
    var receiptStarted = false;
    final deadlineTimer = Timer(maxDuration, () {
      if (!_userCancelled) {
        _timedOut = true;
        _stopClients();
      }
    });
    _report(_t('正在读取本机资料…', 'Reading data on this phone…'));
    var succeeded = false;
    // The round under way may finish after the app leaves the foreground.
    // When the system takes the time back, it pauses like a deadline: saved
    // stages stay and the next round resumes from them.
    await execution?.begin(() {
      if (!_userCancelled) {
        _timedOut = true;
        _stopClients();
      }
    });
    try {
      await SecureContextPersistence(receiptKey).write(
        jsonEncode({
          ..._budgetMetadata,
          'status': 'running',
          'started_at': DateTime.now().toUtc().toIso8601String(),
          'coverage': <String, int>{},
        }),
      );
      receiptStarted = true;
      await _run(
        savedObservationsOnly: savedObservationsOnly,
        maxNewBatches: maxNewBatches,
      );
      succeeded = true;
    } catch (error, stack) {
      final failure = _pauseFailure(error);
      final code = profileRunErrorCode(failure);
      final reason = code == 'profile_deadline'
          ? _t('本轮整理已到时，已暂停', 'This round ran out of time and paused')
          : code == 'profile_cancelled'
          ? _t('已暂停生成', 'Paused')
          : _t('整理未完成：$code', 'Didn’t finish: $code');
      _report(
        _t(
          '$reason，消息仍保存在手机。已保存的观察可在资料和授权未变化时继续使用。',
          '$reason. Messages stay on this phone, and saved observations can be reused while the data and permissions stay the same.',
        ),
      );
      // Preserve coverage written by the writer, including an interrupted run.
      // Failure before writer creation still replaces the previous run's receipt.
      try {
        final raw = receiptStarted
            ? await SecureContextPersistence(receiptKey).read()
            : null;
        final previous = raw == null ? null : jsonDecode(raw);
        await SecureContextPersistence(receiptKey).write(
          jsonEncode({
            if (previous is Map<String, dynamic>) ...previous,
            ..._budgetMetadata,
            'status': {'profile_deadline', 'profile_cancelled'}.contains(code)
                ? 'paused'
                : 'interrupted',
            'error_code': code,
            'finished_at': DateTime.now().toUtc().toIso8601String(),
            if (previous is! Map || previous['coverage'] is! Map)
              'coverage': <String, int>{},
          }),
        );
      } catch (_) {
        /* Diagnostics must not replace the actual failure. */
      }
      Error.throwWithStackTrace(failure, stack);
    } finally {
      deadlineTimer.cancel();
      await execution?.end(success: succeeded);
      _running = false;
      if (!_disposed) notifyListeners();
    }
  }

  Object _pauseFailure(Object error) {
    if (error is ProfileGenerationTerminalFailure) {
      return ProfileGenerationTerminalFailure(_pauseFailure(error.cause));
    }
    // Only a cancelled operation can be attributed to a requested pause.
    // Permission failures and unrelated provider/storage errors keep their cause.
    if (error is! AgentFailure || error.code != 'cancelled') return error;
    if (_invalidationFailure != null) return _invalidationFailure!;
    if (_timedOut) return const ProfileRunFailure.deadline();
    if (_userCancelled) return const ProfileRunFailure.cancelled();
    return error;
  }

  Future<void> _run({
    required bool savedObservationsOnly,
    int? maxNewBatches,
  }) async {
    final model = await models.readForPurpose(ModelPurpose.support);
    if (model == null) throw const AgentFailure('model_required');
    final provider = '${model.endpoint}|${model.model}';
    final feishuConfigured =
        connector.ready && connector.sources.sources.isNotEmpty;
    if (feishuConfigured) {
      await connector.sources.enableDefaultProcessing(provider);
    }
    // One snapshot of the phone's own sources serves the whole run.
    final localRecords = await hub.readLocal();
    if (!connector.ready && localRecords.isEmpty) {
      throw const AgentFailure('connector_unavailable');
    }
    final useFeishu = feishuConfigured
        ? hub.feishuGranted(provider) || localRecords.isEmpty
        : connector.ready && localRecords.isEmpty;
    final generation = connector.auth.generation,
        authorizationEpoch = connector.auth.authorizationEpoch,
        sourceRevision = connector.sources.revision,
        consentRevision = connector.sources.processingRevision;
    publication.requireCurrent();
    if (useFeishu) {
      connector.sources.validateProcessing(
        provider,
        'profile',
        consentRevision,
      );
    }
    await repository.open();
    final originals = await hub.read(
      provider,
      withFeishu: useFeishu,
      localRecords: localRecords,
    );
    if (_cancelled) {
      throw _invalidationFailure ?? const AgentFailure('cancelled');
    }
    if (useFeishu &&
        (!connector.ready ||
            connector.auth.generation != generation ||
            connector.auth.authorizationEpoch != authorizationEpoch)) {
      throw StateError('authorization_changed');
    }
    publication.requireCurrent();
    final aliasStore = SecureContextPersistence(
      ProfileEvidence.aliasStorageKey,
    );
    final evidence = await ProfileEvidence.build(
      originals,
      validThrough: connector.sources.now().add(maxDuration),
      aliases: ProfileEvidence.decodeAliases(await aliasStore.read()),
    );
    // Kept before any request goes out, so the next run numbers these records
    // the same way and its unchanged requests replay their checkpoints.
    await aliasStore.write(jsonEncode(evidence.aliases));
    // Checkpoints live as long as the shortest-lived record read; with only
    // the phone's own sources, as long as Feishu access would.
    final checkpointExpiry =
        evidence.expiresAt ??
        connector.sources.now().toUtc().add(const Duration(days: 30));
    // A saved stage lives as long as the records it read; the phone's own
    // sources alone, as long as Feishu access would.
    DateTime stageExpiry(Iterable<Object?> refs) =>
        evidence.expiryOf(refs) ??
        connector.sources.now().toUtc().add(const Duration(days: 30));
    final startFingerprints = <String, String>{
      for (final record in originals)
        if (!isLocalEvidence(record['evidence_id']))
          record['evidence_id'] as String:
              ProfileRepository.evidenceFingerprint(record),
    };
    var checkedRevision = sourceRevision;
    void checkRun({bool ignoreCancellation = false}) {
      if (_cancelled && !ignoreCancellation) {
        throw _invalidationFailure ?? const AgentFailure('cancelled');
      }
      if (evidence.expired(connector.sources.now())) {
        throw const AgentFailure('source_expired');
      }
    }

    void validateSourceScope() {
      publication.requireCurrent();
      if (!useFeishu) return;
      if (!connector.ready ||
          connector.auth.generation != generation ||
          connector.auth.authorizationEpoch != authorizationEpoch) {
        throw StateError('authorization_changed');
      }
      connector.sources.validateProcessing(
        provider,
        'profile',
        consentRevision,
      );
      // Messages arriving during the run are the next round's input: this
      // one finishes on the snapshot it started with. A record of that
      // snapshot that was edited or removed is another matter: nothing
      // written from it may be sent on, saved or published.
      final revision = connector.sources.revision;
      if (revision != checkedRevision) {
        final current = {
          for (final message in connector.sources.messagesByEvidenceIds(
            startFingerprints.keys,
          ))
            message['evidence_id']: ProfileRepository.evidenceFingerprint(
              message,
            ),
        };
        if (startFingerprints.entries.any(
          (entry) => current[entry.key] != entry.value,
        )) {
          throw StateError('stale_inputs');
        }
        checkedRevision = revision;
      }
    }

    checkRun();
    validateSourceScope();

    Future<void> validate({bool ignoreCancellation = false}) async {
      checkRun(ignoreCancellation: ignoreCancellation);
      final current = await models.readForPurpose(ModelPurpose.support);
      checkRun(ignoreCancellation: ignoreCancellation);
      if (current == null ||
          '${current.endpoint}|${current.model}' != provider ||
          current.protocol != model.protocol ||
          current.key != model.key) {
        throw StateError('provider_changed');
      }
      validateSourceScope();
    }

    final checkpoint = ProfileObservationCheckpoint(
      SecureContextPersistence(
        ProfileObservationCheckpoint.incrementalStorageKey,
      ),
      scope: ProfileObservationCheckpoint.digest({
        'algorithm': ProfileObservationCheckpoint.algorithm,
        'credential': ProfileObservationCheckpoint.digest(model.key),
        'provider': provider,
        'protocol': model.protocol.name,
        'account': connector.sources.identity,
        'auth_generation': generation,
        'source_generation': connector.sources.generation,
        'space': publication.spaceId,
        'device': publication.deviceId,
        'consent_revision': consentRevision,
      }),
      expiresAt: checkpointExpiry,
      maxBytes: 4 * 1024 * 1024,
      now: connector.sources.now,
      authorize: () => validate(ignoreCancellation: true),
    );

    final generationScope = _generationScope(model, evidence);
    final checkpointScope = _checkpointScope(model);
    final pipelineCheckpoint = ProfilePipelineCheckpoint(
      SecureContextPersistence(ProfilePipelineCheckpoint.storageKey),
      scope: checkpointScope,
      expiresAt: checkpointExpiry,
      now: connector.sources.now,
      authorize: () => validate(ignoreCancellation: true),
    );
    const pipelineStages = {
      'timeline_select',
      'timeline_reconcile',
      'timeline_compose',
      'timeline_review',
    };
    String? lastStage;
    // One model request. [onDelta] sees the reply as it grows (and a reset
    // when the transport replays it from the start).
    Future<String> request(
      String stage,
      List<Map<String, dynamic>> messages, {
      required bool jsonObject,
      void Function(String text, bool reset)? onDelta,
      Future<void> Function()? drain,
    }) async {
      await validate();
      checkRun();
      // The conversation comes first: no new request starts while a reply
      // is streaming to the user.
      while (yieldTo?.call() ?? false) {
        await Future<void>.delayed(yieldPoll);
        checkRun();
      }
      final reservation = await budget?.reserve(
        model,
        messages,
        jsonObject: jsonObject,
      );
      await validate();
      checkRun();
      // Usage is settled from the Dart transport only, so a build that
      // accounts for cost stays on it.
      final client =
          (budget == null ? clientFactory : null)?.call(
            timeout: const Duration(minutes: 3),
            collectUsage: budget != null || onUsage != null,
            disableThinking: true,
            jsonObject: jsonObject,
          ) ??
          ModelClient(
            timeout: const Duration(minutes: 3),
            collectUsage: budget != null || onUsage != null,
            usageFeature: UsageFeature.profile,
            disableThinking: true,
            jsonObject: jsonObject,
            // Stages resume on their own; a failure is recorded, not retried.
            retryDelays: const [],
          );
      _clients.add(client);
      var content = '';
      try {
        await for (final delta in client.stream(model, messages)) {
          final reset = delta['_nova_replace'] == true;
          if (reset) content = '';
          final text = delta['content'] as String? ?? '';
          content += text;
          onDelta?.call(text, reset);
          await drain?.call();
        }
        if (reservation != null && client.completedUsage != null) {
          await budget!.settle(reservation, client.completedUsage!);
        }
        final usage = client.completedUsage;
        if (usage != null) onUsage?.call(stage, usage);
        await validate();
        return content;
      } finally {
        client.cancel();
        _clients.remove(client);
      }
    }

    Future<Map<String, dynamic>> complete(
      String stage,
      String instructions,
      Map<String, dynamic> input,
    ) async {
      if (const {
        'observations',
        ...pipelineStages,
        'profile_compact',
      }.contains(stage)) {
        lastStage = stage;
      }
      for (var attempt = 0; attempt < 2; attempt++) {
        final content = await request(stage, [
          {
            'role': 'system',
            'content':
                instructions +
                (attempt == 0
                    ? ''
                    : ' 上次JSON格式错误，只返回一个JSON对象，不使用Markdown围栏或解释。'),
          },
          {'role': 'user', 'content': jsonEncode(input)},
        ], jsonObject: model.supportsJsonObject);
        try {
          return await decodeCompletedProfileResponse(
            content,
            collection: stage == 'timeline_select' ? 'topics' : null,
            validate: validate,
          );
        } on FormatException catch (error) {
          if (pipelineStages.contains(stage)) {
            if (useTimelinePipeline && error is ProfileResponseFormatFailure) {
              rethrow;
            }
            throw AgentFailure(
              stage == 'timeline_select' || stage == 'timeline_reconcile'
                  ? 'profile_selection_invalid'
                  : 'profile_timeline_invalid',
            );
          }
          if (attempt == 1) throw const AgentFailure('invalid_profile_json');
        }
      }
      throw const AgentFailure('invalid_profile_json');
    }

    // The reply is read line by line while it streams: every completed line
    // is handed over at once, so a card is validated and published before
    // the next one is written.
    Future<void> completeLines(
      String stage,
      String instructions,
      Map<String, dynamic> input,
      Future<void> Function(Object? row) onRow,
    ) async {
      lastStage = stage;
      final lines = ProfileLineReader();
      final pending = <Object?>[];
      Future<void> drain() async {
        while (pending.isNotEmpty) {
          await onRow(pending.removeAt(0));
        }
      }

      final content = await request(
        stage,
        [
          {'role': 'system', 'content': instructions},
          {'role': 'user', 'content': jsonEncode(input)},
        ],
        // A JSON-object response format allows one object only.
        jsonObject: false,
        onDelta: (text, reset) {
          if (reset) {
            lines.reset();
            // Rows of the first attempt not handed over yet are void too.
            pending
              ..clear()
              ..add(timelineStreamReset);
          }
          pending.addAll(lines.add(text));
        },
        drain: drain,
      );
      pending.addAll(lines.finish(content));
      await drain();
    }

    void changed() {
      try {
        validateSourceScope();
      } catch (error) {
        // Preserve the first invalidation even if stopping the HTTP client
        // subsequently reports only cancellation or cleanup crosses a deadline.
        _invalidationFailure ??= error;
        _stopClients();
      }
    }

    final conversationDisk = SecureContextPersistence(
          'nova.profile.task.context.v1',
        ),
        journalDisk = SecureContextPersistence('nova.profile.task.tools.v1'),
        receipt = SecureContextPersistence(receiptKey);
    // Remove legacy transcripts; intermediate text now stays only in memory.
    await conversationDisk.write('{"schema_version":1,"conversations":[]}');
    await journalDisk.write('{"schema_version":1,"records":{}}');
    connector.addListener(changed);
    publication.addListener(changed);
    var activeRun = true;
    final modelChanges = models.changes.listen((_) async {
      try {
        await validate();
      } catch (error) {
        if (activeRun) {
          _invalidationFailure ??= error;
          _stopClients();
        }
      }
    });
    var outcome = 'interrupted';
    String? failureCode;
    // Snapshot before progressive Profile publications can replace repository metadata.
    final previousPublication = repository.value;
    final sameTimelineScope =
        previousPublication?['processing_provider'] == provider &&
        previousPublication?['consent_revision'] == consentRevision &&
        previousPublication?['source_generation'] ==
            connector.sources.generation;
    // Corrections were removed; the basis keeps the digest of their empty
    // context so existing timeline input bases stay comparable.
    final correctionDigest = ProfileObservationCheckpoint.digest('');
    final previousBasis =
        sameTimelineScope &&
            previousPublication?['timeline_basis_corrections'] ==
                correctionDigest
        ? (previousPublication?['timeline_input_basis'] as Map?)
        : null;
    final checkpointRecords = evidence.checkpointRecords(evidence.records);
    final currentBasis = evidence.timelineEvidenceDigests;
    final originalIds = <String, String>{
      for (var i = 0; i < evidence.records.length; i++)
        evidence.records[i]['evidence_id'] as String:
            checkpointRecords[i]['evidence_id'] as String,
    };
    // A saved stage may hold a label that came from an earlier card. Once a
    // record behind the last result was edited, removed or has expired, no
    // saved stage is replayed: only records added since keep them.
    if (previousBasis != null &&
        previousBasis.entries.any(
          (entry) => currentBasis[entry.key] != entry.value,
        )) {
      // The group index (07) survives, minus the groups that hold a record
      // that changed or left: the others stay grouped and are not written
      // again.
      final indexKey = TimelinePipeline.groupIndexKey(checkpointScope);
      final saved = await pipelineCheckpoint.load(indexKey);
      await pipelineCheckpoint.clear();
      // Only records still in the window whose content changed: one that
      // slid out leaves its group, which is dropped once all members left.
      final kept = TimelinePipeline.indexWithout(
        saved,
        TimelinePipeline.editedRecords(previousBasis, currentBasis),
      );
      if (kept != null) {
        final aliasOf = {
          for (final entry in originalIds.entries) entry.value: entry.key,
        };
        await pipelineCheckpoint.save(
          indexKey,
          kept,
          expiresAt: stageExpiry([
            for (final group in kept['response']['groups'] as List)
              for (final id in group['refs'] as List) ?aliasOf[id],
          ]),
        );
      }
    }
    final newInputIds = previousBasis == null
        ? null
        : [
            for (final entry in originalIds.entries)
              if (previousBasis[entry.value] != currentBasis[entry.value])
                entry.key,
          ];
    // Records the last result covered whose content changed since: edits,
    // never new records or ones a failed batch left uncovered (07).
    final changedInputIds = previousBasis == null
        ? null
        : [
            for (final entry in originalIds.entries)
              if (previousBasis.containsKey(entry.value) &&
                  previousBasis[entry.value] != currentBasis[entry.value])
                entry.key,
          ];
    // Visible historical cards retain their identity across consent refreshes.
    // A card is model-visible only while every durable ref is still authorized
    // and restorable; retained history of removed sources must not be replayed.
    final availableRefs = Set<String>.from(
      previousPublication?['available_evidence_ids'] as List? ?? const [],
    );
    final priorCards = <Map<String, dynamic>>[];
    for (final card in previousPublication?['entries'] as List? ?? []) {
      if (card['kind'] != 'timeline' ||
          card['policy_revision'] is! int ||
          card['policy_revision'] < 2) {
        continue;
      }
      final durable = Set<String>.from(card['evidence_ids'] as List);
      // Sources and citations alike in this run's aliases: a revision that
      // is withdrawn puts this card back, and it is published again as is.
      final aliased = evidence.aliasCard(card as Map);
      if (!durable.every(availableRefs.contains) || aliased == null) {
        continue;
      }
      priorCards.add({
        ...aliased,
        'identity_evidence_ids': List<String>.from(
          card['evidence_ids'] as List,
        ),
      });
    }
    late final TimelinePipeline? pipeline;
    final retractedSoFar = <String>{};
    Map<String, String> timelineBasis(bool complete) => {
      for (final entry in currentBasis.entries)
        if (previousBasis?.containsKey(entry.key) == true)
          entry.key: previousBasis![entry.key] as String,
      for (final ref
          in complete
              ? pipeline!.inputEvidenceIds
              : pipeline!.completedEvidenceIds)
        originalIds[ref]!: currentBasis[originalIds[ref]]!,
    };
    late final ProfileWriter writer;
    // False when the snapshot was held back (an earlier, stronger publication
    // stays until this run catches up): nothing of it is out yet.
    Future<bool> publishProgress(
      String entries,
      Map<String, int> coverage, {
      required bool partial,
      Map<String, String>? timelineInputBasis,
      Set<String> retractedTimelineKeys = const {},
    }) async {
      await validate();
      final existing = repository.value;
      // A replay walks completed batches before reaching the interruption point.
      // Keep the stronger durable publication until this run catches up.
      if (partial && existing?['generation_scope'] == generationScope) {
        final old = existing?['coverage'] as Map?;
        if (existing?['partial'] != true ||
            (old?['validated_observation_records'] as int? ?? 0) >
                (coverage['validated_observation_records'] ?? 0) ||
            (old?['final_original_records'] as int? ?? 0) >
                (coverage['final_original_records'] ?? 0)) {
          return false;
        }
      }
      await repository.publish(
        evidence.restoreCitations(entries),
        sourceRevision: sourceRevision,
        consentRevision: consentRevision,
        provider: provider,
        incompleteBatches: writer.incompleteBatches,
        partial: partial,
        coverage: coverage,
        generationScope: generationScope,
        mergeTimelineHistory: true,
        timelineInputBasis: timelineInputBasis,
        retractedTimelineKeys: retractedTimelineKeys,
        timelineBasisCorrections: correctionDigest,
        profileState: writer.profileState,
        invalidatedProfileSections: writer.invalidatedProfileSections,
        withFeishu: useFeishu,
        localRecords: localRecords,
        expectedFingerprints: startFingerprints,
      );
      await validate();
      _report(_t('已保存核对完成的内容，正在继续整理…', 'Saved what was checked; continuing…'));
      return true;
    }

    pipeline = useTimelinePipeline
        ? TimelinePipeline(
            complete: complete,
            authorize: validate,
            cacheScope: checkpointScope,
            evidenceIdentities: originalIds,
            evidenceDigests: {
              for (final entry in originalIds.entries)
                entry.key: currentBasis[entry.value]!,
            },
            loadCheckpoint: pipelineCheckpoint.load,
            saveCheckpoint: (key, value, refs) => pipelineCheckpoint.save(
              key,
              value,
              expiresAt: stageExpiry(refs),
            ),
            completeLines: completeLines,
            onEvent: (event) => _emit(switch (event['stage']) {
              'timeline_select' => ProfileStageEvent(
                'timeline_selecting',
                done: event['done'] as int?,
                total: event['total'] as int?,
              ),
              'timeline_compose' => ProfileStageEvent(
                'timeline_writing',
                done: event['done'] as int?,
                total: event['total'] as int?,
              ),
              'timeline_review' => ProfileStageEvent(
                'timeline_reviewing',
                done: event['done'] as int?,
                total: event['total'] as int?,
              ),
              _ => ProfileStageEvent(
                'timeline_card',
                date: event['date'] as String?,
                labels: [?event['title'] as String?],
              ),
            }),
            onPublish: (result) async {
              // Kept for the final publication: a progress snapshot carrying a
              // withdrawal may have been held back (07).
              retractedSoFar.addAll(result.retractedKeys);
              writer.updatePipelineCoverage(result.coverage);
              writer.updateTimelineEvidence(pipeline!.readEvidenceIds);
              return publishProgress(
                writer.withVerifiedProfile(result.entries),
                writer.coverage,
                partial: true,
                timelineInputBasis: timelineBasis(!result.partial),
                retractedTimelineKeys: result.retractedKeys.toSet(),
              );
            },
          )
        : null;
    writer = ProfileWriter(
      now: connector.sources.now,
      timelinePipeline: pipeline,
      onProfilePublish: (entries, coverage) =>
          publishProgress(entries, coverage, partial: writer.isPartial),
      complete: complete,
      language: language,
      onProgress: _report,
      onEvent: (event) => _emit(
        ProfileStageEvent(
          event['stage'] as String,
          done: event['done'] as int?,
          total: event['total'] as int?,
          count: event['count'] as int?,
          labels: [...?event['labels'] as List<String>?],
        ),
      ),
      loadReusableObservations: (messages) async {
        await validate();
        final reused = await checkpoint.loadReusable(
          evidence.checkpointRecords(messages),
        );
        await validate();
        return ProfileObservationReuse(
          evidence.restoreCheckpointIds(reused.recordIds),
          evidence.restoreCheckpointFacts(reused.facts),
        );
      },
      loadValidatedBatch: (messages) async {
        await validate();
        final value = await checkpoint.load(
          evidence.checkpointRecords(messages),
        );
        await validate();
        return value == null ? null : evidence.restoreCheckpointFacts(value);
      },
      saveValidatedBatch: (messages, facts) async {
        await validate();
        await checkpoint.save(
          evidence.checkpointRecords(messages),
          evidence.checkpointFacts(facts),
          expiresAt: stageExpiry([
            for (final message in messages) message['evidence_id'],
          ]),
        );
        await validate();
      },
    );
    // The published profile in this run's local ids. Derived text whose
    // durable sources are not all still authorized, readable and unchanged
    // (the repository's fingerprint check) is marked stale: the writer never
    // sends it to a model or republishes it, and regenerates a stale about.
    ({List<String> refs, bool stale}) priorRefs(Object? durable) {
      final ids = durable is List ? durable : const [];
      final local = evidence.localRefs(ids);
      return (
        refs: local,
        stale:
            ids.isEmpty ||
            local.length != ids.length ||
            !ids.every(availableRefs.contains),
      );
    }

    final priorProfile = <Map<String, dynamic>>[
      for (final entry in previousPublication?['entries'] as List? ?? [])
        if (entry is Map && entry['kind'] == 'profile')
          (() {
            final refs = priorRefs(entry['evidence_ids']);
            return {
              ...Map<String, dynamic>.from(entry),
              'evidence_ids': refs.refs,
              if (refs.stale) 'stale': true,
              if (entry['items'] is List)
                'items': [
                  for (final item in entry['items'] as List)
                    if (item is Map)
                      (() {
                        final itemRefs = priorRefs(item['refs']);
                        return {
                          ...Map<String, dynamic>.from(item),
                          'refs': itemRefs.refs,
                          if (itemRefs.stale) 'stale': true,
                        };
                      })(),
                ],
            };
          })(),
    ];
    final priorProfileState = previousPublication?['profile_state'] is Map
        ? Map<String, dynamic>.from(
            previousPublication!['profile_state'] as Map,
          )
        : null;
    final forceCompaction = _compactionRequested;
    final compactionRequest = _compactionRequests;
    final cachedCounts = connector.sources.statusCounts;
    final skippedSources = connector.sources.skippedSummary;
    final excludedEvidence = {
      'near_expiry': evidence.expiringCount,
      'copied_participant_text': evidence.copiedCount,
      'empty_or_redacted': evidence.emptyOrRedactedCount,
    };
    try {
      await receipt.write(
        jsonEncode({
          ..._budgetMetadata,
          'status': 'running',
          'space_scope': publication.spaceId,
          'source_revision': sourceRevision,
          'consent_revision': consentRevision,
        }),
      );
      _report(
        _t(
          '正在分批归纳${hub.sourceNames(originals, language).join('、')}文本…${evidence.expiringCount == 0 ? '' : '已跳过 ${evidence.expiringCount} 条将在处理期间到期的消息。'}',
          'Summarizing ${hub.sourceNames(originals, language).join(', ')} text in batches…${evidence.expiringCount == 0 ? '' : ' Skipped ${evidence.expiringCount} messages that expire during processing.'}',
        ),
      );
      final bySource = <String, int>{};
      for (final record in originals) {
        final name = hub.sourceName(record, language);
        bySource[name] = (bySource[name] ?? 0) + 1;
      }
      for (final entry in bySource.entries) {
        _emit(
          ProfileStageEvent('reading', source: entry.key, count: entry.value),
        );
      }
      final entries = await writer.generate(
        evidence.records,
        savedObservationsOnly: savedObservationsOnly,
        maxNewBatches: maxNewBatches,
        priorCards: priorCards,
        newInputIds: newInputIds,
        changedInputIds: changedInputIds,
        priorProfile: priorProfile,
        priorProfileState: priorProfileState,
        forceCompaction: forceCompaction,
        suppressedNames: repository.suppressedNames,
      );
      await validate();
      checkRun();
      await repository.publish(
        evidence.restoreCitations(entries),
        sourceRevision: sourceRevision,
        consentRevision: consentRevision,
        provider: provider,
        incompleteBatches: writer.incompleteBatches,
        partial: writer.isPartial,
        coverage: writer.coverage,
        generationScope: generationScope,
        mergeTimelineHistory: useTimelinePipeline,
        retractedTimelineKeys: retractedSoFar,
        timelineBasisCorrections: correctionDigest,
        profileState: writer.profileState,
        invalidatedProfileSections: writer.invalidatedProfileSections,
        withFeishu: useFeishu,
        localRecords: localRecords,
        expectedFingerprints: startFingerprints,
        timelineInputBasis: pipeline == null
            ? null
            : timelineBasis(
                (pipeline.coverage['timeline_pending_batches'] ?? 0) == 0,
              ),
      );
      await validate();
      await pipeline?.recordFinalPublication();
      await validate();
      if (repository.value == null) {
        throw const AgentFailure('profile_not_published');
      }
      // The explicit request is consumed only after the profile step ran with
      // it and its outcome (a compaction, or a counted failure that then backs
      // off) is persisted. A request made during this run stays.
      if (forceCompaction && writer.profileState != null) {
        _compactionServed = compactionRequest;
      }
      outcome = writer.isPartial ? 'partial' : 'completed';
      _emit(const ProfileStageEvent('done'));
      // Keep validated observations/stages for an interrupted or explicit rerun.
      // Scope/expiry/revocation invalidation owns their lifetime.
      if (writer.profileFailureCode == 'profile_no_saved_observations') {
        throw StateError('profile_no_saved_observations');
      }
      if (writer.profileFailureCode != null) {
        throw const AgentFailure('profile_output_invalid');
      }
      if ((writer.coverage['timeline_incomplete_batches'] ?? 0) > 0) {
        throw StateError('profile_timeline_partial');
      }
      _report(
        language != 'zh'
            ? '${writer.isPartial ? 'Partial results are ready; remaining messages can be added later. ' : ''}Done: ${cachedCounts['available'] ?? 0} usable texts cached, ${writer.observedRecordCount + writer.reusedObservationRecordCount} observed in batches (${writer.observedRecordCount} new, ${writer.reusedObservationRecordCount} reused); results cite ${writer.selectedOriginalCount} originals.'
                  '${skippedSources.isEmpty ? '' : ' Not sent to the model: $skippedSources.'}'
                  '${excludedEvidence.values.every((n) => n == 0) ? '' : ' Excluded before observing: ${evidence.expiringCount} expiring, ${evidence.copiedCount} reposts of others’ text, ${evidence.emptyOrRedactedCount} empty or redacted.'}'
                  '${writer.incompleteBatches == 0 ? '' : ' ${writer.incompleteBatches} batches didn’t fully pass checks; only the checked parts are used, so results are incomplete.'}'
            : '${writer.isPartial ? '已生成部分结果，未整理的消息可继续补充；' : ''}整理完成：缓存中 ${cachedCounts['available'] ?? 0} 条可用文本，${writer.observedRecordCount + writer.reusedObservationRecordCount} 条合格文本完成分批观察（本轮 ${writer.observedRecordCount} 条、复用 ${writer.reusedObservationRecordCount} 条）；结果引用 ${writer.selectedOriginalCount} 条原文。'
                  '${skippedSources.isEmpty ? '' : '未送入模型：$skippedSources。'}'
                  '${excludedEvidence.values.every((n) => n == 0) ? '' : '观察前排除：${evidence.expiringCount} 条即将到期、${evidence.copiedCount} 条重复转贴他人正文、${evidence.emptyOrRedactedCount} 条空白或脱敏后无内容。'}'
                  '${writer.incompleteBatches == 0 ? '' : '${writer.incompleteBatches} 批观察未全部通过核对，仅使用已通过部分，结果不完整。'}',
      );
    } catch (error, stack) {
      var failure = error;
      // Cancel/time limits keep valid completed work; permission or source
      // changes erase it even when publication failed before a cache operation.
      try {
        await validate(ignoreCancellation: true);
      } catch (validationError) {
        await checkpoint.clear();
        await pipelineCheckpoint.clear();
        if (const {
          'source_expired',
          'authorization_changed',
          'provider_changed',
          'stale_inputs',
          'processing_consent_required',
          'local_host_required',
        }.contains(profileRunErrorCode(validationError))) {
          failure = validationError;
        }
      }
      failure = _pauseFailure(failure);
      failureCode = profileRunErrorCode(failure);
      if (writer.profileFailureCode != null &&
          writer.profileFailureCode != 'profile_no_saved_observations') {
        failure = ProfileGenerationTerminalFailure(failure);
      }
      Error.throwWithStackTrace(failure, stack);
    } finally {
      lastCoverage = writer.coverage;
      lastPipelineValidation = pipeline?.validationDiagnostics;
      connector.removeListener(changed);
      publication.removeListener(changed);
      activeRun = false;
      await modelChanges.cancel();
      _stopClients();
      await receipt.write(
        jsonEncode({
          ..._budgetMetadata,
          'status': outcome,
          'error_code': ?failureCode,
          'model': ['qwen-flash', 'qwen3-vl-plus'].contains(model.model)
              ? model.model
              : 'other',
          'space_scope': publication.spaceId,
          'source_revision': sourceRevision,
          'consent_revision': consentRevision,
          'finished_at': DateTime.now().toUtc().toIso8601String(),
          'coverage': writer.coverage,
          'last_stage': ?lastStage,
          'profile_validation_error': ?writer.profileFailureCode,
          'pipeline_validation': ?lastPipelineValidation,
          'cached_message_statuses': cachedCounts,
          'excluded_before_observations': excludedEvidence,
        }),
      );
    }
  }

  @override
  void dispose() {
    _disposed = true;
    cancel();
    unawaited(_events.close());
    super.dispose();
  }

  void cancel() {
    if (!_timedOut) _userCancelled = true;
    _stopClients();
  }

  void _stopClients() {
    _cancelled = true;
    for (final client in _clients) {
      client.cancel();
    }
  }
}
