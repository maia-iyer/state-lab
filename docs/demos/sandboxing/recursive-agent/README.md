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
   │  pi -p --model <model> "fix the test"  ← the agent thinks in A
   ▼
sandbox B ────────── every tool call runs here (a fresh microVM per command)
```

Your command ran in a sandbox; the agent it started runs in a second sandbox;
that agent's commands run in a third. `mocactl` works identically at every
level.

> Prefer to strip the agent out? [`no-agent.md`](no-agent.md) runs the same
> recursion with plain hand-run commands.

**The credential story is the point.** Nothing here puts a secret of any
kind in a guest:

- A's `mocactl` sends `Authorization: Bearer moca-placeholder` — a constant
  that authenticates nothing anywhere (it gets `401` sent straight to any
  host).
- A's Pi sends that same published placeholder to your model endpoint, in
  whatever header the endpoint reads (`x-api-key` for Anthropic-style,
  `Authorization` for Bearer-style) — again a non-secret.
- The KVM host's egress proxy (`moca-egress`) intercepts TLS to both hosts
  and swaps the placeholder for the real thing: a short-lived **API token**
  for the sandbox control plane (stored from your laptop, valid ~15 minutes,
  bounded by your quota, every call audited as you) and your **model key**
  for the model endpoint (stored from your laptop, presented only to that
  host, only for your sandboxes).
- Your refresh token — the long-lived family root — never leaves your
  laptop's `~/.config/mocactl`.

The honest trades, said out loud: for the token's ~15-minute life the guest
holds your *full* sandbox-service scope, not a narrowed grant, and the audit
log shows no on-behalf-of principal. And the model key is a real, long-lived
secret that now lives in one place besides your laptop — the host's
credential store — until you delete it (the teardown does); keep it narrow,
and revoke it at the provider when the demo is done. Scoped, attributed
delegation is future work; this demo documents the boundary, not the
destination.

Everything between the bracket scripts is run **by hand**: each block is one
copy-paste command on your laptop (or, where marked, inside a sandbox). The
bracket itself is two scripts — `setup.sh agent` makes this demo's template
(step 1), `teardown.sh agent` retires it — and nothing between them wraps
anything. Run the laptop blocks in **one shell, from this directory** —
`docs/demos/sandboxing/recursive-agent`, *not* the repo root: the agent's
task (step 4b) is to create `note.txt` here (`run-tests.sh` cds to its own
directory), so this is where the work you pull back in step 5 lands. The
`$VARIABLES` set along the way (`$ROOT`, `$TEMPLATE`, `$API_HOST`, `$A`, and
the model set `$MODEL_ENDPOINT`/`$MODEL`/`$MODEL_API`/`$MODEL_KIND`) are
reused by later blocks.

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
- `podman`, logged in to ghcr.io (`podman login ghcr.io` with a GitHub
  PAT that has `write:packages`) — step 1 builds the demo's image and
  pushes it there, under `GHCR_OWNER` (your GitHub username, exported in
  your shell).
- `npm` (Node 22+) — step 1 installs Pi into the demo's image.
- A git work tree to work in — this demo assumes you run every laptop
  block from this directory; the tree can be any repo (a failing test the
  agent can fix is a good demo task). mocactl pushes the whole work tree,
  not just this directory.
- A model to run the agent on: an **endpoint**, a **model id**, and an
  **API key** for it. The endpoint is yours to choose — the public
  Anthropic API, an internal LiteLLM instance, any OpenAI-compatible or
  Anthropic-style gateway — and so are the model id and the key (step 2
  sets them as shell variables and stores the key as an egress
  credential; the key itself rides in from stdin, never argv or a file in
  the repo).

**On templates:** a template is just the disk image and configuration a
sandbox boots from — you can think of it as "which kind of sandbox." This
demo does not lean on the deployment's `default`: step 1 makes the demo's
own (`agent-demo`), built on the image moca's own `default` builds from —
the remote-worker image (bash, git, Python 3) plus the three things it
lacks and this demo's inner level needs, Node, mocactl and Pi — with the
one property the credential story needs: **egress-enabled**, meaning its
guests have a loopback forwarder on `127.0.0.1:3128`, which is how the
credential injection reaches them. A boots from it (B needs none of the
three, so it boots from the deployment's `default`), and nothing is
installed into either by hand: what the image carries is in every VM, on
`PATH`, and never rides in a push or a pull. What the image deliberately
does *not* carry: the model key (never in an image, never in a guest) and
the model/endpoint choice (state, written into A after it exists — step 3).

On the sandbox service instance (verified in step 0, not assumed):

- Version **v0.12.0 or later**.
- **Egress credentials enabled** (`SBX_EGRESS_CREDENTIALS=1`).
- **Allow-all egress** (`MOCA_EGRESS_ALLOW="*"`), or at minimum the
  control-plane API host, the exec host and your model endpoint's host
  allowlisted (the preflight in step 3 checks github.com too).
- **Your model endpoint reachable from the KVM hosts** — free if you use
  a public API; operator action for an internal LiteLLM (or any internal)
  instance: its address range in `MOCA_EGRESS_PERMIT_CIDRS`, and its
  certificate's CA in `MOCA_EGRESS_UPSTREAM_CA` if signed privately.
  Moca's egress-credentials how-to (further reading) covers both.
- **A template store** — `mocactl sbx policy` must answer, not `400`
  (step 1 checks). Without it you can only use the templates your operator
  provides, and this demo builds its own.
- **A memory allowance for you** — an admin gives it; step 1's build is
  charged to it while it stands active (`mocactl sbx quota` shows the
  line).

## 0. Preflight — verify, don't assume

```bash
# The credentials feature is on. "does not offer egress credentials" = stop:
# the operator must enable it before this demo can work.
mocactl sbx credentials presets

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

