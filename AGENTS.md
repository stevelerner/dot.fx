# AGENTS.md

Metal-only video FX: C99 host with Metal compute kernels, shipped via
dotpipe (raw-pipe effect host; ffmpeg is codec only). macOS on Apple
silicon (M1 or later), arm64, `-mmacosx-version-min=14.0`. Every effect
runs as a Metal kernel; if Metal is missing or a kernel fails, dotpipe
exits non-zero — never fall back to anything else.

## Commands
build:          make        # → dotpipe/dotpipe
clean:          make clean

Verify with a single raw frame through the effect:
  ./dotpipe/dotpipe -w 720 -h 1280 --dotgate 28 8 10 < in.raw > out.raw

`RETROFX_BACKEND` unset or `metal` works; `cpu` or `dual` exits with
"CPU backend removed".

Rebuild dotpipe and run the narrowest relevant check before declaring work
done. `-Wall -Wextra -Werror` is on: any warning is a build failure,
including unused variables.

`tools/verify.sh <test-image.ppm> <effect flag> [params...]` wraps the above
into one command — build (direct `cc`, not `make` — see tools/TOOLS.md) +
two runs on the same input, PASS only if both exit 0 and the outputs are
byte-identical:
  tools/verify.sh testimgs/bars.ppm --dotgate 28 8 10
Prefer it over composing the ffmpeg/dotpipe pipeline by hand.

## Rules
- **Do exactly what was asked — no drift, no overthinking.**
  - Scope lock: restate the task in one line before starting; anything not
    in that line is out of scope — mention it in one line, don't do it.
    No extra effects, no demo modes, no sample data.
  - Report, don't fix: drive-by improvements are forbidden. Noticing
    something adjacent (a bug, a stale name, a better wording) goes in the
    reply as one line — no edits unless asked.
  - Output budget: the reply is what changed / what verified / what next,
    one line each. No tables, no essays, no inventing options that weren't
    requested.
  - Drift tell: about to write a long message or propose unrequested work →
    that's the drift; stop and cut it.
- **One exception to the pause rules below:** when the user starts the "Overnight run" in
  `PLAN.md`, its night rules replace every pause, wait and approval rule in this file for
  that run, including the edit-cycle cap. All other rules stay.
- **Pause — non-negotiable cadence. A long unbroken run is a declared
  failure mode.**
  - After each verified step (change built + checked, render approved, question
    answered): STOP, report done / verified / next, wait for a go-ahead. Never
    roll into the next step on your own, even when the plan is written out.
  - When something fails or surprises you (a test failure, a bug outside the
    current task's scope): STOP immediately, report what happened, and wait.
    Do not silently start fixing or deep-investigating.
  - Hard cap: at most 3 edit→build→test cycles in a row within one step, then
    pause and report state — even if you already know the next move.
  - Bugs found in already-shipped code: propose the fix, wait for approval
    before touching it.
  - When in doubt whether to continue: pause and ask. Asking costs one line;
    running on costs a session.
- **Paste the raw output of `tools/verify.sh` (or the build), not a
  paraphrase.** "It passed" is not a report — the PASS/FAIL line and its
  tail is.
- **Never weaken a check to make it pass.** Silencing a warning, deleting a
  failing assertion, loosening a golden hash or a parity tolerance — that's
  hiding the failure, not fixing it. Report it and stop instead.
- Smallest diff that works. Don't refactor adjacent code.
- **Metal is the only implementation.** Every effect-math change goes in
  the Metal kernel (`core/fx_crt.metal`, `core/fx_vhs.metal`,
  `core/fx_stream.metal`, `core/metal_fx.metal`) and is verified with
  `tools/verify.sh`, plus
  `tests/golden.sh` and `tests/parity.sh` against the reference build in
  `../dotfx-cpu-ref` when the effect's output changes. Never loosen a
  check to make a kernel pass.
- `--look` is Metal-only, like every other effect: every look stage runs as
  a Metal compute kernel in `dotpipe --look` (float frame buffers, 8-bit
  in/out once). If Metal is unavailable, `--look` exits with an error;
  never fall back. Determinism there is checked by repeat-run byte
  equality plus `tests/golden.sh`.
- Effects must stay deterministic — same input and frame index, same output.
- C99, stdlib + Metal/Foundation only. No new dependencies without asking.
- Read a neighbouring effect in core/ before adding one.
- If ambiguous, ask one question instead of guessing.
- **Keep the tree tidy.** Don't leave scratch files (probes, patches, one-off
  diags, stale renders) at the repo root — delete them as soon as they've
  served their purpose. At every logical checkpoint (a step verified, a bug
  fixed, a render approved), sweep the root and outputvideos/ for cruft before moving
  on. Never commit, or let .gitignore rules drift, for build artifacts,
  binaries, render outputs, or OS junk (.DS_Store). Approved exception:
  `outputvideos/final-lines.mp4` and `outputvideos/final-slow-lines.mp4`
  are committed (see `.gitignore`).

## Layout
core/              Metal kernels (fx_crt.metal, fx_vhs.metal,
                   fx_stream.metal, metal_fx.metal, matte.metal) +
                   core/look_params.h + parameter/field headers
dotpipe/           raw-pipe effect host (the active method) + dotpipe.c
                   + dotpipe/look_presets.c
tests/             shell checks, golden + parity harnesses
run-scripts-dotpipe/  approved-look render recipes
PLAN.md            the one file to follow: setup, current steps, rules
tools/             diagnostics + verify/release scripts; full inventory: tools/TOOLS.md
inputvideos/, testimgs/, outputvideos/

tools/TOOLS.md = tool inventory + environment/install requirements — read it
when setting up or debugging the environment.
