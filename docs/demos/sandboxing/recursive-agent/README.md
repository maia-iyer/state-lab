# Recursive agent: a sandbox driving another sandbox, as the user

A coding agent (**Pi**) runs *inside* an SBX0 sandbox — call it **A** — and
does its work in a second sandbox **B** that it creates itself, through the
same `mocactl sbx` commands you would run on your laptop. The recursion:

```
your laptop
   │  mocactl sbx run <A>
   ▼
sandbox A ────────── the agent lives here (a microVM per command)
   │  mocactl sbx up / run / pull      ← full CLI, run by hand inside A
   │  pi -p "fix the failing test"     ← the agent thinks in A
   ▼
sandbox B ────────── every tool call runs here (a fresh microVM per command)
```

Your command ran in a sandbox; the agent it started runs in a second sandbox;
that agent's commands run in a third. `mocactl` works identically at every
level.

> Prefer to strip the agent out? [`no-agent.md`](no-agent.md) runs the same
> recursion with plain hand-run commands — and puts no secret of any kind
> in a guest.

**The credential story is the point.** Nothing here puts a long-lived
credential in a guest:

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
`docs/demos/sandboxing/recursive-agent`, *not* the repo root: the agent's
task (step 4b) is to create `note.txt` here (`run-tests.sh` cds to its
own directory), so this is where the work you pull back in step 5 lands.
The `$VARIABLES` set along the way (`$ROOT`, `$TEMPLATE`, `$API_HOST`,
`$A`) are reused by later blocks.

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
  block from this directory; the tree can be any repo (a failing test the
  agent can fix is a good demo task). mocactl pushes the whole work tree,
  not just this directory.
- An Anthropic API key (or whichever model provider your `pi` uses) in
  `$ANTHROPIC_API_KEY`.

On the sandbox service instance (verified in step 0, not assumed):

- Version **v0.12.0 or later**.
- **Egress credentials enabled** (`SBX_EGRESS_CREDENTIALS=1`).
- **Allow-all egress** (`MOCA_EGRESS_ALLOW="*"`), or at minimum the
  control-plane API host, the exec host, the model API host, the npm registry
  and nodejs.org allowlisted.
- An **egress-enabled template** — the default, on most deployments (this
  step verifies it).

## 0. Preflight — verify, don't assume

```bash
# The credentials feature is on. "does not offer egress credentials" = stop:
# the operator must enable it before this demo can work.
mocactl sbx credentials presets

# Templates you can create A from. Confirm the default template has
# egress (the Egress column) — this is what A and B boot from:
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

## 2. Assemble the agent kit (laptop, once)

Everything A's guest needs that its template lacks. Keep it in `kit/` **in
this directory** (the next step keeps `kit/` out of every push and pull).

```bash
mkdir -p kit/home/.config/mocactl kit/bin

# Node 22+ for the guest (x86_64; check `uname -m` inside a sandbox if unsure).
# Take the current v22 LTS linux-x64 tarball:
NODE_VER=$(curl -fsSL https://nodejs.org/dist/index.json \
  | jq -r 'map(select(.version|startswith("v22.")))[0].version')
curl -fsSL -o kit/node.tar.xz \
  "https://nodejs.org/dist/$NODE_VER/node-$NODE_VER-linux-x64.tar.xz"

# mocactl as a single self-contained file (same artifact install-mocactl.sh
# uses; needs only Node 22+). Or copy your own: cp "$(command -v mocactl)" kit/
curl -fsSL -o kit/mocactl.mjs \
  https://github.com/rossoctl/moca/releases/latest/download/mocactl.mjs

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

# The model key and the control-plane URL A's mocactl uses (must match the
# auth file's controlPlaneUrl — it does, both come from the same login):
cat > kit/env <<EOF
ANTHROPIC_API_KEY=$ANTHROPIC_API_KEY
MOCACTL_SBX_URL=https://$API_HOST
EOF
chmod 600 kit/env
```

> The model key is the one secret this demo does put in a guest — A needs it
> to call the model API, and egress-credential injection does not fit
> Anthropic's `x-api-key` header. It is a demo trade, not a pattern to copy:
> keep the key narrow and revoke it after.

## 3. Sandbox A — create, load the kit, verify

```bash
# Keep the kit out of push and pull (yours only, never committed). Use the
# git dir, not a relative .git/ — from this subdirectory .git/ does not
# exist:
echo 'kit/' >> "$(git rev-parse --git-dir)/info/exclude"

