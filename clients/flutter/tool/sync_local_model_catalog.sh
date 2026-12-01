#!/bin/sh
# Copies the desktop local-model catalog (the single source of truth) into the Flutter assets.
set -eu
cd "$(dirname "$0")/.."
cp ../desktop/src/main/local-models/catalog.json assets/local_models/catalog.json
