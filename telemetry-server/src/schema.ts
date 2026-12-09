// A copy of docs/telemetry/schema.json; test/schema.test.ts keeps them equal. docs/ is not deployed.
export const TELEMETRY_SCHEMA = {
  "version": 1,
  "envelope": {
    "v": {"enum": [1]},
    "install_id": {"pattern": "^[0-9a-f]{32}$"},
    "platform": {"enum": ["ios", "android", "macos", "windows", "linux"]},
    "app_version": {"pattern": "^[0-9]{1,3}\\.[0-9]{1,3}\\.[0-9]{1,3}$"},
    "os_major": {"min": 0, "max": 999},
    "lang": {"enum": ["zh", "en"]},
    "form": {"enum": ["phone", "tablet", "desktop"]},
    "day": {"pattern": "^[0-9]{4}-[0-9]{2}-[0-9]{2}$"}
  },
  "events": {
    "usage": {
      "group": {"enum": ["tab", "message", "tool", "voice", "proactive"]},
      "key": {"pattern": "^[a-z][a-z0-9_.-]{0,39}$"}
    },
    "setup": {
      "key": {"enum": ["text_provider", "voice_mode", "space_mode"]},
      "value": {"pattern": "^[a-z0-9_.-]{1,40}$"}
    },
    "model_error": {
      "provider": {"pattern": "^[a-z][a-z0-9-]{0,39}$"},
      "http_class": {"enum": ["none", "4xx", "5xx", "other"]},
      "kind": {"enum": ["timeout", "auth", "rate_limit", "context_length", "output_limit", "network", "server", "client", "interrupted", "parse", "too_large", "other"]},
      "phase": {"enum": ["connect", "stream"]}
    },
    "latency": {
      "provider": {"pattern": "^[a-z][a-z0-9-]{0,39}$"},
      "bucket": {"enum": ["lt1s", "1_3s", "3_10s", "10_30s", "gt30s"]}
    },
    "voice_end": {
      "provider": {"enum": ["qwen_realtime", "gemini_live", "cascaded", "local", "other"]},
      "reason": {"pattern": "^[a-z0-9_]{1,40}$"},
      "duration": {"enum": ["lt10s", "10_60s", "1_5m", "5_20m", "gt20m"]}
    },
    "sync_error": {
      "kind": {"enum": ["offline", "hub", "oplog", "chain", "other"]}
    },
    "crash": {
      "type": {"pattern": "^[A-Za-z_$][A-Za-z0-9_$]{0,79}$"},
      "frames": {"pattern": "^([a-z0-9_/-]{1,120}\\.(dart|mjs|js|ts):[0-9]{1,6}(;|$)){0,8}$"}
    }
  },
  "count": {"min": 1, "max": 100000},
  "max_events": 500
} as const;
