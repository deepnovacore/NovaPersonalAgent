import 'dart:convert';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/ui/pet_clip.dart';

/// Three 4x4 frames, 100 ms each.
final _gif = base64Decode(
  'R0lGODlhBAAEAIEAAP8AAAAAAAAAAAAAACH/C05FVFNDQVBFMi4wAwEAAAAh+QQACgAAAC'
  'wAAAAABAAEAAAICQABCBxIsCCAgAAh+QQBCgABACwAAAAABAAEAIEAgAAAAAAAAAAAAAAI'
  'CQABCBxIsCCAgAAh+QQBCgABACwAAAAABAAEAIEAAP8AAAAAAAAAAAAICQABCBxIsCCAgA'
  'A7',
);

void _serve(WidgetTester tester, Uint8List? Function(String key) clip) {
  final messenger = tester.binding.defaultBinaryMessenger;
  messenger.setMockMessageHandler('flutter/assets', (message) async {
    final key = utf8.decode(
      message!.buffer.asUint8List(message.offsetInBytes, message.lengthInBytes),
    );
    final bytes = clip(key);
    return bytes?.buffer.asByteData(bytes.offsetInBytes, bytes.lengthInBytes);
  });
  addTearDown(() => messenger.setMockMessageHandler('flutter/assets', null));
}

/// Gives the engine real time to decode without moving the fake clock.
Future<void> _decode(WidgetTester tester) async {
  await tester.runAsync(
    () => Future<void>.delayed(const Duration(milliseconds: 15)),
  );
  await tester.pump();
}

/// Waits, in real time, for what the decoder should bring about.
Future<void> _until(WidgetTester tester, bool Function() ready) async {
  for (var i = 0; i < 300 && !ready(); i++) {
    await _decode(tester);
  }
  expect(ready(), isTrue, reason: 'the decoder never got there');
}

/// Lets a frame that could still arrive arrive, then plays one frame's time.
Future<void> _turn(WidgetTester tester) async {
  for (var i = 0; i < 3; i++) {
    await _decode(tester);
  }
  await tester.pump(const Duration(milliseconds: 100));
}

/// Plays frames until the one on screen is no longer [held].
Future<void> _past(WidgetTester tester, ui.Image? held) async {
  await tester.pump(const Duration(milliseconds: 100));
  await _until(tester, () => _frame(tester) != held);
}

ui.Image? _frame(WidgetTester tester) {
  final raw = find.byType(RawImage);
  return raw.evaluate().isEmpty ? null : tester.widget<RawImage>(raw).image;
}

bool _decoding(WidgetTester tester) =>
    (tester.state(find.byType(PetClip)) as dynamic).decoding as bool;

Widget _host(Widget child) =>
    Directionality(textDirection: TextDirection.ltr, child: child);

void main() {
  testWidgets('a single play frees the decoder, holds its last frame, then '
      'ends once', (tester) async {
    _serve(tester, (_) => _gif);
    var done = 0;
    await tester.pumpWidget(
      _host(
        PetClip(
          asset: 'clip',
          loop: false,
          placeholder: const Text('still'),
          onDone: () => done++,
        ),
      ),
    );
    expect(find.text('still'), findsOneWidget);
    await _until(tester, () => _frame(tester) != null);
    expect(_decoding(tester), isTrue);
    await _past(tester, _frame(tester));
    await _past(tester, _frame(tester));
    expect(_decoding(tester), isFalse);
    expect(done, 0);
    await tester.pump(const Duration(milliseconds: 99));
    expect(done, 0);
    await tester.pump(const Duration(milliseconds: 1));
    expect(done, 1);
    await _turn(tester);
    await _turn(tester);
    expect(done, 1);
    expect(_frame(tester), isNotNull);
  });

  testWidgets('a clip that cannot be decoded falls back to the placeholder', (
    tester,
  ) async {
    _serve(
      tester,
      (key) => key == 'good' ? _gif : Uint8List.fromList([1, 2, 3]),
    );
    Widget clip(String asset) =>
        _host(PetClip(asset: asset, placeholder: const Text('still')));
    await tester.pumpWidget(clip('good'));
    await _until(tester, () => _frame(tester) != null);
    await tester.pumpWidget(clip('bad'));
    await _until(tester, () => _frame(tester) == null);
    expect(find.text('still'), findsOneWidget);
    expect(_decoding(tester), isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets('frames stop under a disabled TickerMode and resume after it', (
    tester,
  ) async {
    _serve(tester, (_) => _gif);
    Widget clip(bool enabled) => _host(
      TickerMode(
        enabled: enabled,
        child: const PetClip(asset: 'clip', placeholder: Text('still')),
      ),
    );
    await tester.pumpWidget(clip(true));
    await _until(tester, () => _frame(tester) != null);
    final held = _frame(tester);
    await tester.pumpWidget(clip(false));
    for (var i = 0; i < 4; i++) {
      await _turn(tester);
      expect(_frame(tester), same(held));
    }
    await tester.pumpWidget(clip(true));
    await _past(tester, held);
  });

  testWidgets(
    'a frame still decoding when the clip is paused waits for resume',
    (tester) async {
      _serve(tester, (_) => _gif);
      Widget clip(bool enabled) => _host(
        TickerMode(
          enabled: enabled,
          child: const PetClip(asset: 'clip', placeholder: Text('still')),
        ),
      );
      await tester.pumpWidget(clip(true));
      await _until(tester, () => _frame(tester) != null);
      final held = _frame(tester);
      // The next decode starts here and can only finish in real time.
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pumpWidget(clip(false));
      for (var i = 0; i < 4; i++) {
        await _turn(tester);
        expect(_frame(tester), same(held));
      }
      await tester.pumpWidget(clip(true));
      await _past(tester, held);
    },
  );

  testWidgets('frames stop while the app is not in the foreground', (
    tester,
  ) async {
    _serve(tester, (_) => _gif);
    addTearDown(
      () => tester.binding.handleAppLifecycleStateChanged(
        AppLifecycleState.resumed,
      ),
    );
    await tester.pumpWidget(
      _host(const PetClip(asset: 'clip', placeholder: Text('still'))),
    );
    await _until(tester, () => _frame(tester) != null);
    final held = _frame(tester);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    for (var i = 0; i < 4; i++) {
      await _turn(tester);
      expect(_frame(tester), same(held));
    }
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await _past(tester, held);
  });
}
