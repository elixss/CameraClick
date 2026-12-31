#!/bin/zsh
# All checks that run on the Mac, side by side.
cd "$(dirname "$0")/.."; T=$(mktemp -d); K=Engine/terminus/krw; pids=()
{ xcrun clang -fobjc-arc -Wall -Wno-unused-function -DCC_DIRECT -framework Foundation -IEngine -Itests tests/link_host.m tests/link_model.m Engine/Link.m -o $T/link && $T/link } > $T/link.log 2>&1 & pids+=($!)
{ xcrun clang -fobjc-arc -w -framework Foundation -I$K tests/quiet_test.m $K/transport.m $K/krw_util.m -o $T/quiet && $T/quiet } > $T/quiet.log 2>&1 & pids+=($!)
{ xcrun clang -fobjc-arc -Wall -framework Foundation -IEngine tests/gestalt_test.m Engine/Gestalt.m -o $T/gestalt && $T/gestalt } > $T/gestalt.log 2>&1 & pids+=($!)
rc=0; for p in $pids; do wait $p || rc=1; done; cat $T/quiet.log $T/gestalt.log $T/link.log; [ $rc = 0 ] && echo "ALL PASSED" || echo "FAILED"; exit $rc
