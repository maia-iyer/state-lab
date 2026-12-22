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

This demo extends [`../nested-sandboxes/`](../nested-sandboxes/), which
runs the same recursion with plain hand-run commands and no model key.
Its README also carries the shared explanations — the by-hand rules, the
path rules, the template story — that this one refers to instead of
repeating; read it first if anything below moves too fast.

**The credential story is the point.** It is the nested demo's story —
placeholder in the guest, real short-lived token swapped in by the egress
proxy, refresh token never leaving your laptop — with one more swapped
credential, because one more thing in A acts as you: **Pi**, calling your
model endpoint. A's Pi sends that same published placeholder to the
endpoint, in whatever header the endpoint reads (`x-api-key` for
Anthropic-style, `Authorization` for Bearer-style), and the proxy swaps
it for your **model key** (stored from your laptop, presented only to
that host, only for your sandboxes). So nothing here puts a secret of
any kind in a guest either.

The honest trade the extra credential adds, said out loud: the model key
is a real, long-lived secret that now lives in one place besides your
laptop — the host's credential store — until you delete it (the teardown
does); keep it narrow, and revoke it at the provider when the demo is
done. The token's full-scope-for-its-life trade is the nested demo's,
unchanged here.

The rules of the road are the nested demo's, unchanged: every block
between the bracket scripts — `../common/setup.sh agent` makes this
demo's template (step 1), `../common/teardown.sh agent` retires it; both
live in `../common/`, shared with the nested demo — is one hand-run
copy-paste command, in **one shell, from this directory** —
`docs/demos/sandboxing/recursive-agent`
— because the agent's task (step 4b) creates `note.txt` here
(`run-tests.sh` cds to its own directory), and this is where the work you
pull back in step 5 lands; and `mocactl` resolves everything to the git
work-tree root no matter which subdirectory you are in, which is why the
blocks capture `$ROOT` once (step 0). The variables set along the way
(`$ROOT`, `$TEMPLATE`, `$API_HOST`, `$A`, and the model set
`$MODEL_ENDPOINT`/`$MODEL`/`$MODEL_API`/`$MODEL_KIND`) are reused by
later blocks.

## What you need

