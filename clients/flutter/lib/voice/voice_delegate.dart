import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import '../space/space_storage.dart';
import '../agent_core/agent_core_host.dart';
import '../agent_core/background_execution.dart';
import '../agent_core/model_client.dart';
import '../agent_core/model_settings.dart';
import '../agent_core/tool_registry.dart';
import '../agent_core/tool_owner.dart';
import '../local_models/local_model_client.dart';
import '../personal/local_life.dart';
import '../protocol/request_id.dart';
import '../ui/reason_copy.dart';

/// The model a delegated task runs on: the conversation model unless it is the on-device one,
/// which only chats and never runs task work; then the support route, which never follows the
/// conversation onto the device. Null when no cloud model can run the task.
Future<ModelConfiguration?> taskModelRoute(ModelSettings settings) async {
  final conversation = await settings.read();
  if (conversation == null || !conversation.isLocal) return conversation;
  final support = await settings.readForPurpose(ModelPurpose.support);
  return support == null || support.isLocal ? null : support;
}

/// Told to every delegated task. Nobody watches the screen while it runs, so
/// anything that asks for an on-screen confirmation (such as `maps_open`) is
/// refused; navigation comes back as a link the conversation shows as a card.
const delegateTaskNote =
    'This task runs in the background and nobody sees the screen while it runs, so tools that need an on-screen confirmation are refused. Never call maps_open. '
    'For navigation or directions to a place, look the destination up (maps_search or maps_geocode; the mcp_amap_* tools only when no maps_* tool is offered) and put a navigation link in the final answer instead of opening an app. '
    'With Apple Maps write https://maps.apple.com/?daddr=<latitude>,<longitude>&q=<place name> using the coordinates the lookup returned; add &saddr=<latitude>,<longitude>&sname=<start name> only for a start the user named, never from location_now (Maps starts from the current position by itself). '
    'When only Amap is available write https://uri.amap.com/navigation?to=<longitude>,<latitude>,<place name>&mode=car&coordinate=gaode&callnative=1 with the coordinates Amap returned. '
    'URL-encode the names, give the link on its own line, and say in one sentence where it leads.';

/// Which configured model a dispatched task runs on, decided once before it is announced.
enum _TaskRoute { conversation, support, experience }

/// Experience failures that mean "no experience model here" rather than a passing fault.
const _experienceMissing = {
  'experience_enrollment_required',
  'experience_enrollment_inactive',
  'experience_invalid_installation',
};

/// The cloud model in [route]'s slot of [settings], read afresh (so OAuth refresh and the
/// account-change checks run); null when that slot holds no cloud model now.
Future<ModelConfiguration?> _readRoute(
  ModelSettings settings,
  _TaskRoute route,
) async {
  final config = switch (route) {
    _TaskRoute.conversation => await settings.read(),
    _TaskRoute.support => await settings.readForPurpose(ModelPurpose.support),
    _TaskRoute.experience => null,
  };
  return config == null || config.isLocal ? null : config;
}

/// What the task lane's host reads as "the selected model": [taskModelRoute] of [base], or, during
/// a dispatch, the slot the dispatch chose ([pinned]), so the task runs on the route its receipt
/// was written for and never on one picked later.
class _TaskModelSettings extends ModelSettings {
  _TaskModelSettings(this.base)
    : super(
        storage: base.storage,
        native: base.native,
        headless: base.headless,
      );
  final ModelSettings base;
  _TaskRoute? pinned;

  @override
  Future<ModelConfiguration?> read() async {
    final route = pinned;
    if (route == null) return taskModelRoute(base);
    // The experience model is the host's own fallback for "nothing selected".
    if (route == _TaskRoute.experience) return null;
    final config = await _readRoute(base, route);
    // The chosen slot changed since the dispatch (for example to the on-device model): fail
    // instead of falling back to another route or to the experience model.
    if (config == null) throw const AgentFailure('model_settings_required');
    return config;
  }
}

class VoiceDelegateUpdate {
  const VoiceDelegateUpdate(
    this.id,
    this.conversationId,
    this.text, {
    required this.terminal,
    this.taskId,
  });
  final String id, conversationId, text;
  final bool terminal;

