#!/bin/sh
# Make this demo's own sandbox template (no-agent-demo) and make it ready
# for workloads: `mocactl sbx up --template no-agent-demo` (step 3, and the
# inner up in step 5a) boots both A and B from it.
#
# Laptop-side, once per deployment — re-runs are cheap: the same create
# again answers the build it already made (reused), and activate on an
# active build returns at once. The bracket is teardown.sh, run after the
# sandboxes are gone.
#
# Preconditions, checked not assumed:
#   - the deployment has a template store (mocactl sbx policy answers);
#   - the image's registry is on the policy's allowlist (create --dry-run
#     names the rule a create would fail).
# Your memory allowance and quota slots are the server's to judge: its
# refusals (403 templates_not_enabled, 429 quota_exceeded) name themselves.

set -eu
cd "$(dirname "$0")"

TEMPLATE_ID=no-agent-demo
# The policy profile the create names (mocactl sbx policy lists them):
PROFILE=${MOCACTL_TEMPLATE_PROFILE:-base}
# The image moca's own default template builds from (bash, git, Python 3 —
# what this demo's guests need). Override with MOCACTL_TEMPLATE_IMAGE when
# moca publishes a newer remote-worker digest:
IMAGE=${MOCACTL_TEMPLATE_IMAGE:-'ghcr.io/rossoctl/moca-remote-worker@sha256:70f59799004e19c21ebfe55574bfc9face40238dff38e267ef27d75ffcd8b6c6'}

# 1. The template store must be there at all (400 invalid_request = off).
if ! mocactl sbx policy >/dev/null 2>&1; then
    echo "setup.sh: mocactl sbx policy failed — this deployment has no" >&2
    echo "          template store. An operator must enable it; until then" >&2
    echo "          only the templates the operator provides can be used." >&2
    exit 1
fi

# 2. The spec — same shape as moca's own default (deploy/sbx/
#    template-onboarding/examples/default.json in the moca tree): the
#    remote-worker image, sized for this demo, egress on (the loopback
#    forwarder the credential injection reaches through), no seed. jq
#    builds it, so $IMAGE needs no quoting care.
SPEC=$(mktemp)
trap 'rm -f "$SPEC"' EXIT
jq -n --arg id "$TEMPLATE_ID" --arg image "$IMAGE" '{
    schema: "moca-sbx-template-spec/1",
    id: $id,
    description: "recursive-agent demo: bash, git, Python 3 — what its guests need",
    image: $image,
    egress: true,
    guest_ram_mb: 256,
    vcpus: 1,
    tools: ["bash", "git", "python3"],
    probe: {
        cmd: "git --version && python3 -c \"print(6*7)\"",
        expect: ["^git version ", "^42$"],
        expect_rc: 0,
        timeout_s: 120
    },
    seed: ""
}' > "$SPEC"

# 3. Check, create, follow the build, start the worker. Private: only you
#    and admins see it (A's mocactl acts as you, so it can use it). An
#    active build holds memory from your allowance until teardown.sh.
mocactl sbx templates create --spec "$SPEC" --profile "$PROFILE" \
    --visibility private --dry-run
mocactl sbx templates create --spec "$SPEC" --profile "$PROFILE" \
    --visibility private
mocactl sbx templates follow "$TEMPLATE_ID"
mocactl sbx templates activate "$TEMPLATE_ID" --wait

echo
echo "TEMPLATE=$TEMPLATE_ID — both A and B boot from it; teardown.sh retires it"
