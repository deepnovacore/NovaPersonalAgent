// What the daily active signal and usage statistics may contain, field by
// field. A copy of docs/telemetry/schema.json (the test keeps them equal);
// the server checks every request against the same file. Values are only
// enums, numbers and identifiers written in this repository: nothing the user
// typed, named or configured can match.

const telemetrySchemaVersion = 1;

const Map<String, Map<String, Object>> telemetryEnvelope = {
  'v': {
    'enum': [1],
  },
  'install_id': {'pattern': r'^[0-9a-f]{32}$'},
  'platform': {
    'enum': ['ios', 'android', 'macos', 'windows', 'linux'],
  },
  'app_version': {'pattern': r'^[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}$'},
  'os_major': {'min': 0, 'max': 999},
  'lang': {
    'enum': ['zh', 'en'],
  },
  'form': {
    'enum': ['phone', 'tablet', 'desktop'],
  },
  'day': {'pattern': r'^[0-9]{4}-[0-9]{2}-[0-9]{2}$'},
};

const Map<String, Map<String, Map<String, Object>>> telemetryEvents = {
  'usage': {
    'group': {
      'enum': ['tab', 'message', 'tool', 'voice', 'proactive'],
    },
    'key': {'pattern': r'^[a-z][a-z0-9_.-]{0,39}$'},
  },
  'setup': {
    'key': {
      'enum': ['text_provider', 'voice_mode', 'space_mode'],
    },
    'value': {'pattern': r'^[a-z0-9_.-]{1,40}$'},
  },
  'model_error': {
    'provider': {'pattern': r'^[a-z][a-z0-9-]{0,39}$'},
    'http_class': {
      'enum': ['none', '4xx', '5xx', 'other'],
    },
    'kind': {
      'enum': [
        'timeout',
        'auth',
        'rate_limit',
        'context_length',
        'output_limit',
        'network',
        'server',
        'client',
        'interrupted',
        'parse',
        'too_large',
        'other',
      ],
    },
    'phase': {
      'enum': ['connect', 'stream'],
    },
  },
  'latency': {
    'provider': {'pattern': r'^[a-z][a-z0-9-]{0,39}$'},
    'bucket': {
      'enum': ['lt1s', '1_3s', '3_10s', '10_30s', 'gt30s'],
    },
  },
  'voice_end': {
    'provider': {
      'enum': ['qwen_realtime', 'gemini_live', 'cascaded', 'local', 'other'],
    },
    'reason': {'pattern': r'^[a-z0-9_]{1,40}$'},
    'duration': {
      'enum': ['lt10s', '10_60s', '1_5m', '5_20m', 'gt20m'],
    },
  },
  'sync_error': {
    'kind': {
      'enum': ['offline', 'hub', 'oplog', 'chain', 'other'],
    },
  },
  'crash': {
    'type': {'pattern': r'^[A-Za-z_$][A-Za-z0-9_$]{0,79}$'},
    'frames': {
      'pattern':
          r'^([a-z0-9_/-]{1,120}\.(dart|mjs|js|ts):[0-9]{1,6}(;|$)){0,8}$',
    },
  },
};

const telemetryCountMax = 100000;
const telemetryMaxEvents = 500;

bool _fieldOk(Map<String, Object> rule, Object? value) {
  if (rule['enum'] case final List<Object> values) {
    return values.contains(value);
  }
  if (rule['pattern'] case final String pattern) {
    return value is String && RegExp(pattern).hasMatch(value);
  }
  if (rule['min'] case final int min) {
    return value is int && value >= min && value <= (rule['max'] as int);
  }
  return false;
}

/// Exactly the fields [event] allows, each within its rule.
bool telemetryDimsValid(String event, Map<String, String> dims) {
  final rules = telemetryEvents[event];
  if (rules == null || dims.length != rules.length) return false;
  for (final MapEntry(:key, :value) in rules.entries) {
    if (!_fieldOk(value, dims[key])) return false;
  }
  return true;
}

/// A whole request body: the envelope fields it carries, plus `events` for
/// usage statistics. Anything else fails.
bool telemetryBodyValid(Map<String, Object?> body) {
  for (final MapEntry(:key, :value) in body.entries) {
    if (key == 'events') continue;
    final rule = telemetryEnvelope[key];
    if (rule == null || !_fieldOk(rule, value)) return false;
  }
  if (!body.containsKey('events')) return true;
  final events = body['events'];
  if (events is! List || events.length > telemetryMaxEvents) return false;
  for (final event in events) {
    if (event is! Map) return false;
    final name = event['e'], count = event['count'];
    if (name is! String ||
        count is! int ||
        count < 1 ||
        count > telemetryCountMax) {
      return false;
    }
    final dims = <String, String>{};
    for (final MapEntry(:key, :value) in event.entries) {
      if (key == 'e' || key == 'count') continue;
      if (key is! String || value is! String) return false;
      dims[key] = value;
    }
    if (!telemetryDimsValid(name, dims)) return false;
  }
  return true;
}
