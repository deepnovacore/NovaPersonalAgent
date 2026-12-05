// ignore_for_file: invalid_use_of_protected_member, invalid_use_of_visible_for_testing_member
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/context/profile_generation_coordinator.dart';
import 'package:nova_mobile/context/profile_stage_events.dart';
import 'package:nova_mobile/ui/nova_progress_line.dart';
import 'package:nova_mobile/ui/profile_generation_status.dart';
import 'local_life_test.dart' show MemoryLifePersistence;

ProfileGenerationCoordinator coordinator() => ProfileGenerationCoordinator(
  persistence: MemoryLifePersistence(),
  autoSchedule: false,
  inspect: () async => null,
  generate: ({required savedObservationsOnly, required maxNewBatches}) async {},
  cancel: () {},
  failureCode: (e) => '$e',
);

void main() {
  late StreamController<ProfileStageEvent> events;
  late ProfileGenerationCoordinator generation;
  late ProfileProgress progress;

  // Built inside each test, so events arrive in the test's own zone.
  void open() {
    events = StreamController<ProfileStageEvent>.broadcast();
    generation = coordinator();
    progress = ProfileProgress(events.stream, generation);
    addTearDown(() async {
      progress.dispose();
      generation.dispose();
      await events.close();
    });
  }

  Future<void> phase(WidgetTester tester, ProfileGenerationPhase value) async {
    generation.phase = value;
    generation.notifyListeners();
    await tester.pump();
  }

  Future<void> say(WidgetTester tester, ProfileStageEvent event) async {
    events.add(event);
    // One pump delivers the event, the next draws it.
    await tester.pump();
    await tester.pump();
  }

  String? line() {
    final found = find.byKey(const ValueKey('nova-saying'));
    return found.evaluate().isEmpty
        ? null
        : (found.evaluate().single.widget as Text).data;
  }

  Future<void> pumpLine(WidgetTester tester, {String language = 'zh'}) {
    open();
    return tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: NovaProgressLine(
            generation: generation,
            progress: progress,
            language: language,
          ),
        ),
      ),
    );
  }

  testWidgets('the line follows stage events and holds the last sentence', (
    tester,
  ) async {
    await pumpLine(tester);
    expect(line(), isNull, reason: 'hidden while nothing runs');
    await phase(tester, ProfileGenerationPhase.working);
    expect(line(), '正在整理你的近况…');
    await say(tester, const ProfileStageEvent('reading', source: '对话'));
    expect(line(), '正在看你的对话…');
    // An event with nothing to say keeps the current sentence.
    await say(tester, const ProfileStageEvent('observing', done: 1));
    expect(line(), '正在看你的对话…');
    // No event, no change: time passing never rotates the sentence.
    await tester.pump(const Duration(seconds: 30));
    expect(line(), '正在看你的对话…');
    await say(
      tester,
      const ProfileStageEvent(
        'timeline_card',
        date: '2026-11-20',
        labels: ['周末去了西湖'],
      ),
    );
    expect(line(), '11月20日：周末去了西湖');
    expect(find.text('暂停'), findsOneWidget);
    // Between rounds nothing of the last round is claimed: only that the
    // next one comes later.
    await phase(tester, ProfileGenerationPhase.continuing);
    expect(line(), '稍后接着整理');
    expect(progress.last, isNull);
    await phase(tester, ProfileGenerationPhase.ready);
    expect(line(), isNull);
  });

  testWidgets('a new round starts from its own first sentence', (tester) async {
    await pumpLine(tester, language: 'en');
    await phase(tester, ProfileGenerationPhase.working);
    await say(tester, const ProfileStageEvent('profile_compacting'));
    expect(line(), 'Tidying this up…');
    await say(tester, const ProfileStageEvent('done'));
    expect(line(), 'Catching up on what’s new…');
    await say(tester, const ProfileStageEvent('profile_compacting'));
    await phase(tester, ProfileGenerationPhase.continuing);
    await phase(tester, ProfileGenerationPhase.working);
    expect(line(), 'Catching up on what’s new…');
  });

  testWidgets('a round cut short without done leaves no sentence behind', (
    tester,
  ) async {
    await pumpLine(tester, language: 'en');
    await phase(tester, ProfileGenerationPhase.working);
    await say(tester, const ProfileStageEvent('reading', source: 'Calendar'));
    expect(line(), 'Looking at your Calendar…');
    // Interrupted: no `done`, the phase moves on.
    await phase(tester, ProfileGenerationPhase.continuing);
    expect(line(), 'Will pick this up again shortly');
    await phase(tester, ProfileGenerationPhase.working);
    expect(line(), 'Catching up on what’s new…');
  });

  testWidgets('pause and failure have their own sentences', (tester) async {
    await pumpLine(tester);
    await phase(tester, ProfileGenerationPhase.working);
    expect(line(), '正在整理你的近况…');
    await phase(tester, ProfileGenerationPhase.paused);
    expect(line(), '已暂停整理');
    expect(find.text('继续'), findsOneWidget);
    await phase(tester, ProfileGenerationPhase.failed);
    expect(line(), '这次没整理完，下次打开接着来');
    expect(find.text('重试'), findsOneWidget);
    generation.code = 'model_http_429';
    await phase(tester, ProfileGenerationPhase.failed);
    expect(line(), contains('额度'));
    expect(find.text('错误码 model_http_429'), findsOneWidget);
    generation.code = null;
    await phase(tester, ProfileGenerationPhase.blocked);
    expect(line(), isNull);
  });

  testWidgets('a status beside the line leaves the running phases to it', (
    tester,
  ) async {
    open();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Column(
            children: [
              NovaProgressLine(generation: generation, progress: progress),
              ProfileGenerationStatus(
                generation: generation,
                empty: true,
                progressShown: true,
              ),
            ],
          ),
        ),
      ),
    );
    await phase(tester, ProfileGenerationPhase.working);
    expect(line(), '正在整理你的近况…');
    expect(find.byType(LinearProgressIndicator), findsNothing);
    expect(find.text('整理好后会自动显示在这里。'), findsNothing);
    generation.code = 'profile_timeline_invalid';
    await phase(tester, ProfileGenerationPhase.blocked);
    expect(line(), isNull);
    expect(find.text('这次近况未通过校验'), findsOneWidget);
    expect(find.text('重试'), findsOneWidget);
  });
}
