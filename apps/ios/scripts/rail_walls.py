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
# Metres: how high a wall is at least where it goes on, somewhere, and in the middle; how long a piece of it is; how wide its step may be, and how much more for each metre it is high: at any place, and in the middle of it (a slope is wider).
LOWEST, HIGHEST, MIDDLE, PIECE = 0.45, 1.6, 1.2, 6
WIDE, LEAN = (1.5, 0.55), (1.3, 0.35)
# Metres the app's land may be otherwise than the newer one, further off than its own ragged step reaches, at any place and in a wall's middle: more, and something was built there since.
OTHER, USUAL = 0.7, 0.4
# Metres land is put right at most, before the wall and behind it.
BEFORE, BEHIND = 5.0, 4.0
# Metres: a wall ends where it is lower than the first; a leg at its end shorter than the second, that turns by more than so much (radians), is not of it; so far apart are two pieces of one wall at most.
LEAST, STUB, TURN, GAP = 0.5, 10, math.radians(28), 15
# Metres to both sides over which a wall's line is evened out, and how far that may take it from where it was: further, and it is a corner.
EVEN, CORNER = 8.0, 0.8
# Metres the file may be off: foot, height, how far the land is put right before and behind; and beside its place.
ENOUGH, ASIDE = (0.2, 0.3, 1.0, 1.0), 0.15


def grid(a, e0, n0, q):
    return ndimage.map_coordinates(
        a, [(q[:, 1] - n0) / 0.5 - 0.5, (q[:, 0] - e0) / 0.5 - 0.5], order=1, mode="constant", cval=np.nan
    )


def look(fine, mesh, s):
    """For each station whether a wall stands there, how high its foot and its head are on the app's land, and how far that is put right. `fine`, `mesh`: heights at `AWAY`."""
    n, r = len(fine), np.arange(len(fine))
    many = lambda m: max(1, int(round(m / (s[1] - s[0]))))
    ok = np.isfinite(fine[:, ZERO - 8 : ZERO + 9]).all(1) & np.isfinite(mesh[:, ZERO - 14 : ZERO + 15]).all(1)
    f = np.where(np.isfinite(fine), fine, np.nanmedian(fine, 1, keepdims=True)) if ok.any() else np.zeros_like(fine)
    # From the middle out: where it is no longer steep. (Two steps of the grid at a time.)
    rise = np.abs(f[:, 2:] - f[:, :-2]) / (2 * STEP)
    most = np.maximum(0.7, 0.25 * rise[:, ZERO - 3 : ZERO + 2].max(1))[:, None]
    calm = rise < most
    up = np.where(calm[:, ZERO : ZERO + 9].any(1), calm[:, ZERO : ZERO + 9].argmax(1), 99) + 1
    down = np.where(calm[:, ZERO - 10 : ZERO - 1].any(1), calm[:, ZERO - 10 : ZERO - 1][:, ::-1].argmax(1), 99) + 1
    ok &= (up < 12) & (down < 12)
    up, down = np.minimum(up, 11), np.minimum(down, 11)
    head = np.median(np.stack([f[r, ZERO + up + k] for k in range(4)]), 0)
    foot = np.median(np.stack([f[r, ZERO - down - k] for k in range(4)]), 0)
    high, wide = head - foot, (up + down) * STEP
    # What the app's land is off there by, beyond its own step.
    far = np.arange(8, 14)
    gap_h = np.median(
        np.stack(
            [
                mesh[r, np.minimum(ZERO + up + k, len(AWAY) - 1)] - f[r, np.minimum(ZERO + up + k, len(AWAY) - 1)]
                for k in far
            ]
        ),
        0,
    )
    gap_f = np.median(
        np.stack([mesh[r, np.maximum(ZERO - down - k, 0)] - f[r, np.maximum(ZERO - down - k, 0)] for k in far]), 0
    )
    gap_h, gap_f = running(gap_h, many(3), median), running(gap_f, many(3), median)
    alike = (np.abs(gap_h) < OTHER) & (np.abs(gap_f) < OTHER)
    isWall = ok & (high >= LOWEST) & (wide <= WIDE[0] + WIDE[1] * high)
    told = dict(high=high, wide=wide, ok=ok, alike=alike, gap_h=gap_h, gap_f=gap_f, foot=foot, head=head)
    isWall &= alike
    # How far the app's land is wrong: until it is as low as the foot, and as high as the head.
    # (a kerb or a parapet on the edge is not how high the land behind it is, nor a ditch at the foot how low the bed: the one that moves less)
    level = np.maximum(foot, np.median(np.stack([f[r, ZERO - down - k] for k in range(4, 12)]), 0)) + np.clip(
        gap_f, -OTHER, OTHER
    )
    top = np.minimum(head, np.median(np.stack([f[r, ZERO + up + k] for k in range(4, 12)]), 0)) + np.clip(
        gap_h, -OTHER, OTHER
    )
    low, tall = (
        np.maximum(f[:, ZERO::-1] + np.clip(gap_f, -OTHER, OTHER)[:, None], level[:, None]),
        np.minimum(f[:, ZERO:] + np.clip(gap_h, -OTHER, OTHER)[:, None], top[:, None]),
    )
    bad = mesh[:, ZERO::-1] > np.where(np.arange(ZERO + 1)[None] < down[:, None], level[:, None], low) + 0.15
    good = np.stack([~bad[:, k] & ~bad[:, k + 1] for k in range(1, 27)], 1)
    before = np.where(good.any(1), good.argmax(1) + 1, 99) * STEP
    bad = mesh[:, ZERO:] < np.where(np.arange(ZERO + 1)[None] < up[:, None], top[:, None], tall) - 0.15
    good = np.stack([~bad[:, k] & ~bad[:, k + 1] for k in range(1, 27)], 1)
    behind = np.where(good.any(1), good.argmax(1) + 1, 99) * STEP
    # Where the app's land passes half the wall's height: a wall that goes to and fro there is torn.
    over = mesh >= (level + (top - level) / 2)[:, None]
    told.update(
        before=before,
        behind=behind,
        half=np.where(over[:, ZERO - 14 : ZERO + 15].any(1), over[:, ZERO - 14 : ZERO + 15].argmax(1) - 14, 14) * STEP,
    )
    isWall &= top - level >= LOWEST
    return isWall, level, top - level, before, behind, told


