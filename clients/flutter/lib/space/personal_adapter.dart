import 'dart:async';
import 'dart:convert';
import '../personal/personal_store.dart';
import 'client_state.dart';
import 'schedule_contract.dart';
import 'space_language.dart';
import 'space_storage.dart';

/// Shared personal pages, backed only by the encrypted Host outbox and cache.
class RemotePersonalAdapter {
  RemotePersonalAdapter(
    this.state, {
    required this.onSync,
    this.receiptTimeout = const Duration(seconds: 20),
  }) {
    store = PersonalStore(
      send: (frame) {
        unawaited(_command(frame));
        return true;
      },
    );
    store.setConnected(true);
    state.addListener(_project);
    _project();
  }
  final SpaceClientState state;
  final Future<void> Function() onSync;

  /// How long a schedule change waits for the Host's receipt. Shorter than the
  /// store's own command timeout, so the caller gets this adapter's verdict.
  final Duration receiptTimeout;

  /// A sealed intent must fit one relay message (512 KiB after encoding).
  static const maxScheduleIntentBytes = 256 * 1024;
  late final PersonalStore store;
  int _revision = 0;
  bool _disposed = false;

  void _project() {
    if (_disposed) return;
    final snapshot = state.snapshot;
    final life = {
      for (final key in ['goals', 'todos', 'ideas', 'profile'])
        key: snapshot[key] ?? (key == 'profile' ? <String, dynamic>{} : []),
    };
    // Pending goal IDs remain selectable; dependent edits retain the Host remap.
    life['goals'] = [
      ...state.cards('goals'),
      for (final item in state.pending)
        if (item['kind'] == 'life.mutate' &&
            item['status'] == 'pending' &&
            (item['input'] as Map)['op'] == 'create' &&
            (item['input'] as Map)['kind'] == 'goal' &&
            item['temp_id'] != null)
          {
            ...(item['input'] as Map),
            'id': item['temp_id'],
            'version': 1,
            'status': 'active',
          },
    ];
    // Only the owner is sent rules, and only a Host that can run them
    // advertises the capability; a malformed projection hides the pages.
    Map<String, dynamic>? schedules;
    if (snapshot['owner'] == true && snapshot['schedules'] != null) {
      try {
        schedules = parseSpaceSchedules(snapshot['schedules']);
      } on FormatException {
        schedules = null;
      }
    }
    final capabilities = snapshot['capabilities'];
    store.receive({
      'type': 'personal.state',
      'revision': ++_revision,
      'life': life,
      'profile_preparation': {'draft': snapshot['profile_presentation'] ?? {}},
      'tasks': snapshot['tasks'] ?? [],
      'feed': snapshot['feed'] ?? [],
      'schedules': schedules ?? {},
      'capabilities': {
        'schedules':
            schedules != null &&
            capabilities is Map &&
            capabilities['schedules'] == true,
      },
      if (schedules != null) 'settings': {'timezone': schedules['timezone']},
    });
  }

  /// Sends one schedule change as a Host intent and waits for its receipt, so
  /// the caller gets the Host's result (the new rule's id) or its refusal.
  /// [requestId] is the op id: a retry of the same request joins the same op
  /// and the Host never runs it twice.
  Future<Object?> _schedule(
    String requestId,
    String method,
    Map<String, dynamic> params,
  ) async {
    final op = method.substring('schedules.'.length);
    if (!const [
      'create',
      'update',
      'pause',
      'resume',
      'delete',
      'run_now',
      'adopt_result',
    ].contains(op)) {
      throw const PersonalCommandError('computer_only');
    }
    final kind = op == 'adopt_result'
        ? 'schedule.adopt_result'
        : 'schedule.mutate';
    final input = op == 'adopt_result' ? params : {'op': op, ...params};
    if (state.snapshot['owner'] != true) {
      throw const PersonalCommandError('owner_required');
    }
    if (!scheduleIntentValid(kind, input)) {
      throw const PersonalCommandError('invalid_params');
    }
    if (utf8.encode(jsonEncode(input)).length > maxScheduleIntentBytes) {
      throw const PersonalCommandError('schedule_too_large');
    }
    return _awaited(
      requestId,
      kind,
      input,
      code: 'schedule',
      // "Run now" is about now: a Host that returns much later must not run it.
      expiresAt: op == 'run_now'
          ? DateTime.now().millisecondsSinceEpoch + 15 * 60 * 1000
          : null,
    );
  }

