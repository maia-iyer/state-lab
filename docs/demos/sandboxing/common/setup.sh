#!/bin/sh
# Make the sandboxing demos' own sandbox templates and make them ready for
# workloads. Shared bracket for the two demos this directory serves:
# `mocactl sbx up --template no-agent-demo` (../nested-sandboxes/) and
# `mocactl sbx up --template agent-demo` (../recursive-agent/) boot
# sandbox A from them.
#
# Usage, from either demo directory:
#   ../common/setup.sh           no-agent-demo — bash, git, Python 3, Node, mocactl
#   ../common/setup.sh agent     agent-demo    — the same, plus Pi (the coding
#                        agent ../recursive-agent/ runs inside A; B boots from
#                        the deployment default in both demos)
#
# A template is not just a spec over moca's base image: the demos build
# their own images (Dockerfile / Dockerfile.agent, this directory) — the
# remote-worker image plus what the inner level needs — push them to ghcr.io
# under your name, and point the specs at their digests. The probe in the
# spec (node --version && mocactl --version, plus pi --version for the
# agent template) is the proof the extras are baked in.
#
# Laptop-side, once per deployment. Re-runs are cheap: with the template
# already registered and active this script only re-activates it; set
# FORCE=1 to rebuild the image and queue a new build of the template. The
# bracket is teardown.sh (same argument), run after the sandboxes are gone.
#
# Needs: podman; push access to ghcr.io (a GitHub PAT with write:packages,
# `podman login ghcr.io` once); GHCR_OWNER set to your GitHub username; for
# the agent template, npm (Node 22+) to install Pi on the laptop.
#
# Preconditions, checked not assumed:
#   - the deployment has a template store (mocactl sbx policy answers);
#   - the image's registry is on the policy's allowlist (create --dry-run
#     names the rule a create would fail).
# Your memory allowance and quota slots are the server's to judge: its
# refusals (403 templates_not_enabled, 429 quota_exceeded) name themselves.

set -eu
cd "$(dirname "$0")"

case "${1:-}" in
    "") MODE=noagent; TEMPLATE_ID=no-agent-demo; DOCKERFILE=Dockerfile ;;
    agent) MODE=agent; TEMPLATE_ID=agent-demo; DOCKERFILE=Dockerfile.agent ;;
    *)
        echo "usage: $0 [agent]   (no argument: the no-agent template)" >&2
        exit 2
        ;;
esac

# The policy profile the create names (mocactl sbx policy lists them):
PROFILE=${MOCACTL_TEMPLATE_PROFILE:-base}
# Where mocactl itself comes from (downloaded into kit/ for the image):
MOCACTL_URL=${MOCACTL_URL:-'https://github.com/rossoctl/moca/releases/latest/download/mocactl.mjs'}
# Where Pi comes from (installed into kit/pi/ for the agent image):
PI_PACKAGE=${PI_PACKAGE:-'@earendil-works/pi-coding-agent'}

# 1. The template store must be there at all (400 invalid_request = off).
if ! mocactl sbx policy >/dev/null 2>&1; then
    echo "setup.sh: mocactl sbx policy failed — this deployment has no" >&2
    echo "          template store. An operator must enable it; until then" >&2
    echo "          only the templates the operator provides can be used." >&2
    exit 1
fi

# 2. Already registered? Then only (re)activate — unless FORCE=1, which
#    rebuilds the image (its digest changes: latest mocactl, newest Node)
#    and queues a new build of the template.
if [ "${FORCE:-}" != "1" ] &&
   mocactl sbx templates show "$TEMPLATE_ID" --json 2>/dev/null |
   jq -e '[.builds[] | select(.status == "registered" and ((.tags // []) | index("default")))] | length > 0' >/dev/null 2>&1; then
    echo "setup.sh: $TEMPLATE_ID already registered — activating (FORCE=1 rebuilds)"
    mocactl sbx templates activate "$TEMPLATE_ID" --wait
    echo
    echo "TEMPLATE=$TEMPLATE_ID"
    exit 0
fi

# 3. Where the image goes: your ghcr.io, lower-case (GHCR refuses capitals).
: "${GHCR_OWNER:?set GHCR_OWNER to your GitHub username (or org) — setup.sh pushes the demo image to ghcr.io under it)}"
REPO="ghcr.io/$(printf '%s' "$GHCR_OWNER" | tr 'A-Z' 'a-z')/$TEMPLATE_ID"

# 4. The image's ingredients, downloaded on the laptop (where your network
#    trust lives — podman's VM may not reach nodejs.org, github.com or the
#    npm registry) into kit/, which the Dockerfiles COPY in. kit/ is
#    gitignored; the Node tarball is the .tar.gz variant because the base
#    image has no xz.
mkdir -p kit
curl -fsSL -o kit/mocactl.mjs "$MOCACTL_URL"
NODE_VERSION=$(curl -fsSL https://nodejs.org/dist/index.json \
    | jq -r 'map(select(.version | startswith("v22.")))[0].version')
