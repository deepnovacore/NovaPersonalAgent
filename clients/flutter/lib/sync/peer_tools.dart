import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../agent_core/model_client.dart' show AgentFailure;
import '../agent_core/tool_registry.dart';
import 'device_calls.dart';
import 'settings_sync.dart';

// 15 §P3: single tool calls between the devices of a Space. Each device
// publishes what the others may call as the `device.<id>.tools` setting; the
// chat loop offers the others' tools under a device prefix and calls them
// over the live channel (12 §7.1, method `tool.<name>`). The callee applies
// its own approval rules. Mirrors runtime/src/personal-agent/peer-tools.ts.

/// How long a caller waits for a peer's tool (the callee's limits are
/// shorter).
const peerToolTimeout = Duration(seconds: 120);

const _kindLabel = {'desktop': '电脑', 'phone': '手机'};

/// The registry name of [tool] on [device]: `peer.<8 hex>_<tool>`, so the
/// wire name (`peer_…`) matches the desktop's and stays within 64 characters.
String peerToolName(String device, String tool) =>
    'peer.${sha256.convert(utf8.encode(device)).toString().substring(0, 8)}_$tool';

class PeerToolEntry {
  const PeerToolEntry({
    required this.name,
    required this.description,
    required this.parameters,
    required this.device,
    required this.tool,
    required this.label,
    required this.readonly,
  });
  final String name, description, device, tool;

  /// "电脑", or "电脑（名字）" when the Space has two of that kind.
  final String label;
  final Map<String, Object?> parameters;
  final bool readonly;
}

/// The other members' published tools, prefixed with the device they run on.
List<PeerToolEntry> peerToolEntries(
  Map<String, DeviceTools> tools,
  Map<String, DeviceInfo> names,
  String? self,
) {
  final others = tools.entries.where((e) => e.key != self).toList()
    ..sort((a, b) => a.key.compareTo(b.key));
  final kinds = <String, int>{};
  for (final e in others) {
    kinds[e.value.kind] = (kinds[e.value.kind] ?? 0) + 1;
  }
  return [
    for (final e in others)
      // A computer's `source_read` is reached through `messages.read`, which
      // names the receiving model and stays behind the personal-read fence.
      for (final tool in e.value.tools.where((t) => t.name != 'source_read'))
        () {
          final base = _kindLabel[e.value.kind]!;
          final name =
              names[e.key]?.name ??
              e.key.substring(0, e.key.length < 8 ? e.key.length : 8);
          final label = (kinds[e.value.kind] ?? 0) > 1 ? '$base（$name）' : base;
          final description =
              '$label：${tool.title}. 在那台设备上运行。设备不在线时立刻返回“设备不在线”，可改为委派或告诉用户。 ${tool.description}';
          return PeerToolEntry(
            name: peerToolName(e.key, tool.name),
            description: description.length > 1400
                ? description.substring(0, 1400)
                : description,
            parameters: tool.parameters,
            device: e.key,
            tool: tool.name,
            label: label,
            readonly: tool.readonly,
          );
        }(),
  ];
}

const _failures = {
  'offline': '设备不在线',
  'busy': '对方设备正忙，没有执行',
  'timeout': '等待超时，不确定对方是否已执行',
  'disconnected': '连接中途断开，不确定对方是否已执行，先在那台设备上确认再决定是否重做',
  // TODO(15 §P5): the approval card should come back to this device; until
  // then the user approves on the callee.
  'approval_required': '对方设备的规则要求先批准，这次没有执行；请用户在那台设备上操作，或把规则改为无需批准',
  'unknown_method': '对方设备不再提供这个工具',
  'unknown_tool': '对方设备不再提供这个工具',
  'invalid_params': '参数不符合要求',
  // A call from before the callee's restart: not run now, but it may have
  // run before; never a plain retry.
  'stale': '对方设备刚重启，这次没有执行；重启前可能已经执行过，先在那台设备上确认再决定是否重做',
  'too_large': '内容太大，无法传输',
  'unavailable': '对方设备暂时无法执行工具',
};

/// Outcomes after which the call certainly did not run there; after any
/// other (timeout, a lost connection, a restart, the callee's own failure) it
/// may have.
const _notRun = {
  'offline',
  'busy',
  'bad_method',
  'unknown_method',
  'unknown_tool',
  'invalid_params',
  'approval_required',
  'unavailable',
};

