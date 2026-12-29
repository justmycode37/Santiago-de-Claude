"""How a bridge meets the land, for `make-bridges.py`: the way behind its abutment.

The survey ends a bridge at the abutment; behind it the way goes on, on a ramp or a bank which the land's model often lacks, has too low, or some metres too far away. Without that a road or a track dives from the bridge to the land and climbs again, or ends in a wall.
There the way's own line, whose heights are measured as those of the bridge are, says where it goes: a ramp follows it to where the land has come up to it (`ramps`). And a bridge whose first metres lie under the land begins where it comes out (`trimmed`)."""

import collections, json, pathlib, zlib
from concurrent.futures import ThreadPoolExecutor
import numpy as np
from bridge_gaps import (
    APART,
    APART_BESIDE,
    BESIDE,
    LANE,
    MOTORWAY,
    NARROW,
    PATH,
    RAIL,
    ROAD,
    STAIRS,
    STAIRS_WIDE,
    STEEPEST,
    TRAM,
    Decks,
    _heights,
    at,
    doubles,
    go_on,
    open_below,
    rail_kind,
    road_kind,
    run,
)
from swiss_land import surface, things
from swiss_lines import crossings

# Metres an end hangs over the land from which on it gets one: less the app evens out over its last metres, and no one sees it.
FROM = {RAIL: 0.3, NARROW: 0.3, TRAM: 0.3, MOTORWAY: 0.3, ROAD: 0.35, LANE: 0.5, PATH: 1.0}
# It ends where the way is that near to the land; or, if it is never, where it is nearest, if that is no more than half of what it was.
MEETS = 0.12
# Metres it is long at the most; and at the least, or it is a step.
FAR = {RAIL: 160, NARROW: 120, TRAM: 80, MOTORWAY: 160, ROAD: 90, LANE: 60, PATH: 40}
LEAST = 2.0
# One that hangs higher than the app evens out (metres) may be so many times as long: the bank of a new road, which the land's model lacks altogether.
HIGH, LONGER = 1.5, 2.5
# Metres outwards for each metre down: how a bank slopes.
SLOPE = 1.5
# Metres the land may be over an end; and how much of a bridge may be taken away for it, metres and share.
UNDER, AWAY, SHARE = 0.15, 15.0, 0.4
# So far the land may be over a way within its last metre and still be a bank.
MOUTH = 1.5


def trimmed(kinds, lines, joined, ask=surface):
    """Ends that lie under the land are taken back to where the deck comes out of it.
    - Returns: {(line, end): metres}; and `lines` changed"""
    free = [(n, e) for n in range(len(lines)) for e in (0, 1) if not joined[n] >> e & 1 and kinds[n] != STAIRS]
    end = np.array([lines[n][-e] for n, e in free])
    under = ask(end[:, :2]) - end[:, 2] > UNDER
    some = [f for f, u in zip(free, under) if u]
    P = []
    for n, e in some:
        l = lines[n] if not e else lines[n][::-1]
        P.append(at(l, np.arange(0, min(AWAY, SHARE * run(l)[-1]) + 0.01, 0.5)))
    if not P:
        return {}
    p = np.concatenate(P)
    over = np.split(p[:, 2] - ask(p[:, :2]), np.cumsum([len(q) for q in P])[:-1])
    out = {}
    for (n, e), o in zip(some, over):
        out_ = np.flatnonzero(o > -0.05)
        if not len(out_) or not out_[0]:
            continue
        # (at a cliff it is over the land by metres half a metre further on: there the deck begins in its face)
        k = int(out_[0])
        by = k / 2 if o[k] < 0.5 else (k - 1 + min(1, max(0, -o[k - 1] / (o[k] - o[k - 1])))) / 2
        l = lines[n] if not e else lines[n][::-1]
        r = run(l)
        l = np.concatenate([at(l, [by]), l[r > by + 0.2]])
        if len(l) < 2:
            continue
        lines[n], out[n, e] = l if not e else l[::-1], by
    return out


