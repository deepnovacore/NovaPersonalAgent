import 'dart:async';
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter/widgets.dart';
import 'browser_policy.dart';
import 'browser_port.dart';
import 'browser_view_state.dart';
import 'page_snapshot.dart';
import 'snapshot_item.dart';

/// Runs the model's browser tools against one [BrowserPort]: observes through
/// the page script, applies [BrowserPolicy] before every action, and parks on
/// the user for confirmations and handovers. The contract is
/// docs/browser-tools.md, section 4.
class BrowserSession {
  BrowserSession({
    required this.port,
    BrowserPolicy? policy,
    Future<String> Function()? loadScript,
    bool Function()? foreground,
    this.confirmTimeout = const Duration(minutes: 2),
    this.handoverTimeout = const Duration(minutes: 10),
    this.restAfter = const Duration(seconds: 60),
    this.settle = const Duration(milliseconds: 350),
  }) : policy = policy ?? const BrowserPolicy(),
       _loadScript =
           loadScript ??
           (() => rootBundle.loadString('assets/browser/page.js')),
       _foreground =
           foreground ??
           (() =>
               (WidgetsBinding.instance.lifecycleState ??
                   AppLifecycleState.resumed) ==
               AppLifecycleState.resumed) {
    view
      ..onStop = _userStop
      ..onTakeOver = _takeOver
      ..onFinishTakeover = _finishTakeover;
  }

  final BrowserPort port;
  final BrowserPolicy policy;
  final Duration confirmTimeout, handoverTimeout, restAfter, settle;
  final Future<String> Function() _loadScript;
  final bool Function() _foreground;
  final BrowserViewState view = BrowserViewState();

  /// Called when the user presses Stop, so the owner can cancel the agent turn.
  VoidCallback? onUserStop;

  BrowserTaskContext _context = BrowserTaskContext();
  final _snapshots = <String, PageSnapshot>{};
  final _pages = <String, int>{};
  StreamSubscription<BrowserFrame>? _frames;
  Completer<bool>? _confirm, _handover;
  Timer? _rest;
  String? _turn;
  bool _open = false, _running = false, _stopped = false, _disposed = false;

  /// Checked right before every input reaches the page.
  bool get _halted => _stopped || _disposed || !_foreground();

  static Map<String, dynamic> _failed(String reason, [String? message]) => {
    'status': 'failed',
    'reason': reason,
    'message': ?message,
  };

  /// One tool call. [tool] is the dotted name, such as `browser.tap`.
  Future<Map<String, dynamic>> run(
    String tool,
    Map<String, dynamic> args, {
    String? userUtterance,
    String? turnId,
  }) async {
    if (_running) return _failed('busy');
    if (!_foreground()) return _failed('app_in_background');
    if (view.phase == BrowserPhase.takenOver) {
      return _failed(
        'handed_to_user',
        'The user is holding the page. Wait for them; do not continue.',
      );
    }
    _running = true;
    _stopped = false;
    _rest?.cancel();
    // Every agent turn starts a fresh trust context, also when the user
    // repeats the same words. Without a turn id the words stand in for it.
    final turn = turnId ?? userUtterance;
    if (turn != null && turn != _turn) {
      _turn = turn;
      _context = BrowserTaskContext();
      if (userUtterance != null) _context.noteUserText(userUtterance);
      _pages.clear();
    }
    try {
      await _ensureOpen();
      view.update(phase: BrowserPhase.working);
      final result = await switch (tool) {
        'browser.navigate' => _navigate(args['url'] as String),
        'browser.observe' => _observed(),
        'browser.read' => _read(
          args['max_chars'] as int? ?? 8000,
          args['offset'] as int? ?? 0,
        ),
        'browser.tap' => _tap(
          args['ref'] as String,
          args['snapshot_id'] as String,
        ),
        'browser.type' => _type(
          args['ref'] as String,
          args['snapshot_id'] as String,
          args['text'] as String,
          args['press_enter'] as bool? ?? false,
        ),
        'browser.scroll' => _scroll(
          args['direction'] as String,
          args['amount'] as int? ?? 1,
        ),
        'browser.back' => _back(),
        'browser.hand_to_user' => _handToUser(args['reason'] as String),
        _ => Future.value(_failed('tool_not_allowed')),
      };
      return _stopped ? _failed('stopped') : result;
    } on BrowserPortException catch (error) {
      return _failed(error.code);
    } on FormatException {
      return _failed('page_unreadable');
    } finally {
      _running = false;
      if (!_disposed &&
          view.phase != BrowserPhase.idle &&
          view.phase != BrowserPhase.takenOver) {
        view.update(
          phase: BrowserPhase.working,
          clearConfirm: true,
          clearHandover: true,
        );
        _restLater();
      }
    }
  }

