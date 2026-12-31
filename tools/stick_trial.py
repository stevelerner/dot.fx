#!/usr/bin/env python3
"""stick_trial.py <width> <height> [--flow <file>]

Raw RGB24 frames on stdin -> raw RGB24 frames on stdout.

D2: today's dots only. Draws the ccball halftone stage of PFX-dots-small
with no sway, no shimmer and no follow (ox = oy = 0), as numpy arrays of
dot entries (x, y, strength) rather than a grid index, so D3 can move
them. The input has already had curves and exposure applied; gradmap,
the three glow stages and qca come after, from dotpipe.

Values, read from dotpipe/dotpipe.c (look_set_stage defaults -> new_base
-> PFX-halftone -> PFX-dots-small) and core/metal_fx.m
(look_halftone_cells, look_ccball_halftone, look_sample,
look_relief_brightness):

  pitch 4, rows 1.0, shading -50, key 0.12/0.35, relief_r 10 (@720),
  relief_amp 150, size_min 15, size_max 95, size_gamma 0.5,
  ink_floor 0.55, cell_avg 1, property brightness, scatter 0,
  shimmer 0, detail 0, body 0, follow 0.

With --flow this stops: the flow move is D3, not built yet.
"""
import sys

import numpy as np

PITCH = 4.0
ROW_PITCH = PITCH * 1.0          # rows = 1.0
SHADING = -50.0
KEY_LO = 0.12
KEY_HI = 0.35
RELIEF_R = 10.0                  # px @720 wide
RELIEF_AMP = 150.0
SIZE_MIN = 15.0
SIZE_MAX = 95.0
SIZE_GAMMA = 0.5
INK_FLOOR = 0.55


def sample(img, w, h, xs, ys):
    """look_sample: bilinear, coordinates clamped to the picture."""
    xs = np.clip(xs, 0.0, w - 1.0)
    ys = np.clip(ys, 0.0, h - 1.0)
    x0 = np.floor(xs).astype(np.int64)
    y0 = np.floor(ys).astype(np.int64)
    x1 = np.minimum(x0 + 1, w - 1)
    y1 = np.minimum(y0 + 1, h - 1)
    fx = (xs - x0).astype(np.float32)
    fy = (ys - y0).astype(np.float32)
    a = img[y0, x0]
    b = img[y0, x1]
    c = img[y1, x0]
    d = img[y1, x1]
    top = a + (b - a) * fx[..., None]
    bot = c + (d - c) * fx[..., None]
    return top + (bot - top) * fy[..., None]


def lum(rgb):
    return (0.299 * rgb[..., 0] + 0.587 * rgb[..., 1] + 0.114 * rgb[..., 2]) / 255.0


