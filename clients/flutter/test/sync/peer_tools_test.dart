import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/agent_core/tool_registry.dart';
import 'package:nova_mobile/personal/life_reducer.dart';
import 'package:nova_mobile/sync/device_calls.dart';
import 'package:nova_mobile/sync/op_log.dart';
import 'package:nova_mobile/sync/peer_tools.dart';
import 'package:nova_mobile/sync/settings_sync.dart';
import 'package:nova_mobile/ui/devices_page.dart' show extractionOffText;

import '../agent_core_test.dart' show MemoryPersistence;
import '../support/sync_fake_hub.dart';

// 15 §P3 on the phone: published tools in the settings log, the peer tools
// in the chat registry, and the callee side.

class _Settings implements SettingsBinding {
  final values = <String, Object?>{};
  @override
  Map<String, Object?> read() => Map.of(values);
  @override
  Future<void> write(Map<String, Object?> next) async => values.addAll(next);
}

const _desktop = DeviceTools(
  kind: 'desktop',
  tools: [
    PeerTool(
      name: 'run_command',
      title: '运行命令',
      description: 'Run a command.',
      parameters: {
        'type': 'object',
        'properties': {
          'command': {'type': 'string'},
        },
        'required': ['command'],
      },
      readonly: false,
    ),
  ],
);

({_Settings settings, SettingsSyncModel model, Future<void> Function() round})
_member(FakeHub hub, Keyring keys, String name, DeviceTools? tools) {
  final settings = _Settings();
  final model = SettingsSyncModel(
    settings,
    device: name,
    self: DeviceInfo(name: '$name device', model: 'x'),
  )..tools = tools;
  final log = OpLog.open(
    name: 'settings',
    space: hub.space,
    model: model,
    options: OpLogOptions(identity: FakeIdentity(name, keys), save: (_) {}),
  );
  return (
    settings: settings,
    model: model,
    round: () => log.sync(hub.as(name)),
  );
}

ToolRegistry _registry({
  List<ExternalToolSource> external = const [],
  bool Function(ToolDefinition, Map<String, dynamic>)? requireApproval,
  List<Map<String, dynamic>>? queries,
}) => ToolRegistry(
  snapshot: emptyLife,
  hasConflict: () => false,
  mutate: (input, {required operationId}) async => {},
  fetch: (_) async => {},
  external: external,
  requireApproval: requireApproval,
  queryNative: queries == null
      ? null
      : (input) async {
          queries.add(input);
          return {'events': <Object?>[]};
        },
);

