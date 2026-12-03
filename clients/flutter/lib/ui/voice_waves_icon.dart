import 'dart:math' as math;

import 'package:flutter/material.dart';

/// The composer's voice key: three widening arcs, opening to the right,
/// inside a hairline ring. Drawn to sit with the Lucide line icons around it
/// (a 24-unit grid, 2-unit strokes, round caps).
class VoiceWavesIcon extends StatelessWidget {
  const VoiceWavesIcon({super.key, this.size = 22, required this.color});

  final double size;
  final Color color;

  @override
  Widget build(BuildContext context) => SizedBox.square(
    dimension: size,
    child: CustomPaint(painter: _VoiceWavesPainter(color)),
  );
}

class _VoiceWavesPainter extends CustomPainter {
  _VoiceWavesPainter(this.color);
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final unit = size.shortestSide / 24;
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeWidth = 2 * unit;
    final centre = size.center(Offset.zero);
    // The ring, a little lighter than the waves so they lead.
    canvas.drawCircle(
      centre,
      11 * unit - paint.strokeWidth / 2,
      Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.4 * unit,
    );
    // The waves share a centre left of the middle, so the group sits centred.
    final origin = centre.translate(-5 * unit, 0);
    const sweep = math.pi / 2.2;
    for (final radius in [2.4, 5.0, 7.6]) {
      canvas.drawArc(
        Rect.fromCircle(center: origin, radius: radius * unit),
        -sweep / 2,
        sweep,
        false,
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(_VoiceWavesPainter old) => old.color != color;
}
