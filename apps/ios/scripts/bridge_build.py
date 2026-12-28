"""What holds each bridge, for `make-bridges.py`: where its piers stand, how thick they are and how they are turned, the feet of its great arch, its pylons.

Known are 27,000 pillars of the cadastral survey (`bridge_sources.py`), some 200 of OpenStreetMap's, and the spans that are published (`bridges-known.json`). Where none is known they are worked out (`worked_out`): at the distances
those that are known have, and never in a road, on a track or in a small river that runs below."""

import collections, math
import numpy as np
from bridge_file import Build, FOOT, PIER, PYLON, Support
from bridge_ends import _near
from bridge_gaps import MOTORWAY, NARROW, PATH, RAIL, ROADS, STAIRS, _heights, run
from swiss_land import land, metres, surface
from swiss_lines import crossings

# A deck that is no higher over the land than this at a place shows no pier there.
LOW = 2.0
# Metres a pillar may stand out from under its deck (a cap, an edge drawn from another survey), and how near to an end it is no longer a pier but the abutment.
OUT, ABUTMENT = 1.0, 1.5
# Metres two decks side by side may differ in height and still be one bridge, and how far their edges may be apart for the piers of the one to stand in line with those of the other.
SAME, IN_LINE = 0.8, 4.0
# What hangs from pylons: every other bridge's towers are piers.
ROPES = ("suspension", "cable-stayed")
# Metres of length from which on a bridge has its piers in the file, or that it has none: a shorter one spans from end to end.
WANTS = 22
# The widest opening of a bridge without an arch or ropes in the country, and a little: the Biaschina viaduct has 160 m.
WIDEST = 170


class Carriers:
    """What stands on supports: the bodies, and the pieces on their own; every metre of them: place and height, direction, metres to the left and right edge, metres along, and which."""

    def __init__(self, given):
        """- Parameter given: [(key, line (east, north, height), left, right)], the edges one number or one for each point"""
        self.keys, P, D, L, R, S, of = [g[0] for g in given], [], [], [], [], [], []
        self.lines, self.long = [g[1] for g in given], np.array([run(g[1])[-1] for g in given])
        for n, (_, line, left, right) in enumerate(given):
            r = run(line)
            s = np.linspace(0, r[-1], max(2, int(math.ceil(r[-1])) + 1))
            p = np.column_stack([np.interp(s, r, line[:, c]) for c in range(3)])
            d = np.gradient(p[:, :2], axis=0)
            P.append(p)
            D.append(d / np.maximum(np.hypot(*d.T), 1e-9)[:, None])
            S.append(s)
            of.append(np.full(len(s), n))
            L.append(np.interp(s, r, np.broadcast_to(left, len(r))))
            R.append(np.interp(s, r, np.broadcast_to(right, len(r))))
        self.p, self.d, self.s, self.of, self.left, self.right = map(np.concatenate, (P, D, S, of, L, R))
        self.first = np.concatenate([[0], np.cumsum([len(s) for s in S])])
        self._tree = None

    @property
    def tree(self):
        from scipy.spatial import cKDTree

        if self._tree is None:
            self._tree = cKDTree(self.p[:, :2])
        return self._tree

    def below(self, places, reach=26.0, out=OUT):
        """Which of them have which places (east, north) under them.
        - Returns: rows of place, carrier, metres along it, metres to its right, height of its deck there"""
        near = self.tree.query_ball_point(places, reach)
        n = np.fromiter(map(len, near), int, len(near))
        if not n.sum():
            return np.zeros((0, 5))
        x, y = np.repeat(np.arange(len(places)), n), np.concatenate([np.asarray(v, int) for v in near if len(v)])
        u = places[x] - self.p[y, :2]
        ahead, beside = (u * self.d[y]).sum(1), u[:, 0] * self.d[y, 1] - u[:, 1] * self.d[y, 0]
        on = (np.abs(ahead) < 0.8) & (beside > -self.left[y] - out) & (beside < self.right[y] + out)
        x, y, ahead, beside = x[on], y[on], ahead[on], beside[on]
        order = np.lexsort([np.hypot(ahead, beside), self.of[y], x])
        x, y, ahead, beside = x[order], y[order], ahead[order], beside[order]
        once = np.r_[True, (np.diff(x) != 0) | (np.diff(self.of[y]) != 0)] if len(x) else np.zeros(0, bool)
        x, y, ahead, beside = x[once], y[once], ahead[once], beside[once]
        return np.column_stack([x, self.of[y], self.s[y] + ahead, beside, self.p[y, 2]])

    def direction(self, n, s):
        return self.d[
            min(
                self.first[n + 1] - 1,
                self.first[n] + int(round(s / max(self.long[n], 1e-6) * (self.first[n + 1] - self.first[n] - 1))),
            )
        ]


def measured(carriers, pillars, supports, goes_on=None, land=surface):
    """The supports that others have measured, each with the lowest deck over it: one that holds the upper one of two does not go through the lower one. Decks side by side at one height have it both, and so has the upper one of
    two if it is much wider across than the lower one: a railway's pier with a walk through it.
    - Parameter goes_on: of each carrier whether another one goes on at its start and at its end: there is no abutment
    - Returns: {number of the carrier: [Support]}"""
    all_ = [(*p, "pier") for p in pillars.tolist()] + list(supports)
    P = np.array([a[:7] for a in all_], float)
    # (a wall across a whole station is under every deck that lies on it, not only under the one over its middle: asked along it, too)
    ask, of = [P[:, :2]], [np.arange(len(P))]
    for part in (-0.45, -0.3, -0.15, 0.15, 0.3, 0.45):
        k = np.flatnonzero(P[:, 4] > 6)
        ask.append(P[k, :2] + P[k, 2:4] * P[k, 4:5] * part)
        of.append(k)
    ask, of = np.concatenate(ask), np.concatenate(of)
    rows = carriers.below(ask)
    place = rows[:, 0].astype(int)
    high = rows[:, 4] - land(ask)[place]
    of_, goes_on = rows[:, 1].astype(int), np.zeros((len(carriers.long), 2), bool) if goes_on is None else goes_on
    inside = ((rows[:, 2] > ABUTMENT) | goes_on[of_, 0]) & (
        (rows[:, 2] < carriers.long[of_] - ABUTMENT) | goes_on[of_, 1]
    )
    rows, place = rows[(high > LOW) & inside], place[(high > LOW) & inside]
    by, out = collections.defaultdict(list), collections.defaultdict(list)
    for q, (_, n, s, beside, z) in zip(place.tolist(), rows.tolist()):
        by[int(of[q])].append((q >= len(P), z, int(n), s, beside))
    for x, here in by.items():
        _, _, ax, ay, a, b, is_round = P[x]
        rows = []
        for is_side, z, n, s, beside in sorted(here):
            if any(r[1] == n for r in rows):
                continue
            k = carriers.first[n] + int(round(s))
            left, right, d = carriers.left[k], carriers.right[k], carriers.direction(n, s)
            # (a point of OpenStreetMap's has no size)
            long, wide, turn = turned(d, ax, ay, a, b) if a else (0.0, 0.0, 0.0)
            if a:
                x_, y_ = P[x, :2] - carriers.p[k, :2]
                beside = x_ * d[1] - y_ * d[0]
            u, v = max(beside - wide / 2, -left), min(beside + wide / 2, right)
            # (a wall whose very edge is under this one, or a column that stands farther out than a cap does, holds another deck)
            if a and v - u < 0.5 and max(-left - beside, beside - right) > (0 if wide > 3 * OUT else OUT):
                continue
            # (whether it lies under this one by half of its width, or of the deck's)
            is_under = v - u >= 0.5 * min(wide, left + right) if wide else -left < beside < right
            if v - u > 0.5 and wide - (v - u) > 1 and max(-left - (beside - wide / 2), beside + wide / 2 - right) > 1:
                beside, across = (u + v) / 2, v - u
            else:
                across = wide
            rows.append(
                (
                    z,
                    n,
                    is_under,
                    is_side,
                    wide,
                    left + right,
                    Support(
                        PYLON if all_[x][7] == "pylon" else PIER,
                        s,
                        beside,
                        long,
                        across,
                        0.0 if is_round else turn,
                        0.0,
                        bool(is_round),
                    ),
                )
            )
        if not rows:
            continue
        # The lowest one it lies under has it; where it lies under none by half, the one whose edge is nearest.
        under = [r for r in rows if r[2]]
        first = min(under, key=lambda r: r[0]) if under else min(rows, key=lambda r: abs(r[6].beside) - r[5] / 2)
        for r in rows:
            z, n, is_under, is_side, wide, across, support = r
            if (
                r is first
                or is_under
                and (abs(z - first[0]) < SAME or z > first[0] and not is_side and wide > first[5] + 2)
            ):
                out[n].append(support)
    return {n: _once(sorted(v, key=lambda s: (s.at, s.beside))) for n, v in out.items()}


