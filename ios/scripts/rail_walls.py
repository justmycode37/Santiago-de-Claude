"""Which of the steps in swisstopo's land beside a railway are walls for certain, and how the app's own land, a coarser mesh with a ragged step there, has to be put right along them (`shore_walls.py` does it for quays)."""
import math
import numpy as np
from scipy import ndimage
import rail_steps, shore_walls
from shore_walls import few, groups, median, running, stations, straight

# Metres from the line, to the land behind the wall and (less than nothing) to what lies before it.
STEP = 0.25
AWAY = np.arange(-28, 29) * STEP
ZERO = 28
# Metres: how high a wall is at least where it goes on, somewhere, and in the middle; how long it is; how wide its step may be, and how much more for each metre it is high: at any place, and in the middle of it (a slope is wider).
LOWEST, HIGHEST, MIDDLE, LONG = 0.45, 1.6, 1.2, 12
WIDE, LEAN = (1.5, 0.55), (1.3, 0.35)
# Metres the app's land may be otherwise than the newer one, further off than its own ragged step reaches, at any place and in a wall's middle: more, and something was built there since.
OTHER, USUAL = 0.7, 0.4
# Metres land is put right at most, before the wall and behind it.
BEFORE, BEHIND = 5.0, 4.0
ENOUGH, ASIDE = (0.2, 0.3, 1.0, 1.0), 0.15


def grid(a, e0, n0, q):
    return ndimage.map_coordinates(a, [(q[:, 1] - n0) / 0.5 - 0.5, (q[:, 0] - e0) / 0.5 - 0.5], order=1, mode="constant", cval=np.nan)


def look(fine, mesh, s):
    """For each station whether a wall stands there, how high its foot and its head are on the app's land, and how far that is put right. `fine`, `mesh`: heights at `AWAY`."""
    n, r = len(fine), np.arange(len(fine))
    many = lambda m: max(1, int(round(m / (s[1] - s[0]))))
    ok = np.isfinite(fine[:, ZERO - 8:ZERO + 9]).all(1) & np.isfinite(mesh[:, ZERO - 14:ZERO + 15]).all(1)
    f = np.where(np.isfinite(fine), fine, np.nanmedian(fine, 1, keepdims=True)) if ok.any() else np.zeros_like(fine)
    # From the middle out: where it is no longer steep. (Two steps of the grid at a time.)
    rise = np.abs(f[:, 2:] - f[:, :-2]) / (2 * STEP)
    most = np.maximum(0.7, 0.25 * rise[:, ZERO - 3:ZERO + 2].max(1))[:, None]
    calm = rise < most
    up = np.where(calm[:, ZERO:ZERO + 9].any(1), calm[:, ZERO:ZERO + 9].argmax(1), 99) + 1
    down = np.where(calm[:, ZERO - 10:ZERO - 1].any(1), calm[:, ZERO - 10:ZERO - 1][:, ::-1].argmax(1), 99) + 1
    ok &= (up < 12) & (down < 12)
    up, down = np.minimum(up, 11), np.minimum(down, 11)
    head = np.median(np.stack([f[r, ZERO + up + k] for k in range(4)]), 0)
    foot = np.median(np.stack([f[r, ZERO - down - k] for k in range(4)]), 0)
    high, wide = head - foot, (up + down) * STEP
    # What the app's land is off there by, beyond its own step.
    far = np.arange(8, 14)
    gap_h = np.median(np.stack([mesh[r, np.minimum(ZERO + up + k, len(AWAY) - 1)] - f[r, np.minimum(ZERO + up + k, len(AWAY) - 1)] for k in far]), 0)
    gap_f = np.median(np.stack([mesh[r, np.maximum(ZERO - down - k, 0)] - f[r, np.maximum(ZERO - down - k, 0)] for k in far]), 0)
    gap_h, gap_f = running(gap_h, many(3), median), running(gap_f, many(3), median)
    alike = (np.abs(gap_h) < OTHER) & (np.abs(gap_f) < OTHER)
    isWall = ok & (high >= LOWEST) & (wide <= WIDE[0] + WIDE[1] * high)
    told = dict(high=high, wide=wide, ok=ok, alike=alike, gap_h=gap_h, gap_f=gap_f, foot=foot, head=head)
    isWall &= alike
    # How far the app's land is wrong: until it is as low as the foot, and as high as the head.
    # (a kerb or a parapet on the edge is not how high the land behind it is, nor a ditch at the foot how low the bed: the one that moves less)
    level = np.maximum(foot, np.median(np.stack([f[r, ZERO - down - k] for k in range(4, 12)]), 0)) + np.clip(gap_f, -OTHER, OTHER)
    top = np.minimum(head, np.median(np.stack([f[r, ZERO + up + k] for k in range(4, 12)]), 0)) + np.clip(gap_h, -OTHER, OTHER)
    low, tall = np.maximum(f[:, ZERO::-1] + np.clip(gap_f, -OTHER, OTHER)[:, None], level[:, None]), np.minimum(f[:, ZERO:] + np.clip(gap_h, -OTHER, OTHER)[:, None], top[:, None])
    bad = mesh[:, ZERO::-1] > np.where(np.arange(ZERO + 1)[None] < down[:, None], level[:, None], low) + 0.15
    good = np.stack([~bad[:, k] & ~bad[:, k + 1] for k in range(1, 27)], 1)
    before = np.where(good.any(1), good.argmax(1) + 1, 99) * STEP
    bad = mesh[:, ZERO:] < np.where(np.arange(ZERO + 1)[None] < up[:, None], top[:, None], tall) - 0.15
    good = np.stack([~bad[:, k] & ~bad[:, k + 1] for k in range(1, 27)], 1)
    behind = np.where(good.any(1), good.argmax(1) + 1, 99) * STEP
    # Where the app's land passes half the wall's height: a wall that goes to and fro there is torn.
    over = mesh >= (level + (top - level) / 2)[:, None]
    told.update(before=before, behind=behind, half=np.where(over[:, ZERO - 14:ZERO + 15].any(1), over[:, ZERO - 14:ZERO + 15].argmax(1) - 14, 14) * STEP)
    isWall &= top - level >= LOWEST
    return isWall, level, top - level, before, behind, told


