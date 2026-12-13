import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/connectors/feishu/api.dart';
import 'package:nova_mobile/connectors/feishu/auth.dart';
import 'package:nova_mobile/connectors/feishu/collection.dart';
import 'package:nova_mobile/connectors/feishu/ingest.dart';
import 'package:nova_mobile/context/source_store.dart';
import 'package:nova_mobile/persona/persona.dart';
import 'package:nova_mobile/persona/user_name.dart';
import 'package:nova_mobile/sync/settings_sync.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../local_life_test.dart' show MemoryLifePersistence;

// space-source-sync §2.1: `feishu.chats` in the settings log, read from and
// written to the phone's Feishu selection; `feishu: true` on a device entry.

final _now = DateTime.utc(2026, 12, 11);

Future<FeishuCollection> _collection({bool signedIn = true}) async {
  final auth = FeishuAuth(
    MemoryLifePersistence()
      ..value = jsonEncode({
        'version': 1,
        'generation': 1,
        'app': {
          'brand': 'feishu',
          'app_id': 'cli_fixture',
          'secret': 'synthetic',
        },
        if (signedIn) ...{
          'identity': {'open_id': 'person'},
          'credential': {
            'access_token': 'synthetic',
            'refresh_token': 'synthetic',
            'expires_at': _now
                .add(const Duration(days: 1))
                .millisecondsSinceEpoch,
            'refresh_expires_at': _now
                .add(const Duration(days: 7))
                .millisecondsSinceEpoch,
          },
        },
      }),
    FeishuApi(),
    now: () => _now,
  );
  await auth.open();
  final sources = SourceStore(MemoryLifePersistence(), now: () => _now);
  await sources.open();
  if (signedIn) await sources.bind(auth.identityKey, auth.generation);
  return FeishuCollection(FeishuIngest(auth, sources, now: () => _now));
}

