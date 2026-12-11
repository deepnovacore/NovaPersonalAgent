# Self-hosted Space hub

The blind hub of a unified Space: a signed member chain, encrypted Space logs with snapshots, and signed login. Every member device keeps the full encrypted ledger; the hub only stores ciphertext and public keys. It never runs a model or decrypts content. Node >=22.13 is required. The phase-1 Host/Client control plane, mailbox, live streams and voice media relay were removed in phase 2 (S8).

`relay/deploy/` has ready Docker Compose files (Tailscale sidecar or public HTTPS with Caddy). For a step-by-step setup on your own machine over Tailscale (no public IP or certificate needed), see the self-hosted hub guide ([English](../docs/en/deployment/self-hosted-hub.md), [中文](../docs/zh-CN/deployment/self-hosted-hub.md)).

Create a deployment JSON file outside the repository:

```json
{
  "dataDirectory": "/data",
  "bootstrapTokenFile": "/run/secrets/relay-bootstrap",
  "bind": "127.0.0.1",
  "port": 8080,
  "openSpaceCreation": true
}
```

`openSpaceCreation: true` lets any device create a Space with a signed genesis record; phones need it, since they hold no bootstrap credential. Without it, only callers with the bootstrap token can create Spaces.

The bootstrap file must contain at least 24 random characters; distribute it only to operators authorized to create Spaces. The CLI uses a restrictive umask and persists membership/session and log SQLite databases under `dataDirectory`. Do not delete/reuse a Space's database namespace to reset capacity. Device private keys and content keys stay on devices, never in these deployment files.

After compiling this package to an isolated output, run `node /your-build/src/cli.js --config /path/to/deployment.json`. SIGINT/SIGTERM close the network service and databases. The default listener is loopback. Public binding requires either `tlsCertificateFile` + `tlsKeyFile` or explicit `externalTls: true` with an HTTPS `publicUrl`, for a reverse proxy which terminates TLS. Forwarded source-IP headers are ignored by default. Behind a reverse proxy, explicitly set `trustedProxyAddresses` to its exact transport-peer IP addresses (for example `["127.0.0.1", "::1"]` for a local proxy). Hostnames, CIDRs and implicit trust-all hop counts are not supported. The trusted proxy must overwrite or correctly append `X-Forwarded-For`; the relay walks the chain from the socket right-to-left and stops at the first untrusted hop, so forged client prefixes cannot select a quota bucket. Malformed trusted forwarding headers are rejected. With no header, the transport peer remains the source. Restrict the relay listener to the proxy network and configure edge connection/body limits as well. Device hub URLs must use the HTTPS origin; HTTP is accepted only for explicit loopback development. No hosted or organization endpoint is embedded.

Docker builds use the repository root as context:

```sh
docker build -f relay/Dockerfile -t nova-relay .
docker run --rm -p 127.0.0.1:8080:8080 \
  -v /your-data:/data \
  -v /your-config:/etc/nova-relay:ro \
  -v /your-secrets:/run/secrets:ro nova-relay
```

For a build behind a TLS-inspecting development proxy, inherit proxy variables using `--build-arg HTTP_PROXY --build-arg HTTPS_PROXY --build-arg NO_PROXY` and supply the public CA bundle with `--secret id=relay_build_ca,src=/path/to/ca-certificates.crt`. The optional CA is a build-only secret mount; TLS certificate verification remains enabled, and no proxy credential or CA bundle is copied into the runtime image.

The container runs as the unprivileged `node` user; the data volume must be writable by that user. Inside a container, explicitly configure `bind: "0.0.0.0"`, `externalTls: true`, and your deployment's HTTPS `publicUrl`; keep the published port private to the TLS reverse proxy. Alternatively mount certificate/key files and enable direct TLS. The image contains the service and production dependencies, with no endpoint identity or bootstrap default.

## HTTP API

JSON POST requests require `Content-Type: application/json`. Errors are `{ "error": "code" }`; success is HTTP 200. Protected routes require `Authorization: Bearer <session-token>` from a single-use Ed25519-signed login challenge.

| Method/path | Request / response |
|---|---|
| `POST /v1/chain/spaces` | Genesis record (bootstrap header unless `openSpaceCreation`) → `{space,length,head,epoch}` |
| `POST /v1/chain` | One signed member record → `{space,length,head,epoch}` |
| `GET /v1/chain?space=&after=&limit=` | Public chain records |
| `POST /v1/chain/invitations` | Member session → one-use invitation |
| `POST /v1/chain/requests` | Invitation secret + device possession proof → pending join request |
| `GET /v1/chain/requests` | Member session → pending requests |
| `POST /v1/auth/challenge` | `{space,device}` → LoginChallenge |
| `POST /v1/auth/session` | `{challengeId,proof}` → `{token,principal,expiresAt,selected_version}` |
| `POST /v1/logs/:log` | Signed sealed entry → `{status,seq?}` |
| `GET /v1/logs/:log?after=&limit=` | Entry page |
| `GET /v1/logs/:log/status` | Last sequence and per-device maxima |
| `PUT` / `GET /v1/logs/:log/snapshot` | Signed multipart snapshot |
| `DELETE /v1/logs/:log?expect=` | Sole member deletes a log |

**"New data" wakeups.** `RelayServer` takes an optional `onLogAppend(principal, log, seq)` hook, called without content after each new entry is durably appended. A deployment uses it to send a content-free push to the Space's other devices; a failed wake never changes the append. Push registration on the hub is not built yet.

## Verification

From repository root:

```sh
npm run check:relay
npm run test:relay -- --output-root /mounted/existing-build-root --run-id your-chat-id
```

The root must already exist. Outputs are isolated by canonical worktree hash and run ID; the runner does not clean other chats' builds. Tests cover the member chain (concurrent removal, recovery, rekey, forgeries), log v2 (dedup, compaction, quota, snapshots), login, HTTP admission limits and a database scan for secrets.
