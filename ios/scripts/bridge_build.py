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
# Metres of length from which on a bridge has its piers in the file, or that it has none: a shorter one spans from end to end.
WANTS = 22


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
            P.append(p); D.append(d / np.maximum(np.hypot(*d.T), 1e-9)[:, None]); S.append(s); of.append(np.full(len(s), n))
            L.append(np.interp(s, r, np.broadcast_to(left, len(r)))); R.append(np.interp(s, r, np.broadcast_to(right, len(r))))
        self.p, self.d, self.s, self.of, self.left, self.right = map(np.concatenate, (P, D, S, of, L, R))
        self.first = np.concatenate([[0], np.cumsum([len(s) for s in S])])
        self._tree = None

    @property
    def tree(self):
        from scipy.spatial import cKDTree
        if self._tree is None: self._tree = cKDTree(self.p[:, :2])
        return self._tree

    def below(self, places, reach=26.0, out=OUT):
        """Which of them have which places (east, north) under them.
        - Returns: rows of place, carrier, metres along it, metres to its right, height of its deck there"""
        near = self.tree.query_ball_point(places, reach)
        n = np.fromiter(map(len, near), int, len(near))
        if not n.sum(): return np.zeros((0, 5))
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

    def direction(self, n, s): return self.d[min(self.first[n + 1] - 1, self.first[n] + int(round(s / max(self.long[n], 1e-6) * (self.first[n + 1] - self.first[n] - 1))))]


def measured(carriers, pillars, supports, land=surface):
    """The supports that others have measured, each with the lowest deck over it: one that holds the upper one of two does not go through the lower one.
    - Returns: {number of the carrier: [Support]}"""
    all_ = [(*p, "pier") for p in pillars.tolist()] + list(supports)
    P = np.array([a[:7] for a in all_], float)
    rows = carriers.below(P[:, :2])
    high = rows[:, 4] - land(P[:, :2])[rows[:, 0].astype(int)]
    inside = (rows[:, 2] > ABUTMENT) & (rows[:, 2] < carriers.long[rows[:, 1].astype(int)] - ABUTMENT)
    rows = rows[(high > LOW) & inside]
    rows = rows[np.lexsort([rows[:, 4], rows[:, 0]])]
    out = collections.defaultdict(list)
    for x, n, s, beside, _ in rows[np.r_[True, np.diff(rows[:, 0]) != 0]] if len(rows) else []:
        x, n = int(x), int(n)
        _, _, ax, ay, a, b, is_round = P[x]
        d = carriers.direction(n, s)
        # (a point of OpenStreetMap's has no size)
        long, wide, turn = turned(d, ax, ay, a, b) if a else (0.0, 0.0, 0.0)
        out[n].append(Support(PYLON if all_[x][7] == "pylon" else PIER, s, beside, long, wide, 0.0 if is_round else turn, 0.0, bool(is_round)))
    return {n: _once(sorted(v, key=lambda s: (s.at, s.beside))) for n, v in out.items()}


def _once(mine, near=0.6):
    """Without those that are measured twice, by two surveys or in two parts of one: the larger one stays."""
    out = []
    for p in sorted(mine, key=lambda p: -p.long * p.wide):
        if not any(abs(p.at - q.at) < near and abs(p.beside - q.beside) < near for q in out): out.append(p)
    return sorted(out, key=lambda p: (p.at, p.beside))


def turned(d, ax, ay, a, b):
    """A support's thickness along a line of direction `d`, its width across it and its turn, from its longer side (direction, `a` long; `b` the other)."""
    along, across = ax * d[0] + ay * d[1], ax * d[1] - ay * d[0]
    # (the longer side is the one across where it looks that way more than along)
    if abs(across) >= abs(along): return b, a, math.atan(along / across) if across else 0.0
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
            if next_[a[k]] < 0 and next_[b[k]] < 0: next_[a[k]], next_[b[k]] = b[k], a[k]
        self.c, self.all, done = c, [], np.zeros(n, bool)
        for start in list(np.flatnonzero((next_[::2] < 0) | (next_[1::2] < 0))) + list(range(n)):
            if done[start]: continue
            chain, i, e = [], start, 0 if next_[2 * start] < 0 else 1
            # (`e`: the end it comes in at)
            while not done[i]:
                done[i] = True
                chain.append((i, e == 1))
                to = next_[2 * i + 1 - e]
                if to < 0: break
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