def off_its_way(q, rides, rail, road):
    """How far places (east, north, height) lie beside the nearest road's, or rail's, line that goes along there."""
    from scipy.spatial import cKDTree

    off = np.full(len(q), np.inf)
    for l, these in ((road, ~rides), (rail, rides)):
        k = np.flatnonzero(these)
        if not len(k):
            continue
        a, b, of = l.pieces(_near((l,), q[k])[0], 4.0)
        far, m = cKDTree((a + b) / 2).query(q[k], 6)
        m = np.where(np.isfinite(far), m, 0)
        d = b[m] - a[m]
        t = np.clip(((q[k, None] - a[m]) * d).sum(2) / np.maximum((d * d).sum(2), 1e-9), 0, 1)
        u = (q[k, None] - a[m] - d * t[:, :, None])[:, :, :2]
        # (what an end was led on is beyond its line: only sideways counts; and where the directions of a road are apart each is that far beside the survey's line)
        side = np.abs(u[:, :, 0] * d[:, :, 1] - u[:, :, 1] * d[:, :, 0]) / np.maximum(
            np.hypot(d[:, :, 0], d[:, :, 1]), 1e-9
        )
        apart = (
            np.zeros(m.shape)
            if l is rail
            else np.where(
                l.kinds["RICHTUNGSG"][of[m]] == "Wahr",
                np.array([APART.get(v, 0) for v in l.kinds["OBJEKTART"]])[of[m]],
                0,
            )
        )
        off[k] = np.minimum(side, np.abs(side - apart)).min(1)
    return off


def ways(rail, road, ids, kinds, lines, joined, high, heights, reach=None):
    """The way beyond each free end that hangs more than `high` metres (of its kind) over the land.
    - Returns: [(line, end, metres over the land, the way from the end on, metre by metre, how much that is over the land, for each metre the survey's line it is of)]"""
    where = [{int(v): i for i, v in enumerate(l.t["id"]) if len(l[i]) > 1} for l in (road, rail)]
    rides = np.isin(kinds, (RAIL, NARROW, TRAM))
    free = [
        (n, e)
        for n in range(len(lines))
        if kinds[n] in high
        for e in (0, 1)
        if not joined[n] >> e & 1 and int(ids[n]) in where[int(rides[n])]
    ]
    end = np.array([lines[n][-e] for n, e in free])
    over = end[:, 2] - heights(end, "ends")
    found = []
    for r, l in ((0, road), (1, rail)):
        some = [(f, q, o) for f, q, o in zip(free, end, over) if rides[f[0]] == r and o > high[kinds[f[0]]]]
        far = max(FAR.values()) * LONGER + 40
        on = go_on(l, sorted({where[r][int(ids[n])] for (n, _), _, _ in some}), far)
        for (n, e), q, o in some:
            i = where[r][int(ids[n])]
            way, before, whose = on[i]
            s = run(way)
            m = lines[n] if e else lines[n][::-1]
            back = at(m, [run(m)[-1] - min(8, run(m)[-1] / 2)])[0]
            # Where on the way the end is, and where the bridge comes from.
            j, k = _nearest(way, s, q), _nearest(way, s, back)
            if (
                j is None
                or k is None
                or j[1] > (APART_BESIDE if not r else 3)
                or abs(j[2] - q[2]) > 1.5
                or abs(j[0] - k[0]) < 0.3
            ):
                continue
            to, most = np.sign(j[0] - k[0]), (reach or FAR)[kinds[n]] * (LONGER if o > HIGH and not reach else 1)
            long = min(most, s[-1] - j[0] if to > 0 else j[0])
            if long < LEAST:
                continue
            v = np.arange(0, long + 0.01, 1.0)
            g = j[0] + to * v
            p = at(way, g)
            # (what little the end is beside or over the way goes away along the first metres)
            p += (q - p[0]) * np.clip(1 - v / max(10, 2 * np.hypot(*(q - p[0])[:2])), 0, 1)[:, None]
            x = np.clip(np.searchsorted(s, g, side="right"), 1, len(way) - 1)
            its = np.where(s[x] <= before + 1e-6, whose[x - 1], whose[x])
            found.append((n, e, float(o), p, its, r))
    if not found:
        return []
    p = np.concatenate([f[3] for f in found])
    up = np.split(p[:, 2] - heights(p, "ways"), np.cumsum([len(f[3]) for f in found])[:-1])
    return [(n, e, o, q, u, its, r) for (n, e, o, q, its, r), u in zip(found, up)]


