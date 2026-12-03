// ignore_for_file: prefer_initializing_formals
import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'avatar_contract.dart';
import 'avatar_wire.dart';

/// The relay refused the upgrade itself (401/403): the lease token no longer
/// counts. Counted like an `unauthorized` close, so the next try renews it.
final class AvatarRelayRefused implements Exception {
  const AvatarRelayRefused();
}

/// WebSocket avatar transport. Credentials travel only in the connect headers
/// and the hello message.
class WsAvatarRelay
    implements
        AvatarRelay,
        ContinuousAvatarRelay,
        ReconnectableAvatarRelay,
        MattingAvatarRelay {
  WsAvatarRelay({
    required this.uri,
    required String token,
    DateTime? expiresAt,
    required String character,
    int sampleRate = 24000,
    Future<WebSocket> Function(Uri uri)? connector,
    this.renewLease,
  }) : _connector = connector ?? ((uri) => WebSocket.connect(uri.toString())),
       _token = token,
       _expiresAt = expiresAt,
       _character = character,
       _sampleRate = sampleRate;

  final Uri uri;
  final Future<WebSocket> Function(Uri uri) _connector;
  final Future<({String token, DateTime expiresAt})> Function()? renewLease;
  String _token;
  DateTime? _expiresAt;
  final String _character;
  final int _sampleRate;
  final _events = StreamController<AvatarRelayEvent>.broadcast();
  WebSocket? _socket;
  Future<void>? _connecting;
  Timer? _readinessTimer;
  bool _closed = false;
  bool? _enabled, _mattingEnabled;
  bool _continuous = false, _cameraEnabled = false, _mattingControl = false;
  final _captureClock = Stopwatch()..start();
  int _epoch = 0, _generation = 0, _authorizationFailures = 0;

  @override
  Stream<AvatarRelayEvent> get events => _events.stream;

  @override
  Future<void> connect() {
    if (_closed) return Future.value();
    return _connecting ??= _connect(++_generation);
  }

  Future<void> _connect(int generation, {bool refresh = false}) async {
    try {
      if (refresh &&
          renewLease != null &&
          (_authorizationFailures != 0 ||
              _expiresAt?.isAfter(DateTime.now()) != true)) {
        final lease = await renewLease!();
        if (_closed || generation != _generation) return;
        _token = lease.token;
        _expiresAt = lease.expiresAt;
      }
      if (_closed || generation != _generation) return;
      final socket = await _dial(uri, const Duration(seconds: 10), generation);
      if (_closed || generation != _generation) {
        await _closeSocket(socket);
        return;
      }
      _socket = socket;
      _captureClock
        ..reset()
        ..start();
      socket.add(
        AvatarWire.encodeHello(
          token: _token,
          character: _character,
          sampleRate: _sampleRate,
          continuous: true,
          alpha: true,
        ),
      );
      _readinessTimer = Timer(const Duration(seconds: 10), () {
        if (!_closed && !_continuous) {
          _finish('renderer_timeout');
        }
      });
      if (_epoch > 0) socket.add(AvatarWire.encodeInterrupt(_epoch));
      if (_enabled != null) {
        socket.add(AvatarWire.encodeAvatarEnabled(_enabled!));
      }
      socket.listen(
        (message) {
          if (generation == _generation) _receive(message);
        },
        onError: (Object _) {
          if (generation == _generation) _finish('relay_transport_error');
        },
        onDone: () {
          if (generation == _generation) _finish('relay_disconnected');
        },
        cancelOnError: true,
      );
    } on AvatarRelayRefused {
      if (generation == _generation) _unauthorized();
    } catch (_) {
      if (generation == _generation) _finish('relay_connect_failed');
    }
  }

  void _unauthorized() {
    _authorizationFailures++;
    _finish(
      _authorizationFailures >= 2 ? 'relay_auth_failed' : 'relay_unauthorized',
    );
  }

  Future<WebSocket> _dial(Uri uri, Duration timeout, int generation) {
    var expired = false;
    return _connector(uri)
        .then((socket) {
          if (expired || _closed || generation != _generation) {
            unawaited(_closeSocket(socket));
          }
          return socket;
        })
        .timeout(
          timeout,
          onTimeout: () {
            expired = true;
            throw TimeoutException('avatar_connect_timeout', timeout);
          },
        );
  }

  void _receive(Object? message) {
    if (_closed) return;
    try {
      final event = AvatarWire.decodeEvent(message);
      if (event is AvatarRelayFrame && event.frame.epoch != _epoch) return;
      if (event is AvatarRelayReady) {
        _continuous = event.continuous;
        // Relay acceptance precedes renderer readiness.
        if (!_continuous) return;
        _readinessTimer?.cancel();
        _authorizationFailures = 0;
        _mattingControl = event.mattingControl;
        if (_mattingControl && _mattingEnabled != null) {
          setMattingEnabled(_mattingEnabled!);
        }
        if (_cameraEnabled) {
          _send(
            () => AvatarWire.encodeControl({'type': 'camera', 'enabled': true}),
          );
        }
      }
      if (event is AvatarRelayClosed) {
        if (event.reason == 'unauthorized') {
          _unauthorized();
        } else if (event.reason == 'session_busy') {
          _finish('avatar_busy');
        } else {
          _finish('relay_closed');
        }
      } else if (event is AvatarRelayDegraded) {
        // Remote reasons are untrusted and can echo credentials.
        _events.add(const AvatarRelayDegraded('relay_degraded'));
      } else {
        _events.add(event);
      }
    } on FormatException {
      _events.add(const AvatarRelayDegraded('relay_invalid_message'));
      _finish('relay_invalid_message');
    }
  }

  void _send(Object Function() encode) {
    if (_closed || _socket == null) return;
    try {
      _socket!.add(encode());
    } catch (_) {
      _events.add(const AvatarRelayDegraded('relay_send_failed'));
      _finish('relay_send_failed');
    }
  }

  @override
  void sendAudio(AvatarAudioChunk chunk) {
    if (chunk.epoch != _epoch || _enabled == false) return;
    _send(() => AvatarWire.encodeAudio(chunk));
  }

  @override
  void sendMicrophone(Uint8List pcm) {
    if (!_continuous || _enabled == false) return;
    _send(
      () => AvatarWire.encodeMicrophone(
        _epoch,
        (_captureClock.elapsedMilliseconds - pcm.length ~/ 32).clamp(
          0,
          1 << 53,
        ),
        pcm,
      ),
    );
  }

  @override
  void sendCamera(Uint8List jpeg, int width, int height) {
    if (!_continuous || !_cameraEnabled || _enabled == false) return;
    _send(
      () => AvatarWire.encodeCamera(
        _epoch,
        _captureClock.elapsedMilliseconds,
        jpeg,
        width,
        height,
      ),
    );
  }

  @override
  void setMattingEnabled(bool enabled) {
    _mattingEnabled = enabled;
    if (!_mattingControl) return;
    _send(
      () => AvatarWire.encodeControl({'type': 'matting', 'enabled': enabled}),
    );
  }

  @override
  void setCameraEnabled(bool enabled) {
    _cameraEnabled = enabled;
    if (_continuous) {
      _send(
        () => AvatarWire.encodeControl({'type': 'camera', 'enabled': enabled}),
      );
    }
  }

  @override
  void played(int epoch, int sequence) {
    if (!_continuous || epoch != _epoch || _enabled == false) return;
    _send(
      () => AvatarWire.encodeControl({
        'type': 'played',
        'epoch': epoch,
        'sequence': sequence,
      }),
    );
  }

  @override
  void interrupt(int newEpoch) {
    if (_closed || newEpoch <= _epoch) return;
    _epoch = newEpoch;
    _send(() => AvatarWire.encodeInterrupt(newEpoch));
  }

  @override
  void setAvatarEnabled(bool enabled) {
    if (_closed) return;
    _enabled = enabled;
    _send(() => AvatarWire.encodeAvatarEnabled(enabled));
  }

  void _finish(String reason, {bool notify = true}) {
    if (_closed || (_socket == null && _connecting == null)) return;
    _generation++;
    _readinessTimer?.cancel();
    _continuous = false;
    _mattingControl = false;
    _connecting = null;
    if (notify) _events.add(AvatarRelayClosed(reason));
    final socket = _socket;
    _socket = null;
    if (socket != null) unawaited(_closeSocket(socket));
  }

  Future<void> _closeSocket(WebSocket socket) async {
    try {
      await socket.close().timeout(const Duration(seconds: 3));
    } catch (_) {
      // The local terminal state must survive a failed close handshake.
    }
  }

  @override
  Future<void> reconnect() {
    if (_closed) return Future.value();
    _finish('relay_reconnecting', notify: false);
    return _connecting ??= _connect(++_generation, refresh: true);
  }

  @override
  Future<void> close() async {
    if (_closed) return;
    _finish('relay_closed');
    _closed = true;
    _generation++;
    await _events.close();
  }
}
