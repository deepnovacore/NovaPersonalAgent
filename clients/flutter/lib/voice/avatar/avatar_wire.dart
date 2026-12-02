// NAVT WebSocket codec.
import 'dart:convert';
import 'dart:typed_data';

import 'avatar_contract.dart';

abstract final class AvatarWire {
  static const maxHeaderBytes = 1024;
  static const maxPayloadBytes = 1024 * 1024;

  static String encodeHello({
    required String token,
    required String character,
    int sampleRate = 24000,
    bool continuous = false,
    bool alpha = false,
  }) => encodeControl({
    'type': 'hello',
    'token': token,
    'character': character,
    'sample_rate': sampleRate,
    if (continuous) 'continuous': true,
    if (alpha) 'alpha': true,
  });
  static String encodeInterrupt(int epoch) =>
      encodeControl({'type': 'interrupt', 'epoch': epoch});
  static String encodeAvatarEnabled(bool enabled) =>
      encodeControl({'type': 'avatar', 'enabled': enabled});

  static String encodeControl(Map<String, Object?> message) {
    _validateControl(message);
    final result = jsonEncode(message);
    _check(utf8.encode(result).length <= maxHeaderBytes, 'Control too large');
    return result;
  }

  static Map<String, Object?> decodeControl(String text) {
    _check(
      text.length <= maxHeaderBytes &&
          utf8.encode(text).length <= maxHeaderBytes,
      'Control too large',
    );
    final message = _jsonObject(text);
    _validateControl(message);
    return message;
  }

  static Uint8List encodeAudio(AvatarAudioChunk chunk) => _encode({
    'type': 'audio',
    'epoch': chunk.epoch,
    'offset_ms': chunk.offsetMs,
    'rate': chunk.sampleRate,
  }, chunk.pcm);
  static Uint8List encodeFrame(AvatarFrame frame) => _encode(
    {
      'type': 'frame',
      'epoch': frame.epoch,
      't_ms': frame.tMs,
      'w': frame.width,
      'h': frame.height,
      if (frame.mediaMs != null) 'media_ms': frame.mediaMs,
      if (frame.sequence != null) 'sequence': frame.sequence,
      if (frame.mode != null) 'mode': frame.mode,
      if (frame.audioEndMs != null) 'audio_end_ms': frame.audioEndMs,
      if (frame.alphaPng != null) 'rgb_bytes': frame.jpeg.length,
      if (frame.alphaPng != null) 'alpha_bytes': frame.alphaPng!.length,
    },
    frame.alphaPng == null
        ? frame.jpeg
        : Uint8List.fromList([...frame.jpeg, ...frame.alphaPng!]),
  );

  static Uint8List encodeMicrophone(int epoch, int offsetMs, Uint8List pcm) =>
      _encode({
        'type': 'microphone',
        'epoch': epoch,
        'offset_ms': offsetMs,
        'rate': 16000,
      }, pcm);
  static Uint8List encodeCamera(
    int epoch,
    int offsetMs,
    Uint8List jpeg,
    int width,
    int height,
  ) => _encode({
    'type': 'camera',
    'epoch': epoch,
    'offset_ms': offsetMs,
    'w': width,
    'h': height,
  }, jpeg);

  static AvatarAudioChunk decodeAudio(List<int> bytes) {
    final (header, payload) = _decode(bytes);
    _check(header['type'] == 'audio', 'Expected audio');
    return AvatarAudioChunk(
      epoch: header['epoch'] as int,
      offsetMs: header['offset_ms'] as int,
      sampleRate: header['rate'] as int,
      pcm: payload,
    );
  }

  static AvatarRelayEvent decodeEvent(Object? message) {
    if (message is String) {
      final control = decodeControl(message);
      return switch (control['type']) {
        'ready' => AvatarRelayReady(
          continuous: control['continuous'] == true,
          alpha: control['alpha'] == true,
          mattingControl: control['matting_control'] == true,
          character: switch (control['character']) {
            final String id when id.length <= 64 => id,
            _ => null,
          },
        ),
        'matting_state' => AvatarRelayMatting(
          AvatarMattingState(
            available: control['available'] as bool,
            enabled: control['enabled'] as bool,
            ready: control['ready'] as bool,
          ),
        ),
        'degraded' => AvatarRelayDegraded(control['reason'] as String),
        'closed' => AvatarRelayClosed(control['reason'] as String),
        _ => throw const FormatException('Expected relay control'),
      };
    }
    _check(message is List<int>, 'Expected text or bytes');
    final (header, payload) = _decode(message as List<int>);
    _check(header['type'] == 'frame', 'Expected frame');
    return AvatarRelayFrame(
      AvatarFrame(
        epoch: header['epoch'] as int,
        tMs: header['t_ms'] as int,
        width: header['w'] as int,
        height: header['h'] as int,
        mediaMs: header['media_ms'] as int?,
        sequence: header['sequence'] as int?,
        mode: header['mode'] as String?,
        audioEndMs: header['audio_end_ms'] as int?,
        jpeg: header['rgb_bytes'] == null
            ? payload
            : Uint8List.sublistView(payload, 0, header['rgb_bytes'] as int),
        alphaPng: header['rgb_bytes'] == null
            ? null
            : Uint8List.sublistView(payload, header['rgb_bytes'] as int),
      ),
    );
  }

