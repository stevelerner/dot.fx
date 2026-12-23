# AGENTS.md

Retro video FX: C99 effect cores with a Metal GPU backend, shipped via
dotpipe (raw-pipe effect host; ffmpeg is codec only). macOS.

## Commands
build:          make        # → dotpipe/dotpipe (+ harness, testimgs)
clean:          make clean

Verify with a single raw frame through the effect, CPU then Metal:
  ./dotpipe/dotpipe -w 720 -h 1280 --dotgate 28 8 10 < in.raw > out.raw

Backend selection is by env var: RETROFX_BACKEND=cpu (default) | metal | dual.
`dual` runs both and byte-compares, returning the CPU result — use it to check
GPU parity (exit non-zero + stderr line on mismatch):
  RETROFX_BACKEND=dual ./dotpipe/dotpipe -w 1280 -h 720 --dotgate 28 8 10 < in.raw > out.raw

Rebuild dotpipe and run the narrowest relevant check before declaring work
done. `-Wall -Wextra -Werror` is on: any warning is a build failure,
including unused variables.

`tools/verify.sh <test-image.ppm> <effect flag> [params...]` wraps the above
into one command — build (direct `cc`, not `make` — see tools/TOOLS.md) +
dual byte-compare + a plain PASS/FAIL line:
  tools/verify.sh testimgs/bars.ppm --dotgate 28 8 10
Prefer it over composing the ffmpeg/dotpipe pipeline by hand.

Archived frei0r plugin method: `archive/frei0r/` (own Makefile/README/
PERFORMANCE; builds with `make -f archive/frei0r/Makefile <single-target>`;
verified with `archive/frei0r/f0r_host`).
The archived frei0r plugins stop building (the CPU cores they used are deleted).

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
- **Pause — non-negotiable cadence. A long unbroken run is a declared
  failure mode.**
  - After each verified step (change built + checked, render approved, question
    answered): STOP, report done / verified / next, wait for a go-ahead. Never
    roll into the next step on your own, even when the plan is written out.
  - When something fails or surprises you (a test failure, a dual mismatch, a
    bug outside the current task's scope): STOP immediately, report what
    happened, and wait. Do not silently start fixing or deep-investigating.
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
  failing assertion, loosening the `dual` byte-compare — that's hiding the
  failure, not fixing it. Report it and stop instead.
- Smallest diff that works. Don't refactor adjacent code.
- **CPU core is the reference.** Metal mirrors it; when they disagree the CPU
  path is right unless stated otherwise. Never change CPU math to make a GPU
  mismatch go away.
- Any change to effect math must be mirrored in both core/*.c and
  core/metal_fx.m, and verified with RETROFX_BACKEND=dual.
- **`--look` is Metal-only** (permanent rule, see `looks/README.md`): every look stage runs as a Metal
  compute kernel in `dotpipe --look` (float frame buffers, 8-bit in/out
  once). It is exempt from the "CPU core is the reference" and `dual`
  rules — there is no CPU twin. If Metal is unavailable, `--look` exits
  with an error; never fall back to CPU. Determinism there is checked by
  repeat-run byte equality plus `tests/golden.sh` (existing effects,
  which are untouched, must stay PASS).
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
core/              effect implementations (crt.c, vhs.c, dot.c, glitch.c) + metal_fx.m
dotpipe/           raw-pipe effect host (the active method) + dotpipe.c
run-scripts-dotpipe/  approved-look render recipes
harness/, tools/   local test harness + diagnostics; full inventory: tools/TOOLS.md
archive/frei0r/    archived frei0r plugin method (README + PERFORMANCE + scripts)
inputvideos/, testimgs/, outputvideos/

tools/TOOLS.md = tool inventory + environment/install requirements — read it
when setting up or debugging the environment.
