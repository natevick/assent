#!/bin/bash
set -u
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
WORK="$(mktemp -d)" || exit 1
trap 'rm -rf "$WORK"' EXIT
for config in Debug Release; do
  (cd "$ROOT" && xcodebuild -project Broker.xcodeproj -scheme App -configuration "$config" -destination 'generic/platform=iOS' \
    -derivedDataPath "$WORK/derived" CODE_SIGNING_ALLOWED=NO build >"$WORK/$config.log" 2>&1) || { grep error: "$WORK/$config.log" | sort -u; echo "$config does not build"; exit 1; }
  echo "$config:"
  python3 -I "$ROOT/tools/identity/identity.py" "$WORK/derived/Build/Products/$config-iphoneos/App.app" "$ROOT" || exit 1
done