def _nearest(way, s, q):
    """Metres along the way to where it is nearest to a place, how far off that is, and its height."""
    a, d = way[:-1], np.diff(way, axis=0)
    t = np.clip(((q[:2] - a[:, :2]) * d[:, :2]).sum(1) / np.maximum((d[:, :2] ** 2).sum(1), 1e-9), 0, 1)
    p = a + d * t[:, None]
    off = np.hypot(*(p[:, :2] - q[:2]).T) + np.where(np.abs(p[:, 2] - q[2]) > 2, 50, 0)
    k = int(off.argmin())
    return None if off[k] > 40 else (s[k] + t[k] * (s[k + 1] - s[k]), off[k], p[k, 2])


def ends_at(over, first):
    """The metre at which a way has come to the land; None: it does not."""
    low = np.flatnonzero(over[int(LEAST) :] < MEETS)
    if len(low):
        return int(low[0]) + int(LEAST)
    k = int(np.nanargmin(over))
    return k if k >= LEAST and over[k] < min(first / 2, 0.8) else None


def ramps(rail, road, water, ids, kinds, widths, lines, joined, cache, name="ramps"):
    """The ways behind abutments up to where the land has come up to them.
    - Returns: [(id, kind, width, line, "ramp" or "dam")]: a dam has walls where a slope would lie on a road, a track or a house; and why the others have none: {word: number}"""
    kept = pathlib.Path(cache)
    heights = lambda p, what: _heights(p, surface, kept / f"{name}-{what}.npz")
    found, words = ways(rail, road, ids, kinds, lines, joined, FROM, heights), collections.Counter()
    decks = Decks(kinds, lines, ids)
    # What runs below them, more than two metres deeper: there it is a bridge that is missing (`bridge_gaps`), no bank.
    P = np.concatenate([f[3] for f in found])
    a, b, of = (
        np.concatenate([f[3][:-1] for f in found]),
        np.concatenate([f[3][1:] for f in found]),
        np.concatenate([np.full(len(f[3]) - 1, k) for k, f in enumerate(found)]),
    )
    near = _near((road, rail, water), P)
    deep = collections.defaultdict(lambda: np.inf)
    for l, some in zip((road, rail, water), near):
        if not len(some):
            continue
        x = crossings((a, b, of), l.pieces(some))
        for k, _, u, v, z, w, _ in x[(x[:, 4] - x[:, 5] > 2.0)]:
            q = found[int(k)][3]
            deep[int(k)] = min(deep[int(k)], np.hypot(*(q[:, :2] - (u, v)).T).argmin())
    out = []
    for k, (n, e, o, p, u, its, r) in enumerate(found):
        lines_of = (road, rail)[r]
        u = np.nan_to_num(u)
        on = decks.carry(p, bool(r), beside=BESIDE if r else 2.5)
        # (its own bridge is beside its first metres; from there on another deck ends it)
        on[:3] = False
        meets, other = ends_at(u, o), np.flatnonzero(on)
        if len(other) and (meets is None or other[0] <= meets):
            m = int(other[0])
        elif meets is not None:
            m = meets
        else:
            words["it does not come to the land"] += 1
            continue
        # (the land jumps up over it, at a tunnel's mouth: it goes as far as that)
        mouth = max(0, u[m - 1]) / (max(0, u[m - 1]) - u[m]) if meets == m and u[m] < -MOUTH else 1
        if mouth < 1 and m - 1 + mouth < LEAST:
            words["a tunnel's mouth"] += 1
            continue
        if deep[k] <= m:
            words["something goes through below"] += 1
            continue
        if u[: m + 1].max() < FROM[kinds[n]]:
            words["low"] += 1
            continue
        q = p[: m + 1].copy()
        q[m] = q[m - 1] + (q[m] - q[m - 1]) * mouth
        if m < LEAST or _steep(q) > STEEPEST[kinds[n]] + 0.02:
            words["steep"] += 1
            continue
        kind = (
            [(int(kinds[n]), float(widths[n]))] * (m + 1)
            if r
            else [
                (STAIRS, STAIRS_WIDE.get(road.kinds["OBJEKTART"][i], 1.4))
                if road.kinds["KUNSTBAUTE"][i] == "Treppe"
                else road_kind(road, i)
                for i in its[: m + 1]
            ]
        )
        if any(c is None or c[0] == STAIRS for c in kind):
            words["stairs"] += 1
            continue
        # (each line of the survey's is one: its own width, and its own number)
        first = 0
        parts = []
        for j in range(1, m + 1):
            if j == m or its[j] != its[first + 1] and j - first >= 2 and m - j >= 2:
                parts.append(
                    (
                        int(lines_of.t["id"][its[first + 1]]),
                        *kind[min(first + 1, m)],
                        q[first : j + 1],
                        u[first : j + 1],
                    )
                )
                first = j
        out += [(*c, k) for c in parts]
        words["ramp"] += 1
    # Both ends of a gap between two bridges give the same one; and where what the maps have as a tunnel lies on the land below, it is no bank.
    out = _once(out)
    below = open_below(rail, road, [c[3] for c in out]) if out else ()
    twice = {
        n - len(lines)
        for n, _, _ in doubles(
            [*kinds, *(c[1] for c in out)],
            [*widths, *(c[2] for c in out)],
            [*lines, *(c[3] for c in out)],
            [n >= len(lines) for n in range(len(lines) + len(out))],
        )
    }
    words["lies on a deck already"] += len(twice)
    words["something goes through below"] += int(np.sum(below))
    out = [c for n, c in enumerate(out) if n not in twice and not below[n]]
    steep = {int(v) for v in rail.t["id"][rail.kinds["STANDSEILB"] == "Wahr"]}
    climbs = lambda i, k: k == NARROW and i in steep
    walls = _walls(out, rail, road, kept / f"{name}-houses.json")
    return [
        (i, k, w, _thin(q), "dam" if n in walls and not climbs(i, k) else "ramp")
        for n, (i, k, w, q, _, _) in enumerate(out)
    ], words