def walls(isWall, level, high, before, behind, wide, other, s):
    """Runs of stations that are one wall."""
    step = s[1] - s[0]
    many = lambda m: max(1, int(round(m / step)))
    isWall = running(isWall.astype(float), many(1), median) > 0.5
    runs = groups(isWall)
    for (a, b), (c, d) in zip(runs, runs[1:]):
        if (c - b + 1) * step > 4:
            continue
        h, g = np.median(high[max(a, b - 4) : b]), np.median(high[c : min(d, c + 4)])
        l, m = np.median(level[max(a, b - 4) : b]), np.median(level[c : min(d, c + 4)])
        if abs(h - g) > 0.5 or abs(l - m) > 0.4:
            continue
        isWall[b:c] = True
        t = np.arange(b, c)
        high[b:c], level[b:c] = np.interp(t, [b - 1, c], [h, g]), np.interp(t, [b - 1, c], [l, m])
        before[b:c], behind[b:c] = max(before[b - 1], before[c]), max(behind[b - 1], behind[c])
    out = []
    for a, b in groups(isWall):
        if (b - 1 - a) * step < PIECE:
            continue
        h, l = high[a:b], level[a:b]
        if np.median(h) < MIDDLE or running(h, many(2), median).max() < HIGHEST:
            continue
        if np.median(wide[a:b] - LEAN[1] * h) > LEAN[0] or np.median(other[a:b]) > USUAL:
            continue
        h, l = (running(running(v, many(2), median), many(1), np.mean) for v in (h, l))
        # (where more than that is wrong it is another land)
        if ((before[a:b] > BEFORE) | (behind[a:b] > BEHIND)).mean() > 0.3:
            continue
        out.append(
            dict(
                a=a,
                b=b,
                level=l,
                high=h,
                wide=wide[a:b],
                behind=np.minimum(behind[a:b], BEHIND),
                before=np.minimum(before[a:b], BEFORE),
            )
        )
    return out


def along(line, fine, mesh, without):
    """The pieces of wall on one line (LV95, the land on its right): for each station of them where it is, how high its foot is and its head above that, and how far the app's land is wrong before and behind it.
    `fine`, `mesh`: ask how high the land is at places; `without`: which stations are none, for another reason."""
    p, go, s, _ = stations(line, 0.5)
    q = (p[:, None] + go[:, None] * AWAY[None, :, None]).reshape(-1, 2)
    isWall, level, high, before, behind, told = look(fine(q).reshape(len(p), -1), mesh(q).reshape(len(p), -1), s)
    isWall &= ~without(p, go, level, high)
    at, out = np.concatenate([[0], np.cumsum(np.hypot(*np.diff(line, axis=0).T))]), []
    for r in walls(
        isWall, level, high, before, behind, told["wide"], np.maximum(np.abs(told["gap_h"]), np.abs(told["gap_f"])), s
    ):
        i = np.arange(r["a"], r["b"])
        # (its corners are where the line has them)
        t = np.unique(np.concatenate([s[i], at[(at > s[i[0]] + 0.05) & (at < s[i[-1]] - 0.05)]]))
        out.append(
            dict(
                p=np.column_stack([np.interp(t, at, line[:, k]) for k in (0, 1)]),
                **{k: np.interp(t, s[i], r[k]) for k in ("level", "high", "wide", "before", "behind")},
            )
        )
    return out


