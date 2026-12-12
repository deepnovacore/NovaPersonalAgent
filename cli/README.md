# NearSide

**A voice-first, local-first personal agent. NearSide talks while it works, understands you over time, and keeps your data on devices you control.**

[Website](https://deepnovacore.github.io/NovaPersonalAgent/) · [Documentation](https://deepnovacore.github.io/NovaPersonalAgent/en/docs/) · [GitHub](https://github.com/deepnovacore/NovaPersonalAgent)

```bash
npm install --global nova-personal-agent
nearside
```

The npm package is still called `nova-personal-agent`; the command it installs is `nearside`.

![NearSide: context, memory, interaction and execution around NearSide, inside a local-first device boundary with optional cloud models and end-to-end encrypted sync](https://raw.githubusercontent.com/deepnovacore/NovaPersonalAgent/main/assets/architecture/nova-overview.en.webp)

## Why NearSide

- **Talks while it works.** A front brain keeps the full-duplex conversation going while a back brain runs coding, computer-use and supervised mobile tasks.
- **Understands you over time.** A source-backed Timeline and Profile grow as you talk; every memory can be traced, edited or forgotten.
- **Local-first.** Every device keeps the whole Space. Desktop, iPhone and Android stay in step through an end-to-end encrypted sync server that stores only ciphertext — ours by default, or one you host.

<table>
  <tr>
    <td width="62%" valign="top"><img src="https://raw.githubusercontent.com/deepnovacore/NovaPersonalAgent/main/assets/gallery/stills/pc-computer-use.webp" alt="NearSide searching a video and liking it on a Mac" width="100%"><br><b>Works your computer</b> — in plain view, with approvals you control.</td>
    <td width="38%" valign="top" align="center"><img src="https://raw.githubusercontent.com/deepnovacore/NovaPersonalAgent/main/assets/gallery/stills/phone-voice-site.webp" alt="A website requested by voice on a phone" height="360"><br><b>Chats while it works</b> — describe a site by voice and keep talking.</td>
  </tr>
</table>

## Install

Requires **Node.js 22.13+** on **macOS Apple Silicon**, **Windows x64** or an **Ubuntu 22.04+ x64 desktop**.

```bash
npm install --global nova-personal-agent
nearside
```

`nearside` downloads the matching desktop app from [GitHub Releases](https://github.com/deepnovacore/NovaPersonalAgent/releases), verifies its SHA-256 digest and launches it — no source checkout or build.

## Commands

| Command | Purpose |
| --- | --- |
| `nearside` / `nearside start` | Download if needed and launch the desktop app |
| `nearside config` | Open desktop settings |
| `nearside doctor` | Check platform support, installation and the voice keys your pipeline needs |
| `nearside doctor --online` | Also test provider keys set in the environment |
| `nearside reset-state` | Move an unreadable state file aside (quit NearSide first) |
| `nearside migrate-data [--dry-run]` | Optionally move local data from `~/.nova-audio-agent` to `~/.nova-personal-agent` (quit NearSide first; `--dry-run` changes nothing) |
| `nearside --version` · `nearside --help` | Show the release version or help |

## Phones and servers

- **iPhone · NearSide** — [TestFlight](https://testflight.apple.com/join/eQrtvXYJ)
- **Android · NearSide** — [APK (arm64)](https://github.com/deepnovacore/NovaPersonalAgent/releases/download/v1.2.0/nearside-1.2.0-android-arm64.apk)
- **Headless server** — [nova-personal-agent-server](https://www.npmjs.com/package/nova-personal-agent-server) (command `nearside-server`) for Ubuntu x64 and macOS (Apple silicon)

## Upgrade

Quit NearSide and rerun the install command; settings and data carry over. Pin this release with `nova-personal-agent@1.2.0`, and back up before downgrading — an older build does not roll back data changes.

From 1.2.0 the command is `nearside`. The old `npa`, `novapersonal` and `novaaudio` commands are gone. Coming from `nova-audio-agent`? Run `npm uninstall --global nova-audio-agent` first so the command links do not collide; downloads stay under `~/.nova-audio-agent/cli/releases/`.

[Release notes](https://github.com/deepnovacore/NovaPersonalAgent/releases/tag/v1.2.0) · [Report an issue](https://github.com/deepnovacore/NovaPersonalAgent/issues) · [GPL-3.0-or-later](https://github.com/deepnovacore/NovaPersonalAgent/blob/main/LICENSE)
