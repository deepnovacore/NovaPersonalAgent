import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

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
    this.useTimelinePipeline = true,
    this.maxDuration = const Duration(minutes: 15),
  });
  final _spaceScope = SpaceStorage.scope;

  /// This agent's own phone sources; unset reads [EvidenceHub.localSources].
  final List<EvidenceSource>? localSources;
  final String language;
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
    final sourceRevision = connector.sources.revision,
        generation = connector.auth.generation,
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
      if (connector.sources.revision != sourceRevision) {
        throw StateError('stale_inputs');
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

  static const budgetId = String.fromEnvironment('NOVA_PROFILE_BUDGET_ID');
  final budget = budgetId.isEmpty
      ? null
      : ProfileBudget(
          SecureContextPersistence('nova.profile.budget.$budgetId'),
        );
  Map<String, dynamic> get _budgetMetadata =>
      budget == null ? {} : {'budget_id': budgetId};

  void _report(String value) {
    status =
        '$value${budget == null ? '' : '\n已记账（保守估算）¥${(budget!.reservedMicroyuan / 1000000).toStringAsFixed(3)}；实际费用以账单为准'}';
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
    _report('正在读取本机资料…');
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
    } catch (error, stack) {
      final failure = _pauseFailure(error);
      final code = profileRunErrorCode(failure);
      final reason = code == 'profile_deadline'
          ? '本轮整理已到时，已暂停'
          : code == 'profile_cancelled'
          ? '已暂停生成'
          : '整理未完成：$code';
      _report('$reason，消息仍保存在手机。已保存的观察可在资料和授权未变化时继续使用。');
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
    final evidence = await ProfileEvidence.build(
      originals,
      validThrough: connector.sources.now().add(maxDuration),
    );
    // Checkpoints live as long as the shortest-lived record read; with only
    // the phone's own sources, as long as Feishu access would.
    final checkpointExpiry =
        evidence.expiresAt ??
        connector.sources.now().toUtc().add(const Duration(days: 30));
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
      if (connector.sources.revision != sourceRevision) {
        throw StateError('stale_inputs');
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
    final pipelineCheckpoint = ProfilePipelineCheckpoint(
      SecureContextPersistence(ProfilePipelineCheckpoint.storageKey),
      scope: generationScope,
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
        await validate();
        checkRun();
        final messages = <Map<String, dynamic>>[
          {
            'role': 'system',
            'content':
                instructions +
                (attempt == 0
                    ? ''
                    : ' 上次JSON格式错误，只返回一个JSON对象，不使用Markdown围栏或解释。'),
          },
          {'role': 'user', 'content': jsonEncode(input)},
        ];
        final jsonObject = model.supportsJsonObject;
        final reservation = await budget?.reserve(
          model,
          messages,
          jsonObject: jsonObject,
        );
        await validate();
        checkRun();
        final client = ModelClient(
          timeout: const Duration(minutes: 3),
          collectUsage: budget != null,
          disableThinking: true,
          jsonObject: jsonObject,
        );
        _clients.add(client);
        var content = '';
        try {
          await for (final delta in client.stream(model, messages)) {
            if (delta['_nova_replace'] == true) content = '';
            content += delta['content'] as String? ?? '';
          }
          return await decodeCompletedProfileResponse(
            content,
            collection: stage == 'timeline_select' ? 'topics' : null,
            validate: validate,
            settleUsage: reservation != null && client.completedUsage != null
                ? () => budget!.settle(reservation, client.completedUsage!)
                : null,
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
        } finally {
          client.cancel();
          _clients.remove(client);
        }
      }
      throw const AgentFailure('invalid_profile_json');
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
    final newInputIds = previousBasis == null
        ? null
        : [
            for (final entry in originalIds.entries)
              if (previousBasis[entry.value] != currentBasis[entry.value])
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
      final restored = evidence.restoreCheckpointIds(durable);
      if (!durable.every(availableRefs.contains) ||
          restored.length != durable.length) {
        continue;
      }
      priorCards.add({
        ...Map<String, dynamic>.from(card as Map),
        'identity_evidence_ids': List<String>.from(
          card['evidence_ids'] as List,
        ),
        'evidence_ids': restored.toList(),
      });
    }
    late final TimelinePipeline? pipeline;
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
    Future<void> publishProgress(
      String entries,
      Map<String, int> coverage, {
      required bool partial,
      Map<String, String>? timelineInputBasis,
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
          return;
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
        timelineBasisCorrections: correctionDigest,
        profileState: writer.profileState,
        invalidatedProfileSections: writer.invalidatedProfileSections,
        withFeishu: useFeishu,
        localRecords: localRecords,
      );
      await validate();
      _report('已保存核对完成的内容，正在继续整理…');
    }

    pipeline = useTimelinePipeline
        ? TimelinePipeline(
            complete: complete,
            authorize: validate,
            cacheScope: generationScope,
            evidenceIdentities: originalIds,
            loadCheckpoint: pipelineCheckpoint.load,
            saveCheckpoint: pipelineCheckpoint.save,
            onPublish: (result) async {
              writer.updatePipelineCoverage(result.coverage);
              writer.updateTimelineEvidence(pipeline!.readEvidenceIds);
              await publishProgress(
                writer.withVerifiedProfile(result.entries),
                writer.coverage,
                partial: true,
                timelineInputBasis: timelineBasis(!result.partial),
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
      onProgress: _report,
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
        '正在分批归纳${hub.sourceNames(originals, language).join('、')}文本…${evidence.expiringCount == 0 ? '' : '已跳过 ${evidence.expiringCount} 条将在处理期间到期的消息。'}',
      );
      final entries = await writer.generate(
        evidence.records,
        savedObservationsOnly: savedObservationsOnly,
        maxNewBatches: maxNewBatches,
        priorCards: priorCards,
        newInputIds: newInputIds,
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
        timelineBasisCorrections: correctionDigest,
        profileState: writer.profileState,
        invalidatedProfileSections: writer.invalidatedProfileSections,
        withFeishu: useFeishu,
        localRecords: localRecords,
        timelineInputBasis: pipeline == null
            ? null
            : timelineBasis(
                (pipeline.coverage['timeline_pending_batches'] ?? 0) == 0,
              ),
      );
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
        '${writer.isPartial ? '已生成部分结果，未整理的消息可继续补充；' : ''}整理完成：缓存中 ${cachedCounts['available'] ?? 0} 条可用文本，${writer.observedRecordCount + writer.reusedObservationRecordCount} 条合格文本完成分批观察（本轮 ${writer.observedRecordCount} 条、复用 ${writer.reusedObservationRecordCount} 条）；结果引用 ${writer.selectedOriginalCount} 条原文。'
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