  /// Sends one intent and waits for the Host's receipt, so the caller gets the
  /// Host's result or its refusal. [requestId] is the op id: a retry of the
  /// same request joins the same op and the Host never runs it twice. Error
  /// codes are prefixed with [code] (`<code>_not_sent`, `<code>_unconfirmed`).
  Future<Object?> _awaited(
    String requestId,
    String kind,
    Map<String, dynamic> input, {
    required String code,
    int? baseVersion,
    int? expiresAt,
  }) async {
    Object? answer(Map<String, dynamic> receipt) {
      if (receipt['status'] != 'accepted') {
        throw PersonalCommandError(
          receipt['error'] as String? ?? '${code}_rejected',
        );
      }
      return receipt['result'] ?? <String, dynamic>{};
    }

    // A request the Host already answered is never queued again.
    final known = state.awaitedReceipts[requestId];
    if (known != null) return answer(known);
    if (state.completedOperations.contains(requestId)) {
      throw const PersonalCommandError('op_expired');
    }
    if (!state.pending.any((item) => item['op_id'] == requestId) &&
        const [
          SpaceLinkStatus.disconnected,
          SpaceLinkStatus.blocked,
        ].contains(state.linkStatus())) {
      throw PersonalCommandError('${code}_not_sent');
    }
    await state.enqueue(
      kind,
      input,
      operationId: requestId,
      baseVersion: baseVersion,
      expiresAt: expiresAt,
    );
    unawaited(onSync().catchError((Object _) {}));
    final settled = Completer<Map<String, dynamic>?>();
    void check() {
      final receipt = state.awaitedReceipts[requestId];
      if (receipt != null && !settled.isCompleted) settled.complete(receipt);
    }

    state.addListener(check);
    check();
    final Map<String, dynamic>? receipt;
    try {
      receipt = await settled.future.timeout(
        receiptTimeout,
        onTimeout: () => null,
      );
    } finally {
      state.removeListener(check);
    }
    if (receipt == null) {
      // Never sealed means never sent: drop it so nothing runs later behind
      // the user's back. A sealed intent may already be at the Host, so it
      // stays queued and a retry of this request joins it.
      if (await state.discardUnsent(requestId)) {
        throw PersonalCommandError('${code}_not_sent');
      }
      final late = state.awaitedReceipts[requestId];
      if (late != null) return answer(late);
      throw PersonalCommandError('${code}_unconfirmed');
    }
    return answer(receipt);
  }

  /// Profile edits from this phone, open to every paired device. A Host that
  /// does not advertise them never gets the intent; the page hides the
  /// buttons there anyway.
  Future<Object?> _profile(
    String requestId,
    String method,
    Map<String, dynamic> params,
  ) {
    final capability = method == 'memory.forget'
        ? 'memory.forget.v1'
        : 'profile.edit.v1';
    if (!state.hostCapability(capability)) {
      throw const PersonalCommandError('computer_only');
    }
    if (method == 'profile.about') {
      return _awaited(
        requestId,
        method,
        {'about': params['about'] as String},
        code: 'profile',
        baseVersion: params['expected_version'] as int,
      );
    }
    return _awaited(requestId, method, params, code: 'profile');
  }

  Future<void> _command(Map<String, dynamic> frame) async {
    Object? data;
    try {
      final method = frame['method'];
      final params = Map<String, dynamic>.from(frame['params'] as Map? ?? {});
      if (method == 'state') {
        _project();
        unawaited(onSync().catchError((Object _) {}));
      } else if (method == 'life.mutate') {
        final version = params.remove('expected_version') as int?;
        if (params['op'] != 'create' && version == null) {
          throw StateError(spaceText('请刷新内容后重试', 'Refresh and try again'));
        }
        final dependencies = [
          for (final item in state.pending)
            if (item['temp_id'] != null &&
                [
                  params['id'],
                  params['goal_id'],
                  params['idea_id'],
                ].contains(item['temp_id']))
              item['op_id'] as String,
        ];
        await state.enqueue(
          'life.mutate',
          params,
          baseVersion: version,
          tempId: params['op'] == 'create' ? 'temp_${newSpaceId()}' : null,
          dependsOn: dependencies,
        );
        unawaited(onSync().catchError((Object _) {}));
      } else if (method is String && method.startsWith('schedules.')) {
        data = await _schedule(frame['request_id'] as String, method, params);
      } else if (method == 'profile.suppress' ||
          method == 'profile.about' ||
          method == 'memory.forget') {
        data = await _profile(frame['request_id'] as String, method, params);
      } else {
        throw StateError(spaceText('请在电脑上完成这项操作', 'Do this on your computer'));
      }
      if (!_disposed) {
        store.receive({
          'type': 'personal.result',
          'request_id': frame['request_id'],
          'ok': true,
          'data': ?data,
        });
      }
    } catch (error) {
      if (!_disposed) {
        store.receive({
          'type': 'personal.result',
          'request_id': frame['request_id'],
          'ok': false,
          // A code the Host or this adapter named stays a code, so each page
          // can say what happened; anything else is a failed save.
          'error': error is PersonalCommandError
              ? error.code
              : error is StateError
              ? error.message
              : spaceText(
                  '未能保存，请刷新后重试。',
                  'Could not save. Refresh and try again.',
                ),
        });
      }
    }
  }

  void dispose() {
    _disposed = true;
    state.removeListener(_project);
    store.dispose();
  }
}