def in_line(carriers, has, banks=()):
    """Where the measured piers of one deck are, seen from those that run beside it at its height: the piers of two halves of a bridge stand in line.
    - Returns: {number of the carrier: [metres along it]}"""
    by = collections.defaultdict(lambda: collections.defaultdict(list))
    for n, mine in has.items():
        for at in sorted({round(p.at, 1) for p in mine if p.kind == PIER}):
            k = min(carriers.first[n + 1] - 1, carriers.first[n] + int(round(at)))
            p, d = carriers.p[k], carriers.d[k]
            y = np.asarray(carriers.tree.query_ball_point(p[:2], 24.0))
            u = carriers.p[y, :2] - p[:2]
            ahead, off = u @ d, u[:, 0] * d[1] - u[:, 1] * d[0]
            room = (
                np.where(off > 0, off - carriers.right[k], -off - carriers.left[k])
                - (carriers.left[y] + carriers.right[y]) / 2
            )
            ok = (
                (carriers.of[y] != n)
                & (np.abs(ahead) < 0.8)
                & (np.abs(carriers.d[y] @ d) > 0.95)
                & (np.abs(carriers.p[y, 2] - p[2]) < SAME)
                & (room < IN_LINE)
            )
            for m in set(carriers.of[y[ok]].tolist()) - set(banks):
                s = float(carriers.s[y[ok & (carriers.of[y] == m)]].mean())
                by[m][n].append(s)
    out = {}
    for m, lent in by.items():
        out[m] = []
        # (of two that run beside it, one on either side, and stand on piers of their own the one with more of them)
        for some in sorted(lent.values(), key=len, reverse=True):
            room = 0.7 * float(np.median(np.diff(sorted(out[m])))) if len(out[m]) > 1 else 3.0
            out[m] += [s for s in some if all(abs(s - v) >= room for v in out[m])]
        out[m].sort()
    return out


def _once(mine, near=0.6):
    """Without those that are measured twice, by two surveys or in two parts of one: the larger one stays."""
    out = []
    for p in sorted(mine, key=lambda p: -p.long * p.wide):
        if not any(abs(p.at - q.at) < near and abs(p.beside - q.beside) < near for q in out):
            out.append(p)
    return sorted(out, key=lambda p: (p.at, p.beside))


def turned(d, ax, ay, a, b):
    """A support's thickness along a line of direction `d`, its width across it and its turn, from its longer side (direction, `a` long; `b` the other)."""
    along, across = ax * d[0] + ay * d[1], ax * d[1] - ay * d[0]
    # (the longer side is the one across where it looks that way more than along)
    if abs(across) >= abs(along):
        return b, a, math.atan(along / across) if across else 0.0
    return a, b, -math.atan(across / along)


