# Plan: effects in `.metal` files

Written by Claude, executed by Glimmer, reviewed by Claude. **Not ready to run:** Claude updates it after steps T1 to T5 in
`PLAN.md`. No look changes.

About 2,600 lines in five C strings become five files, stored inside the program at build time. Users still get one
binary. The method compares the exact text sent to Metal before and after, so nothing is retyped by hand.

| C string | New file |
|---|---|
| `kMSL` in `core/metal_fx.m` | `core/metal_fx.metal` |
| `fx_crt_msl()` | `core/fx_crt.metal` |
| `fx_stream_msl()` | `core/fx_stream.metal` |
| `fx_vhs_msl()` | `core/fx_vhs.metal` |
| `matte_msl()` | `core/matte.metal` |

## Step B1: write out the exact text

File: `core/fx_common.m`, function `fx_common_compile_library`.

If the environment variable `DOTFX_DUMP_MSL` is set, write `msl`, byte for byte, to `$DOTFX_DUMP_MSL/<what>.metal` before
compiling. If the file cannot be written, print an error and carry on. Unset: no change.

**Check:** `mkdir -p /tmp/msl-before`, then run enough effects to load all five: one look with the matte on, plus the
`vintage`, `engravevap` and `swarm` recipes. All five files must exist: `metal_fx`, `fx_crt`, `fx_stream`, `fx_vhs`,
`matte`. STOP.

Keep `/tmp/msl-before` until Part B is finished.

## Step B2: switch over the smallest one

Files: `core/matte.m`, new `core/matte.metal`, `Makefile`.

1. `cp /tmp/msl-before/matte.metal core/matte.metal`. Do not type or tidy it.
2. Replace the string in `core/matte.m` with:

   ```c
   #pragma clang diagnostic push
   #pragma clang diagnostic ignored "-Wc23-extensions"
   static const unsigned char kMatteMSL[] = {
   #embed "matte.metal"
       , 0
   };
   #pragma clang diagnostic pop
   ```

   `matte_msl()` returns `(const char *)kMatteMSL`.
3. Add the `.metal` file to the `dotpipe` rule's list, so an edit triggers a rebuild.

`#embed` needs a recent compiler. A small trial worked with Apple clang 21 using this project's flags; older ones may
not have it. The pragma means no build script changes.

**Check:** build, dump again to `/tmp/msl-after`, `cmp /tmp/msl-before/matte.metal /tmp/msl-after/matte.metal` prints
nothing, and `bash tests/look-07.sh` passes. STOP.

## Step B3: the other four

One file per session, smallest first: `fx_vhs`, `fx_crt`, `fx_stream`, `metal_fx`. Same method and same check.

Comments that sit between the string lines in C are not part of the text, so they would be lost. List them before
deleting the string (`awk '!/^[[:space:]]*"/'` over that range) and paste the list. Do not put them in yet.

**After the last one:** all five files `cmp` clean, `bash tests/golden.sh` matches the baseline in `PLAN.md`, and
`bash tests/sanitize.sh` passes. STOP.

## Step B4: tidy up

- Put the listed comments back, in the `.metal` files.
- Update the text that says effects live in C strings or `.m` files: `AGENTS.md` and `PLAN.md`.
- Keep `DOTFX_DUMP_MSL`, with one line about it in `tools/TOOLS.md`.

**Check:** `bash tests/golden.sh` matches the baseline. STOP. Claude reviews.
