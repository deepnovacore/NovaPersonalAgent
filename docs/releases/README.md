# Release notes and publishing

Each `vX.Y.Z.md` here is the body of the GitHub release of that tag (`release-publish.yml` uses it when present).

## Android APK

`release-publish.yml` publishes the desktop packages, the server tarball and npm; it does not build or upload the Android APK. Attach it to the release by hand, with its checksum:

```bash
gh release upload vX.Y.Z nearside-X.Y.Z-android-arm64.apk nearside-X.Y.Z-android-arm64.apk.sha256
```

Sideloaded Android builds check `releases/latest` once a day and offer an update only when that release:

- is not a prerelease or draft,
- has a tag newer than the installed version, and
- carries an asset whose name ends in `-android-arm64.apk`.

A release published without the APK therefore offers no update to phones, even though it is newer. The opening paragraph of the notes (the text before the first list) is shown as the update's summary, so keep it short and readable on its own.
