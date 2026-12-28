"""Where a shore is a wall: how high the water and the land behind it are along the painted line, out of swisstopo's land as the app draws it. Its mesh knows a quay only as a row of teeth, up to some metres before or behind that line."""

import math
import numpy as np
from shapely import contains_xy

# Metres from the line, to the land and (less than nothing) to the water, at which the land is looked at.
STEP = 0.25
AWAY = np.arange(-24, 33) * STEP
ZERO = 24
# Metres: a wall is at least so high, one stands at least so far along the shore, and the land may be put right so far from the line.
LOWEST, SHORTEST, WATERSIDE, LANDSIDE = 0.45, 4.0, 6.0, 4.5

# Metres: a bridge's end more than that below a wall's head goes through it; and how wide a wall's face is in the app (`LandCut.ramp`).
PASS, RAMP = 0.4, 0.25

# Metres: the land so far before a tunnel's wall or a gallery's edge is set right for those (`LandCut.Foot`), and is not the quay's.
FOOT = 3.5

# Metres along the shore: what is much higher than its wall and shorter than that is not of it.
PLATE = 8

# Metres: a wall that goes round a corner for less than that, and nothing for so far behind it, ends at the corner.
HOOK, ALONE = 4, 8

# Metres behind the edge: whether a wood begins there.
BEHIND = 2.5

# Metres over the water: so far it is looked at how wide that is.
WIDEST = 20

# How far the file may be off, metres: from the painted line; the water's level, the wall's height, and how far land and water are put right.
ASIDE, ENOUGH = 0.15, (0.1, 0.2, 1.2, 2.5)


def stations(line, step=1.0):
    """Places along a line, `step` apart, the way to the land there, and how far along they are. The land is on the right."""
    d = np.hypot(*np.diff(line, axis=0).T)
    keep = np.concatenate([[True], d > 1e-3])
    line = line[keep]
    at = np.concatenate([[0], np.cumsum(np.hypot(*np.diff(line, axis=0).T))])
    n = max(2, int(math.ceil(at[-1] / step)) + 1)
    s = np.linspace(0, at[-1], n)
    place = lambda v: np.column_stack([np.interp(v, at, line[:, k]) for k in (0, 1)])
    # (over half a metre before and after, so that it turns with a bend, not at a point of it)
    isRing = math.hypot(*(line[0] - line[-1])) < 1e-6
    if isRing:
        ahead, back = place((s + 0.5) % at[-1]), place((s - 0.5) % at[-1])
    else:
        ahead, back = place(np.minimum(s + 0.5, at[-1])), place(np.maximum(s - 0.5, 0))
    go = ahead - back
    go /= np.maximum(1e-9, np.hypot(*go.T))[:, None]
    return place(s), np.column_stack([go[:, 1], -go[:, 0]]), s, isRing


def running(v, k, f):
    """`f` of each value and the `k` before and after it."""
    if not k:
        return v
    w = np.lib.stride_tricks.sliding_window_view(np.pad(v, k, mode="edge"), 2 * k + 1)
    return f(w, axis=1)


def opened(v, k):
    """The values without what stands up for less than `k` in a row, also at the ends."""
    if len(v) <= k:
        return np.full(len(v), v.min())
    low = np.lib.stride_tricks.sliding_window_view(v, k).min(1)
    return np.lib.stride_tricks.sliding_window_view(np.pad(low, k - 1, constant_values=-np.inf), k).max(1)


def hook(turned):
    """How many stations at a wall's end look another way than the wall some metres before it. `turned`: the way each looks, from the end on."""
    k = min(HOOK, len(turned) - 1)
    off = np.abs(turned[: k + 1] - turned[k])
    return int((off > 0.3).argmin()) if off[0] > 0.6 else 0


def median(w, axis):
    import warnings

    with warnings.catch_warnings():
        warnings.simplefilter("ignore")
        return np.nanmedian(w, axis=axis)