  /// The task (worker conversation) this run belongs to; a later
  /// delegate_task can continue it by this id.
  final String? taskId;
}

/// One independent execution lane; its durable conversations live in Tasks.
/// The call owns listening. Ending it never cancels delegated work.
class VoiceDelegateBridge extends ChangeNotifier {
  VoiceDelegateBridge({required this.primary, required this.worker}) {
    worker.addListener(_progress);
  }
  final AgentCoreHost primary, worker;
  final _updates = StreamController<VoiceDelegateUpdate>.broadcast();
  Stream<VoiceDelegateUpdate> get updates => _updates.stream;
  String? id, conversationId;
  String? _taskConversationId, _updateConversationId;
  String? get taskConversationId => _taskConversationId;
  String _lastProgress = '';
  String _language = 'zh';
  DateTime _lastSent = DateTime.fromMillisecondsSinceEpoch(0);
  bool _disposed = false, _cancelRequested = false;
  bool get busy => id != null;
  String get draft => worker.draft;
  String? get activeTool => worker.activeTool;

  bool ownsConversation(String conversation) => worker.store.conversations.any(
    (row) => row['id'] == conversation && row['delegate_origin'] is String,
  );

  AgentCoreHost hostForConversation(String conversation) =>
      ownsConversation(conversation) ? worker : primary;

  /// The task lane for [primary]: it reads [taskModelRoute] instead of the conversation
  /// selection and its clients cannot run the on-device model.
  @visibleForTesting
  static AgentCoreHost workerFor(AgentCoreHost primary) => AgentCoreHost(
    store: primary.store,
    settings: _TaskModelSettings(primary.settings),
    tools: primary.tools,
    experienceModel: primary.experienceModel,
    profileAccessChanged: primary.profileAccessChanged,
    additionalContext: (config) async {
      final personal = await primary.additionalContext?.call(config) ?? '';
      return personal.isEmpty
          ? delegateTaskNote
          : '$personal\n\n$delegateTaskNote';
    },
    backgroundExecution: primary.backgroundExecution == null
        ? null
        : BackgroundExecution(),
    clientFactory: LocalModelClient.withoutLocal(primary.clientFactory),
    allowLocalMemory: false,
    // Recall only: a delegated request can never authorize a save.
    memoryReadOnly: true,
    owner: '${ToolOwner.voice}:delegate',
  );

  static Future<VoiceDelegateBridge> open(AgentCoreHost primary) async {
    final bridge = VoiceDelegateBridge(
      primary: primary,
      worker: workerFor(primary),
    );
    try {
      await bridge._importLegacy();
      await bridge.reconcile();
      return bridge;
    } catch (_) {
      bridge.dispose();
      rethrow;
    }
  }

  Future<void> _importLegacy() async {
    final Map data;
    try {
      final directory = await SpaceStorage.directory();
      final raw = await FileLifePersistence(
        File('${directory.path}/voice-delegate-contexts-v1.json'),
      ).read();
      if (raw == null) {
        return;
      }
      data = jsonDecode(raw) as Map;
      if (data['schema_version'] != 1 || data['conversations'] is! List) {
        throw const FormatException('unsupported_delegate_schema');
      }
    } catch (_) {
      debugPrint('[VoiceDelegate] Skipped unreadable legacy contexts.');
      return;
    }
    final linked = <String, ({String origin, Map intent})>{};
    for (final conversation in primary.store.conversations) {
      for (final message in conversation['messages'] as List) {
        final context = message['delegate_context'];
        if (context is String && message['delegate_id'] is String) {
          linked[context] = (
            origin: conversation['id'] as String,
            intent: message as Map,
          );
        }
      }
    }
    for (final source in data['conversations'] as List) {
      try {
        if (source is! Map) {
          throw const FormatException('invalid_delegate_context');
        }
        final link = linked[source['id']];
        if (link == null) {
          continue;
        }
        await primary.store.importDelegateTask(
          Map<String, dynamic>.from(source),
          origin: link.origin,
          task: link.intent['delegate_id'] as String,
          status: link.intent['delegate_status'] is String
              ? link.intent['delegate_status'] as String
              : 'returned',
          language: link.intent['delegate_language'] is String
              ? link.intent['delegate_language'] as String
              : 'zh',
        );
      } catch (_) {
        debugPrint('[VoiceDelegate] Skipped invalid legacy context.');
      }
    }
    // The old file remains intact, including unlinked recovery contexts.
  }

