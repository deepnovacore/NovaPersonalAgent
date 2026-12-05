import 'dart:async';
import 'dart:convert';
import 'dart:io';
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

/// Past the last moment a call can still be accepted (one stamped [_skew]
/// ahead stays valid for twice that).
const _seenFor = Duration(minutes: 10, seconds: 1);
final _method = RegExp(r'^[a-z0-9_.]{1,64}$');
final _code = RegExp(r'^[a-z_]{1,64}$');
final _callId = RegExp(r'^c[A-Za-z0-9_-]{22}$');
final _device = RegExp(r'^[A-Za-z0-9_-]{1,256}$');

/// Remembered call ids; past this many, new calls are refused (`busy`) rather
/// than forgetting one early.
const _seenLimit = 4096;

/// Calls served at once; more are refused (`busy`).
const _servingLimit = 8;
const _sigType = 'nova-call';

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
///
/// [seed] is this device's Ed25519 seed: every frame is signed, so a member
/// cannot speak as another. [signer] gives a current member's signing key
/// (`x`), or null: frames from anyone else are dropped.
typedef CallKeys = ({
  String space,
  String device,
  int epoch,
  Uint8List key,
  Uint8List seed,
  String? Function(String device) signer,
});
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

/// 12 §7.1: whether the callee runs a call stamped [at] (the caller's clock,
/// milliseconds), read at [now] (its own): outside the skew it is dropped
/// unanswered. A replay inside the skew is caught by the seen ids, which
/// outlive a restart; comparing the stamp with this device's start instead
/// would mix two clocks.
String callAcceptance(int now, num at) =>
    at.isFinite && (now - at).abs() <= _skew.inMilliseconds ? 'run' : 'drop';

class DeviceCalls {
  /// [seenFile] keeps the seen ids across restarts (written before a call
  /// runs), so a frame the hub delivers again after a restart is not run
  /// twice. Without it they live in memory only (tests).
  DeviceCalls(
    this._transport,
    this._keys,
    this._handler, {
    DateTime Function()? now,
    File? seenFile,
  }) : _now = now ?? DateTime.now,
       _seenFile = seenFile {
    final file = seenFile;
    if (file == null) return;
    try {
      final saved = jsonDecode(file.readAsStringSync());
      if (saved is List) {
        for (final entry in saved.skip(
          saved.length > _seenLimit ? saved.length - _seenLimit : 0,
        )) {
          if (entry is List && entry.length == 2 && entry[0] is String) {
            final until = entry[1];
            if (until is int) {
              _seen[entry[0] as String] = DateTime.fromMillisecondsSinceEpoch(
                until,
              );
            }
          }
        }
      }
    } catch (_) {
      // None yet, or unreadable: nothing remembered.
    }
  }

  final File? _seenFile;

  /// False when the seen ids could not be written: the call must not run.
  bool _remember() {
    final file = _seenFile;
    if (file == null) return true;
    try {
      final partial = File('${file.path}.partial');
      partial.writeAsStringSync(
        jsonEncode([
          for (final MapEntry(:key, :value) in _seen.entries)
            [key, value.millisecondsSinceEpoch],
        ]),
        flush: true,
      );
      partial.renameSync(file.path);
      return true;
    } catch (_) {
      return false;
    }
  }

  final CallTransport _transport;
  final CallKeys? Function() _keys;
  final CallHandler _handler;
  final DateTime Function() _now;
  final _pending = <String, _Pending>{};

  /// `from|id` → until when; insertion order is expiry order.
  final _seen = <String, DateTime>{};
  var _serving = 0;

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
    Future<String> sent;
    try {
      sent = _transport.send(to, id, body);
    } catch (_) {
      sent = Future.value('offline');
    }
    unawaited(
      sent.then(
        (ack) {
          if (ack != 'sent') _settle(id, error: DeviceCallError(ack));
        },
        onError: (Object _) {
          _settle(id, error: const DeviceCallError('offline'));
        },
      ),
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
    final signer = keys.signer(frame.from);
    if (signer == null) return;
    final ad = callAd(
      keys.space,
      frame.from,
      keys.device,
      frame.epoch,
      frame.id,
    );
    final text = openRecord(keys.key, ad, frame.body);
    if (text == null) return;
    final Object? message;
    try {
      final signed = jsonDecode(text);
      if (signed is! Map) return;
      final m = signed['m'], sig = signed['sig'];
      if (m is! String || sig is! String) return;
      if (!verifyDetached(sig, '$ad\n$m', signer, _sigType)) return;
      message = jsonDecode(m);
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

  /// The channel dropped: every waiting call ends as `disconnected`. Unlike
  /// `offline` (the hub refused it, nothing was delivered), the call may
  /// already have reached the callee and run.
  void disconnected() {
    for (final id in _pending.keys.toList()) {
      _settle(id, error: const DeviceCallError('disconnected'));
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
    if (callAcceptance(now.millisecondsSinceEpoch, at) == 'drop') return;
    while (_seen.isNotEmpty && !_seen.values.first.isAfter(now)) {
      _seen.remove(_seen.keys.first);
    }
    final seenKey = '${frame.from}|${frame.id}';
    if (_seen.containsKey(seenKey)) return;
    final id = '${frame.id}-r';
    String? reply(Map<String, Object?> fields) => _seal(frame.from, id, {
      'v': 1,
      'kind': 'result',
      're': frame.id,
      ...fields,
    });
    void send(String? body) {
      if (body == null) return;
      try {
        unawaited(
          _transport.send(frame.from, id, body).catchError((_) => 'offline'),
        );
      } catch (_) {
        /* The socket went away; the caller times out or sees offline. */
      }
    }

    // With no room to remember it, the call is dropped unanswered: a `busy`
    // here could be followed by a replay that runs it. The caller times out,
    // which never promised it did not run.
    if (_seen.length >= _seenLimit) return;
    // Remembered before refusing, so a `busy` call can never run later.
    _seen[seenKey] = now.add(_seenFor);
    // Written before it runs: otherwise a restart forgets it and a
    // redelivered frame runs it again.
    if (!_remember()) return;
    if (_serving >= _servingLimit) {
      send(reply({'ok': false, 'error': 'busy'}));
      return;
    }
    _serving++;
    unawaited(() async {
      String? body;
      try {
        final value = await _handler(frame.from, method, message['params']);
        body = reply({'ok': true, 'value': value});
      } catch (error) {
        final code = error is DeviceCallError && _code.hasMatch(error.code)
            ? error.code
            : 'failed';
        body = reply({'ok': false, 'error': code});
      } finally {
        _serving--;
      }
      if (body != null && body.length > frameLimit) {
        body = reply({'ok': false, 'error': 'too_large'});
      }
      send(body);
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
    final ad = callAd(keys.space, keys.device, to, keys.epoch, id);
    final m = jsonEncode(message);
    return sealRecord(
      keys.key,
      ad,
      jsonEncode({'m': m, 'sig': signDetached('$ad\n$m', keys.seed, _sigType)}),
    );
  }
}
