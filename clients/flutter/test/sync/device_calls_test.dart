import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/sync/device_calls.dart';
import 'package:nova_mobile/sync/ed25519_sync.dart';
import 'package:nova_mobile/sync/sync_crypto.dart';

final _key = Uint8List.fromList(List.filled(32, 7));
Uint8List _seed(int n) => Uint8List.fromList(List.filled(32, n));
final _seeds = {'a': _seed(1), 'b': _seed(2), 'x': _seed(3)};

/// a and b are members; x holds the content key but is not (a removed
/// device, or a stranger).
String? _signer(String device) => device == 'a' || device == 'b'
    ? b64u(SyncEd25519.publicKey(_seeds[device]!))
    : null;
CallKeys _keysOf(String device, [int epoch = 3]) => (
  space: 'sp1',
  device: device,
  epoch: epoch,
  key: _key,
  seed: _seeds[device]!,
  signer: _signer,
);

/// A frame body as [from] would seal and sign it.
String _frameBody(
  String from,
  String to,
  String id,
  Object? message, [
  Uint8List? seed,
]) {
  final ad = callAd('sp1', from, to, 3, id);
  final m = jsonEncode(message);
  return sealRecord(
    _key,
    ad,
    jsonEncode({
      'm': m,
      'sig': signDetached('$ad\n$m', seed ?? _seeds[from]!, 'nova-call'),
    }),
  );
}

class _Hub implements CallTransport {
  _Hub(this.device, this.net);
  final String device;
  final _Net net;
  @override
  int? epoch = 3;
  @override
  Future<String> send(String to, String id, String body) async {
    if (!net.online.contains(to)) return 'offline';
    net.sent.add((from: device, to: to, id: id, body: body));
    scheduleMicrotask(
      () =>
          net.calls[to]?.receive((from: device, epoch: 3, id: id, body: body)),
    );
    return 'sent';
  }
}

class _Net {
  final online = {'a', 'b'};
  final sent = <({String from, String to, String id, String body})>[];
  final calls = <String, DeviceCalls>{};
  var now = DateTime.fromMillisecondsSinceEpoch(1000000);

  /// Started a moment before the calls it serves (12 §7.1: older calls are
  /// answered `stale`).
  DeviceCalls add(String device, CallHandler handler) {
    now = now.subtract(const Duration(milliseconds: 1));
    final calls = DeviceCalls(
      _Hub(device, this),
      () => _keysOf(device),
      handler,
      now: () => now,
    );
    now = now.add(const Duration(milliseconds: 1));
    return this.calls[device] = calls;
  }
}

Matcher _code(String code) =>
    throwsA(isA<DeviceCallError>().having((e) => e.code, 'code', code));