Future<PhoneSettingsBinding> _binding(FeishuCollection feishu) async {
  SharedPreferences.setMockInitialValues({});
  final names = UserNameStore();
  await names.load();
  final persona = PersonaStore();
  await persona.load();
  return PhoneSettingsBinding(names, persona, null, null, null, feishu);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  reviewTests();

  test('the op carries a chat list and a history mode', () {
    bool ok(Object? value) => validSettingOp({
      'type': 'setting.set',
      'key': feishuChatsKey,
      'value': value,
    });
    expect(syncedSettings, contains(feishuChatsKey));
    expect(ok(null), isTrue);
    expect(
      ok({
        'chats': ['oc_a'],
        'all_history': false,
      }),
      isTrue,
    );
    expect(ok({'chats': [], 'all_history': true}), isTrue);
    expect(ok({'chats': 'oc_a', 'all_history': true}), isFalse);
    expect(
      ok({
        'chats': [''],
        'all_history': true,
      }),
      isFalse,
    );
    expect(
      ok({
        'chats': ['oc_a'],
      }),
      isFalse,
    );
    expect(
      ok({
        'chats': ['oc_a'],
        'all_history': true,
        'all_accessible': true,
        'excluded': ['oc_b'],
      }),
      isTrue,
    );
    expect(
      ok({'chats': [], 'all_history': true, 'all_accessible': 'yes'}),
      isFalse,
    );
    expect(
      ok({
        'chats': [],
        'all_history': true,
        'excluded': ['bad'],
      }),
      isFalse,
    );
  });

  test('a computer that pulls Feishu says so in its device entry', () {
    const mac = DeviceInfo(name: 'Mac', model: 'MacBook', feishu: true);
    expect(mac.toJson()['feishu'], true);
    expect(DeviceInfo.fromJson(mac.toJson())?.feishu, isTrue);
    expect(
      const DeviceInfo(name: 'iPhone', model: 'iPhone').toJson(),
      isNot(contains('feishu')),
    );
    expect(
      DeviceInfo.fromJson({'name': 'x', 'model': 'y', 'feishu': false}),
      isNull,
    );
  });

  test('the phone\'s selection reads as the Space value', () async {
    final feishu = await _collection();
    final binding = await _binding(feishu);
    final sources = feishu.ingest.sources;
    // Nothing chosen yet (before the first discovery): nothing is said, so
    // the Space's choice is not cleared.
    expect(binding.read(), isNot(contains(feishuChatsKey)));
    await sources.setAllAccessible(false);
    await sources.select('oc_b', DateTime.utc(1970));
    await sources.select('oc_a', DateTime.utc(1970));
    expect(binding.read()[feishuChatsKey], {
      'chats': ['oc_a', 'oc_b'],
      'all_history': true,
    });
    await sources.select('oc_c', _now.subtract(const Duration(days: 3)));
    await sources.pause('oc_b', true);
    expect(binding.read()[feishuChatsKey], {
      'chats': ['oc_a', 'oc_c'],
      'all_history': false,
    });
  });

  test('the Space value becomes the phone\'s selection', () async {
    final feishu = await _collection();
    final binding = await _binding(feishu);
    final sources = feishu.ingest.sources;
    await sources.select('oc_old', DateTime.utc(1970));
    await sources.select('oc_kept', DateTime.utc(1970));
    expect(sources.allAccessible, isTrue);
    await binding.write({
      feishuChatsKey: {
        'chats': ['oc_kept', 'oc_new'],
        'all_history': false,
      },
    });
    expect(sources.allAccessible, isFalse);
    expect(sources.sources.toSet(), {'oc_kept', 'oc_new'});
    expect(binding.read()[feishuChatsKey], {
      'chats': ['oc_kept', 'oc_new'],
      'all_history': false,
    });
    // Unset, or a shape it cannot read: the phone keeps its own.
    await binding.write({feishuChatsKey: null});
    await binding.write({
      feishuChatsKey: {'chats': 'oc_x'},
    });
    expect(sources.sources.toSet(), {'oc_kept', 'oc_new'});
  });

  test(
    'every accessible chat reads as that, with what the user left out',
    () async {
      final feishu = await _collection();
      final binding = await _binding(feishu);
      final sources = feishu.ingest.sources;
      expect(sources.allAccessible, isTrue);
      await sources.select('oc_a', DateTime.utc(1970));
      await sources.select('oc_b', DateTime.utc(1970));
      await sources.select('oc_c', DateTime.utc(1970));
      await sources.remove('oc_b');
      await sources.pause('oc_c', true);
      expect(binding.read()[feishuChatsKey], {
        'chats': ['oc_a'],
        'all_history': true,
        'all_accessible': true,
        'excluded': ['oc_b', 'oc_c'],
      });
    },
  );

  test(
    'every accessible chat from the Space keeps this phone finding chats',
    () async {
      final feishu = await _collection();
      final binding = await _binding(feishu);
      final sources = feishu.ingest.sources;
      await sources.select('oc_mine', DateTime.utc(1970));
      await sources.select('oc_gone', DateTime.utc(1970));
      await sources.select('oc_paused', DateTime.utc(1970));
      await sources.pause('oc_paused', true);
      await binding.write({
        feishuChatsKey: {
          'chats': ['oc_new'],
          'all_history': true,
          'all_accessible': true,
          'excluded': ['oc_gone', 'oc_paused'],
        },
      });
      expect(sources.allAccessible, isTrue);
      // Found here and not excluded: kept; excluded elsewhere: dropped; one
      // paused here stays paused, not removed.
      expect(sources.sources.toSet(), {'oc_mine', 'oc_new', 'oc_paused'});
      expect(sources.excluded('oc_gone'), isTrue);
      expect(sources.checkpoint('oc_paused')['paused'], isTrue);
    },
  );

  test('a value that arrives before Feishu is ready waits, never reads as a '
      'change of this phone\'s', () async {
    final feishu = await _collection(signedIn: false);
    final binding = await _binding(feishu);
    final model = SettingsSyncModel(binding, device: 'phone');
    final value = {
      'chats': ['oc_a'],
      'all_history': true,
    };
    await model.apply([
      (
        op: {'type': 'setting.set', 'key': feishuChatsKey, 'value': value},
        from: 'mac',
        own: false,
      ),
    ]);
    expect(binding.read()[feishuChatsKey], value);
    expect(await model.changes(), isEmpty);

    // Signed in (the token family arrived): the waiting choice applies.
    final auth = feishu.ingest.auth;
    await auth.adoptSynced({
      'brand': 'feishu',
      'app_id': 'cli_fixture',
      'app_secret': 'synthetic',
      'open_id': 'person',
      'access_token': 'synthetic',
      'expires_at': _now.add(const Duration(hours: 2)).millisecondsSinceEpoch,
      'refresh_token': 'synthetic',
      'refresh_expires_at': _now
          .add(const Duration(days: 7))
          .millisecondsSinceEpoch,
      'scopes': feishuReadScopes,
    });
    await feishu.ingest.sources.bind(auth.identityKey, auth.generation);
    expect(binding.read()[feishuChatsKey], value);
    await pumpEventQueue();
    expect(feishu.ingest.sources.sources, ['oc_a']);
    expect(binding.read()[feishuChatsKey], value);
    expect(await model.changes(), isEmpty);
  });
}

