import 'dart:async';
import 'dart:convert';
import 'package:flutter/widgets.dart';
import 'package:flutter/services.dart';
import '../../personal/local_life.dart';
import '../../agent_core/background_execution.dart';
import '../../sync/background_owner.dart';
import 'api.dart';
import 'ingest.dart';

/// App-owned collection; routes only observe it. Every page commits its cursor.
class FeishuCollection extends ChangeNotifier with WidgetsBindingObserver {
  FeishuCollection(
    this.ingest, {
    BackgroundExecution? execution,
    this.intent,
    bool Function()? pullsHere,
    bool Function()? enabled,
  }) : execution = execution ?? BackgroundExecution(),
       _pullsHere = pullsHere ?? _ownerAllows,
       _enabled = enabled ?? _always;
  static bool _always() => true;

  /// Board feishu-scope-1213: the Space's Feishu switch; off, nothing is read.
  final bool Function() _enabled;
  bool get enabled => _enabled();
  final FeishuIngest ingest;
  final BackgroundExecution execution;
  final LifePersistence? intent;
  final bool Function() _pullsHere;

  /// space-source-sync §2.2: this phone pulls Feishu unless the owner of
  /// background work is a computer that pulls it with the Space's token
  /// family (its `device.<id>` says `feishu: true`).
  static bool _ownerAllows() =>
      BackgroundGate.allows(BackgroundWork.all) ||
      !BackgroundGate.feishuElsewhere();

  /// Whether this phone pulls Feishu now.
  bool pullsHere() => _pullsHere();

  /// A scan stopped, or not begun, because another device pulls: its queue
  /// and every chat's cursor stay, and it goes on from there once this phone
  /// pulls again ([ownerChanged]).
  bool waitingForOwner = false;
  Future<void> _intentTail = Future.value();
  Future<void> _saveIntent(Object? value) {
    final result = _intentTail.then(
      (_) async => intent?.write(jsonEncode(value)),
    );
    _intentTail = result.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    return result;
  }

  Future<void> _saveScan() => _saveIntent({
    'identity': _identity,
    'generation': _generation,
    'authorization_epoch': _authorizationEpoch,
    'chat': _single,
    'all': _allAccessible,
    'selected': _selected,
    'pending': _pending == null ? null : List<String>.from(_pending!),
    'head_pending': _headPending == null
        ? null
        : List<String>.from(_headPending!),
    'head_checked_at': _headCheckedAt?.toUtc().toIso8601String(),
    'pages': pages,
    'completed': completed,
    'total': total,
    'failures': failures,
  });

  bool? _allAccessible;
  List<String> _selected = [];
  bool get _sameAuthorization =>
      ingest.auth.authorized &&
      ingest.auth.identityKey == _identity &&
      ingest.auth.generation == _generation &&
      ingest.auth.authorizationEpoch == _authorizationEpoch &&
      ingest.sources.allAccessible == _allAccessible &&
      (_allAccessible == true ||
          ingest.sources.sources.join('|') == _selected.join('|'));

  Future<void> restore() async {
    final raw = await intent?.read();
    if (raw == null || raw == 'null') return;
    final value = jsonDecode(raw) as Map;
    _identity = value['identity'] as String?;
    _generation = value['generation'] as int?;
    _authorizationEpoch =
        value['authorization_epoch'] as int? ?? ingest.auth.authorizationEpoch;
    _single = value['chat'] as String?;
    _allAccessible = value['all'] as bool?;
    _selected = (value['selected'] as List).cast<String>();
    if (!_sameAuthorization) {
      await _saveIntent(null);
      return;
    }
    if (value['pending'] is List) {
      _pending = (value['pending'] as List).cast<String>();
      pages = value['pages'] as int? ?? 0;
      completed = value['completed'] as int? ?? 0;
      total = value['total'] as int? ?? 0;
      failures = value['failures'] as int? ?? 0;
    }
    _headPending = (value['head_pending'] as List?)?.cast<String>();
    _headCheckedAt = DateTime.tryParse(
      value['head_checked_at'] as String? ?? '',
    );
    pausedBySystem = true;
    if (!_observing) {
      WidgetsBinding.instance.addObserver(this);
      _observing = true;
    }
    if (WidgetsBinding.instance.lifecycleState == null ||
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed) {
      unawaited(start(chat: _single));
    }
  }

  final List<Map<String, dynamic>> chats = [];
  bool running = false, pausedBySystem = false;
  bool _stop = false, _disposed = false, _observing = false;
  bool _resumeQueued = false;
  List<String>? _pending;
  List<String>? _headPending;
  DateTime? _headCheckedAt;
  Future<void>? _flight;
  Object? error;
  int pages = 0, completed = 0, total = 0, failures = 0;
  bool discovering = false;
  String? _single;
  String? _identity;
  int? _generation;
  int? _authorizationEpoch;

