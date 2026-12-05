Development builds only. `node tool/dev_keys.mjs` copies private demo packs
(`<pack>/seed.json`) here as `<pack>.json`, and the developer test page lists
them for a one-tap import. The JSON files are ignored by Git and release
archives refuse to build while any is present.
