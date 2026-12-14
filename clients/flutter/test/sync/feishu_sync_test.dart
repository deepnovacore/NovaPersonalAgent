import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/context/source_store.dart';
import 'package:nova_mobile/persona/persona.dart';
import 'package:nova_mobile/persona/user_name.dart';
import 'package:nova_mobile/sync/feishu_sync.dart';
import 'package:nova_mobile/sync/settings_sync.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../local_life_test.dart' show MemoryLifePersistence;

// Board feishu-scope-1213: the Space's Feishu switch (`feishu.sync`) and the
// reading computer's estimate (`feishu.estimate`) on the phone.

const _estimate = {
  'messages': 3214,
  'chats': 41,
  'low': 4.1,
  'high': 6.9,
  'daily_low': 0.3,
  'daily_high': 0.8,
  'model': 'deepseek-flash',
  'at': '2026-12-13T12:00:00.000Z',
};

Future<(PhoneSettingsBinding, FeishuSyncStore)> _binding() async {
  SharedPreferences.setMockInitialValues({});
  final names = UserNameStore();
  await names.load();
  final persona = PersonaStore();
  await persona.load();
  final sync = FeishuSyncStore();
  await sync.load();
  return (
    PhoneSettingsBinding(names, persona, null, null, null, null, sync),
    sync,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('both keys are synced with their shapes and never pushed on join', () {
    bool ok(String key, Object? value) =>
        validSettingOp({'type': 'setting.set', 'key': key, 'value': value});
    expect(syncedSettings, containsAll([feishuSyncKey, feishuEstimateKey]));
    expect(
      ok(feishuSyncKey, {
        'enabled': true,
        'history_days': 30,
        'organize': false,
      }),
      isTrue,
    );
    expect(ok(feishuSyncKey, null), isTrue);
    expect(
      ok(feishuSyncKey, {
        'enabled': true,
        'history_days': 7,
        'organize': false,
      }),
      isFalse,
    );
    expect(ok(feishuSyncKey, {'enabled': true}), isFalse);
    expect(ok(feishuEstimateKey, _estimate), isTrue);
    expect(
      ok(feishuEstimateKey, {..._estimate, 'low': null, 'high': null}),
      isTrue,
      reason: 'a model without a known price',
    );
    expect(ok(feishuEstimateKey, {..._estimate, 'messages': -1}), isFalse);
    expect(SettingsSyncModel.pushedKey(feishuSyncKey), isFalse);
    expect(SettingsSyncModel.pushedKey(feishuEstimateKey), isFalse);
  });

  test('off by default; an untouched phone sends nothing', () async {
    final (binding, sync) = await _binding();
    expect(sync.policy, feishuSyncDefault);
    expect(binding.read().containsKey(feishuSyncKey), isFalse);
    expect(binding.read().containsKey(feishuEstimateKey), isFalse);
    final now = DateTime.utc(2026, 12, 13);
    expect(sync.historyFrom(now), DateTime.utc(2026, 11, 29));
  });

  test(
    'the Space\'s switch and estimate land here; a change here goes out',
    () async {
      final (binding, sync) = await _binding();
      await binding.write({
        feishuSyncKey: {'enabled': true, 'history_days': 0, 'organize': false},
        feishuEstimateKey: _estimate,
      });
      expect(sync.policy, (enabled: true, historyDays: 0, organize: false));
      expect(sync.historyFrom(DateTime.utc(2026, 12, 13)), DateTime.utc(1970));
      expect(sync.estimate?.messages, 3214);
      expect(sync.estimate?.dailyHigh, 0.8);
      // Only the reading computer writes the estimate.
      expect(binding.read().containsKey(feishuEstimateKey), isFalse);
      await sync.change(organize: true);
      expect(binding.read()[feishuSyncKey], {
        'enabled': true,
        'history_days': 0,
        'organize': true,
      });
      // Another shape keeps what this phone holds.
      await binding.write({
        feishuSyncKey: {'enabled': 'yes'},
      });
      expect(sync.policy.organize, isTrue);
    },
  );

  test('yuanRange matches the desktop', () {
    expect(yuanRange(4.12, 6.87), '¥4.1–6.9');
    expect(yuanRange(12.4, 30.2), '¥12–30');
    expect(yuanRange(0.3, 0.3), '¥0.3');
    expect(yuanRange(null, 2), isNull);
  });

  test('reading grants the model no default consent until 「开始整理」', () async {
    var organize = false;
    final now = DateTime.utc(2026, 12, 13);
    final sources = SourceStore(
      MemoryLifePersistence(),
      now: () => now,
      defaultAllowed: () => organize,
    );
    await sources.open();
    await sources.bind('person', 1);
    await sources.select('oc_a', now.subtract(const Duration(days: 14)));
    const provider = 'https://model.example/v1|fixture';
    void check() => sources.validateProcessing(
      provider,
      'profile',
      sources.processingRevision,
    );
    await sources.enableDefaultProcessing(provider);
    expect(check, throwsA(anything));
    organize = true;
    await sources.enableDefaultProcessing(provider);
    expect(check, returnsNormally);
  });

  test('a settled estimate (nothing waits) shows none', () async {
    final sync = FeishuSyncStore.memory();
    await sync.setEstimate({
      ..._estimate,
      'messages': 0,
      'chats': 0,
      'model': '',
      'at': '1970-01-01T00:00:00.000Z',
    });
    expect(sync.estimateValue, isNotNull);
    expect(sync.estimate, isNull);
    expect(feishuEstimateFrom({..._estimate}..remove('low')), isNull);
    expect(
      feishuSyncFrom({
        'enabled': true,
        'history_days': 14.0,
        'organize': false,
      }),
      isNull,
    );
  });
}
