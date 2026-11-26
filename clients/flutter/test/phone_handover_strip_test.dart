import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/agent/phone_channel.dart';
import 'package:nova_mobile/agent/phone_run.dart';
import 'package:nova_mobile/ui/browser_confirm_strip.dart';
import 'support/fake_phone_channel.dart';

void main() {
  Future<(FakePhoneChannel, PhoneRunTracker)> pump(WidgetTester tester) async {
    final channel = FakePhoneChannel();
    final tracker = PhoneRunTracker(channel)..start();
    addTearDown(tracker.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: PhoneHandoverStrip(tracker: tracker)),
      ),
    );
    return (channel, tracker);
  }

  Future<void> emit(
    WidgetTester tester,
    FakePhoneChannel channel,
    PhoneEvent event,
  ) async {
    channel.emit(event);
    await tester.runAsync(pumpEventQueue);
    await tester.pump();
  }

  final strip = find.byKey(const ValueKey('phone-handover-strip'));

  testWidgets('shows only while the run waits for the user', (tester) async {
    final (channel, _) = await pump(tester);
    expect(strip, findsNothing);
    await emit(tester, channel, stepEvent());
    expect(strip, findsNothing);
    await emit(
      tester,
      channel,
      const PhoneTakeoverEvent(
        taskId: 't1',
        state: TakeoverState.requested,
        byModel: true,
        reason: '需要登录后才能继续',
      ),
    );
    expect(strip, findsOneWidget);
    expect(find.text('Nova 在等你：需要登录后才能继续'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('phone-handover-take-over')));
    expect(channel.calls.where((c) => c.startsWith('takeover:')), hasLength(1));
    await emit(tester, channel, takeoverEvent(TakeoverState.active));
    expect(find.textContaining('现在在你的屏幕上'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('phone-handover-done')));
    expect(channel.calls.where((c) => c.startsWith('handBack:')), hasLength(1));
    await emit(tester, channel, takeoverEvent(TakeoverState.returned));
    expect(strip, findsNothing);
  });

  testWidgets('a reason code without copy is never shown raw', (tester) async {
    final (channel, _) = await pump(tester);
    await emit(tester, channel, stepEvent());
    await emit(
      tester,
      channel,
      const PhoneTakeoverEvent(
        taskId: 't1',
        state: TakeoverState.requested,
        byModel: true,
        reason: 'some_future_code',
      ),
    );
    expect(find.textContaining('some_future_code'), findsNothing);
    expect(find.text('Nova 在等你：有一步需要你来处理'), findsOneWidget);
  });
}