  /// Repair saved projections without ever replaying interrupted execution.
  Future<void> reconcile() async {
    if (busy || worker.busy) {
      throw StateError('delegate_busy');
    }
    for (final row in worker.store.conversations) {
      if (row['delegate_origin'] is! String ||
          row['delegate_status'] != 'dispatched') {
        continue;
      }
      final linked = primary.store.conversations.any(
        (origin) =>
            origin['id'] == row['delegate_origin'] &&
            (origin['messages'] as List).any(
              (message) =>
                  message['delegate_id'] == row['delegate_id'] &&
                  message['delegate_context'] == row['id'],
            ),
      );
      if (!linked) {
        await worker.store.delegateStatus(
          row['id'] as String,
          row['delegate_id'] as String,
          'process_interrupted_unknown',
        );
      }
    }
    for (final conversation in primary.store.conversations) {
      final messages = conversation['messages'] as List;
      for (final intent in messages.where(
        (m) => m['delegate_status'] == 'dispatched',
      )) {
        final task = intent['delegate_id'];
        if (task is! String) {
          continue;
        }
        final language = intent['delegate_language'] is String
            ? intent['delegate_language'] as String
            : 'zh';
        if (messages.any(
          (m) =>
              m['delegate_id'] == task && m['delegate_status'] != 'dispatched',
        )) {
          continue;
        }
        final context = worker.store.conversations
            .where((c) => c['id'] == intent['delegate_context'])
            .firstOrNull;
        final workerMessages = context?['messages'] as List? ?? <dynamic>[];
        final saved = workerMessages
            .where((m) => m['delegate_result'] == task)
            .toList();
        // A continuation must not recover an earlier run's final answer.
        final current = context?['delegate_id'] == task;
        final candidates = context?['delegate_id'] != null && !current
            ? <dynamic>[]
            : current &&
                  context?['delegate_start_index'] is int &&
                  (context!['delegate_start_index'] as int) >= 0
            ? workerMessages
                  .skip(context['delegate_start_index'] as int)
                  .toList()
            : workerMessages
                  .where(
                    (m) =>
                        (m['time'] as String).compareTo(
                          intent['time'] as String,
                        ) >=
                        0,
                  )
                  .toList();
        final last = candidates.lastOrNull;
        final result = saved.isNotEmpty
            ? saved.last
            : last != null &&
                  last['role'] == 'assistant' &&
                  last['tool_calls'] == null &&
                  last['interrupted'] != true &&
                  (last['content'] as String).isNotEmpty
            ? last
            : null;
        final savedStatus = result?['delegate_status'];
        final status = result == null
            ? 'process_interrupted_unknown'
            : savedStatus is String
            ? savedStatus
            : 'returned';
        final text =
            result?['content'] as String? ??
            (language == 'en'
                ? 'Task execution was interrupted. Its outcome is unknown; it will not be retried automatically.'
                : '任务执行已中断，操作结果未知；不会自动重试。');
        if (context != null && context['delegate_origin'] != null) {
          await worker.store.delegateStatus(
            context['id'] as String,
            task,
            status,
          );
        }
        await primary.store.append(conversation['id'] as String, {
          'role': 'assistant',
          'content': _summary(text, language),
          'delegate_id': task,
          'delegate_context': intent['delegate_context'],
          if (intent['delegate_language'] != null)
            'delegate_language': language,
          'delegate_status': status,
        }, external: true);
      }
    }
  }

