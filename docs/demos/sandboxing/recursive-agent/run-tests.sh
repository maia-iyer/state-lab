#!/bin/sh
# A tiny stand-in test suite for this demo: it is the failing test the agent
# is asked to fix in step 4b of README.md, run inside sandbox B. The sibling
# demo ../nested-sandboxes/ runs the same suite by hand after writing
# note.txt itself.
#
# Pure POSIX sh, no network, no dependencies. Safe to run from anywhere: it
# cds to its own directory first.

cd "$(dirname "$0")" || exit 1

pass=0
fail=0

check() {
    # check <description> <command...>
    desc=$1
    shift
    if "$@" >/dev/null 2>&1; then
        echo "ok   - $desc"
        pass=$((pass + 1))
    else
        echo "FAIL - $desc"
        fail=$((fail + 1))
    fi
}

check "README.md is present"                      test -f README.md
check "../common/setup.sh is present"              test -f ../common/setup.sh
check "../common/setup.sh is executable"           test -x ../common/setup.sh
check "../common/setup.sh parses"                  sh -n ../common/setup.sh
check "../common/Dockerfile.agent is present"      test -f ../common/Dockerfile.agent
check "../common/teardown.sh is present"           test -f ../common/teardown.sh
check "../common/teardown.sh is executable"        test -x ../common/teardown.sh
check "../common/teardown.sh parses"               sh -n ../common/teardown.sh
check "run-tests.sh is present"                    test -f run-tests.sh
check "run-tests.sh is executable"                 test -x run-tests.sh
check "run-tests.sh parses"                         sh -n run-tests.sh

# The test the agent is asked to fix (step 4b): it starts red and goes green
# once the agent has written note.txt.
check "note.txt records a run in B" grep -q done-in-B note.txt

echo
echo "passed $pass, failed $fail"
[ "$fail" -eq 0 ]