def groups(on):
    e = np.flatnonzero(np.diff(np.concatenate([[False], on, [False]]).astype(int)))
    return list(zip(e[::2], e[1::2]))


def walls(land, wet, s, go, told=None, ends=None, tunnels=None):
    """Runs along one line: which stations, how high the water is there, how high the land right behind the edge, and how far land and water have to be put right.
    `land`: heights for each station (rows) at `AWAY`; `wet`: whether that place is painted as water; `go`: the way to the land there.
    `ends`: of bridges (`beside`); `tunnels`: how far behind the line one stands (`before`)."""
    n, step = len(land), s[1] - s[0]
    many = lambda m: max(1, int(round(m / step)))
    # How far it is over the water, or over the land, to the other shore.
    out = np.where(wet[:, ZERO - 1 :: -1], 0, 1)
    wide = np.where(out.any(1), out.argmax(1), ZERO + 40) * STEP
    out = np.where(wet[:, ZERO + 1 :], 1, 0)
    deep = np.where(out.any(1), out.argmax(1), 1000) * STEP
    # The water's level: what is lowest of it, the same for some metres of the shore. (A crumb of the quay's foot is higher.)
    pool = np.where(wet & (AWAY < -1.2), land, np.nan)
    few = np.isfinite(pool).sum(1) < 4
    with np.errstate(all="ignore"):
        import warnings

        with warnings.catch_warnings():
            warnings.simplefilter("ignore")
            level = np.nanpercentile(pool, 25, axis=1)
    level[few] = np.nan
    level = running(level, many(12), median)
    level = running(level, many(4), median)
    up = land - level[:, None]
    ok = np.isfinite(up[:, ZERO - 8 : ZERO + 24]).all(1)
    up = np.nan_to_num(up, nan=0)
    # From the line on: the first place as high as what comes behind it. (What stands before that lies where water is painted, and goes.)
    first, last = ZERO - 1, ZERO + 14
    more = up[:, first + 4 : last + 5] - up[:, first : last + 1]
    flat = (up[:, first : last + 1] >= LOWEST) & (more <= 0.3) & (more >= -0.6)
    head = first + flat.argmax(1)
    # (two metres behind it stands a higher one: that is it, and what is before that a step or a terrace the map has as water)
    k = np.arange(first, last + 1)
    next_ = (
        flat
        & (k <= ZERO + 10)
        & (up[:, first : last + 1] >= np.maximum(0.8 * up[:, ZERO + 9], up[np.arange(n), head] + 0.4)[:, None])
    )
    head = np.where(next_.any(1) & (head < ZERO + 3), first + next_.argmax(1), head)
    found = flat.any(1) & ok
    r = np.arange(n)
    high = np.median(np.stack([up[r, head + k] for k in (0, 1, 2, 3)]), 0)
    # (its foot: the last place before that hardly over the water; and its edge, which may well be further out than the line)
    before = np.arange(len(AWAY))[None] <= head[:, None]
    low = before & (up <= np.maximum(0.15, 0.2 * high)[:, None])
    foot = len(AWAY) - 1 - low[:, ::-1].argmax(1)
    less = before & (up < 0.8 * high[:, None])
    edge = len(AWAY) - less[:, ::-1].argmax(1)
    steep = np.where(low.any(1), (edge - foot) * STEP, 99)
    # (or a terrace at the water's level or a little over it, which the map has as water, with a wall behind it)
    drop = np.max(
        np.stack([high - up[r, head - k] for k in range(1, 11)], 1)[:, None] * (np.arange(1, 11) <= 6), axis=(1, 2)
    )
    isStep = found & (drop >= np.maximum(0.45, 0.3 * high))
    isLow = low.any(1) & (AWAY[foot] >= -5)
    sound = found & (high >= LOWEST) & (wide > 1) & (deep > 0.7) & (isLow | isStep)
    isWall = sound & (isLow & (steep <= 0.75 + 0.4 * high) & (AWAY[foot] <= 2.5) | isStep & (AWAY[head] <= 1.5))
    steep = np.where(isStep, np.minimum(steep, 1.5), steep)
    # A single metre that is otherwise than its two sides is the mesh's.
    isWall = running(isWall.astype(float), many(1), median) > 0.5
    # Where a quay stands to both sides it goes on, as long as something steep is there that is about as high; and a few steep metres on a bank are none.
    share = running(isWall.astype(float), many(20), np.mean)
    near = running(np.where(isWall, high, np.nan), many(15), median)
    may = sound & (steep <= 1.5 + 0.6 * high) & (share > 0.4) & (np.abs(high - near) < np.maximum(0.4, 0.25 * near))
    isWall |= may & (running(may.astype(float), many(1), median) > 0.5)
    # A gap that is a ladder or a corner, where the way to the land crosses both sides: what is behind it is as high all the way, or it is a way down to the water.
    turned = np.arctan2(go[:, 1], go[:, 0])
    turned = np.unwrap(turned)
    behind = up[:, ZERO + 10 : ZERO + 15].max(1)
    runs = groups(isWall & ok)
    for (a, b), (c, d) in zip(runs, runs[1:]):
        gap, turn = (c - b + 1) * step, abs(turned[c] - turned[b - 1])
        h, g = np.median(high[max(a, b - 4) : b]), np.median(high[c : min(d, c + 4)])
        isEven = abs(h - g) <= 0.5
        if (
            gap > (7 if turn > 0.6 and isEven else 4)
            or not ok[b:c].all()
            or (deep[b:c] < 0.7).any()
            or (wide[b:c] < 1).any()
        ):
            continue
        if (behind[b:c] < 0.6 * min(h, g)).mean() > (0.3 if turn > 0.6 and isEven else 0):
            continue
        isWall[b:c] = True
        # (one is higher than the other: it is a step, not a slope)
        high[b:c] = (
            np.interp(np.arange(b, c), [b - 1, c], [h, g]) if isEven else np.where(np.arange(b, c) * 2 < b + c, h, g)
        )
        foot[b:c] = min(foot[b - 1], foot[c])
        head[b:c] = max(head[b - 1], head[c])
    if told is not None:
        told.update(
            steep=steep,
            up=up,
            level=level,
            head=head,
            foot=foot,
            high=high,
            drop=drop,
            isStep=isStep,
            isLow=isLow,
            isWall=isWall,
            share=share,
            wide=wide,
            deep=deep,
        )
    # How far behind the edge the land is put right: to where it is as high as that, and some more.
    # (a metre at least, so that the head is there to its edge in the coarser tiles, too)
    reach = np.clip(running(AWAY[head], many(1), np.max) + 0.75, 1, LANDSIDE)
    reach = np.maximum(0.5, np.minimum(reach, running(deep, many(1), np.min) / 2))
    # Where a bridge comes to the land lower than the wall is there is a way through that; one that comes higher has an earth of its own behind the wall, which stays.
    # And one that ends before the line, on land the map has as water, keeps that land.
    for i, away, deck in ends or ():
        if away < RAMP:
            isWall[i[up[i, max(0, ZERO + int(round(away / STEP)))] > LOWEST]] = False
        if away < -1.5:
            continue
        top = level[i] + high[i]
        isWall[i[deck < top - PASS]] = False
        i = i[deck > top + PASS]
        reach[i] = np.minimum(reach[i], max(0.5, away - 1))
    if tunnels is not None:
        isWall[tunnels < FOOT + 0.5] = False
        reach = np.minimum(reach, np.maximum(0.5, tunnels - FOOT))
    # A few metres that are much higher than the wall beside them (a house's corner, a bridge's earth) would be a plate that stands alone.
    for a, b in groups(isWall & ok):
        broad = opened(high[a:b], many(PLATE))
        isWall[a:b][high[a:b] > broad + np.maximum(1, 0.4 * broad)] = False
    water = np.maximum(0.5, np.minimum(WATERSIDE, running(wide, many(1), np.min) * 0.6))
    out, far = [], running(isWall.astype(float), many(40), np.mean)
    for a, b in groups(isWall & ok):
        if (b - 1 - a) * step < 25 and far[a:b].max() < 0.45:
            continue
        top = running(running(high[a:b], many(2), median), many(1), np.mean)
        # How much land is raised behind the edge, square metres. It ends where that is little: beside a way down to the water it would be a fin otherwise.
        cost = np.where((AWAY > 0) & (AWAY < reach[a:b, None]), np.maximum(top[:, None] - up[a:b], 0), 0).sum(1) * STEP
        most = np.median(cost) * 1.2 + 0.15
        i, j = 0, b - a
        if a > 0:
            while i < j - 1 and cost[i] > most:
                i += 1
            i += int(cost[i : i + many(2) + 1].argmin())
        if b < n:
            while j > i + 1 and cost[j - 1] > most:
                j -= 1
            j -= int(cost[max(i, j - many(2) - 1) : j][::-1].argmin())
        if a > 0 and not isWall[max(0, a - many(ALONE)) : a].any():
            i += hook(turned[a + i : a + j])
        if b < n and not isWall[b : b + many(ALONE)].any():
            j -= hook(turned[a + i : a + j][::-1])
        if (j - 1 - i) * step < SHORTEST:
            continue
        k = slice(a + i, a + j)
        # (and there it goes back to the land that is there as a point, not as an edge right across that)
        m = np.arange(j - i) * step
        room = np.minimum(m if a + i > 0 else 99, m[::-1] if a + j < n else 99)
        land = np.minimum(reach[k], 0.5 + room * 1.2)
        out.append(dict(a=a + i, b=a + j, level=level[k], high=top[i:j], land=land, water=water[k]))
    return out


