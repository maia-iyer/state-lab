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

This demo extends [`../nested-sandboxes/`](../nested-sandboxes/README.md),
which runs the same recursion with plain hand-run commands and no model key.
Its README carries the shared background; every command this demo needs is
on this page, so it can be run from here alone. Read that one first if
anything below moves too fast.

Everything between the bracket scripts is run **by hand**: each block is
one copy-paste command on your laptop (or, where marked, inside a
sandbox). Run the laptop blocks in **one shell, from this directory** —
`docs/demos/sandboxing/recursive-agent`, *not* the repo root — the work
you pull back in step 5 lands here. The `$VARIABLES` set along the way
(`$ROOT`, `$TEMPLATE`, `$API_HOST`, `$A`) are reused by later blocks. One
path rule to know: `mocactl` resolves everything to the **git work-tree
root** — it pushes the whole tree from there, and writes its `.sbx/`
binding there — no matter which subdirectory you are in; the blocks below
capture the root once (`$ROOT`, step 0) and use it wherever a laptop-side
path needs to line up.

## What credentials are needed and how they are used

Two credentials, both stored from your laptop with `mocactl sbx credentials
add`, both presented by the egress proxy only to their one host, only for
your sandboxes:

- **`sbx-cp`** — the control-plane token (~15-minute life). mocactl inside A
  uses it to create and drive B. The re-store rule and the proxy's 60 s
  credential cache are the [nested demo's step
  2](../nested-sandboxes/README.md#2-store-the-control-plane-credential-per-session-15-min)
  story.
- **`sbx-model`** — your model API key, for the endpoint Pi calls. No clock:
  the proxy holds it until you delete it (the teardown does; revoke the key
  at the provider too when you are done with it). It is presented whole —
  whatever the key may do, the agent's calls may do, so use a narrow one.

Inside the sandboxes only the published placeholder is ever written: no real
secret enters a sandbox or an image. The one honest trade: until you delete
it, the model key lives in one place besides your laptop — moca's credential
store.

## What you need

On the laptop:

- `mocactl`, logged in to the sandbox service
  (`mocactl sbx login --control-plane-url https://<api-host>`, done once).
- `jq`.
- `podman`, logged in to ghcr.io (`podman login ghcr.io` with a GitHub
  PAT that has `write:packages`) — step 1 builds the demo's image and
  pushes it there, under `GHCR_OWNER` (your GitHub username, set in
  step 1).
- A git work tree to work in — a failing test the agent can fix is a
  good demo task. mocactl pushes the whole work tree, not just this
  directory.
- `npm` (Node 22+) — step 1 installs Pi into the demo's image.
- A model to run the agent on: an **endpoint**, a **model id**, and an
  **API key** — any OpenAI-compatible or Anthropic-style gateway. Step 2
  sets them as shell variables and stores the key as a credential; the key
  rides in from stdin, never argv or a file in the repo.

On the sandbox service instance (verified in step 0, not assumed):

- Version **v0.12.0 or later**.
- **Egress credentials enabled** (`SBX_EGRESS_CREDENTIALS=1`).
- **Allow-all egress** (`MOCA_EGRESS_ALLOW="*"`), or at minimum the
  control-plane API host and your model endpoint's host (plus whatever
  hosts B's work needs).
- **A template store** — `mocactl sbx policy` must answer, not `400`
  (step 1 checks).
- **A memory allowance for you** — an admin gives it; step 1's build is
  charged to it while it stands active (`mocactl sbx quota` shows the
  line).
- **Your model endpoint reachable from the KVM hosts** — free if you use a
  public API; for an internal instance, the operator adds its address range
  to `MOCA_EGRESS_PERMIT_CIDRS` and, if its certificate is signed privately,
  its CA to `MOCA_EGRESS_UPSTREAM_CA`. Moca's egress-credentials how-to
  (further reading) covers both.

## 0. Preflight — verify, don't assume

```bash
# The credentials feature is on. "does not offer egress credentials" =
# stop: the operator must enable it before this demo can work.
mocactl sbx credentials presets

# mocactl's pushes and bindings live at the git work-tree root; capture it
# once (works from any subdirectory of the tree):
ROOT=$(git rev-parse --show-toplevel)

# The control-plane host, used throughout, from your own login:
API_HOST=$(jq -r .controlPlaneUrl ~/.config/mocactl/sbx-auth.json | sed 's#https://##; s#/$##')
echo "$API_HOST"

# This demo's directory — where the pulled note.txt (steps 4b/5) lands:
DEMO=$ROOT/docs/demos/sandboxing/recursive-agent
```

The remaining preflight runs inside a sandbox, so it happens in step 3, right
after A exists.

## 1. Make this demo's template (laptop, once)

```bash
GHCR_OWNER=<your GitHub username> ../common/setup.sh agent
TEMPLATE=agent-demo
```

What templates and builds are is [documented at
rossoctl.dev](https://www.rossoctl.dev/moca/sandbox/concepts/templates/).
`../common/setup.sh` brackets this template's whole lifecycle (shared with
the nested demo, which runs it without the argument); what it does is the
[nested demo's step
1](../nested-sandboxes/README.md#1-make-this-demos-template-laptop-once),
unchanged. The `agent-demo` build installs, on top of moca's remote-worker
base:

- **Node 22**
- **mocactl**
- **Pi** — the coding agent step 4b runs

B needs none of these; it boots from the deployment's `default` template.

## 2. Store the credentials (the model key once; the control-plane token per session, ~15 min)

Five settings for the model. Three are **yours to choose**: `MODEL_ENDPOINT`,
where the agent's model calls go — an internal LiteLLM instance, the public
Anthropic API, any OpenAI-compatible or Anthropic-style gateway (keep any
path prefix in it: pi uses the value verbatim as its base URL, and
OpenAI-compatible endpoints typically live under `/v1`; the Anthropic API
does not); `MODEL`, the model id the endpoint serves (for LiteLLM, a name
from its model list); and `MODEL_KEY`, the endpoint API key, set from
wherever you keep it — it reaches mocactl via stdin below, never argv. Two
are **matched to the endpoint**, not free choices — pick the pair its row
names, change nothing else:

| endpoint | `MODEL_API` | `MODEL_KIND` |
| -------- | ----------- | ------------ |
| internal LiteLLM / OpenAI-compatible | `openai-completions` | `bearer` |
| Anthropic API (api.anthropic.com) | `anthropic-messages` | `api-key` |

`MODEL_API` is the API family pi speaks to the endpoint (pi's own names);
`MODEL_KIND` is the header the egress proxy presents the key in. Both track
the endpoint's auth: LiteLLM and OpenAI-compatible gateways read
`Authorization: Bearer`, the Anthropic API reads `x-api-key`.

```bash
MODEL_ENDPOINT=https://litellm.corp.example/v1
MODEL=claude-sonnet-4-5
MODEL_API=openai-completions
MODEL_KIND=bearer
MODEL_KEY=<your endpoint API key>   # yours to fill in — the key stored below
```

Then the two stores. The model key rides in from stdin — never argv, never a
file in the repo — and stays stored until you delete it (the teardown does);
its credential's destination is the endpoint's host, scheme and path
stripped. The control-plane token is minted fresh by using the service
(any 15-minute window starts here; `$API_HOST` is step 0's):

```bash
MODEL_HOST=${MODEL_ENDPOINT#*://}
MODEL_HOST=${MODEL_HOST%%/*}
mocactl sbx list >/dev/null
printf %s "$MODEL_KEY" \
  | mocactl sbx credentials add sbx-model --host "$MODEL_HOST" --kind "$MODEL_KIND"
jq -r .apiToken ~/.config/mocactl/sbx-auth.json \
  | mocactl sbx credentials add sbx-cp --host "$API_HOST" --kind bearer
```

## 3. Sandbox A — create, write its state, verify

`up` pushes the whole work tree from `$ROOT` and binds there — read A's id
from there too. It also writes `agent-config.json` and harness configs for
sandboxes; this demo configures Pi by hand, so ignore them:

```bash
# $ROOT and $TEMPLATE are step 0/1's — same shell (or re-capture ROOT now):
mocactl sbx up --template "$TEMPLATE"
A=$(jq -r .id "$ROOT/.sbx/sandbox.json")
echo "A = $A"
```

Then A's state, in one command: the env file and cached login mocactl
inside A needs, plus Pi's model config — everything else A needs (Node,
mocactl, Pi) came baked into the image step 1 built. No secret among them:
the key Pi presents is the published placeholder. The values ride in as env
on the command line (`run` quotes each argument, so a compound command goes
through `bash -c`):

```bash
mocactl sbx run --sandbox "$A" -- \
  env MOCACTL_SBX_URL="https://$API_HOST" \
      MODEL_ENDPOINT="$MODEL_ENDPOINT" MODEL="$MODEL" MODEL_API="$MODEL_API" \
  bash -c '
  mkdir -p /workspace/state/home/.config/mocactl /workspace/state/home/.pi/agent
  printf "%s\n" "MOCACTL_SBX_URL=$MOCACTL_SBX_URL" \
                "MODEL_ENDPOINT=$MODEL_ENDPOINT" "MODEL=$MODEL" \
                "HOME=/workspace/state/home" "NODE_USE_ENV_PROXY=1" > /workspace/state/env
  printf "{\"apiToken\":\"moca-placeholder\",\"controlPlaneUrl\":\"%s\",\"expiresAt\":2000000000}\n" \
    "$MOCACTL_SBX_URL" > /workspace/state/home/.config/mocactl/sbx-auth.json # gitleaks:allow
  printf "{\"providers\":{\"demo\":{\"baseUrl\":\"%s\",\"api\":\"%s\",\"apiKey\":\"moca-placeholder\",\"models\":[{\"id\":\"%s\"}]}}}\n" \
    "$MODEL_ENDPOINT" "$MODEL_API" "$MODEL" > /workspace/state/home/.pi/agent/models.json # gitleaks:allow
'
```

Each `run` is one command in a **fresh VM**; only `/workspace` persists
between them — which is why the state lives under `/workspace/state`,
written after the sandbox exists and kept out of every push (step 4a does
that); the [nested demo's step
3](../nested-sandboxes/README.md#3-sandbox-a--create-write-its-state-verify)
tells the rest. Three files, none holding a real secret — both tokens are
the placeholder, and the egress proxy injects the real credentials at call
time:

- `state/env` — everything a fresh VM in A needs: the two endpoint
  settings and the model id, plus `HOME` (the cached login and Pi's
  session state both live under `/workspace/state/home`, so they carry
  across A's fresh VMs too) and `NODE_USE_ENV_PROXY` (no DNS in the guest
  — Node's `fetch` needs the forwarder, Pi and the inner mocactl
  included). Every block below just sources it.
- `state/home/.config/mocactl/sbx-auth.json` — a refresh-less cached
  login: placeholder token, far-future expiry, no refresh token.
- `state/home/.pi/agent/models.json` — one custom provider naming your
  endpoint and model, read by Pi from `~/.pi/agent/models.json` under that
  `HOME`; its `apiKey` is the placeholder.

The `# gitleaks:allow` trailers in the block mark the two placeholder
tokens as deliberate non-secrets for the secret scanner.

The minimal model entry is all Pi needs to run one model; it fills in
conservative defaults for the metadata it lacks (a 128 000-token context
window, a 16 384-token output limit, no reasoning). If your endpoint serves
a fuller catalog, write the richer shape into the same file by hand (pi's
model-config documentation lists the fields) — every value real except
`apiKey`, which stays the placeholder.

Then the preflight that needed a sandbox — the nested demo's four checks,
plus the one this demo adds (after the block). Each line names what it
proves:

```bash
mocactl sbx run --sandbox "$A" -- bash -c '
  set -a; . /workspace/state/env; set +a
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

  # 4. The mocactl in A reaches the control plane — it is a Node program,
  #    so it needs NODE_USE_ENV_PROXY (set above; the state/env bullet
  #    explains why):
  HOME=/workspace/state/home \
    mocactl sbx list >/dev/null && echo "mocactl: control plane reachable"
'
```

Expected: `forwarder: listening`, `github: 200`, `control plane: 200`,
`mocactl: control plane reachable` (a harmless `EnvHttpProxyAgent is
experimental` warning may precede the last).

The fifth check is this demo's addition, the model credential — the whole
credential story in one line: A sends no key at all (no header, no env), yet the call
authenticates, because the proxy presents yours to `$MODEL_ENDPOINT`. Any
answer but `401` means it worked (LiteLLM, OpenAI-compatible endpoints
and the Anthropic API all serve a models list; the `case` in the block
appends the rest of the path to whichever style your `MODEL_ENDPOINT`
carries — with or without its own trailing `/v1` — so the URL cannot
double up):

```bash
mocactl sbx run --sandbox "$A" -- bash -c '
  set -a; . /workspace/state/env; set +a
  # $MODEL_ENDPOINT may already end in /v1 (OpenAI-compatible) or not
  # (Anthropic-style) — append the rest of the path accordingly:
  case "$MODEL_ENDPOINT" in
    */v1|*/v1/) MODELS_URL="$MODEL_ENDPOINT/models" ;;
    *)           MODELS_URL="$MODEL_ENDPOINT/v1/models" ;;
  esac
  curl -s -o /dev/null -w "model endpoint: %{http_code}\n" "$MODELS_URL"
'
```

Expected: `model endpoint: 200`.

## 4. The recursive session, by hand

Three commands on the laptop; the middle one is the demo. Run them within
one ~15-minute credential window (re-store per step 2 if you pause). Every
command is a fresh VM in A; `/workspace` — the repo, the state — carries
across.

**4a. Inside A: create B and push the repo.** The exclude keeps `state/`
out of the push — its three files are useless in B and would ride back in
every patch (the nested demo's 4a explains the mechanism). B runs no
mocactl, no Node and no Pi, so the deployment `default` is enough for it:

```bash
mocactl sbx run --sandbox "$A" -- bash -c '
  set -a; . /workspace/state/env; set +a
  cd /workspace
  echo "state/" >> .git/info/exclude
  mocactl sbx up
'
```

The same `up` you ran on your laptop in step 3, run by mocactl *inside a
sandbox*; what it creates is the nested demo's 4a. The difference here is the harness configs it writes (`.pi/mcp.json` +
`.pi/settings.json`): they are what pin Pi's tools to B, step 4b runs Pi
with them approved, and they ride along in step 5's patch — which is why
step 5 pulls the way it does.

**4b. Inside A: run the agent.** One command, one Exec; everything the agent
does happens in B.

```bash
mocactl sbx run --sandbox "$A" --timeout 800 -- bash -c '
  set -a; . /workspace/state/env; set +a
  cd /workspace
  pi -p -a --model "demo/$MODEL" "Fix the failing test and run the suite"
'
```

`-p` is headless (no trust prompt); `-a` approves the `.pi` config step 4a
wrote, so Pi's only tools are the seven sandbox tools, aimed at B;
`--model` picks your model off the provider step 3 wrote into models.json.
Two credential flows leave A during this run, both through the forwarder:
the model calls carry the placeholder the proxy swaps for your model key,
and every tool call is an inner `mocactl` call carrying the placeholder the
proxy swaps for your control-plane token. The outer `--timeout` (≤ 840 s at
the default 15-minute token lifetime) caps the whole session — pick a task
that fits.

**4c. Inside A: bring B's work back, and look at what B reached.**

```bash
mocactl sbx run --sandbox "$A" -- bash -c '
  set -a; . /workspace/state/env; set +a
  cd /workspace
  mocactl sbx pull --apply
  mocactl sbx egress
'
```

The expected answer is the
same, and for a stronger reason: `0 events; complete; open (not sealed
yet)` and the digest of the *empty* event log (`sha256:e3b0c442…`) —
nothing in B reached any host at all, because the agent's model calls left
from A, not B.

## 5. Bring the work home

A plain `pull --apply` refuses here, by design, for the nested demo's
reason — the inner `up` wrote harness configs into A, and a pull never
writes local agent configuration. So save the patch, review it, and
apply everything except those paths:

```bash
mocactl sbx pull -o /tmp/a-to-laptop.patch   # A's changes, saved not applied
# Skim it: B's work (note.txt), the harness configs 4a's up wrote into A,
# and the AGENTS.md sbx section plus new CLAUDE.md. The latter collide with
# what step 3's up already wrote on this laptop, and git apply is atomic —
# one collision ("patch does not apply", "already exists in working
# directory") vetoes the whole patch, note.txt included. The refusal names
# the exact paths; for this repo, the excludes:
git -C "$ROOT" apply \
  --exclude=.bob/mcp.json --exclude=.bob/settings.json \
  --exclude=.mcp.json --exclude=.pi/mcp.json --exclude=.pi/settings.json \
  --exclude=opencode.json \
  --exclude=AGENTS.md --exclude=CLAUDE.md /tmp/a-to-laptop.patch
```

Skim the patch for B's work (`note.txt`) and the
harness configs 4a's `up` wrote into A.

Two chained patches: B → A → laptop (`.sbx/` never rides in either, so
nothing repoints). Don't compare yet — tear it down first, so that what
you're looking at is the work, not the session.

## Teardown

Inside A first — A created B, A drove B, A pulled B's work back, so A
tears B down (4c's pull left nothing unpulled, and the bare `rm` resolves
A's own binding, `.sbx/` at `/workspace`, so no id is needed):

```bash
mocactl sbx run --sandbox "$A" -- bash -c '
  set -a; . /workspace/state/env; set +a
  cd /workspace
  mocactl sbx rm
'
```

Then on the laptop: destroy A (the bare `rm`, run from this directory — it
checks for unpulled changes first), delete both credentials — revoking the
model key at its provider too, if you are done with it — retire the
template, and clear the build's laptop-side leftovers (`../common/kit` is
gitignored, but there is no reason to keep a Node tarball and a Pi install
around):

```bash
mocactl sbx rm
mocactl sbx credentials delete sbx-cp
mocactl sbx credentials delete sbx-model
../common/teardown.sh agent
rm -rf ../common/kit
unset MODEL_KEY
```

The nested demo's teardown notes hold — the symmetric bare `rm`, the clock
(the inner `rm` needs A's token alive, so teardown belongs in the same
~15-minute window as step 4). This demo's additions: both credentials are
deleted, and `../common/kit/` holds a Pi install worth clearing.

## 6. What's left, after teardown

```bash
cat "$DEMO/note.txt"
git -C "$ROOT" status --short
```

No pathspec on the `git status`: the point is that nothing else shows. The
nested demo's step 6 holds, with one word added to its claim — the entire
two-sandbox recursion, *agent included*, leaves exactly one trace in git's
view: `note.txt`. What survived the round trip is the work, and only the
work.

## Troubleshooting

Everything in the
[`../nested-sandboxes/` troubleshooting table](../nested-sandboxes/README.md#troubleshooting)
applies here too (its `403 destination_denied` row included — for this
demo the allowlist must also carry your model endpoint's host). This
demo's own additions:

| Symptom | Meaning |
| ------- | ------- |
| `model endpoint: 401` (step 3) | The model key was **not** presented: the credential is missing (re-store, wait out the 60 s cache), `--host` does not match the endpoint's host, or `--kind` does not match what the endpoint reads (`api-key` for x-api-key, `bearer` for Authorization). |
| `502 upstream_unreachable` to the model endpoint | The KVM hosts cannot reach the endpoint's address — the usual case is an internal LiteLLM instance outside their ranges. Operator adds its range to `MOCA_EGRESS_PERMIT_CIDRS`. |
| `502 upstream_unverified` (model endpoint) | The proxy cannot verify the endpoint's certificate — an internal model endpoint with a private CA. Operator sets `MOCA_EGRESS_UPSTREAM_CA`. |
| `fetch failed (ENOTFOUND)` from Pi inside a sandbox | Same cause as the nested demo's mocactl row: no DNS in the sandbox, and Node's `fetch` ignores the forwarder's `https_proxy`. `NODE_USE_ENV_PROXY=1` (a line in `state/env`) turns it on. |
| Pi: model not found / no provider `demo` | The `--model "demo/$MODEL"` pattern does not match models.json: check that step 3 wrote `$MODEL`/`$MODEL_API` as you meant them (`cat /workspace/state/home/.pi/agent/models.json` in A), and that step 4b sources the same `state/env`. |

## What this demo does not claim

- **Scoped delegation.** The nested demo's claim, unchanged — the shape of
  the fix is sketched in moca's ADR-0050 phase 2.
- **A narrowed model grant.** The model key is presented whole to your model
  endpoint: whatever the key may do, the agent's calls may do, billed to
  you. Use a key scoped to the one model if your provider offers it, and
  delete the credential (the teardown does) when the demo is done.
- **Templates from inside.** The nested demo's claim, unchanged: creation
  stays a laptop-side affair (step 1).
- **A resident agent.** Every process in A dies with its command; the agent
  runs within one Exec. `lease+processes` is off pending its security
  review.

## Further reading (rossoctl/moca)

The [nested demo's
list](../nested-sandboxes/README.md#further-reading-rossoctlmoca) — the
sandbox user guide, the egress-credentials how-to, the ADRs behind SBX0 and
the credential store, and the proxy's source — plus [templates at
rossoctl.dev](https://www.rossoctl.dev/moca/sandbox/concepts/templates/).

---

_Assisted-By: Pi_