void reviewTests() {
  test('a read while the Space\'s choice is being applied reads that choice, '
      'never the half-changed chats', () async {
    final feishu = await _collection(signedIn: false);
    final binding = await _binding(feishu);
    final model = SettingsSyncModel(binding, device: 'phone');
    final value = {
      'chats': ['oc_a', 'oc_b', 'oc_c'],
      'all_history': true,
    };
    await model.apply([
      (
        op: {'type': 'setting.set', 'key': feishuChatsKey, 'value': value},
        from: 'mac',
        own: false,
      ),
    ]);
    final auth = feishu.ingest.auth;
    await auth.adoptSynced({
      'brand': 'feishu',
      'app_id': 'cli_fixture',
      'app_secret': 'synthetic',
      'open_id': 'person',
      'access_token': 'synthetic',
      'expires_at': _now.add(const Duration(hours: 2)).millisecondsSinceEpoch,
      'refresh_token': 'synthetic',
      'refresh_expires_at': _now
          .add(const Duration(days: 7))
          .millisecondsSinceEpoch,
      'scopes': feishuReadScopes,
    });
    await feishu.ingest.sources.bind(auth.identityKey, auth.generation);
    // The first read starts applying; reads and a round meanwhile see the
    // Space's choice, so nothing goes out.
    expect(binding.read()[feishuChatsKey], value);
    for (var i = 0; i < 20; i++) {
      expect(binding.read()[feishuChatsKey], value);
      expect(await model.changes(), isEmpty);
    }
    await pumpEventQueue();
    expect(feishu.ingest.sources.sources.toSet(), {'oc_a', 'oc_b', 'oc_c'});
    expect(await model.changes(), isEmpty);
  });

  test('the computer clearing the last chat reads back as cleared, so the '
      'same chat chosen again later goes out', () async {
    final feishu = await _collection();
    final binding = await _binding(feishu);
    final sources = feishu.ingest.sources;
    final model = SettingsSyncModel(binding, device: 'phone');
    await sources.setAllAccessible(false);
    await sources.select('oc_a', DateTime.utc(1970));
    final sent = await model.changes();
    expect(sent.single['value'], {
      'chats': ['oc_a'],
      'all_history': true,
    });
    final cleared = {'chats': <String>[], 'all_history': true};
    await model.apply([
      (
        op: {'type': 'setting.set', 'key': feishuChatsKey, 'value': cleared},
        from: 'mac',
        own: false,
      ),
    ]);
    expect(sources.sources, isEmpty);
    expect(binding.read()[feishuChatsKey], cleared);
    expect(await model.changes(), isEmpty);
    await sources.select('oc_a', DateTime.utc(1970));
    final again = await model.changes();
    expect(again.single['value'], {
      'chats': ['oc_a'],
      'all_history': true,
    });
  });

  test('an older waiting choice never lands after a newer one', () async {
    final feishu = await _collection(signedIn: false);
    final binding = await _binding(feishu);
    final model = SettingsSyncModel(binding, device: 'phone');
    Future<void> set(Object value) => model.apply([
      (
        op: {'type': 'setting.set', 'key': feishuChatsKey, 'value': value},
        from: 'mac',
        own: false,
      ),
    ]);
    await set({
      'chats': ['oc_a', 'oc_b'],
      'all_history': true,
    });
    final auth = feishu.ingest.auth;
    await auth.adoptSynced({
      'brand': 'feishu',
      'app_id': 'cli_fixture',
      'app_secret': 'synthetic',
      'open_id': 'person',
      'access_token': 'synthetic',
      'expires_at': _now.add(const Duration(hours: 2)).millisecondsSinceEpoch,
      'refresh_token': 'synthetic',
      'refresh_expires_at': _now
          .add(const Duration(days: 7))
          .millisecondsSinceEpoch,
      'scopes': feishuReadScopes,
    });
    await feishu.ingest.sources.bind(auth.identityKey, auth.generation);
    // The next value's apply reads first (starting the waiting one), then
    // writes the newer one.
    final cleared = {'chats': <String>[], 'all_history': true};
    await set(cleared);
    await pumpEventQueue();
    expect(feishu.ingest.sources.sources, isEmpty);
    expect(binding.read()[feishuChatsKey], cleared);
    expect(await model.changes(), isEmpty);
  });

  test('chat ids take the desktop\'s shape', () {
    expect(
      feishuChatsFrom({
        'chats': ['oc_a-1_B'],
        'all_history': true,
      }),
      isNotNull,
    );
    expect(
      feishuChatsFrom({
        'chats': ['chat-1'],
        'all_history': true,
      }),
      isNull,
    );
  });
}
