#!/bin/sh
# Compose entrypoint: writes the relay deployment config from environment, keeps a generated
# bootstrap token in the data volume, then runs the relay. Nothing here is secret except the
# token file, which never leaves /data.
set -eu
umask 077
: "${PUBLIC_URL:?PUBLIC_URL is required (the https:// address the apps will use)}"
: "${TRUSTED_PROXIES:?TRUSTED_PROXIES is required (JSON array of the exact IPs of the proxy)}"
case "$PUBLIC_URL" in https://*) ;; *) echo "PUBLIC_URL must start with https://" >&2; exit 1 ;; esac
token=/data/bootstrap-token
[ -s "$token" ] || head -c 32 /dev/urandom | base64 | tr -d '\n' > "$token"
cat > /data/config.json <<JSON
{
  "dataDirectory": "/data",
  "bootstrapTokenFile": "$token",
  "bind": "0.0.0.0",
  "port": 8080,
  "externalTls": true,
  "publicUrl": "$PUBLIC_URL",
  "openSpaceCreation": true,
  "trustedProxyAddresses": $TRUSTED_PROXIES
}
JSON
exec node /app/relay/cli.js --config /data/config.json
