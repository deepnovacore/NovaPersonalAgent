import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/voice/avatar/avatar_contract.dart';
import 'package:nova_mobile/voice/avatar/avatar_wire.dart';

Uint8List packet(Map<String, Object?> header, List<int> payload) {
  final json = utf8.encode(jsonEncode(header));
  return Uint8List.fromList([
    78,
    65,
    86,
    84,
    json.length >> 8,
    json.length & 255,
    ...json,
    ...payload,
  ]);
}

void main() {
  test('audio and frame round trip with big endian framing', () {
    final chunk = AvatarAudioChunk(
      epoch: 2,
      offsetMs: 123,
      sampleRate: 24000,
      pcm: Uint8List.fromList([1, 2]),
    );
    final bytes = AvatarWire.encodeAudio(chunk);
    expect(bytes.sublist(0, 4), [78, 65, 86, 84]);
    final decoded = AvatarWire.decodeAudio(bytes);
    expect(
      [decoded.epoch, decoded.offsetMs, decoded.sampleRate],
      [2, 123, 24000],
    );
    expect(decoded.pcm, [1, 2]);
    final frame = AvatarFrame(
      epoch: 2,
      tMs: 140,
      width: 320,
      height: 640,
      jpeg: Uint8List.fromList([255, 216, 255, 217]),
    );
    final event =
        AvatarWire.decodeEvent(AvatarWire.encodeFrame(frame))
            as AvatarRelayFrame;
    expect(
      [
        event.frame.epoch,
        event.frame.tMs,
        event.frame.width,
        event.frame.height,
      ],
      [2, 140, 320, 640],
    );
    expect(event.frame.jpeg, frame.jpeg);
  });

  test('all control messages round trip and relay events decode', () {
    expect(
      AvatarWire.decodeControl(
        AvatarWire.encodeHello(token: 'lease', character: 'sample'),
      ),
      {
        'type': 'hello',
        'token': 'lease',
        'character': 'sample',
        'sample_rate': 24000,
      },
    );
    expect(AvatarWire.decodeControl(AvatarWire.encodeInterrupt(3))['epoch'], 3);
    expect(
      AvatarWire.decodeControl(
        AvatarWire.encodeAvatarEnabled(false),
      )['enabled'],
      false,
    );
    expect(AvatarWire.decodeEvent('{"type":"ready"}'), isA<AvatarRelayReady>());
    expect(
      (AvatarWire.decodeEvent('{"type":"degraded","reason":"slow"}')
              as AvatarRelayDegraded)
          .reason,
      'slow',
    );
    expect(
      (AvatarWire.decodeEvent('{"type":"closed","reason":"done"}')
              as AvatarRelayClosed)
          .reason,
      'done',
    );
  });

  test('maximum payload accepted and every truncation rejected', () {
    final frame = AvatarFrame(
      epoch: 0,
      tMs: 0,
      width: 1,
      height: 1,
      jpeg: Uint8List(AvatarWire.maxPayloadBytes),
    );
    expect(
      (AvatarWire.decodeEvent(AvatarWire.encodeFrame(frame))
              as AvatarRelayFrame)
          .frame
          .jpeg
          .length,
      AvatarWire.maxPayloadBytes,
    );
    final bytes = packet(
      {'type': 'frame', 'epoch': 0, 't_ms': 0, 'w': 1, 'h': 1},
      [1],
    );
    for (var end = 0; end < bytes.length; end++) {
      expect(
        () => AvatarWire.decodeEvent(bytes.sublist(0, end)),
        throwsFormatException,
      );
    }
  });

  test('malformed or wrong-direction controls only throw FormatException', () {
    for (final value in <Object?>[
      null,
      42,
      {},
      '',
      '[]',
      'null',
      '{',
      '{"type":"unknown"}',
      '{"type":"closed"}',
      '{"type":"degraded","reason":2}',
      '{"type":"interrupt","epoch":0}',
    ]) {
      expect(
        () => AvatarWire.decodeEvent(value),
        throwsFormatException,
        reason: '$value',
      );
    }
    for (final value in [
      '{"type":"interrupt","epoch":-1}',
      '{"type":"interrupt","epoch":1.0}',
      '{"type":"avatar","enabled":1}',
      '{"type":"hello","token":"","character":"x","sample_rate":24000}',
    ]) {
      expect(() => AvatarWire.decodeControl(value), throwsFormatException);
    }
  });

  test('binary bounds, fields, UTF8 and PCM validation', () {
    final header = <String, Object?>{
      'type': 'frame',
      'epoch': 0,
      't_ms': 0,
      'w': 1,
      'h': 1,
    };
    for (final bytes in <List<int>>[
      [],
      [78, 65, 86, 84, 0],
      [0, 65, 86, 84, 0, 0],
      [78, 65, 86, 84, 4, 1],
      [78, 65, 86, 84, 0, 2, 255, 255],
      [78, 65, 86, 84, 0, 8, 123],
      [256, 65, 86, 84, 0, 0],
      packet({...header, 'epoch': -1}, [1]),
      packet({...header, 't_ms': 1.5}, [1]),
      packet({...header, 'w': 0}, [1]),
      packet({...header}..remove('h'), [1]),
      packet(header, []),
      packet(header, List.filled(1024 * 1024 + 1, 0)),
    ]) {
      expect(() => AvatarWire.decodeEvent(bytes), throwsFormatException);
    }
    expect(
      () => AvatarWire.decodeAudio(
        packet(
          {'type': 'audio', 'epoch': 0, 'offset_ms': 0, 'rate': 24000},
          [1],
        ),
      ),
      throwsFormatException,
    );
    expect(
      () => AvatarWire.decodeAudio(
        packet(
          {'type': 'audio', 'epoch': 0, 'offset_ms': 0, 'rate': 0},
          [1, 2],
        ),
      ),
      throwsFormatException,
    );
    expect(() => AvatarWire.encodeInterrupt(-1), throwsFormatException);
    expect(
      () => AvatarWire.encodeHello(token: 'x' * 1025, character: 'sample'),
      throwsFormatException,
    );
  });
}
