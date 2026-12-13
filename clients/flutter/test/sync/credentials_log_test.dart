import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/ledger/replay.dart' show Json;
import 'package:nova_mobile/sync/credentials_log.dart';
import 'package:nova_mobile/sync/op_log.dart';
import 'package:nova_mobile/sync/work_log.dart';

import '../support/sync_fake_hub.dart';

// 17-credential-sync-spec.md on the phone: the shared vectors, and devices on
// the in-process hub. Mirrors runtime/test/credentials-log.test.ts.

Object? _plain(Object? v) => jsonDecode(jsonEncode(v));
final _vectors =
    jsonDecode(
          File(
            '../../tests/fixtures/credentials/v1/vectors.json',
          ).readAsStringSync(),
        )
        as Json;

class _None implements CredentialBinding {
  @override
  Future<Map<String, LocalCredential>> read() async => {};
  @override
  Future<void> write(Map<String, LocalCredential?> values) async {}
}

/// A device's own credential store, as its binding sees it.
class _Store implements CredentialBinding {
  final values = <String, LocalCredential>{};
  final refuse = <String>{};
  var failWrites = false;
  String? failOn;
  @override
  Future<Map<String, LocalCredential>> read() async => {
    for (final e in values.entries)
      e.key: (kind: e.value.kind, value: _plain(e.value.value) as Json),
  };
  @override
  Future<void> write(Map<String, LocalCredential?> changes) async {
    if (failWrites) throw StateError('offline');
    for (final MapEntry(key: id, :value) in changes.entries) {
      if (id == failOn) throw StateError('offline');
      if (refuse.contains(id)) continue;
      if (value == null) {
        values.remove(id);
      } else {
        values[id] = value;
      }
    }
  }
}

class _Device {
  _Device(this.hubs, Keyring keys, this.name)
    : credentials = CredentialsModel(_Store()),
      work = WorkModel(name) {
    final identity = FakeIdentity(name, keys);
    OpLog open(String log, LogModel model) => OpLog.open(
      name: log,
      space: 'space-1',
      model: model,
      options: OpLogOptions(
        identity: identity,
        save: (_) {},
        maxEntryBytes: hubs.$1.maxEntryBytes,
      ),
    );
    logs = (open('credentials', credentials), open('work', work));
  }
  final (FakeHub, FakeHub) hubs;
  final String name;
  final CredentialsModel credentials;
  final WorkModel work;
  late final (OpLog, OpLog) logs;
  _Store get store => credentials.binding as _Store;
  Future<void> round() async {
    await logs.$1.sync(hubs.$1.as(name));
    await logs.$2.sync(hubs.$2.as(name));
  }
}

(_Device, _Device, FakeHub) _pair() {
  final hubs = (FakeHub('space-1'), FakeHub('space-1'));
  final keys = Keyring();
  return (_Device(hubs, keys, 'a'), _Device(hubs, keys, 'b'), hubs.$1);
}

final _deepseek = apiKeyId('https://api.deepseek.com');
LocalCredential _key(String k) => (
  kind: 'api_key',
  value: {'endpoint': 'https://api.deepseek.com', 'key': k},
);
final _account = chatGptId('user-1');
LocalCredential _tokens(int n) => (
  kind: 'chatgpt',
  value: {
    'subject': 'user-1',
    'clientId': 'c',
    'accessToken': 'a$n',
    'refreshToken': 'r$n',
    'scopes': ['x'],
    'expiresAt': n,
  },
);
Object? _local(LocalCredential? c) =>
    c == null ? null : {'kind': c.kind, 'value': _plain(c.value)};

