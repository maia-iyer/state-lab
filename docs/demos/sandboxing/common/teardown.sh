#!/bin/sh
# Retire the demos' templates — the bracket for setup.sh. Run it after the
# sandboxes are gone: a retire is refused (409 build_in_use) while a live
# sandbox runs on the build, and a live sandbox keeps the worker's memory
# charged to your allowance.
#
# Usage, from either demo directory:
#   ../common/teardown.sh           retires no-agent-demo (setup.sh's no-arg build)
#   ../common/teardown.sh agent     retires agent-demo (setup.sh agent)

set -eu
cd "$(dirname "$0")"

case "${1:-}" in
    "") TEMPLATE_ID=no-agent-demo ;;
    agent) TEMPLATE_ID=agent-demo ;;
    *)
        echo "usage: $0 [agent]   (no argument: the no-agent template)" >&2
        exit 2
        ;;
esac

if ! mocactl sbx templates show "$TEMPLATE_ID" >/dev/null 2>&1; then
    echo "teardown.sh: no template $TEMPLATE_ID — nothing to do"
    exit 0
fi

# Release the lease (stop the worker, freeing your memory allowance at the
# host's next poll), then retire the build (--wait: until no host holds it),
# which frees the templates quota slot.
mocactl sbx templates deactivate "$TEMPLATE_ID" --stop-now
mocactl sbx templates retire "$TEMPLATE_ID" --wait

echo "teardown.sh: $TEMPLATE_ID retired (allowance and quota slot freed)"
