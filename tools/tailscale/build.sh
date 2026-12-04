#!/bin/bash
set -euo pipefail
COMMIT=da5e102031f151a30e3534766ac23a903cc6f79d
REPO=https://github.com/tailscale/libtailscale
GO=go@1.27.4
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"

if [ $# -ge 1 ]; then
  CLONE="$(cd "$1" && pwd)"
else
  TMP="$(mktemp -d)"
  trap 'rm -rf "$TMP"' EXIT
  CLONE="$TMP/libtailscale"
  git clone --quiet "$REPO" "$CLONE"
  git -C "$CLONE" checkout --quiet --detach "$COMMIT"
fi

head="$(git -C "$CLONE" rev-parse HEAD)"
if [ "$head" != "$COMMIT" ]; then
  echo "refused: $CLONE is at $head, not $COMMIT"
  exit 1
fi
if [ -n "$(git -C "$CLONE" status --porcelain --untracked-files=all)" ]; then
  echo "refused: $CLONE has local changes or untracked files"
  exit 1
fi

mise x "$GO" -- make -C "$CLONE/swift" ios-fat
OUT="$CLONE/swift/build/Build/Products/Release-iphonefat/TailscaleKit.xcframework"
test -f "$OUT/ios-arm64/TailscaleKit.framework/TailscaleKit"
test -f "$OUT/ios-arm64_x86_64-simulator/TailscaleKit.framework/TailscaleKit"
mkdir -p "$ROOT/Vendor"
rm -rf "$ROOT/Vendor/TailscaleKit.xcframework"
cp -R "$OUT" "$ROOT/Vendor/TailscaleKit.xcframework"
echo "built $ROOT/Vendor/TailscaleKit.xcframework from $COMMIT"