  Future<void> clearConversationContext(String conversation) async {
    if (busy || worker.busy) {
      throw StateError('delegate_busy');
    }
    if (identical(primary.store, worker.store)) {
      return;
    }
    final contexts =
        (primary.store.conversation(conversation)['messages'] as List)
            .map((message) => message['delegate_context'])
            .whereType<String>()
            .toSet();
    for (final context in contexts) {
      if (worker.store.conversations.any((c) => c['id'] == context)) {
        await worker.store.clearConversation(context);
      }
    }
  }

  /// The latest tasks started from [origin], newest first, for the front
  /// brain to pick one to continue. Titles are the user's own words.
  List<Map<String, String>> recentTasks(String origin, {int limit = 5}) {
    final rows = worker.store.conversations
        .where((c) => c['delegate_origin'] == origin)
        .toList();
    return [
      for (final row in rows.reversed.take(limit))
        {
          'task_id': row['id'] as String,
          'title': _clip(row['title'] as String? ?? '', 40),
          'status': row['delegate_status'] as String? ?? 'unknown',
        },
    ];
  }

  static String _clip(String text, int max) {
    final runes = text.runes.toList();
    return runes.length <= max
        ? text
        : '${String.fromCharCodes(runes.take(max))}…';
  }

  Future<String> start({
    required String conversation,
    required String callId,
    required String request,
    String language = 'zh',
    String? taskId,
  }) async {
    if (taskId != null &&
        (!ownsConversation(taskId) ||
            worker.store.conversation(taskId)['delegate_origin'] !=
                (ownsConversation(conversation)
                    ? worker.store.conversation(conversation)['delegate_origin']
                    : conversation))) {
      // Only a task started from this conversation can be continued here.
      throw StateError('delegate_task_missing');
    }
    final context =
        taskId ?? (ownsConversation(conversation) ? conversation : null);
    final origin = context == null
        ? conversation
        : worker.store.conversation(context)['delegate_origin'] as String;
    return _dispatch(
      origin: origin,
      callId: callId,
      request: request,
      language: language,
      context: context,
      updateConversation: conversation,
    );
  }

  Future<void> continueTask(
    String conversation,
    String text, {
    ToolApproval? approve,
    String? language,
    bool userAuthored = true,
  }) async {
    if (!ownsConversation(conversation)) {
      throw StateError('delegate_task_missing');
    }
    final row = worker.store.conversation(conversation);
    await _dispatch(
      origin: row['delegate_origin'] as String,
      callId: requestId(),
      request: text,
      language: language ?? row['delegate_language'] as String? ?? 'zh',
      context: conversation,
      approve: approve,
      userAuthored: userAuthored,
      wait: true,
      updateConversation: conversation,
    );
  }

  Future<String> _dispatch({
    required String origin,
    required String callId,
    required String request,
    required String language,
    String? context,
    ToolApproval? approve,
    bool userAuthored = false,
    bool wait = false,
    required String updateConversation,
  }) async {
    if (_disposed || busy || worker.busy || primary.busy) {
      throw StateError('delegate_busy');
    }
    if (request.trim().isEmpty || request.length > 8000) {
      throw ArgumentError('invalid_delegate');
    }
    // Decided once, before anything is recorded or announced, and pinned for the run: with only
    // the on-device model selected (and no usable support or experience route) the task is
    // refused instead of dispatched. A settings failure other than "no model" keeps its code.
    final route = await _chooseRoute(userAuthored);
    if (_disposed || busy || worker.busy || primary.busy) {
      throw StateError('delegate_busy');
    }
    final history = primary.store.conversation(origin)['messages'] as List;
    if (history.any((m) => m['voice_delegate_call'] == callId)) {
      throw StateError('delegate_already_dispatched');
    }
    final taskLanguage = language == 'zh' ? 'zh' : 'en';
    final task = id = requestId();
    _cancelRequested = false;
    conversationId = origin;
    _updateConversationId = updateConversation;
    _language = taskLanguage;
    _lastProgress = '';
    _lastSent = DateTime.fromMillisecondsSinceEpoch(0);
    notifyListeners();
    try {
      final child = await worker.store.delegateTask(
        origin: origin,
        task: task,
        request: request,
        language: taskLanguage,
        context: context,
      );
      _taskConversationId = child;
      await primary.store.append(origin, {
        'role': 'assistant',
        'content': taskLanguage == 'zh'
            ? (context == null ? '已创建任务，正在处理。' : '任务已继续处理。')
            : (context == null
                  ? 'Created a task and started working.'
                  : 'Continued the task.'),
        'voice_delegate_call': callId,
        'delegate_id': task,
        'delegate_status': 'dispatched',
        'delegate_context': child,
        'request': request,
        'delegate_language': taskLanguage,
      }, external: true);
      notifyListeners();
      final execution = _run(
        task,
        origin,
        child,
        request,
        taskLanguage,
        route: route,
        approve: approve,
        userAuthored: userAuthored,
        updateConversation: updateConversation,
      );
      if (wait) {
        await execution;
      } else {
        unawaited(execution);
      }
      return task;
    } catch (_) {
      final child = _taskConversationId;
      if (child != null) {
        try {
          await worker.store.delegateStatus(child, task, 'failed');
        } catch (_) {
          // Startup reconciliation accounts for a failed dispatch receipt.
        }
      }
      id = null;
      conversationId = null;
      _taskConversationId = null;
      _updateConversationId = null;
      if (!_disposed) notifyListeners();
      rethrow;
    }
  }

