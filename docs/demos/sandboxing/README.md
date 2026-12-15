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
| [`recursive-agent/`](recursive-agent/) | A Pi agent inside a sandbox drives a second sandbox through the full `mocactl sbx` surface, from a template the demo builds itself. Model key and control-plane token are both swapped in by the egress proxy — no secret of any kind in a guest. | Sketch |

<!-- One row per demo. -->

Demo status vocabulary: **Sketch** → **Validated**. A demo is Validated when
someone other than its author has run its README end to end.

---

_Assisted-By: Claude Code_