def beside(p, go, ends):
    """The bridges' ends that lie on this shore: at which stations, how far behind the line, and how high. `ends`: places in LV95, height and half a width, in rows."""
    out = []
    for x, y, z, half in ends:
        e = np.array([x, y]) - p
        away = (e * go).sum(1)
        i = np.flatnonzero(
            (np.abs(e[:, 0] * go[:, 1] - e[:, 1] * go[:, 0]) < half + 1) & (away > -WATERSIDE) & (away < LANDSIDE + 1)
        )
        if len(i):
            out.append((i, float(away[i].min()), z))
    return out


def before(p, go, tunnels):
    """How far behind the line the walls and edges of tunnels and galleries are, at each station; infinitely far: nowhere. `tunnels`: places on them in LV95, a metre from each other or less."""
    out = np.full(len(p), np.inf)
    for t in tunnels:
        e = t - p
        away = (e * go).sum(1)
        i = (np.abs(e[:, 0] * go[:, 1] - e[:, 1] * go[:, 0]) < 1) & (away > -WATERSIDE)
        out[i] = np.minimum(out[i], away[i])
    return out


def across(p, go, wet):
    """How wide the water is before a wall, metres; `WIDEST`: that or more."""
    away = np.arange(1, WIDEST * 2 + 1) / 2
    dry = ~wet((p[:, None] - go[:, None] * away[None, :, None]).reshape(-1, 2)).reshape(len(p), -1)
    return float(np.median(np.where(dry.any(1), away[dry.argmax(1)], WIDEST)))


