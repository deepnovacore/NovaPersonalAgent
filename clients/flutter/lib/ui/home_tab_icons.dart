import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'home_tab_bar.dart';

/// Where the sun or the moon stands on its arc: 0 rises at the left end of the
/// horizon, 1 sets at the right. The sun has the arc from 6:00 to 18:00.
({double position, bool night}) dayArc(DateTime time) {
  final hour = time.hour + time.minute / 60;
  final night = hour < 6 || hour >= 18;
  return (position: ((hour + (night ? 6 : -6)) % 24) / 12, night: night);
}

/// One glyph of the bottom bar, all drawn with the same pen on a 24 pt grid.
/// [fill] runs from outline (0) to solid (1).
class HomeTabIcon extends StatelessWidget {
  const HomeTabIcon(
    this.tab, {
    super.key,
    required this.color,
    this.size = 27,
    this.fill = 0,
  });
  final HomeTab tab;
  final Color color;
  final double size, fill;

  @override
  Widget build(BuildContext context) => tab == HomeTab.timeline
      ? DayArcIcon(color: color, size: size, fill: fill)
      : CustomPaint(
          size: Size.square(size),
          painter: _TabPainter(tab, color, fill),
        );
}

/// The timeline's glyph: today's sun, or moon, where it stands right now.
class DayArcIcon extends StatefulWidget {
  const DayArcIcon({
    super.key,
    required this.color,
    this.size = 27,
    this.fill = 0,
    this.now = DateTime.now,
  });
  final Color color;
  final double size, fill;
  final DateTime Function() now;

  @override
  State<DayArcIcon> createState() => _DayArcIconState();
}

class _DayArcIconState extends State<DayArcIcon> with WidgetsBindingObserver {
  Timer? _tick;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _start();
  }

  void _start() {
    _tick?.cancel();
    _tick = Timer.periodic(const Duration(minutes: 10), (_) => setState(() {}));
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _start();
      setState(() {});
    } else {
      _tick?.cancel();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _tick?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final arc = dayArc(widget.now());
    return CustomPaint(
      size: Size.square(widget.size),
      painter: DayArcPainter(
        position: arc.position,
        night: arc.night,
        color: widget.color,
        fill: widget.fill,
      ),
    );
  }
}

Paint _pen(Color color) => Paint()
  ..color = color
  ..style = PaintingStyle.stroke
  ..strokeWidth = 1.7
  ..strokeCap = StrokeCap.round
  ..strokeJoin = StrokeJoin.round;

void _shape(Canvas canvas, Path path, Color color, double fill) {
  if (fill > 0) {
    canvas.drawPath(
      path,
      Paint()..color = color.withValues(alpha: color.a * fill),
    );
  }
  canvas.drawPath(path, _pen(color));
}

class DayArcPainter extends CustomPainter {
  const DayArcPainter({
    required this.position,
    required this.night,
    required this.color,
    this.fill = 0,
  });
  final double position, fill;
  final bool night;
  final Color color;

  static const _centre = Offset(12, 15), _radius = 8.0;

  /// A crescent needs more room than a disc to read at this size.
  double get _body => night ? 3.7 : 2.9;

  /// Centre of the sun or moon on the 24 pt grid.
  Offset get body {
    final angle = math.pi * (1 + position);
    return _centre + Offset(math.cos(angle), math.sin(angle)) * _radius;
  }

  @override
  void paint(Canvas canvas, Size size) {
    canvas.scale(size.width / 24);
    final pen = _pen(color);
    canvas.drawLine(const Offset(2.4, 19.6), const Offset(21.6, 19.6), pen);
    // The arc gives way around the body instead of running through it.
    final gap = (_body + 2.8) / _radius;
    final at = math.pi * position,
        rect = Rect.fromCircle(center: _centre, radius: _radius);
    if (at > gap + .3) canvas.drawArc(rect, math.pi, at - gap, false, pen);
    if (math.pi - at > gap + .3) {
      canvas.drawArc(rect, math.pi + at + gap, math.pi - at - gap, false, pen);
    }
    final disc = Path()..addOval(Rect.fromCircle(center: body, radius: _body));
    _shape(
      canvas,
      night
          ? Path.combine(
              PathOperation.difference,
              disc,
              Path()..addOval(
                Rect.fromCircle(
                  center: body + const Offset(2.1, -1.5),
                  radius: 3.1,
                ),
              ),
            )
          : disc,
      color,
      fill,
    );
  }

  @override
  bool shouldRepaint(DayArcPainter old) =>
      old.position != position ||
      old.night != night ||
      old.color != color ||
      old.fill != fill;
}