  String get status => discovering
      ? '正在查找可访问的对话…'
      : total == 0
      ? '准备好后，读取可访问的历史消息。'
      : '本次完成 $completed / $total 个对话 · 已保存 $pages 页'
            '${failures > 0 ? ' · $failures 个读取失败' : ''}'
            '${pausedBySystem ? ' · 等待回到前台继续' : ''}';

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  Future<void> start({String? chat}) {
    if (_disposed || !_enabled()) return Future.value();
    if (_flight != null) return _flight!;
    if (!pullsHere()) {
      // Nothing is reset: the cursors and a saved queue wait for this phone.
      _waitingChat = chat;
      waitingForOwner = true;
      pausedBySystem = false;
      _notify();
      return Future.value();
    }
    if (!_sameAuthorization || _single != chat) {
      _pending = null;
      _headPending = null;
      _headCheckedAt = null;
    }
    if (!_observing) {
      WidgetsBinding.instance.addObserver(this);
      _observing = true;
    }
    _single = chat;
    _identity = ingest.auth.identityKey;
    _generation = ingest.auth.generation;
    _authorizationEpoch = ingest.auth.authorizationEpoch;
    _allAccessible = ingest.sources.allAccessible;
    _selected = ingest.sources.sources;
    return _flight = _run(chat).whenComplete(() {
      _flight = null;
      if (_resumeQueued &&
          _sameAuthorization &&
          pausedBySystem &&
          !_disposed &&
          WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed) {
        unawaited(start(chat: _single));
      }
    });
  }

  /// The background owner may have changed: a scan waiting for this phone
  /// goes on where it stopped.
  void ownerChanged() {
    if (!waitingForOwner ||
        _disposed ||
        _flight != null ||
        !pullsHere() ||
        (WidgetsBinding.instance.lifecycleState != null &&
            WidgetsBinding.instance.lifecycleState !=
                AppLifecycleState.resumed)) {
      return;
    }
    unawaited(start(chat: _waitingChat));
  }

  String? _waitingChat;

  void pause() {
    _stop = true;
    waitingForOwner = false;
    pausedBySystem = false;
    unawaited(_saveIntent(null).catchError((Object _) {}));
    _notify();
  }

  bool get _valid {
    if (_disposed || _stop || !_sameAuthorization || !_enabled()) return false;
    if (pullsHere()) return true;
    // The computer took Feishu over: stop between pages, keeping the queue.
    waitingForOwner = true;
    _waitingChat = _single;
    return false;
  }

  Future<void> _readHeads(String? chat, {bool resume = false}) async {
    final due =
        _headCheckedAt == null ||
        ingest.now().difference(_headCheckedAt!) >= const Duration(seconds: 61);
    if (!due && (!resume || _headPending == null)) return;
    if (due) {
      _headPending ??= [];
      for (final id in chat == null ? ingest.sources.sources : [chat]) {
        final saved = ingest.sources.checkpoint(id);
        if (saved['paused'] != true &&
            (saved['read_through'] != null || saved['window_end'] != null) &&
            !_headPending!.contains(id)) {
          _headPending!.add(id);
        }
      }
      await _saveScan();
    }
    final readPages = <String, int>{};
    while (_headPending?.isNotEmpty == true && _valid) {
      final index = _headPending!.indexWhere((id) => (readPages[id] ?? 0) < 2);
      if (index < 0) break;
      final id = _headPending![index];
      try {
        final more = await ingest.page(id, head: true);
        _headPending!.removeAt(index);
        readPages[id] = (readPages[id] ?? 0) + 1;
        pages++;
        if (more) _headPending!.add(id);
        await execution.progress(pages, 'feishu');
      } on FeishuFailure catch (e) {
        if (e.code != 'resource_unavailable') rethrow;
        _headPending!.removeAt(index);
        failures++;
      }
      if (!_stop || pausedBySystem || _disposed) await _saveScan();
      _notify();
    }
    if (_headPending?.isEmpty == true) _headPending = null;
    _headCheckedAt = ingest.now();
    if (!_stop || pausedBySystem || _disposed) await _saveScan();
  }

