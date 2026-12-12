import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/ui/profile/profile_page.dart' show ProfileSkeleton;
import 'package:nova_mobile/ui/skeleton.dart';
import 'package:nova_mobile/ui/timeline_briefs.dart' show TimelineSkeletonCard;

Widget _app(Widget child, {bool reduce = false}) => MaterialApp(
  home: Builder(
    builder: (context) => MediaQuery(
      data: MediaQuery.of(context).copyWith(disableAnimations: reduce),
      child: Scaffold(body: child),
    ),
  ),
);

void main() {
  testWidgets('skeletons hold still under flutter test', (tester) async {
    expect(NovaShimmer.enabled, isFalse);
    await tester.pumpWidget(
      _app(
        const Column(
          children: [
            NovaSkeletonLines(),
            ProfileSkeleton(),
            TimelineSkeletonCard(),
            NovaGettingToKnow(label: 'NearSide 正在了解你…'),
          ],
        ),
      ),
    );
    expect(tester.hasRunningAnimations, isFalse);
    expect(find.byType(ShaderMask), findsNothing);
    // Settles at once: nothing loops.
    await tester.pumpAndSettle();
    expect(find.bySemanticsLabel('NearSide 正在了解你…'), findsOneWidget);
  });

  testWidgets('the shimmer sweeps when enabled and stops under Reduce Motion', (
    tester,
  ) async {
    NovaShimmer.enabled = true;
    addTearDown(() => NovaShimmer.enabled = false);
    await tester.pumpWidget(_app(const NovaSkeletonLines()));
    expect(find.byType(ShaderMask), findsOneWidget);
    expect(tester.hasRunningAnimations, isTrue);
    await tester.pumpWidget(_app(const NovaSkeletonLines(), reduce: true));
    await tester.pump();
    expect(find.byType(ShaderMask), findsNothing);
    expect(tester.hasRunningAnimations, isFalse);
    await tester.pumpWidget(const SizedBox());
  });
}
