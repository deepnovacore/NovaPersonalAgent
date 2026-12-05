# Push gateway

This independent Node service owns APNs and FCM device tokens and sends content-free "new data" wakeups (design: `docs/design/unified-space/12-hub-spec.md` §2.7). A phone registers its token here and receives an opaque `handle` plus a `credential`. It hands only those two values to its hub. When another member of the Space writes a new log entry, the hub calls `POST /v1/wake` with them, and the phone runs one sync round.

The gateway never learns a Space or device id, and the hub never learns a push token. A wakeup carries no content; sync stays authoritative, so a lost wakeup only waits for the next time the app opens. Provider authentication and error bodies are never logged or returned. An `accepted` result means the provider accepted the push, not that it was delivered.

## HTTP contract

All deployed traffic must use HTTPS, normally through a TLS reverse proxy. The CLI binds to loopback by default and refuses to start without at least one configured provider.

| Request | Authorization | JSON / result |
| --- | --- | --- |
| `POST /v1/registrations` | hub grant in the body | `{provider:"apns"\|"fcm",token,environment?:"sandbox"\|"production",grant}` → `201 {handle,credential,expiresAt}`; replaces any earlier handle of the same grant subject |
| `PUT /v1/registrations/<handle>` | `Bearer <credential>` and a hub grant for the same subject | same body → `{handle,expiresAt}`; changes the token and renews the 30-day lease; handle and credential stay valid |
| `DELETE /v1/registrations/<handle>` | `Bearer <credential>` | `{status:"unregistered"}` |
| `POST /v1/wake` | `Bearer <credential>` | `{handle, ciphertext?, tag?}` → `{status:"accepted"\|"invalid_token"\|"quota_exceeded"\|"rejected"\|"unknown"}` |

Only the documented fields are accepted. An unknown, expired or wrongly authorized handle gets `401`; the hub then drops it and the phone registers again the next time it opens.

APNs receives a background push (`apns-push-type: background`, priority 5, `{"aps":{"content-available":1}}`). FCM receives a high-priority data-only message `{"type":"wake"}`. Both expire after one hour and collapse per handle, so a burst of wakeups leaves at most one pending.

