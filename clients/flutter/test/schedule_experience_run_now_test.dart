import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/agent_core/model_client.dart';
import 'package:nova_mobile/agent_core/model_settings.dart';
import 'package:nova_mobile/agent_core/schedule_repository.dart';
import 'package:nova_mobile/agent_core/schedule_time.dart';
import 'package:nova_mobile/agent_core/scheduled_agent_runner.dart';
import 'package:nova_mobile/personal/life_host.dart';
import 'package:nova_mobile/personal/local_life.dart';
import 'local_life_test.dart' show MemoryLifePersistence;
import 'scheduled_agent_runner_test.dart' show ScheduleModel;

class _NoSettings extends ModelSettings {
  @override
  Future<ModelConfiguration?> read() async => null;
}

final _experience = ModelConfiguration(
  endpoint: 'https://gateway.invalid/v1',
  model: 'deepseek-flash',
  key: 'short-lived',
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  late DateTime now;
  late ScheduleRepository repo;
  late LifeHost life;

  setUp(() async {
    now = DateTime.utc(2026, 10, 17, 8);
    life = LifeHost(repository: LocalLife(MemoryLifePersistence()));
    await life.open();
    repo = ScheduleRepository(
      MemoryLifePersistence(),
      deviceId: 'phone',
      clock: ScheduleClock(),
      now: () => now,
    );
    await repo.open();
  });

  Future<Map<String, dynamic>> create(String provider) => repo.create({
    'title': 'Fixture',
    'goal': 'Read tasks',
    'acceptance': 'Summary',
    'rule': {'kind': 'daily', 'timezone': 'UTC', 'time': '09:00'},
    'provider': provider,
    'context': {'life': true, 'web': false},
    'permission': 'auto',
  });

  test('with no model of their own, an experience code creates and runs a '
      'schedule with its tools', () async {
    final model = ScheduleModel();
    final runner = ScheduledAgentRunner(
      repo,
      life,
      _NoSettings(),
      experienceModel: () async => _experience,
      clientFactory: () => model,
    );
    addTearDown(runner.dispose);
    final resolved = await runner.resolveModel();
    expect(resolved?.model, 'deepseek-flash');
    await create('${resolved!.endpoint}|${resolved.model}');
    now = DateTime.utc(2026, 10, 17, 9);
    await runner.wake();
    expect(repo.runs.single['status'], 'completed');
    expect(model.advertised, contains('life_list'));
  });

  test('without a redeemed code the run fails asking for a model', () async {
    final runner = ScheduledAgentRunner(
      repo,
      life,
      _NoSettings(),
      experienceModel: () async => null,
      clientFactory: ScheduleModel.new,
    );
    addTearDown(runner.dispose);
    expect(await runner.resolveModel(), isNull);
    await create('https://gateway.invalid/v1|deepseek-flash');
    now = DateTime.utc(2026, 10, 17, 9);
    await runner.wake();
    expect(repo.runs.single['status'], 'failed');
    expect(repo.runs.single['reason'], 'model_settings_required');
  });

  test('a trial model that cannot be renewed says why, not "set up a '
      'model"', () async {
    for (final (thrown, code) in [
      (
        const AgentFailure('experience_rate_limited'),
        'experience_rate_limited',
      ),
      (
        const AgentFailure('experience_enrollment_inactive'),
        'experience_enrollment_inactive',
      ),
      (const FormatException('socket closed'), 'experience_unavailable'),
    ]) {
      final runner = ScheduledAgentRunner(
        repo,
        life,
        _NoSettings(),
        experienceModel: () async => throw thrown,
        clientFactory: ScheduleModel.new,
      );
      expect(await runner.resolveModel(), isNull);
      final item = await create('https://gateway.invalid/v1|deepseek-flash');
      final runId = await runner.runNow(item['id']);
      expect(repo.run(runId)['status'], 'failed');
      expect(repo.run(runId)['reason'], code);
      expect(repo.run(runId)['reason_detail'], isNull);
      runner.dispose();
      await repo.delete(item['id'], repo.items.single['revision'] as int);
    }
  });

  test('a manual run leaves the rule alone and refuses a second while one '
      'is open', () async {
    final item = await create('https://gateway.invalid/v1|deepseek-flash');
    final next = repo.items.single['next_slot'];
    final run = await repo.claimManual(item['id']);
    expect(run['trigger'], 'manual');
    expect(run['slot']['slot_key'], startsWith('manual:'));
    expect(repo.items.single['next_slot'], next);
    await expectLater(
      repo.claimManual(item['id']),
      throwsA(
        isA<StateError>().having(
          (e) => e.message,
          'message',
          'schedule_running',
        ),
      ),
    );
  });

  test('runNow runs the task at once and records the result', () async {
    final runner = ScheduledAgentRunner(
      repo,
      life,
      _NoSettings(),
      experienceModel: () async => _experience,
      clientFactory: ScheduleModel.new,
    );
    addTearDown(runner.dispose);
    final item = await create('https://gateway.invalid/v1|deepseek-flash');
    final runId = await runner.runNow(item['id']);
    expect(repo.run(runId)['status'], 'completed');
    expect(await runner.storedResult(runId), isNotNull);
  });
}