  /// Opens [url] for the user and hands them the page full screen, as when
  /// they tap a local server NearSide keeps running. Does nothing while the
  /// agent is using the browser.
  Future<bool> openForUser(String url) async {
    if (_running) return false;
    final result = await run('browser.navigate', {'url': url});
    if (result['status'] == 'failed') return false;
    _takeOver();
    return true;
  }

  /// Hides the picture once the agent has finished. The page stays loaded.
  void rest() {
    if (_running) return;
    _rest?.cancel();
    unawaited(_frames?.cancel());
    _frames = null;
    view.frame.value = null;
    view.update(
      phase: BrowserPhase.idle,
      clearConfirm: true,
      clearHandover: true,
    );
  }

  /// Ends whatever is waiting or running; the current call answers `stopped`.
  void stop() {
    _stopped = true;
    if (_running) unawaited(port.cancelInput().catchError((_) {}));
    _answer(_confirm, false);
    _answer(_handover, false);
    if (view.phase == BrowserPhase.takenOver) {
      unawaited(port.setTakeover(false).catchError((_) {}));
    }
    if (!_running) rest();
  }

  Future<void> dispose() async {
    stop();
    _disposed = true;
    _rest?.cancel();
    await _frames?.cancel();
    view.dispose();
    try {
      await port.close();
    } on BrowserPortException {
      // Nothing is open.
    }
  }

  void _userStop() {
    onUserStop?.call();
    stop();
  }

  static void _answer(Completer<bool>? completer, bool value) {
    if (completer != null && !completer.isCompleted) completer.complete(value);
  }

  Future<void> _ensureOpen() async {
    if (!_open) {
      await port.open(pageScript: await _loadScript());
      _open = true;
    }
    _frames ??= port.frames.listen(
      (frame) => view.frame.value = frame,
      onError: (_) {},
    );
  }

  static String _hostOf(String url) {
    final host = Uri.tryParse(url)?.host ?? '';
    return host.startsWith('www.') ? host.substring(4) : host;
  }

  Future<PageSnapshot> _snapshot() async {
    final snapshot = PageSnapshot.parse(await port.page('tree'));
    _snapshots[snapshot.id] = snapshot;
    while (_snapshots.length > 6) {
      _snapshots.remove(_snapshots.keys.first);
    }
    _context.noteItems(snapshot.items);
    view.update(host: _hostOf(snapshot.url), title: snapshot.title);
    return snapshot;
  }

  /// The current page as the model sees it, or its bare address when the
  /// document carries no page script (an error page, a non-HTML document).
  Future<Map<String, dynamic>> _page() async {
    try {
      final snapshot = await _snapshot();
      return {
        'url': snapshot.url,
        'title': snapshot.title,
        'snapshot_id': snapshot.id,
        'elements': snapshot.render(),
      };
    } on BrowserPortException catch (error) {
      if (error.code != 'script_unavailable') rethrow;
      final state = await port.state();
      view.update(
        host: _hostOf(state['url'] as String? ?? ''),
        title: state['title'] as String? ?? '',
      );
      return {
        'url': state['url'],
        'title': state['title'],
        'elements': '',
        'note': 'This page has no readable elements.',
      };
    }
  }

  Future<Map<String, dynamic>> _observed() async => _page();

  /// Null when the page is usable, else why it is not.
  Future<Map<String, dynamic>?> _barrier(int? status) async {
    final Map raw;
    try {
      raw = await port.page('barrier') as Map;
    } on BrowserPortException {
      return null;
    }
    final code = policy.barrier(
      httpStatus: status,
      frameHosts: [
        for (final host in raw['frames'] as List? ?? const [])
          if (host is String) host,
      ],
      sample: raw['sample'] as String? ?? '',
    );
    return code == null
        ? null
        : _failed(
            code,
            'The site is blocking or challenging this visit. Do not retry or look for a workaround; call browser_hand_to_user so the user can pass it, or tell the user.',
          );
  }

