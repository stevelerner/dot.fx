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

With --flow, D3 moves the dots with the picture: each pair of the flow
file (block-averaged dx, dy, float32 little-endian) moves the dots, then
out-of-picture dots drop, close living pairs push apart three times,
the younger of a still-close pair fades out, empty grid points get a new
dot, and strength fades in/out over 4 frames. One stderr line per frame.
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


def grid_points(w, h):
    """The fixed grid of the still mode, as (x, y, strength) arrays."""
    cw = int(np.ceil(w / PITCH)) + 1
    ch = int(np.ceil(h / ROW_PITCH)) + 1
    ci, cj = np.meshgrid(np.arange(cw, dtype=np.float32),
                         np.arange(ch, dtype=np.float32), indexing="xy")
    px = (ci + 0.5) * PITCH
    py = (cj + 0.5) * ROW_PITCH
    return px.ravel(), py.ravel(), np.ones(px.shape, dtype=np.float32).ravel()


def sample_flow(flow, w, h, xs, ys):
    """Bilinear sample of a flow pair at the dot places; block centres
    are at 4k + 1.5. Returns (dx, dy) float64 arrays."""
    bw = w // 4
    bh = h // 4
    gx = np.clip((xs.astype(np.float64) - 1.5) / 4.0, 0.0, bw - 1.0)
    gy = np.clip((ys.astype(np.float64) - 1.5) / 4.0, 0.0, bh - 1.0)
    x0 = np.floor(gx).astype(np.int64)
    y0 = np.floor(gy).astype(np.int64)
    x1 = np.minimum(x0 + 1, bw - 1)
    y1 = np.minimum(y0 + 1, bh - 1)
    fx = gx - x0
    fy = gy - y0
    a = flow[y0, x0]
    b = flow[y0, x1]
    c = flow[y1, x0]
    d = flow[y1, x1]
    top = a + (b - a) * fx[..., None]
    bot = c + (d - c) * fx[..., None]
    return top + (bot - top) * fy[..., None]


def cell_pairs(lx, ly, rx, ry):
    """Array-operation pairs (left index, right index) whose square
    cells of one pitch differ by at most one cell in each axis.
    No loop over dots: the right side is sorted by shifted cell key
    once per cell offset (9), and each left entry's run of matches is
    expanded with repeat/arange, so any number of dots per cell is
    handled. Shared cell origin/width keeps the two keys comparable."""
    lx = np.asarray(lx, dtype=np.float64)
    ly = np.asarray(ly, dtype=np.float64)
    rx = np.asarray(rx, dtype=np.float64)
    ry = np.asarray(ry, dtype=np.float64)
    if lx.shape[0] == 0 or rx.shape[0] == 0:
        return (np.empty(0, dtype=np.int64), np.empty(0, dtype=np.int64))
    lcx = np.floor(lx / PITCH).astype(np.int64)
    lcy = np.floor(ly / PITCH).astype(np.int64)
    rcx = np.floor(rx / PITCH).astype(np.int64)
    rcy = np.floor(ry / PITCH).astype(np.int64)
    cx0 = min(int(lcx.min()), int(rcx.min()))
    cy0 = min(int(lcy.min()), int(rcy.min()))
    ncols = max(int(lcx.max()), int(rcx.max())) - cx0 + 1
    lkey = (lcy - cy0) * ncols + (lcx - cx0)
    rkey = (rcy - cy0) * ncols + (rcx - cx0)
    left = np.arange(lx.shape[0], dtype=np.int64)
    ii, jj = [], []
    for dy in (-1, 0, 1):
        for dx in (-1, 0, 1):
            shifted = rkey - (dy * ncols + dx)
            order = np.argsort(shifted, kind="stable")
            skeys = shifted[order]
            starts = np.searchsorted(skeys, lkey, side="left")
            ends = np.searchsorted(skeys, lkey, side="right")
            counts = ends - starts
            total = int(counts.sum())
            if total == 0:
                continue
            within = (np.arange(total, dtype=np.int64)
                      - np.repeat(np.cumsum(counts) - counts, counts))
            ii.append(np.repeat(left, counts))
            jj.append(order[np.repeat(starts, counts) + within])
    if not ii:
        return (np.empty(0, dtype=np.int64), np.empty(0, dtype=np.int64))
    return np.concatenate(ii), np.concatenate(jj)


def neighbour_pairs(xs, ys):
    """Unordered pairs (i, j), i < j, in the same or neighbouring cell."""
    ii, jj = cell_pairs(xs, ys, xs, ys)
    ok = jj > ii
    return ii[ok], jj[ok]


