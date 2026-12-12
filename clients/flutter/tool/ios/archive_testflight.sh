#!/usr/bin/env bash
# Archives and exports the TestFlight build under the public identity.
#
# The Xcode project defaults to the development identity
# (com.nova.novaMobile.dev, "NearSide Dev") so local and device builds never
# replace the TestFlight install. Only this script switches back to the
# release identity. An archive made any other way carries the dev bundle id,
# which has no App Store Connect record, so its upload fails.
#
# Required environment:
#   NOVA_BUILD_ROOT       output directory, namespaced per worktree and chat
#   NOVA_LINUX_ROOT       iSH runtime built by tool/linux/ios/build_runtime.py --sdk iphoneos
#   DEVELOPMENT_TEAM      Apple team id
#   NOVA_ASC_KEY_PATH     App Store Connect API key (.p8) with cloud signing rights
#   NOVA_ASC_KEY_ID       its key id
#   NOVA_ASC_ISSUER_ID    its issuer id
#   NOVA_HUB_URL          the official Space hub (required) and, optionally,
#   NOVA_PUSH_GATEWAY_URL its push gateway; from the environment or the release
#                         endpoints file outside the repository (see
#                         tool/release_endpoints.sh)
# Pass --upload to send the export to App Store Connect; without it the .ipa
# is only written under $NOVA_BUILD_ROOT/export.
set -euo pipefail
: "${NOVA_BUILD_ROOT:?Set an output directory namespaced per worktree and chat}"
: "${NOVA_LINUX_ROOT:?Set the iSH runtime root}"
: "${DEVELOPMENT_TEAM:?Set the Apple team id}"
: "${NOVA_ASC_KEY_PATH:?Set the App Store Connect API key path}"
: "${NOVA_ASC_KEY_ID:?Set the App Store Connect API key id}"
: "${NOVA_ASC_ISSUER_ID:?Set the App Store Connect API issuer id}"

destination=export
case "${1:-}" in
  --upload) destination=upload ;;
  '') ;;
  *) echo "usage: $0 [--upload]" >&2; exit 64 ;;
esac

release_id=com.nova.novaMobile
endpoints="$("$(cd "$(dirname "$0")/.." && pwd)/release_endpoints.sh" --require)"
IFS=$'\n' read -r -d '' -a endpoint_defines <<< "$endpoints" || true
release_name=NearSide
mkdir -p "$NOVA_BUILD_ROOT"
archive="$NOVA_BUILD_ROOT/Runner.xcarchive"
rm -rf "$archive" "$NOVA_BUILD_ROOT/export" "$NOVA_BUILD_ROOT/source"
# Build from a copy under the namespace, so Flutter's generated files and build
# directory are never shared with another build of this checkout.
rsync -a --exclude=build --exclude=.dart_tool --exclude=Pods \
  --exclude=ios/Flutter/Generated.xcconfig --exclude=ios/Flutter/ephemeral \
  --exclude='assets/dev_seeds/*.json' \
  "$(cd "$(dirname "$0")/../.." && pwd)/" "$NOVA_BUILD_ROOT/source/"
cd "$NOVA_BUILD_ROOT/source"
# Private demo seeds (tool/dev_seeds.mjs) belong to development builds only.
if compgen -G 'assets/dev_seeds/*.json' >/dev/null; then
  echo "Refusing to archive: demo seeds are present in assets/dev_seeds." >&2
  exit 65
fi

auth=(
  -allowProvisioningUpdates
  -authenticationKeyPath "$NOVA_ASC_KEY_PATH"
  -authenticationKeyID "$NOVA_ASC_KEY_ID"
  -authenticationKeyIssuerID "$NOVA_ASC_ISSUER_ID"
)

flutter pub get --enforce-lockfile
# Signing happens in xcodebuild with the API key; Flutter must not look for a
# local identity first.
flutter build ios --release --config-only --no-codesign "${endpoint_defines[@]}"
# Development keys (tool/dev_keys.mjs) must never reach a release archive.
defines="$(sed -n 's/^DART_DEFINES=//p' ios/Flutter/Generated.xcconfig) ${DART_DEFINES:-}"
for define in ${defines//,/ }; do
  if printf '%s' "$define" | base64 -D 2>/dev/null | grep -q '^NOVA_DEV_'; then
    echo "Refusing to archive: a NOVA_DEV_ define is set." >&2
    exit 65
  fi
done
xcodebuild archive -workspace ios/Runner.xcworkspace -scheme Runner \
  -configuration Release -destination 'generic/platform=iOS' \
  -archivePath "$archive" -derivedDataPath "$NOVA_BUILD_ROOT/derived" \
  "${auth[@]}" \
  DEVELOPMENT_TEAM="$DEVELOPMENT_TEAM" NOVA_LINUX_ROOT="$NOVA_LINUX_ROOT" \
  NOVA_BUNDLE_ID_BASE="$release_id" NOVA_DISPLAY_NAME="$release_name"

app="$archive/Products/Applications/Runner.app"
for pair in \
  ":$release_id" \
  "PlugIns/NovaNotificationService.appex/:$release_id.NotificationService" \
  "PlugIns/NovaShareExtension.appex/:$release_id.ShareExtension" \
  "PlugIns/NovaWidgets.appex/:$release_id.Widgets"; do
  plist="$app/${pair%%:*}Info.plist"
  want="${pair#*:}"
  id="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$plist")"
  if [[ "$id" != "$want" ]]; then
    echo "expected $want in $plist, found $id" >&2
    exit 1
  fi
done

options="$NOVA_BUILD_ROOT/ExportOptions.plist"
cat > "$options" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>method</key><string>app-store-connect</string>
  <key>destination</key><string>$destination</string>
  <key>teamID</key><string>$DEVELOPMENT_TEAM</string>
  <key>signingStyle</key><string>automatic</string>
</dict></plist>
PLIST
xcodebuild -exportArchive -archivePath "$archive" \
  -exportOptionsPlist "$options" -exportPath "$NOVA_BUILD_ROOT/export" \
  "${auth[@]}"
echo "TestFlight build ($destination): $NOVA_BUILD_ROOT/export"
