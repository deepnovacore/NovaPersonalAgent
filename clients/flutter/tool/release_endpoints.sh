#!/usr/bin/env bash
# Prints the --dart-define flags that point a build at the deployment's Space
# hub, push gateway, statistics endpoint and avatar RTC service (NOVA_HUB_URL,
# NOVA_PUSH_GATEWAY_URL, NOVA_TELEMETRY_URL, NOVA_RTC_URL), one per line.
#
# Public source names no endpoint. Values come from the environment (CI
# secrets) or, for local releases, from an env file kept outside the
# repository: $NOVA_RELEASE_ENDPOINTS, default
# ~/.config/nova-release/endpoints.env, with lines such as
#   NOVA_HUB_URL=https://example.org/space/hub
#   NOVA_PUSH_GATEWAY_URL=https://example.org/space/push
#   NOVA_TELEMETRY_URL=https://example.org/stats
#   NOVA_RTC_URL=https://example.org
# Environment variables win over the file.
#
# Usage: release_endpoints.sh [--require]
#   --require  fail unless the hub and the statistics endpoint are set
#              (release builds: a release without the statistics address
#              would silently send nothing); without a push gateway the
#              build simply never registers for wakeups, and without an RTC
#              origin the build offers no avatar call
set -euo pipefail
require=0
case "${1:-}" in
  --require) require=1 ;;
  '') ;;
  *) echo "usage: $0 [--require]" >&2; exit 64 ;;
esac

file="${NOVA_RELEASE_ENDPOINTS:-$HOME/.config/nova-release/endpoints.env}"
from_file() {
  [[ -f "$file" ]] || return 0
  sed -n "s/^[[:space:]]*$1=//p" "$file" | tail -n 1 | tr -d '\r"'"'"
}
hub="${NOVA_HUB_URL:-$(from_file NOVA_HUB_URL)}"
push="${NOVA_PUSH_GATEWAY_URL:-$(from_file NOVA_PUSH_GATEWAY_URL)}"
telemetry="${NOVA_TELEMETRY_URL:-$(from_file NOVA_TELEMETRY_URL)}"
rtc="${NOVA_RTC_URL:-$(from_file NOVA_RTC_URL)}"

for pair in "NOVA_HUB_URL=$hub" "NOVA_PUSH_GATEWAY_URL=$push" "NOVA_TELEMETRY_URL=$telemetry" "NOVA_RTC_URL=$rtc"; do
  name="${pair%%=*}" value="${pair#*=}"
  # One spelling of each address: clients compare it with what a Space stored (no trailing slash).
  while [[ "$value" == */ ]]; do value="${value%/}"; done
  if [[ -z "$value" ]]; then
    if (( require )) && [[ "$name" == NOVA_HUB_URL || "$name" == NOVA_TELEMETRY_URL ]]; then
      echo "$name is not set (environment or $file)" >&2
      exit 65
    fi
    continue
  fi
  # An https address, optionally with a path prefix the clients resolve v1/... under; no query or credentials.
  if ! [[ "$value" =~ ^https://[A-Za-z0-9.-]+(:[0-9]+)?(/[A-Za-z0-9._~-]+)*$ ]]; then
    echo "$name must be an https address without query or credentials, got: $value" >&2
    exit 65
  fi
  printf -- '--dart-define=%s=%s\n' "$name" "$value"
done