def median_nearest(xs, ys):
    """Median distance to the nearest dot, in px (0 if fewer than 2)."""
    if xs.shape[0] < 2:
        return 0.0
    ii, jj = neighbour_pairs(xs, ys)
    if ii.shape[0] == 0:
        return 0.0
    dist = np.hypot(xs[jj] - xs[ii], ys[jj] - ys[ii])
    nearest = np.full(xs.shape[0], np.inf)
    np.minimum.at(nearest, ii, dist)
    np.minimum.at(nearest, jj, dist)
    finite = nearest[np.isfinite(nearest)]
    return float(np.median(finite)) if finite.shape[0] else 0.0


def advance_dots(x, y, strength, age, dying, w, h, flow):
    """D3 steps 1 to 6 before a later frame, in order. Returns
    (x, y, strength, age, dying, new, gone)."""
    # 1. Move by the flow at each dot; movement under 0.1 px is zero.
    d = sample_flow(flow, w, h, x, y)
    mag = np.hypot(d[..., 0], d[..., 1])
    d = np.where((mag < 0.1)[..., None], 0.0, d)
    x = x + d[..., 0]
    y = y + d[..., 1]
    age = age + 1
    # 2. Drop dots more than one pitch outside the picture.
    keep = (x >= -PITCH) & (x <= w + PITCH) & (y >= -PITCH) & (y <= h + PITCH)
    gone = int((~keep).sum())
    x, y = x[keep], y[keep]
    strength, age, dying = strength[keep], age[keep], dying[keep]
    # 3. Three times: every living pair closer than 0.85 pitch pushed
    #    apart, each by a quarter of the missing distance (coincident
    #    dots push apart in x). Dying dots do not count.
    thresh = 0.85 * PITCH
    for _ in range(3):
        liv = np.flatnonzero(~dying)
        if liv.shape[0] < 2:
            break
        ii, jj = neighbour_pairs(x[liv], y[liv])
        if ii.shape[0] == 0:
            break
        ddx = x[liv][jj] - x[liv][ii]
        ddy = y[liv][jj] - y[liv][ii]
        dist = np.hypot(ddx, ddy)
        m = dist < thresh
        if not np.any(m):
            break
        ii, jj, ddx, ddy, dist = ii[m], jj[m], ddx[m], ddy[m], dist[m]
        push = 0.25 * (thresh - dist)
        ux = np.where(dist > 0.0, ddx / np.maximum(dist, 1e-12), 1.0)
        uy = np.where(dist > 0.0, ddy / np.maximum(dist, 1e-12), 0.0)
        dxs = np.zeros(liv.shape[0], dtype=np.float64)
        dys = np.zeros(liv.shape[0], dtype=np.float64)
        np.add.at(dxs, ii, -ux * push)
        np.add.at(dxs, jj, ux * push)
        np.add.at(dys, ii, -uy * push)
        np.add.at(dys, jj, uy * push)
        x[liv] += dxs
        y[liv] += dys
    # 4. A still-close (< 0.55 pitch) living pair: the younger fades
    #    out (smaller age; equal ages, the higher index). A dot is only
    #    removed by an older dot that itself stays (is not marked here).
    liv = np.flatnonzero(~dying)
    if liv.shape[0] >= 2:
        ii, jj = neighbour_pairs(x[liv], y[liv])
        if ii.shape[0]:
            dist = np.hypot(x[liv][jj] - x[liv][ii],
                            y[liv][jj] - y[liv][ii])
            m = dist < 0.55 * PITCH
            if np.any(m):
                gi, gj = liv[ii[m]], liv[jj[m]]
                i_younger = (age[gi] < age[gj]) | \
                    ((age[gi] == age[gj]) & (gi > gj))
                victim = np.where(i_younger, gi, gj)
                killer = np.where(i_younger, gj, gi)
                valid = ~np.isin(killer, np.unique(victim))
                dying[victim[valid]] = True
    # 5. Every fixed-grid point with no living dot within 0.9 pitch
    #    gets a new dot (strength 0; step 6 fades it in).
    gx, gy, _ = grid_points(w, h)
    gx = gx.astype(np.float64)
    gy = gy.astype(np.float64)
    covered = np.zeros(gx.shape, dtype=bool)
    liv = np.flatnonzero(~dying)
    if liv.shape[0]:
        li, ri = cell_pairs(gx, gy, x[liv], y[liv])
        if li.shape[0]:
            near = np.hypot(gx[li] - x[liv][ri], gy[li] - y[liv][ri]) \
                < 0.9 * PITCH
            covered[li[near]] = True
    new_mask = ~covered
    new = int(new_mask.sum())
    if new:
        x = np.concatenate((x, gx[new_mask]))
        y = np.concatenate((y, gy[new_mask]))
        strength = np.concatenate((strength, np.zeros(new, dtype=np.float64)))
        age = np.concatenate((age, np.zeros(new, dtype=np.int64)))
        dying = np.concatenate((dying, np.zeros(new, dtype=bool)))
    # 6. Strength up by 0.25 to 1, down by 0.25 for dying; remove at 0.
    strength = np.where(dying, strength - 0.25,
                        np.minimum(strength + 0.25, 1.0))
    remove = dying & (strength <= 0.0)
    gone += int(remove.sum())
    if np.any(remove):
        keep = ~remove
        x, y = x[keep], y[keep]
        strength, age, dying = strength[keep], age[keep], dying[keep]
    return x, y, strength, age, dying, new, gone


