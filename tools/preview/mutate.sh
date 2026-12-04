#!/bin/bash
set -u
. "$(dirname "$0")/lib.sh"
build_server
mkdir "$WORK/clean" && rsync -a --exclude .git --exclude build --exclude DerivedData "$ROOT/" "$WORK/clean/" || die "copy"
tree="$WORK/tree"
fresh() { rsync -a --delete --checksum "$WORK/clean/" "$tree/" || die "copy"; }
fresh
start_server
compile_app "$tree" || { show_errors "$WORK/compile.log"; die "the unmutated app does not compile"; }
run_tests "$tree" "$WORK/control.xcresult"
control=$?
server_answers || die "the server stopped answering"
python3 -I "$TOOLS/results.py" "$WORK/control.xcresult" passed || die "the unmutated code fails"
[ $control -eq 0 ] || die "control xcodebuild exit $control"
echo "control passed"
bad=0
while read -r name test <&3; do
  if [ -n "${MUTATIONS:-}" ] && [[ " $MUTATIONS " != *" $name "* ]]; then continue; fi
  fresh
  python3 -I "$TOOLS/mutate.py" apply "$tree" "$name" || die "$name did not apply"
  diff -rq "$WORK/clean" "$tree" >/dev/null && die "$name changed nothing"
  start_server
  compile_app "$tree" || { show_errors "$WORK/compile.log"; die "$name does not compile"; }
  case "$test" in test*) only="UITests/TabsUITests/$test" ;; *) only="CoreTests/$test()" ;; esac
  run_tests "$tree" "$WORK/$name.xcresult" -only-testing:"$only"
  server_answers || die "$name: the server stopped answering"
  if python3 -I "$TOOLS/results.py" "$WORK/$name.xcresult" failed "$test"; then echo "caught $name"; else echo "MISSED $name"; bad=1; fi
done 3< <(python3 -I "$TOOLS/mutate.py" list)
[ $bad -eq 0 ] || die "mutations missed"
[ -z "${MUTATIONS:-}" ] || die "partial run"
echo "every mutation caught"