With `ciphertext` (a compact JWE, `dir`/`A256GCM`, at most 3000 bytes, encrypted by the sending member to the phone's own notification key; design §2.7.1) the push becomes a visible notice instead: APNs gets an alert (`apns-push-type: alert`, priority 10, `mutable-content: 1`, a generic title and body, plus `handle`, `ciphertext` and `tag` when given) that the notification service extension decrypts; FCM gets data `{"type":"notice", handle, ciphertext, tag?}` that the app's messaging service decrypts and shows. The gateway checks the format only and cannot read it. `tag` makes notices about the same thing replace each other. Notices also count against a separate daily cap of 50 per handle. The hub also merges wakeups: one per device per 30 seconds.

Registration and renewal need a grant from a trusted hub: the hub signs `{v:1,sub,iat,exp}` with its Ed25519 key for a current member, valid ten minutes, where `sub` is a hash of the Space and device that the gateway cannot reverse. The gateway accepts only grants signed by a key in `NOVA_PUSH_HUB_KEYS_FILE` and lets a subject hold one handle; a removed device gets no grant, so its lease runs out. Abuse is further bounded by per-source request and registration rate limits, at most 16 live handles per device token (the oldest is evicted beyond that, so a reinstall never locks a device out), and daily wake quotas per handle, per device token and in total. Quota is spent before the provider is called, so an ambiguous send still counts. Pushes can only reach the token that registered, so abuse at worst wakes the abuser's own device. An `invalid_token` answer from a provider drops every handle registered for that token. APNs sandbox and production tokens are separate identities.

State lives in a private `0600` SQLite WAL database at `<NOVA_PUSH_STATE_FILE>.sqlite`; credentials are stored only as hashes. A connection-lifetime SQLite exclusive lock in `.owner.sqlite` enforces one writer process and is released by the OS after a crash. Expired registrations and past quota days are removed on startup and at most once a minute during traffic.

## Run and verify

Use the test harness with an existing selected build root:

```sh
node push-gateway/scripts/test.mjs --output-root /workspace --run-id your-chat-id
```

The harness prints no credentials and never sends a real vendor push. Start the compiled `src/cli.js` with deployment-supplied environment variables:

| Variable | Configuration |
| --- | --- |
| `NOVA_PUSH_STATE_FILE` | Private state namespace; `.sqlite` data and `.owner.sqlite` lock files are created next to it |
| `NOVA_PUSH_HUB_KEYS_FILE` | Required. One or more PEM Ed25519 public keys of the hubs whose grants are accepted |
| `NOVA_PUSH_BIND`, `NOVA_PUSH_PORT` | Default `127.0.0.1:8788` |
| `NOVA_PUSH_HANDLE_DAILY_LIMIT`, `NOVA_PUSH_DEVICE_DAILY_LIMIT`, `NOVA_PUSH_GLOBAL_DAILY_LIMIT` | Optional positive integer wake caps; defaults 100, 200 and 100000 |
| `NOVA_PUSH_TRUSTED_PROXIES` | Optional comma-separated exact trusted proxy IPv4/IPv6 addresses; default empty |
| `NOVA_APNS_KEY_FILE` | Apple `.p8` file, used only by the gateway |
| `NOVA_APNS_TEAM_ID`, `NOVA_APNS_KEY_ID`, `NOVA_APNS_TOPIC` | Apple team/key IDs and the app bundle ID |
| `NOVA_FCM_SERVICE_ACCOUNT_FILE` | Google service-account JSON with FCM send permission (OAuth v1) |

Only explicitly configured immediate proxies may supply `X-Forwarded-For`; the rightmost untrusted address is used. Block direct public access to the origin when a proxy is configured.

## Wiring a deployment

- Hub: set `pushGatewayUrl` (HTTPS, or HTTP on loopback) and `pushGrantKeyFile` (an Ed25519 private key, e.g. `openssl genpkey -algorithm ed25519`) in the relay deployment config, and put the public half (`openssl pkey -in key.pem -pubout`) in the gateway's `NOVA_PUSH_HUB_KEYS_FILE`. Without them the hub answers `{status:"disabled"}` and wakes nobody.
- Phone: build with `--dart-define=NOVA_PUSH_GATEWAY_URL=https://…`, the same gateway the hub uses. Without it the app never registers.
- iOS: the app declares the `remote-notification` background mode and needs the Push Notifications capability. Debug builds use the APNs `development` environment (`sandbox` at the gateway) and Release/Profile `production`; the app picks this itself. A silent push needs no notification permission. iOS delivers it only while the app process exists (running or suspended), never after the user force-quits it, and throttles background pushes.
- Android: configure the Gradle properties `novaFcmApplicationId`, `novaFcmApiKey`, `novaFcmProjectId` and `novaFcmSenderId` for a registered Firebase Android app. No server credential belongs in the APK. MiPush is not supported for wakeups.

Real arrival can only be checked on signed devices: compile and contract tests cannot show it.

## Native Space isolation

Before constructing a local engine, Flutter calls `nova/space_scope.setSpaceScope({spaceId,mode})`; foreground and scheduler engines both install this channel. Client/unselected mode refuses native local planner/workspace calls. Independent Spaces have separate Android model-key aliases, encrypted settings, task databases, Linux root filesystems and workspaces. iOS uses per-Space model Keychain accounts, task journals, model-transfer folders and workspace/root-filesystem directories; requests retain their originating Space during cancellation and cleanup.

The current iOS iSH kernel cannot change its booted root filesystem within one app process. After using a terminal in one Space, switching to another Space requires fully quitting and reopening the app before using that terminal. The native bridge fails closed with `space_runtime_restart_required` and the UI displays “切换空间后请完全退出并重新打开 App 以使用本地终端”. Ordinary model/chat functionality continues using the selected Space's credentials and stores. No old Space's terminal root is reused.


