# Nova Personal Agent server

v0.4.0 brings scheduled Agent Tasks, incremental source processing, source-backed Profile updates and additional coding backends. Manage tasks and talk to Nova through the paired iPhone client.

[Website](https://deepnovacore.github.io/NovaPersonalAgent/) · [Release notes](https://github.com/deepnovacore/NovaPersonalAgent/releases/tag/v0.4.0)

Run Nova without Electron on Ubuntu 22.04+ x64 or macOS on Apple silicon using Node.js >=22.14.0.

```sh
npm install --global nova-personal-agent-server@latest
nearside onboard
```

`onboard` creates `~/.nearside` (private), asks for the voice pipeline and its API keys, writes `~/.nearside/server.env` (0600), registers a background service (launchd on macOS, `systemd --user` on Linux) and can add your phone right away. Re-run it any time to change answers; an existing `~/.nova-remote/server.env` can be imported.

Day to day:

```sh
nearside gateway status            # service state and whether the port answers
nearside gateway restart           # after changing configuration
nearside logs -f                   # follow the gateway log
nearside config set KEY VALUE      # edit server.env; `config list` masks secrets
nearside doctor                    # check everything and print the fix for each problem
nearside gateway run               # foreground instead of the service
```

On Linux the log goes to the user journal, which rotates it. On macOS launchd appends to `~/.nearside/logs/gateway.log` without rotating it; when it grows too large run `nearside gateway stop`, delete the file and `nearside gateway start`.

Use `--home DIR` or `NEARSIDE_HOME` for another home; each home installs its own service (`nearside.gateway` / `nearside-gateway.service` for `~/.nearside`, a name with a short hash of the path otherwise), so give each instance its own `SERVER_PORT`. The gateway listens on loopback (port 19876 unless `SERVER_PORT` is set); the service does not read desktop settings. See the [remote service guide](https://github.com/deepnovacore/NovaPersonalAgent/blob/main/docs/en/deployment/remote-server.md) for configuration and private WSS access.

Phones join through an encrypted sync server (hub):

```sh
nearside space create https://your-hub.example
nearside space invite
```

`space create` turns on sync (without an address it uses `NOVA_HUB_URL`) and shows the recovery code once. `space invite` shows a QR valid for 10 minutes: on the phone tap **Scan to join**, or **Settings › Devices › Join a Space from another device**, then type `y` when both show the same six digits. `space status` lists the devices and `space remove DEVICE` removes one. SSH needs a TTY (`ssh -t`); Ctrl+C cancels without stopping the service. See [Multiple devices](https://github.com/deepnovacore/NovaPersonalAgent/blob/main/docs/en/multi-device.md).

## Upgrading

### From `npa-server` (0.4.x)

The `npa-server` command is gone; nothing forwards to it. To move an existing host:

1. Stop the old service (Ctrl+C in its terminal, or `systemctl --user stop`/`disable` on any unit you wrote for it).
2. If your environment file is not `~/.nova-remote/server.env` (for example `/etc/nova/server.env`), copy it to `~/.nova-remote/server.env` (`chmod 600`) first; onboarding only looks there, and starting without it creates a new host credential that paired phones do not know.
3. If you exported `SERVER_PORT` or `SERVER_TOKEN_FILE` in the shell instead of keeping them in `~/.nova-remote/server.env`, add them to that file first, so the import keeps the same port and host credential.
4. Install this version and run `nearside onboard`. It offers to import `~/.nova-remote/server.env` (only when `~/.nearside/server.env` does not exist yet), keeping its credentials, data paths and paired devices, then installs the background service.
5. Replace `npa-server --env-file FILE start` with `nearside gateway run` (or the service), `npa-server token-init` with nothing (the gateway creates its token), and `npa-server --env-file FILE space …` with `nearside space …`.

Install or update with `npm install --global nova-personal-agent-server@latest`, or pin `nova-personal-agent-server@0.4.0`. Run `nearside gateway stop` and back up `~/.nearside` before upgrading, then `nearside gateway restart`; installing a different version changes the executable, not the persisted data.