def _steep(q, over=2):
    z = q[:, 2]
    return (
        float(np.abs(z[over:] - z[:-over]).max() / over)
        if len(z) > over
        else float(abs(z[-1] - z[0]) / max(len(z) - 1, 1))
    )


def _near(kinds, places, far=12.0):
    """The lines of each kind that come near these places."""
    from scipy.spatial import cKDTree

    cell = lambda p: np.floor(p[:, 0] / 32).astype(np.int64) << 32 | np.floor(p[:, 1] / 32).astype(np.int64)
    c = np.unique(cell(places))
    c = np.unique(np.concatenate([c + (i << 32) + j for i in (-1, 0, 1) for j in (-1, 0, 1)]))
    out = []
    for l in kinds:
        # (a long line without a point near by crosses, too: its box is looked at)
        first, last = l.first[:-1], l.first[1:]
        full = np.flatnonzero(last > first + 1)
        on = np.isin(cell(l.points), c)
        hit = np.zeros(len(first), bool)
        hit[np.repeat(np.arange(len(first)), last - first)[on]] = True
        d = np.hypot(*np.diff(l.points[:, :2], axis=0).T)
        d[last[full[:-1]] - 1] = 0
        long = np.repeat(np.arange(len(first)), last - first)[:-1][d > 32]
        hit[long] = True
        out.append(np.flatnonzero(hit & (last > first + 1)))
    return out


