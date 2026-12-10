# Nested sandboxes, no agent: one sandbox driving another

This is the stripped-down version of [`README.md`](README.md): the same
recursion, minus the agent. Sandbox **A** — created and driven from your
laptop — uses `mocactl` to create and drive a second sandbox **B**. No Pi,
no model API key, nothing thinking on its own: every command is run by hand,
by you, through two levels of `mocactl`.

```
your laptop
   │  mocactl sbx run <A>
   ▼
sandbox A ────────── mocactl runs here, by hand (a microVM per command)
   │  mocactl sbx up / run / pull      ← the same CLI, inside a sandbox
   ▼
sandbox B ────────── your actual work runs here (a fresh microVM per command)
```

Your command ran in a sandbox; the commands it started run in a second
sandbox. `mocactl` works identically at every level — that is the whole
claim of this demo.

**The credential story is the point.** Nothing here puts a long-lived
credential in a guest — and, unlike the agent version, this demo puts *no
secret of any kind* in a guest:

- A's `mocactl` sends `Authorization: Bearer moca-placeholder` — a constant
  that authenticates nothing anywhere (it gets `401` sent straight to any
  host).
- The KVM host's egress proxy (`moca-egress`) intercepts TLS to the sandbox
  control plane and swaps the placeholder for a real, short-lived **API
  token** you stored from your laptop (`mocactl sbx credentials add`). The
  token is valid ~15 minutes, is bounded by your quota (3 sandboxes), and
  every call it makes is audited as you.
- Your refresh token — the long-lived family root — never leaves your
  laptop's `~/.config/mocactl`.

The honest trade, said out loud: for the token's lifetime the guest holds
your *full* sandbox-service scope, not a narrowed grant, and the audit log
shows no on-behalf-of principal. A scoped, attributed delegation credential
is future work; this demo documents the boundary, not the destination.

Everything below is run **by hand**: each block is one copy-paste command on
your laptop (or, where marked, inside a sandbox). No wrapper scripts. Run
the laptop blocks in **one shell, from this directory** —
`docs/demos/sandboxing/recursive-agent`, *not* the repo root: the work
block (step 4b) writes `note.txt` here, so this is where the work you
pull back in step 5 lands. The `$VARIABLES` set along the way (`$ROOT`,
`$TEMPLATE`, `$API_HOST`, `$A`) are reused by later blocks.

One path rule to know: `mocactl` resolves everything to the **git
work-tree root** — it pushes the whole tree from there, and writes its
`.sbx/` binding there — no matter which subdirectory you are in. So the
blocks below capture the root once (`$ROOT`, step 0) and use it wherever a
laptop-side path needs to line up with where mocactl actually put things.

## What you need

On the laptop:

- `mocactl`, logged in to the sandbox service
  (`mocactl sbx login --control-plane-url https://<api-host>`, done once).
- `jq`.
- A git work tree to work in — this demo assumes you run every laptop
  block from this directory; the tree can be any repo (anything with a
  build or test command is a good demo task). mocactl pushes the whole
  work tree, not just this directory.

That's it. No model API key — there is no agent.