## 1. Make this demo's template (laptop, once)

One script brackets the template's whole lifecycle: it builds the demo's
image, pushes it to ghcr.io under your name, writes the spec naming its
digest, checks it against the policy, queues the build, follows it to
registration, and starts its worker.

```bash
GHCR_OWNER=<your GitHub username> ./setup.sh agent
TEMPLATE=agent-demo
```

What goes in the image: moca's remote-worker base (bash, git, Python 3 —
what the deployment's own `default` builds from) plus the three things it
lacks and this demo's inner level needs — Node 22, mocactl, and Pi, the
coding agent step 4b runs. Node and mocactl are downloaded on the laptop
into `kit/` (gitignored; where your network trust lives); Pi is installed
there too (`npm install --os=linux --cpu=x64`, so a macOS or ARM laptop
bakes the right platform natives for the x86_64 KVM hosts — Pi itself is
pure JS). The `Dockerfile.agent` COPYs all three in; the spec's probe
(`node --version && mocactl --version && pi --version`) refuses to register
the build unless the image really carries them. The spec is otherwise the
shape of moca's own `default`: 256 MiB / 1 vCPU, egress on.

Why ghcr.io is necessary: the deployment's build host must pull the image
from a registry its policy allowlists, so `setup.sh` pushes it under your
`GHCR_OWNER` and names it by digest. GHCR starts every package private and
the build host pulls anonymously — flip the package to public once, after
the first push; the script verifies the anonymous pull and tells you
exactly this if it fails.

Re-runs are cheap: with the template already registered the script only
re-activates it (`FORCE=1` rebuilds). The honest cost: an active build
holds memory from your allowance for as long as the template stands —
which is why the teardown at the end retires it (`teardown.sh agent`), not
just the sandboxes.

## 2. Store the credentials (the model key once; the control-plane token per session, ~15 min)

Two swapped credentials, both stored from your laptop, both presented by
the egress proxy only to their one host, only for your sandboxes. First,
the model you will run the agent on. Of the five settings below, three
are **yours to choose** and two are **matched to the endpoint** — they
follow from how the endpoint talks, so pick the pair its row names and
change nothing else about them:

```bash
# Yours to choose — the three things only you know:
#
#   MODEL_ENDPOINT  where the agent model calls go: an internal LiteLLM
#                   instance, the public Anthropic API, any OpenAI-
#                   compatible or Anthropic-style gateway. Keep any path
#                   prefix in it: pi uses the value verbatim as its base
#                   URL, and OpenAI-compatible endpoints typically live
#                   under /v1 (the Anthropic API does not)
#   MODEL           the model id the endpoint serves (for LiteLLM, a name
#                   from its model list)
#   MODEL_KEY       the endpoint API key, exported from wherever you keep
#                   it — it reaches mocactl via stdin below, never argv
#
# Matched to the endpoint — not free choices:
#
#   endpoint                           MODEL_API            MODEL_KIND
#   internal LiteLLM / OpenAI-compat    openai-completions    bearer
#   Anthropic API (api.anthropic.com)   anthropic-messages    api-key
#
# MODEL_API is the API family pi speaks to the endpoint (pi's own
# names); MODEL_KIND is the header the egress proxy presents the key in.
# Both track the endpoint auth: LiteLLM and OpenAI-compatible gateways
# read Authorization: Bearer, the Anthropic API reads x-api-key.
MODEL_ENDPOINT=https://litellm.corp.example/v1
MODEL=claude-sonnet-4-5
export MODEL_KEY
MODEL_API=openai-completions
MODEL_KIND=bearer

# The endpoint's host, for the credential's destination (host[:port] is
# fine; a path prefix rides along harmlessly — the sed below strips it):
MODEL_HOST=$(printf '%s' "$MODEL_ENDPOINT" | sed 's#^[a-z]*://##; s#/.*##')
echo "$MODEL_HOST"
```

Then the two stores. The model key rides in from stdin — never argv,
never a file in the repo — and stays stored until you delete it (the
teardown does):

```bash
# The model key (bearer presents it as Authorization: Bearer; api-key as
# x-api-key — pi sends the placeholder either way, and the proxy
# overwrites it in flight):
printf %s "$MODEL_KEY" \
  | mocactl sbx credentials add sbx-model --host "$MODEL_HOST" --kind "$MODEL_KIND"

# The control-plane token. Mint a fresh one by using the service, then
# store it (any 15-minute window starts here):
mocactl sbx list >/dev/null
jq -r .apiToken ~/.config/mocactl/sbx-auth.json \
  | mocactl sbx credentials add sbx-cp --host "$API_HOST" --kind bearer
```

Re-run the second pair whenever a later step answers `401` — the stored
token dies with its own 15-minute life, and your laptop's refreshes do not
extend the stored copy. The model key has no such clock: it is your key,
and the proxy holds it until you delete the credential. The proxy caches a
credential for up to 60 s after a change, so the very first request after
a store may still carry the old one (or none).

## 3. Sandbox A — create, write its state, verify

```bash
# A. mocactl pushes the whole work tree from $ROOT and binds there — read
# the id from there too (it also writes agent-config.json, harness configs
# for sandboxes; this demo configures Pi by hand, so ignore it):
mocactl sbx up --template "$TEMPLATE"
A=$(jq -r .id "$ROOT/.sbx/sandbox.json")
echo "A = $A"

# A's state, in one command: the two files mocactl inside A needs, plus
# Pi's model config — everything else A's guests need (Node, mocactl, Pi)
# came baked into the image step 1 built. No secret among them: the key Pi
# presents is the published placeholder. The values ride in as env on the
# command line (run quotes each argument, so a compound command goes
# through bash -c):
mocactl sbx run --sandbox "$A" -- \
  env MOCACTL_SBX_URL="https://$API_HOST" \
      MODEL_ENDPOINT="$MODEL_ENDPOINT" MODEL="$MODEL" MODEL_API="$MODEL_API" \
  bash -c '
  mkdir -p /workspace/state/home/.config/mocactl /workspace/state/home/.pi/agent
  printf "%s\n" "MOCACTL_SBX_URL=$MOCACTL_SBX_URL" \
                "MODEL_ENDPOINT=$MODEL_ENDPOINT" "MODEL=$MODEL" > /workspace/state/env
  # A refresh-less cached login: the token is the published placeholder
  # (a deliberate non-secret — the SBX0 constant the secret scanner knows),
  # the expiry is far future, and no refresh token exists. mocactl is built
  # to serve this state: it sends the bearer as-is and never tries to
  # refresh; a 401 surfaces as a clean "unauthorized":
  printf "{\"apiToken\":\"moca-placeholder\",\"controlPlaneUrl\":\"%s\",\"expiresAt\":2000000000}\n" \
    "$MOCACTL_SBX_URL" > /workspace/state/home/.config/mocactl/sbx-auth.json # gitleaks:allow
  # Pi model config — one custom provider naming your endpoint and model,
  # in the minimal shape (the paragraph below covers fuller catalogs).
  # Pi reads it from ~/.pi/agent/models.json under HOME=/workspace/state/home.
  # The apiKey is the same published placeholder: the egress proxy swaps it
  # for the real key in flight, so no real key is ever written in A:
  printf "{\"providers\":{\"demo\":{\"baseUrl\":\"%s\",\"api\":\"%s\",\"apiKey\":\"moca-placeholder\",\"models\":[{\"id\":\"%s\"}]}}}\n" \
    "$MODEL_ENDPOINT" "$MODEL_API" "$MODEL" > /workspace/state/home/.pi/agent/models.json # gitleaks:allow
'
```

