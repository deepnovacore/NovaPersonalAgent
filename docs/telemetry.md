# Anonymous statistics · 匿名统计

What NearSide sends, field by field. The machine-readable copy is
[telemetry/schema.json](telemetry/schema.json); the clients refuse to queue or
send anything that does not match it, and the server rejects it too. The user-facing
description is in [PRIVACY.md](../PRIVACY.md#匿名统计).

## Principles

- **No third-party SDK.** Counting and sending are plain code in this repository:
  `clients/flutter/lib/telemetry/` and `clients/desktop/src/main/telemetry.mjs`.
- **No text.** Every value is an enum, a number, or an identifier written in this
  repository (a tab, a built-in tool, an error code). Anything the user typed,
  named or configured — model names, custom endpoints, MCP server or tool names,
  error messages — is mapped to `custom`/`other` or dropped before it is counted.
- **Off where it matters.** The daily active signal is on by default; usage
  statistics are off until the user says yes to a one-time question. Both can be
  turned off in Settings › Privacy and data, which also shows the exact JSON pending
  and last sent.
- **Builds from source send nothing.** The address comes from
  `--dart-define=NOVA_TELEMETRY_URL=…` (Flutter) or from `NOVA_TELEMETRY_URL` when the
  desktop renderer is built (written to `build-config.json` beside it). Without it
  there is no request and no question.
- **Server side** ([telemetry-server/](../telemetry-server/README.md)): no IP addresses are stored; data is dated to the day and kept as daily aggregates for 400 days.

## Requests

Both are `POST` with a JSON body, sent at most once per day, 8 s timeout, no redirects.

### `POST {url}/v1/active` — daily active signal

| Field | Values |
|---|---|
| `v` | `1` (schema version) |
| `install_id` | 32 hex chars, random on install, never reset, unrelated to any Space or device key |
| `platform` | `ios` `android` `macos` `windows` `linux` |
| `app_version` | `1.2.0` |
| `os_major` | OS major version, `0`–`999` |
| `lang` | interface language: `zh` `en` |
| `form` | `phone` `tablet` `desktop` |
| `day` | local date `YYYY-MM-DD` |

### `POST {url}/v1/events` — usage statistics (opt-in)

The same envelope and `day`, plus `events`: at most 500 entries, each
`{"e": <event>, <fields…>, "count": 1…100000}`, aggregated over that day.

| Event | Fields | Counted when |
|---|---|---|
| `usage` | `group`: `tab` `message` `tool` `voice` `proactive`; `key`: identifier `^[a-z][a-z0-9_.-]{0,39}$` | `tab`: a bottom tab is tapped (`timeline` `tasks` `chat` `goals` `me`). `message`: you send a message (`text` / `image`). `tool`: a built-in tool runs (its name, e.g. `web.fetch`); connector, peer and MCP tools count only as `mcp` `github` `notion` `peer` `space`. `voice`: a voice session starts (`qwen_realtime` `gemini_live` `cascaded` `other`). `proactive`: a proactive message is delivered (`delivered`). |
| `setup` | `key`: `text_provider` `voice_mode` `space_mode`; `value`: identifier | Once a day: the chat model's provider preset (or `custom` `chatgpt` `experience` `local` `none`), the voice path (e.g. `integrated_qwen`, `cascaded_volcengine`, `none`), and `standalone`/`client`. |
| `model_error` | `provider`; `http_class`: `none` `4xx` `5xx` `other`; `kind`: `timeout` `auth` `rate_limit` `context_length` `output_limit` `network` `server` `client` `interrupted` `parse` `too_large` `other`; `phase`: `connect` `stream` | A model request fails (cancelled requests are not counted). |
| `latency` | `provider`; `bucket`: `lt1s` `1_3s` `3_10s` `10_30s` `gt30s` | Time from request to the first streamed output. |
| `voice_end` | `provider` (as in `usage`/`voice`); `reason`: the app's own stop code, e.g. `stopped` `microphone_denied`; `duration`: `lt10s` `10_60s` `1_5m` `5_20m` `gt20m` | A voice session ends. |
| `sync_error` | `kind`: `offline` `hub` `oplog` `chain` `other` | A sync round fails. |
| `crash` | `type`: the error's class name, e.g. `StateError`; `frames`: up to 8 `path/file.dart:line` frames from this repository's own code, joined by `;` | An uncaught error. The message and any argument are never included. |

`provider` is a model preset id from `clients/flutter/lib/agent_core/model_presets.dart`
(e.g. `deepseek`, `openai`, `qwen`) or one of `custom` `chatgpt` `experience` `local`.

On the desktop, usage statistics currently count only `crash` (main process; frames
are `src/...mjs:line` paths). The daily active signal is the same on every client.

## Example

```json
{
  "v": 1,
  "install_id": "9c4f0e2b7a1d4c3e8f6a5b2c1d0e9f8a",
  "platform": "ios",
  "app_version": "1.2.0",
  "os_major": 18,
  "lang": "zh",
  "form": "phone",
  "day": "2026-12-06",
  "events": [
    {"e": "usage", "group": "tab", "key": "chat", "count": 9},
    {"e": "usage", "group": "tool", "key": "web.fetch", "count": 4},
    {"e": "model_error", "http_class": "none", "kind": "timeout", "phase": "stream", "provider": "deepseek", "count": 2}
  ]
}
```

## Changing the schema

Add or change a field only in a reviewed change that updates `schema.json`, both
clients' copies (their tests compare them with it) and this page together, and bump
`version` when an existing field changes meaning.
