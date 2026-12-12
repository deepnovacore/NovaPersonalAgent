import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/space/push_client.dart';
import 'package:nova_mobile/sync/space_sync.dart' show BindingStore;

class _Bindings implements BindingStore {
  final values = <String, String>{};
  @override
  Future<String?> read(String key) async => values[key];
  @override
  Future<void> write(String key, String? value) async =>
      value == null ? values.remove(key) : values[key] = value;
}

class _Platform implements PushPlatform {
  _Platform(this.current);
  Map<String, dynamic>? current;
  final controller = StreamController<Map<String, dynamic>>.broadcast();
  final done = <(int, bool)>[];
  var asked = 0;
  @override
  Future<Map<String, dynamic>?> token() async {
    asked++;
    return current;
  }

  @override
  Stream<Map<String, dynamic>> get events => controller.stream;
  @override
  Future<void> wakeDone({required int id, required bool synced}) async =>
      done.add((id, synced));

  /// Notice keys the native side holds, by handle (12 §2.7.1).
  final keys = <String, String>{};
  @override
  Future<void> configureSpace({
    required String handle,
    required String key,
  }) async => keys[handle] = key;
  @override
  Future<void> removeSpace(String handle) async => keys.remove(handle);
  @override
  Future<void> setNoticePrefs({
    required bool showContent,
    String? quietStart,
    String? quietEnd,
  }) async {}
}

/// The gateway's side of 12 §2.7, recording each call.
class _Gateway {
  final calls = <String>[];
  final bodies = <Map<String, dynamic>?>[];
  var next = 0;
  final live = <String, String>{};
  Object? fail;

  Future<Map<String, dynamic>> call(
    String method,
    Uri url, {
    String? token,
    Map<String, dynamic>? body,
  }) async {
    expect(url.origin, 'https://push.example.invalid');
    calls.add('$method ${url.path}');
    final grant = body?['grant'];
    bodies.add(body == null ? null : ({...body}..remove('grant')));
    if (fail != null) throw fail!;
    if (method != 'DELETE' &&
        !(grant is String && grant.startsWith('grant-'))) {
      throw const PushGatewayFailure(401);
    }
    if (method == 'POST') {
      final handle = 'h${next++}';
      live[handle] = 'c$handle';
      return {'handle': handle, 'credential': 'c$handle', 'expiresAt': 0};
    }
    final handle = url.pathSegments.last;
    if (live[handle] != token) throw const PushGatewayFailure(401);
    if (method == 'DELETE') live.remove(handle);
    return {'handle': handle};
  }
}

