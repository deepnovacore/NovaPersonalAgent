#!/usr/bin/env bash
# Usage: ./probe.sh build | ./probe.sh <command> [--option=value ...]   (see README.md)
# ANDROID_SERIAL selects a device when several are attached.
set -euo pipefail
cd "$(dirname "$0")"

sdk="${ANDROID_HOME:-$HOME/Library/Android/sdk}"
export JAVA_HOME="${JAVA_HOME:-/Applications/Android Studio.app/Contents/jbr/Contents/Home}"
tree="$(git rev-parse --show-toplevel)"
key="$(printf %s "$tree" | shasum | cut -c1-12)-${NOVA_CHAT_ID:-${CLAUDE_CODE_SESSION_ID:-manual}}"
out="${NOVA_POC_OUT:-$HOME/Library/Caches/nova-call-poc}/$key"
remote=/data/local/tmp/nova-call-poc
adb="$sdk/platform-tools/adb"

latest() { ls -d "$1"/*/ | sort -V | tail -1; }

build() {
  local jar tools
  jar="$(latest "$sdk/platforms")android.jar"
  tools="$(latest "$sdk/build-tools")"
  mkdir -p "$out/classes"
  "$JAVA_HOME/bin/javac" --release 11 -Xlint:-options -cp "$jar" -d "$out/classes" CallAudioProbe.java
  "$tools/d8" --release --min-api 33 --lib "$jar" --output "$out/probe.jar" "$out"/classes/*.class
  echo "$out/probe.jar"
}

run() { "$adb" shell "CLASSPATH=$remote/probe.jar exec app_process / CallAudioProbe $*"; }

[ $# -gt 0 ] || { echo "usage: $0 build|speech|probe|capture|mic|inject|duplex|listen|takeover|recover|clean" >&2; exit 2; }
command="$1"; shift
case "$command" in
  build) build; exit ;;
  speech)
    # Synthetic agent voice for --wav; generated locally, never committed.
    mkdir -p "$out"
    say -v "${NOVA_POC_VOICE:-Tingting}" -o "$out/agent.wav" --file-format=WAVE --data-format=LEI16@16000 \
      "你好，我是 AI 助手，正在测试通话。一、二、三、四、五。"
    "$adb" shell mkdir -p "$remote"
    "$adb" push "$out/agent.wav" "$remote/agent.wav"
    exit ;;
  clean) "$adb" shell rm -rf "$remote"; rm -rf "$out"; exit ;;
esac
for arg in "$@"; do [[ "$arg" =~ ^--[a-z-]+(=[A-Za-z0-9._/-]+)?$ ]] || { echo "bad option: $arg" >&2; exit 2; }; done

build >/dev/null
"$adb" shell mkdir -p "$remote"
"$adb" push "$out/probe.jar" "$remote/probe.jar" >/dev/null
# SIGKILL skips the probe's own cleanup, so always unmute afterwards.
case "$command" in mic|inject|duplex|listen|takeover) trap 'run recover' EXIT ;; esac
run "$command" "$@"