  Future<Map<String, dynamic>?> _gate(BrowserDecision decision) async {
    switch (decision.verdict) {
      case BrowserVerdict.allow:
        return null;
      case BrowserVerdict.refuse:
        return _failed(decision.code);
      case BrowserVerdict.handToUser:
        final handed = await _handToUser(decision.code);
        return {
          ...handed,
          'note':
              'NearSide does not do this step. The page was handed to the user; continue from what the page shows now.',
        };
      case BrowserVerdict.confirm:
        final completer = _confirm = Completer<bool>();
        view
          ..onAllowOnce = (() => _answer(completer, true))
          ..onDeny = (() => _answer(completer, false))
          ..update(
            phase: BrowserPhase.needsConfirm,
            confirm: BrowserConfirm(
              kind: decision.code,
              host: decision.code == 'submit' ? view.host : decision.label,
              label: decision.label,
            ),
          );
        final allowed = await completer.future.timeout(
          confirmTimeout,
          onTimeout: () => false,
        );
        _confirm = null;
        view
          ..onAllowOnce = null
          ..onDeny = null
          ..update(phase: BrowserPhase.working, clearConfirm: true);
        if (_stopped) return _failed('stopped');
        return allowed
            ? null
            : _failed(
                'denied_by_user',
                'The user did not allow this action. Do not try it another way.',
              );
    }
  }

  Future<Map<String, dynamic>> _loaded(Map<String, dynamic> nav) async {
    final url = nav['url'] as String? ?? '';
    final host = _hostOf(url);
    if (host.isNotEmpty) {
      _context.noteVisited(url);
      _pages[host] = (_pages[host] ?? 0) + 1;
    }
    // A restored or still-rendering page can answer with no elements yet. A
    // page the host reported while still loading has had its wait already.
    await _settle(awaitLoad: nav['loading'] != true);
    final refused = await _refuseLanding(url);
    if (refused != null) return refused;
    final blocked = await _barrier(nav['http_status'] as int?);
    if (blocked != null) return {...blocked, 'url': url};
    return {
      ...await _page(),
      'loaded': nav['loaded'] == true,
      'http_status': ?nav['http_status'],
      'error': ?nav['error'],
    };
  }

  /// A redirect or a link can land where [BrowserPolicy.navigation] would
  /// never go (this device, the local network). The request has been made by
  /// then; leave the page and tell the model nothing about it.
  Future<Map<String, dynamic>?> _refuseLanding(String url) async {
    final uri = Uri.tryParse(url);
    if (uri == null ||
        policy.navigation(uri, _context).verdict != BrowserVerdict.refuse) {
      return null;
    }
    try {
      await port.back();
    } on BrowserPortException {
      // Nothing to go back to.
    }
    return _failed(
      'unsafe_url',
      'The page led to an address NearSide does not open.',
    );
  }

  Future<Map<String, dynamic>> _navigate(String url) async {
    final uri = Uri.tryParse(url);
    if (uri == null) return _failed('unsafe_url');
    final refused = await _gate(policy.navigation(uri, _context));
    if (refused != null) return refused;
    final pace = policy.pacing(pagesOnHost: _pages[_hostOf(url)] ?? 0);
    if (pace > Duration.zero) await Future<void>.delayed(pace);
    if (_stopped) return _failed('stopped');
    return _loaded(await port.navigate(url));
  }

  Future<Map<String, dynamic>> _back() async => _loaded(await port.back());

  Future<Map<String, dynamic>> _read(int maxChars, int offset) async {
    final raw = await port.page('read', [maxChars.clamp(200, 20000), offset]);
    final state = await port.state();
    return {
      'url': state['url'],
      'title': state['title'],
      'text': (raw as Map)['text'],
      'next_offset': raw['next_offset'],
    };
  }

  Future<String> _mark() async {
    try {
      final mark = await port.page('mark') as Map;
      return '${mark['url']}|${mark['mutations']}|${mark['hash']}';
    } on BrowserPortException {
      return '';
    }
  }

