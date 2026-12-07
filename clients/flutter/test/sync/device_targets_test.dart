import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/sync/background_owner.dart';
import 'package:nova_mobile/sync/device_targets.dart';
import 'package:nova_mobile/sync/owner_prefs.dart';
import 'package:nova_mobile/sync/settings_sync.dart';

// Board cross-device-1206: one device list for every picker, and the two
// owner choices kept apart.

void main() {
  final now = DateTime(2026, 12, 6, 12);

  List<SpaceDevice> devices() => spaceDevices(
    self: 'me',
    selfKind: 'phone',
    members: ['zz-imac', 'me', 'mac'],
    names: {'mac': 'MacBook Pro', 'zz-imac': '公司 iMac'},
    models: {'mac': 'Mac'},
    kinds: {'zz-imac': 'desktop'},
    seen: {
      'mac': (at: now.subtract(const Duration(minutes: 2)), kind: 'desktop'),
      'zz-imac': (at: now.subtract(const Duration(hours: 2)), kind: null),
    },
  );

  test('this device first, the others by name, online within 5 minutes', () {
    final list = devices();
    expect(list.map((d) => d.device), ['me', 'mac', 'zz-imac']);
    expect(list.first.here, isTrue);
    expect(deviceOnline(list[0], now: now), isTrue);
    expect(deviceOnline(list[1], now: now), isTrue);
    expect(deviceOnline(list[2], now: now), isFalse);
    expect(delegateTargets(list).map((t) => t.device), ['mac', 'zz-imac']);
    expect(hasOtherDevices(list), isTrue);
  });

  test('alone, there are no other devices and nowhere to hand work', () {
    final alone = spaceDevices(
      self: 'me',
      selfKind: 'phone',
      members: ['me'],
      names: const {},
    );
    expect(hasOtherDevices(alone), isFalse);
    expect(autoTarget(alone), isNull);
  });

  test('automatic prefers an online computer, else any computer', () {
    expect(autoTarget(devices(), now: now)!.device, 'mac');
    final later = now.add(const Duration(hours: 1));
    // Both offline: the first computer by name.
    expect(autoTarget(devices(), now: later)!.device, 'mac');
  });

  test('a member without a name yet shows a short id', () {
    final list = spaceDevices(
      self: 'me',
      selfKind: 'phone',
      members: ['me', 'abcdef'],
      names: const {},
    );
    expect(list.last.name, 'ABCD');
  });

  test(
    'memories and the rest are chosen apart and travel as two keys',
    () async {
      final dir = await Directory.systemTemp.createTemp('owner-prefs');
      addTearDown(() => dir.delete(recursive: true));
      OwnerPrefsStore.reset();
      final store = OwnerPrefsStore.of(dir);
      expect(store.of(BackgroundWork.extraction), 'auto');
      await store.set(BackgroundWork.extraction, 'mac');
      expect(store.of(BackgroundWork.all), 'auto');
      // The same file and shape as the desktop keeps.
      expect(
        File('${dir.path}/owner-preference.json').readAsStringSync(),
        '{"preference":"auto","extraction":"mac"}',
      );
      OwnerPrefsStore.reset();
      expect(OwnerPrefsStore.of(dir).of(BackgroundWork.extraction), 'mac');
      expect(
        validSettingOp({
          'type': 'setting.set',
          'key': extractionOwnerKey,
          'value': 'mac',
        }),
        isTrue,
      );
      expect(
        validSettingOp({
          'type': 'setting.set',
          'key': extractionOwnerKey,
          'value': 3,
        }),
        isFalse,
      );
    },
  );

  test('ids that share their first four characters get as many more as it '
      'takes', () {
    final list = spaceDevices(
      self: 'me',
      selfKind: 'phone',
      members: ['me', 'abcd1x', 'abcd2y'],
      names: {'abcd1x': 'Mac', 'abcd2y': 'Mac'},
    );
    expect(list.skip(1).map((d) => d.name), ['Mac (ABCD1)', 'Mac (ABCD2)']);
    expect(shortIds(['abcd', 'abcdef']), {'abcd': 'ABCD', 'abcdef': 'ABCDE'});
  });
}
