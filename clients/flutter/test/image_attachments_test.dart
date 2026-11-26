import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/agent_core/image_attachments.dart';
import 'package:nova_mobile/agent_core/vision_support.dart';

Uint8List _png(int length) => Uint8List.fromList([
  0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, //
  ...List.filled(length - 8, 1),
]);
Uint8List _jpeg(int length) =>
    Uint8List.fromList([0xff, 0xd8, 0xff, ...List.filled(length - 3, 2)]);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('a picture is re-encoded as JPEG when that makes it smaller', () async {
    final png = _png(4000);
    final small = _jpeg(900);
    expect(await sendableImage(png, toJpeg: (_) async => small), same(small));
    // A larger result, or no encoder, leaves a picture that already fits alone.
    expect(
      await sendableImage(png, toJpeg: (_) async => _jpeg(5000)),
      same(png),
    );
    expect(await sendableImage(png, toJpeg: (_) async => null), same(png));
    expect(await sendableImage(png), same(png));
  });

  test('a small JPEG is sent as it is; a large one is made smaller', () async {
    final jpeg = _jpeg(4000);
    var asked = false;
    expect(
      await sendableImage(
        jpeg,
        toJpeg: (_) async {
          asked = true;
          return _jpeg(10);
        },
      ),
      same(jpeg),
    );
    expect(asked, isFalse);
    final small = _jpeg(900);
    expect(
      await sendableImage(
        _jpeg(sendableImageBytes + 1),
        toJpeg: (_) async => small,
      ),
      same(small),
    );
  });

  test(
    'bytes that are not a picture are left for the workspace to refuse',
    () async {
      final text = Uint8List.fromList('hello'.codeUnits);
      expect(
        await sendableImage(text, toJpeg: (_) async => _jpeg(9)),
        same(text),
      );
    },
  );

  test('Bailian models by name, as measured against the service', () {
    for (final model in [
      'qwen-plus',
      'qwen-plus-latest',
      'qwen-max',
      'qwen-flash',
    ]) {
      expect(
        visionSupportByName(model),
        VisionSupport.unsupported,
        reason: model,
      );
    }
    for (final model in [
      'qwen3.5-plus',
      'qwen3.5-flash',
      'qwen3.6-plus',
      'qwen3.6-flash',
      'qwen3.7-plus',
      'qwen3.7-flash',
      'qwen3-vl-plus',
    ]) {
      expect(
        visionSupportByName(model),
        VisionSupport.supported,
        reason: model,
      );
    }
  });
}
