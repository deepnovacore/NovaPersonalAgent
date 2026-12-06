import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'device_calls.dart';
import 'endpoint.dart';
import 'hub_client.dart';

// 12-hub-spec §7: the hub's live channel, mirroring
// runtime/src/ledger-v2/live-channel.ts. One connection per device; it
// reconnects on its own and reports "log has a new entry" hints and device
// frames. Frames are opaque here: sealing them belongs to whoever sends them
// (15-phase3-plan P3). The phone holds it only while in the foreground.

typedef LiveFrame = ({String from, int epoch, String id, String body});
typedef LiveConnect =
    Future<WebSocket> Function(
      Uri url,
      Map<String, String> headers,
      HttpClient client,
    );

/// How long to wait after [failures] failed attempts: 1 s doubling to 60 s.
Duration liveBackoff(int failures) =>
    Duration(milliseconds: min(60000, 1000 * (1 << min(failures, 6))));

class LiveChannel implements CallTransport {
  LiveChannel(
    this.session, {
    required this.onLog,
    this.onFrame,
    this.onState,
    LiveConnect? connect,
  }) : _connect =
           connect ??
           ((url, headers, client) => WebSocket.connect(
             url.toString(),
             headers: headers,
             customClient: client,
           ));

  final HubSession session;

  /// [log] reached [seq] on the hub; usually starts a sync round of it.
  final void Function(String log, int seq) onLog;
  final void Function(LiveFrame frame)? onFrame;

  /// Connected (`true`) or not (`false`).
  final void Function(bool connected)? onState;
  final LiveConnect _connect;

  WebSocket? _socket;
  StreamSubscription<dynamic>? _listening;
  bool _wanted = false;

  /// Bumped by [stop]: an attempt that outlived it closes what it opened.
  int _generation = 0;

  /// The generation of the attempt in flight, if any: one per generation, so
  /// a [start] right after [stop] does not wait on the stale attempt.
  int? _attempt;

  /// The in-flight attempt's client: [stop] aborts it, so a stale upgrade
  /// cannot reach the hub later and replace the next connection.
  HttpClient? _client;
  int _failures = 0;
  Timer? _retry;
  final _acks = <String, Completer<String>>{};
  bool connected = false;

  /// The epoch the hub gave on `ready`: frames this device sends are sealed
  /// under it (12 §7.1).
  @override
  int? epoch;

  void start() {
    if (_wanted) return;
    _wanted = true;
    unawaited(_open());
  }

  void stop() {
    _wanted = false;
    _generation++;
    _retry?.cancel();
    _retry = null;
    _client?.close(force: true);
    _client = null;
    final socket = _socket;
    _drop();
    unawaited(socket?.close(1000));
  }

  /// One frame to [to]: the hub's ack (`sent`, `busy`), or `offline` when not
  /// connected or the socket drops first.
  @override
  Future<String> send(String to, String id, String body) {
    final socket = _socket;
    if (!connected || socket == null || _acks.containsKey(id)) {
      return Future.value('offline');
    }
    final done = Completer<String>();
    _acks[id] = done;
    socket.add(jsonEncode({'type': 'send', 'to': to, 'id': id, 'body': body}));
    // The hub acks at once; one that never comes must not keep the waiter for
    // the socket's lifetime.
    return done.future.timeout(
      const Duration(seconds: 30),
      onTimeout: () {
        if (identical(_acks[id], done)) _acks.remove(id);
        // No ack: the hub may still have forwarded the frame.
        return 'timeout';
      },
    );
  }

  Future<void> _open() async {
    _retry = null;
    final generation = _generation;
    if (!_wanted || _socket != null || _attempt == generation) return;
    _attempt = generation;
    // One client per attempt, so a stalled upgrade can be aborted outright.
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 15);
    _client = client;
    final WebSocket socket;
    try {
      final token = await session.liveToken();
      if (generation != _generation) {
        client.close(force: true);
        return;
      }
      final base = underBase(session.client.base, 'v1/live');
      final url = base.replace(scheme: base.scheme == 'https' ? 'wss' : 'ws');
      final pending = _connect(url, {
        'authorization': 'Bearer $token',
        ...session.deviceHeaders,
      }, client);
      socket = await pending.timeout(
        const Duration(seconds: 15),
        onTimeout: () {
          client.close(force: true);
          unawaited(
            pending.then((late) => late.close(1000), onError: (_) => null),
          );
          throw TimeoutException('live_upgrade');
        },
      );
    } on WebSocketException catch (error) {
      // A refused session logs in afresh; other refusals keep the token.
      if (error.httpStatusCode == 401) session.forget();
      client.close(force: true);
      _failed(generation);
      return;
    } catch (_) {
      client.close(force: true);
      _failed(generation);
      return;
    } finally {
      if (_attempt == generation) _attempt = null;
      if (_client == client) _client = null;
    }
    client.close(); // The upgraded socket is detached; idle ones go.
    if (!_wanted || generation != _generation) {
      unawaited(socket.close(1000));
      return;
    }
    socket.pingInterval = const Duration(seconds: 25);
    _socket = socket;
    _listening = socket.listen(
      (data) {
        if (_socket != socket || data is! String) return;
        final Object? frame;
        try {
          frame = jsonDecode(data);
        } catch (_) {
          return;
        }
        if (frame is Map) _receive(frame);
      },
      onDone: () {
        if (_socket != socket) return;
        _drop();
        if (socket.closeCode == 4401) session.forget();
        _later();
      },
      onError: (_) {},
      cancelOnError: false,
    );
  }

  void _receive(Map frame) {
    switch (frame['type']) {
      case 'ready':
        final epoch = frame['epoch'];
        if (epoch is! int) return;
        _failures = 0;
        this.epoch = epoch;
        connected = true;
        onState?.call(true);
      case 'ack':
        final done = _acks.remove(frame['id']);
        final status = frame['status'];
        done?.complete(
          status == 'sent' || status == 'busy' ? status as String : 'offline',
        );
      case 'log':
        final log = frame['log'], seq = frame['seq'];
        if (log is String && seq is int) onLog(log, seq);
      case 'frame':
        final from = frame['from'], epoch = frame['epoch'];
        final id = frame['id'], body = frame['body'];
        if (from is String && epoch is int && id is String && body is String) {
          onFrame?.call((from: from, epoch: epoch, id: id, body: body));
        }
    }
  }

  void _drop() {
    unawaited(_listening?.cancel());
    _listening = null;
    _socket = null;
    epoch = null;
    for (final done in _acks.values) {
      done.complete('offline');
    }
    _acks.clear();
    if (!connected) return;
    connected = false;
    onState?.call(false);
  }

  void _failed(int generation) {
    if (generation == _generation) _later();
  }

  void _later() {
    if (!_wanted || _retry != null) return;
    _retry = Timer(liveBackoff(_failures++), () => unawaited(_open()));
  }
}