def spread(long, blocked, unwanted, span, fixed=()):
    """Where piers stand on `long` metres: as near to `span` metres from each other as goes, none at a blocked metre.
    - Parameters blocked, unwanted: for each metre; what costs as much as a span half as long again
    - Returns: metres"""
    n = int(round(long))
    if n < 1.45 * span and not blocked.all() and n < 2 * span: return []
    gap = np.arange(n + 1)
    # The longest there may be: over a wide river or a station there is no other way.
    runs = np.diff(np.flatnonzero(np.r_[True, ~blocked[1:n], True]))
    most, least = min(n, int(max(2.2 * span, runs.max(initial=0) + 1))), max(4, int(0.4 * span))
    cost = ((gap / span - 1) ** 2 * np.where(gap < span, 1.6, 1.0))
    best, back = np.full(n + 1, np.inf), np.zeros(n + 1, int)
    best[0] = 0
    more = np.where(unwanted[:n + 1], 0.25, 0.0)
    for j in range(least, n + 1):
        if j < n and blocked[j]: continue
        lo, hi = max(0, j - most), j - least + 1
        v = best[lo:hi] + cost[j - hi + 1:j - lo + 1][::-1]
        k = int(v.argmin())
        best[j], back[j] = v[k] + (more[j] if j < n else 0), lo + k
    if not np.isfinite(best[n]): return []
    out, j = [], back[n]
    while j > 0: out.append(float(j)); j = back[j]
    return out[::-1]


def usual(kind, structure, high):
    """Metres from pier to pier where nobody has measured them, by how high the bridge is: the middle of the 2,300 whose piers are measured."""
    if structure == "truss": return 45.0
    if kind in (PATH, STAIRS): return min(40.0, 7 + 1.6 * high)
    if kind in (RAIL, NARROW): return min(45.0, 12 + 0.7 * high)
    if kind == MOTORWAY: return min(60.0, 14 + 1.4 * high)
    return min(50.0, 14 + 0.9 * high)


def builds(c, kinds, structure, survey, pillars, supports, known, name):
    """What holds each carrier: measured, published, or worked out.
    - Parameters: kinds: of each carrier what runs on it, of a body most of it; structure: words; survey: rails, roads, waters; known: `bridges-known.json`; name: a file for heights
    - Returns: {carrier: Build}, the structures the table knows and nothing else does: {carrier: word}, and those that are one with the next ones, `_wholes`: {carrier: [(carrier, whether it runs the other way)]}; the build of such a one is along all of them"""
    banks = {n for n, s in enumerate(structure) if s in ("dam", "ramp")}
    chains = Chains(c, banks)
    has, given, out, named = measured(c, pillars, supports), published(c, chains, structure, known), {}, {}
    # Those that are long enough to want a pier, and high enough somewhere to show it.
    some = [k for k, chain in enumerate(chains.all) if chain[0][0] not in banks and (sum(c.long[i] for i, _ in chain) >= WANTS or any(i in has for i, _ in chain))]
    spots = {k: chains.stations(chains.all[k]) for k in some}
    every = np.concatenate([v[0][::4] for v in spots.values()])
    land_ = _heights(c.p[every], land, name)
    over, at_ = {}, 0
    for k in some:
        idx, s, _ = spots[k]
        m = len(idx[::4])
        over[k] = np.interp(s, s[::4], np.nan_to_num(c.p[idx[::4], 2] - land_[at_:at_ + m]))
        at_ += m
    # (also where the land is nearer than that: beside a bank a path may run deeper)
    under = Under(c, survey, np.concatenate([spots[k][0][over[k] > LOW / 4] for k in some if (over[k] > LOW / 4).any()]))
    count, whole = collections.Counter(), {}
    for k in some:
        chain, (idx, s, long), o = chains.all[k], spots[k], over[k]
        mine, before = [], 0.0
        for i, back in chain:
            for p in has.get(i, ()): mine.append(p._replace(at=before + (c.long[i] - p.at if back else p.at), beside=-p.beside if back else p.beside))
            before += c.long[i]
        i = max((i for i, _ in chain), key=lambda i: c.long[i])
        kind, word, fact = kinds[i], next((structure[j] for j, _ in chain if structure[j]), None), given.get(k)
        if fact and not word and fact.get("structure"):
            word = fact["structure"]
            for j, _ in chain: named[j] = word
        high = float(np.percentile(o, 90))
        if not mine and not fact and (high < 3 or word in ("arch", "suspension", "cable-stayed")): continue
        blocked, unwanted, slant = under.on(idx, s, long)
        span, is_measured = usual(kind, word, high), False
        if mine:
            # (what is published as its longest span, or as high a valley as this one, may well be crossed without a pier)
            mine, is_measured = _filled(sorted(mine, key=lambda p: p.at), long, blocked, unwanted, span, word, max(60.0, 1.6 * high, 1.1 * fact.get("span", 0) if fact else 0))
            if word == "arch" and fact and fact.get("span", 0) > 40: mine = _with_feet(mine, fact, long, s, o)
            if word == "cable-stayed": mine = _with_pylons(mine, long)
            count["measured" if is_measured else "measured in part"] += 1
        elif fact and (fact.get("span") or fact.get("openings", 0) > 1):
            mine = _laid_out(fact, word, long, o, blocked, unwanted, span)
            count["published spans"] += 1
        elif word in ("arch", "suspension", "cable-stayed"): continue
        else:
            mine = [Support(PIER, a) for a in spread(long, blocked, unwanted, span)]
            count["worked out"] += 1
        mine = _beside_the_road(mine, blocked)
        # (a pier that would not be seen is none; between two decks at one place the lower one's is its own)
        mine = [p for p in mine if p.kind != PIER or np.interp(p.at, s, o) > LOW and ABUTMENT < p.at < long - ABUTMENT]
        mine = [p if p.wide or p.turn or p.kind != PIER else p._replace(turn=slant(p.at)) for p in mine]
        before = 0.0
        for part in _wholes(chain, c.long, [structure[j] or named.get(j) for j, _ in chain], [p.at for p in mine if p.kind == FOOT]):
            l, (i, back) = sum(c.long[j] for j, _ in part), part[0]
            if len(part) > 1: whole[i], back = part, False
            own = [p._replace(at=min(l, max(0.0, l - (p.at - before) if back else p.at - before)), beside=-p.beside if back else p.beside) for p in mine if before <= p.at < before + l or p.at >= long and before + l > long - 0.01]
            out[i] = Build(is_measured, bool(fact and fact.get("above")), min(15.0, fact.get("depth", 0)) if fact else 0.0, tuple(sorted(own, key=lambda p: (p.at, p.beside))))
            before += l
    # (one that hangs from ropes is one also where nothing is known of its pylons)
    for chain in chains.all:
        for part in _wholes(chain, c.long, [structure[j] or named.get(j) for j, _ in chain]) if len(chain) > 1 else ():
            if len(part) > 1 and not any(j in whole for j, _ in part): whole[part[0][0]] = part
    print(f"{len(whole)} bridges with a great arch or ropes are one, though the survey has them in {sum(map(len, whole.values()))} parts")
    print(f"what holds {sum(count.values())} bridges: " + ", ".join(f"{n} {w}" for w, n in count.most_common()) + f"; {sum(len(b.supports) for b in out.values())} supports; {len(given)} of the {len(known)} published ones are found")
    return out, named, whole