On the laptop, everything the
[`../nested-sandboxes/`](../nested-sandboxes/README.md#what-you-need) demo
lists — `mocactl` logged in, `jq`, `podman` with ghcr.io push access, a
git work tree (a failing test the agent can fix is a good demo task) —
plus the agent's two additions:

- `npm` (Node 22+) — step 1 installs Pi into the demo's image.
- A model to run the agent on: an **endpoint**, a **model id**, and an
  **API key** for it. The endpoint is yours to choose — the public
  Anthropic API, an internal LiteLLM instance, any OpenAI-compatible or
  Anthropic-style gateway — and so are the model id and the key (step 2
  sets them as shell variables and stores the key as an egress
  credential; the key itself rides in from stdin, never argv or a file in
  the repo).

**On templates:** the nested demo's paragraph holds — a template is
"which kind of sandbox," and what the image carries is in every VM, on
`PATH`, never in a push or a pull. This demo's own template
(`agent-demo`) is the same recipe plus the third thing its inner level
needs in A: Pi. B still needs none of it and boots from the deployment's
`default`. What the image deliberately does *not* carry is unchanged: the
model key (never in an image, never in a guest) and the model/endpoint
choice (state, written into A after it exists — step 3).

On the sandbox service instance (verified in step 0, not assumed): the
[nested demo's list](../nested-sandboxes/README.md#what-you-need) —
version, egress credentials, egress allowlisting (your model endpoint's
host included), a template store, a memory allowance — plus one more:

- **Your model endpoint reachable from the KVM hosts** — free if you use
  a public API; operator action for an internal LiteLLM (or any internal)
  instance: its address range in `MOCA_EGRESS_PERMIT_CIDRS`, and its
  certificate's CA in `MOCA_EGRESS_UPSTREAM_CA` if signed privately.
  Moca's egress-credentials how-to (further reading) covers both.

## 0. Preflight — verify, don't assume

Run the [nested demo's step
0](../nested-sandboxes/README.md#0-preflight--verify-dont-assume) blocks
verbatim — the credentials-presets check, `$ROOT`, and `$API_HOST` — then
point `$DEMO` here instead, because this demo's `note.txt` lands in this
directory:

```bash
DEMO=$ROOT/docs/demos/sandboxing/recursive-agent
```

The remaining preflight runs inside a sandbox, so it happens in step 3, right
after A exists.

## 1. Make this demo's template (laptop, once)

```bash
GHCR_OWNER=<your GitHub username> ../common/setup.sh agent
TEMPLATE=agent-demo
```

One script brackets the template's whole lifecycle — `../common/setup.sh`,
shared with the nested demo (which runs it without the argument); what it
does, why the image goes to ghcr.io, and the re-run / memory-allowance
story are the [nested demo's step
1](../nested-sandboxes/README.md#1-make-this-demos-template-laptop-once),
unchanged. What goes in this demo's image: moca's remote-worker base
plus the three things the inner level needs — Node 22, mocactl, and Pi,
the coding agent step 4b runs. Node and mocactl are downloaded on the
laptop into `../common/kit/` (gitignored; where your network trust
lives); Pi is installed there too (`npm install --os=linux --cpu=x64`,
so a macOS or ARM laptop bakes the right platform natives for the x86_64
KVM hosts — Pi itself is pure JS). The `../common/Dockerfile.agent`
COPYs all three in; the spec's probe
(`node --version && mocactl --version && pi --version`) refuses to
register the build unless the image really carries them.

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

The token's ~15-minute life, the re-store rule, and the proxy's 60 s
credential cache are the [nested demo's step
2](../nested-sandboxes/README.md#2-store-the-control-plane-credential-per-session-15-min)
story, unchanged. The model key has no such clock: it is your key, and the
proxy holds it until you delete the credential.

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
  # A refresh-less cached login — the nested demo's step 3 tells the story
  # (placeholder token, far-future expiry, no refresh token; the trailing
  # comment marks the placeholder for the secret scanner):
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
between them — why the state files live under `/workspace/state`, and
must be written after the sandbox exists and kept out of every push by
hand (step 4a does that), is the
[nested demo's](../nested-sandboxes/README.md#3-sandbox-a--create-write-its-state-verify)
paragraph. Pi's session state lands under the same `/workspace/state/home`
(it writes `~/.pi/…`), so it too carries across A's fresh VMs. And none of
the three files carries a secret: the two tokens are the published
placeholder, and everything the guest needs to act as you — control plane
*and* model endpoint — is injected by the egress proxy at call time.

The minimal model entry above is all pi needs to run one model, but pi
fills in conservative defaults for the metadata it lacks (a 128 000-token
context window, a 16 384-token output limit, no reasoning), and one entry
cannot name a second model. If your endpoint serves a catalog — several
models, real context windows, thinking-level maps — write the fuller
shape into the same file by hand (pi's model-config documentation lists
the fields). The credential rule is unchanged: every value real except
`apiKey`, which stays the published placeholder.

Now the preflight that needed a guest: run the nested demo's [step 3
preflight
block](../nested-sandboxes/README.md#3-sandbox-a--create-write-its-state-verify)
verbatim — the same four checks, the same expected lines — then the one
check this demo adds, the model credential:

```bash
mocactl sbx run --sandbox "$A" -- bash -c '
  set -a; . /workspace/state/env; set +a
  # The whole credential story in one line: A sends no key at all (no
  # header, no env), yet the call authenticates, because the proxy
  # presents yours to $MODEL_ENDPOINT. Any answer but 401 means it worked
  # (LiteLLM, OpenAI-compatible endpoints and the Anthropic API all serve
  # /v1/models; if your MODEL_ENDPOINT carries its own path, the /v1 an
  # OpenAI-compatible base usually includes, the URL doubles up — a 404
  # still proves the swap, or trim the path to suit):
  curl -s -o /dev/null -w "model endpoint: %{http_code}\n" "$MODEL_ENDPOINT/v1/models"
'
```

Expected, added to the nested demo's four lines: `model endpoint: 200`.
(The no-DNS / `NODE_USE_ENV_PROXY` story behind its fourth check is the
nested demo's step 3 paragraph; the same holds for Pi here, and one level
down: B's guests have no DNS either.)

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

  # Keep state/ out of the push — its three files (two placeholders, no
  # secrets) are useless in B and would ride back in every patch (the
  # nested demo's 4a explains the mechanism):
  echo "state/" >> .git/info/exclude

  # B runs no mocactl, no Node and no Pi, so the deployment default is
  # enough for it:
  mocactl sbx up
'
```

The same `up` you ran on your laptop in step 3, run by mocactl *inside a
sandbox* — what it creates, and the quota and binding story, are the
nested demo's 4a. The difference here is the harness configs it writes
(`.pi/mcp.json` + `.pi/settings.json`): in this demo they are the
opposite of inert — they are what pins Pi's tools to B, and the next step
runs Pi with them approved. They also ride along in step 5's patch,
which is why step 5 pulls the way it does.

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

Run the nested demo's [4c
block](../nested-sandboxes/README.md#4-the-nested-session-by-hand)
verbatim — the same `pull --apply` and `egress`. The expected answer is
the same, and for a stronger reason: `0 events; complete; open (not
sealed yet)` and the digest of the *empty* event log
(`sha256:e3b0c442…`) — B's guests reached no host at all, because the
agent's model calls left from A, not B.

## 5. Bring the work home

A plain `pull --apply` refuses here, by design, for the nested demo's
reason — the inner `up` wrote harness configs into A, and a pull never
writes local agent configuration. Run the [nested demo's step 5
block](../nested-sandboxes/README.md#5-bring-the-work-home) verbatim:
same patch file, same excludes. Skim the patch for B's work (`note.txt`)
and the harness configs 4a's `up` wrote into A.

Two chained patches: B → A → laptop (`.sbx/` never rides in either, so
nothing repoints). Don't compare yet — tear it down first (next section),
so that what you're looking at is the work, not the session.

## Teardown

Inside A first: the [nested demo's teardown
block](../nested-sandboxes/README.md#teardown), verbatim — A created B, A
drove B, A pulled B's work back, so A tears B down (the bare `rm`
resolves A's own binding, no id needed).

Then on the laptop: destroy A — the same bare `rm`, one level up — delete
both credentials, and retire the template:

```bash
mocactl sbx rm                # run from this directory: A (checks for unpulled changes first)
mocactl sbx credentials delete sbx-cp
mocactl sbx credentials delete sbx-model   # and revoke the key at the provider if done with it
../common/teardown.sh agent

# Clean up the laptop-side leftovers of the template build (gitignored,
# but no reason to keep a Node tarball and a Pi install around):
rm -rf ../common/kit
unset MODEL_KEY
```

The nested demo's teardown notes hold — the symmetric bare `rm`, the
`AGENTS.md` section stripped with the binding, the clock (the inner `rm`
needs A's token alive, so teardown belongs in the same ~15-minute window
as step 4). This demo's additions: both credentials are deleted
(`sbx-model` too — and revoke the key at the provider if you are done
with it), and `../common/kit/` holds a Pi install worth clearing.

## 6. What's left, after teardown

```bash
cat "$DEMO/note.txt"                         # the agent's work, now on your laptop
git -C "$ROOT" status --short                # ?? note.txt — and nothing else
```

No pathspec on the `git status`: the point is that nothing else shows.
The nested demo's step 6 holds, with one word added to its claim — the
entire two-sandbox recursion, *agent included*, leaves exactly one trace
in git's view: `note.txt`. What survived the round trip is the work, and
only the work.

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
| `fetch failed (ENOTFOUND)` from Pi inside a sandbox | Same cause as the nested demo's mocactl row: no DNS in the guest, and Node's `fetch` ignores the forwarder's `https_proxy`. `NODE_USE_ENV_PROXY=1` (set in the step 3/4 blocks) turns it on. |
| Pi: model not found / no provider `demo` | The `--model "demo/$MODEL"` pattern does not match models.json: check that step 3 wrote `$MODEL`/`$MODEL_API` as you meant them (`cat /workspace/state/home/.pi/agent/models.json` in A), and that step 4b sources the same `state/env`. |

## What this demo does not claim

- **Scoped delegation.** The nested demo's claim, unchanged — the shape
  of the fix is sketched in moca's ADR-0050 phase 2.
- **A narrowed model grant.** The model key is presented whole to your
  model endpoint: whatever the key may do, the agent's calls may do, billed
  to you and attributed to nobody narrower. Use a key scoped to the one
  model if your provider offers it, and delete the credential (the teardown
  does) as soon as the demo is done.
- **Templates from inside.** The nested demo's claim, unchanged:
  creation stays a laptop-side affair (step 1).
- **A resident agent.** Every process in A dies with its command; the agent
  runs within one Exec. `lease+processes` (which could host a long-lived
  inner service) is off pending its security review.

## Further reading (rossoctl/moca)

The [nested demo's list](../nested-sandboxes/README.md#further-reading-rossoctlmoca)
— the sandbox user guide, the egress-credentials how-to, the ADRs behind
SBX0 and the credential store, and the proxy's source.

---

_Assisted-By: Pi_
