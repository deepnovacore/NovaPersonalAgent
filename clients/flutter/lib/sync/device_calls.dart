import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'live_channel.dart';
import 'sync_crypto.dart';

// 12-hub-spec §7.1: one question, one answer between online devices over the
// live channel, sealed end to end. Mirrors
// runtime/src/ledger-v2/device-calls.ts. The transport knows no methods: the
// served handler does.

/// The hub's single-frame body limit (12 §7).
const frameLimit = 256 * 1024;
const _skew = Duration(minutes: 5);
const _seenFor = Duration(minutes: 10);
final _method = RegExp(r'^[a-z0-9_.]{1,64}$');
final _code = RegExp(r'^[a-z_]{1,64}$');
final _callId = RegExp(r'^c[A-Za-z0-9_-]{22}$');
final _device = RegExp(r'^[A-Za-z0-9_-]{1,256}$');

/// A call that did not produce a value: `offline`, `busy`, `timeout`,
/// `too_large`, or the callee's own code.
class DeviceCallError implements Exception {
  const DeviceCallError(this.code);
  final String code;
  @override
  String toString() => 'DeviceCallError($code)';
}

abstract interface class CallTransport {
  int? get epoch;
  Future<String> send(String to, String id, String body);
}

/// This device's newest content key: calls are sealed and opened only under
/// it, so a removed device (which kept the older keys) can neither call nor be
/// heard after the rekey that removed it.
typedef CallKeys = ({String space, String device, int epoch, Uint8List key});
typedef CallHandler =
    Future<Object?> Function(String from, String method, Object? params);

String callAd(String space, String from, String to, int epoch, String id) =>
    '$space|$from|$to|$epoch|$id';

class _Pending {
  _Pending(this.to, this.done, this.timer);
  final String to;
  final Completer<Object?> done;
  final Timer timer;
}

class DeviceCalls {
  DeviceCalls(
    this._transport,
    this._keys,
    this._handler, {
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now;

  final CallTransport _transport;
  final CallKeys? Function() _keys;
  final CallHandler _handler;
  final DateTime Function() _now;
  final _pending = <String, _Pending>{};
  final _seen = <String, DateTime>{};

  /// Calls [method] on device [to]; throws [DeviceCallError]. Never retried:
  /// calls are not idempotent.
  Future<Object?> call(
    String to,
    String method,
    Object? params, {
    Duration timeout = const Duration(seconds: 30),
  }) async {
    if (!_method.hasMatch(method)) throw const DeviceCallError('bad_method');
    // The hub closes the whole socket on a malformed destination; no such
    // device can be online anyway.
    if (!_device.hasMatch(to)) throw const DeviceCallError('offline');
    final id = 'c${b64u(randomBytes(16)).substring(0, 22)}';
    final body = _seal(to, id, {
      'v': 1,
      'kind': 'call',
      'method': method,
      'params': params,
      'at': _now().millisecondsSinceEpoch,
    });
    if (body == null) throw const DeviceCallError('offline');
    if (body.length > frameLimit) throw const DeviceCallError('too_large');
    final done = Completer<Object?>();
    _pending[id] = _Pending(
      to,
      done,
      Timer(
        timeout,
        () => _settle(id, error: const DeviceCallError('timeout')),
      ),
    );
    // The deadline covers the ack too: the answer may even arrive before it.
    unawaited(
      _transport.send(to, id, body).then((ack) {
        if (ack != 'sent') _settle(id, error: DeviceCallError(ack));
      }),
    );
    return done.future;
  }

  /// The live channel's onFrame.
  void receive(LiveFrame frame) {
    final keys = _keys();
    // Only while the hub session and the frame are both on the newest key:
    // right after reconnecting to a newer epoch, an older-epoch frame
    // (possibly from a removed device) is not run.
    if (keys == null ||
        frame.epoch != keys.epoch ||
        _transport.epoch != keys.epoch) {
      return;
    }
    final text = openRecord(
      keys.key,
      callAd(keys.space, frame.from, keys.device, frame.epoch, frame.id),
      frame.body,
    );
    if (text == null) return;
    final Object? message;
    try {
      message = jsonDecode(text);
    } catch (_) {
      return;
    }
    if (message is! Map<String, dynamic> || message['v'] != 1) return;
    switch (message['kind']) {
      case 'call':
        _serve(frame, message);
      case 'result':
        _answered(frame, message);
    }
  }

  /// The channel dropped: every waiting call ends as `offline`.
  void disconnected() {
    for (final id in _pending.keys.toList()) {
      _settle(id, error: const DeviceCallError('offline'));
    }
  }

  void _serve(LiveFrame frame, Map<String, dynamic> message) {
    final method = message['method'], at = message['at'];
    if (!_callId.hasMatch(frame.id) ||
        method is! String ||
        !_method.hasMatch(method) ||
        !message.containsKey('params') ||
        at is! num ||
        !at.isFinite) {
      return;
    }
    final now = _now();
    final sent = at.toDouble();
    if ((now.millisecondsSinceEpoch - sent).abs() > _skew.inMilliseconds) {
      return;
    }
    _seen.removeWhere((_, until) => !until.isAfter(now));
    final seenKey = '${frame.from}|${frame.id}';
    if (_seen.containsKey(seenKey)) return;
    _seen[seenKey] = now.add(_seenFor);
    unawaited(() async {
      final id = '${frame.id}-r';
      String? reply(Map<String, Object?> fields) => _seal(frame.from, id, {
        'v': 1,
        'kind': 'result',
        're': frame.id,
        ...fields,
      });
      String? body;
      try {
        final value = await _handler(frame.from, method, message['params']);
        body = reply({'ok': true, 'value': value});
      } catch (error) {
        final code = error is DeviceCallError && _code.hasMatch(error.code)
            ? error.code
            : 'failed';
        body = reply({'ok': false, 'error': code});
      }
      if (body != null && body.length > frameLimit) {
        body = reply({'ok': false, 'error': 'too_large'});
      }
      if (body != null) unawaited(_transport.send(frame.from, id, body));
    }());
  }

  void _answered(LiveFrame frame, Map<String, dynamic> message) {
    final re = message['re'];
    if (re is! String || frame.id != '$re-r') return;
    final pending = _pending[re];
    if (pending == null || pending.to != frame.from) return;
    final error = message['error'];
    if (message['ok'] == true && message.containsKey('value')) {
      _settle(re, value: message['value']);
    } else if (message['ok'] == false &&
        error is String &&
        _code.hasMatch(error)) {
      _settle(re, error: DeviceCallError(error));
    }
  }

  void _settle(String id, {Object? value, DeviceCallError? error}) {
    final pending = _pending.remove(id);
    if (pending == null) return;
    pending.timer.cancel();
    if (error != null) {
      pending.done.completeError(error);
    } else {
      pending.done.complete(value);
    }
  }

  /// null when the hub session is not on this device's newest epoch (not
  /// connected, or a rekey not yet fetched): the hub routes by that epoch.
  String? _seal(String to, String id, Map<String, Object?> message) {
    final keys = _keys();
    if (keys == null || _transport.epoch != keys.epoch) return null;
    return sealRecord(
      keys.key,
      callAd(keys.space, keys.device, to, keys.epoch, id),
      jsonEncode(message),
    );
  }
}