def _wholes(chain, long, words, feet=()):
    """A chain's carriers in groups: together are those under one great arch, and those side by side that hang from the same ropes; every other one is by itself.
    - Parameters: words: the structure of each; feet: metres along the chain, two for each arch"""
    ends = np.cumsum([0.0] + [long[i] for i, _ in chain])
    one = {n for n in range(1, len(chain)) if words[n] == words[n - 1] and words[n] in ("suspension", "cable-stayed")}
    for a, b in zip(feet[::2], feet[1::2]): one |= {n for n in range(1, len(chain)) if a < ends[n] < b}
    out = []
    for n, it in enumerate(chain):
        if n in one: out[-1].append(it)
        else: out.append([it])
    return out


def _with_feet(mine, fact, long, s, over):
    """The great arch of a bridge whose piers are measured: the two supports that are as far from each other as its span is published, where the land is lowest, are its feet; those between them stand on it."""
    at_ = sorted({0.0, long, *(p.at for p in mine)})
    pairs = [(a, b) for i, a in enumerate(at_) for b in at_[i + 1:] if abs(b - a - fact["span"]) < 4 + 0.1 * fact["span"]]
    if not pairs: return mine
    a, b = max(pairs, key=lambda p: np.interp(np.linspace(*p, 9), s, over).mean() - abs(p[1] - p[0] - fact["span"]) / 2)
    # (one foot on either side, also where two columns stand there next to each other)
    return sorted([p for p in mine if min(abs(p.at - a), abs(p.at - b)) > 1.5] + [Support(FOOT, x, high=_foot(fact)) for x in (a, b)], key=lambda p: p.at)