  /// The route a dispatch runs on, matching what the worker's host will be able to use: the
  /// conversation model unless it is on-device, else the support route, else (for the user's own
  /// words) the experience model, which is asked for once here so an unenrolled Space is refused
  /// now rather than after the receipt. Throws `StateError('model_settings_required')` when none
  /// is usable and the [AgentFailure] itself for any other settings failure.
  Future<_TaskRoute> _chooseRoute(bool userAuthored) async {
    final settings = worker.settings;
    final base = settings is _TaskModelSettings ? settings.base : settings;
    // As [taskModelRoute]: the support route stands in only for on-device chat.
    final conversation = await base.read();
    if (conversation != null) {
      if (!conversation.isLocal) return _TaskRoute.conversation;
      if (await _readRoute(base, _TaskRoute.support) != null) {
        return _TaskRoute.support;
      }
    }
    final experience = worker.experienceModel;
    if (userAuthored && experience != null) {
      try {
        await experience();
        return _TaskRoute.experience;
      } on AgentFailure catch (error) {
        if (!_experienceMissing.contains(error.code)) rethrow;
      }
    }
    throw StateError('model_settings_required');
  }

  String _summary(String text, String language) {
    final characters = text.runes;
    if (characters.length <= 600) {
      return text;
    }
    return '${String.fromCharCodes(characters.take(600)).trimRight()}\n… ${language == 'zh' ? '完整结果见任务。' : 'See the task for the full result.'}';
  }

