# dot.fx — how the effects actually work

The README is the quick reference (what each effect does, the dials, the
commands). This file explains why the `vid.*` stack is ordered the way
it is. Read it when you're tuning a look and want to know *why* a dial
does what it does.

## The `vid.*` stack — order matters

The vintage stack (`run-scripts-dotpipe/model-vintage-metal.sh`) applies
the ten `vid.*` glass effects at locked levels. One thing that will
bite you if you reorder:

- **`tapewow` sits *before* the glass stages** (scanlines / shadowmask
  / vignette / barrel / overscan) — the raster wobbles *inside* the
  fixed glass. Put it after and the wobble drags the curved frame up
  and down with it.

## Metal and parity (summary)

Every effect runs as a Metal kernel. `RETROFX_BACKEND` unset or `metal`
works; `cpu` or `dual` exits with "CPU backend removed" — there is no
second implementation. Correctness is checked with `tests/parity.sh`
against the reference build in `../dotfx-cpu-ref`, with the per-effect
tolerances in `tests/parity-cases.txt`. Numbers: `PERFORMANCE.md`.