def _with_pylons(mine, long):
    """The pylons of a cable-stayed bridge whose piers are measured: those on both sides of the one span that is far wider than every other, or the only one or two it has. Where neither is so nobody knows, and there is none."""
    at_ = [0.0]
    for p in mine:
        if p.at - at_[-1] > 3: at_.append(p.at)
    gaps = np.diff(at_ + [long])
    if any(p.kind == PYLON for p in mine) or len(at_) < 2: return mine
    k, few = int(gaps.argmax()), len(at_) <= 3
    if not few and gaps[k] < 1.5 * np.delete(gaps, k).max(): return mine
    places = at_[1:] if few else [a for a in (at_ + [long])[k:k + 2] if 0 < a < long]
    return [p._replace(kind=PYLON, high=0.2 * gaps[k] if len(places) > 1 else 0.0) if min(abs(p.at - a) for a in places) < 3 else p for p in mine]


def _filled(mine, long, blocked, unwanted, span, word, most):
    """Those that are measured, and what lacks between them: a survey may have some of them only.
    - Parameter most: metres between two of them that are none too many
    - Returns: supports, and whether they are all there"""
    at_ = [0.0]
    for p in mine:
        if p.at - at_[-1] > 3: at_.append(p.at)
    at_.append(long)
    gaps = np.diff(at_)
    if word in ("arch", "suspension", "cable-stayed"): return mine, bool(gaps.max() < 80)
    middle = float(np.median(gaps[1:-1])) if len(gaps) > 3 else span
    most, more = max(most, 2.2 * middle), []
    for a, b in zip(at_[:-1], at_[1:]):
        if b - a <= most: continue
        u, v = int(round(a)), int(round(b))
        more += [Support(PIER, a + x) for x in spread(b - a, blocked[u:v + 1], unwanted[u:v + 1], max(span, middle))]
    return sorted(mine + more, key=lambda p: p.at), not more


def _laid_out(fact, word, long, over, blocked, unwanted, span):
    """The piers of a bridge of which the longest span, the number of openings, or both are published: the longest one is where the land is lowest."""
    n, main = fact.get("openings"), fact.get("span")
    if main and main > 0.93 * long: return [] if word != "arch" or long < 60 else [Support(FOOT, 0.0, high=_foot(fact)), Support(FOOT, long, high=_foot(fact))]
    if n and not main or n and main and main < 1.35 * long / n:
        return [Support(PIER, long * i / n) for i in range(1, n)] if word == "arch" else [Support(PIER, a) for a in spread(long, blocked, unwanted, long / n)]
    # Where it lies: over what is deepest, and over what it has to cross.
    m = int(main)
    deep = np.interp(np.arange(len(blocked)), np.linspace(0, len(blocked) - 1, len(over)), np.maximum(over, 0)) + 6 * blocked + 3 * unwanted
    total = np.concatenate([[0], np.cumsum(deep)])
    a = int(np.argmax(total[m:] - total[:-m])) if len(total) > m else 0
    a = min(max(a, 0), max(0, int(long) - m))
    b = min(long, a + main)
    great = word == "arch" and main > 40
    side = (long - main) / (n - 1) if n and n > 1 else min(0.7 * main, span if great else main)
    side = max(8.0, side)
    out = [Support(PYLON if word in ("cable-stayed", "suspension") else FOOT if great else PIER, float(x), high=_foot(fact) if great else 0.2 * main if word == "cable-stayed" else 0.1 * main if word == "suspension" else 0.0) for x in (a, b)]
    for u, v in ((0.0, float(a)), (float(b), long)):
        i, j = int(round(u)), int(round(v))
        if j - i > 1.3 * side: out += [Support(PIER, u + x) for x in spread(v - u, blocked[i:j + 1], unwanted[i:j + 1], side)]
    return sorted(out, key=lambda p: p.at)


def _beside_the_road(mine, blocked, most=8):
    """Piers nobody has measured that would stand on a road or a track, as those of a published span or of so many equal arches may: each at the nearest place beside it, or none at all where there is no such place near."""
    free, out = np.flatnonzero(~blocked), []
    for p in mine:
        m = min(len(blocked) - 1, int(round(p.at)))
        if p.kind == PIER and not p.long and blocked[m]:
            to = int(free[np.abs(free - m).argmin()]) if len(free) else -99
            if abs(to - m) > most or any(abs(q.at - to) < 3 for q in mine if q is not p): continue
            p = p._replace(at=float(to))
        out.append(p)
    return out


def _foot(fact): return min(150.0, fact["rise"] + 2) if "rise" in fact else 0.0