def _once(ramps):
    """Without those that lie on another one of their kind: the two ends of one gap."""
    order, kept, boxes = sorted(range(len(ramps)), key=lambda n: -len(ramps[n][3])), [], collections.defaultdict(list)
    for n in order:
        q = ramps[n][3]
        cells = {(int(x // 50), int(y // 50)) for x, y in q[:, :2]}
        others = {m for c in cells for m in boxes[c]}

        def lies_on(m):
            p = ramps[m][3]
            d = np.hypot(q[:, None, 0] - p[None, :, 0], q[:, None, 1] - p[None, :, 1])
            return ((d < 1.0) & (np.abs(q[:, None, 2] - p[None, :, 2]) < 0.8)).any(1).mean() > 0.6

        if any(lies_on(m) for m in others):
            continue
        kept.append(n)
        for c in cells:
            boxes[c].append(n)
    return [ramps[n] for n in sorted(kept)]


def _walls(ramps, rail, road, name):
    """Which have no room for their slopes: a road or a track at the land, or a house, is nearer than their foot."""
    from scipy.spatial import cKDTree

    out = set()
    if not ramps:
        return out
    P = np.concatenate([r[3] for r in ramps])
    foot = np.concatenate([r[2] / 2 + SLOPE * np.maximum(r[4], 0) for r in ramps])
    of = np.concatenate([np.full(len(r[3]), n) for n, r in enumerate(ramps)])
    for l, half in ((road, 2.0), (rail, 1.6)):
        a, b, _ = l.pieces(_near((l,), P)[0], 3.0)
        m = (a + b) / 2
        tree = cKDTree(m[:, :2])
        for k in np.flatnonzero(foot > np.concatenate([np.full(len(r[3]), r[2] / 2) for r in ramps]) + 1.2):
            if of[k] in out:
                continue
            near = np.array(tree.query_ball_point(P[k, :2], foot[k] + half), int)
            # (lower than it is: what runs at its height is on the same bank)
            if len(near) and (P[k, 2] - m[near, 2] > 0.8).any():
                out.add(int(of[k]))
    # Houses: asked for once, and only where the slope is wider than a verge.
    known = json.loads(name.read_text()) if name.exists() else {}
    asked = {}
    for n, r in enumerate(ramps):
        if n in out or r[4].max() < 1.2:
            continue
        key = f"{r[0]:08X}-{zlib.crc32(r[3].round(1).tobytes()):08x}"
        asked[key] = n

    def has_house(key):
        r = ramps[asked[key]]
        side = _across(r[3]) * (r[2] / 2 + SLOPE * np.maximum(r[4], 0))[:, None]
        ring = np.concatenate([(r[3][:, :2] + side)[::4], (r[3][:, :2] - side)[::-4]])
        return any(what == "house" for what, _ in things(ring))

    new = [k for k in asked if k not in known]
    with ThreadPoolExecutor(4) as p:
        known |= dict(zip(new, p.map(has_house, new)))
    if new:
        name.write_text(json.dumps({k: known[k] for k in asked}))
    return out | {n for k, n in asked.items() if known[k]}


def _across(q):
    d = np.gradient(q[:, :2], axis=0)
    d /= np.maximum(np.hypot(*d.T), 1e-9)[:, None]
    return np.column_stack([d[:, 1], -d[:, 0]])


def _thin(q, side=0.08, high=0.05):
    """The points it needs, within so many metres."""
    keep, stack = {0, len(q) - 1}, [(0, len(q) - 1)]
    while stack:
        i, j = stack.pop()
        if j < i + 2:
            continue
        t = np.linspace(0, 1, j - i + 1)[1:-1, None]
        d = np.abs(q[i + 1 : j] - (q[i] + (q[j] - q[i]) * t))
        e = np.maximum(np.hypot(d[:, 0], d[:, 1]) / side, d[:, 2] / high)
        k = int(e.argmax())
        if e[k] > 1:
            keep.add(i + 1 + k)
            stack += [(i, i + 1 + k), (i + 1 + k, j)]
    return q[sorted(keep)]