  /// Waits for an action's effects: a started load to finish, then the page
  /// to stop changing. Bounded at about 12 s.
  Future<void> _settle({bool awaitLoad = true}) async {
    await Future<void>.delayed(settle);
    for (var i = 0; awaitLoad && i < 40; i++) {
      if (_stopped || (await port.state())['loading'] != true) break;
      await Future<void>.delayed(const Duration(milliseconds: 250));
    }
    var last = await _mark();
    for (var i = 0; i < 6; i++) {
      await Future<void>.delayed(settle);
      final next = await _mark();
      if (_stopped || next == last) break;
      last = next;
    }
  }

  ({PageSnapshot snapshot, SnapshotItem item})? _target(
    String ref,
    String snapshotId,
  ) {
    final snapshot = _snapshots[snapshotId];
    final item = snapshot?.item(ref);
    return snapshot == null || item == null
        ? null
        : (snapshot: snapshot, item: item);
  }

  /// Brings the element into view and returns its centre, or why it cannot
  /// be acted on.
  Future<({double x, double y, String? failure})> _reveal(
    String snapshotId,
    SnapshotItem item,
  ) async {
    final found =
        await port.page('reveal', [snapshotId, item.index]) as Map? ?? const {};
    final status = found['status'];
    // The decision was made on the snapshot; the element as it is now must
    // still be what was judged.
    final changed =
        (found['sensitive'] == true && !item.sensitive) ||
        (found['submit'] == true && !item.submit);
    return (
      x: (found['x'] as num?)?.toDouble() ?? 0,
      y: (found['y'] as num?)?.toDouble() ?? 0,
      failure: changed
          ? 'ref_expired'
          : status == 'hit'
          ? null
          : status == 'expired'
          ? 'ref_expired'
          : status == 'obscured'
          ? 'obscured'
          : 'gone',
    );
  }

  static const _stale =
      'Call browser_observe and use a ref from the new snapshot.';

  Future<Map<String, dynamic>> _afterAction(
    String before,
    String hostBefore, [
    Map<String, dynamic> extra = const {},
  ]) async {
    await _settle();
    final after = await _mark();
    final page = await _page();
    final host = _hostOf(page['url'] as String? ?? '');
    if (host.isNotEmpty && host != hostBefore) {
      final refused = await _refuseLanding(page['url'] as String);
      if (refused != null) return refused;
      _context.noteVisited(page['url'] as String);
      final blocked = await _barrier(null);
      if (blocked != null) return {...blocked, 'url': page['url']};
    }
    final changed = before != after;
    return {
      ...extra,
      'changed': changed,
      if (!changed)
        'note':
            'Nothing on the page changed. The control may not respond to this kind of input.',
      ...page,
    };
  }

  Future<Map<String, dynamic>> _tap(String ref, String snapshotId) async {
    final target = _target(ref, snapshotId);
    if (target == null) return _failed('ref_expired', _stale);
    final refused = await _gate(policy.tap(target.item, target.snapshot.items));
    if (refused != null) return refused;
    final before = await _mark();
    final point = await _reveal(snapshotId, target.item);
    if (point.failure != null) return _failed(point.failure!, _stale);
    if (_halted) return _failed('stopped');
    await port.tap(point.x, point.y);
    return _afterAction(before, view.host);
  }

  Future<Map<String, dynamic>> _type(
    String ref,
    String snapshotId,
    String text,
    bool pressEnter,
  ) async {
    final target = _target(ref, snapshotId);
    if (target == null) return _failed('ref_expired', _stale);
    final item = target.item;
    if (!item.editable) return _failed('not_editable');
    final refused = await _gate(
      policy.type(item, target.snapshot.items, pressEnter: pressEnter),
    );
    if (refused != null) return refused;
    final before = await _mark();
    final point = await _reveal(snapshotId, item);
    if (point.failure != null) return _failed(point.failure!, _stale);
    if (_halted) return _failed('stopped');
    var focused = await port.page('focus', [snapshotId, item.index]) as Map?;
    if (focused?['sensitive'] == true) {
      // The field became sensitive after the snapshot was taken.
      return _handToUser('sensitive_field');
    }
    if (focused?['ok'] != true) {
      await port.tap(point.x, point.y);
      focused = await port.page('focus', [snapshotId, item.index]) as Map?;
    }
    // Typing goes to whatever holds the focus, so it must be this field.
    if (focused?['sensitive'] == true) return _handToUser('sensitive_field');
    if (focused?['ok'] != true) return _failed('not_editable');
    final cleared = await port.page('clear', [snapshotId, item.index]) as Map?;
    if (cleared?['ok'] != true) return _failed('not_editable');
    if (_halted) return _failed('stopped');
    await port.insertText(text);
    await Future<void>.delayed(settle);
    final value = await port.page('value', [snapshotId, item.index]) as Map?;
    final typed = value?['value'] == text || value?['length'] == text.length;
    if (pressEnter && typed && !_halted) await port.key('enter');
    // A focused field keeps a keyboard session open and shrinks the viewport.
    try {
      await port.page('blur');
    } on BrowserPortException {
      // The page is already navigating away.
    }
    return _afterAction(before, view.host, {'typed': typed});
  }