Each `run` is one command in a **fresh VM**; only `/workspace` persists
between them. That is why the three state files live under
`/workspace/state`, and everything else A needs came baked into the image:
image content is there in every VM, on `PATH`, and never rides in a push
or a pull, while `/workspace` state must be written after the sandbox
exists and kept out of every push by hand (step 4a does that for these
files). Pi's session state lands under the same `/workspace/state/home`
(it writes `~/.pi/…`), so it too carries across A's fresh VMs.

None of the three files carries a secret: the two tokens are the published
placeholder, and everything the guest needs to act as you — control plane
*and* model endpoint — is injected by the egress proxy at call time. One
quoting rule for the blocks below: `run -- CMD…` passes each argument as
its own word, so compound commands go through `bash -c '…'` — and the
comments inside those single-quoted blocks avoid apostrophes, which would
end the quote.

The minimal model entry above is all pi needs to run one model, but pi
fills in conservative defaults for the metadata it lacks (a 128 000-token
context window, a 16 384-token output limit, no reasoning), and one entry
cannot name a second model. If your endpoint serves a catalog — several
models, real context windows, thinking-level maps — write the fuller
shape into the same file by hand (pi's model-config documentation lists
the fields). The credential rule is unchanged: every value real except
`apiKey`, which stays the published placeholder.

Now the preflight that needed a guest, all inside A. Each line names what it
proves; expected results follow the block.

```bash
mocactl sbx run --sandbox "$A" -- bash -c '
  set -a; . /workspace/state/env; set +a
  export NODE_USE_ENV_PROXY=1

  # 1. The egress forwarder exists (no "listening" = the template has no
  #    egress; pick another template or stop):
  (exec 3<>/dev/tcp/127.0.0.1/3128) && echo "forwarder: listening"

  # 2. Egress reaches the world (403 destination_denied = not allow-all):
  curl -s -o /dev/null -w "github: %{http_code}\n" https://api.github.com

  # 3. The injected control-plane credential works (200 = the proxy
  #    swapped the placeholder for your stored API token; 401 = it did
  #    not).
  #    (The trailing comment marks the placeholder as a deliberate
  #    non-secret for the secret scanner; it is the SBX0 published constant.)
  curl -s -o /dev/null -w "control plane: %{http_code}\n" \
    -H "Authorization: Bearer moca-placeholder" "$MOCACTL_SBX_URL/v1/discovery" # gitleaks:allow

  # 4. The mocactl in A reaches the control plane: it is a Node program,
  #    the guest has no DNS, and Node fetch ignores the forwarder
  #    https_proxy unless NODE_USE_ENV_PROXY (above) says otherwise —
  #    every mocactl call in step 4 dies ENOTFOUND without it.
  HOME=/workspace/state/home \
    mocactl sbx list >/dev/null && echo "mocactl: control plane reachable"

  # 5. The injected model credential works — and this check is the whole
  #    credential story in one line: A sends no key at all (no header, no
  #    env), yet the call authenticates, because the proxy presents yours
  #    to $MODEL_ENDPOINT. Any answer but 401 means it worked. LiteLLM,
  #    OpenAI-compatible endpoints and the Anthropic API all serve
  #    /v1/models; if your MODEL_ENDPOINT carries its own path (the /v1 an
  #    OpenAI-compatible base usually includes), the URL doubles up — any
  #    answer but 401 still proves the swap, so a 404 is fine, or trim the
  #    path to suit:
  curl -s -o /dev/null -w "model endpoint: %{http_code}\n" "$MODEL_ENDPOINT/v1/models"
'
```

