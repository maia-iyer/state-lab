#!/bin/sh
# A tiny stand-in test suite for this demo: it gives the copy-paste block in
# no-agent.md (step 4b) something real to run inside sandbox B, and the agent
# task in README.md (step 4b) a failing test to fix.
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

check "README.md is present"       test -f README.md
check "no-agent.md is present"     test -f no-agent.md
check "setup.sh is present"        test -f setup.sh
check "setup.sh is executable"     test -x setup.sh
check "setup.sh parses"            sh -n setup.sh
check "Dockerfile is present"      test -f Dockerfile
check "teardown.sh is present"     test -f teardown.sh
check "teardown.sh is executable"  test -x teardown.sh
check "teardown.sh parses"         sh -n teardown.sh
check "run-tests.sh is present"    test -f run-tests.sh
check "run-tests.sh is executable" test -x run-tests.sh
check "run-tests.sh parses"        sh -n run-tests.sh

# The test the agent is asked to fix (README step 4b). The no-agent flow
# writes note.txt just before running this suite, so it passes there; for
# the agent it starts red and goes green once note.txt exists.
check "note.txt records a run in B" grep -q done-in-B note.txt

echo
echo "passed $pass, failed $fail"
[ "$fail" -eq 0 ]