# A. mocactl pushes the whole work tree from $ROOT and binds there — read
# the id from there too (it also writes agent-config.json, harness configs
# for sandboxes; this demo configures Pi by hand, so ignore it):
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
# the node binary gets its exec bit back afterwards — then install Pi from
# the npm registry (egress is verified in the next check; if your
# instance's allowlist has no registry, copy your laptop's pi install in
# as a tarball instead):
mocactl sbx run --sandbox "$A" -- bash -c '
  set -e
  python3 - <<PY
import tarfile
tarfile.open("/workspace/kit/node.tar.xz").extractall("/workspace/kit")
PY
  mv /workspace/kit/node-v22* /workspace/kit/node
  chmod +x /workspace/kit/node/bin/node   # hardened tarfile may clear exec bits
  chmod +x /workspace/kit/bin/mocactl     # put writes files without the exec bit
  export PATH=/workspace/kit/node/bin:$PATH
  npm install --prefix /workspace/kit/pi @earendil-works/pi-coding-agent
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
  (exec 3<>/dev/tcp/127.0.0.1:3128) && echo "forwarder: listening"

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
Node's `fetch` does not — and mocactl and Pi are Node programs.
`NODE_USE_ENV_PROXY=1` turns proxy support on for `fetch` (Node ≥ 24,
backported to the v22 LTS line the kit downloads), so every block below
that runs a Node program inside a sandbox sets it. The same holds one
level down: B's guests have no DNS either.

## 4. The recursive session, by hand

Three commands on the laptop; the middle one is the demo. Run them within one
~15-minute credential window (re-store per step 1 between them if you pause).
Every command is a fresh VM in A; `/workspace` — the repo, the kit, Pi's
session state under `kit/home` — carries across.

**4a. Inside A: create B and push the repo.**

```bash
mocactl sbx run --sandbox "$A" -- bash -c '
  set -a; . /workspace/kit/env; set +a
  export HOME=/workspace/kit/home
  export PATH=/workspace/kit/bin:/workspace/kit/node/bin:/workspace/kit/pi/node_modules/.bin:$PATH
  cd /workspace

  # No DNS in the guest — Node fetch needs the forwarder (see step 3):
  export NODE_USE_ENV_PROXY=1

  # The sandbox-side repo (push commits a baseline inside it) did not get
  # the laptop info/exclude, and this push lists files by the exclusions
  # the sandbox ships with: without this line, kit/ — the model key, the
  # Node tarball — would be pushed into B (and refused: files over 12 MiB).
  echo "kit/" >> .git/info/exclude

  mocactl sbx up
  cat .sbx/sandbox.json
'
```

This is the same `up` you ran on your laptop in step 3 — run by mocactl
*inside a sandbox*, authenticated as you by the injected token. It creates B
(against your 3-sandbox quota: A + B + your laptop's `up` worktrees share
it), pushes A's `/workspace` tree into it, and writes `.pi/mcp.json` +
`.pi/settings.json` so Pi's only tools are the seven sandbox tools, aimed at
B. B's id is in the printed `sandbox.json` — handy for `mocactl sbx
list`, though you will not need it: the teardown has A remove B itself,
through its own binding.

**4b. Inside A: run the agent.** One command, one Exec; everything the agent
does happens in B.

```bash
mocactl sbx run --sandbox "$A" --timeout 800 -- bash -c '
  set -a; . /workspace/kit/env; set +a
  export HOME=/workspace/kit/home
  export PATH=/workspace/kit/bin:/workspace/kit/node/bin:/workspace/kit/pi/node_modules/.bin:$PATH
  cd /workspace
  export NODE_USE_ENV_PROXY=1   # Pi model-API calls are Node fetch too
  pi -p -a "Fix the failing test and run the suite"
