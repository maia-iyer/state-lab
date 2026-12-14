#!/bin/sh
# Retire this demo's template — the bracket for setup.sh. Run it after the
# sandboxes are gone: a retire is refused (409 build_in_use) while a live
# sandbox runs on the build, and a live sandbox keeps the worker's memory
# charged to your allowance.

set -eu
cd "$(dirname "$0")"

TEMPLATE_ID=no-agent-demo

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
