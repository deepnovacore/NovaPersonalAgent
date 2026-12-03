import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/voice/avatar/avatar_contract.dart';
import 'package:nova_mobile/voice/avatar/avatar_wire.dart';

import 'avatar_wire_test.dart' show packet;

void main() {
  test('foreground and alpha share one frame identity and exact split', () {
    final frame = AvatarFrame(
      epoch: 8,
      tMs: 40,
      width: 2,
      height: 2,
      sequence: 3,
      jpeg: Uint8List.fromList([1, 2, 3]),
      alphaPng: Uint8List.fromList([4, 5]),
    );
    final decoded =
        (AvatarWire.decodeEvent(AvatarWire.encodeFrame(frame))
                as AvatarRelayFrame)
            .frame;
    expect(decoded.jpeg, [1, 2, 3]);
    expect(decoded.alphaPng, [4, 5]);
    expect([decoded.epoch, decoded.sequence], [8, 3]);
    expect(
      (AvatarWire.decodeEvent('{"type":"ready","alpha":true}')
              as AvatarRelayReady)
          .alpha,
      isTrue,
    );
  });

  test('missing, overlapping or invalid alpha lengths reject the packet', () {
    for (final fields in [
      {'rgb_bytes': 2},
      {'alpha_bytes': 2},
      {'rgb_bytes': 0, 'alpha_bytes': 4},
      {'rgb_bytes': 2, 'alpha_bytes': 1},
      {'rgb_bytes': true, 'alpha_bytes': 3},
      {'rgb_bytes': 2, 'alpha_bytes': -1},
    ]) {
      expect(
        () => AvatarWire.decodeEvent(
          packet(
            {'type': 'frame', 'epoch': 0, 't_ms': 0, 'w': 2, 'h': 2, ...fields},
            [1, 2, 3, 4],
          ),
        ),
        throwsFormatException,
      );
    }
    expect(
      () => AvatarWire.decodeEvent('{"type":"ready","alpha":1}'),
      throwsFormatException,
    );
  });
}