def along(line, land, wet, ends=(), tunnels=()):
    """The walls of one shore, each as a line of its own: places in LV95, and for each the water's level, how high the wall is, and how far land and water are put right.
    `land`, `wet`: ask how high the land is at places, and whether they are painted as water; `ends`: of the bridges near it; `tunnels`: places on tunnels' walls near it. And what the stations saw, for the count."""
    p, go, s, isRing = stations(line)
    q = (p[:, None] + go[:, None] * AWAY[None, :, None]).reshape(-1, 2)
    h, w = land(q).reshape(len(p), -1), wet(q).reshape(len(p), -1)
    turn = 0
    if isRing and len(p) > 8:
        # A ring begins where there is no wall, or a quay would have an end in its middle.
        on = np.zeros(len(p) - 1, bool)
        for r in walls(h, w, s, go):
            on[r["a"] : min(r["b"], len(on))] = True
        free = groups(~on)
        if free:
            a, b = max(free, key=lambda g: g[1] - g[0])
            turn = (a + b) // 2
        h, w, go, p = (np.concatenate([np.roll(v[:-1], -turn, 0), v[turn : turn + 1]]) for v in (h, w, go, p))
    told = {}
    out, d = [], np.hypot(*np.diff(line, axis=0).T)
    at = np.concatenate([[0], np.cumsum(d)])
    for r in walls(h, w, s, go, told, beside(p, go, ends), before(p, go, tunnels)):
        i = np.arange(r["a"], r["b"])
        isClosed = isRing and r["a"] == 0 and r["b"] == len(s)
        from_, to = s[i[0]] + s[turn], s[i[-1]] + s[turn]
        # (the line's own corners between its ends, and the ring once more behind itself)
        own = np.concatenate([at, at[1:] + at[-1]]) if isRing else at
        own = own[(own > from_ + 0.01) & (own < to - 0.01)]
        v = np.column_stack([r[k] for k in ("level", "high", "land", "water")])
        t = np.unique(np.concatenate([[from_, to], own, s[i][few(s[i], v, ENOUGH)] + s[turn]]))
        place = np.column_stack(
            [np.interp(np.where(t > at[-1], t - at[-1], t) if isRing else t, at, line[:, k]) for k in (0, 1)]
        )
        value = np.column_stack([np.interp(t - s[turn], s[i], v[:, k]) for k in range(4)])
        keep = np.zeros(len(t), bool)
        keep[few(t, value, ENOUGH)] = True
        keep[straight(place, ASIDE)] = True
        # (two corners nearer than a hand are one)
        k = np.flatnonzero(keep)
        near = np.concatenate([[False], np.hypot(*np.diff(place[k], axis=0).T) < 0.15])
        near[-1] = False
        k = k[~near]
        if len(k) > 1:
            out.append(
                dict(
                    at=place[k],
                    value=value[k],
                    isClosed=isClosed,
                    long=to - from_,
                    edge=p[i],
                    behind=p[i] + go[i] * BEHIND,
                    over=across(p[i[::3]], go[i[::3]], wet),
                    steep=float(np.median(told["steep"][i])),
                )
            )
    return out, told