def walls(isWall, level, high, before, behind, wide, other, s):
    """Runs of stations that are one wall."""
    step = s[1] - s[0]
    many = lambda m: max(1, int(round(m / step)))
    isWall = running(isWall.astype(float), many(1), median) > 0.5
    runs = groups(isWall)
    for (a, b), (c, d) in zip(runs, runs[1:]):
        if (c - b + 1) * step > 4: continue
        h, g = np.median(high[max(a, b - 4):b]), np.median(high[c:min(d, c + 4)])
        l, m = np.median(level[max(a, b - 4):b]), np.median(level[c:min(d, c + 4)])
        if abs(h - g) > 0.5 or abs(l - m) > 0.4: continue
        isWall[b:c] = True
        t = np.arange(b, c)
        high[b:c], level[b:c] = np.interp(t, [b - 1, c], [h, g]), np.interp(t, [b - 1, c], [l, m])
        before[b:c], behind[b:c] = max(before[b - 1], before[c]), max(behind[b - 1], behind[c])
    out = []
    for a, b in groups(isWall):
        if (b - 1 - a) * step < LONG: continue
        h, l = high[a:b], level[a:b]
        if np.median(h) < MIDDLE or running(h, many(2), median).max() < HIGHEST: continue
        if np.median(wide[a:b] - LEAN[1] * h) > LEAN[0] or np.median(other[a:b]) > USUAL: continue
        h, l = (running(running(v, many(2), median), many(1), np.mean) for v in (h, l))
        # (one width for the whole of it: only what is too high before it and too low behind it is put right, so more than is needed does no harm)
        w, d = (np.full(b - a, np.percentile(np.minimum(v[a:b], most), 95) + more) for v, most, more in ((before, BEFORE, 0.5), (behind, BEHIND, 1.0)))
        # (where more than that is wrong it is another land)
        lost = (before[a:b] > BEFORE) | (behind[a:b] > BEHIND)
        if lost.mean() > 0.3: continue
        out.append(dict(a=a, b=b, level=l, high=h, land=np.clip(d, 1.0, BEHIND), water=np.clip(w, 0.5, BEFORE)))
    return out


def along(line, fine, mesh, without=None):
    """The walls on one line (LV95, the land on its right) as `shore_walls.along` gives them. `fine`, `mesh`: ask how high the land is at places; `without`: which stations are none, for another reason."""
    p, go, s, isRing = stations(line, 0.5)
    q = (p[:, None] + go[:, None] * AWAY[None, :, None]).reshape(-1, 2)
    isWall, level, high, before, behind, told = look(fine(q).reshape(len(p), -1), mesh(q).reshape(len(p), -1), s)
    told["p"] = p
    if without is not None:
        no = without(p, go, level, high)
        told["no"] = no
        isWall &= ~no
    at, out = np.concatenate([[0], np.cumsum(np.hypot(*np.diff(line, axis=0).T))]), []
    for r in walls(isWall, level, high, before, behind, told["wide"], np.maximum(np.abs(told["gap_h"]), np.abs(told["gap_f"])), s):
        i = np.arange(r["a"], r["b"])
        a, b = s[i[0]], s[i[-1]]
        own = at[(at > a + 0.3) & (at < b - 0.3)]
        v = np.column_stack([r[k] for k in ("level", "high", "land", "water")])
        t = np.unique(np.concatenate([[a, b], own, s[i][few(s[i], v, ENOUGH)]]))
        place = np.column_stack([np.interp(t, at, line[:, k]) for k in (0, 1)])
        value = np.column_stack([np.interp(t, s[i], v[:, k]) for k in range(4)])
        keep = np.zeros(len(t), bool)
        keep[few(t, value, ENOUGH)] = True
        keep[straight(place, ASIDE)] = True
        k = np.flatnonzero(keep)
        # (the line is the wall's middle, and its foot half a face before that)
        side = np.column_stack([np.interp(t[k], s, go[:, j]) for j in (0, 1)])
        side /= np.maximum(1e-9, np.hypot(*side.T))[:, None]
        half = told["half"][i]
        out.append(dict(at=place[k] - side * shore_walls.RAMP / 2, value=value[k], isClosed=False, long=b - a, stations=(r["a"], r["b"]), torn=float(np.sqrt(np.mean((half - np.median(half)) ** 2))), aside=float(np.median(half))))
    return out, told


def turned(line, h, e0, n0):
    """The line so that the higher side is on its right."""
    p, go, s, _ = stations(line, 1.0)
    d = grid(h, e0, n0, p + go) - grid(h, e0, n0, p - go)
    return line if np.nanmedian(d) > 0 else line[::-1]