void main() {
  late _Bindings store;
  late _Platform platform;
  late _Gateway gateway;
  late List<Map<String, String>> hub;
  late int rounds;
  late int grants;
  var hubDisabled = false;
  Object? hubFailure;
  Object? grantFailure;
  late DateTime now;
  Object? roundFailure;
  var epoch = 1;
  late List<String> published;

  SpacePush push({String gatewayUrl = 'https://push.example.invalid'}) =>
      SpacePush(
        localSpace: 'space-1',
        store: store,
        setHubTarget: (target) async {
          if (hubFailure != null) throw hubFailure!;
          hub.add(target);
        },
        getGrant: () async {
          grants++;
          if (grantFailure != null) throw grantFailure!;
          return hubDisabled ? null : 'grant-$grants';
        },
        onWake: () async {
          rounds++;
          if (roundFailure != null) throw roundFailure!;
        },
        epoch: () => epoch,
        onNoticeKey: published.add,
        gatewayUrl: gatewayUrl,
        platform: platform,
        request: gateway.call,
        now: () => now,
      );

  setUp(() {
    store = _Bindings();
    platform = _Platform({'provider': 'fcm', 'token': 'device-token'});
    gateway = _Gateway();
    hub = [];
    rounds = 0;
    grants = 0;
    hubDisabled = false;
    hubFailure = null;
    grantFailure = null;
    now = DateTime.utc(2026, 12, 3);
    roundFailure = null;
    epoch = 1;
    published = [];
  });

  test('notice key: made once, held natively under the handle, published; '
      'replaced after a new epoch; forgotten with the Space', () async {
    final p = push();
    await p.start();
    expect(platform.keys.keys, ['h0']);
    final first = platform.keys['h0']!;
    expect(published, [first]);
    expect(RegExp(r'^[A-Za-z0-9_-]{43}$').hasMatch(first), isTrue);
    // A later open within the renewal day: same key, published again.
    await p.refresh();
    expect(published, [first, first]);
    expect(gateway.calls, ['POST /v1/registrations']);
    // A member was removed (new epoch): a new key, the old one never again.
    epoch = 2;
    await p.refresh();
    expect(platform.keys['h0'], isNot(first));
    expect(published.last, platform.keys['h0']);
    // A new handle (re-registration) takes the key along and drops the old.
    final key = platform.keys['h0']!;
    gateway.live.clear();
    now = now.add(const Duration(days: 2));
    await p.refresh();
    expect(platform.keys, {'h1': key});
    p.stop();
    await SpacePush.forget(
      'space-1',
      store,
      request: gateway.call,
      platform: platform,
    );
    expect(platform.keys, isEmpty);
    expect(store.values.keys.where((k) => k.contains('notice')), isEmpty);
  });

  test('without a configured gateway nothing is asked or sent', () async {
    await push(gatewayUrl: '').start();
    expect(platform.asked, 0);
    expect(gateway.calls, isEmpty);
    expect(platform.controller.hasListener, isFalse);
  });

  test(
    'registers the token and hands the hub only the handle and credential',
    () async {
      final p = push();
      await p.start();
      expect(gateway.calls, ['POST /v1/registrations']);
      expect(gateway.bodies.single, {
        'provider': 'fcm',
        'token': 'device-token',
      });
      expect(hub, [
        {'handle': 'h0', 'credential': 'ch0'},
      ]);
      expect(hub.single.values, isNot(contains('device-token')));
      final saved = jsonDecode(store.values['nova.push.wake.space-1']!) as Map;
      expect(saved['handle'], 'h0');
      p.stop();

      // The next cold start within a day renews at the gateway anyway (the
      // handle may have been dropped) and hands the hub the target again.
      gateway.calls.clear();
      final again = push();
      await again.start();
      expect(gateway.calls, ['PUT /v1/registrations/h0']);
      expect(hub, [
        {'handle': 'h0', 'credential': 'ch0'},
        {'handle': 'h0', 'credential': 'ch0'},
      ]);
      again.stop();

      // A day later the lease is renewed under the same handle, and the hub told again.
      now = now.add(const Duration(days: 1));
      gateway.calls.clear();
      final later = push();
      await later.start();
      expect(gateway.calls, ['PUT /v1/registrations/h0']);
      expect(hub.last, {'handle': 'h0', 'credential': 'ch0'});
      later.stop();
    },
  );

  test(
    'a new token renews the same handle; a refused handle registers anew',
    () async {
      final p = push();
      await p.start();
      platform.controller.add({
        'type': 'token',
        'provider': 'fcm',
        'token': 'rotated',
      });
      await pumpEventQueue();
      await p.register({'provider': 'fcm', 'token': 'rotated'});
      expect(gateway.calls, [
        'POST /v1/registrations',
        'PUT /v1/registrations/h0',
      ]);
      expect(gateway.bodies.last, {'provider': 'fcm', 'token': 'rotated'});
      // The repeated `rotated` is fresh at the gateway; only the hub is told again.
      expect(hub.map((t) => t['handle']), ['h0', 'h0', 'h0']);

      // The gateway dropped h0 (a dead token): a fresh handle reaches the hub.
      gateway.live.clear();
      await p.register({'provider': 'fcm', 'token': 'third'});
      expect(gateway.calls.skip(2), [
        'PUT /v1/registrations/h0',
        'POST /v1/registrations',
      ]);
      expect(hub.last, {'handle': 'h1', 'credential': 'ch1'});
      p.stop();
    },
  );

  test(
    'APNs registrations name the environment the build is signed for',
    () async {
      platform.current = {'provider': 'apns', 'token': 'apns-token'};
      final p = push();
      await p.start();
      // Tests run in debug mode: a development-signed build.
      expect(gateway.bodies.single, {
        'provider': 'apns',
        'token': 'apns-token',
        'environment': 'sandbox',
      });
      p.stop();
    },
  );

  test('a token that arrives later is registered then', () async {
    platform.current = null;
    final p = push();
    await p.start();
    expect(gateway.calls, isEmpty);
    platform.controller.add({
      'type': 'token',
      'provider': 'fcm',
      'token': 'late',
    });
    await pumpEventQueue();
    expect(gateway.calls, ['POST /v1/registrations']);
    expect(hub, hasLength(1));
    p.stop();
  });

  test(
    'a failing gateway or hub is skipped and retried on the next open',
    () async {
      gateway.fail = const PushGatewayFailure(503);
      final p = push();
      await p.start();
      expect(hub, isEmpty);
      expect(store.values, isEmpty);
      p.stop();
      gateway.fail = null;
      final again = push();
      await again.start();
      expect(hub, hasLength(1));
      again.stop();
    },
  );

  test('a wakeup runs one sync round and closes the OS window', () async {
    final p = push();
    await p.start();
    platform.controller.add({'type': 'wake', 'id': 1});
    await pumpEventQueue();
    expect(rounds, 1);
    expect(platform.done, [(1, true)]);

    roundFailure = StateError('offline');
    platform.controller.add({'type': 'wake', 'id': 2});
    await pumpEventQueue();
    expect(rounds, 2);
    expect(platform.done, [(1, true), (2, false)]);

    // Android's "messages were dropped": a round, no window to close.
    roundFailure = null;
    platform.controller.add({'type': 'syncRequired'});
    await pumpEventQueue();
    expect(rounds, 3);
    expect(platform.done, hasLength(2));

    // Stopped (sync detached): wakeups no longer reach this Space.
    p.stop();
    platform.controller.add({'type': 'wake'});
    await pumpEventQueue();
    expect(rounds, 3);
  });

  test('only an HTTPS (or loopback) gateway is used', () async {
    expect(SpacePush.usableGateway('https://push.example.invalid'), isTrue);
    expect(SpacePush.usableGateway('http://127.0.0.1:8788'), isTrue);
    expect(SpacePush.usableGateway('http://push.example.invalid'), isFalse);
    expect(SpacePush.usableGateway('push.example.invalid'), isFalse);
    await push(gatewayUrl: 'http://push.example.invalid').start();
    expect(platform.asked, 0);
    await expectLater(
      gatewayRequest(
        'POST',
        Uri.parse('http://push.example.invalid/v1/registrations'),
      ),
      throwsA(isA<PushGatewayFailure>()),
    );
  });

  test('a return to the foreground renews once a day is up', () async {
    final p = push();
    await p.start();
    await p.refresh();
    expect(gateway.calls, ['POST /v1/registrations']);
    now = now.add(const Duration(days: 1));
    await p.refresh();
    expect(gateway.calls, [
      'POST /v1/registrations',
      'PUT /v1/registrations/h0',
    ]);
    p.stop();
    await p.refresh();
    expect(gateway.calls, hasLength(2));
  });

  test('a gateway behind a path prefix keeps it on every call', () async {
    expect(
      SpacePush.usableGateway('https://push.example.invalid/space/push'),
      isTrue,
    );
    final p = push(gatewayUrl: 'https://push.example.invalid/space/push');
    await p.start();
    now = now.add(const Duration(days: 1));
    await p.refresh();
    p.stop();
    await SpacePush.forget('space-1', store, request: gateway.call);
    expect(gateway.calls, [
      'POST /space/push/v1/registrations',
      'PUT /space/push/v1/registrations/h0',
      'DELETE /space/push/v1/registrations/h0',
    ]);
  });

  test('forget drops the gateway handle and the local record', () async {
    final p = push();
    await p.start();
    p.stop();
    await SpacePush.forget('space-1', store, request: gateway.call);
    expect(gateway.calls.last, 'DELETE /v1/registrations/h0');
    expect(gateway.live, isEmpty);
    expect(store.values, isEmpty);
    // Nothing registered: nothing to do, and never a throw.
    await SpacePush.forget('space-1', store, request: gateway.call);
    expect(gateway.calls, hasLength(2));
  });

  test(
    'a cold start replaces a handle the gateway dropped, the same day',
    () async {
      final p = push();
      await p.start();
      p.stop();
      // A dead-token answer made the gateway forget every handle of this device.
      gateway.live.clear();
      gateway.calls.clear();
      final again = push();
      await again.start();
      expect(gateway.calls, [
        'PUT /v1/registrations/h0',
        'POST /v1/registrations',
      ]);
      expect(hub.last, {'handle': 'h1', 'credential': 'ch1'});
      again.stop();
    },
  );

  test(
    'a foreground return within the day only hands the hub the target',
    () async {
      final p = push();
      await p.start();
      gateway.calls.clear();
      await p.refresh();
      expect(gateway.calls, isEmpty);
      expect(hub, hasLength(2));
      expect(hub.last, {'handle': 'h0', 'credential': 'ch0'});
      p.stop();
    },
  );

  test(
    'a hub that refuses the target never holds back a new notification key',
    () async {
      final p = push();
      await p.start();
      final first = published.last;
      // A member left (new epoch) while the hub is unreachable.
      epoch = 2;
      hubFailure = StateError('hub down');
      await p.refresh();
      expect(published.last, isNot(first));
      expect(platform.keys['h0'], published.last);
      // A cold start with the hub still down: the key stays maintained too.
      p.stop();
      final second = published.last;
      epoch = 3;
      final again = push();
      await again.start();
      expect(published.last, isNot(second));
      expect(platform.keys['h0'], published.last);
      again.stop();
    },
  );

  test(
    'a token that arrives later as an event still gets the cold-start renewal',
    () async {
      final p = push();
      await p.start();
      p.stop();
      gateway.live.clear();
      gateway.calls.clear();
      platform.current = null;
      final again = push();
      await again.start();
      expect(gateway.calls, isEmpty);
      await again.register({'provider': 'fcm', 'token': 'device-token'});
      expect(gateway.calls, [
        'PUT /v1/registrations/h0',
        'POST /v1/registrations',
      ]);
      expect(hub.last, {'handle': 'h1', 'credential': 'ch1'});
      again.stop();
    },
  );

  test('a replacement handle is kept even when the hub refuses it', () async {
    final p = push();
    await p.start();
    p.stop();
    gateway.live.clear();
    hubFailure = StateError('hub down');
    final again = push();
    await again.start();
    final saved = jsonDecode(store.values['nova.push.wake.space-1']!) as Map;
    expect(saved['handle'], 'h1');
    // The hub is back: the next foreground return hands it the new handle,
    // with no second registration at the gateway.
    hubFailure = null;
    gateway.calls.clear();
    await again.refresh();
    expect(gateway.calls, isEmpty);
    expect(hub.last, {'handle': 'h1', 'credential': 'ch1'});
    again.stop();
  });

  test(
    'without a grant on a cold start the key still follows the epoch',
    () async {
      final p = push();
      await p.start();
      p.stop();
      final before = published.last;
      epoch = 2;
      grantFailure = StateError('offline');
      final again = push();
      await again.start();
      expect(published.last, isNot(before));
      expect(platform.keys['h0'], published.last);
      again.stop();
    },
  );

  test(
    'a hub that sends no grant still lets the key follow the epoch',
    () async {
      final p = push();
      await p.start();
      p.stop();
      final before = published.last;
      epoch = 2;
      hubDisabled = true;
      final again = push();
      await again.start();
      expect(published.last, isNot(before));
      expect(platform.keys['h0'], published.last);
      again.stop();
    },
  );

  test('a stopped instance never registers a new handle', () async {
    final p = push();
    await p.start();
    gateway.live.clear();
    gateway.calls.clear();
    final again = push();
    final run = again.start();
    again.stop();
    await run;
    expect(gateway.calls.where((c) => c.startsWith('POST')), isEmpty);
    p.stop();
  });
}
