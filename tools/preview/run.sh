#!/bin/bash
set -u
. "$(dirname "$0")/lib.sh"
build_server
start_server
compile_app "$ROOT" || { show_errors "$WORK/compile.log"; die "the app does not compile"; }
run_tests "$ROOT" "$WORK/run.xcresult" ${ONLY:+$ONLY}
code=$?
show_errors "$WORK/test.log"
server_answers || die "the server stopped answering"
python3 -I "$TOOLS/results.py" "$WORK/run.xcresult" passed || die "tests"
[ $code -eq 0 ] || die "xcodebuild exit $code"
echo "preview passed"