def part(r, on):
    return {k: v[on] for k, v in r.items()}


def far(p):
    """How far along a line its places are."""
    return np.concatenate([[0], np.cumsum(np.hypot(*np.diff(p, axis=0).T))])


def ways(p):
    """The way to the land at each place of a line."""
    s, at = far(p), lambda v, s: np.column_stack([np.interp(v, s, p[:, k]) for k in (0, 1)])
    go = at(np.minimum(s + 0.5, s[-1]), s) - at(np.maximum(s - 0.5, 0), s)
    go /= np.maximum(1e-9, np.hypot(*go.T))[:, None]
    return np.column_stack([go[:, 1], -go[:, 0]])


def rough(p):
    """How far a line goes to and fro round each of its places: metres from the straight one through 8 m of it, in the middle."""
    s = far(p)
    t = np.arange(0, s[-1], 0.5)
    q = np.column_stack([np.interp(t, s, p[:, k]) for k in (0, 1)])
    if len(q) < 17:
        return np.zeros(len(p))
    w = np.lib.stride_tricks.sliding_window_view(q, 17, axis=0).transpose(0, 2, 1)
    w = w - w.mean(1, keepdims=True)
    side = np.linalg.svd(w, full_matrices=False)[2][:, 1]
    return np.interp(s, t[8 : len(w) + 8], np.abs(np.einsum("nij,nj->ni", w, side)).mean(1))


def even(p, held=None):
    """A line without its small steps to the side: each place is where the line is in the middle of `EVEN` metres before and after it. Its ends, its corners and what is `held` stay."""
    s = far(p)
    t = np.linspace(0, s[-1], max(3, int(math.ceil(s[-1] / 0.25)) + 1))
    at = np.column_stack([np.interp(t, s, p[:, k]) for k in (0, 1)])
    sums = np.concatenate([np.zeros((1, 2)), np.cumsum((at[1:] + at[:-1]) / 2 * np.diff(t)[:, None], axis=0)])
    upTo = lambda v: np.column_stack([np.interp(v, t, sums[:, k]) for k in (0, 1)])
    r = np.minimum(EVEN, np.minimum(s, s[-1] - s))
    q = np.where(r[:, None] > 0.01, (upTo(s + r) - upTo(s - r)) / np.maximum(2 * r, 0.02)[:, None], p)
    stays = np.hypot(*(q - p).T) > CORNER
    if held is not None:
        stays |= held
    if stays.any():
        q = p + (q - p) * np.clip((np.abs(s[:, None] - s[stays]).min(1) - EVEN / 2) / EVEN, 0, 1)[:, None]
    return q


def split(r, on):
    """What of a piece is left where `on` is false."""
    return [q for a, b in groups(on) if b - a > 2 and far((q := part(r, slice(a, b)))["p"])[-1] >= PIECE]


def ended(r):
    """A piece without what it has at its ends of the slope it runs into: where the step is hardly one any more, and where its line turns up the slope (a stub, that was curled in the picture). A leg as long as `STUB` is a wall round a corner."""
    for _ in range(2):
        for _ in range(3):
            s = far(r["p"])
            low = int((r["high"] >= LEAST).argmax())
            if s[-1] - s[low] > STUB + 6:
                at = lambda v: np.column_stack([np.interp(v, s, r["p"][:, k]) for k in (0, 1)])
                to = lambda v: (lambda d: np.arctan2(d[:, 1], d[:, 0]))(at(v + 2) - at(v))
                own = np.arange(s[low], s[low] + STUB, 0.5)
                off = np.abs((to(own) - to(np.array([s[low] + STUB + 2]))[0] + math.pi) % (2 * math.pi) - math.pi)
                if (off > TURN).any():
                    low = max(low, int(np.searchsorted(s, own[np.flatnonzero(off > TURN)[-1]] + 1.5)))
            if not low:
                break
            r = part(r, slice(low, None))
            if len(r["p"]) < 4:
                return None
        r = part(r, slice(None, None, -1))
    return r if far(r["p"])[-1] >= PIECE else None