curl -fsSL -o kit/node.tar.gz \
    "https://nodejs.org/dist/$NODE_VERSION/node-$NODE_VERSION-linux-x64.tar.gz"

# 4b. The agent image's third ingredient: Pi, installed on the laptop into
#     kit/pi. --os/--cpu pick the KVM hosts' platform, so a macOS or ARM
#     laptop fetches the right optional natives; Pi itself is pure JS under
#     a shrinkwrap, so nothing runs at build time. The model key is NOT an
#     ingredient — it never enters the image or any guest.
if [ "$MODE" = agent ]; then
    npm install --no-audit --no-fund --os=linux --cpu=x64 \
        --prefix kit/pi "$PI_PACKAGE"
fi

# 5. Build and push the image. The KVM hosts are x86_64, so the build is
#    pinned to linux/amd64 whatever the laptop is; --digestfile captures
#    the digest the spec must name (never a tag).
podman build --platform linux/amd64 -f "$DOCKERFILE" -t "$REPO:latest" .
DIGEST_FILE=$(mktemp)
trap 'rm -f "$DIGEST_FILE"' EXIT
podman push --digestfile "$DIGEST_FILE" "$REPO:latest"
IMAGE="$REPO@$(cat "$DIGEST_FILE")"
echo "setup.sh: image pushed — $IMAGE"

# 5b. The deployment's build host pulls this image anonymously, so the
#     package must be public — GHCR starts every package private. Verify
#     an anonymous pull works; if not, say exactly what to flip.
REPO_PATH="${REPO#ghcr.io/}"
ANON_TOKEN=$(curl -fs "https://ghcr.io/token?scope=repository:$REPO_PATH:pull" \
    | jq -r .token)
if ! curl -fs -o /dev/null \
    -H "Authorization: Bearer $ANON_TOKEN" \
    -H "Accept: application/vnd.oci.image.manifest.v1+json, application/vnd.docker.distribution.manifest.v2+json" \
    "https://ghcr.io/v2/$REPO_PATH/manifests/$(cat "$DIGEST_FILE")"; then
    echo "setup.sh: the package is not publicly readable — the template build" >&2
    echo "          host pulls it anonymously and will fail. On GitHub:" >&2
    echo "          Packages -> $TEMPLATE_ID -> Package settings -> Change" >&2
    echo "          visibility -> Public, then re-run this script." >&2
    exit 1
fi

# 6. The spec. The probe is the point: it proves the image carries what the
#    demo's inner level needs. jq builds it, so $IMAGE needs no quoting care.
SPEC=$(mktemp)
trap 'rm -f "$SPEC" "$DIGEST_FILE"' EXIT
if [ "$MODE" = agent ]; then
    PROBE_CMD='node --version && mocactl --version && pi --version'
    PROBE_EXPECT='["^v22\\.", "^CLI version: ", "^[0-9]+\\.[0-9]+"]'
    DESCRIPTION='recursive-agent demo: bash, git, Python 3, Node, mocactl, Pi — what its guests need'
else
    PROBE_CMD='node --version && mocactl --version'
    PROBE_EXPECT='["^v22\\.", "^CLI version: "]'
    DESCRIPTION='nested-sandboxes demo: bash, git, Python 3, Node, mocactl — what its guests need'
fi
jq -n --arg id "$TEMPLATE_ID" --arg image "$IMAGE" \
      --arg description "$DESCRIPTION" --arg cmd "$PROBE_CMD" \
      --argjson expect "$PROBE_EXPECT" '{
    schema: "moca-sbx-template-spec/1",
    id: $id,
    description: $description,
    image: $image,
    egress: true,
    guest_ram_mb: 256,
    vcpus: 1,
    tools: (if $id == "agent-demo" then ["bash", "git", "python3", "node", "mocactl", "pi"] else ["bash", "git", "python3", "node", "mocactl"] end),
    probe: {
        cmd: $cmd,
        expect: $expect,
        expect_rc: 0,
        timeout_s: 120
    },
    seed: ""
}' > "$SPEC"

# 7. Check, create, follow the build, start the worker. Private: only you
#    and admins see it (A's mocactl acts as you, so it can use it). An
#    active build holds memory from your allowance until teardown.sh.
mocactl sbx templates create --spec "$SPEC" --profile "$PROFILE" \
    --visibility private --dry-run
mocactl sbx templates create --spec "$SPEC" --profile "$PROFILE" \
    --visibility private
mocactl sbx templates follow "$TEMPLATE_ID"
mocactl sbx templates activate "$TEMPLATE_ID" --wait

echo
echo "TEMPLATE=$TEMPLATE_ID — A boots from it; teardown.sh${1:+ $1} retires it"