  Future<void> _run(String? chat) async {
    _resumeQueued = false;
    waitingForOwner = false;
    running = true;
    _stop = false;
    pausedBySystem = false;
    error = null;
    if (_pending == null) {
      pages = 0;
      completed = 0;
      failures = 0;
      _headPending = null;
      _headCheckedAt = null;
    }
    _notify();
    try {
      await _saveScan();
      await execution.begin(() {
        if (!_disposed && running && !_stop) {
          pausedBySystem = true;
          _stop = true;
          _notify();
        }
      });
      if (!_valid) return;
      await ingest.sources.prune();
      if (!_valid) return;
      if (_pending == null && chat == null && ingest.sources.allAccessible) {
        discovering = true;
        _notify();
        final found = await ingest.discoverAll(stopped: () => !_valid);
        if (!_valid) return;
        await ingest.sources.rememberChatNames(found.chats);
        await ingest.selectAccessible(found);
        chats
          ..clear()
          ..addAll(found.chats);
      }
      discovering = false;
      final pending =
          _pending ??
          (chat == null
              ? ingest.sources.sources
                    .where(
                      (id) => ingest.sources.checkpoint(id)['paused'] != true,
                    )
                    .toList()
              : [chat]);
      if (_pending == null) {
        // Legacy intents lack a queue: reach unfinished history before polling
        // chats whose previous windows already completed.
        int priority(String id) {
          final saved = ingest.sources.checkpoint(id);
          return saved['page_token'] != null
              ? 0
              : saved['read_through'] == null
              ? 1
              : 2;
        }

        pending.sort((a, b) => priority(a).compareTo(priority(b)));
        total = pending.length;
      }
      _pending = pending;
      await _saveScan();
      await _readHeads(chat, resume: true);
      // Bound live pages, then let history progress; long foreground scans
      // revisit completed chats too instead of waiting for all history to end.
      while ((pending.isNotEmpty || _headPending?.isNotEmpty == true) &&
          _valid) {
        await _readHeads(chat, resume: pending.isEmpty);
        if (!_valid) break;
        if (pending.isEmpty) continue;
        final id = pending.first;
        try {
          final more = await ingest.page(id);
          pending.removeAt(0);
          pages++;
          if (more) {
            pending.add(id);
          } else {
            completed++;
          }
          await execution.progress(pages, 'feishu');
        } on FeishuFailure catch (e) {
          if (e.code != 'resource_unavailable') rethrow;
          pending.removeAt(0);
          failures++;
        }
        // SourceStore committed this page before the scan advances its queue.
        // A crash between writes can replay one cursor, never skip a page.
        if (!_stop || pausedBySystem || _disposed) await _saveScan();
        _notify();
      }
    } catch (e) {
      if (!_stop) error = e;
      if (!_stop &&
          !_disposed &&
          _sameAuthorization &&
          WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed &&
          (e is PlatformException ||
              e is FeishuFailure &&
                  [
                    'network_timeout',
                    'network_unreachable',
                    'http_transport_failed',
                    'network_or_response_error',
                  ].contains(e.code))) {
        pausedBySystem = true;
      }
    } finally {
      discovering = false;
      if (_pending?.isEmpty == true && _headPending == null && error == null) {
        _pending = null;
        pausedBySystem = false;
      }
      await execution.end(
        success:
            error == null &&
            _headPending == null &&
            completed == total &&
            failures == 0,
      );
      running = false;
      if (!pausedBySystem &&
          !waitingForOwner &&
          !_disposed &&
          (error == null || !_sameAuthorization)) {
        await _saveIntent(null).catchError((Object _) {});
      }
      _notify();
    }
  }

  final _windowPulls = <String, Future<Map<String, dynamic>>>{};

  /// An on-demand pull for a read (12-12): only [since]..[before], only the
  /// chosen chats (every accessible one when the user allows all, found the
  /// way [start] finds them), and no cooldown. Asked again for the same
  /// window while it runs, it shares the one pull. Never throws: returns
  /// `{provider: feishu, status: fresh|partial|unavailable, code?,
  /// chats_left_out?}`. Background collection and its cursors stay as they
  /// were.
  Future<Map<String, dynamic>> pullWindow(DateTime since, DateTime before) {
    // The same window of the same chats: a chat chosen meanwhile is a new pull.
    final sources = ingest.sources;
    final key = [
      since.toUtc().toIso8601String(),
      before.toUtc().toIso8601String(),
      sources.allAccessible,
      ...sources.sources,
    ].join('|');
    return _windowPulls[key] ??= _pullWindow(since.toUtc(), before.toUtc())
        .whenComplete(() {
          // Not `=> remove(key)`: that returns this future, which would wait on
          // itself.
          _windowPulls.remove(key);
        });
  }

  static Map<String, dynamic> _fetch(
    String status, [
    String? code,
    int leftOut = 0,
  ]) => {
    'provider': 'feishu',
    'status': status,
    'code': ?code,
    if (leftOut > 0) 'chats_left_out': leftOut,
  };

  /// The Open API's refusals a read reports by name.
  static String? _windowCode(FeishuFailure e) =>
      e.code == 'rate_limited' || e.apiCode == 99991400
      ? 'rate_limited'
      : e.apiCode == 99991672 || e.apiCode == 99991679
      ? 'missing_scopes'
      : null;