class Chains:
    """Carriers that go on into each other, for the survey cuts a viaduct where its road changes: a pier stands where the whole of it wants one. Every metre of them, from one end to the other."""

    def __init__(self, c, banks=()):
        from scipy.spatial import cKDTree

        n = len(c.long)
        first, last = c.first[:-1], c.first[1:] - 1
        ends = np.stack([first, last], 1).ravel()
        out = c.d[ends] * np.tile([-1, 1], n)[:, None]
        next_ = np.full(2 * n, -1)
        pairs = cKDTree(c.p[ends, :2]).query_pairs(4.0, output_type="ndarray")
        a, b = pairs.T if len(pairs) else (np.zeros(0, int),) * 2
        ok = (a // 2 != b // 2) & (np.abs(c.p[ends[a], 2] - c.p[ends[b], 2]) < 1.2) & ((out[a] * out[b]).sum(1) < -0.85)
        ok &= ~np.isin(a // 2, list(banks)) & ~np.isin(b // 2, list(banks))
        a, b = a[ok], b[ok]
        for k in np.argsort(np.hypot(*(c.p[ends[a], :2] - c.p[ends[b], :2]).T)):
            if next_[a[k]] < 0 and next_[b[k]] < 0:
                next_[a[k]], next_[b[k]] = b[k], a[k]
        self.c, self.all, self.goes_on, done = c, [], next_.reshape(-1, 2) >= 0, np.zeros(n, bool)
        for start in list(np.flatnonzero((next_[::2] < 0) | (next_[1::2] < 0))) + list(range(n)):
            if done[start]:
                continue
            chain, i, e = [], start, 0 if next_[2 * start] < 0 else 1
            # (`e`: the end it comes in at)
            while not done[i]:
                done[i] = True
                chain.append((i, e == 1))
                to = next_[2 * i + 1 - e]
                if to < 0:
                    break
                i, e = int(to) // 2, int(to) % 2
            self.all.append(chain)

    def stations(self, chain):
        """Its places (indices into the carriers' ones), and metres along it."""
        idx, s, long = [], [], 0.0
        for i, back in chain:
            k = np.arange(self.c.first[i], self.c.first[i + 1])
            idx.append(k[::-1] if back else k)
            s.append(long + (self.c.long[i] - self.c.s[k][::-1] if back else self.c.s[k]))
            long += self.c.long[i]
        return np.concatenate(idx), np.concatenate(s), long


def spread(long, blocked, unwanted, span, furthest=0):
    """Where piers stand on `long` metres: as near to `span` metres from each other as goes, none at a blocked metre.
    - Parameters: blocked, unwanted: for each metre; what costs as much as a span half as long again; furthest: as wide as an opening may be, if it has to be wider than otherwise
    - Returns: metres"""
    n = int(round(long))
    if n < 1.45 * span and not blocked.all() and n < 2 * span:
        return []
    gap = np.arange(n + 1)
    # The longest there may be: over a wide river or a station there is no other way.
    runs = np.diff(np.flatnonzero(np.r_[True, ~blocked[1:n], True]))
    most, least = min(n, int(max(2.2 * span, runs.max(initial=0) + 1, furthest))), max(4, int(0.4 * span))
    cost = (gap / span - 1) ** 2 * np.where(gap < span, 1.6, 1.0)
    best, back = np.full(n + 1, np.inf), np.zeros(n + 1, int)
    best[0] = 0
    more = np.where(unwanted[: n + 1], 0.25, 0.0)
    for j in range(least, n + 1):
        if j < n and blocked[j]:
            continue
        lo, hi = max(0, j - most), j - least + 1
        v = best[lo:hi] + cost[j - hi + 1 : j - lo + 1][::-1]
        k = int(v.argmin())
        best[j], back[j] = v[k] + (more[j] if j < n else 0), lo + k
    # (where what is free lies too near to something else to be used the next one is further than any of them is wide)
    if not np.isfinite(best[n]):
        return spread(long, blocked, unwanted, span, most * 1.4) if most < n else []
    out, j = [], back[n]
    while j > 0:
        out.append(float(j))
        j = back[j]
    return out[::-1]


def usual(kind, structure, high):
    """Metres from pier to pier where nobody has measured them, by how high the bridge is: the middle of the 2,300 whose piers are measured (82 of arches: 18 m under rails and paths, 22 under roads)."""
    if structure == "truss":
        return 45.0
    if structure == "arch":
        return 18.0 if kind in (RAIL, NARROW, PATH, STAIRS) else min(24.0, max(10.0, 8 + 0.6 * high))
    if kind in (PATH, STAIRS):
        return min(40.0, 7 + 1.6 * high)
    if kind in (RAIL, NARROW):
        return min(45.0, 12 + 0.7 * high)
    if kind == MOTORWAY:
        return min(60.0, 14 + 1.4 * high)
    return min(50.0, 14 + 0.9 * high)


def builds(c, kinds, structure, survey, pillars, supports, known, name):
    """What holds each carrier: measured, published, or worked out.
    - Parameters: kinds: of each carrier what runs on it, of a body most of it; structure: words; survey: rails, roads, waters; known: `bridges-known.json`; name: a file for heights
    - Returns: {carrier: Build}, the structures the table knows and nothing else does: {carrier: word}, and those that are one with the next ones, `_wholes`: {carrier: [(carrier, whether it runs the other way)]}; the build of such a one is along all of them"""
    banks = {n for n, s in enumerate(structure) if s in ("dam", "ramp")}
    chains = Chains(c, banks)
    has, out, named = measured(c, pillars, supports, chains.goes_on), {}, {}
    given, rows = published(c, chains, structure, known, has), in_rows(c, chains, known)
    beside = in_line(c, has, banks)
    # What is published goes before what a mapper calls it, or a bridge has the span of a beam and the look of an arch. (Of a long chain only what is no further from its place than it is long.)
    for k, fact in given.items():
        if not fact.get("structure"):
            continue
        idx, s, long = chains.stations(chains.all[k])
        middle, half, before = (
            float(s[np.hypot(*(c.p[idx, :2] - metres(*fact["at"])).T).argmin()]),
            0.6 * fact.get("length", long),
            0.0,
        )
        for j, _ in chains.all[k]:
            if structure[j] != fact["structure"] and before < middle + half and before + c.long[j] > middle - half:
                named[j] = fact["structure"]
            before += c.long[j]
    # Those that are long enough to want a pier, and high enough somewhere to show it.
    some = [
        k
        for k, chain in enumerate(chains.all)
        if chain[0][0] not in banks
        and (
            sum(c.long[i] for i, _ in chain) >= WANTS
            or given.get(k, {}).get("openings", 0) > 1
            or "span" in given.get(k, {})
            or any(i in has or i in beside for i, _ in chain)
        )
    ]
    spots = {k: chains.stations(chains.all[k]) for k in some}
    every = np.concatenate([v[0][::4] for v in spots.values()])
    land_ = _heights(c.p[every], land, name)
    over, at_ = {}, 0
    for k in some:
        idx, s, _ = spots[k]
        m = len(idx[::4])
        over[k] = np.interp(s, s[::4], np.nan_to_num(c.p[idx[::4], 2] - land_[at_ : at_ + m]))
        at_ += m
    # (also where the land is nearer than that: beside a bank a path may run deeper)
    under = Under(
        c, survey, np.concatenate([spots[k][0][over[k] > LOW / 4] for k in some if (over[k] > LOW / 4).any()])
    )
    count, whole = collections.Counter(), {}
    for k in some:
        chain, (idx, s, long), o = chains.all[k], spots[k], over[k]
        mine, lent, before = [], [], 0.0
        for i, back in chain:
            for p in has.get(i, ()):
                # (one a hand before its piece's end stays that piece's: the one before may be narrower)
                on = min(max(p.at, 0.01), c.long[i] - 0.01)
                p = p._replace(at=before + (c.long[i] - on if back else on), beside=-p.beside if back else p.beside)
                # (one where two of them meet is under both, and two walls with a joint between them are one there)
                at_joint = min(p.at - before, before + c.long[i] - p.at) < 1
                if not any(abs(p.at - q.at) < 2 and abs(p.beside - q.beside) < 0.6 and at_joint for q in mine):
                    mine.append(p)
            lent += [before + (c.long[i] - a if back else a) for a in beside.get(i, ())]
            before += c.long[i]
        # (the decks on both sides of it may lend the same one)
        lent.sort()
        lent = [a for n, a in enumerate(lent) if n == 0 or a - lent[n - 1] > 3]
        i = max((i for i, _ in chain), key=lambda i: c.long[i])
        kind, word, fact = kinds[i], next((structure[j] for j, _ in chain if structure[j]), None), given.get(k)
        if fact and fact.get("structure"):
            word = fact["structure"]
        high = float(np.percentile(o, 90))
        if not mine and not lent and not fact and (high < 3 or word in ("arch", *ROPES)):
            continue
        # (a walk through a gorge, with the land's model as high as its walls: it hangs on them)
        if not mine and not lent and not fact and (o < -2).mean() > 0.3:
            for i, _ in chain:
                out[i] = Build(True, False, 0.0, ())
            count["on the wall of a gorge"] += 1
            continue
        blocked, unwanted, slant, sides = under.on(
            idx, s, long, np.concatenate([np.full(c.first[i + 1] - c.first[i], back) for i, back in chain])
        )
        fill = lambda a, b, wide: _stand(a, b, wide, blocked, unwanted, sides)
        span, is_measured = usual(kind, word, high), False
        if word not in ROPES:
            mine = [p._replace(kind=PIER) for p in mine]
        if mine or lent:
            mine = sorted(mine, key=lambda p: p.at)
            many = as_many(fact or {}, _places(mine, long))
            mine, is_measured = _filled(
                mine,
                lent,
                long,
                fill,
                blocked | unwanted,
                span,
                word,
                high,
                o,
                s,
                fact or {},
                _in_a_row(rows[k], mine, long) if k in rows else ([], 0.0, 0.0),
            )
            if word == "arch" and fact and (fact.get("span", 0) > 40 or fact.get("openings") == 1 and "span" in fact):
                mine = _with_feet(mine, fact, many, long, s, o)
            if word == "cable-stayed":
                mine = _with_pylons(mine, long, fact or {})
            count[
                "measured"
                if is_measured
                else "measured in part"
                if any(p.long for p in mine)
                else "in line with the deck beside them"
            ] += 1
        elif k in rows and sum(rows[k]) < long + 4:
            # (nobody has measured one: the row is in the middle of the line, which goes on a little over both its abutments)
            mine = [Support(PIER, float(x)) for x in (long - sum(rows[k])) / 2 + np.cumsum(rows[k])[:-1]]
            count["published spans"] += 1
        elif fact and (fact.get("span") or fact.get("openings", 0) > 1):
            mine = _laid_out(fact, word, long, o, blocked, unwanted, span, kind, fill)
            # (great arches side by side)
            if word == "arch" and fact.get("span", 0) > 40 and (many := as_many(fact, [0.0, long])) > 1:
                mine = _with_feet(mine, fact, many, long, s, o)
            count["published spans"] += 1
        elif word in ("arch", *ROPES):
            continue
        else:
            mine = fill(0, long, span)
            count["worked out"] += 1
        mine = _beside_the_road(mine, blocked, sides, span, long)
        # (a pier that would not be seen is none; low over a river one is seen, where it is known that there are some)
        least = LOW / 2 if fact or any(p.long for p in mine) else LOW
        mine = [
            p for p in mine if p.kind != PIER or np.interp(p.at, s, o) > least and ABUTMENT < p.at < long - ABUTMENT
        ]
        mine = _with_room([p if p.wide or p.turn or p.kind != PIER else p._replace(turn=slant(p.at)) for p in mine])
        before = 0.0
        for part in _wholes(
            chain, c.long, [named.get(j) or structure[j] for j, _ in chain], [p.at for p in mine if p.kind == FOOT]
        ):
            l, (i, back) = sum(c.long[j] for j, _ in part), part[0]
            if len(part) > 1:
                whole[i], back = part, False
            own = [
                p._replace(
                    at=min(l, max(0.0, l - (p.at - before) if back else p.at - before)),
                    beside=-p.beside if back else p.beside,
                )
                for p in mine
                if before <= p.at < before + l or p.at >= long and before + l > long - 0.01
            ]
            out[i] = Build(
                is_measured,
                bool(fact and fact.get("above")),
                min(15.0, fact.get("depth", 0)) if fact else 0.0,
                tuple(sorted(own, key=lambda p: (p.at, p.beside))),
            )
            before += l
    # (one that hangs from ropes is one also where nothing is known of its pylons)
    for chain in chains.all:
        for part in _wholes(chain, c.long, [named.get(j) or structure[j] for j, _ in chain]) if len(chain) > 1 else ():
            if len(part) > 1 and not any(j in whole for j, _ in part):
                whole[part[0][0]] = part
    print(
        f"{len(whole)} bridges with a great arch or ropes are one, though the survey has them in {sum(map(len, whole.values()))} parts"
    )
    print(
        f"what holds {sum(count.values())} bridges: "
        + ", ".join(f"{n} {w}" for w, n in count.most_common())
        + f"; {sum(len(b.supports) for b in out.values())} supports; {len(given)} of the {len(known)} published ones are found"
    )
    return out, named, whole


def _wholes(chain, long, words, feet=()):
    """A chain's carriers in groups: together are those under one great arch, and those side by side that hang from the same ropes; every other one is by itself.
    - Parameters: words: the structure of each; feet: metres along the chain, two for each arch"""
    ends = np.cumsum([0.0] + [long[i] for i, _ in chain])
    one = {n for n in range(1, len(chain)) if words[n] == words[n - 1] and words[n] in ROPES}
    for a, b in zip(feet[::2], feet[1::2]):
        one |= {n for n in range(1, len(chain)) if a < ends[n] < b}
    out = []
    for n, it in enumerate(chain):
        if n in one:
            out[-1].append(it)
        else:
            out.append([it])
    return out


def _with_feet(mine, fact, many, long, s, over):
    """The great arches of a bridge whose piers are measured: of the openings that are as wide as its span is published those where the land is lowest, one or as many as it has, have a foot on either side. Where none is so wide
    piers stand on the arch, too, and the two supports so far from each other where the land is lowest are its feet; those between them stand on it."""
    at_, near = _places(mine, long), 4 + 0.1 * fact["span"]
    pairs = _as_wide_as(at_, fact["span"], lambda a, b: np.interp(np.linspace(a, b, 9), s, over), long)[:many]
    if not pairs:
        pairs = [(a, b) for i, a in enumerate(at_) for b in at_[i + 1 :] if abs(b - a - fact["span"]) < near]
        if not pairs:
            return mine
        pairs = [
            max(
                pairs, key=lambda p: np.interp(np.linspace(*p, 9), s, over).mean() - abs(p[1] - p[0] - fact["span"]) / 2
            )
        ]
    # (its foot is in front of the abutment)
    pairs = [
        (max(a, b - fact["span"]) if a <= 0 < b < long else a, min(b, a + fact["span"]) if 0 < a < long <= b else b)
        for a, b in pairs
    ]
    feet = [x for p in pairs for x in p]
    # (one foot on either side, also where two columns stand there next to each other)
    return sorted(
        [p for p in mine if min(abs(p.at - x) for x in feet) > 1.5]
        + [Support(FOOT, x, high=_foot(fact)) for x in feet],
        key=lambda p: p.at,
    )


def _with_pylons(mine, long, fact):
    """The pylons of a cable-stayed bridge whose piers are measured: those on both sides of the one span that is far wider than every other (of all the wide ones, if it is published how many openings there are), or the only one
    or two it has. Where neither is so nobody knows, and there is none."""
    at_ = _places(mine, long)
    gaps = np.diff(at_)
    if any(p.kind == PYLON for p in mine) or len(at_) < 3:
        return mine
    wide = gaps >= (0.85 if fact.get("openings") == len(gaps) else 1.0) * gaps.max()
    few = len(at_) <= 4
    if not few and (wide.sum() > 1 and not fact.get("openings") or gaps.max() < 1.5 * gaps[~wide].max(initial=0)):
        return mine
    places = at_[1:-1] if few else [a for n, a in enumerate(at_[1:-1]) if wide[n] or wide[n + 1]]
    return [
        p._replace(kind=PYLON, high=0.2 * gaps.max() if len(places) == 2 else 0.0)
        if min(abs(p.at - a) for a in places) < 3
        else p
        for p in mine
    ]


def _places(mine, long, near=3.0):
    """Metres along a bridge at which something holds it, columns side by side as one, with both of its ends."""
    out = [0.0]
    for p in mine:
        if p.at - out[-1] > near:
            out.append(p.at)
    if long - out[-1] < near and len(out) > 1:
        out.pop()
    return out + [long]


def _filled(mine, lent, long, fill, crosses, span, word, high, over, s, fact, row):
    """Those that are measured, and what lacks between them: a survey may have some of them only.
    - Parameters: lent: where the deck beside it has its piers; fill: gives the usual ones between two places, so many metres from each other; crosses: where something runs below, for each metre; high, over, s: metres over the land, most of it and all along; fact: what is published; row: what lacks by the published width of every opening, and where the first and the last of them end (`_in_a_row`)
    - Returns: supports, and whether they are all measured"""
    # (what hangs from ropes spans as far as it does)
    if word in ROPES and mine and not fact.get("openings") and not fact.get("span"):
        return mine, True
    own, more = bool(mine), row[0]
    at_ = sorted(_places(mine, long) + more)
    # (every opening is published from the first to the last of a row)
    is_known = lambda a, b: row[1] - 1 < a and b < row[2] + 1
    n, wide, many = fact.get("openings", 0), fact.get("span", 0), as_many(fact, at_)
    openings = lambda: list(zip(at_, at_[1:]))
    was = openings()
    deep = lambda a, b: np.interp(np.linspace(a, b, 9), s, over)
    # Those as wide as is published, where the land is lowest. If none is, one lies in the opening that is wider still: an arch over the lowest land there, what hangs from ropes at its pylon, a beam at a pier that is known.
    main = _as_wide_as(at_, wide, deep, long)[:many] if wide else []
    a, b = max(openings(), key=lambda p: p[1] - p[0])
    if own and wide > (40 if word in ("arch", *ROPES) else 0) and b - a > as_wide(wide):
        # (one that is narrower, or at an abutment, is not the widest as long as there is room for that elsewhere)
        if len(main) < many or not any(p[0] > 0 and p[1] < long and p[1] - p[0] > 0.95 * wide - 2 for p in main):
            at_pier = [x for x, end in ((a, a), (b - wide, b)) if 0 < end < long]
            starts = np.arange(a, b - wide + 0.5) if word == "arch" else at_pier
            x = float(starts[np.argmax([deep(x, x + wide).mean() for x in starts])])
            # (an arch, too, has its foot where a pier is known, if the land is nearly as low there)
            x = next((y for y in at_pier if deep(y, y + wide).mean() > 0.85 * deep(x, x + wide).mean()), x)
            # (unless piers stand on the arch where the land is lower still)
            if word != "arch" or not any(
                abs(v - u - wide) < 4 + 0.1 * wide and deep(u, v).mean() > deep(x, x + wide).mean()
                for u in at_
                for v in at_
            ):
                some = [y for y in (x, x + wide) if min(abs(y - z) for z in at_) > 5]
                more, at_ = more + some, sorted(at_ + some)
                main = [p for p in openings() if p[0] < x + wide / 2 < p[1] or many > 1 and p in main]
    # As many as are published: the widest of the others is two or more.
    mean = (long - wide) / (n - 1) if wide and many == 1 and n > 1 else 0.0
    while own and 1 < len(at_) - 1 < n and long < 1.3 * fact.get("length", long):
        rest = [p for p in openings() if not mean or p not in main]
        if not rest:
            break
        a, b = max(rest, key=lambda p: p[1] - p[0])
        parts = min(
            math.ceil((b - a) / (1.1 * wide))
            if wide and not mean
            else int(round((b - a) / (mean or np.median(np.diff(at_))))),
            n - len(at_) + 2,
        )
        if parts < 2 or word == "arch" and b - a > 60 and not wide and b - a <= 6 * deep(a, b).max():
            break
        some = [a + (b - a) * i / parts for i in range(1, parts)]
        more, at_ = more + some, sorted(at_ + some)
    # (how wide the one great arch is says nothing of the others)
    is_one = many == 1 and word == "arch" and wide > 40
    most, middle = widest(
        [b - a for a, b in was if not is_one or (a, b) not in main], span, word, high, {} if is_one else fact
    )
    # (over nothing at all nobody builds that wide)
    few = most if word == "arch" or word in ROPES or wide and not is_one else min(most, max(60.0, 4 * span, 1.6 * high))

    # (before and after a row of openings that are all published it is a bridge like others)
    def is_outside(a, b):
        return row[2] > row[1] and not is_known(a, b)

    def at_most(a, b):
        return min(most, 2.2 * span) if is_outside(a, b) else most if crosses[int(a) + 1 : int(b)].any() else few

    def is_arch(a, b):
        """One great arch, though nobody says so: not much wider than six times as high as the deck is there."""
        return word == "arch" and (
            (a, b) in main
            if wide > 40
            else abs(b - a - wide) < 4 + 0.1 * wide
            if wide
            else not n and b - a <= min(WIDEST, 6 * deep(a, b).max())
        )

    far = (
        wide
        if wide and not is_one and word not in ROPES and not (len(was) > 3 and middle < 0.7 * wide)
        else mean or (middle if span < middle < 2.5 * span else span)
    )
    # (the last opening before the land is no wider than those between two piers, unless a pier lacks there)
    inner = [b - a for a, b in was if a > 0 and b < long] if own and not fact.get("span") and not n else []

    def lacks(a, b):
        on = s[(s >= a) & (s <= b) & (over > LOW)]
        return (
            bool(inner)
            and (a <= 0) != (b >= long)
            and len(on) > 1
            and on[-1] - on[0] > max(1.25 * max(inner), 2.4 * span)
        )

    worked, grown = [], main_spans(np.diff(at_)) if own and not more and word != "arch" and word not in ROPES else ()
    for k, (a, b) in enumerate(openings()):
        # (one so near to its own is that one: two halves of a bridge need not stand exactly in line)
        there = [
            x
            for x in lent
            if a + (0.35 * middle if own and a > 0 else 3) < x < b - (0.35 * middle if own and b < long else 3)
        ]
        # (what is wide for this one, and the deck beside it has one there)
        beside = there and b - a > 1.5 * middle
        if own and (
            is_known(a, b)
            or k in grown
            or (a, b) in main
            or b - a <= at_most(a, b)
            and not beside
            and not lacks(a, b)
            or is_arch(a, b)
            and not lacks(a, b)
            or n
            and len(at_) > n
            and long < 1.3 * fact.get("length", long)
        ):
            continue
        # First those in line with the deck beside it, then the usual ones.
        parts = [a, *there, b]
        more += there
        for u, v in zip(parts, parts[1:]):
            # (up to one it does not have itself it opens as it does elsewhere)
            if v - u > (
                min(at_most(u, v), 1.6 * middle)
                if own and there
                else 1.45 * span
                if lacks(u, v)
                else at_most(u, v)
                if own
                else 1.45 * span
            ) and (not is_arch(u, v) or lacks(u, v)):
                worked += fill(u, v, min(span if is_outside(a, b) else far, v - u))
    return sorted(mine + [Support(PIER, a) for a in more] + worked, key=lambda p: p.at), own and not more and not worked


def _as_wide_as(at_, wide, deep, long):
    """The openings between these places that are as wide as is published of the widest: first those over the lowest land, last those that end at an abutment, for the deck goes on over it."""
    return sorted(
        (
            p
            for p in zip(at_, at_[1:])
            if abs(p[1] - p[0] - wide) < 4 + 0.1 * wide
            or (p[0] <= 0 or p[1] >= long)
            and wide < p[1] - p[0] <= as_wide(wide)
        ),
        key=lambda p: (p[0] <= 0 or p[1] >= long, -deep(*p).mean()),
    )


def as_many(fact, at_):
    """How many openings of a bridge are as wide as is published of the widest: all it has, if they are as wide as that together; if nobody says how many there are those that are measured so; and else one. - Parameter at_: where it is held, with both ends"""
    n, wide = fact.get("openings", 0), fact.get("span", 0)
    if not n:
        return max(1, sum(abs(b - a - wide) < 4 + 0.1 * wide for a, b in zip(at_, at_[1:])))
    return n if n * wide <= 1.1 * fact.get("length", at_[-1]) else 1


def in_rows(c, chains, known):
    """Which chains run where the width of every opening is published, one after the other. - Returns: {chain: [metres], from the end where it begins}"""
    of, out = np.zeros(len(c.long), int), {}
    for k, chain in enumerate(chains.all):
        of[[i for i, _ in chain]] = k
    for f in known:
        if "spans" not in f:
            continue
        p = np.array([float(x) for x in metres(*f["at"])])
        near = np.asarray(c.tree.query_ball_point(p, 20.0), int)
        for k in set(of[c.of[near]].tolist()):
            off = float(np.hypot(*(c.p[near[of[c.of[near]] == k], :2] - p).T).min())
            idx = chains.stations(chains.all[k])[0]
            # (each roadway has its own; they are given from the western end)
            if k not in out or off < out[k][0]:
                out[k] = off, f["spans"] if c.p[idx[0], 0] < c.p[idx[-1], 0] else f["spans"][::-1]
    return {k: spans for k, (_, spans) in out.items()}


def _in_a_row(widths, mine, long, near=4.0):
    """Where piers lack by the published width of every opening, laid so that they meet two measured ones and more. - Returns: metres, and where the first and the last opening end"""
    at_, steps = _places(mine, long), np.cumsum([0.0, *widths])
    best = None
    for x in at_[1:-1]:
        for t in steps[1:-1]:
            off = [min(abs(y - z) for z in at_[1:-1]) for y in x - t + steps[1:-1]]
            hits = [o for o in off if o < near]
            if len(hits) > 1 and (best is None or (-len(hits), sum(hits)) < best[0]):
                best = (-len(hits), sum(hits)), x - t + steps
    if not best:
        return [], 0.0, 0.0
    out, places = [], best[1].tolist()
    for n, y in enumerate(places):
        if not ABUTMENT < y < long - ABUTMENT or min(abs(y - z) for z in at_[1:-1]) < near:
            continue
        a, b = max(z for z in at_ if z < y), min(z for z in at_ if z > y)
        # (before its first and after its last one others may go on)
        before, after = widths[n - 1] if n else 30.0, widths[n] if n < len(widths) else 30.0
        if y - a > 0.8 * before and b - y > 0.8 * after:
            out.append(y)
    # (what is left of it before and after is its abutment)
    return out, places[0] - near if places[0] > 30 else 0.0, places[-1] + near if places[-1] < long - 30 else long


def widest(gaps, span, word, high, fact):
    """How wide an opening may be on a bridge with measured piers before it is one where the survey lacks some: as wide as is published, somewhat wider than the others, or as a valley is deep, but no wider than any in the country
    if nobody says so.
    - Returns: metres, and what is in the middle of all"""
    middle = float(np.median(gaps[1:-1])) if len(gaps) > 3 else span
    if "span" in fact:
        return as_wide(fact["span"]), middle
    if word in ROPES:
        return math.inf, middle
    # (a wide one between two that are alike is how such a bridge is built)
    main = (
        float(gaps[1]) + 1
        if len(gaps) == 3
        and abs(gaps[0] - gaps[2]) < 0.15 * max(gaps[0], gaps[2])
        and max(gaps[0], gaps[2]) < gaps[1] < 3 * min(gaps[0], gaps[2])
        else 0.0
    )
    return min(
        WIDEST, max(main, *((2.2 * middle, 1.6 * span) if word == "arch" else (60.0, 2.2 * middle, 1.6 * high)))
    ), middle


def main_spans(gaps):
    """Which openings between measured piers are as wide as they are because the bridge is built so, and lack none: over a river or a valley the spans grow towards the widest (Biaschina 140, 160, 140 m; Johanniterbrücke in Basel 61, 137, 77 m).
    One twice as wide as all the others, which are alike, is one where the survey lacks a pier.
    - Parameters: gaps: metres, from the land to the land
    - Returns: their numbers"""
    out = set()
    for k in range(1, len(gaps) - 1):
        beside, others = (gaps[k - 1], gaps[k + 1]), [*gaps[: k - 1], *gaps[k + 2 :]]
        if (
            gaps[k] > WIDEST
            or min(beside) < 0.4 * gaps[k]
            or max(beside) > 1.5 * gaps[k]
            or others
            and min(beside) < 1.25 * float(np.median(others))
        ):
            continue
        out |= {k, *(n for n in (k - 1, k + 1) if gaps[n] <= 1.2 * gaps[k])}
    return out


def as_wide(span):
    """How wide the widest opening of a bridge may be of which this is published: the line goes on over its abutments."""
    return 1.25 * span + 4


def _stand(a, b, span, blocked, unwanted, sides):
    """The usual piers from `a` to `b`. Where a road runs along below for longer than an opening is wide none can stand in the middle: there they are columns beside it, as far as they are still under the deck."""
    u, v = int(round(a)), int(round(b))
    no, not_ = blocked[u : v + 1], unwanted[u : v + 1]
    out, two = spread(v - u, no, not_, span), {}
    if max(np.diff([0, *out, v - u])) > 1.6 * span:
        two = {m: q for m in np.flatnonzero(no).tolist() if (q := sides(u + m))}
        if two:
            beside = np.isin(np.arange(len(no)), list(two))
            out = spread(v - u, no & ~beside, not_ | beside, span)
    # (at the metre that was asked about, not at one that far from a pier between two)
    return [Support(PIER, float(u + x), beside=q, wide=w) for x in out for q, w in two.get(int(x), [(0.0, 0.0)])]


def _laid_out(fact, word, long, over, blocked, unwanted, span, kind, fill):
    """The piers of a bridge of which the longest span, the number of openings, or both are published: the longest one is where the land is lowest."""
    n, main, own = fact.get("openings"), fact.get("span"), fact.get("length", long)
    # (what is published is a part of this one: where the land is lowest, and the usual piers before and after it)
    if word not in ROPES and long > 1.3 * own + 4:
        total = np.concatenate(
            [[0], np.cumsum(np.interp(np.arange(int(long) + 1), np.linspace(0, long, len(over)), np.maximum(over, 0)))]
        )
        m = int(own)
        a = int(np.argmax(total[m:] - total[:-m]))
        inner = _laid_out(
            fact,
            word,
            own,
            np.interp(np.linspace(a, a + own, m + 1), np.linspace(0, long, len(over)), over),
            blocked[a : a + m + 1],
            unwanted[a : a + m + 1],
            span,
            kind,
            lambda u, v, wide: [p._replace(at=p.at - a) for p in fill(a + u, a + v, wide)],
        )
        inner = (
            [Support(PIER, 0.0)] * (not any(p.at < 3 for p in inner))
            + inner
            + [Support(PIER, own)] * (not any(p.at > own - 3 for p in inner))
        )
        return fill(0, a, span) + [p._replace(at=p.at + a) for p in inner] + fill(a + own, long, span)
    # (no second one has room)
    if main and not n and long < 2.2 * main:
        n = 1
    if main and main > 0.93 * long:
        return (
            []
            if word != "arch" or long < 60
            else [Support(FOOT, 0.0, high=_foot(fact)), Support(FOOT, long, high=_foot(fact))]
        )
    if n and n > 1 and (not main or main < 1.15 * long / n):
        return [Support(PIER, long * i / n) for i in range(1, n)] if word == "arch" else fill(0, long, long / n)
    # Where it lies: over what is deepest, and over what it has to cross.
    m = int(main)
    deep = (
        np.interp(np.arange(len(blocked)), np.linspace(0, len(blocked) - 1, len(over)), np.maximum(over, 0))
        + 6 * blocked
        + 3 * unwanted
    )
    total = np.concatenate([[0], np.cumsum(deep)])
    a = int(np.argmax(total[m:] - total[:-m])) if len(total) > m else 0
    a = min(max(a, 0), max(0, int(long) - m)) if n != 1 else (long - main) / 2
    b = min(long, a + main)
    great = word == "arch" and (main > 40 or n == 1)
    # (before and after a great arch the deck stands on piers, wider apart the wider that is, or a railway on arches)
    plain = usual(kind, None, float(np.percentile(over, 90)))
    side = (
        (long - main) / (n - 1)
        if n and n > 1
        else min(
            0.7 * main, (span if kind in (RAIL, NARROW) else max(span, min(plain, 0.25 * main))) if great else main
        )
    )
    side = max(8.0, side)
    out = [
        Support(
            PYLON if word in ("cable-stayed", "suspension") else FOOT if great else PIER,
            float(x),
            high=_foot(fact)
            if great
            else 0.2 * main
            if word == "cable-stayed"
            else 0.1 * main
            if word == "suspension"
            else 0.0,
        )
        for x in (a, b)
    ]
    for u, v in ((0.0, float(a)), (float(b), long)):
        # (one opening: its abutments reach as far as it, if they are no wider than others open)
        if v - u > (1.3 * side if n != 1 else max(1.3 * side, 1.45 * plain)):
            out += fill(u, v, side)
    return sorted(out, key=lambda p: p.at)


def _beside_the_road(mine, blocked, sides, span, long):
    """Piers nobody has measured that would stand on a road or a track, as those of a published span, of so many equal arches or in line with the deck beside may: each at the nearest place beside it, as columns on both sides of
    it, or none at all where there is no room for either. Where a road runs along below for so long that some have gone, one stands at the last free place on either side of it."""
    free, out, gone, last = np.flatnonzero(~blocked), [], [], len(blocked) - 1
    for p in mine:
        m = min(last, int(round(p.at)))
        if (
            p.kind == PIER
            and not p.long
            and not p.wide
            and (blocked[min(last, int(p.at))] or blocked[min(last, math.ceil(p.at))])
        ):
            to = int(free[np.abs(free - p.at).argmin()]) if len(free) else -99
            if abs(to - p.at) > max(8.0, 0.3 * span) or any(abs(q.at - to) < 3 for q in mine if q is not p):
                beside = sides(m)
                out += [p._replace(at=float(m), beside=q, wide=w) for q, w in beside]
                if not beside:
                    gone.append((p, to))
                continue
            p = p._replace(at=float(to))
        out.append(p)
    for p, to in gone:
        at_ = [0.0, *(q.at for q in out), long]
        a, b = max((x for x in at_ if x <= to), default=to), min((x for x in at_ if x >= to), default=to)
        if to > 0 and b - a > 1.6 * span and min(to - a, b - to) > 0.5 * span:
            out.append(p._replace(at=float(to)))
    return sorted(out, key=lambda p: p.at)


def crowds(p, q, off, room=3.0):
    """Whether of two piers `off` metres from each other along the bridge one is too many: nobody has measured one of them, and between them is less than the longer one's own length and `room`. Two columns side by side are one pier."""
    if (
        p.kind != PIER
        or q.kind != PIER
        or p.long
        and q.long
        or not (p.long or q.long)
        and off < 0.6
        and p.beside != q.beside
    ):
        return False
    return off < max(p.long, q.long) + room


def _with_room(mine):
    """Those that are measured, and of the others what has room beside them and beside each other."""
    out = [p for p in mine if p.long or p.kind != PIER]
    for p in mine:
        if not p.long and p.kind == PIER and not any(crowds(p, q, abs(p.at - q.at)) for q in out):
            out.append(p)
    return sorted(out, key=lambda p: p.at)


def _foot(fact):
    return min(150.0, fact["rise"] + 2) if "rise" in fact else 0.0


def published(c, chains, structure, known, has=()):
    """Which chain each of the published bridges is: the one its place lies on, and about as long; and those that run beside it at its height, for a road's two halves and its pavements are one bridge.
    - Returns: {chain: fact}"""
    of = np.zeros(len(c.long), int)
    for k, chain in enumerate(chains.all):
        of[[i for i, _ in chain]] = k
    whole = np.array([sum(c.long[i] for i, _ in chain) for chain in chains.all])
    out = {}
    for f in known:
        if not any(w in f for w in ("structure", "span", "openings")):
            continue
        e, n = metres(*f["at"])
        # (where only its openings are published: about as long as they are together, for those at its ends are narrower)
        long = f.get("length") or ("span" in f and 0.85 * f["span"] * f.get("openings", 0) or None)
        near = c.tree.query_ball_point((float(e), float(n)), max(40.0, 0.4 * (long or 50)))
        best = None
        for k in set(of[c.of[near]].tolist()):
            on = [x for x in near if of[c.of[x]] == k]
            if structure[c.of[on[0]]] in ("dam", "ramp"):
                continue
            off = float(np.hypot(c.p[on, 0] - e, c.p[on, 1] - n).min())
            if off > max(20.0, 0.15 * whole[k]):
                continue
            unlike = abs(math.log(max(whole[k], 1) / long)) if long else 0.3
            if unlike > 0.55:
                continue
            worth = off / 40 + 4 * unlike
            if best is None or worth < best[0]:
                best = worth, k
        if best and (best[1] not in out or best[0] < out[best[1]][0]):
            out[best[1]] = best[0], f
    out = {k: f for k, (_, f) in out.items()}
    for k, f in list(out.items()):
        idx = chains.stations(chains.all[k])[0]
        # (every fourth metre of it: which others are there on the way?)
        met, wide = collections.Counter(), min(f.get("width", 12.0), 40.0) + IN_LINE
        for x in idx[::4].tolist():
            y = np.asarray(c.tree.query_ball_point(c.p[x, :2], wide))
            met.update(
                set(of[c.of[y[(np.abs(c.p[y, 2] - c.p[x, 2]) < SAME) & (np.abs(c.d[y] @ c.d[x]) > 0.95)]]].tolist())
            )
        for m, n in met.items():
            # (what has piers of its own that are measured is another bridge, or needs none of this)
            if (
                m not in out
                and not any(i in has for i, _ in chains.all[m])
                and n > 0.6 * len(idx[::4])
                and 0.7 < whole[m] / whole[k] < 1.4
                and structure[chains.all[m][0][0]] not in ("dam", "ramp")
            ):
                out[m] = f
    return out


class Under:
    """What runs below the bridges, deeper than two metres: where on them no pier can stand."""

    def __init__(self, c, survey, places):
        """- Parameter places: those of `c.p` that are asked about"""
        from scipy.spatial import cKDTree

        rail, road, water = survey
        self.c, n = c, len(c.p)
        self.hard, self.soft, self.angle, self.far = (
            np.zeros(n, bool),
            np.zeros(n, bool),
            np.zeros(n),
            np.full(n, np.inf),
        )
        P = c.p[places]
        for l, what in ((road, "road"), (rail, "rail"), (water, "water")):
            some = _near((l,), P)[0]
            under = (
                np.char.startswith(l.kinds["VERLAUF"].astype(str), "Unterirdisch")
                if what == "water"
                else l.kinds["KUNSTBAUTE"] == "Tunnel"
            )
            some = some[~under[some]]
            if what == "road":
                wide = np.array([ROADS.get(a, (0, 0))[1] for a in l.kinds["OBJEKTART"][some]])
                some, wide = some[wide > 0], wide[wide > 0]
            else:
                wide = np.full(len(some), 3.6 if what == "rail" else 5.0)
            a, b, of = l.pieces(some, 4.0)
            if not len(a):
                continue
            half = np.zeros(len(l.first), float)
            half[some] = wide / 2 + (1.0 if what != "water" else 0.0)
            tree, x, y = cKDTree(((a + b) / 2)[:, :2]), [], []
            # (a way drawn in short steps, as the bridge's own, may be all of the nearest ones: there more are asked for)
            rest = np.arange(len(P))
            for many in (10, 40):
                far, k = tree.query(P[rest, :2], many, distance_upper_bound=9.0)
                ok, full = np.isfinite(far), np.isfinite(far[:, -1]) & (many == 10)
                ok[full] = False
                x.append(np.repeat(rest, many)[ok.ravel()])
                y.append(k[ok])
                rest = rest[full]
                if not len(rest):
                    break
            x, y = np.concatenate(x), np.concatenate(y)
            d = b[y] - a[y]
            on = ((P[x] - a[y])[:, :2] * d[:, :2]).sum(1) / np.maximum((d[:, :2] ** 2).sum(1), 1e-9)
            t = np.clip(on, 0, 1)
            q = a[y] + d * t[:, None]
            # (a steep funicular's own track is two metres lower a few metres on, but not beside the place)
            off, lower = (
                np.hypot(*(q - P[x])[:, :2].T),
                (P[x, 2] - q[:, 2] > 2.0) & (P[x, 2] - a[y, 2] - d[:, 2] * on > 1.0),
            )
            hit = lower & (off < half[of[y]])
            # (a walk on a deck of its own that goes along under this one hangs from it, or passes through its piers)
            if what == "road":
                hit &= ~(
                    np.array([ROADS.get(a, (0, 0))[0] == PATH for a in l.kinds["OBJEKTART"][of[y]]], bool)
                    & np.isin(l.kinds["KUNSTBAUTE"][of[y]], ("Bruecke", "Bruecke mit Galerie"))
                    & (np.abs((d[:, :2] * c.d[places[x]]).sum(1)) > 0.96 * np.hypot(*d[:, :2].T))
                )
            i = places[x[hit]]
            if what == "water":
                self.soft[i] = True
            else:
                self.hard[i] = True
            # (how the nearest of them crosses: a wide pier stands along it)
            e = d[:, :2] / np.maximum(np.hypot(*d[:, :2].T), 1e-9)[:, None]
            i, off, e = places[x[lower]], off[lower], e[lower]
            order = np.argsort(-off)
            i, off, e = i[order], off[order], e[order]
            nearer = off < self.far[i]
            i, off, e = i[nearer], off[nearer], e[nearer]
            self.far[i] = off
            along, across = (e * c.d[i]).sum(1), e[:, 0] * c.d[i, 1] - e[:, 1] * c.d[i, 0]
            self.angle[i] = np.where(np.abs(across) > 0.6, np.arctan(along / np.where(across == 0, 1, across)), 0)
        # Other bridges below.
        flat = type(road).__new__(type(road))
        flat.points, flat.t = np.concatenate(c.lines), {"counts": np.array([len(l) for l in c.lines])}
        flat.first = np.concatenate([[0], np.cumsum(flat.t["counts"])])
        x = crossings(s := flat.pieces(np.arange(len(c.lines))), s)
        x = x[(x[:, 4] - x[:, 5] > 1.5) & (x[:, 6] > 0.28)]
        for i, j, e, n_, _, _, sine in x:
            i, j = int(i), int(j)
            u, v = c.first[i], c.first[i + 1]
            k = int(np.hypot(c.p[u:v, 0] - e, c.p[u:v, 1] - n_).argmin())
            half = (float(max(c.left[c.first[j]], c.right[c.first[j]])) + 1.0) / max(sine, 0.35)
            self.hard[u + max(0, int(k - half)) : min(v, u + int(k + half) + 1)] = True
        self._across(survey)

    # Half metres across a bridge, from so far to the left of its line to as far to the right.
    CELLS, SIDE = 64, 16.0

    def _across(self, survey, least=15):
        """Where a road or a track runs along below for `least` metres and more: what of the deck's width it takes there."""
        from scipy.spatial import cKDTree

        c, (rail, road, _) = self.c, survey
        edge = np.flatnonzero(np.diff(np.r_[False, self.hard, False].astype(int)))
        far = [np.arange(a, b) for a, b in zip(edge[::2], edge[1::2]) if b - a >= least]
        self.taken = {}
        if not far:
            return
        far = np.concatenate(far)
        P, Q = c.p[far], []
        for l in (road, rail):
            some = _near((l,), P)[0]
            some = some[l.kinds["KUNSTBAUTE"][some] != "Tunnel"]
            wide = (
                np.array([ROADS.get(a, (0, 0))[1] for a in l.kinds["OBJEKTART"][some]])
                if l is road
                else np.full(len(some), 3.6)
            )
            some, wide = some[wide > 0], wide[wide > 0]
            half = np.zeros(len(l.first), float)
            half[some] = wide / 2 + 1.0
            a, b, of = l.pieces(some, 1.0)
            if len(a):
                Q.append(np.column_stack([(a + b) / 2, half[of]]))
        Q.append(np.column_stack([c.p, np.maximum(c.left, c.right) + 1.0]))
        Q = np.concatenate(Q)
        for k, p, near in zip(far.tolist(), P, cKDTree(Q[:, :2]).query_ball_point(P[:, :2], self.SIDE + 6)):
            q = Q[near]
            q = q[p[2] - q[:, 2] > 2.0]
            u, d = q[:, :2] - p[:2], c.d[k]
            ahead, off = u @ d, u[:, 0] * d[1] - u[:, 1] * d[0]
            on = np.abs(ahead) < q[:, 3]
            reach, off = np.sqrt(q[on, 3] ** 2 - ahead[on] ** 2), off[on]
            steps = np.zeros(self.CELLS + 1, int)
            for v, by in ((off - reach, 1), (off + reach + 0.5, -1)):
                np.add.at(steps, np.clip((v + self.SIDE) * 2, 0, self.CELLS).astype(int), by)
            self.taken[k] = np.cumsum(steps)[:-1] > 0

    def _sides(self, k, least=1.5):
        """Columns beside what runs along below at a place, under the deck: one on either side, or the one that has room if it is not all at the edge. - Returns: [(metres to the right, width)]"""
        taken, left, right, out = self.taken.get(k), float(self.c.left[k]), float(self.c.right[k]), []
        if taken is None:
            return out
        x = (np.arange(self.CELLS) + 0.5) / 2 - self.SIDE
        edge = np.flatnonzero(np.diff(np.r_[False, ~taken & (x > 0.3 - left) & (x < right - 0.3), False].astype(int)))
        middle, wide = (right - left) / 2, left + right
        for side in (-1, 1):
            best, to = None, middle + side * 0.3 * wide
            for a, b in zip(edge[::2] / 2 - self.SIDE, edge[1::2] / 2 - self.SIDE):
                a, b = (a, min(b, middle)) if side < 0 else (max(a, middle), b)
                if b - a < least:
                    continue
                w = float(min(2.5, b - a))
                at_ = float(np.clip(to, a + w / 2, b - w / 2))
                if best is None or abs(at_ - to) < abs(best[0] - to):
                    best = at_, w
            if best:
                out.append(best)
        return out if len(out) == 2 or out and abs(out[0][0] - middle) < 0.35 * wide else []

    def on(self, idx, s, long, back):
        """For a chain's places (`back`: whether each runs the other way): which metres are blocked, which better left, how a pier at a place is turned, and where columns stand beside a road there."""
        m = np.arange(int(round(long)) + 1)

        def place(at_):
            """The nearest of the places, which are no metre from each other."""
            i = np.clip(np.searchsorted(s, at_), 1, len(s) - 1)
            return i - (at_ - s[i - 1] < s[i] - at_)

        k = idx[place(m)]
        hard, soft, angle, far = self.hard[k], self.soft[k], self.angle[k], self.far[k]
        wide = float(np.median(self.c.left[idx] + self.c.right[idx]))

        def slant(at_):
            if wide < 7:
                return 0.0
            i = int(round(at_))
            a, b = max(0, i - 12), min(len(m), i + 13)
            if a >= b or not np.isfinite(far[a:b]).any():
                return 0.0
            return float(np.clip(angle[a + int(far[a:b].argmin())], -0.9, 0.9))

        def sides(at_):
            i = int(place(at_))
            return [(-q if back[i] else q, w) for q, w in self._sides(int(idx[i]))]

        return hard, soft, slant, sides