void main() {
  test('shared vectors: ids', () {
    for (final v in (_vectors['ids'] as List).cast<Json>()) {
      expect(
        v['endpoint'] != null
            ? apiKeyId(v['endpoint'] as String)
            : chatGptId(v['subject'] as String),
        v['id'],
      );
    }
  });

  test(
    'shared vectors: every credential ends with the expected entry',
    () async {
      final scenarios = (_vectors['scenarios'] as List).cast<Json>();
      expect(scenarios.length, greaterThanOrEqualTo(6));
      for (final s in scenarios) {
        final model = CredentialsModel(_None());
        await model.apply([
          for (final o in (s['ops'] as List).cast<Json>())
            if (model.valid(o['op'] as Json))
              (op: o['op'] as Json, from: o['from'] as String, own: false),
        ]);
        expect(
          _plain(model.snapshot()['credentials']),
          s['expect'],
          reason: s['name'] as String,
        );
      }
    },
  );

  test('shared vectors: refresh steps', () {
    for (final v in (_vectors['refresh'] as List).cast<Json>()) {
      expect(
        refreshStep(
          members: v['members'] as int,
          generation: v['generation'] as int?,
          start: v['start'] as int?,
          standing: v['standing'] == null
              ? null
              : ClaimStanding.values.byName(v['standing'] as String),
        ),
        v['step'],
        reason: jsonEncode(v),
      );
    }
  });

  test(
    'a key saved on one device reaches the other; removing it removes it there',
    () async {
      final (a, b, hub) = _pair();
      a.store.values[_deepseek] = _key('sk-1');
      await a.round();
      await b.round();
      expect(_local(b.store.values[_deepseek]), _local(_key('sk-1')));
      await a.round();
      expect(hub.snapshot, isNotNull);
      expect(hub.entries, isEmpty);

      b.store.values[_deepseek] = _key('sk-2');
      await b.round();
      await a.round();
      expect(_local(a.store.values[_deepseek]), _local(_key('sk-2')));
      expect(a.credentials.entry(_deepseek)?['generation'], 2);

      a.store.values.remove(_deepseek);
      await a.round();
      await b.round();
      expect(b.store.values[_deepseek], isNull);
      expect(_plain(b.credentials.entry(_deepseek)), {
        'kind': 'api_key',
        'generation': 3,
        'deleted': true,
      });
    },
  );

  test('a real Feishu login, about 18 KB with its JWT tokens, reaches the '
      'other device', () async {
    final (a, b, _) = _pair();
    final token = 'eyJ${'a' * 8900}';
    final login = <String, dynamic>{
      'brand': 'feishu',
      'app_id': 'cli_fixture',
      'app_secret': 'synthetic',
      'open_id': 'ou_person',
      'access_token': token,
      'expires_at': 1765000000000,
      'refresh_token': 'r-$token',
      'refresh_expires_at': 1766000000000,
      'scopes': ['offline_access', 'im:chat:read'],
    };
    expect(utf8.encode(canonCredential(login)).length, greaterThan(16 * 1024));
    a.store.values[connectorId('feishu')] = (kind: 'connector', value: login);
    await a.round();
    await b.round();
    expect(
      _local(b.store.values[connectorId('feishu')]),
      _local((kind: 'connector', value: login)),
    );
  });

  test(
    'a device that just joined takes the Space value over its own',
    () async {
      final (a, b, _) = _pair();
      a.store.values[_deepseek] = _key('space');
      await a.round();
      b.store.values[_deepseek] = _key('mine');
      await b.round();
      await a.round();
      expect(_local(b.store.values[_deepseek]), _local(_key('space')));
      expect(_local(a.store.values[_deepseek]), _local(_key('space')));
    },
  );

  test('both change at once: the later in hub order wins on both', () async {
    final (a, b, _) = _pair();
    a.store.values[_deepseek] = _key('one');
    await a.round();
    await b.round();
    a.store.values[_deepseek] = _key('from-a');
    b.store.values[_deepseek] = _key('from-b');
    await a.round();
    await b.round();
    await a.round();
    expect(_local(a.store.values[_deepseek]), _local(_key('from-b')));
    expect(_local(b.store.values[_deepseek]), _local(_key('from-b')));
    expect(_plain(a.credentials.snapshot()), _plain(b.credentials.snapshot()));
  });

  test(
    'a value this device has no place for is never sent back as removed',
    () async {
      final (a, b, _) = _pair();
      final notion = 'notion.workspace-1';
      b.store.refuse.add(notion);
      a.store.values[notion] = (kind: 'notion', value: {'token': 't'});
      await a.round();
      await b.round();
      await b.round();
      expect(b.store.values[notion], isNull);
      await a.round();
      expect(a.store.values[notion]?.value['token'], 't');
    },
  );

  test(
    'a device that joins holding a key the Space removed drops it; one added after that is sent',
    () async {
      final (a, b, _) = _pair();
      a.store.values[_deepseek] = _key('old');
      await a.round();
      a.store.values.remove(_deepseek);
      await a.round();
      b.store.values[_deepseek] = _key('old');
      await b.round();
      await b.round();
      expect(b.store.values[_deepseek], isNull);
      await a.round();
      expect(a.store.values[_deepseek], isNull);

      b.store.values[_deepseek] = _key('new');
      await b.round();
      await a.round();
      expect(_local(a.store.values[_deepseek]), _local(_key('new')));
      expect(a.credentials.entry(_deepseek)?['generation'], 3);
    },
  );

  test(
    "a failed adoption keeps the round's own changes for the next round",
    () async {
      final (a, b, _) = _pair();
      final openai = apiKeyId('https://api.openai.com/v1');
      a.store.values[_deepseek] = _key('space');
      await a.round();
      b.store.refuse.add(_deepseek);
      await b.round();
      b.store.refuse.clear();
      b.store.values[_deepseek] = _key('mine');
      b.store.values[openai] = (
        kind: 'api_key',
        value: {'endpoint': 'https://api.openai.com/v1', 'key': 'sk-o'},
      );
      b.store.failWrites = true;
      await expectLater(b.credentials.changes(), throwsA(isA<StateError>()));
      b.store.failWrites = false;
      await b.round();
      await a.round();
      expect(a.store.values[openai]?.value['key'], 'sk-o');
      expect(_local(b.store.values[_deepseek]), _local(_key('space')));
    },
  );

  test(
    'a write that fails halfway keeps what it stored as reconciled: a removal from elsewhere still lands',
    () async {
      final (a, b, _) = _pair();
      final openai = apiKeyId('https://api.openai.com/v1');
      LocalCredential o(String k) => (
        kind: 'api_key',
        value: {'endpoint': 'https://api.openai.com/v1', 'key': k},
      );
      a.store.values[_deepseek] = _key('v1');
      a.store.values[openai] = o('v1');
      await a.round();
      await b.round();
      a.store.values[_deepseek] = _key('v2');
      a.store.values[openai] = o('v2');
      await a.round();
      b.store.failOn = openai;
      var saves = 0;
      b.credentials.onLanded = () => saves++;
      await expectLater(b.round(), throwsA(isA<StateError>()));
      // Saved at once, so a restart before the retry keeps it.
      expect(saves, 1);
      expect(_local(b.store.values[_deepseek]), _local(_key('v2')));
      a.store.values.remove(_deepseek);
      await a.round();
      b.store.failOn = null;
      await b.round();
      await a.round();
      expect(b.store.values[_deepseek], isNull);
      expect(a.store.values[_deepseek], isNull);
      expect(_local(b.store.values[openai]), _local(o('v2')));
    },
  );

  test(
    'two devices due to refresh at once: one refreshes, the other gets its new token',
    () async {
      final (a, b, _) = _pair();
      a.store.values[_account] = _tokens(1);
      await a.round();
      await b.round();
      expect(_local(b.store.values[_account]), _local(_tokens(1)));

      var refreshed = 0;
      Future<RefreshDecision> due(_Device d) async {
        final decision = await CredentialRefresher(
          credentials: () => d.credentials,
          work: () => d.work,
          members: () => 2,
          claimTimeout: const Duration(seconds: 5),
          valueTimeout: const Duration(seconds: 5),
        ).decide(_account);
        if (decision == RefreshDecision.refresh) {
          refreshed += 1;
          d.store.values[_account] = _tokens(2);
        }
        return decision;
      }

      final decisions = Future.wait([due(a), due(b)]);
      var settled = false;
      unawaited(decisions.then((_) => settled = true));
      for (var i = 0; i < 10 && !settled; i++) {
        await a.round();
        await b.round();
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      final result = await decisions;
      expect(result.toSet(), {
        RefreshDecision.refresh,
        RefreshDecision.updated,
      });
      expect(refreshed, 1);
      await a.round();
      await b.round();
      expect(_local(a.store.values[_account]), _local(_tokens(2)));
      expect(_local(b.store.values[_account]), _local(_tokens(2)));
      expect(a.credentials.entry(_account)?['generation'], 2);
      expect(b.credentials.entry(_account)?['generation'], 2);
    },
  );

  test('alone, or with no hub to claim on', () async {
    final (a, _, _) = _pair();
    a.store.values[_account] = _tokens(1);
    await a.round();
    expect(
      await CredentialRefresher(
        credentials: () => a.credentials,
        work: () => a.work,
        members: () => 1,
      ).decide(_account),
      RefreshDecision.refresh,
    );
    await expectLater(
      CredentialRefresher(
        credentials: () => a.credentials,
        work: () => a.work,
        members: () => 2,
        claimTimeout: const Duration(milliseconds: 30),
      ).decide(_account),
      throwsA(isA<CredentialRefreshUnavailable>()),
    );
  });

  test('before a synced Space\'s logs are read, the refresher waits for '
      'them instead of refreshing alone', () async {
    var ready = false;
    final waiting = CredentialRefresher(
      credentials: () => null,
      work: () => null,
      members: () => 1,
      ready: () => ready,
      claimTimeout: const Duration(seconds: 2),
    );
    final decision = waiting.decide(chatGptId('subject'));
    Timer(const Duration(milliseconds: 300), () => ready = true);
    expect(await decision, RefreshDecision.refresh);
    final never = CredentialRefresher(
      credentials: () => null,
      work: () => null,
      members: () => 1,
      ready: () => false,
      claimTimeout: const Duration(milliseconds: 300),
    );
    await expectLater(
      never.decide(chatGptId('subject')),
      throwsA(isA<CredentialRefreshUnavailable>()),
    );
  });
}
