import 'dart:async';
import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/context/profile_generation_coordinator.dart';
import 'local_life_test.dart' show MemoryLifePersistence;

void main() {
  test(
    'pending output resumes saved stages across restart and output batches count as progress',
    () async {
      final disk = MemoryLifePersistence();
      var time = DateTime.utc(2026);
      var outputBatches = 0;
      final calls = <bool>[];
      ProfileGenerationCoordinator create() => ProfileGenerationCoordinator(
        persistence: disk,
        autoSchedule: false,
        now: () => time,
        inspect: () async => ProfileGenerationSnapshot(
          scope: 'progressive',
          complete: outputBatches >= 6,
          hasResult: true,
          covered: 5,
          total: 10,
          pendingOutput: outputBatches < 5,
          outputBatches: outputBatches,
        ),
        generate:
            ({required savedObservationsOnly, required maxNewBatches}) async {
              calls.add(savedObservationsOnly);
              expect(maxNewBatches, savedObservationsOnly ? 0 : 4);
              outputBatches++;
            },
        processedRecords: () => 5,
        cancel: () {},
        failureCode: (error) => '$error',
      );
      var coordinator = create();
      await coordinator.start();
      for (var round = 0; round < 5; round++) {
        await coordinator.poll();
        expect(coordinator.phase, ProfileGenerationPhase.continuing);
        expect(coordinator.code, isNull);
        expect(
          disk.value,
          contains(round < 4 ? '"stage":"saved"' : '"stage":"collect"'),
        );
        expect(disk.value, isNot(contains('no_progress_count')));
        time = time.add(const Duration(seconds: 5));
        if (round == 1) {
          coordinator.dispose();
          coordinator = create();
          await coordinator.start();
        }
      }
      expect(calls, [true, true, true, true, true]);
      await coordinator.poll();
      expect(calls, [true, true, true, true, true, false]);
      expect(coordinator.phase, ProfileGenerationPhase.ready);
      time = time.add(const Duration(days: 1));
      await coordinator.poll();
      expect(calls, hasLength(6));
      coordinator.dispose();
    },
  );

  test(
    'pending output without advancing batches still reaches bounded no-progress stop',
    () async {
      var time = DateTime.utc(2026);
      var calls = 0;
      final coordinator = ProfileGenerationCoordinator(
        persistence: MemoryLifePersistence(),
        autoSchedule: false,
        now: () => time,
        inspect: () async => const ProfileGenerationSnapshot(
          scope: 'stalled-output',
          complete: false,
          hasResult: true,
          covered: 5,
          total: 10,
          pendingOutput: true,
          outputBatches: 2,
        ),
        generate:
            ({required savedObservationsOnly, required maxNewBatches}) async {
              expect(savedObservationsOnly, true);
              calls++;
            },
        processedRecords: () => 5,
        cancel: () {},
        failureCode: (error) => '$error',
      );
      await coordinator.start();
      for (var attempt = 0; attempt < 6; attempt++) {
        await coordinator.poll();
        time = time.add(const Duration(minutes: 5));
      }
      expect(calls, 3);
      expect(coordinator.phase, ProfileGenerationPhase.blocked);
      expect(coordinator.code, 'profile_no_progress');
      // An explicit retry starts a fresh count: one stall is not a stop.
      await coordinator.retry();
      await coordinator.poll();
      expect(calls, 4);
      expect(coordinator.phase, ProfileGenerationPhase.failed);
      coordinator.dispose();
    },
  );

  test('an oversized topic no longer blocks automatic reruns', () async {
    final disk = MemoryLifePersistence();
    var calls = 0;
    var time = DateTime.utc(2026);
    final coordinator = ProfileGenerationCoordinator(
      persistence: disk,
      autoSchedule: false,
      now: () => time,
      inspect: () async => const ProfileGenerationSnapshot(
        scope: 's',
        complete: false,
        hasResult: false,
        covered: 0,
        total: 10,
      ),
      generate:
          ({required savedObservationsOnly, required maxNewBatches}) async {
            calls++;
            // Only an old build could still report it.
            if (calls == 1) throw 'profile_timeline_deferred';
          },
      cancel: () {},
      failureCode: (e) => '$e',
    );
    addTearDown(coordinator.dispose);
    await coordinator.start();
    await coordinator.poll();
    expect(coordinator.phase, ProfileGenerationPhase.failed);
    expect(jsonDecode(disk.value!)['terminal_code'], isNull);
    time = time.add(const Duration(hours: 1));
    await coordinator.poll();
    expect(calls, 2);
  });

  test('an explicit retry notifies its owner before the next run', () async {
    final events = <String>[];
    final coordinator = ProfileGenerationCoordinator(
      persistence: MemoryLifePersistence(),
      autoSchedule: false,
      inspect: () async => null,
      generate:
          ({required savedObservationsOnly, required maxNewBatches}) async {
            events.add('run');
          },
      cancel: () {},
      failureCode: (e) => '$e',
      onExplicitRetry: () => events.add('retry'),
    );
    addTearDown(coordinator.dispose);
    await coordinator.start();
    await coordinator.retry();
    expect(events.first, 'retry');
  });

  for (final failure in [
    'profile_selection_invalid',
    'profile_timeline_checkpoint_invalid',
    'profile_timeline_invalid',
    'profile_timeline_partial',
    'profile_result_capacity',
    'profile_context_too_large',
  ]) {
    test('$failure blocks paid reruns across polls and restart', () async {
      final disk = MemoryLifePersistence();
      var calls = 0;
      var scope = 's';
      var time = DateTime.utc(2026);
      ProfileGenerationCoordinator create() => ProfileGenerationCoordinator(
        persistence: disk,
        autoSchedule: false,
        now: () => time,
        inspect: () async => ProfileGenerationSnapshot(
          scope: scope,
          complete: false,
          hasResult: false,
          covered: 0,
          total: 10,
        ),
        generate:
            ({required savedObservationsOnly, required maxNewBatches}) async {
              calls++;
              throw failure;
            },
        cancel: () {},
        failureCode: (e) => '$e',
      );
      final first = create();
      await first.start();
      await first.poll();
      expect(first.phase, ProfileGenerationPhase.blocked);
      for (var i = 0; i < 4; i++) {
        time = time.add(const Duration(days: 1));
        await first.poll();
      }
      first.dispose();
      final next = create();
      await next.start();
      await next.poll();
      expect(calls, 1);
      expect(next.code, failure);
      scope = 'changed-input';
      await next.poll();
      expect(calls, 2);
      next.dispose();
    });
  }

  test(
    'backgrounding lets the bounded in-flight round save and blocks new rounds',
    () async {
      final disk = MemoryLifePersistence();
      final entered = Completer<void>(), release = Completer<void>();
      var calls = 0, cancels = 0, covered = 0;
      final c = ProfileGenerationCoordinator(
        persistence: disk,
        autoSchedule: false,
        inspect: () async => ProfileGenerationSnapshot(
          scope: 's',
          complete: false,
          hasResult: covered > 0,
          covered: covered,
          total: 10,
        ),
        generate:
            ({required savedObservationsOnly, required maxNewBatches}) async {
              calls++;
              entered.complete();
              await release.future;
              covered = 4;
            },
        processedRecords: () => covered,
        cancel: () {
          cancels++;
        },
        failureCode: (e) => '$e',
      );
      await c.start();
      final run = c.poll();
      await entered.future;
      c.setForeground(false);
      expect(cancels, 0);
      release.complete();
      await run;
      expect(disk.value, contains('"last_covered":4'));
      await c.poll();
      expect(calls, 1);
      await c.pause();
      expect(cancels, 1);
      c.dispose();
    },
  );

  test(
    'cache misses cannot reset the retry limit for persistent paid request failures',
    () async {
      var time = DateTime.utc(2026), paid = 0;
      final c = ProfileGenerationCoordinator(
        persistence: MemoryLifePersistence(),
        autoSchedule: false,
        now: () => time,
        inspect: () async => const ProfileGenerationSnapshot(
          scope: 's',
          complete: false,
          hasResult: false,
          covered: 0,
          total: 10,
        ),
        generate:
            ({required savedObservationsOnly, required maxNewBatches}) async {
              if (savedObservationsOnly) throw 'profile_no_saved_observations';
              paid++;
              throw 'model_timeout';
            },
        cancel: () {},
        failureCode: (e) => '$e',
      );
      await c.start();
      for (var i = 0; i < 10; i++) {
        await c.poll();
        time = time.add(const Duration(minutes: 5));
      }
      expect(paid, 3);
      expect(c.phase, ProfileGenerationPhase.blocked);
      c.dispose();
    },
  );
  test(
    'three unknown process interruptions stop instead of replaying after every restart',
    () async {
      final disk = MemoryLifePersistence()
        ..value =
            '{"version":1,"scope":"s","status":"running","stage":"collect","retry_count":2,"next_at":0}';
      final c = ProfileGenerationCoordinator(
        persistence: disk,
        autoSchedule: false,
        inspect: () async => const ProfileGenerationSnapshot(
          scope: 's',
          complete: false,
          hasResult: false,
          covered: 0,
          total: 10,
        ),
        generate:
            ({required savedObservationsOnly, required maxNewBatches}) async =>
                fail('replayed'),
        cancel: () {},
        failureCode: (e) => '$e',
      );
      await c.start();
      await c.poll();
      expect(c.code, 'profile_interrupted');
      expect(c.phase, ProfileGenerationPhase.blocked);
      c.dispose();
    },
  );

  test(
    'budget integrity failure blocks the scope and fails closed on a new one',
    () async {
      final disk = MemoryLifePersistence();
      var scope = 'a';
      var calls = 0;
      var time = DateTime.utc(2026);
      ProfileGenerationCoordinator create() => ProfileGenerationCoordinator(
        persistence: disk,
        autoSchedule: false,
        now: () => time,
        inspect: () async => ProfileGenerationSnapshot(
          scope: scope,
          complete: false,
          hasResult: false,
          covered: 0,
          total: 10,
        ),
        generate:
            ({required savedObservationsOnly, required maxNewBatches}) async {
              calls++;
              throw 'profile_budget_usage_invalid';
            },
        cancel: () {},
        failureCode: (e) => '$e',
      );
      final first = create();
      await first.start();
      await first.poll();
      first.dispose();
      time = time.add(const Duration(days: 1));
      final next = create();
      await next.start();
      await next.poll();
      expect(calls, 1);
      expect(next.phase, ProfileGenerationPhase.blocked);
      expect(next.code, 'profile_budget_usage_invalid');
      // Accounting is re-checked in every scope, but reserve/settle fail closed
      // before any model request, so a new scope cannot spend past the ledger.
      scope = 'changed-account';
      await next.poll();
      expect(calls, 2);
      expect(next.phase, ProfileGenerationPhase.blocked);
      expect(next.code, 'profile_budget_usage_invalid');
      next.dispose();
    },
  );
  for (final budgetFailure in [
    'profile_budget_unavailable',
    'profile_budget_usage_invalid',
    'profile_budget_usage_exceeds_reservation',
    'profile_budget_model_unsupported',
    'profile_budget_request_unsupported',
  ]) {
    test(
      'pre-existing $budgetFailure receipt blocks generation through inspection',
      () async {
        final disk = MemoryLifePersistence();
        var inspections = 0;
        final c = ProfileGenerationCoordinator(
          persistence: disk,
          autoSchedule: false,
          inspect: () async {
            inspections++;
            throw budgetFailure;
          },
          generate:
              ({
                required savedObservationsOnly,
                required maxNewBatches,
              }) async => fail('paid work'),
          cancel: () {},
          failureCode: (e) => '$e',
        );
        await c.start();
        await c.poll();
        await c.poll();
        // Accounting integrity is enforced by inspection, not by re-reading a
        // persisted cap: every poll consults the agent gate before generating.
        expect(inspections, greaterThanOrEqualTo(1));
        expect(c.phase, ProfileGenerationPhase.blocked);
        expect(c.code, budgetFailure);
        c.dispose();
      },
    );
  }
  test(
    'successful but unchanged partial results have a bounded no-progress stop',
    () async {
      var time = DateTime.utc(2026), calls = 0;
      final c = ProfileGenerationCoordinator(
        persistence: MemoryLifePersistence(),
        autoSchedule: false,
        now: () => time,
        inspect: () async => const ProfileGenerationSnapshot(
          scope: 's',
          complete: false,
          hasResult: true,
          covered: 5,
          total: 10,
        ),
        generate:
            ({required savedObservationsOnly, required maxNewBatches}) async {
              calls++;
            },
        processedRecords: () => 5,
        cancel: () {},
        failureCode: (e) => '$e',
      );
      await c.start();
      for (var i = 0; i < 4; i++) {
        await c.poll();
        time = time.add(const Duration(minutes: 5));
      }
      expect(calls, 3);
      expect(c.phase, ProfileGenerationPhase.blocked);
      expect(c.code, 'profile_no_progress');
      c.dispose();
    },
  );
  test(
    'an interrupted collect round first publishes saved progress before new observations',
    () async {
      var time = DateTime.utc(2026), observed = 5, published = 5;
      final calls = <bool>[];
      final c = ProfileGenerationCoordinator(
        persistence: MemoryLifePersistence(),
        autoSchedule: false,
        now: () => time,
        inspect: () async => ProfileGenerationSnapshot(
          scope: 's',
          complete: false,
          hasResult: true,
          covered: published,
          total: 20,
        ),
        generate:
            ({required savedObservationsOnly, required maxNewBatches}) async {
              calls.add(savedObservationsOnly);
              if (savedObservationsOnly) {
                if (observed == published) throw 'profile_no_progress';
                published = observed;
              } else {
                observed = 9;
                throw 'model_timeout';
              }
            },
        processedRecords: () => observed,
        cancel: () {},
        failureCode: (e) => '$e',
      );
      await c.start();
      await c.poll();
      expect(calls, [true]);
      time = time.add(const Duration(minutes: 1));
      await c.poll();
      expect(c.phase, ProfileGenerationPhase.failed);
      time = time.add(const Duration(minutes: 1));
      await c.poll();
      expect(calls, [true, false, true]);
      expect(published, 9);
      expect(c.phase, ProfileGenerationPhase.continuing);
      expect(c.code, isNull);
      c.dispose();
    },
  );

  test(
    'starts automatically from saved work then bounded rounds; complete scope never repeats',
    () async {
      final disk = MemoryLifePersistence();
      var time = DateTime.utc(2026);
      var complete = false, covered = 0;
      final calls = <String>[];
      final coordinator = ProfileGenerationCoordinator(
        persistence: disk,
        autoSchedule: false,
        now: () => time,
        inspect: () async => ProfileGenerationSnapshot(
          scope: 'scope',
          complete: complete,
          hasResult: covered > 0,
          covered: covered,
          total: 10,
        ),
        generate:
            ({required savedObservationsOnly, required maxNewBatches}) async {
              calls.add(
                savedObservationsOnly ? 'saved' : 'round:$maxNewBatches',
              );
              covered += 5;
              complete = covered >= 10;
            },
        cancel: () {},
        failureCode: (e) => '$e',
        processedRecords: () => covered,
      );
      await coordinator.start();
      await coordinator.poll();
      expect(calls, ['saved']);
      await coordinator.poll();
      expect(calls, ['saved']);
      time = time.add(const Duration(seconds: 5));
      await coordinator.poll();
      expect(calls, ['saved', 'round:4']);
      await coordinator.poll();
      expect(calls, hasLength(2));
      expect(coordinator.phase, ProfileGenerationPhase.ready);
      coordinator.dispose();
      final restarted = ProfileGenerationCoordinator(
        persistence: disk,
        autoSchedule: false,
        now: () => time,
        inspect: () async => const ProfileGenerationSnapshot(
          scope: 'scope',
          complete: true,
          hasResult: true,
          covered: 10,
          total: 10,
        ),
        generate:
            ({required savedObservationsOnly, required maxNewBatches}) async =>
                fail('repeat spend'),
        cancel: () {},
        failureCode: (e) => '$e',
      );
      await restarted.start();
      await restarted.poll();
      expect(restarted.phase, ProfileGenerationPhase.ready);
      restarted.dispose();
    },
  );
  test(
    'no cache falls through once to bounded observations without waiting for a user',
    () async {
      var time = DateTime.utc(2026);
      final calls = <bool>[];
      final coordinator = ProfileGenerationCoordinator(
        persistence: MemoryLifePersistence(),
        autoSchedule: false,
        now: () => time,
        inspect: () async => const ProfileGenerationSnapshot(
          scope: 'scope',
          complete: false,
          hasResult: false,
          covered: 0,
          total: 10,
        ),
        generate:
            ({required savedObservationsOnly, required maxNewBatches}) async {
              calls.add(savedObservationsOnly);
              if (savedObservationsOnly) throw 'profile_no_saved_observations';
            },
        cancel: () {},
        failureCode: (e) => '$e',
      );
      await coordinator.start();
      await coordinator.poll();
      time = time.add(const Duration(seconds: 5));
      await coordinator.poll();
      expect(calls, [true, false]);
      coordinator.dispose();
    },
  );
  test(
    'ineligible sources and repeated wakes cannot start or overlap requests',
    () async {
      ProfileGenerationSnapshot? snapshot;
      final started = Completer<void>(), release = Completer<void>();
      var calls = 0;
      final c = ProfileGenerationCoordinator(
        persistence: MemoryLifePersistence(),
        autoSchedule: false,
        inspect: () async => snapshot,
        generate:
            ({required savedObservationsOnly, required maxNewBatches}) async {
              calls++;
              started.complete();
              await release.future;
            },
        cancel: () {},
        failureCode: (e) => '$e',
      );
      await c.start();
      await c.poll();
      expect(calls, 0);
      snapshot = const ProfileGenerationSnapshot(
        scope: 'scope',
        complete: false,
        hasResult: false,
        covered: 0,
        total: 10,
      );
      final run = c.poll();
      await started.future;
      await c.poll();
      c.wake();
      expect(calls, 1);
      release.complete();
      await run;
      c.dispose();
    },
  );
  test('manual pause survives restart and explicit retry resumes', () async {
    final disk = MemoryLifePersistence();
    var calls = 0;
    ProfileGenerationCoordinator create() => ProfileGenerationCoordinator(
      persistence: disk,
      autoSchedule: false,
      inspect: () async => const ProfileGenerationSnapshot(
        scope: 's',
        complete: false,
        hasResult: false,
        covered: 0,
        total: 10,
      ),
      generate:
          ({required savedObservationsOnly, required maxNewBatches}) async {
            calls++;
          },
      cancel: () {},
      failureCode: (e) => '$e',
    );
    final first = create();
    await first.start();
    await first.pause();
    first.dispose();
    final next = create();
    await next.start();
    await next.poll();
    expect(calls, 0);
    expect(next.phase, ProfileGenerationPhase.paused);
    await next.retry();
    await next.poll();
    expect(calls, 1);
    next.dispose();
  });
  test(
    'legacy budget exhaustion is migrated away on start and manual pause is kept',
    () async {
      final disk = MemoryLifePersistence()
        ..value = jsonEncode({
          'version': 1,
          'scope': 's',
          'stage': 'saved',
          'status': 'blocked',
          'terminal_code': 'profile_budget_exhausted',
          'requires_explicit_retry': true,
          'error_code': 'profile_budget_exhausted',
          'retry_count': 2,
          'manual_pause': true,
          'budget_limit_microyuan': 5000000,
          'budget_resume_approval': 'legacy-build',
          'next_at': 0,
        });
      var time = DateTime.utc(2026), calls = 0;
      ProfileGenerationCoordinator create() => ProfileGenerationCoordinator(
        persistence: disk,
        autoSchedule: false,
        now: () => time,
        inspect: () async => const ProfileGenerationSnapshot(
          scope: 's',
          complete: false,
          hasResult: false,
          covered: 0,
          total: 10,
        ),
        generate:
            ({required savedObservationsOnly, required maxNewBatches}) async {
              calls++;
            },
        cancel: () {},
        failureCode: (e) => '$e',
      );
      final c = create();
      await c.start();
      final migrated = jsonDecode(disk.value!) as Map;
      for (final key in [
        'terminal_code',
        'requires_explicit_retry',
        'error_code',
        'budget_limit_microyuan',
        'budget_resume_approval',
      ]) {
        expect(migrated.containsKey(key), isFalse, reason: key);
      }
      expect(migrated['stage'], 'saved');
      expect(migrated['retry_count'], 0);
      // The legacy stop latch is gone, but an explicit user stop is preserved.
      expect(migrated['manual_pause'], true);
      final saved = disk.value;
      // Re-running the migration on the same record is idempotent.
      final reopened = create();
      await reopened.start();
      expect(disk.value, saved);
      reopened.dispose();
      await c.poll();
      expect(c.phase, ProfileGenerationPhase.paused);
      expect(calls, 0);
      await c.retry();
      await c.poll();
      expect(calls, 1);
      c.dispose();
    },
  );
  test(
    'persist running lease before generating, restart waits and background stops new rounds',
    () async {
      final disk = MemoryLifePersistence();
      var time = DateTime.utc(2026);
      var cancels = 0, calls = 0;
      ProfileGenerationCoordinator create() => ProfileGenerationCoordinator(
        persistence: disk,
        autoSchedule: false,
        now: () => time,
        inspect: () async => const ProfileGenerationSnapshot(
          scope: 's',
          complete: false,
          hasResult: false,
          covered: 0,
          total: 10,
        ),
        generate:
            ({required savedObservationsOnly, required maxNewBatches}) async {
              calls++;
              expect(disk.value, contains('running'));
              throw 'model_timeout';
            },
        cancel: () {
          cancels++;
        },
        failureCode: (e) => '$e',
      );
      final c = create();
      await c.start();
      c.setForeground(false);
      await c.poll();
      expect(calls, 0);
      c.setForeground(true);
      await c.poll();
      expect(calls, 1);
      expect(cancels, 0);
      c.dispose();
    },
  );
}
