import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/ui/home_tab_icons.dart';

void main() {
  test('the sun rises at six, peaks at noon and gives way to the moon', () {
    DateTime at(int hour, [int minute = 0]) =>
        DateTime(2026, 11, 25, hour, minute);
    expect(dayArc(at(6)), (position: 0.0, night: false));
    expect(dayArc(at(12)), (position: 0.5, night: false));
    expect(dayArc(at(17, 59)).position, closeTo(1, .01));
    expect(dayArc(at(18)), (position: 0.0, night: true));
    expect(dayArc(at(0)), (position: 0.5, night: true));
    expect(dayArc(at(5, 59)).position, closeTo(1, .01));
    DayArcPainter sun(DateTime time) {
      final arc = dayArc(time);
      return DayArcPainter(
        position: arc.position,
        night: arc.night,
        color: Colors.black,
      );
    }

    expect(sun(at(6)).body.dx, lessThan(12));
    expect(sun(at(12)).body.dx, closeTo(12, .01));
    expect(sun(at(12)).body.dy, lessThan(sun(at(8)).body.dy));
    expect(sun(at(17)).body.dx, greaterThan(12));
  });

  testWidgets('the sun moves while shown and leaves no timer behind', (
    tester,
  ) async {
    var now = DateTime(2026, 11, 25, 9);
    await tester.pumpWidget(
      Center(
        child: DayArcIcon(color: Colors.black, now: () => now),
      ),
    );
    double position() =>
        (tester
                    .widget<CustomPaint>(
                      find.descendant(
                        of: find.byType(DayArcIcon),
                        matching: find.byType(CustomPaint),
                      ),
                    )
                    .painter!
                as DayArcPainter)
            .position;
    expect(position(), .25);
    now = DateTime(2026, 11, 25, 12);
    await tester.pump(const Duration(minutes: 10));
    expect(position(), .5);
    // Away: no ticking. Back: current at once.
    tester.binding
      ..handleAppLifecycleStateChanged(AppLifecycleState.inactive)
      ..handleAppLifecycleStateChanged(AppLifecycleState.hidden)
      ..handleAppLifecycleStateChanged(AppLifecycleState.paused);
    now = DateTime(2026, 11, 25, 15);
    tester.binding
      ..handleAppLifecycleStateChanged(AppLifecycleState.hidden)
      ..handleAppLifecycleStateChanged(AppLifecycleState.inactive)
      ..handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(position(), .75);
    // The binding fails the test on a timer that outlives the icon.
    await tester.pumpWidget(const SizedBox());
  });
}
