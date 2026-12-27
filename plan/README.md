# Plans

Claude writes and reviews. Glimmer codes. The user runs each step by hand.

## What to run next

**Once, before anything else (user):** do sections 1 and 2 of "Next action" in [`HANDOFF.md`](../HANDOFF.md): set up the
Mac and record the golden baseline. After a reboot, rerun only the `venv` line from section 1.

**Then one row at a time, in a new Glimmer session each.** Paste this from the repo folder, with the step changed:

> Read AGENTS.md and plan/reference-looks.md. Do step A1 only. Follow the plan exactly. Run the step's check, paste its
> raw output, then stop.

| Step in `reference-looks.md` | Glimmer does | Then you |
|---|---|---|
| A1 | renders 8 trial clips, no coding | watch `outputvideos/probe-ref1.mp4` to `probe-ref8.mp4`; tell Claude the best of 1 to 5, and 6 or 7. `ref5` flashes |
| B1 | writes the shimmer test | check that it FAILS, as the plan expects |
| B2 | adds the `dashes` effect | check that only test 9 fails |
| B3 | adds the `PFX-strings` look | compare golden (`HANDOFF.md`, section 4), then ask Claude to review |
| B4 | renders 4 shimmer clips | watch `outputvideos/probe-str1.mp4` to `probe-str4.mp4`; tell Claude your pick |

B does not have to wait for your A1 picks. After each good step, commit it yourself. If a check still fails after two
fixes, stop and bring Claude the output and `git diff`.

After B4, Claude plans Part C and you choose what comes next from the list below.

## All plans

| Order | Plan | Result | Needs |
|---|---|---|---|
| 0 | [`foundations.md`](foundations.md), Part A | a test build that catches memory bugs | nothing |
| 0b | [`reference-looks.md`](reference-looks.md) | trial clips and the shimmer look, to match the reference videos | nothing |
| 1 | [`halftone.md`](halftone.md) | dot size follows tone | nothing |
| 2 | [`halftone-speed.md`](halftone-speed.md) | about 6x faster halftone | 1 |
| 2b | [`foundations.md`](foundations.md), Parts B to D | effects in `.metal` files, named settings, wrong slots fixed | 2 |
| 3 | [`preview.md`](preview.md) | looping preview window, settings in a text file | nothing; smooth playback needs 2 |
| 4 | [`subject.md`](subject.md) | cutout works on dogs, cars, anything | 1 |
| 5 | [`detail.md`](detail.md) | finer dots on a face, dog or cat head | 2, 4 |
| 6 | [`follow.md`](follow.md) | the dot grid moves with the subject | 5 |
| 7 | [`body-shape.md`](body-shape.md) | depth from the subject, not from brightness | 2, 4 |

After 2b, Claude updates plans 4 to 7 to the new layout. Don't start them before that.

Plans 1 to 3 work on any video already. Turn the cutout off with
`matte.level=0` for subjects that are not people until plan 4 is done.

Lock golden hashes for `PFX-halftone` only after plan 2, which shifts a few
bytes by rounding.

## Rules for every plan

The rules at the top of `halftone.md` apply to all of them, except that a plan
may name a new test file to create. Also:

- Write the test the step describes before the code, and see it fail first.
- Always build with `make -B`. Plain `make` can skip a rebuild when an edit
  lands in the same second as the last build.
- Build shader text in C strings, helpers above their first use.
- New settings default to off. Off must give the same output, byte for byte.
- `bash tests/golden.sh` must match the baseline (`HANDOFF.md`) after each plan.
