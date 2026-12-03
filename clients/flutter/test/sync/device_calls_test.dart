import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/sync/device_calls.dart';
import 'package:nova_mobile/sync/sync_crypto.dart';

final _key = Uint8List.fromList(List.filled(32, 7));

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

  DeviceCalls add(String device, CallHandler handler) =>
      calls[device] = DeviceCalls(
        _Hub(device, this),
        () => (space: 'sp1', device: device, epoch: 3, key: _key),
        handler,
        now: () => now,
      );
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
    scheduleMicrotask(a.disconnected);
    await expectLater(waiting, _code('offline'));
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
    String stale(int at, String id) => sealRecord(
      _key,
      callAd('sp1', 'a', 'b', 3, id),
      jsonEncode({
        'v': 1,
        'kind': 'call',
        'method': 'count',
        'params': null,
        'at': at,
      }),
    );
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
      () => (space: 'sp1', device: 'b', epoch: epoch, key: _key),
      (_, _, _) async => ++runs,
      now: () => net.now,
    );
    const id = 'cDDDDDDDDDDDDDDDDDDDDDD';
    final body = sealRecord(
      _key,
      callAd('sp1', 'a', 'b', 3, id),
      jsonEncode({
        'v': 1,
        'kind': 'call',
        'method': 'count',
        'params': null,
        'at': net.now.millisecondsSinceEpoch,
      }),
    );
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
      () => (space: 'sp1', device: 'b', epoch: 3, key: _key),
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
      expect(openRecord(key, ad, f['body'] as String), f['plaintext']);
    }
  });
}
