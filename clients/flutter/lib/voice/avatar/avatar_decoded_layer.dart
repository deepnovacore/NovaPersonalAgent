// One completed foreground/mask pair survives pending decodes.
import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import 'avatar_contract.dart';

class AvatarDecodedFrame {
  AvatarDecodedFrame(this.frame, this.foreground, this.mask);
  final AvatarFrame frame;
  final ui.Image foreground;
  final ui.Image? mask;

  void dispose() {
    foreground.dispose();
    mask?.dispose();
  }
}

Future<ui.Image> _image(Uint8List bytes, {AvatarFrame? expected}) async {
  final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
  try {
    final descriptor = await ui.ImageDescriptor.encoded(buffer);
    try {
      if (expected != null &&
          (descriptor.width != expected.width ||
              descriptor.height != expected.height ||
              descriptor.width > 2048 ||
              descriptor.height > 2048)) {
        throw const FormatException('Invalid alpha frame dimensions');
      }
      final codec = await descriptor.instantiateCodec();
      try {
        return (await codec.getNextFrame()).image;
      } finally {
        codec.dispose();
      }
    } finally {
      descriptor.dispose();
    }
  } finally {
    buffer.dispose();
  }
}

Future<AvatarDecodedFrame> _decode(AvatarFrame frame) async {
  final foreground = await _image(
    frame.jpeg,
    expected: frame.alphaPng == null ? null : frame,
  );
  ui.Image? mask;
  try {
    if (frame.alphaPng != null) {
      mask = await _image(frame.alphaPng!, expected: frame);
      if (foreground.width != frame.width ||
          foreground.height != frame.height ||
          mask.width != foreground.width ||
          mask.height != foreground.height) {
        throw const FormatException('Foreground and alpha dimensions differ');
      }
    }
    return AvatarDecodedFrame(frame, foreground, mask);
  } catch (_) {
    foreground.dispose();
    mask?.dispose();
    rethrow;
  }
}

class AvatarFrameDecoder extends ChangeNotifier {
  AvatarFrameDecoder({
    Future<AvatarDecodedFrame> Function(AvatarFrame)? decode,
    int Function()? clock,
    void Function(String line)? log,
  }) : _decodeFrame = decode ?? _decode,
       _log = log ?? debugPrint {
    final stopwatch = Stopwatch()..start();
    _clock = clock ?? () => stopwatch.elapsedMilliseconds;
    _lastLogAt = _clock();
  }
  final Future<AvatarDecodedFrame> Function(AvatarFrame) _decodeFrame;
  late final int Function() _clock;
  final void Function(String line) _log;
  AvatarDecodedFrame? _value;
  AvatarDecodedFrame? get value => _value;
  AvatarFrame? _pending;
  int _generation = 0;
  int? _epoch;
  bool _busy = false, _disposed = false;
  int _submitted = 0, _decoded = 0, _coalesced = 0, _stale = 0, _failures = 0;
  int _attempts = 0, _decodeMs = 0, _maxDecodeMs = 0;
  late int _lastLogAt;

  void submit(AvatarFrame? frame) {
    if (_disposed) return;
    if (frame != null) _submitted++;
    if (_pending != null) _coalesced++;
    if (frame == null || frame.epoch != _epoch) {
      _generation++;
      _epoch = frame?.epoch;
    }
    _pending = frame;
    if (!_busy && frame != null) unawaited(_drain());
    _report();
  }

  void _report() {
    final now = _clock();
    if (_disposed || now - _lastLogAt < 5000) return;
    _lastLogAt = now;
    final average = _attempts == 0 ? 0.0 : _decodeMs / _attempts;
    // Decoded counts published image pairs; raster presentation is not measured.
    _log(
      '[NovaAvatar] decoder submitted=$_submitted decoded=$_decoded coalesced=$_coalesced stale=$_stale failures=$_failures avg_decode_ms=${average.toStringAsFixed(1)} max_decode_ms=$_maxDecodeMs',
    );
  }

