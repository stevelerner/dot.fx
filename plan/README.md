# Plans

Claude writes and reviews. Glimmer codes. The user runs each step by hand.

| Order | Plan | Result | Needs |
|---|---|---|---|
| 1 | [`halftone.md`](halftone.md) | dot size follows tone | nothing |
| 2 | [`halftone-speed.md`](halftone-speed.md) | about 6x faster halftone | 1 |
| 3 | [`preview.md`](preview.md) | looping preview window, settings in a text file | nothing; smooth playback needs 2 |
| 4 | [`face-detail.md`](face-detail.md) | finer dots on the face | 2 |
| 5 | [`follow.md`](follow.md) | the dot grid moves with the person | 4 |
| 6 | [`body-shape.md`](body-shape.md) | depth from the body, not from brightness | 2 |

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