void main() {
  test('a desktop that learns no memories is read as not extracting', () async {
    final hub = FakeHub('space-1'), keys = Keyring();
    final desktop = _member(hub, keys, 'd', null);
    desktop.model.self = const DeviceInfo(
      name: 'd device',
      model: 'x',
      extraction: false,
      extractionReason: 'no_memory_key',
    );
    final phone = _member(hub, keys, 'p', null);
    await desktop.round();
    await phone.round();
    expect(phone.model.extractionOff, {'d'});
    // The reason travels with the entry, so the phone can say it plainly.
    expect(phone.model.extractionReasons, {'d': 'no_memory_key'});
    expect(extractionOffText('no_memory_key', 'zh'), '未配置记忆模型密钥');
    expect(
      extractionOffText('something_new', 'en'),
      "That device can't sort memories",
    );
    expect(
      DeviceInfo.fromJson({
        'name': 'x',
        'model': 'y',
        'extraction': false,
        'extractionReason': 3,
      }),
      isNull,
    );
    expect(
      DeviceInfo.fromJson({'name': 'x', 'model': 'y', 'extraction': true}),
      isNull,
    );
    expect(DeviceInfo.fromJson({'name': 'x', 'model': 'y'})!.toJson(), {
      'name': 'x',
      'model': 'y',
    });
  });

  test(
    'each device publishes its own tools; another cannot write them',
    () async {
      final hub = FakeHub('space-1'), keys = Keyring();
      final phone = phonePeerTools(calendar: true);
      final a = _member(hub, keys, 'a', phone);
      final b = _member(hub, keys, 'b', _desktop);
      // a tries to speak for b: dropped on apply.
      a.settings.values['device.b.tools'] = {'kind': 'phone', 'tools': []};
      await a.round();
      await b.round();
      await a.round();
      expect(b.model.deviceTools['a']!.toJson(), phone.toJson());
      expect(a.model.deviceTools['b']!.toJson(), _desktop.toJson());
      expect(b.model.deviceNames.keys.toSet(), {'a', 'b'});
    },
  );

  test('tool entries are validated', () {
    bool set(String key, Object? value) =>
        validSettingOp({'type': 'setting.set', 'key': key, 'value': value});
    final tool = _desktop.tools.single.toJson();
    expect(set('device.a.tools', _desktop.toJson()), isTrue);
    expect(set('device.a.tools', null), isTrue);
    expect(set('device.a.tools', {'kind': 'tv', 'tools': []}), isFalse);
    expect(
      set('device.a.tools', {
        'kind': 'phone',
        'tools': [
          {...tool, 'name': 'Bad Name'},
        ],
      }),
      isFalse,
    );
    expect(
      set('device.a.tools', {
        'kind': 'phone',
        'tools': [tool, tool],
      }),
      isFalse,
    );
    expect(
      set('device.a.tools', {
        'kind': 'phone',
        'tools': [
          {...tool, 'readonly': 'yes'},
        ],
      }),
      isFalse,
    );
    expect(set('device.a.other', {'name': 'x', 'model': 'y'}), isFalse);
    expect(set('device.a', _desktop.toJson()), isFalse);
    expect(deviceKey('device.a-1.tools'), (device: 'a-1', tools: true));
    expect(deviceKey('device.'), isNull);
  });

  test('peer tools carry the device prefix and match the desktop names', () {
    final entries = peerToolEntries(
      {'me': phonePeerTools(calendar: true), 'phone-1': _desktop},
      {},
      'me',
    );
    expect(entries.map((e) => e.name), ['peer.aba4c53b_run_command']);
    // Same wire name the desktop gives (runtime peer-tools.test.ts).
    expect(
      ToolDefinition(entries.single.name, 'write', false, {}).wireName,
      'peer_aba4c53b_run_command',
    );
    expect(entries.single.description, startsWith('电脑：运行命令'));
    final two = peerToolEntries(
      {'d1': _desktop, 'd2': _desktop},
      {
        'd1': const DeviceInfo(name: 'Studio', model: 'Mac'),
        'd2': const DeviceInfo(name: 'Air', model: 'Mac'),
      },
      null,
    );
    expect(two.map((e) => e.description.split('：').first), [
      '电脑（Studio）',
      '电脑（Air）',
    ]);
    // A computer's source_read is read through messages.read, never offered
    // as a raw peer tool.
    const reading = DeviceTools(
      kind: 'desktop',
      tools: [
        PeerTool(
          name: 'source_read',
          title: '读飞书等消息',
          description: 'Read connected messages.',
          parameters: {'type': 'object', 'properties': {}},
          readonly: true,
        ),
      ],
    );
    expect(peerToolEntries({'d': reading}, {}, 'me'), isEmpty);
  });

  test('a call reports offline at once and maps the callee codes', () async {
    final entry = peerToolEntries({'d': _desktop}, {}, null).single;
    final calls = <List<Object?>>[];
    DeviceCaller fails(String code) => (to, method, params, timeout) {
      calls.add([to, method, params, timeout]);
      return Future.error(DeviceCallError(code));
    };
    expect(await callPeerTool(fails('offline'), entry, {'command': 'ls'}), {
      'status': 'failed',
      'device': '电脑',
      'code': 'device_offline',
      'message': '设备不在线',
    });
    expect(calls.single, [
      'd',
      'tool.run_command',
      {'command': 'ls'},
      peerToolTimeout,
    ]);
    expect(
      (await callPeerTool(fails('approval_required'), entry, {}))['code'],
      'approval_required',
    );
    expect(
      (await callPeerTool(fails('disconnected'), entry, {}))['verified'],
      false,
    );
    expect((await callPeerTool(fails('stale'), entry, {}))['verified'], false);
    // Outside the call protocol: never "certainly not run".
    final thrown = await callPeerTool(
      (_, _, _, _) => Future.error(StateError('gone')),
      entry,
      {},
    );
    expect([thrown['code'], thrown['verified']], ['disconnected', false]);
    expect(
      (await callPeerTool(fails('timeout'), entry, {}))['verified'],
      false,
    );
    // Not run for sure: no `verified` flag. Anything else may have run.
    expect(
      (await callPeerTool(fails('busy'), entry, {})).containsKey('verified'),
      isFalse,
    );
    expect((await callPeerTool(fails('failed'), entry, {}))['verified'], false);
    expect(
      await callPeerTool(
        (to, method, params, timeout) async => {'exit_code': 0},
        entry,
        {},
      ),
      {
        'status': 'completed',
        'device': '电脑',
        'result': {'exit_code': 0},
      },
    );
  });

  test('the chat registry offers peer tools and never replays them', () async {
    var sent = 0;
    final source = PeerToolSource(
      tools: () => {'d': _desktop},
      names: () => {},
      self: () => 'me',
      call: (to, method, params, timeout) async => {'n': ++sent},
    );
    final registry = _registry(external: [source]);
    final wire = registry.definitions
        .singleWhere((e) => e.name.startsWith('peer.'))
        .wireName;
    expect(wire, startsWith('peer_'));
    final journal = ToolJournal(MemoryPersistence());
    await journal.open();
    final runner = ToolRunner(registry: registry, journal: journal);
    Future<Map<String, dynamic>> run(String callId) => runner.run(
      turnId: 't1',
      callId: callId,
      name: wire,
      arguments: {'command': 'ls'},
      approve: (_) async => true,
    );
    expect((await run('c1'))['data']['result'], {'n': 1});
    // The same call again in the same turn runs again: commands are not
    // idempotent.
    expect((await run('c2'))['data']['result'], {'n': 2});
  });

  test('the callee runs its published tools under the local rules', () async {
    final queries = <Map<String, dynamic>>[];
    final registry = _registry(queries: queries);
    expect(
      await runPhonePeerTool(registry, 'calendar_read', {'limit': 5}, 'op1'),
      {'events': <Object?>[]},
    );
    expect(queries.single['scope'], 'calendar');
    expect(queries.single['limit'], 5);
    Future<String> code(ToolRegistry? r, String tool, Object? args) async {
      try {
        await runPhonePeerTool(r, tool, args, 'op');
        return 'ran';
      } on DeviceCallError catch (e) {
        return e.code;
      }
    }

    expect(
      await code(registry, 'calendar_read', {'limit': 'x'}),
      'invalid_params',
    );
    expect(await code(registry, 'calendar_read', 'x'), 'invalid_params');
    expect(await code(registry, 'run_command', {}), 'unknown_tool');
    expect(await code(null, 'calendar_read', {}), 'unavailable');
    expect(await code(_registry(), 'calendar_read', {}), 'unknown_tool');
    final strict = _registry(
      queries: [],
      requireApproval: (tool, args) => true,
    );
    expect(await code(strict, 'calendar_read', {}), 'approval_required');
    expect(phonePeerTools(calendar: false).tools, isEmpty);
  });
}