def joined(pieces, sound):
    """Pieces that are one wall are one: where the second begins less than `GAP` from the first's end, straight on, and as high. `sound`: whether the land between them has that step, too: asked with places, ways to the land, foot and height."""

    def end(r, last):
        s = far(r["p"])
        on = s >= s[-1] - 8 if last else s <= 8
        a, b = (
            np.array([np.interp(v, s, r["p"][:, k]) for k in (0, 1)])
            for v in ((max(0, s[-1] - 5), s[-1]) if last else (0, min(s[-1], 5)))
        )
        return (
            (b if last else a),
            (b - a) / max(1e-9, math.hypot(*(b - a))),
            np.median(r["high"][on]),
            np.median(r["level"][s >= s[-1] - 3 if last else s <= 3]),
        )

    begins, ends = [end(r, False) for r in pieces], [end(r, True) for r in pieces]
    some = []
    for i, (p, d, h, l) in enumerate(ends):
        for j, (q, e, g, m) in enumerate(begins):
            v = q - p
            long = math.hypot(*v)
            if (
                i == j
                or long > GAP
                or abs(h - g) > max(0.5, 0.25 * min(h, g))
                or abs(l - m) > 0.4 + 0.08 * long
                or d @ e < math.cos(TURN)
            ):
                continue
            if long > 1 and min(v @ d, v @ e) < math.cos(TURN) * long:
                continue
            some.append((long, i, j))
    after, before, between = {}, {}, {}
    for long, i, j in sorted(some):
        if i in after or j in before:
            continue
        # (nor round to where it began)
        k = j
        while k in after:
            k = after[k]
        if k == i:
            continue
        a, b = pieces[i], pieces[j]
        n = max(2, int(math.ceil(long / 0.5)) + 1)
        t = np.linspace(0, 1, n)[1:-1]
        gap = dict(
            p=a["p"][-1] + (b["p"][0] - a["p"][-1]) * t[:, None],
            level=ends[i][3] + (begins[j][3] - ends[i][3]) * t,
            high=ends[i][2] + (begins[j][2] - ends[i][2]) * t,
            before=np.full(len(t), max(a["before"].max(), b["before"].max())),
            behind=np.full(len(t), max(a["behind"].max(), b["behind"].max())),
        )
        # (straight as it is, a gap is not rough)
        gap |= {k: np.full(len(t), 0 if k == "rough" else v[-1]) for k, v in a.items() if k not in gap}
        if len(t) and long > 1:
            u = (b["p"][0] - a["p"][-1]) / long
            if not sound(gap["p"], np.tile([u[1], -u[0]], (len(t), 1)), gap["level"], gap["high"]):
                continue
        after[i], before[j], between[i] = j, i, gap
    out = []
    for i in range(len(pieces)):
        if i in before:
            continue
        all_, k = [pieces[i]], i
        while k in after:
            # (its last two metres are as low as the gap was)
            a, b = all_[-1], pieces[after[k]]
            for r, h, on in (
                (a, ends[k][2], far(a["p"])[-1] - far(a["p"]) < 2),
                (b, begins[after[k]][2], far(b["p"]) < 2),
            ):
                r["high"] = np.where(on, np.maximum(r["high"], h), r["high"])
            all_ += [between[k], b]
            k = after[k]
        out.append({k: np.concatenate([r[k] for r in all_]) for k in pieces[i]})
    return out


def thinned(r):
    """A wall as the file has it: only the places it needs. (The line is the wall's middle, and its foot half a face before that.)"""
    p, s = r["p"], far(r["p"])
    # (one width for the whole of it: only what is too high before it and too low behind it is put right, so more than is needed does no harm)
    wide = [
        np.clip(np.percentile(r[k], 95) + more, least, most)
        for k, more, least, most in (("behind", 1.0, 1.0, BEHIND), ("before", 0.5, 0.5, 6.0))
    ]
    v = np.column_stack([r["level"], r["high"], *(np.full(len(p), w) for w in wide)])
    keep = np.zeros(len(p), bool)
    keep[few(s, v, ENOUGH)] = True
    keep[straight(p, ASIDE)] = True
    return dict(at=(p - ways(p) * shore_walls.RAMP / 2)[keep], value=v[keep], isClosed=False)


def turned(line, h, e0, n0):
    """The line so that the higher side is on its right."""
    p, go, s, _ = stations(line, 1.0)
    d = grid(h, e0, n0, p + go) - grid(h, e0, n0, p - go)
    return line if np.nanmedian(d) > 0 else line[::-1]
