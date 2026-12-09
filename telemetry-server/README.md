# Telemetry ingest

Receives NearSide's anonymous statistics ([docs/telemetry.md](../docs/telemetry.md)) and keeps daily aggregates. Node built-ins only; no dependencies.

## HTTP contract

| Request | Body | Result |
| --- | --- | --- |
| `POST /v1/active` | exactly the envelope from [schema.json](../docs/telemetry/schema.json) | `204` |
| `POST /v1/events` | the envelope plus `events` (1–500 entries) | `204` |
| `GET /healthz` | — | `200 {"status":"ok"}` |

A body must be `application/json`, at most 1 MB (a valid day stays under 640 KB), and match the schema exactly: a missing, extra or out-of-range field gets `400 {"error":"<code>"}`. `day` must be a real date from 31 days ago up to one day ahead of the server's UTC date. Each client address may send 60 requests a minute (`429` beyond); the address is a key in memory until its minute ends (swept every 15 s) and is never written anywhere.

## Storage

One SQLite file (WAL), three tables, nothing but the day as time:

- `active(day, install_id, platform, app_version, os_major, lang, form)`: one row per install per day; the first signal of the day wins.
- `events(day, platform, app_version, event, dims, count)`: counts summed per day, platform, app version, event and its fields (`dims`, canonical JSON).
- `event_receipts(day, install_id)`: an install's events for a day are added once, so a retry after a lost response does not count twice.

Days older than 400 days are deleted on start and every hour.

## Run

```sh
node telemetry-server/scripts/test.mjs --output-root /local/build-root --run-id your-chat-id
# Compile into a build directory of your own (no shared dist/), then run with the
# reverse proxy's address trusted, or every client shares one rate-limit bucket.
npx tsc -p telemetry-server/tsconfig.json --noEmit false --outDir /local/build-root/telemetry
node /local/build-root/telemetry/src/cli.js --db /var/lib/telemetry/stats.sqlite --trusted-proxies 127.0.0.1
```

The compiled `src/*.js` plus a `{"type":"module"}` `package.json` is the whole deployment.

| Flag | Environment | Default |
| --- | --- | --- |
| `--db` | `NOVA_TELEMETRY_DB` | required |
| `--port` | `NOVA_TELEMETRY_PORT` | `8799` |
| `--bind` | `NOVA_TELEMETRY_BIND` | `127.0.0.1` |
| `--trusted-proxies` | `NOVA_TELEMETRY_TRUSTED_PROXIES` | none: comma-separated peers whose `X-Forwarded-For` names the client |
| `--per-minute` | `NOVA_TELEMETRY_PER_MINUTE` | `60` per client address |
| `--global-per-minute` | `NOVA_TELEMETRY_GLOBAL_PER_MINUTE` | `20000` |

Serve it behind a TLS reverse proxy that overwrites `X-Forwarded-For` with the peer address and keeps no access log for this path. Clients are pointed at it at build time with `NOVA_TELEMETRY_URL` (the base before `/v1/…`).
