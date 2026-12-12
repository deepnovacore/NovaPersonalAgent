# NearSide Flutter mobile client

Flutter mobile client, targeting iOS 17+ and Android 24+.
Implementation is in progress and this client is not part of the 0.3.0 release:
signed-device, Android, live-service and physical-audio acceptance are still open.
See docs/acceptance.md, docs/parity.md and docs/environment.md for actual evidence
and missing gates. The former native iOS client has been removed; this is the only iPhone client.
No Apple development team is committed; select yours in Xcode or pass `DEVELOPMENT_TEAM`.

The iOS project builds as **NearSide Dev** (`com.nova.novaMobile.dev`) by default, so
development and device builds install beside the TestFlight app instead of replacing it.
All app, extension, App Group and keychain identifiers derive from `NOVA_BUNDLE_ID_BASE`.
TestFlight builds come only from `tool/ios/archive_testflight.sh`, which switches back to
`com.nova.novaMobile` / NovaCore; see the script header for its environment.
Release builds point at the deployment's Space hub and push gateway through
`--dart-define=NOVA_HUB_URL=…` and `NOVA_PUSH_GATEWAY_URL=…`; `tool/release_endpoints.sh`
reads them from the environment (CI secrets) or an env file outside the repository and
prints the flags, e.g. `flutter build apk --release $(tool/release_endpoints.sh --require)`.

Run `flutter pub get`, `flutter test`, and `flutter analyze` from this directory. `flutter test` skips
the `live` and `golden` suites (see `dart_test.yaml`); opt in with `flutter test --run-skipped --tags live <file>`.
Use external SDK/cache/build storage as documented in the approved migration design.
No production endpoint or token is embedded. Development app identity is separate
from the original native application so both can coexist during comparison.

## Device connections

The Flutter app runs chat, dictation, voice and authorized Feishu collection on
this phone. Cross-device discovery, data synchronization and task delegation use
the configured Hub. Open **Devices** for device presence, connection settings and
tasks. Direct computer Runtime URLs, QR pairing and computer-chat switching have
been retired; the native iOS client is a separate implementation.

Existing local conversation messages are retained; legacy `computer` backend
metadata is migrated to `local` on load. Old Runtime keychain credentials and
snapshot caches remain untouched for recovery, but are no longer read or used.
These remote snapshot caches are not imported into local conversation history.

Build and test only in an isolated copy/output directory on the selected external
disk, namespaced by canonical worktree path and chat ID, including `TMPDIR`.

## Local agent tools

Mobile file and shell tools use a persistent `/workspace` backed by on-device Linux.
See [general agent tools](docs/general-agent-tools.md) for tool contracts, migration,
voice ownership, browser limits, and required native runtime build steps.