  Future<Map<String, dynamic>> _pullWindow(
    DateTime since,
    DateTime before,
  ) async {
    if (!ingest.auth.authorized) return _fetch('unavailable', 'login_required');
    if (!_enabled()) return _fetch('unavailable', 'sync_off');
    try {
      final sources = ingest.sources;
      // Every accessible chat: found again each time, as [start] does, so a
      // chat joined since the last scan is read too.
      if (sources.allAccessible) {
        final found = await ingest.discoverAll(stopped: () => !pullsHere());
        await sources.rememberChatNames(found.chats);
        await ingest.selectAccessible(found);
        chats
          ..clear()
          ..addAll(found.chats);
        _notify();
      }
      final chosen = sources.sources;
      if (chosen.isEmpty) return _fetch('unavailable', 'no_chats_chosen');
      // Messages are kept 30 days; nothing before a chat's chosen start.
      final kept = ingest.now().toUtc().subtract(const Duration(days: 30));
      // What this read asks of each chat: paused ones and windows before a
      // chat's start ask nothing, and are not counted as left out.
      final reads = <(String, DateTime, int)>[];
      for (final chat in chosen) {
        final saved = sources.checkpoint(chat);
        if (saved['paused'] == true) continue;
        var from = since;
        for (final floor in [
          DateTime.tryParse(saved['history_from'] ?? saved['from'] ?? ''),
          kept,
        ]) {
          if (floor != null && floor.isAfter(from)) from = floor;
        }
        // The scope the start was clipped by goes with every page: a range
        // changed meanwhile rejects them rather than mixing the two.
        if (from.isBefore(before)) {
          reads.add((chat, from, saved['scope_revision'] as int));
        }
      }
      var leftOut = 0;
      // Chats from [index] on that are still chosen and not paused.
      int unread(int index) => reads
          .skip(index)
          .where(
            (read) =>
                sources.sources.contains(read.$1) &&
                sources.checkpoint(read.$1)['paused'] != true,
          )
          .length;
      for (final (index, (chat, from, scope)) in reads.indexed) {
        // Removed or paused since: not asked for any more.
        if (!sources.sources.contains(chat) ||
            sources.checkpoint(chat)['paused'] == true) {
          continue;
        }
        String? token;
        final seen = <String>{};
        try {
          do {
            // Switched off meanwhile: nothing more is read.
            if (!_enabled()) {
              return _fetch('partial', 'sync_off', leftOut + unread(index));
            }
            // A computer took Feishu over: it reads from here on.
            if (!pullsHere()) {
              return _fetch(
                'partial',
                'feishu_elsewhere',
                leftOut + unread(index),
              );
            }
            token = await ingest.windowPage(
              chat,
              from,
              before,
              scope: scope,
              pageToken: token,
            );
            if (token != null && !seen.add(token)) {
              throw const FeishuFailure('invalid_page');
            }
          } while (token != null);
        } on FeishuFailure catch (e) {
          final code = _windowCode(e);
          if (code == 'missing_scopes') return _fetch('unavailable', code);
          // Rate limited: the rest would be refused too.
          if (code == 'rate_limited') {
            return _fetch('partial', code, leftOut + unread(index));
          }
          if (e.code != 'resource_unavailable' && e.code != 'invalid_page') {
            rethrow;
          }
          leftOut++;
        } on StateError catch (e) {
          if (e.message != 'stale_source') rethrow;
          // Unselected or paused while this pull ran: not asked for any more.
          // Still chosen with another range: this read missed it.
          final now = sources.sources.contains(chat)
              ? sources.checkpoint(chat)
              : null;
          if (now != null && now['paused'] != true) leftOut++;
        }
      }
      return leftOut > 0
          ? _fetch('partial', 'chats_unreadable', leftOut)
          : _fetch('fresh');
    } on FeishuFailure catch (e) {
      // Discovery stopped: a computer took Feishu over.
      if (e.code == 'collection_stopped' && !pullsHere()) {
        return _fetch('partial', 'feishu_elsewhere');
      }
      final code = _windowCode(e);
      return code == 'rate_limited'
          ? _fetch('partial', code)
          : _fetch('unavailable', code ?? e.code);
    } catch (_) {
      return _fetch('unavailable', 'failed');
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) ownerChanged();
    if (state == AppLifecycleState.resumed &&
        pausedBySystem &&
        !_disposed &&
        _sameAuthorization) {
      if (_flight == null) {
        unawaited(start(chat: _single));
      } else {
        _resumeQueued = true;
      }
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _stop = true;
    if (_observing) WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }
}