Expected: `forwarder: listening`, `github: 200`, `control plane: 200`,
`mocactl: control plane reachable`, `model endpoint: 200` (a harmless
`EnvHttpProxyAgent is experimental` warning may precede the middle lines).

That fourth check exists because the guest has **no DNS**: hostnames
resolve only through the egress forwarder, which the VM exposes as
`https_proxy`. curl, git and npm honor it; Node's `fetch` does not — and
mocactl and Pi are Node programs. `NODE_USE_ENV_PROXY=1` turns proxy
support on for `fetch` (Node ≥ 24, backported to the v22 LTS line the
image carries), so every block below that runs a Node program inside a
sandbox sets it. The same holds one level down: B's guests have no DNS
either.

## 4. The recursive session, by hand

Three commands on the laptop; the middle one is the demo. Run them within one
~15-minute credential window (re-store per step 2 between them if you pause).
Every command is a fresh VM in A; `/workspace` — the repo, the state —
carries across.

**4a. Inside A: create B and push the repo.**

```bash
mocactl sbx run --sandbox "$A" -- bash -c '
  set -a; . /workspace/state/env; set +a
  export HOME=/workspace/state/home
  cd /workspace

  # No DNS in the guest — Node fetch needs the forwarder (see step 3):
  export NODE_USE_ENV_PROXY=1

  # The sandbox-side repo (push commits a baseline inside it) has no
  # exclude for state/, and this push lists files by the exclusions the
  # sandbox ships with: without this line, state/ — the three state files,
  # two of them placeholders and none of them secrets — would be pushed
  # into B, where they are useless (B runs no mocactl) and would ride
  # back in every patch:
  echo "state/" >> .git/info/exclude

  # B runs no mocactl, no Node and no Pi, so the deployment default is
  # enough for it — the work the agent gives it below is network-free; a
  # task that needs more needs a template that has it:
  mocactl sbx up
'
```

This is the same `up` you ran on your laptop in step 3 — run by mocactl
*inside a sandbox*, authenticated as you by the injected token. It creates
B (against your 3-sandbox quota: A + B + your laptop's `up` worktrees share
it), pushes A's `/workspace` tree into it, and writes `.sbx/sandbox.json`
in A — so from here on, mocactl commands run in A's `/workspace` target B
automatically, no id needed. It also writes harness configs —
`.pi/mcp.json` + `.pi/settings.json` — into A's `/workspace`, and in this
demo they are the opposite of inert: they are what pins Pi's tools to B
(the next step runs Pi with them approved). They also ride along in step
5's patch, which is why step 5 pulls the way it does.

**4b. Inside A: run the agent.** One command, one Exec; everything the agent
does happens in B.

```bash
mocactl sbx run --sandbox "$A" --timeout 800 -- bash -c '
  set -a; . /workspace/state/env; set +a
  export HOME=/workspace/state/home
  cd /workspace

  # No DNS in the guest — Pi model calls and the inner mocactl are Node
  # fetch (see step 3):
  export NODE_USE_ENV_PROXY=1
  pi -p -a --model "demo/$MODEL" "Fix the failing test and run the suite"
'
```

`-p` is headless (no trust prompt); `-a` approves the `.pi` config step 4a
wrote, so Pi's only tools are the seven sandbox tools, aimed at B;
`--model` picks your model off the provider step 3 wrote into models.json. Two
credential flows leave A during this run, both through the forwarder: the
model calls carry the placeholder key the proxy swaps for yours, and every
tool call (create a VM in B, run the suite, pull the result back) is an
inner `mocactl` call carrying the placeholder the proxy swaps for your
control-plane token. Each of Pi's commands in B is capped the same way
against B's token; the outer `--timeout` (≤ 840 s at the default
15-minute token lifetime) caps the whole agent session — pick a task that
fits.

**4c. Inside A: bring B's work back, and look at what B reached.**

