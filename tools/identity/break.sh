#!/bin/bash
set -u
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
WORK="$(mktemp -d)" || exit 1
trap 'rm -rf "$WORK"' EXIT
ICONS=App/Assets.xcassets/AppIcon.appiconset
count=0

build() {
  (cd "$1" && xcodebuild -project Broker.xcodeproj -scheme App -configuration Debug -destination 'generic/platform=iOS' \
    -derivedDataPath "$2" CODE_SIGNING_ALLOWED=NO build >"$WORK/build.log" 2>&1) || { grep error: "$WORK/build.log" | sort -u; echo "does not build"; exit 1; }
}

fresh() {
  rm -rf "$WORK/copy"
  mkdir -p "$WORK/copy/$ICONS" || exit 1
  cp -R "$WORK/derived/Build/Products/Debug-iphoneos/App.app" "$WORK/copy/App.app" || exit 1
  cp "$WORK/tree/$ICONS"/* "$WORK/copy/$ICONS/" || exit 1
}

judge() { python3 -I "$ROOT/tools/identity/identity.py" "$1" "$2" 2>&1; }

expect() {
  local label=$1 want=$2 got code
  got="$(judge "$3" "$4")"
  code=$?
  if [ $code -ne 1 ] || [ "$got" != "failed: $want" ]; then echo "MISSED $label: exit $code, $got"; exit 1; fi
  count=$((count + 1))
  echo "caught $label ($want)"
}

plist() {
  fresh
  plutil -replace "$3" -string "$4" "$WORK/copy/App.app/$2Info.plist" || exit 1
  expect "$1" "$5" "$WORK/copy/App.app" "$WORK/copy"
}

mkdir "$WORK/tree" && rsync -a --exclude .git --exclude build --exclude DerivedData "$ROOT/" "$WORK/tree/" || exit 1
build "$WORK/tree" "$WORK/derived"
fresh
judge "$WORK/copy/App.app" "$WORK/copy" || { echo "the unbroken copy fails"; exit 1; }

plist "app name" "" CFBundleDisplayName Broker name
plist "service name" PlugIns/Service.appex/ CFBundleDisplayName Broker name
plist "content name" PlugIns/Content.appex/ CFBundleDisplayName Broker name
fresh
mkdir "$WORK/copy/App.app/en.lproj" && printf '"CFBundleDisplayName" = "Broker";\n' >"$WORK/copy/App.app/en.lproj/InfoPlist.strings" || exit 1
expect "strings file" name "$WORK/copy/App.app" "$WORK/copy"
plist "app id" "" CFBundleIdentifier codes.vick.other ids
plist "service id" PlugIns/Service.appex/ CFBundleIdentifier codes.vick.other ids
plist "content id" PlugIns/Content.appex/ CFBundleIdentifier codes.vick.other ids
plist "icon name" "" CFBundleIcons.CFBundlePrimaryIcon.CFBundleIconName Other icon-name
for file in AppIcon AppIcon-dark AppIcon-tinted; do
  fresh
  printf x >>"$WORK/copy/$ICONS/$file.png"
  expect "$file bytes" art "$WORK/copy/App.app" "$WORK/copy"
done

rebuilt() {
  build "$WORK/tree" "$WORK/derived"
  expect "$1" appearances "$WORK/derived/Build/Products/Debug-iphoneos/App.app" "$WORK/tree"
}
cp "$WORK/tree/$ICONS/Contents.json" "$WORK/Contents.json"
sed -e 's/AppIcon-dark/AppIcon-X/; s/AppIcon-tinted/AppIcon-dark/; s/AppIcon-X/AppIcon-tinted/' "$WORK/Contents.json" >"$WORK/tree/$ICONS/Contents.json"
rebuilt "dark and tinted swapped"
sed -e 's/AppIcon-dark/AppIcon/; s/AppIcon-tinted/AppIcon/' "$WORK/Contents.json" >"$WORK/tree/$ICONS/Contents.json"
rebuilt "one file for all"
[ $count -eq 13 ] || { echo "only $count breaks ran"; exit 1; }
echo "all $count breaks caught"
