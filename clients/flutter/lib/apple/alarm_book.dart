import 'dart:async';
import 'dart:math';

import 'package:flutter/widgets.dart';

import 'apple_connector.dart';

/// What became of one of NearSide's alarms.
enum AlarmState { scheduled, done, cancelled }

/// One alarm NearSide set (AlarmKit), as the phone's ledger has it.
@immutable
class NovaAlarm {
  const NovaAlarm({
    required this.id,
    required this.title,
    required this.fire,
    required this.state,
  });

  final String id, title;

  /// Local time it rings.
  final DateTime fire;
  final AlarmState state;

  /// Still to ring. A scheduled alarm whose time has passed rang already;
  /// the next refresh says so too.
  bool upcoming(DateTime now) =>
      state == AlarmState.scheduled && fire.isAfter(now);

  static NovaAlarm? fromJson(Map row) {
    final id = row['alarm_id'], title = row['title'], fire = row['fire_date'];
    if (id is! String || title is! String || fire is! String) return null;
    final at = DateTime.tryParse(fire);
    if (at == null) return null;
    return NovaAlarm(
      id: id,
      title: title,
      fire: at.toLocal(),
      state: switch (row['state']) {
        'done' => AlarmState.done,
        'cancelled' => AlarmState.cancelled,
        _ => AlarmState.scheduled,
      },
    );
  }
}

/// NearSide's alarms for every place that shows them: the chat card, 朝暮 and
/// the Alarms connector page all read this one list, so a change made in
/// one shows in the others. It refreshes when the connector changes, when
/// the app comes back, and after any alarm tool the chat ran.
class AlarmBook extends ChangeNotifier with WidgetsBindingObserver {
  AlarmBook({DateTime Function()? clock}) : _clock = clock ?? DateTime.now;

  static final shared = AlarmBook();

  final DateTime Function() _clock;
  AppleConnector? _connector;
  List<NovaAlarm> _alarms = const [];
  bool _observing = false;
  int _reads = 0;

  DateTime get now => _clock();

  /// Connected: the alarms can be read and changed.
  bool get ready => _connector?.connected ?? false;

  List<NovaAlarm> get all => _alarms;

  /// Still to ring, soonest first.
  List<NovaAlarm> get upcoming {
    final at = now;
    return [
      for (final alarm in _alarms)
        if (alarm.upcoming(at)) alarm,
    ]..sort((a, b) => a.fire.compareTo(b.fire));
  }

  NovaAlarm? byId(String id) => _alarms.where((a) => a.id == id).firstOrNull;

  /// Bumped by every delete of [id]: a row that comes back (the delete was
  /// refused) is a new row, never the swiped-away one.
  int deletes(String id) => _deletes[id] ?? 0;
  final _deletes = <String, int>{};

  /// Follows this Space's Alarms connector; null when it has none.
  void attach(AppleConnector? connector) {
    if (identical(connector, _connector)) return;
    _connector?.removeListener(_connectorChanged);
    _connector = connector;
    connector?.addListener(_connectorChanged);
    if (!_observing && connector != null) {
      WidgetsBinding.instance.addObserver(this);
      _observing = true;
    }
    _alarms = const [];
    notifyListeners();
    unawaited(refresh());
  }

  void _connectorChanged() => unawaited(refresh());

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) unawaited(refresh());
  }

  Future<void> refresh() async {
    // Every refresh, even one that reads nothing, outdates those before it.
    final read = ++_reads;
    final connector = _connector;
    if (connector == null || !connector.connected) {
      if (_alarms.isNotEmpty) {
        _alarms = const [];
        notifyListeners();
      }
      return;
    }
    final reply = await connector.call('list', {'all': true});
    if (read != _reads ||
        !identical(connector, _connector) ||
        !connector.connected) {
      return;
    }
    // A failed read keeps the last list rather than showing none.
    final rows = reply['alarms'];
    if (rows is! List) return;
    _alarms = [
      for (final row in rows)
        if (row is Map) ?NovaAlarm.fromJson(row),
    ];
    notifyListeners();
  }

  /// Moves or renames an alarm in place. Null when done, else the reason.
  Future<String?> update(String id, {DateTime? fire, String? title}) =>
      _write('update', {
        'alarm_id': id,
        if (fire != null) 'fire_date': isoWithOffset(fire),
        'title': ?title,
      });

  /// Gone from every list at once (a swiped row must not come back while
  /// the phone answers); a failure brings it back with the refresh.
  Future<String?> cancel(String id) {
    _deletes[id] = deletes(id) + 1;
    final index = _alarms.indexWhere((a) => a.id == id);
    if (index >= 0) {
      final alarm = _alarms[index];
      _alarms = [
        ..._alarms.take(index),
        NovaAlarm(
          id: alarm.id,
          title: alarm.title,
          fire: alarm.fire,
          state: AlarmState.cancelled,
        ),
        ..._alarms.skip(index + 1),
      ];
      notifyListeners();
    }
    return _write('cancel', {'alarm_id': id});
  }

  /// Undo of a delete: the same title and time, as a new alarm.
  Future<String?> restore(NovaAlarm alarm) => _write('create', {
    'title': alarm.title,
    'fire_date': isoWithOffset(alarm.fire),
  });

  Future<String?> _write(String tool, Map<String, dynamic> args) async {
    final connector = _connector;
    if (connector == null) return 'alarms_not_connected';
    final reply = await connector.call(tool, {
      'operation_id': _operationId(),
      ...args,
    });
    await refresh();
    if (reply['available'] == false) return '${reply['reason']}';
    final status = reply['status'];
    return status == 'completed' || status == 'already_done'
        ? null
        : '${reply['reason'] ?? 'alarm_failed'}';
  }

  static final _random = Random();
  static String _operationId() =>
      'ui-${DateTime.now().microsecondsSinceEpoch}-${_random.nextInt(1 << 30)}';

  @override
  void dispose() {
    _reads++;
    _connector?.removeListener(_connectorChanged);
    if (_observing) WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }
}

/// `2026-12-11T07:00:00+08:00`: local time with its offset, as the native
/// side and the model's tools expect.
String isoWithOffset(DateTime time) {
  final local = time.toLocal();
  String two(int v) => v.toString().padLeft(2, '0');
  final offset = local.timeZoneOffset;
  final sign = offset.isNegative ? '-' : '+';
  final minutes = offset.inMinutes.abs();
  return '${local.year.toString().padLeft(4, '0')}-${two(local.month)}-'
      '${two(local.day)}T${two(local.hour)}:${two(local.minute)}:'
      '${two(local.second)}$sign${two(minutes ~/ 60)}:${two(minutes % 60)}';
}