def draw_frame(frame, w, h, px, py, strength):
    img = frame.astype(np.float32).reshape(h, w, 3)
    # Dot entries (x, y, strength); positions are floats, anywhere.
    px = np.asarray(px, dtype=np.float32)
    py = np.asarray(py, dtype=np.float32)
    strength = np.asarray(strength, dtype=np.float32).reshape(px.shape)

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
    if w <= 0 or h <= 0:
        print("stick_trial.py: width and height must be positive", file=sys.stderr)
        return 2
    rest = args[2:]
    flow_path = None
    if len(rest) == 2 and rest[0] == "--flow":
        flow_path = rest[1]
    elif len(rest) == 1 and rest[0].startswith("--flow="):
        flow_path = rest[0][len("--flow="):]
    elif rest:
        print("usage: stick_trial.py <width> <height> [--flow <file>]", file=sys.stderr)
        return 2
    if flow_path is not None and (w % 4 != 0 or h % 4 != 0):
        print("stick_trial.py: --flow needs width and height multiples of 4",
              file=sys.stderr)
        return 2
    flow_fp = None
    pair_bytes = 0
    if flow_path is not None:
        try:
            flow_fp = open(flow_path, "rb")
        except OSError as e:
            print("stick_trial.py: cannot open flow file %r: %s"
                  % (flow_path, e), file=sys.stderr)
            return 1
        pair_bytes = (w // 4) * (h // 4) * 2 * 4

    nbytes = w * h * 3
    out = sys.stdout.buffer
    x = y = strength = age = dying = None
    fnum = 0
    while True:
        data = sys.stdin.buffer.read(nbytes)
        if len(data) == 0:
            break
        if len(data) != nbytes:
            print("stick_trial.py: partial frame (%d of %d bytes)"
                  % (len(data), nbytes), file=sys.stderr)
            return 1
        new = gone = 0
        if flow_fp is None:
            px, py, st = grid_points(w, h)
            out.write(draw_frame(np.frombuffer(data, dtype=np.uint8),
                                 w, h, px, py, st).tobytes())
        else:
            if fnum == 0:
                px, py, _ = grid_points(w, h)
                x = px.astype(np.float64)
                y = py.astype(np.float64)
                strength = np.ones(x.shape, dtype=np.float64)
                age = np.zeros(x.shape, dtype=np.int64)
                dying = np.zeros(x.shape, dtype=bool)
            else:
                raw = flow_fp.read(pair_bytes)
                if len(raw) != pair_bytes:
                    print("stick_trial.py: flow file too short "
                          "(pair %d: %d of %d bytes)"
                          % (fnum - 1, len(raw), pair_bytes),
                          file=sys.stderr)
                    return 1
                flow = np.frombuffer(raw, dtype="<f4").reshape(h // 4, w // 4, 2)
                x, y, strength, age, dying, new, gone = advance_dots(
                    x, y, strength, age, dying, w, h, flow)
            out.write(draw_frame(np.frombuffer(data, dtype=np.uint8),
                                 w, h, x, y, strength).tobytes())
            print("f=%d dots=%d new=%d gone=%d nearest=%.2f"
                  % (fnum, x.shape[0], new, gone,
                     median_nearest(x[~dying], y[~dying])
                     if np.any(~dying) else 0.0),
                  file=sys.stderr, flush=True)
        out.flush()
        fnum += 1
    if flow_fp is not None:
        flow_fp.close()
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
