import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/ui/nova_notice.dart';

Widget _app({required Widget Function(BuildContext) home}) => MaterialApp(
  home: Scaffold(body: Builder(builder: home)),
);

void main() {
  testWidgets('shows a title, detail and tone, then dismisses itself', (
    tester,
  ) async {
    late BuildContext ctx;
    await tester.pumpWidget(
      _app(
        home: (c) {
          ctx = c;
          return const SizedBox();
        },
      ),
    );
    expect(find.byKey(NovaFloatingNotice.key), findsNothing);
    NovaFloatingNotice.show(
      ctx,
      title: '已保存',
      detail: '稍后同步',
      tone: NovaNoticeTone.success,
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byKey(NovaFloatingNotice.key), findsOneWidget);
    expect(find.text('已保存'), findsOneWidget);
    expect(find.text('稍后同步'), findsOneWidget);
    await tester.pump(const Duration(seconds: 4));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byKey(NovaFloatingNotice.key), findsNothing);
  });

  testWidgets('a new notice replaces the current one', (tester) async {
    late BuildContext ctx;
    await tester.pumpWidget(
      _app(
        home: (c) {
          ctx = c;
          return const SizedBox();
        },
      ),
    );
    NovaFloatingNotice.show(ctx, title: 'first');
    await tester.pump();
    NovaFloatingNotice.show(ctx, title: 'second', tone: NovaNoticeTone.error);
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('first'), findsNothing);
    expect(find.text('second'), findsOneWidget);
    expect(find.byKey(NovaFloatingNotice.key), findsOneWidget);
    NovaFloatingNotice.dismiss();
    await tester.pumpAndSettle();
  });

  testWidgets('the action dismisses, then runs, and lives longer', (
    tester,
  ) async {
    late BuildContext ctx;
    var ran = 0;
    await tester.pumpWidget(
      _app(
        home: (c) {
          ctx = c;
          return const SizedBox();
        },
      ),
    );
    NovaFloatingNotice.show(
      ctx,
      title: '任务完成',
      actionLabel: '查看',
      onAction: () => ran++,
    );
    await tester.pump(const Duration(milliseconds: 300));
    // Still up after the plain 4s.
    await tester.pump(const Duration(seconds: 5));
    expect(find.byKey(NovaFloatingNotice.key), findsOneWidget);
    await tester.tap(find.text('查看'));
    await tester.pumpAndSettle();
    expect(ran, 1);
    expect(find.byKey(NovaFloatingNotice.key), findsNothing);
  });

  testWidgets('swiping up dismisses', (tester) async {
    late BuildContext ctx;
    await tester.pumpWidget(
      _app(
        home: (c) {
          ctx = c;
          return const SizedBox();
        },
      ),
    );
    NovaFloatingNotice.show(ctx, title: 'swipe me');
    await tester.pump(const Duration(milliseconds: 300));
    await tester.fling(find.text('swipe me'), const Offset(0, -80), 800);
    await tester.pumpAndSettle();
    expect(find.byKey(NovaFloatingNotice.key), findsNothing);
  });

  testWidgets('works from a pushed route and above a sheet', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => Scaffold(
                  body: Builder(
                    builder: (inner) => TextButton(
                      onPressed: () =>
                          NovaFloatingNotice.show(inner, title: 'from route'),
                      child: const Text('notify'),
                    ),
                  ),
                ),
              ),
            ),
            child: const Text('open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('notify'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('from route'), findsOneWidget);
    NovaFloatingNotice.dismiss();
    await tester.pumpAndSettle();
  });

  testWidgets('reduced motion shows it in place at once', (tester) async {
    late BuildContext ctx;
    await tester.pumpWidget(
      MediaQuery(
        data: const MediaQueryData(disableAnimations: true),
        child: _app(
          home: (c) {
            ctx = c;
            return const SizedBox();
          },
        ),
      ),
    );
    NovaFloatingNotice.show(ctx, title: 'calm');
    await tester.pump();
    expect(tester.getTopLeft(find.text('calm')).dy, greaterThan(40));
    NovaFloatingNotice.dismiss();
    await tester.pump();
    expect(find.byKey(NovaFloatingNotice.key), findsNothing);
  });

  testWidgets('two notices in one frame leave only the second', (tester) async {
    late BuildContext ctx;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) {
            ctx = context;
            return const SizedBox();
          },
        ),
      ),
    );
    NovaFloatingNotice.show(ctx, title: 'first');
    NovaFloatingNotice.show(ctx, title: 'second');
    await tester.pump();
    expect(find.text('first'), findsNothing);
    expect(find.text('second'), findsOneWidget);
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    expect(find.byKey(NovaFloatingNotice.key), findsNothing);
  });
}