void main() {
  test('a call returns the callee value or its error code', () async {
    final net = _Net();
    final a = net.add('a', (_, _, _) async => null);
    net.add('b', (from, method, params) async {
      if (method == 'boom') throw StateError('internal detail');
      if (method == 'code') throw const DeviceCallError('denied');
      return {'from': from, 'echo': params};
    });
    expect(
      await a.call('b', 'echo', {
        'x': [1, '日'],
      }),
      {
        'from': 'a',
        'echo': {
          'x': [1, '日'],
        },
      },
    );
    await expectLater(a.call('b', 'boom', null), _code('failed'));
    await expectLater(a.call('b', 'code', null), _code('denied'));
    await expectLater(a.call('b', 'Bad-Method', null), _code('bad_method'));
  });

  test('offline, timeout, disconnect and too large end the call', () async {
    final net = _Net();
    final a = net.add('a', (_, _, _) async => null);
    net.add('b', (_, _, _) => Completer<Object?>().future);
    net.online.remove('b');
    await expectLater(a.call('b', 'ping', null), _code('offline'));
    net.online.add('b');
    await expectLater(
      a.call('b', 'slow', null, timeout: const Duration(milliseconds: 50)),
      _code('timeout'),
    );
    final waiting = a.call('b', 'slow', null);
    // Dropped after sending: it may have run there, so not `offline`.
    scheduleMicrotask(a.disconnected);
    await expectLater(waiting, _code('disconnected'));
    await expectLater(
      a.call('b', 'ping', 'x' * frameLimit),
      _code('too_large'),
    );
  });

  test('a reply too large for one frame becomes too_large', () async {
    final net = _Net();
    final a = net.add('a', (_, _, _) async => null);
    net.add('b', (_, _, _) async => 'y' * frameLimit);
    await expectLater(a.call('b', 'big', null), _code('too_large'));
  });

  test('replayed or stale calls are not run', () async {
    final net = _Net();
    var runs = 0;
    final a = net.add('a', (_, _, _) async => null);
    final b = net.add('b', (_, _, _) async => ++runs);
    expect(await a.call('b', 'count', null), 1);
    final call = net.sent.firstWhere((f) => f.to == 'b');
    b.receive((from: 'a', epoch: 3, id: call.id, body: call.body));
    String stale(int at, String id) => _frameBody('a', 'b', id, {
      'v': 1,
      'kind': 'call',
      'method': 'count',
      'params': null,
      'at': at,
    });
    final now = net.now.millisecondsSinceEpoch;
    const old = 'cBBBBBBBBBBBBBBBBBBBBBB', ahead = 'cCCCCCCCCCCCCCCCCCCCCCC';
    b.receive((from: 'a', epoch: 3, id: old, body: stale(now - 360000, old)));
    b.receive((
      from: 'a',
      epoch: 3,
      id: ahead,
      body: stale(now + 360000, ahead),
    ));
    b.receive((from: 'x', epoch: 3, id: call.id, body: call.body));
    b.receive((from: 'a', epoch: 4, id: call.id, body: call.body));
    await Future<void>.delayed(Duration.zero);
    expect(runs, 1);
    final reply = net.sent.firstWhere((f) => f.from == 'b');
    a.receive((from: 'b', epoch: 3, id: reply.id, body: reply.body));
    expect(await a.call('b', 'count', null), 2);
  });

  test('only the newest epoch carries calls', () async {
    final net = _Net();
    var runs = 0;
    var epoch = 3;
    final b = DeviceCalls(
      _Hub('b', net),
      () => _keysOf('b', epoch),
      (_, _, _) async => ++runs,
      now: () => net.now,
    );
    const id = 'cDDDDDDDDDDDDDDDDDDDDDD';
    final body = _frameBody('a', 'b', id, {
      'v': 1,
      'kind': 'call',
      'method': 'count',
      'params': null,
      'at': net.now.millisecondsSinceEpoch + 1,
    });
    epoch = 4;
    b.receive((from: 'a', epoch: 3, id: id, body: body));
    await Future<void>.delayed(Duration.zero);
    expect(runs, 0);
    await expectLater(b.call('a', 'ping', null), _code('offline'));
    // Reconnected to a newer epoch before the rekey arrived: the older-epoch
    // call is still not run.
    epoch = 3;
    final hub = _Hub('b', net)..epoch = 4;
    final c = DeviceCalls(
      hub,
      () => _keysOf('b'),
      (_, _, _) async => ++runs,
      now: () => net.now,
    );
    c.receive((from: 'a', epoch: 3, id: id, body: body));
    await Future<void>.delayed(Duration.zero);
    expect(runs, 0);
    // A destination the hub would reject as malformed never leaves.
    final healthy = _Net();
    final a = healthy.add('a', (_, _, _) async => null);
    await expectLater(a.call('bad id', 'ping', null), _code('offline'));
    expect(healthy.sent, isEmpty);
  });

  test('only signed frames from current members are run', () async {
    final net = _Net();
    var runs = 0;
    final b = net.add('b', (_, _, _) async => ++runs);
    final call = {
      'v': 1,
      'kind': 'call',
      'method': 'count',
      'params': null,
      'at': net.now.millisecondsSinceEpoch + 1,
    };
    // x holds the content key but is not a member; then x speaks as a; then
    // an unsigned frame.
    const i1 = 'cEEEEEEEEEEEEEEEEEEEEEE', i2 = 'cFFFFFFFFFFFFFFFFFFFFFF';
    const i3 = 'cGGGGGGGGGGGGGGGGGGGGGG', i4 = 'cHHHHHHHHHHHHHHHHHHHHHH';
    b.receive((
      from: 'x',
      epoch: 3,
      id: i1,
      body: _frameBody('x', 'b', i1, call),
    ));
    b.receive((
      from: 'a',
      epoch: 3,
      id: i2,
      body: _frameBody('a', 'b', i2, call, _seeds['x']),
    ));
    b.receive((
      from: 'a',
      epoch: 3,
      id: i3,
      body: sealRecord(_key, callAd('sp1', 'a', 'b', 3, i3), jsonEncode(call)),
    ));
    await Future<void>.delayed(Duration.zero);
    expect(runs, 0);
    b.receive((
      from: 'a',
      epoch: 3,
      id: i4,
      body: _frameBody('a', 'b', i4, call),
    ));
    await Future<void>.delayed(Duration.zero);
    expect(runs, 1);
  });

  test('a callee serving too many calls at once answers busy', () async {
    final net = _Net();
    final release = <Completer<Object?>>[];
    final a = net.add('a', (_, _, _) async => null);
    final b = net.add('b', (_, _, _) {
      final done = Completer<Object?>();
      release.add(done);
      return done.future;
    });
    final first = [for (var i = 0; i < 8; i++) a.call('b', 'slow', null)];
    await expectLater(a.call('b', 'slow', null), _code('busy'));
    for (final done in release) {
      done.complete(null);
    }
    expect(await Future.wait(first), List.filled(8, null));
    // The refused call, delivered again once there is room, still does not run.
    final refused = net.sent.where((f) => f.to == 'b').elementAt(8);
    b.receive((from: 'a', epoch: 3, id: refused.id, body: refused.body));
    await Future<void>.delayed(Duration.zero);
    expect(release, hasLength(8));
  });

  test('a call is remembered until it can no longer be accepted', () async {
    final net = _Net();
    var runs = 0;
    final b = net.add('b', (_, _, _) async => ++runs);
    const id = 'cJJJJJJJJJJJJJJJJJJJJJJ';
    // Stamped five minutes ahead: valid until ten minutes from now.
    final body = _frameBody('a', 'b', id, {
      'v': 1,
      'kind': 'call',
      'method': 'count',
      'params': null,
      'at': net.now.millisecondsSinceEpoch + 300000,
    });
    b.receive((from: 'a', epoch: 3, id: id, body: body));
    await Future<void>.delayed(Duration.zero);
    net.now = net.now.add(const Duration(minutes: 10));
    b.receive((from: 'a', epoch: 3, id: id, body: body));
    await Future<void>.delayed(Duration.zero);
    expect(runs, 1);
  });

  test('shared vectors open on this side', () {
    final vectors =
        jsonDecode(
              File(
                '../../tests/fixtures/device-calls/v1/vectors.json',
              ).readAsStringSync(),
            )
            as Map<String, dynamic>;
    final key = base64Decode(vectors['key'] as String);
    for (final f in (vectors['frames'] as List).cast<Map<String, dynamic>>()) {
      final ad = callAd(
        f['space'] as String,
        f['from'] as String,
        f['to'] as String,
        f['epoch'] as int,
        f['id'] as String,
      );
      expect(ad, f['ad']);
      final text = openRecord(key, ad, f['body'] as String);
      expect(text, f['plaintext']);
      final signed = jsonDecode(text!) as Map<String, dynamic>;
      expect(signed['m'], f['message']);
      expect(
        verifyDetached(
          signed['sig'] as String,
          '$ad\n${signed['m']}',
          f['signer'] as String,
          'nova-call',
        ),
        isTrue,
      );
    }
  });

  test('a call from before this start is answered stale and not run', () async {
    final net = _Net();
    var runs = 0;
    Map<String, dynamic> call(int at, String id) => {
      'id': id,
      'body': _frameBody('a', 'b', id, {
        'v': 1,
        'kind': 'call',
        'method': 'count',
        'params': null,
        'at': at,
      }),
    };
    // Written and run just before the callee restarted; the hub delivers it
    // again to the new instance.
    const old = 'cKKKKKKKKKKKKKKKKKKKKKK', fresh = 'cLLLLLLLLLLLLLLLLLLLLLL';
    final before = call(net.now.millisecondsSinceEpoch - 1000, old);
    final b = DeviceCalls(
      _Hub('b', net),
      () => _keysOf('b'),
      (_, _, _) async => ++runs,
      now: () => net.now,
    );
    b.receive((from: 'a', epoch: 3, id: old, body: before['body'] as String));
    await Future<void>.delayed(Duration.zero);
    expect(runs, 0);
    final sent = net.sent.single;
    final text = openRecord(
      _key,
      callAd('sp1', 'b', 'a', 3, '$old-r'),
      sent.body,
    );
    final reply =
        jsonDecode((jsonDecode(text!) as Map<String, dynamic>)['m'] as String)
            as Map<String, dynamic>;
    expect([reply['ok'], reply['error']], [false, 'stale']);
    net.now = net.now.add(const Duration(milliseconds: 1));
    final after = call(net.now.millisecondsSinceEpoch, fresh);
    b.receive((from: 'a', epoch: 3, id: fresh, body: after['body'] as String));
    await Future<void>.delayed(Duration.zero);
    expect(runs, 1);
  });

  test('shared acceptance vectors decide alike on this side', () {
    final vectors =
        jsonDecode(
              File(
                '../../tests/fixtures/device-calls/v1/acceptance.json',
              ).readAsStringSync(),
            )
            as Map<String, dynamic>;
    for (final c in (vectors['cases'] as List).cast<Map<String, dynamic>>()) {
      expect(
        callAcceptance(c['started'] as int, c['now'] as int, c['at'] as num),
        c['outcome'],
        reason: c['name'] as String,
      );
    }
  });
}