  static Map<String, Object?> _jsonObject(String text) {
    final decoded = jsonDecode(text);
    _check(decoded is Map<String, dynamic>, 'Expected JSON object');
    return Map<String, Object?>.from(decoded as Map<String, dynamic>);
  }

  static void _validateControl(Map<String, Object?> message) {
    for (final capability in ['continuous', 'alpha', 'matting_control']) {
      if (message.containsKey(capability)) {
        _check(message[capability] is bool, 'Invalid capability');
      }
    }
    switch (message['type']) {
      case 'hello':
        if (message.containsKey('continuous')) {
          _check(message['continuous'] is bool, 'Invalid capability');
        }
        _string(message, 'token');
        _string(message, 'character');
        _check(
          message['sample_rate'] is int && message['sample_rate'] == 24000,
          'Invalid sample rate',
        );
      case 'played':
        _integer(message, 'epoch');
        _integer(message, 'sequence');
      case 'matting_state':
        for (final key in ['available', 'enabled', 'ready']) {
          _check(message[key] is bool, 'Invalid matting state');
        }
      case 'matting':
        _check(message['enabled'] is bool, 'Invalid matting enabled');
      case 'camera':
        _check(message['enabled'] is bool, 'Invalid camera enabled');
      case 'interrupt':
        _integer(message, 'epoch');
      case 'avatar':
        _check(message['enabled'] is bool, 'Invalid enabled');
      case 'ready':
        if (message.containsKey('continuous')) {
          _check(message['continuous'] is bool, 'Invalid capability');
        }
        break;
      case 'degraded':
      case 'closed':
        _string(message, 'reason');
      default:
        throw const FormatException('Unknown control type');
    }
  }

  static void _validateMedia(Map<String, Object?> header, int length) {
    _check(length > 0 && length <= maxPayloadBytes, 'Invalid payload length');
    _integer(header, 'epoch');
    switch (header['type']) {
      case 'microphone':
        _integer(header, 'offset_ms');
        _check(header['rate'] == 16000 && length.isEven, 'Invalid microphone');
      case 'camera':
        _integer(header, 'offset_ms');
        _integer(header, 'w', minimum: 1);
        _integer(header, 'h', minimum: 1);
        _check(
          (header['w'] as int) <= 512 && (header['h'] as int) <= 512,
          'Camera too large',
        );
      case 'audio':
        _integer(header, 'offset_ms');
        _check(
          header['rate'] is int && header['rate'] == 24000,
          'Invalid sample rate',
        );
        _check(length.isEven, 'PCM16 requires whole samples');
      case 'frame':
        _integer(header, 't_ms');
        _integer(header, 'w', minimum: 1);
        _integer(header, 'h', minimum: 1);
        _check(
          (header['w'] as int) <= 16384 && (header['h'] as int) <= 16384,
          'Frame too large',
        );
        if (header.containsKey('rgb_bytes') ||
            header.containsKey('alpha_bytes')) {
          _check(
            (header['w'] as int) <= 2048 && (header['h'] as int) <= 2048,
            'Alpha frame too large',
          );
          _integer(header, 'rgb_bytes', minimum: 1);
          _integer(header, 'alpha_bytes', minimum: 1);
          _check(
            (header['rgb_bytes'] as int) + (header['alpha_bytes'] as int) ==
                length,
            'Invalid alpha split',
          );
        }
        for (final key in ['media_ms', 'sequence', 'audio_end_ms']) {
          if (header.containsKey(key)) _integer(header, key);
        }
        if (header.containsKey('mode')) {
          _check(
            header['mode'] == 'listening' || header['mode'] == 'speaking',
            'Invalid mode',
          );
        }
      default:
        throw const FormatException('Unknown media type');
    }
  }

  static Uint8List _encode(Map<String, Object?> header, Uint8List payload) {
    _validateMedia(header, payload.length);
    final encoded = utf8.encode(jsonEncode(header));
    _check(encoded.length <= maxHeaderBytes, 'Header too large');
    return Uint8List.fromList([
      78,
      65,
      86,
      84,
      encoded.length >> 8,
      encoded.length & 255,
      ...encoded,
      ...payload,
    ]);
  }

  static (Map<String, Object?>, Uint8List) _decode(List<int> bytes) {
    _check(
      bytes.length >= 6 && bytes.length <= 6 + maxHeaderBytes + maxPayloadBytes,
      'Invalid packet length',
    );
    _check(bytes.every((byte) => byte >= 0 && byte <= 255), 'Invalid byte');
    _check(
      bytes[0] == 78 && bytes[1] == 65 && bytes[2] == 86 && bytes[3] == 84,
      'Invalid magic',
    );
    final length = (bytes[4] << 8) | bytes[5];
    _check(
      length > 0 && length <= maxHeaderBytes && bytes.length >= 6 + length,
      'Invalid header length',
    );
    final header = _jsonObject(utf8.decode(bytes.sublist(6, 6 + length)));
    _validateMedia(header, bytes.length - 6 - length);
    return (header, Uint8List.fromList(bytes.sublist(6 + length)));
  }

  static void _integer(
    Map<String, Object?> value,
    String key, {
    int minimum = 0,
  }) => _check(
    value[key] is int && (value[key] as int) >= minimum,
    'Invalid $key',
  );
  static void _string(Map<String, Object?> value, String key) => _check(
    value[key] is String && (value[key] as String).isNotEmpty,
    'Invalid $key',
  );
  static void _check(bool valid, String reason) {
    if (!valid) throw FormatException(reason);
  }
}
