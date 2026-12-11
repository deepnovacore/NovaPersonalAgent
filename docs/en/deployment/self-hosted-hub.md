# Self-hosted sync server (hub) with Tailscale

This guide runs a sync server (hub) on a machine you own and connects your phones and computers to it over [Tailscale](https://tailscale.com). You need no public IP, no certificate of your own and no open router port.

The hub is a blind relay: it stores only ciphertext, the member chain and device public keys. It cannot read your content and runs no model. See [Multiple devices](../multi-device.md) for how sync works, and the [hub guide](../../../relay/README.md) for every configuration option.

## What you need

- An always-on machine for the hub: a NAS, an old computer or a VPS, with Docker or Node.js 22.13 or later.
- A Tailscale account (the free personal plan is enough).
- The phones and computers you want to sync.

## Quickest: Docker Compose

If you have Docker you can skip steps 1 to 3; the files in one directory are enough. Pick one of two variants:

```bash
git clone https://github.com/deepnovacore/NovaPersonalAgent.git
cd NovaPersonalAgent/relay/deploy
cp .env.example .env
```

**Tailscale variant:** create an auth key under **Settings › Keys** in the Tailscale admin console, make sure **MagicDNS** and **HTTPS Certificates** are on under **DNS**, then edit `.env` and set `TS_AUTHKEY`, `TS_HOSTNAME` and `PUBLIC_URL` (that is, `https://<TS_HOSTNAME>.<tailnet>.ts.net`):

```bash
docker compose -f compose.tailscale.yml up -d
```

Tailscale runs as a container that joins your tailnet and publishes the HTTPS address itself, so the host needs no Tailscale install and no open port. Phones and computers still install Tailscale and join the same tailnet (step 4).

**Public variant:** for a VPS with a domain name, or if you already run a reverse tunnel. Point `HUB_DOMAIN` at the machine, open ports 80 and 443, and set `HUB_DOMAIN` in `.env`:

```bash
docker compose -f compose.public.yml up -d
```

Caddy gets and renews the certificate. Phones and computers need nothing installed. The hub stores only ciphertext and accepts only signed device requests, but it is reachable from the internet, so keep the image updated.

Then enter the address in the app and add devices as in steps 5 and 6. The config file and bootstrap token are generated on first start and kept in the `hub-data` volume; see Backup below.

The image is `fishwowater/nearside-relay` on Docker Hub; to build from source instead, add `--build` to the command.

To see what each step does, or to run without Docker, continue with the manual steps below.

## 1. Install Tailscale on the hub machine

Install it with [Tailscale's instructions](https://tailscale.com/download) and sign in:

```bash
tailscale up
```

In the Tailscale admin console, open **DNS** and make sure **MagicDNS** and **HTTPS Certificates** are both enabled. Step 3 needs them for the HTTPS address and its certificate.

## 2. Run the relay (the hub itself)

Create the directories and a random bootstrap token (at least 24 characters). With `openSpaceCreation` on, everyday use does not need the token, but the relay will not start without one:

```bash
mkdir -p ~/nova-hub/data ~/nova-hub/config ~/nova-hub/secrets
openssl rand -base64 32 > ~/nova-hub/secrets/relay-bootstrap
```

Pick one of the two options below. Either way the relay only accepts connections on `127.0.0.1:8080` of this machine; everything else reaches it through Tailscale Serve in step 3.

### Option A: Docker (recommended)

Build the image from source, with the repository root as the build context:

```bash
git clone https://github.com/deepnovacore/NovaPersonalAgent.git
cd NovaPersonalAgent
docker build -f relay/Dockerfile -t nova-relay .
```

Write `~/nova-hub/config/config.json`. Replace `<machine>.<tailnet>` in `publicUrl` with this machine's Tailscale name (shown by `tailscale status` and the admin console; step 3 prints it too):

```json
{
  "dataDirectory": "/data",
  "bootstrapTokenFile": "/run/secrets/relay-bootstrap",
  "bind": "0.0.0.0",
  "port": 8080,
  "externalTls": true,
  "publicUrl": "https://<machine>.<tailnet>.ts.net",
  "openSpaceCreation": true
}
```

Inside the container the relay must listen on `0.0.0.0`, or the host cannot reach it. The relay refuses a non-loopback listener unless TLS is handled elsewhere, hence `externalTls` and the HTTPS `publicUrl`. The only port actually exposed is the loopback-only `-p 127.0.0.1:8080:8080` below.

The container runs as the `node` user (uid 1000). On Linux, hand it the data directory and let it read the token:

```bash
sudo chown -R 1000:1000 ~/nova-hub/data ~/nova-hub/secrets
```

Start it:

```bash
docker run -d --name nova-relay --restart unless-stopped \
  -p 127.0.0.1:8080:8080 \
  -v ~/nova-hub/data:/data \
  -v ~/nova-hub/config:/etc/nova-relay:ro \
  -v ~/nova-hub/secrets:/run/secrets:ro \
  nova-relay
```

It is up when `docker logs nova-relay` shows `Relay listening at http://0.0.0.0:8080`.

### Option B: Node directly

```bash
git clone https://github.com/deepnovacore/NovaPersonalAgent.git
cd NovaPersonalAgent
npm ci --ignore-scripts --workspace @nova-personal-agent/relay --include-workspace-root
npm run build --workspace @nova-personal-agent/relay
```

Write `~/nova-hub/config/hub.json` with absolute paths:

```json
{
  "dataDirectory": "/home/<your-user>/nova-hub/data",
  "bootstrapTokenFile": "/home/<your-user>/nova-hub/secrets/relay-bootstrap",
  "bind": "127.0.0.1",
  "port": 8080,
  "openSpaceCreation": true,
  "trustedProxyAddresses": ["127.0.0.1", "::1"]
}
```

`trustedProxyAddresses` lets the relay trust the source address that Tailscale Serve forwards, so rate limits apply per device instead of all devices sharing one budget.

Start it from the repository directory:

```bash
node relay/dist/src/cli.js --config ~/nova-hub/config/hub.json
```

It is up when it prints `Relay listening at http://127.0.0.1:8080`. The accompanying `ExperimentalWarning: SQLite is an experimental feature` is harmless. To keep it running, start this command at boot with systemd, launchd or your NAS's task manager.

## 3. Publish an HTTPS address with Tailscale Serve

```bash
tailscale serve --bg 8080
```

It prints an address like `https://<machine>.<tailnet>.ts.net` and forwards it to port 8080 on this machine. Tailscale obtains and renews the certificate for you. Only devices signed in to the same tailnet can reach the address; it is not on the public internet.

If the command asks you to enable HTTPS first, follow its link to the admin console. `tailscale serve status` shows the current configuration at any time.

## 4. Install Tailscale on phones and computers

Install Tailscale on every phone and computer you want to sync, sign in to the **same** tailnet and keep it connected.

As a quick check, open `https://<machine>.<tailnet>.ts.net/v1/chain` in the phone's browser. `{"error":"invalid_id"}` means the path works (the hub is only saying the request lacks parameters).

## 5. Enter the server address in the app

On the first device (the one you already use), **switch the server first, then add a device**:

1. Open **Settings › Devices › Sync server**, choose **Your own server** and enter the address from step 3:

   ```text
   https://<machine>.<tailnet>.ts.net
   ```

   Enter the origin only, with no port or path. The address is kept only once it shows **✓ Reachable**; back on the Devices page, the **Sync server** row shows it.
2. Go back to **Settings › Devices** and tap **Add device**. Sync turns on, on your server.

> The order matters: in a release build with the encrypted server built in, tapping **Add device** first turns sync on there at once. A Space that already syncs can’t switch servers; to switch, delete the data on the server from the **Sync server** page (which turns sync off), then start again in the order above.

Once sync is on, the Devices page shows a **Save your recovery code** card; open **View and save** and keep the code safe (see [Multiple devices › Recovery code](../multi-device.md#recovery-code)).

## 6. Add a second device and check that it syncs

1. The first device shows a QR code (valid for 10 minutes).
2. The second device, also on Tailscale, scans it. Both show the same 6-digit number; on the first device tap **Same, let it join**.
3. Add a task or a note on one device, open the other, and it should appear shortly.

See [Multiple devices › Adding a second device](../multi-device.md#adding-a-second-device) for details.

## Limitations

- **No push.** The official push gateway accepts only grants signed by a trusted hub, so a self-hosted hub can’t use it. As a result:
  - A phone is not woken in the background when another device writes. New data syncs when you open the app.
  - Scheduled-task results, approvals waiting for you and proactive messages are not pushed to the phone; you see them when you open the app.
  - A reminder set on another device is booked on this phone only once the phone has synced it.
- **Reminders on the device still ring.** Each device books reminders with its own system alarm or local notification, so once a reminder has synced, it rings on time without push.
- **For push, run your own push gateway as well**, with your own APNs and FCM credentials; see the [push gateway README](../../../push-gateway/README.md). Release builds of the app talk only to our gateway, so this is mainly for people who build the app from source.
- **256 MiB per Space.** All records and snapshots together are capped at 256 MiB (plus a 1 MiB grace). The deployment config file cannot change this.
- **No time-based cleanup.** The hub never deletes old records by age; a Space only shrinks when devices upload a snapshot and compact older records. Do not delete the database files to "free space": it breaks sync for every device.
- **Devices must be on Tailscale.** While Tailscale is off the app keeps working offline and catches up once it reconnects.

## Backup

All hub state lives in the data directory (`~/nova-hub/data`, two SQLite files). Stop the relay, copy the whole directory, then start it again:

```bash
docker stop nova-relay
cp -a ~/nova-hub/data ~/nova-hub-backup-$(date +%F)
docker start nova-relay
```

With Compose the data lives in the `hub-data` volume: `docker compose -f compose.<variant>.yml stop relay`, archive it with `docker run --rm -v <project>_hub-data:/data -v "$PWD":/backup alpine tar czf /backup/hub-data.tgz -C /data .` (find the volume name with `docker volume ls`), then `start relay`.

With Option B, stop the node process before copying. Back up the bootstrap token and the config file as well.

Even if the hub data is lost, every device still holds the whole Space and keeps working offline; connecting to an empty hub means setting sync up again.

## Troubleshooting

If a device cannot connect, check in this order:

1. **Tailnet**: run `tailscale status` and confirm the hub machine and this device are online in the same tailnet. On a phone, check that the Tailscale switch is on.
2. **Serve**: on the hub machine, `tailscale serve status` should show `https://<machine>.<tailnet>.ts.net` proxying to `http://127.0.0.1:8080`.
3. **The relay**: on the hub machine, `curl http://127.0.0.1:8080/v1/chain` should return `{"error":"invalid_id"}`. If nothing answers, read the relay log (`docker logs nova-relay`). Common startup errors:
   - `bootstrap token must contain at least 24 characters`: the token file is short or empty.
   - `tls_required`: the Docker config lacks `externalTls` or `publicUrl`, or `publicUrl` is not `https://`.
   - Permission errors on the data directory: on Linux, the `chown` from step 2 was skipped.
4. **Address**: the app needs the `https://` ts.net address, with no port.
