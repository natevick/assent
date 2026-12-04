COMMIT=69bfd45bc56f5f8ae2a68b84891b5c4aa463bb24
REPO=https://github.com/natevick/norm-broker.git
SIM=A3E68917-881B-4C39-BD45-573D3953A36E
BASE=http://127.0.0.1:8099
NAME=broker-swift-preview
TOOLS="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$TOOLS/../.." && pwd)"
LOCK="$(getconf DARWIN_USER_TEMP_DIR)broker-swift-preview.lock"
PUSHER=""
export TEST_RUNNER_BROKER_PREVIEW_URL=$BASE TEST_RUNNER_BROKER_PREVIEW_HOST=broker.tailnet-test.ts.net

die() { echo "FAILED: $*" >&2; exit 1; }

cleanup() {
  [ -n "$PUSHER" ] && kill "$PUSHER" 2>/dev/null
  docker rm -f "$NAME" >/dev/null 2>&1
  rm -f "$LOCK"
  if [ -n "${KEEP:-}" ]; then echo "kept $WORK"; else rm -rf "$WORK"; fi
}

/usr/bin/shlock -f "$LOCK" -p $$ || die "another preview run is using the server and simulator"
WORK="$(mktemp -d)" || die "mktemp"
trap cleanup EXIT
trap 'exit 1' INT TERM HUP

build_server() {
  git clone --quiet "$REPO" "$WORK/norm-broker" || die "clone"
  git -C "$WORK/norm-broker" checkout --quiet --detach "$COMMIT" || die "checkout"
  [ "$(git -C "$WORK/norm-broker" rev-parse HEAD)" = "$COMMIT" ] || die "wrong commit"
  cp "$TOOLS/swift_preview_test.go" "$WORK/norm-broker/web/" || die "copy fixture"
  [ "$(git -C "$WORK/norm-broker" status --porcelain --ignored --untracked-files=all)" = "?? web/swift_preview_test.go" ] || die "the clone differs from $COMMIT"
  mkdir "$WORK/bin"
  (cd "$WORK/norm-broker/web" && GOOS=linux GOARCH=arm64 CGO_ENABLED=0 mise x go@1.27.4 -- go test -c -o "$WORK/bin/web.test" .) || die "server compile"
  [ "$(git -C "$WORK/norm-broker" status --porcelain --ignored --untracked-files=all)" = "?? web/swift_preview_test.go" ] || die "the build changed the clone"
}

server_answers() { curl -fsS -m 5 -o /dev/null "$BASE/__now"; }

start_server() {
  docker rm -f "$NAME" >/dev/null 2>&1
  docker run -d --name "$NAME" -p 127.0.0.1:8099:8099 -v "$WORK/norm-broker/web":/w:ro -v "$WORK/bin":/b:ro -w /w \
    -e SWIFT_PREVIEW_ADDR=0.0.0.0:8099 --user nobody -e TMPDIR=/tmp --entrypoint /b/web.test postgres:18.6 \
    -test.run '^TestServeForSwift$' -test.timeout 60m >/dev/null || die "docker run"
  for _ in $(seq 1 30); do server_answers 2>/dev/null && break; sleep 0.5; done
  server_answers || { docker logs --tail 20 "$NAME"; die "the server does not answer"; }
  [ -n "$PUSHER" ] && kill "$PUSHER" 2>/dev/null
  python3 -I "$TOOLS/pusher.py" "$SIM" "$BASE" "$WORK" >>"$WORK/pusher.log" 2>&1 &
  PUSHER=$!
}

compile_app() {
  (cd "$1" && xcodebuild -project Broker.xcodeproj -scheme App -destination "id=$SIM" -derivedDataPath "$WORK/derived" build-for-testing >"$WORK/compile.log" 2>&1)
}

run_tests() {
  local tree=$1 bundle=$2
  shift 2
  xcrun simctl boot "$SIM" 2>/dev/null
  xcrun simctl bootstatus "$SIM" >/dev/null 2>&1
  xcrun simctl uninstall "$SIM" codes.vick.broker 2>/dev/null
  (cd "$tree" && xcodebuild -project Broker.xcodeproj -scheme App -destination "id=$SIM" -derivedDataPath "$WORK/derived" -resultBundlePath "$bundle" "$@" test-without-building >"$WORK/test.log" 2>&1)
}

show_errors() { grep -E 'error:|✘' "$1" | sort -u | cut -c1-240 | head -30; }