def few(t, v, most):
    """Which of the values are enough, the ones between them on straight lines to within `most`."""
    keep, todo = {0, len(t) - 1}, [(0, len(t) - 1)]
    most = np.array(most)
    while todo:
        a, b = todo.pop()
        if b - a < 2:
            continue
        f = ((t[a + 1 : b] - t[a]) / max(1e-9, t[b] - t[a]))[:, None]
        off = (np.abs(v[a + 1 : b] - (v[a] * (1 - f) + v[b] * f)) / most).max(1)
        k = int(off.argmax())
        if off[k] > 1:
            keep.add(a + 1 + k)
            todo += [(a, a + 1 + k), (a + 1 + k, b)]
    return np.array(sorted(keep))


def straight(p, most):
    """Which corners a line needs to stay where it is to within `most` metres."""
    keep, todo = {0, len(p) - 1}, [(0, len(p) - 1)]
    while todo:
        a, b = todo.pop()
        if b - a < 2:
            continue
        v, e = p[b] - p[a], p[a + 1 : b] - p[a]
        t = np.clip((e[:, 0] * v[0] + e[:, 1] * v[1]) / max(1e-9, v[0] ** 2 + v[1] ** 2), 0, 1)
        off = np.hypot(*(e - v * t[:, None]).T)
        k = int(off.argmax())
        if off[k] > most:
            keep.add(a + 1 + k)
            todo += [(a, a + 1 + k), (a + 1 + k, b)]
    return np.array(sorted(keep))
