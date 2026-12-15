# NearSide server

The headless NearSide host: NearSide's runtime as a background service, without the desktop app. It can start a Space and let your phones join it through the encrypted sync server.

[Website](https://deepnovacore.github.io/NovaPersonalAgent/) · [Release notes](https://github.com/deepnovacore/NovaPersonalAgent/releases/tag/v1.2.0)

Run NearSide without Electron on Ubuntu 22.04+ x64 or macOS on Apple silicon using Node.js >=22.14.0.

```sh
npm install --global nova-personal-agent-server@latest
nearside-server onboard
```

`onboard` creates `~/.nearside-server` (private), asks for the voice pipeline and its API keys, writes `~/.nearside-server/server.env` (0600), registers a background service (launchd on macOS, `systemd --user` on Linux) and can add your phone right away. Re-run it any time to change answers; an existing `~/.nova-remote/server.env` can be imported.

Day to day:

```sh
nearside-server gateway status            # service state and whether the port answers
nearside-server gateway restart           # after changing configuration
nearside-server logs -f                   # follow the gateway log
nearside-server config set KEY VALUE      # edit server.env; `config list` masks secrets
nearside-server doctor                    # check everything and print the fix for each problem
nearside-server gateway run               # foreground instead of the service
```

On Linux the log goes to the user journal, which rotates it. On macOS launchd appends to `~/.nearside-server/logs/gateway.log` without rotating it; when it grows too large run `nearside-server gateway stop`, delete the file and `nearside-server gateway start`.

Use `--home DIR` or `NEARSIDE_SERVER_HOME` for another home; each home installs its own service (`nearside-server.gateway` / `nearside-server-gateway.service` for `~/.nearside-server`, a name with a short hash of the path otherwise), so give each instance its own `SERVER_PORT`. The gateway listens on loopback (port 19876 unless `SERVER_PORT` is set); apart from the language below, the service does not read desktop settings. Configuration is the home's `server.env`: re-run `onboard` or use `nearside-server config set`, then `nearside-server gateway restart`.

The npm package is still called `nova-personal-agent-server`; the command it installs is `nearside-server`.

Phones join through an encrypted sync server (hub):

```sh
nearside-server space create https://your-hub.example
nearside-server space invite
```

`space create` turns on sync on that hub and shows the recovery code once. The server has no built-in hub address: pass one, or keep it in `NOVA_HUB_URL` (`nearside-server config set NOVA_HUB_URL https://…`), which `onboard` also asks for. `space invite` shows a QR valid for 10 minutes: on the phone tap **Scan to join**, or **Settings › Devices › Scan to connect a computer**, then type `y` when both show the same six digits. `space status` lists the devices and `space remove DEVICE` removes one. SSH needs a TTY (`ssh -t`); Ctrl+C cancels without stopping the service. See [Multiple devices](https://github.com/deepnovacore/NovaPersonalAgent/blob/main/docs/en/multi-device.md).

## Upgrading

### From `novapersonal-server` (0.4.x)

The `novapersonal-server` command is gone; nothing forwards to it. To move an existing host:

1. Stop the old service (Ctrl+C in its terminal, or `systemctl --user stop`/`disable` on any unit you wrote for it).
2. If your environment file is not `~/.nova-remote/server.env` (for example `/etc/nova/server.env`), copy it to `~/.nova-remote/server.env` (`chmod 600`) first; onboarding only looks there, and starting without it creates a new host credential that paired phones do not know.
3. If you exported `SERVER_PORT` or `SERVER_TOKEN_FILE` in the shell instead of keeping them in `~/.nova-remote/server.env`, add them to that file first, so the import keeps the same port and host credential.
4. Install this version and run `nearside-server onboard`. It offers to import `~/.nova-remote/server.env` (only when `~/.nearside-server/server.env` does not exist yet), keeping its credentials, data paths and paired devices, then installs the background service.
5. Replace `novapersonal-server --env-file FILE start` with `nearside-server gateway run` (or the service), `novapersonal-server token-init` with nothing (the gateway creates its token), and `novapersonal-server --env-file FILE space …` with `nearside-server space …`.

Install or update with `npm install --global nova-personal-agent-server@latest`, or pin `nova-personal-agent-server@1.2.0`. Run `nearside-server gateway stop` and back up `~/.nearside-server` before upgrading, then `nearside-server gateway restart`; installing a different version changes the executable, not the persisted data.

Terminal messages and the assistant's replies are in Chinese or English: `PROMPT_LANGUAGE` (`zh-CN` / `en`) if set (`nearside-server config set PROMPT_LANGUAGE en`), else the language in this machine's NearSide desktop app settings, else the system locale (`LC_ALL`, `LC_MESSAGES`, `LANG`; anything but `zh` is English). A background service usually has no locale, so without a desktop app `onboard` writes the language into `server.env`; with neither, the assistant replies in Chinese as before. A running service picks up a change after `gateway restart`.