def published(c, chains, structure, known):
    """Which chain each of the published bridges is: the one its place lies on, and about as long.
    - Returns: {chain: fact}"""
    of = np.zeros(len(c.long), int)
    for k, chain in enumerate(chains.all): of[[i for i, _ in chain]] = k
    whole = np.array([sum(c.long[i] for i, _ in chain) for chain in chains.all])
    out = {}
    for f in known:
        e, n = metres(*f["at"])
        long = f.get("length")
        near = c.tree.query_ball_point((float(e), float(n)), max(40.0, 0.4 * (long or 50)))
        best = None
        for k in set(of[c.of[near]].tolist()):
            on = [x for x in near if of[c.of[x]] == k]
            if structure[c.of[on[0]]] in ("dam", "ramp"): continue
            off = float(np.hypot(c.p[on, 0] - e, c.p[on, 1] - n).min())
            if off > max(20.0, 0.15 * whole[k]): continue
            unlike = abs(math.log(max(whole[k], 1) / long)) if long else 0.3
            if unlike > 0.55: continue
            worth = off / 40 + 2 * unlike
            if best is None or worth < best[0]: best = worth, k
        if best and (best[1] not in out or best[0] < out[best[1]][0]): out[best[1]] = best[0], f
    return {k: f for k, (_, f) in out.items()}


class Under:
    """What runs below the bridges, deeper than two metres: where on them no pier can stand."""
    def __init__(self, c, survey, places):
        """- Parameter places: those of `c.p` that are asked about"""
        from scipy.spatial import cKDTree
        rail, road, water = survey
        self.c, n = c, len(c.p)
        self.hard, self.soft, self.angle, self.far = np.zeros(n, bool), np.zeros(n, bool), np.zeros(n), np.full(n, np.inf)
        P = c.p[places]
        for l, what in ((road, "road"), (rail, "rail"), (water, "water")):
            some = _near((l,), P)[0]
            under = np.char.startswith(l.kinds["VERLAUF"].astype(str), "Unterirdisch") if what == "water" else l.kinds["KUNSTBAUTE"] == "Tunnel"
            some = some[~under[some]]
            if what == "road":
                wide = np.array([ROADS.get(a, (0, 0))[1] for a in l.kinds["OBJEKTART"][some]])
                some, wide = some[wide > 0], wide[wide > 0]
            else: wide = np.full(len(some), 3.6 if what == "rail" else 5.0)
            a, b, of = l.pieces(some, 4.0)
            if not len(a): continue
            half = np.zeros(len(l.first), float); half[some] = wide / 2 + (1.0 if what != "water" else 0.0)
            far, k = cKDTree(((a + b) / 2)[:, :2]).query(P[:, :2], 10, distance_upper_bound=9.0)
            ok = np.isfinite(far)
            x, y = np.repeat(np.arange(len(P)), 10)[ok.ravel()], k[ok]
            d = b[y] - a[y]
            t = np.clip(((P[x] - a[y])[:, :2] * d[:, :2]).sum(1) / np.maximum((d[:, :2] ** 2).sum(1), 1e-9), 0, 1)
            q = a[y] + d * t[:, None]
            off, lower = np.hypot(*(q - P[x])[:, :2].T), P[x, 2] - q[:, 2] > 2.0
            hit = lower & (off < half[of[y]])
            i = places[x[hit]]
            if what == "water": self.soft[i] = True
            else: self.hard[i] = True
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
        x = x[x[:, 4] - x[:, 5] > 1.5]
        for i, j, e, n_, _, _, sine in x:
            i, j = int(i), int(j)
            u, v = c.first[i], c.first[i + 1]
            k = int(np.hypot(c.p[u:v, 0] - e, c.p[u:v, 1] - n_).argmin())
            half = (float(max(c.left[c.first[j]], c.right[c.first[j]])) + 1.0) / max(sine, 0.35)
            self.hard[u + max(0, int(k - half)):min(v, u + int(k + half) + 1)] = True

    def on(self, idx, s, long):
        """For a chain's places: which metres are blocked, which better left, and how a pier at a place is turned."""
        m = np.arange(int(round(long)) + 1)
        k = idx[np.clip(np.searchsorted(s, m), 0, len(s) - 1)]
        hard, soft, angle, far = self.hard[k], self.soft[k], self.angle[k], self.far[k]
        wide = float(np.median(self.c.left[idx] + self.c.right[idx]))

        def slant(at_):
            if wide < 7: return 0.0
            i = int(round(at_))
            a, b = max(0, i - 12), min(len(m), i + 13)
            if a >= b or not np.isfinite(far[a:b]).any(): return 0.0
            return float(np.clip(angle[a + int(far[a:b].argmin())], -0.9, 0.9))
        return hard, soft, slant
