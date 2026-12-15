<!-- Keep in sync with docs/zh-CN/upgrading.md -->

# Upgrading and the data directory

## Upgrading

Quit NearSide and run the install command again; settings and data carry over:

```bash
npm install --global nova-personal-agent@latest
```

To pin a release, install a specific version such as `nova-personal-agent@1.2.0`.

From 1.2.0 the `npa`, `novapersonal` and `novaaudio` commands are gone; use `nearside`. The npm package is still `nova-personal-agent`.

## Data directory

Fresh installs keep their data in `~/.nova-personal-agent`. An existing `~/.nova-audio-agent` continues to work; to move it to the new directory, run this while NearSide is closed:

```bash
nearside migrate-data --dry-run   # lists what would move, sizes and conflicts; changes nothing
nearside migrate-data             # moves it
```

Migration is optional. The full rules (locks, resuming or rolling back an interrupted run, the desktop configuration directory) are in [Configuration · Local data location](configuration.md#local-data-location).

## Downgrading

State files are versioned, and going back to an older release does not roll back data changes. Back up your NearSide data first, then run:

```bash
nearside reset-state
```

[Getting started](getting-started.md) · [Configuration](configuration.md) · [Multiple devices](multi-device.md)