'
```

`-p` is headless (no trust prompt); `-a` approves the project's `.pi`
config for this run. Pi's model-API calls are Node `fetch` too, so the
block's `NODE_USE_ENV_PROXY=1` carries them through the forwarder (the
model host must be on the allowlist — see "What you need"). The timeout
(≤ 840 s at the default 15-minute token
lifetime) caps the whole agent session; each of its tool calls in B is capped
the same way against B's token. Pick a task that fits.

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

`pull --apply` applies B's patch to A's `/workspace` tree. `egress` lists
every host B connected to, from the host's egress proxy — the audit trail of
the innermost sandbox.

## 5. Bring the work home

```bash
mocactl sbx pull -o /tmp/a-to-laptop.patch   # A's changes, saved not applied
# Skim it: the agent's work (note.txt), the harness configs the inner up
# (step 4a) wrote into A — and the sbx section in AGENTS.md plus a new
# CLAUDE.md, which that up also wrote into A. A plain `pull --apply`
refuses here, by design: mocactl never writes local agent configuration
on a pull — those files can start MCP servers and hooks on your laptop,
outside any sandbox — and a patch that touches them is applied not at
all, note.txt included. AGENTS.md and CLAUDE.md are excluded for a
second reason: step 3's up already wrote the identical text on this
laptop, and git apply is atomic — leave them in and their collision
("patch does not apply", "already exists in working directory") vetoes
the whole patch, note.txt included:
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
unset ANTHROPIC_API_KEY       # and revoke the key at the provider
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
cat "$DEMO/note.txt"                         # the agent's work, now on your laptop
git -C "$ROOT" status --short                # ?? note.txt — and nothing else
```

No pathspec on the `git status`: the point is that nothing else shows.
The entire two-sandbox recursion — kit, credentials, agent, bindings,
harness configs — leaves exactly one trace in git's view, `note.txt`.
The sbx section left with `rm`; the config files are gitignored; and a
new file never appears in `git diff`, which is why the comparison runs
against `git status`. What survived the round trip is the work, and
only the work.

## Troubleshooting

| Symptom | Meaning |
| ------- | ------- |
| `this sandbox service does not offer egress credentials` (step 0) | The feature is off on the deployment. Operator action; nothing later in the demo can work around it. |
| No `forwarder: listening` (step 3) | The template has no egress. Use an egress-enabled template for A. |
| `403 destination_denied` | Not allow-all: the host you reached for is not on `moca-egress`'s allowlist. Operator action. |
| `control plane: 401` (step 3) | The placeholder was **not** swapped: the credential is missing/stale (re-store, wait out the 60 s cache), the destination host does not match `$API_HOST`, or the feature is off. |
| `502 upstream_unverified` | The proxy cannot verify the control plane's certificate (private CA). Operator sets `MOCA_EGRESS_UPSTREAM_CA`. |
| `fetch failed (ENOTFOUND)` from mocactl or Pi inside a sandbox | The guest has no DNS, and Node's `fetch` ignores the forwarder's `https_proxy`. `NODE_USE_ENV_PROXY=1` (set in the step 3/4 blocks; Node ≥ 24 or the v22 LTS backport) turns it on. |
| `401`/`unauthorized` mid-session (step 4) | The stored API token expired (~15 min). Re-run step 1, wait out the cache, re-run the step. |
| A command in step 4 killed at ~14 min | The Exec timeout cap: token lifetime − 60 s. Split the work, or have the operator raise the token lifetime (5–60 min). |
| `create` refused, quota | A + B + your other `up` worktrees share the 3-per-person default. `mocactl sbx list` shows them. |
| `pip`/Python HTTPS inside a sandbox fails `400` | Fixed after the v0.12.0 release candidate (HTTP/1.0 CONNECT); curl/git/Node are unaffected. Not needed by this demo. |

## What this demo does not claim

- **Scoped delegation.** The injected token carries your full
  sandbox-service scope for its ~15-minute life; the audit log shows the
  calls as you, with no on-behalf-of principal. A narrowed, attributed grant
  ("may create sandboxes in template X") is the credential story still to be
  built — the shape is sketched in moca's ADR-0050 phase 2.
- **Templates from inside.** A sandbox's mocactl can only use templates
  that already exist; template *creation* is a laptop-side (or operator)
  affair — see `no-agent.md`'s appendix.
- **A resident agent.** Every process in A dies with its command; the agent
  runs within one Exec. `lease+processes` (which could host a long-lived
  inner service) is off pending its security review.

## Further reading (rossoctl/moca)

- `docs/sandbox/` — the sandbox service user guide; `docs/api/client-guide.md`
  — the token table this demo leans on.
- `docs/adrs/0042` (SBX0), `0039` (rotating refresh tokens), `0046` (egress
  credentials), `0048` (lease mode), `0050` (grant-bound egress, phase 2).
- `remote-worker/internal/egress/` — the proxy: `MOCA_EGRESS_ALLOW`,
  placeholder swap, CONNECT tunneling.

---

_Assisted-By: Claude Code_