/// One call on another device; throws [DeviceCallError].
typedef DeviceCaller =
    Future<Object?> Function(
      String to,
      String method,
      Object? params,
      Duration timeout,
    );

/// Calls a peer tool and shapes the outcome for the model. Never throws for a
/// call that did not run.
Future<Map<String, dynamic>> callPeerTool(
  DeviceCaller call,
  PeerToolEntry entry,
  Map<String, dynamic> args,
) async {
  String error;
  try {
    final value = await call(
      entry.device,
      'tool.${entry.tool}',
      args,
      peerToolTimeout,
    );
    return {'status': 'completed', 'device': entry.label, 'result': value};
  } on DeviceCallError catch (e) {
    error = e.code;
  } catch (_) {
    // A failure outside the call protocol: the frame may already be out, so
    // never "certainly not run".
    error = 'disconnected';
  }
  return {
    'status': 'failed',
    'device': entry.label,
    'code': error == 'offline' ? 'device_offline' : error,
    'message': _failures[error] ?? '执行失败（$error）',
    if (!_notRun.contains(error)) 'verified': false,
  };
}

/// The other devices' tools in the chat registry (registry prefix `peer.`).
/// The callee checks the arguments and its own approval rules.
class PeerToolSource implements ExternalToolSource {
  PeerToolSource({
    required this.tools,
    required this.names,
    required this.self,
    required this.call,
  });
  final Map<String, DeviceTools> Function() tools;
  final Map<String, DeviceInfo> Function() names;
  final String? Function() self;
  final DeviceCaller call;

  List<PeerToolEntry> get entries => peerToolEntries(tools(), names(), self());

  @override
  List<ToolDefinition> get definitions => [
    for (final e in entries)
      ToolDefinition(
        e.name,
        e.readonly ? 'read' : 'write',
        false,
        Map<String, dynamic>.from(e.parameters),
        description: e.description,
      ),
  ];

  @override
  Future<Map<String, dynamic>> execute(
    String name,
    Map<String, dynamic> arguments,
  ) async {
    final entry = entries.where((e) => e.name == name).firstOrNull;
    if (entry == null) throw const AgentFailure('tool_not_allowed');
    return callPeerTool(call, entry, arguments);
  }
}

// ---- callee: the phone's own tools ----

/// Published name → the chat registry's tool it runs.
const _phoneTools = {'calendar_read': 'calendar.list'};

/// What this phone publishes as `device.<id>.tools`: the system Calendar,
/// where the chat registry can read it.
DeviceTools phonePeerTools({required bool calendar}) => DeviceTools(
  kind: 'phone',
  tools: [
    if (calendar)
      const PeerTool(
        name: 'calendar_read',
        title: '读日历',
        description:
            'Read the phone\'s system Calendar (not the NearSide todo list). Optional ISO8601 start/end, default today through the next 30 days; limit caps the events.',
        parameters: {
          'type': 'object',
          'properties': {
            'start': {'type': 'string'},
            'end': {'type': 'string'},
            'limit': {'type': 'integer', 'minimum': 1},
          },
        },
        readonly: true,
      ),
  ],
);

/// Runs one of this phone's published tools for another device through the
/// chat [registry], under its approval rules. Throws [DeviceCallError].
Future<Object?> runPhonePeerTool(
  ToolRegistry? registry,
  String tool,
  Object? args,
  String operationId,
) async {
  final local = _phoneTools[tool];
  if (local == null) throw const DeviceCallError('unknown_tool');
  if (registry == null) throw const DeviceCallError('unavailable');
  final definition = registry.definitions
      .where((e) => e.name == local)
      .firstOrNull;
  if (definition == null) throw const DeviceCallError('unknown_tool');
  if (args is! Map) throw const DeviceCallError('invalid_params');
  final arguments = Map<String, dynamic>.from(args);
  try {
    registry.resolve(definition.wireName, arguments);
  } on AgentFailure {
    throw const DeviceCallError('invalid_params');
  }
  // TODO(15 §P5): send the approval card to the caller instead of refusing.
  if (registry.needsApproval(definition, arguments)) {
    throw const DeviceCallError('approval_required');
  }
  try {
    return await registry.execute(definition, arguments, operationId);
  } on AgentFailure catch (e) {
    throw DeviceCallError(
      RegExp(r'^[a-z_]{1,64}$').hasMatch(e.code) ? e.code : 'failed',
    );
  }
}