**On templates:** a template is just the disk image and configuration a
sandbox boots from — you can think of it as "which kind of sandbox." You
don't create one here; this demo uses the deployment's **`default`**
template (what a plain `mocactl sbx up` with no `--template` would use
anyway), which on most deployments carries the one property this demo
needs: **egress-enabled**, meaning its guests have a loopback forwarder on
`127.0.0.1:3128`, which is how the credential injection reaches them.
Step 0 verifies yours actually has it; if it doesn't, pick another id from
`mocactl sbx templates list`, or see the
[appendix](#appendix-no-egress-template-available-making-your-own) for
building your own.

On the sandbox service instance (verified in step 0, not assumed):

- Version **v0.12.0 or later**.
- **Egress credentials enabled** (`SBX_EGRESS_CREDENTIALS=1`).
- **Allow-all egress** (`MOCA_EGRESS_ALLOW="*"`), or at minimum the
  control-plane API host (and whatever hosts B's work needs — with no agent,
  the model API and npm registry are no longer required).
- An **egress-enabled template** — the default, on most deployments (this
  step verifies it).

## 0. Preflight — verify, don't assume

```bash
# The credentials feature is on. "does not offer egress credentials" = stop:
# the operator must enable it before this demo can work.
mocactl sbx credentials presets

# Confirm the default template has egress (the Egress column) — this is
# what A and B boot from:
mocactl sbx templates list
TEMPLATE=default

# mocactl's pushes and bindings live at the git work-tree root; capture it
# once (works from any subdirectory of the tree):
ROOT=$(git rev-parse --show-toplevel)

# This demo's directory — where the pulled note.txt (steps 4b/5) lands:
DEMO=$ROOT/docs/demos/sandboxing/recursive-agent
```

The remaining preflight runs inside a sandbox, so it happens in step 3, right
after A exists. The control-plane host, used throughout, comes from your own
login:

```bash
API_HOST=$(jq -r .controlPlaneUrl ~/.config/mocactl/sbx-auth.json | sed 's#https://##; s#/$##')
echo "$API_HOST"
```

## 1. Store the control-plane credential (per session, ~15 min)

Mint a fresh API token by using the service, then store it as the egress
credential for the control-plane host. The proxy presents it only to that
host, only for your sandboxes.

```bash
# Force a refresh of your cached API token...
mocactl sbx list >/dev/null

# ...store it (any 15-minute window starts here):
jq -r .apiToken ~/.config/mocactl/sbx-auth.json \
  | mocactl sbx credentials add sbx-cp --host "$API_HOST" --kind bearer
```

Re-run both commands whenever a later step answers `401` — the stored token
dies with its own 15-minute life, and your laptop's refreshes do not extend
the stored copy. The proxy caches a credential for up to 60 s after a change,
so the very first request after a re-store may still carry the old one.

## 2. Assemble the kit (laptop, once)

Everything A's guest needs that its template lacks. Keep it in `kit/` **in
this directory** (the next step keeps `kit/` out of every push and pull).

```bash
mkdir -p kit/home/.config/mocactl kit/bin

# Node 22+ for the guest (x86_64; check `uname -m` inside a sandbox if unsure).
# mocactl itself is a single .mjs file that needs Node 22+ to run — this is
# the same artifact install-mocactl.sh installs:
curl -fsSL -o kit/mocactl.mjs \
  https://github.com/rossoctl/moca/releases/latest/download/mocactl.mjs

# Take the current v22 LTS linux-x64 tarball to run it:
NODE_VER=$(curl -fsSL https://nodejs.org/dist/index.json \
  | jq -r 'map(select(.version|startswith("v22.")))[0].version')
curl -fsSL -o kit/node.tar.xz \
  "https://nodejs.org/dist/$NODE_VER/node-$NODE_VER-linux-x64.tar.xz"

# A `mocactl` command for PATH (put writes files without the exec bit):
cat > kit/bin/mocactl <<'EOF'
#!/bin/sh
exec node /workspace/kit/mocactl.mjs "$@"
EOF
chmod +x kit/bin/mocactl

# A's login: your sbx auth state with the real token swapped for the
# placeholder and the refresh token removed — a refresh-less cached login is
# a state mocactl is built to serve (it sends the bearer as-is and never
# tries to refresh; a 401 surfaces as a clean "unauthorized").
jq '.apiToken = "moca-placeholder"
    | del(.refreshToken, .refreshExpiresAt)
    | .expiresAt = 2000000000' \
  ~/.config/mocactl/sbx-auth.json > kit/home/.config/mocactl/sbx-auth.json

# The control-plane URL A's mocactl uses (must match the auth file's
# controlPlaneUrl — it does, both come from the same login):
cat > kit/env <<EOF
MOCACTL_SBX_URL=https://$API_HOST
EOF
```

> Unlike the agent version of this demo, the kit contains **no secrets**:
> the auth file holds only the published placeholder, and `kit/env` holds
> only a URL. Everything the guest needs to act as you is injected by the
> egress proxy at call time.

## 3. Sandbox A — create, load the kit, verify

```bash
# Keep the kit out of push and pull (yours only, never committed). Use the
# git dir, not a relative .git/ — from this subdirectory .git/ does not
# exist:
echo 'kit/' >> "$(git rev-parse --git-dir)/info/exclude"

# A. mocactl pushes the whole work tree from $ROOT and binds there — read
# the id from there too (it also writes agent-config.json, harness configs
# for sandboxes; this demo has no agent, so ignore it):
mocactl sbx up --template "$TEMPLATE"
A=$(jq -r .id "$ROOT/.sbx/sandbox.json")
echo "A = $A"

# Load the kit (put sends any size, in 14 MiB parts, and writes under
# /workspace, so each destination mirrors its kit path). The directories
# must exist first — the kit is excluded from push, so nothing else made them:
# Make the kit's directories (run quotes each argument, so a compound
# command goes through sh -c — see the note below):
mocactl sbx run --sandbox "$A" -- sh -c 'mkdir -p /workspace/kit/bin /workspace/kit/home/.config/mocactl'
mocactl sbx put kit/node.tar.xz --sandbox "$A" --fromfile kit/node.tar.xz
mocactl sbx put kit/mocactl.mjs --sandbox "$A" --fromfile kit/mocactl.mjs
mocactl sbx put kit/bin/mocactl --sandbox "$A" --fromfile kit/bin/mocactl
mocactl sbx put kit/env --sandbox "$A" --fromfile kit/env
mocactl sbx put kit/home/.config/mocactl/sbx-auth.json --sandbox "$A" \
  --fromfile kit/home/.config/mocactl/sbx-auth.json

# Unpack Node — the template has no xz binary, so python3's stdlib (tarfile
# + lzma) does the unpacking instead. Expect a RuntimeWarning from tarfile
# (exploit hardening on RHEL-family Python): it clears some mode bits, so
# the node binary gets its exec bit back afterwards:
mocactl sbx run --sandbox "$A" -- bash -c '
  set -e
  python3 - <<PY
import tarfile
tarfile.open("/workspace/kit/node.tar.xz").extractall("/workspace/kit")
PY
  mv /workspace/kit/node-v22* /workspace/kit/node
  chmod +x /workspace/kit/node/bin/node   # hardened tarfile may clear exec bits
  chmod +x /workspace/kit/bin/mocactl     # put writes files without the exec bit
'
```

Each `run` (and `put`) is one command in a **fresh VM**; only `/workspace`
persists between them. That is why the kit lives under `/workspace/kit`.

Note the quoting rule the blocks above follow: `run -- CMD…` passes each
argument as its own word — it runs *exactly* what you type — so anything
with spaces, pipes, variables or globs must go through `sh -c '…'` (or
`bash -c '…'`, as the preflight and step 4 do). A single-quoted command
string like `-- 'mkdir -p a b'` is one argument, and the guest tries to
execute the whole string as one command name. For the same reason, the
comments inside those single-quoted blocks are written without
apostrophes: to the laptop shell an apostrophe ends the quote, silently
truncating the script — or hanging the prompt on an unmatched one.

Now the preflight that needed a guest, all inside A. Each line names what it
proves; expected results follow the block.

```bash
mocactl sbx run --sandbox "$A" -- bash -c '
  set -a; . /workspace/kit/env; set +a
  export NODE_USE_ENV_PROXY=1

  # 1. The egress forwarder exists (no "listening" = the template has no
  #    egress; pick another template or stop):
  (exec 3<>/dev/tcp/127.0.0.1/3128) && echo "forwarder: listening"

  # 2. Egress reaches the world (403 destination_denied = not allow-all):
  curl -s -o /dev/null -w "github: %{http_code}\n" https://api.github.com

  # 3. The injected credential works (200 = the proxy swapped the
  #    placeholder for your stored API token; 401 = it did not).
  #    (The trailing comment marks the placeholder as a deliberate
  #    non-secret for the secret scanner; it is the SBX0 published constant.)
  curl -s -o /dev/null -w "control plane: %{http_code}\n" \
    -H "Authorization: Bearer moca-placeholder" "$MOCACTL_SBX_URL/v1/discovery" # gitleaks:allow

  # 4. The mocactl in A reaches the control plane: it is a Node program,
  #    the guest has no DNS, and Node fetch ignores the forwarder
  #    https_proxy unless NODE_USE_ENV_PROXY (above) says otherwise —
  #    every mocactl call in step 4 dies ENOTFOUND without it.
  HOME=/workspace/kit/home PATH=/workspace/kit/bin:/workspace/kit/node/bin:$PATH \
    mocactl sbx list >/dev/null && echo "mocactl: control plane reachable"
'
```

Expected: `forwarder: listening`, `github: 200`, `control plane: 200`,
`mocactl: control plane reachable` (a harmless `EnvHttpProxyAgent is
experimental` warning may precede it).

That fourth check exists because the guest has **no DNS**: hostnames
resolve only through the egress forwarder, which the VM exposes as
`https_proxy`/`HTTPS_PROXY`. curl, git and npm honor those variables;
Node's `fetch` does not — and mocactl is a Node program (Pi, in
[README.md](README.md)'s agent version, is another). `NODE_USE_ENV_PROXY=1`
turns proxy support on for `fetch` (Node ≥ 24, backported to the v22 LTS
line the kit downloads), so every block below that runs a Node program
inside a sandbox sets it. The same holds one level down: B's guests have
no DNS either.

## 4. The nested session, by hand

Three commands on the laptop; the middle one is the demo. Run them within
one ~15-minute credential window (re-store per step 1 between them if you
pause). Every command is a fresh VM in A; `/workspace` carries across.

**4a. Inside A: create B and push the repo.**

```bash
mocactl sbx run --sandbox "$A" -- bash -c '
  set -a; . /workspace/kit/env; set +a
  export HOME=/workspace/kit/home
  export PATH=/workspace/kit/bin:/workspace/kit/node/bin:$PATH
  cd /workspace

  # No DNS in the guest — Node fetch needs the forwarder (see step 3):
  export NODE_USE_ENV_PROXY=1

  # The sandbox-side repo (push commits a baseline inside it) did not get
  # the laptop info/exclude, and this push lists files by the exclusions
  # the sandbox ships with: without this line, kit/ — the Node tarball —
  # would be pushed into B (and refused: files over 12 MiB).
  echo "kit/" >> .git/info/exclude

  mocactl sbx up
'
```

This is the same `up` you ran on your laptop in step 3 — run by mocactl
*inside a sandbox*, authenticated as you by the injected token. It creates B
(against your 3-sandbox quota: A + B + your laptop's `up` worktrees share
it), pushes A's `/workspace` tree into it, and writes a `.sbx/sandbox.json`
binding in A — so from here on, mocactl commands run in A's `/workspace`
target B automatically, no id needed. Like your laptop's `up` in step 3, it
also writes harness configs — `.pi/`, `.bob/`, `.mcp.json`, `opencode.json`
— into A's `/workspace`; they are inert here (no agent runs in A), but they
ride along in step 5's patch, which is why step 5 pulls the way it does.

**4b. Inside A: run your work in B.** One command, two levels of `mocactl`.
Whatever runs in the inner block runs in B — a fresh VM per command, with
only B's `/workspace` (the pushed repo) persisting between them.

```bash
mocactl sbx run --sandbox "$A" -- bash -c '
  set -a; . /workspace/kit/env; set +a
  export HOME=/workspace/kit/home
  export PATH=/workspace/kit/bin:/workspace/kit/node/bin:$PATH
  cd /workspace

  export NODE_USE_ENV_PROXY=1   # the inner mocactl is Node fetch (step 3)
  mocactl sbx run -- bash -c "
    cd /workspace/docs/demos/sandboxing/recursive-agent
    # Your work, in B. This demo ships a tiny suite (run-tests.sh) in
    # this directory of the repo B was pushed; swap the block for your
    # own task when your tree is a different repo:
    echo done-in-B > note.txt
    ./run-tests.sh 2>&1 | tail -20
  "
'
```

Swap the inner block for whatever your repo's task is. Keep an eye on the
clock: the whole thing must fit inside the token's ~15-minute window.

**4c. Inside A: bring B's work back, and look at what B reached.**

```bash
mocactl sbx run --sandbox "$A" -- bash -c '
  set -a; . /workspace/kit/env; set +a
  export HOME=/workspace/kit/home
  export PATH=/workspace/kit/bin:/workspace/kit/node/bin:$PATH
  cd /workspace
  export NODE_USE_ENV_PROXY=1   # mocactl is Node fetch (see step 3)
  mocactl sbx pull --apply
  mocactl sbx egress
'
```

`pull --apply` applies B's patch to A's `/workspace` tree — here `applied
the sandbox's changes to 1 file`: `note.txt`, B's only change. `egress`
lists every host B connected to, from the host's egress proxy — the audit
trail of the innermost sandbox. For this demo's network-free work block the
expected answer is `0 events; complete; open (not sealed yet)` followed by
the digest of the *empty* event log (`sha256:e3b0c442…`): B's guests reached
no host at all, and the log stays open — unsealed — until B is destroyed.
(The two commands run as separate processes, so their output may interleave.)

## 5. Bring the work home

A plain `pull --apply` refuses here, by design. The patch coming back from
A carries more than B's work: the inner `up` (step 4a) also wrote harness
configs — `.pi/mcp.json`, `.bob/…`, `opencode.json` — into A's `/workspace`,
after your laptop pushed its baseline in step 3. mocactl never writes local
agent configuration on a pull — those files can start MCP servers and hooks
on your laptop, outside any sandbox — and a patch that touches them is
applied not at all, `note.txt` included. So save the patch, review it, and
apply everything except those paths:

```bash
mocactl sbx pull -o /tmp/a-to-laptop.patch   # A's changes, saved not applied
# Skim it: B's work (note.txt), the harness configs written in 4a — and the
# sbx section in AGENTS.md plus a new CLAUDE.md, which 4a's up also wrote
# into A. The refusal names the exact paths; for this repo they are the six
# below. AGENTS.md and CLAUDE.md are excluded for a second reason: step
# 3's up already wrote the identical text on this laptop, and git apply is
# atomic — leave them in and their collision ("patch does not apply",
# "already exists in working directory") vetoes the whole patch, note.txt
# included:
git -C "$ROOT" apply \
  --exclude=.bob/mcp.json --exclude=.bob/settings.json \
  --exclude=.mcp.json --exclude=.pi/mcp.json --exclude=.pi/settings.json \
  --exclude=opencode.json \
  --exclude=AGENTS.md --exclude=CLAUDE.md /tmp/a-to-laptop.patch
```

Two chained patches: B → A → laptop. `.sbx/` (A's binding to B, your
binding to A) is never pushed or pulled, so nothing repoints.

The work is home; the sandbox has nothing left to give. Don't compare
yet — tear it down first (next section), so that what you're looking at
is the work, not the session.

## Teardown

```bash
# Inside A first: A created B, A drove B, A pulled B's work back — so A
# tears B down. 4c's pull left nothing unpulled, and the bare rm resolves
# A's own binding (.sbx/ at /workspace), so no id is needed:
mocactl sbx run --sandbox "$A" -- bash -c '
  set -a; . /workspace/kit/env; set +a
  export HOME=/workspace/kit/home
  export PATH=/workspace/kit/bin:/workspace/kit/node/bin:$PATH
  cd /workspace
  export NODE_USE_ENV_PROXY=1   # mocactl is Node fetch (see step 3)
  mocactl sbx rm
'

# Then on the laptop: destroy A — the same bare rm, one level up — and
# delete the credential:
mocactl sbx rm                # run from this directory: A (checks for unpulled changes first)
mocactl sbx credentials delete sbx-cp
```

Both removals are the same bare command, one level apart: A's `rm`
destroyed B, yours destroyed A — the recursion is symmetric all the way
to the end, destruction included. Each `rm` also strips the
`<!-- sbx:begin --> … <!-- sbx:end -->` section its level's `up` wrote
into that level's `AGENTS.md`: live binding state, removed with the
binding, not content. The config files (`.pi/`, `.bob/`, `.mcp.json`,
`opencode.json`, `CLAUDE.md`) stay on disk — gitignored by this repo's
root `.gitignore`. Watch the clock: the inner `rm` needs A's token
alive, so teardown belongs in the same ~15-minute window as step 4.

## 6. What's left, after teardown

```bash
cat "$DEMO/note.txt"                         # B's work, now on your laptop
git -C "$ROOT" status --short                # ?? note.txt — and nothing else
```

No pathspec on the `git status`: the point is that nothing else shows.
The entire two-sandbox recursion — kit, credentials, bindings, harness
configs — leaves exactly one trace in git's view, `note.txt`. The sbx
section left with `rm`; the config files are gitignored; and a new file
never appears in `git diff`, which is why the comparison runs against
`git status`. What survived the round trip is the work, and only the
work.

## Troubleshooting

| Symptom | Meaning |
| ------- | ------- |
| `this sandbox service does not offer egress credentials` (step 0) | The feature is off on the deployment. Operator action; nothing later in the demo can work around it. |
| No `forwarder: listening` (step 3) | The template has no egress. Use an egress-enabled template for A (see the [appendix](#appendix-no-egress-template-available-making-your-own)). |
| `403 destination_denied` | Not allow-all: the host you reached for is not on `moca-egress`'s allowlist. Operator action. |
| `control plane: 401` (step 3) | The placeholder was **not** swapped: the credential is missing/stale (re-store, wait out the 60 s cache), the destination host does not match `$API_HOST`, or the feature is off. |
| `502 upstream_unverified` | The proxy cannot verify the control plane's certificate (private CA). Operator sets `MOCA_EGRESS_UPSTREAM_CA`. |
| `fetch failed (ENOTFOUND)` from mocactl inside a sandbox | The guest has no DNS, and Node's `fetch` ignores the forwarder's `https_proxy`. `NODE_USE_ENV_PROXY=1` (set in the step 3/4 blocks; Node ≥ 24 or the v22 LTS backport) turns it on. |
| `401`/`unauthorized` mid-session (step 4) | The stored API token expired (~15 min). Re-run step 1, wait out the cache, re-run the step. |
| Step 5's `pull --apply` refuses: "local agent configuration … a pull never writes them; nothing was changed" | Expected, not a failure: the inner `up` (4a) wrote harness configs into A, and a patch touching them is applied not at all. Step 5's save-and-`git apply --exclude` flow exists for exactly this. |
| Step 5's `git apply`: `patch does not apply` for `AGENTS.md`, `already exists in working directory` for `CLAUDE.md` | Expected if the excludes were left off: step 3's `up` already wrote the identical sbx section and `CLAUDE.md` on the laptop. `git apply` is atomic, so nothing was applied — `note.txt` included. Re-run with `--exclude=AGENTS.md --exclude=CLAUDE.md` added, as in step 5's block. |
| A command in step 4 killed at ~14 min | The Exec timeout cap: token lifetime − 60 s. Split the work, or have the operator raise the token lifetime (5–60 min). |
| `create` refused, quota | A + B + your other `up` worktrees share the 3-per-person default. `mocactl sbx list` shows them. |

## What this demo does not claim

- **Scoped delegation.** The injected token carries your full
  sandbox-service scope for its ~15-minute life; the audit log shows the
  calls as you, with no on-behalf-of principal. A narrowed, attributed grant
  ("may create sandboxes in template X") is the credential story still to be
  built — the shape is sketched in moca's ADR-0050 phase 2.
- **Templates from inside.** A sandbox's mocactl can only use templates
  that already exist; template *creation* is a laptop-side (or operator)
  affair — see the appendix.

## Appendix: no egress template available? Making your own

Only if step 0 found no egress-enabled template on your deployment. The
full walkthrough is moca's
[Make a template from a container image](https://www.rossoctl.dev/moca/next/sandbox/how-to/template-from-image);
this is the shape of it, with the choices this demo needs.

A create is `mocactl sbx templates create --spec <file> --profile base`,
then `mocactl sbx templates follow <id>` until the build registers. Before
you start, check the preconditions:

- **Template store on the deployment** — `mocactl sbx policy` must not
  answer `400 invalid_request`. Without it you can only use the templates
  your operator provides.
- **An allowed registry** — the `Images` section of `mocactl sbx policy`
  lists them; your image must be pinned by digest
  (`repository@sha256:<64 hex>`, never a tag) from one of them.
- **Quota** — a free `templates` slot and a `buildsQueued` slot
  (`mocactl sbx quota`).
- **Worker install** — unless your deployment has template auto-install,
  an operator must install the built template's worker before any sandbox
  can boot from it.

Pick the base image with this demo's needs in mind: the guest must have
**bash and git** (push/pull of the repo) and enough shell to run the
preflight. The tutorial's worked example (`python:3.12-slim`) does *not*
qualify — no git, no curl. The right base is moca's own sandbox image, the
one the `default` template itself uses:

```json
{
  "schema": "moca-sbx-template-spec/1",
  "id": "no-agent-demo",
  "description": "bash, git, Python 3, ripgrep — what this demo's guests need",
  "image": "ghcr.io/rossoctl/moca-remote-worker@sha256:70f59799004e19c21ebfe55574bfc9face40238dff38e267ef27d75ffcd8b6c6",
  "egress": true,
  "guest_ram_mb": 256,
  "vcpus": 1,
  "tools": ["bash", "git", "python3", "rg"],
  "probe": {
    "cmd": "git --version && python3 -c 'print(6*7)'",
    "expect": ["^git version ", "^42$"],
    "expect_rc": 0,
    "timeout_s": 120
  },
  "seed": ""
}
```

(Spec shape from moca's own `default`, in
`deploy/sbx/template-onboarding/examples/default.json`.) Once registered,
use `TEMPLATE=no-agent-demo` in step 0 instead of `default`.

## Further reading (rossoctl/moca)

- `docs/sandbox/` — the sandbox service user guide; `docs/api/client-guide.md`
  — the token table this demo leans on.
- `docs/adrs/0042` (SBX0), `0039` (rotating refresh tokens), `0046` (egress
  credentials), `0048` (lease mode), `0050` (grant-bound egress, phase 2).
- `remote-worker/internal/egress/` — the proxy: `MOCA_EGRESS_ALLOW`,
  placeholder swap, CONNECT tunneling.

---

_Assisted-By: Pi_