```bash
mocactl sbx run --sandbox "$A" -- bash -c '
  set -a; . /workspace/state/env; set +a
  export HOME=/workspace/state/home
  cd /workspace
  export NODE_USE_ENV_PROXY=1   # mocactl is Node fetch (see step 3)
  mocactl sbx pull --apply
  mocactl sbx egress
'
```

`pull --apply` applies B's patch to A's `/workspace` tree — here `applied
the sandbox's changes to 1 file`: `note.txt`, B's only change. `egress`
lists every host B connected to, from the host's egress proxy — the audit
trail of the innermost sandbox. For this demo's network-free task the
expected answer is `0 events; complete; open (not sealed yet)` followed by
the digest of the *empty* event log (`sha256:e3b0c442…`): B's guests
reached no host at all (the agent's model calls left from A, not B), and
the log stays open — unsealed — until B is destroyed. (The two commands
run as separate processes, so their output may interleave.)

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
# below. AGENTS.md and CLAUDE.md are excluded for a second reason: step 3's
# up already wrote the identical text on this laptop, and git apply is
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
  set -a; . /workspace/state/env; set +a
  export HOME=/workspace/state/home
  cd /workspace
  export NODE_USE_ENV_PROXY=1   # mocactl is Node fetch (see step 3)
  mocactl sbx rm
'

# Then on the laptop: destroy A — the same bare rm, one level up — delete
# both credentials, and retire the template:
mocactl sbx rm                # run from this directory: A (checks for unpulled changes first)
mocactl sbx credentials delete sbx-cp
mocactl sbx credentials delete sbx-model   # and revoke the key at the provider if done with it
./teardown.sh agent

# Clean up the laptop-side leftovers of the template build (gitignored,
# but no reason to keep a Node tarball and a Pi install around):
rm -rf kit
unset MODEL_KEY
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
The entire two-sandbox recursion — template, state, credentials, agent,
bindings, harness configs — leaves exactly one trace in git's view,
`note.txt`. The sbx section left with `rm`; the config files are
gitignored; and a new file never appears in `git diff`, which is why the
comparison runs against `git status`. What survived the round trip is the
work, and only the work.

## Troubleshooting

| Symptom | Meaning |
| ------- | ------- |
| `this sandbox service does not offer egress credentials` (step 0) | The feature is off on the deployment. Operator action; nothing later in the demo can work around it. |
| `mocactl sbx policy` failed (step 1) | The deployment has no template store. Operator action; this demo builds its own template, so it cannot run without one. |
| `403 templates_not_enabled` on create (step 1) | No memory allowance is set for you (0 of 0 MiB). An admin gives it; `mocactl sbx quota` shows the line. |
| `429 quota_exceeded` on create (step 1) | A `templates` or `buildsQueued` quota slot is full (`mocactl sbx quota`). Retire a template you no longer need, or wait out a queued build. |
| `activate` exits 1: worker not installed (step 1) | The deployment has no template auto-install. An operator must install the build's worker; `mocactl sbx templates show agent-demo` says which. |
| `podman push` to ghcr.io refused (`denied`) | Not logged in, or the PAT lacks `write:packages`. `podman login ghcr.io` with a PAT that has it. |
| `setup.sh`: "the package is not publicly readable" | The GHCR package is private and the template build host pulls it anonymously. Flip it public (GitHub: Packages → `agent-demo` → Package settings → Change visibility → Public), then re-run `./setup.sh agent`. |
| `podman build` cannot pull `ghcr.io/rossoctl/moca-remote-worker` | The base image needs ghcr.io pull auth: `podman login ghcr.io`. |
| No `forwarder: listening` (step 3) | The template's guests have no egress forwarder. The spec asks for egress, so this is the deployment's egress proxy off for them — operator action. |
| `403 destination_denied` | Not allow-all: the host you reached for is not on `moca-egress`'s allowlist — for this demo that includes your model endpoint's host. Operator action. |
| `control plane: 401` (step 3) | The placeholder was **not** swapped: the credential is missing/stale (re-store, wait out the 60 s cache), the destination host does not match `$API_HOST`, or the feature is off. |
| `model endpoint: 401` (step 3) | The model key was **not** presented: the credential is missing (re-store, wait out the 60 s cache), `--host` does not match the endpoint's host, or `--kind` does not match what the endpoint reads (`api-key` for x-api-key, `bearer` for Authorization). |
| `502 upstream_unreachable` to the model endpoint | The KVM hosts cannot reach the endpoint's address — the usual case is an internal LiteLLM instance outside their ranges. Operator adds its range to `MOCA_EGRESS_PERMIT_CIDRS`. |
| `502 upstream_unverified` | The proxy cannot verify the destination's certificate — an internal model endpoint with a private CA. Operator sets `MOCA_EGRESS_UPSTREAM_CA`. |
| `fetch failed (ENOTFOUND)` from mocactl or Pi inside a sandbox | The guest has no DNS, and Node's `fetch` ignores the forwarder's `https_proxy`. `NODE_USE_ENV_PROXY=1` (set in the step 3/4 blocks) turns it on. |
| Pi: model not found / no provider `demo` | The `--model "demo/$MODEL"` pattern does not match models.json: check that step 3 wrote `$MODEL`/`$MODEL_API` as you meant them (`cat /workspace/state/home/.pi/agent/models.json` in A), and that step 4b sources the same `state/env`. |
| `401`/`unauthorized` mid-session (step 4) | The stored API token expired (~15 min). Re-run step 2's control-plane pair, wait out the cache, re-run the step. |
| Step 5's `pull --apply` refuses: "local agent configuration … a pull never writes them; nothing was changed" | Expected, not a failure: the inner `up` (4a) wrote harness configs into A, and a patch touching them is applied not at all. Step 5's save-and-`git apply --exclude` flow exists for exactly this. |
| Step 5's `git apply`: `patch does not apply` for `AGENTS.md`, `already exists in working directory` for `CLAUDE.md` | Expected if the excludes were left off: step 3's `up` already wrote the identical sbx section and `CLAUDE.md` on the laptop. `git apply` is atomic, so nothing was applied — `note.txt` included. Re-run with `--exclude=AGENTS.md --exclude=CLAUDE.md` added, as in step 5's block. |
| A command in step 4 killed at ~14 min | The Exec timeout cap: token lifetime − 60 s. Split the work, or have the operator raise the token lifetime (5–60 min). |
| `retire` refused `409 build_in_use` (teardown) | A sandbox still runs on the template. Destroy A (it destroys B with it), then re-run `./teardown.sh agent`. |
| `create` refused, quota | A + B + your other `up` worktrees share the 3-per-person default. `mocactl sbx list` shows them. |

## What this demo does not claim

- **Scoped delegation.** The injected control-plane token carries your full
  sandbox-service scope for its ~15-minute life; the audit log shows the
  calls as you, with no on-behalf-of principal. A narrowed, attributed grant
  ("may create sandboxes in template X") is the credential story still to be
  built — the shape is sketched in moca's ADR-0050 phase 2.
- **A narrowed model grant.** The model key is presented whole to your
  model endpoint: whatever the key may do, the agent's calls may do, billed
  to you and attributed to nobody narrower. Use a key scoped to the one
  model if your provider offers it, and delete the credential (the teardown
  does) as soon as the demo is done.
- **Templates from inside.** A sandbox's mocactl can only *use* templates;
  this demo's is made on the laptop (step 1), where your full login lives.
  The injected token would authorize the same create from inside A — it
  carries your full sandbox-service scope — but a build can outlive the
  token's ~15-minute window (`follow` alone waits up to an hour), so
  creation stays a laptop-side affair.
- **A resident agent.** Every process in A dies with its command; the agent
  runs within one Exec. `lease+processes` (which could host a long-lived
  inner service) is off pending its security review.

## Further reading (rossoctl/moca)

- `docs/sandbox/` — the sandbox service user guide; `docs/sandbox/how-to/
  egress-credentials.md` — the credential store this demo leans on, kinds
  included; `docs/api/client-guide.md` — the token table.
- `docs/adrs/0042` (SBX0), `0039` (rotating refresh tokens), `0046` (egress
  credentials), `0048` (lease mode), `0050` (grant-bound egress, phase 2).
- `remote-worker/internal/egress/` — the proxy: `MOCA_EGRESS_ALLOW`,
  placeholder swap, CONNECT tunneling.

---

_Assisted-By: Pi_