def draw_frame(frame, w, h):
    img = frame.astype(np.float32).reshape(h, w, 3)

    # Dot entries on the fixed grid: (x, y, strength). D2: strength 1.
    cw = int(np.ceil(w / PITCH)) + 1
    ch = int(np.ceil(h / ROW_PITCH)) + 1
    ci, cj = np.meshgrid(np.arange(cw, dtype=np.float32),
                         np.arange(ch, dtype=np.float32), indexing="xy")
    px = (ci + 0.5) * PITCH
    py = (cj + 0.5) * ROW_PITCH
    strength = np.ones(px.shape, dtype=np.float32)

    # look_halftone_cells: colour from the 9 samples of cell_avg.
    col = np.zeros(px.shape + (3,), dtype=np.float32)
    for ty in (-1, 0, 1):
        for tx in (-1, 0, 1):
            col += sample(img, w, h, px + tx * PITCH / 3.0,
                          py + ty * ROW_PITCH / 3.0)
    col /= 9.0

    # Relief: look_relief_brightness, tent-weighted 5x5, at dot positions.
    r = RELIEF_R * w / 720.0
    relief = np.zeros(px.shape, dtype=np.float32)
    for dy in range(-2, 3):
        for dx in range(-2, 3):
            relief += ((3.0 - abs(dx)) * (3.0 - abs(dy))
                       * lum(sample(img, w, h, px + dx * 0.5 * r,
                                    py + dy * 0.5 * r)))
    relief = np.clip(relief / 81.0, 0.0, 1.0)

    # look_ccball_halftone, sway off (cyaw = cpitch = 1, syaw = spitch = 0):
    # z from relief, then the radial projection only.
    z = RELIEF_AMP * relief
    tone = lum(col)
    t = tone.copy()
    kt = np.clip((tone - KEY_LO) / (KEY_HI - KEY_LO), 0.0, 1.0)
    t *= kt * kt * (3.0 - 2.0 * kt)
    np.clip(t, 0.0, 1.0, out=t)
    live = t > 0.0
    if not np.any(live):
        return np.zeros((h * w, 3), dtype=np.uint8)
    half_cell = 0.5 * min(PITCH, ROW_PITCH)
    rad = (half_cell * (SIZE_MIN + (SIZE_MAX - SIZE_MIN) * np.power(t, SIZE_GAMMA))
           / 100.0) * strength
    cx = (w - 1) * 0.5
    cy = (h - 1) * 0.5
    zoom = 2666.7 * w / 1920.0
    f = zoom / np.maximum(zoom - z, 1.0)
    qx = cx + (px - cx) * f
    qy = cy + (py - cy) * f

    px_l = px[live]
    qx_l = qx[live]
    qy_l = qy[live]
    z_l = z[live]
    t_l = t[live]
    rad_l = rad[live]
    col_l = col[live]
    lum_l = tone[live]

    # Cover the few pixels around each dot, then keep the two entries
    # with the greatest z per pixel, combined as the kernel's last line.
    bound = int(np.ceil(rad_l.max() + 0.5))
    off = np.arange(-bound, bound + 1, dtype=np.int64)
    ox, oy = np.meshgrid(off, off, indexing="xy")
    ox = ox.ravel()
    oy = oy.ravel()
    base_x = np.floor(qx_l).astype(np.int64)
    base_y = np.floor(qy_l).astype(np.int64)
    xs = base_x[:, None] + ox[None, :]
    ys = base_y[:, None] + oy[None, :]
    dist = np.sqrt((xs - qx_l[:, None]) ** 2 + (ys - qy_l[:, None]) ** 2)
    alpha = (np.clip(rad_l[:, None] - dist + 0.5, 0.0, 1.0)
             * np.clip(t_l[:, None] / 0.04, 0.0, 1.0))
    keep = ((xs >= 0) & (xs < w) & (ys >= 0) & (ys < h) & (alpha > 0.0))
    keep_f = keep.ravel()
    pix = (ys * w + xs)[keep]
    z_e = np.broadcast_to(z_l[:, None], dist.shape)[keep]
    alpha_e = alpha[keep]
    rr = np.minimum(dist[keep] / rad_l.repeat(len(ox))[keep_f], 1.0)
    shade = 1.0 + (SHADING / 100.0) * (1.0 - np.sqrt(np.maximum(1.0 - rr * rr, 0.0)))
    ink = (INK_FLOOR + (1.0 - INK_FLOOR) * t_l.repeat(len(ox))[keep_f]) * shade
    col_e = np.repeat(col_l, len(ox), axis=0)[keep_f]
    lum_e = np.repeat(lum_l, len(ox))[keep_f]
    dot_col = np.minimum(col_e * (ink / np.maximum(lum_e, 1e-3))[:, None], 255.0)

    order = np.lexsort((-z_e, pix))
    pix_s = pix[order]
    z_s = z_e[order]
    alpha_s = alpha_e[order]
    col_s = dot_col[order]
    starts = np.flatnonzero(np.concatenate(([True], pix_s[1:] != pix_s[:-1])))
    ends = np.concatenate((starts[1:], [len(pix_s)]))
    out = np.zeros((h * w, 3), dtype=np.float32)
    best = starts
    out[pix_s[best]] = col_s[best] * alpha_s[best][:, None]
    has_next = ends > best + 1
    if np.any(has_next):
        nxt = best[has_next] + 1
        out[pix_s[nxt]] += (col_s[nxt] * alpha_s[nxt][:, None]
                            * (1.0 - alpha_s[best[has_next]][:, None]))
    return np.clip(out + 0.5, 0.0, 255.0).astype(np.uint8).reshape(h * w * 3)


def main(argv):
    args = argv[1:]
    if len(args) < 2:
        print("usage: stick_trial.py <width> <height> [--flow <file>]", file=sys.stderr)
        return 2
    try:
        w = int(args[0])
        h = int(args[1])
    except ValueError:
        print("stick_trial.py: width and height must be integers", file=sys.stderr)
        return 2
    rest = args[2:]
    if rest:
        if rest[0] == "--flow" and len(rest) == 2 or \
                (rest and rest[0].startswith("--flow=")):
            print("stick_trial.py: --flow not built yet (D3)", file=sys.stderr)
            return 1
        print("usage: stick_trial.py <width> <height> [--flow <file>]", file=sys.stderr)
        return 2
    if w <= 0 or h <= 0:
        print("stick_trial.py: width and height must be positive", file=sys.stderr)
        return 2

    nbytes = w * h * 3
    out = sys.stdout.buffer
    while True:
        data = sys.stdin.buffer.read(nbytes)
        if len(data) == 0:
            break
        if len(data) != nbytes:
            print("stick_trial.py: partial frame (%d of %d bytes)"
                  % (len(data), nbytes), file=sys.stderr)
            return 1
        out.write(draw_frame(np.frombuffer(data, dtype=np.uint8), w, h).tobytes())
        out.flush()
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