  Future<Map<String, dynamic>> _scroll(String direction, int amount) async {
    final current = await _snapshot();
    final height = current.viewportHeight <= 0 ? 600.0 : current.viewportHeight;
    final width = current.viewportWidth <= 0 ? 360.0 : current.viewportWidth;
    final distance = height * .85 * amount.clamp(1, 5);
    await port.scroll(
      width / 2,
      height / 2,
      0,
      direction == 'up' ? -distance : distance,
    );
    await Future<void>.delayed(settle * 2);
    final page = await _page();
    final next = _snapshots[page['snapshot_id']];
    return {'moved': next != null && next.scrollY != current.scrollY, ...page};
  }

  Future<Map<String, dynamic>> _handToUser(String reason) async {
    final completer = _handover = Completer<bool>();
    view.update(phase: BrowserPhase.needsUser, handoverReason: reason);
    final resumed = await completer.future.timeout(
      handoverTimeout,
      onTimeout: () => false,
    );
    _handover = null;
    if (view.phase == BrowserPhase.takenOver) {
      try {
        await port.setTakeover(false);
      } on BrowserPortException {
        // The view is gone; the next call reports it.
      }
    }
    view.update(phase: BrowserPhase.working, clearHandover: true);
    if (_stopped) return _failed('stopped');
    if (!resumed) {
      return _failed(
        'handed_to_user',
        'The user has not finished this step. Tell the user what is waiting for them; do not continue.',
      );
    }
    await _settle();
    final page = await _page();
    final url = page['url'] as String? ?? '';
    if (url.isNotEmpty) _context.noteVisited(url);
    return {'resumed': true, ...page};
  }

  /// Hides the picture after [restAfter], unless the user holds the page by
  /// then: a page handed over full screen is closed by the user, not a timer.
  void _restLater() {
    _rest?.cancel();
    _rest = Timer(restAfter, () {
      if (view.phase != BrowserPhase.takenOver) rest();
    });
  }

  void _takeOver() {
    if (view.phase != BrowserPhase.needsUser &&
        view.phase != BrowserPhase.working) {
      return;
    }
    _rest?.cancel();
    // Taking over while the agent works ends the call in flight: the page is
    // the user's from here, and nothing more is sent to it.
    if (_running && _handover == null) {
      _stopped = true;
      unawaited(port.cancelInput().catchError((_) {}));
    }
    // A handover the agent asked for stays its own; one made here is undone
    // if the page could not be handed over.
    final made = _handover == null ? Completer<bool>() : null;
    _handover ??= made;
    unawaited(
      port
          .setTakeover(true)
          .then((_) => view.update(phase: BrowserPhase.takenOver))
          .catchError((_) {
            // Not handed over: the picture rests as if never taken.
            if (!_disposed && view.phase != BrowserPhase.takenOver) {
              if (made != null && identical(_handover, made)) _handover = null;
              _restLater();
            }
          }),
    );
  }

  void _finishTakeover() {
    if (view.phase != BrowserPhase.takenOver) return;
    final waiting = _handover;
    if (waiting != null && !waiting.isCompleted && _running) {
      waiting.complete(true);
      return;
    }
    // Nobody was waiting on it: just put the page back.
    _handover = null;
    unawaited(port.setTakeover(false).catchError((_) {}));
    view.update(phase: BrowserPhase.working, clearHandover: true);
    _restLater();
  }
}
