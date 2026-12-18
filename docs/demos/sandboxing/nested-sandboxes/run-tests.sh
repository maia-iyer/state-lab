#!/bin/sh
# A tiny stand-in test suite for this demo: it gives the copy-paste block in
# step 4b of README.md something real to run inside sandbox B. The sibling
# demo ../recursive-agent/ runs the same suite there, as the failing test
# its agent is asked to fix.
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
check "setup.sh is present"         test -f setup.sh
check "setup.sh is executable"      test -x setup.sh
check "setup.sh parses"             sh -n setup.sh
check "Dockerfile is present"       test -f Dockerfile
check "teardown.sh is present"      test -f teardown.sh
check "teardown.sh is executable"   test -x teardown.sh
check "teardown.sh parses"          sh -n teardown.sh
check "run-tests.sh is present"     test -f run-tests.sh
check "run-tests.sh is executable"  test -x run-tests.sh
check "run-tests.sh parses"         sh -n run-tests.sh

# The work this demo does in B: step 4b writes note.txt just before running
# this suite, so it passes. (For ../recursive-agent/ the same check starts
# red and goes green once its agent has written note.txt.)
check "note.txt records a run in B" grep -q done-in-B note.txt

echo
echo "passed $pass, failed $fail"
[ "$fail" -eq 0 ]