  Future<void> _drain() async {
    _busy = true;
    while (_pending != null && !_disposed) {
      final frame = _pending!;
      final generation = _generation;
      _pending = null;
      final started = _clock();
      try {
        final result = await _decodeFrame(frame);
        if (_disposed || generation != _generation) {
          _stale++;
          result.dispose();
          continue;
        }
        final old = _value;
        _value = result;
        _decoded++;
        notifyListeners();
        old?.dispose();
      } catch (_) {
        _failures++;
        // Corrupt images keep the last complete pair, never a half-decoded frame.
      } finally {
        final elapsed = _clock() - started;
        _attempts++;
        _decodeMs += elapsed;
        if (elapsed > _maxDecodeMs) _maxDecodeMs = elapsed;
        _report();
      }
    }
    _busy = false;
  }

  @override
  void dispose() {
    _disposed = true;
    _pending = null;
    _value?.dispose();
    _value = null;
    super.dispose();
  }
}

class AvatarDecodedLayer extends StatefulWidget {
  const AvatarDecodedLayer({super.key, required this.frame, this.onDecoded});
  final AvatarFrame? frame;
  final ValueChanged<AvatarFrame>? onDecoded;

  @override
  State<AvatarDecodedLayer> createState() => _AvatarDecodedLayerState();
}

class _AvatarDecodedLayerState extends State<AvatarDecodedLayer> {
  final _decoder = AvatarFrameDecoder();

  @override
  void initState() {
    super.initState();
    _decoder.addListener(_changed);
    _decoder.submit(widget.frame);
  }

  void _changed() {
    if (mounted) {
      widget.onDecoded?.call(_decoder.value!.frame);
      setState(() {});
    }
  }

  @override
  void didUpdateWidget(covariant AvatarDecodedLayer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.frame != widget.frame) _decoder.submit(widget.frame);
  }

  @override
  void dispose() {
    _decoder.removeListener(_changed);
    _decoder.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final decoded = _decoder.value;
    if (decoded == null ||
        (decoded.mask == null && decoded.frame.mediaMs == null)) {
      return RawImage(
        key: const ValueKey('avatar-frame'),
        image: decoded?.foreground,
        fit: BoxFit.cover,
      );
    }
    return CustomPaint(
      key: const ValueKey('avatar-frame'),
      painter: _AlphaPainter(decoded),
      size: Size.infinite,
    );
  }
}

class _AlphaPainter extends CustomPainter {
  _AlphaPainter(this.frame);
  final AvatarDecodedFrame frame;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final source = Rect.fromLTWH(
      0,
      0,
      frame.foreground.width.toDouble(),
      frame.foreground.height.toDouble(),
    );
    canvas.saveLayer(rect, Paint());
    canvas.drawImageRect(
      frame.foreground,
      source,
      rect,
      Paint()..filterQuality = FilterQuality.low,
    );
    if (frame.mask != null) {
      canvas.drawImageRect(
        frame.mask!,
        source,
        rect,
        Paint()
          ..blendMode = BlendMode.dstIn
          ..filterQuality = FilterQuality.low,
      );
    } else {
      // The generator reserves 20px; feather only the outer 2%, never the hair.
      const colors = [
        Color(0x00FFFFFF),
        Color(0xFFFFFFFF),
        Color(0xFFFFFFFF),
        Color(0x00FFFFFF),
      ];
      const stops = [0.0, .02, .98, 1.0];
      for (final end in [Offset(size.width, 0), Offset(0, size.height)]) {
        canvas.drawRect(
          rect,
          Paint()
            ..blendMode = BlendMode.dstIn
            ..shader = ui.Gradient.linear(Offset.zero, end, colors, stops),
        );
      }
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_AlphaPainter oldDelegate) => oldDelegate.frame != frame;
}