  Future<void> _run(
    String task,
    String conversation,
    String context,
    String request,
    String language, {
    required _TaskRoute route,
    ToolApproval? approve,
    required bool userAuthored,
    required String updateConversation,
  }) async {
    String t(String zh, String en) => language == 'zh' ? zh : en;
    final settings = worker.settings;
    if (settings is _TaskModelSettings) settings.pinned = route;
    var result = t(
      '任务结果保存失败，请核对现有操作；不会自动重试。',
      'The task result could not be saved. Check the existing action; it will not be retried automatically.',
    );
    try {
      final before =
          (worker.store.conversation(context)['messages'] as List).length;
      final cancelledBeforeStart = _cancelRequested;
      if (!cancelledBeforeStart) {
        await worker.send(
          context,
          request,
          userAuthored: userAuthored,
          language: language,
          approve:
              approve ??
              // Nobody sees a dialog here. With automatic execution only a
              // write that must always be confirmed (GitHub, Notion) asks,
              // so whatever asks is refused rather than run unasked.
              (ApprovalOffer _) async => false,
        );
      }
      final messages = worker.store.conversation(context)['messages'] as List;
      final finals = messages
          .skip(before)
          .where(
            (m) =>
                m['role'] == 'assistant' &&
                m['tool_calls'] == null &&
                // A draft cut off by a stop or failure is not a result: it
                // often still reads "I'm working on it".
                m['interrupted'] != true &&
                (m['content'] as String).isNotEmpty,
          );
      result = finals.isNotEmpty ? finals.last['content'] as String : '';
      if (cancelledBeforeStart) {
        result = t('任务已停止，未开始执行。', 'Task stopped before execution started.');
      } else if (worker.error == 'cancelled') {
        // A step that was already dispatched may have taken effect.
        final uncertain = messages.skip(before).any((m) {
          if (m['role'] != 'tool') return false;
          try {
            return (jsonDecode(m['content'] as String) as Map)['status'] ==
                'outcome_unknown';
          } catch (_) {
            return false;
          }
        });
        result = uncertain
            ? t(
                '任务已停止，没有完成。停止时最后一步可能已经生效，请到对应 App 里核对；不会自动重试。',
                'The task was stopped and did not finish. The last step may already have taken effect; check the app. It will not be retried.',
              )
            : t(
                '任务已停止，没有完成。已经做过的修改会保留，未做完的部分没有继续。',
                'The task was stopped and did not finish. Changes already made are kept; the rest was not done.',
              );
      } else if (worker.error != null && worker.error != 'empty_response') {
        // An empty final reply has no reason to give: the fallback below
        // says there is no confirmed result.
        final detail = worker.errorDetail;
        final reason = reasonCopy(
          detail != null && hasReasonCopy(detail) ? detail : worker.error,
          language: language,
        );
        result =
            '$result\n${t('任务状态', 'Task status')}: ${t('未完成', 'not completed')} — $reason';
      }
      if (result.trim().isEmpty) {
        result = t(
          '任务已停止；没有可确认的完成结果。',
          'The task stopped without a confirmed completion result.',
        );
      }
      final status = cancelledBeforeStart
          ? 'cancelled'
          : worker.error ?? 'returned';
      await worker.store.finishDelegateTask(
        context,
        task,
        result: result,
        status: status,
        language: language,
        origin: conversation,
        finalTime: finals.isEmpty ? null : finals.last['time'] as String,
      );
      result = _summary(result, language);
      await primary.store.append(conversation, {
        'role': 'assistant',
        'content': result,
        'delegate_context': context,
        'delegate_id': task,
        'delegate_language': language,
        'delegate_status': status,
        // Which slot ran it, so a failure can be traced to its provider.
        'delegate_route': route.name,
      }, external: true);
    } catch (_) {
      result = t(
        '任务结果保存失败，请核对现有操作；不会自动重试。',
        'The task result could not be saved. Check the existing action; it will not be retried automatically.',
      );
    } finally {
      if (settings is _TaskModelSettings) settings.pinned = null;
      id = null;
      conversationId = null;
      _taskConversationId = null;
      _updateConversationId = null;
      if (!_disposed) {
        _updates.add(
          VoiceDelegateUpdate(
            task,
            updateConversation,
            result,
            terminal: true,
            taskId: context,
          ),
        );
        notifyListeners();
      }
    }
  }

  void _progress() {
    if (_disposed || id == null || conversationId == null) {
      return;
    }
    notifyListeners();
    final text = worker.activeTool != null
        ? (_language == 'zh'
              ? '正在调用 ${worker.activeTool}'
              : 'Using ${worker.activeTool}')
        : worker.draft;
    if (text.isEmpty ||
        text == _lastProgress ||
        DateTime.now().difference(_lastSent) < const Duration(seconds: 3)) {
      return;
    }
    _lastProgress = text;
    _lastSent = DateTime.now();
    _updates.add(
      VoiceDelegateUpdate(
        id!,
        _updateConversationId ?? conversationId!,
        text,
        terminal: false,
      ),
    );
  }

  void cancel(String taskId) {
    if (id == taskId) {
      _cancelRequested = true;
      worker.cancel();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    worker.removeListener(_progress);
    worker.dispose();
    unawaited(_updates.close());
    super.dispose();
  }
}
