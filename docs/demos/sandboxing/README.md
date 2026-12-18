# Track: Sandboxing

**The question:** what may a sandbox do *on the user's behalf*, and what must
it never *hold* while doing it?

The sandbox service (SBX0) isolates model-authored code in a fresh microVM per
command, with no network device and no secrets in the guest. This track probes
the boundaries of that model from the inside: an agent that runs *in* a
sandbox and still acts for the user — creating sandboxes, pushing code,
running commands — while the user's long-lived credentials stay out of every
VM.

| Demo | The angle | Status |
| ---- | --------- | ------ |
| [`nested-sandboxes/`](nested-sandboxes/) | One sandbox drives another through hand-run `mocactl` — the recursion with nothing thinking on its own. The egress proxy swaps a placeholder for a short-lived control-plane token: no secret of any kind in a guest. | Validated |
| [`recursive-agent/`](recursive-agent/) | The same recursion with a Pi agent inside the outer sandbox, driving the inner one through the full `mocactl sbx` surface. A second swapped credential — the model key — joins the token; still no secret of any kind in a guest. | Validated |

<!-- One row per demo. -->

Demo status vocabulary: **Sketch** → **Validated**. A demo is Validated when
someone other than its author has run its README end to end.

---

_Assisted-By: Claude Code_