class _TabPainter extends CustomPainter {
  const _TabPainter(this.tab, this.color, this.fill);
  final HomeTab tab;
  final Color color;
  final double fill;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.scale(size.width / 24);
    switch (tab) {
      case HomeTab.tasks:
        const front = Rect.fromLTRB(3.5, 8.5, 16, 20.5);
        canvas
          ..save()
          ..clipPath(
            Path()
              ..fillType = PathFillType.evenOdd
              ..addRect(const Rect.fromLTRB(0, 0, 24, 24))
              ..addRRect(
                RRect.fromRectAndRadius(
                  front.inflate(2.2),
                  const Radius.circular(5),
                ),
              ),
          )
          ..drawRRect(
            RRect.fromRectAndRadius(
              const Rect.fromLTRB(8, 3.5, 20.5, 15.5),
              const Radius.circular(3.4),
            ),
            _pen(color),
          )
          ..restore();
        _shape(
          canvas,
          Path()..addRRect(
            RRect.fromRectAndRadius(front, const Radius.circular(3.4)),
          ),
          color,
          fill,
        );
      case HomeTab.goals:
        _shape(
          canvas,
          Path()
            ..moveTo(2.8, 20)
            ..lineTo(9.6, 11.4)
            ..quadraticBezierTo(11, 9.9, 12.4, 11.4)
            ..lineTo(14.8, 14.5)
            ..lineTo(16, 13.2)
            ..quadraticBezierTo(17, 12.3, 17.9, 13.4)
            ..lineTo(21.4, 20)
            ..close(),
          color,
          fill,
        );
        canvas.drawLine(
          const Offset(11, 10.4),
          const Offset(11, 3.2),
          _pen(color),
        );
        _shape(
          canvas,
          Path()
            ..moveTo(11, 3.2)
            ..lineTo(16.6, 5)
            ..lineTo(11, 6.9)
            ..close(),
          color,
          fill,
        );
      case HomeTab.me:
        // A round head over an open arc of shoulders (board ui-polish-1209);
        // selected, the arc fills down to its base.
        _shape(
          canvas,
          Path()
            ..addOval(Rect.fromCircle(center: const Offset(12, 8), radius: 4)),
          color,
          fill,
        );
        final shoulders = Path()
          ..moveTo(4.5, 20.5)
          ..cubicTo(5.1, 16.8, 8.2, 14.5, 12, 14.5)
          ..cubicTo(15.8, 14.5, 18.9, 16.8, 19.5, 20.5);
        if (fill > 0) {
          canvas.drawPath(
            Path.from(shoulders)..close(),
            Paint()..color = color.withValues(alpha: color.a * fill),
          );
        }
        canvas.drawPath(shoulders, _pen(color));
      case HomeTab.chat:
        // A speech bubble with NearSide's star inside it. The layer keeps the
        // knockout below from cutting through whatever is under the bar.
        canvas.saveLayer(const Rect.fromLTRB(0, 0, 24, 24), Paint());
        _shape(
          canvas,
          Path()
            ..moveTo(7.6, 4)
            ..lineTo(16.4, 4)
            ..quadraticBezierTo(20.6, 4, 20.6, 8.2)
            ..lineTo(20.6, 12.6)
            ..quadraticBezierTo(20.6, 16.8, 16.4, 16.8)
            ..lineTo(11.4, 16.8)
            ..lineTo(7.2, 20.2)
            ..lineTo(7.4, 16.8)
            ..quadraticBezierTo(3.4, 16.4, 3.4, 12.6)
            ..lineTo(3.4, 8.2)
            ..quadraticBezierTo(3.4, 4, 7.6, 4)
            ..close(),
          color,
          fill,
        );
        final star = Path()
          ..moveTo(12, 7.2)
          ..quadraticBezierTo(12.5, 9.9, 15.2, 10.4)
          ..quadraticBezierTo(12.5, 10.9, 12, 13.6)
          ..quadraticBezierTo(11.5, 10.9, 8.8, 10.4)
          ..quadraticBezierTo(11.5, 9.9, 12, 7.2)
          ..close();
        if (fill > .5) {
          // Knocked out of the solid bubble, so the star still reads.
          canvas.drawPath(
            star,
            Paint()
              ..color = Colors.white.withValues(alpha: (fill - .5) * 2)
              ..blendMode = BlendMode.dstOut,
          );
        }
        canvas.drawPath(
          star,
          Paint()..color = color.withValues(alpha: color.a * (1 - fill)),
        );
        canvas.restore();
      case HomeTab.timeline:
        break;
    }
  }

  @override
  bool shouldRepaint(_TabPainter old) =>
      old.tab != tab || old.color != color || old.fill != fill;
}
