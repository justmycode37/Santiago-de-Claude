"""How wide the bridges are, for `make-bridges.py`: the survey's lines have a class of road, not the bridge. Its outline is in the cadastral survey where that is open, or in OpenStreetMap (`bridge_sources.py`), with footways and parapets: a town's bridge is twice as wide as
its roadway (Lorrainebrücke in Bern: 18 m, and 9 m of a road "8m Strasse")."""

import numpy as np

# Metres a bridge may reach beyond the usual edge on one side (footways, cycle lanes, a platform); what is wider is the outline of something else, or of several bridges.
MORE = 7.0
# How much of a line has to lie in outlines for them to be its own, not of one that crosses it.
SHARE = 0.55
# Metres from an end in which the outline's wings and slanting ends are not looked at.
END = 4.0


def reach(carriers, rings, step=3):
    """How far the outline round it reaches to the left and to the right of every place of the carriers (`bridge_build.Carriers`), not a number where none is its own.
    - Returns: left, right, one for each of `carriers.p`"""
    from scipy.spatial import cKDTree

    n, left, right = len(carriers.p), np.full(len(carriers.p), np.nan), np.full(len(carriers.p), np.nan)
    if not rings:
        return left, right
    # The outlines' edges in parts of 6 m at most, each with its outline.
    a = np.concatenate([r[:-1, :2] for r in rings])
    b = np.concatenate([r[1:, :2] for r in rings])
    ring = np.repeat(np.arange(len(rings)), [len(r) - 1 for r in rings])
    k = np.maximum(1, np.ceil(np.hypot(*(b - a).T) / 6)).astype(int)
    i = np.repeat(np.arange(len(k)), k)
    j = (np.arange(len(i)) - np.repeat(np.concatenate([[0], np.cumsum(k)[:-1]]), k))[:, None]
    d = (b - a)[i] / k[i][:, None]
    a, b, ring = a[i] + d * j, a[i] + d * (j + 1), ring[i]
    tree = cKDTree((a + b) / 2)
    # Every few metres, and near an end every one.
    s, of = carriers.s, carriers.of
    some = np.flatnonzero((np.round(s) % step == 0) | (s < END) | (carriers.long[of] - s < END))
    rows = []
    for u in range(0, len(some), 40_000):
        x = some[u : u + 40_000]
        wide = np.maximum(carriers.left[x], carriers.right[x]) + MORE + 4
        near = tree.query_ball_point(carriers.p[x, :2], np.hypot(wide, 3))
        m = np.fromiter(map(len, near), int, len(near))
        if not m.sum():
            continue
        q, e = np.repeat(x, m), np.concatenate([np.asarray(v, int) for v in near if len(v)])
        p, d = carriers.p[q, :2], carriers.d[q]
        # (metres ahead and to the right of the place, of both ends of the edge)
        ahead = lambda v: ((v - p) * d).sum(1)
        beside = lambda v: (v - p)[:, 0] * d[:, 1] - (v - p)[:, 1] * d[:, 0]
        f, g = ahead(a[e]), ahead(b[e])
        cut = (f <= 0) != (g <= 0)
        q, e, f, g = q[cut], e[cut], f[cut], g[cut]
        p, d = p[cut], d[cut]
        o = beside(a[e]) + (beside(b[e]) - beside(a[e])) * f / (f - g)
        # (all of them up to there: beyond it some are not found, and it could not be said what is inside)
        on = np.abs(o) < np.maximum(carriers.left[q], carriers.right[q]) + MORE + 4
        rows.append(np.column_stack([q, ring[e], o])[on])
    if not rows:
        return left, right
    r = np.concatenate(rows)
    if not len(r):
        return left, right
    r = r[np.lexsort([r[:, 2], r[:, 1], r[:, 0]])]
    # For each place and outline: it is inside if there is an odd number of edges to its left; and the nearest to either side.
    first = np.flatnonzero(np.r_[True, (np.diff(r[:, 0]) != 0) | (np.diff(r[:, 1]) != 0)])
    at, whose = r[first, 0].astype(int), r[first, 1].astype(int)
    to_left = np.add.reduceat(r[:, 2] < 0, first)
    count = np.diff(np.r_[first, len(r)])
    inside = (to_left % 2 == 1) & ((count - to_left) % 2 == 1)
    lo, hi = -r[first[inside] + to_left[inside] - 1, 2], r[first[inside] + to_left[inside], 2]
    at, whose = at[inside], whose[inside]
    # Of several round a place that which more of the line lies in.
    n_of = len(carriers.long)
    pair, back, much = np.unique(of[at].astype(np.int64) * len(rings) + whose, return_inverse=True, return_counts=True)
    order = np.lexsort([-much[back], at])
    order = order[np.r_[True, np.diff(at[order]) != 0]] if len(order) else order
    at, whose, lo, hi = at[order], whose[order], lo[order], hi[order]
    asked = np.bincount(of[some], minlength=n_of)
    its = np.bincount(of[at], minlength=n_of) >= SHARE * asked
    # (one outline round two that cross each other is the upper one's)
    high = np.full(len(rings), -np.inf)
    good = its[of[at]]
    np.maximum.at(high, whose[good], carriers.p[at[good], 2])
    good &= carriers.p[at, 2] > high[whose] - 6
    left[at[good]], right[at[good]] = lo[good], hi[good]
    return left, right


def beside(carriers, reach_=30.0, high=3.0):
    """How much room there is to the left and to the right of every place before the next one at that height begins: up to halfway between the usual edges of the two.
    - Returns: left, right, infinite where nothing is"""
    from scipy.spatial import cKDTree

    some = np.flatnonzero(np.round(carriers.s) % 3 == 0)
    left, right = np.full(len(carriers.p), np.inf), np.full(len(carriers.p), np.inf)
    P, D, of = carriers.p[some], carriers.d[some], carriers.of[some]
    pairs = cKDTree(P[:, :2]).query_pairs(reach_, output_type="ndarray")
    pairs = pairs[of[pairs[:, 0]] != of[pairs[:, 1]]]
    pairs = pairs[np.abs(P[pairs[:, 0], 2] - P[pairs[:, 1], 2]) < high]
    for x, y in ((pairs[:, 0], pairs[:, 1]), (pairs[:, 1], pairs[:, 0])):
        u = P[y, :2] - P[x, :2]
        ahead, o, same = (u * D[x]).sum(1), u[:, 0] * D[x, 1] - u[:, 1] * D[x, 0], (D[x] * D[y]).sum(1)
        ok = (np.abs(ahead) < 2) & (np.abs(same) > 0.7) & (np.abs(o) > 0.5)
        i, j, o, same = some[x[ok]], some[y[ok]], o[ok], same[ok]
        # (its edge towards this one)
        towards = np.where((o > 0) == (same > 0), carriers.left[j], carriers.right[j])
        for side, to, own in ((left, o < 0, carriers.left), (right, o > 0, carriers.right)):
            np.minimum.at(side, i[to], np.maximum(own[i[to]], (own[i[to]] + np.abs(o[to]) - towards[to]) / 2))
    return left, right


def widened(carriers, rings_of):
    """The edges of the carriers as the outlines have them.
    - Parameter rings_of: lists of outlines, the best source first
    - Returns: left, right at every place of `carriers.p`; and for each carrier which source it is of (-1: none, the usual edges)"""
    n = len(carriers.long)
    source, L, R = np.full(n, -1), carriers.left.copy(), carriers.right.copy()
    room = beside(carriers)
    for k, rings in enumerate(rings_of):
        a, b = reach(carriers, rings)
        for i in np.flatnonzero((source < 0) & (np.bincount(carriers.of[np.isfinite(a)], minlength=n) > 0)):
            u, v = carriers.first[i], carriers.first[i + 1]
            s, l, r = carriers.s[u:v], a[u:v], b[u:v]
            known = np.isfinite(l)
            inner = known & (s >= min(END, s[-1] / 3)) & (s <= s[-1] - min(END, s[-1] / 3))
            if not inner.any():
                inner = known
            usual = carriers.left[u:v] + carriers.right[u:v]
            # (much narrower than what runs on it, or much wider: it is of something else)
            total = np.median((l + r)[inner]) / np.median(usual)
            if total < 0.6:
                continue
            source[i] = k
            for own, new, side in ((L, l, 0), (R, r, 1)):
                w = np.interp(s, s[inner], _calm(new[inner]))
                usual = own[u:v].copy()
                free = room[side][u:v]
                w = np.minimum(w, usual + MORE)
                # (the room is known every 3 m: the least of what is near)
                free = -_most(-np.where(np.isfinite(free), free, 1e3), 3)
                own[u:v] = np.minimum(w, np.maximum(free, usual))
    return L, R, source


def _calm(v, n=5):
    """Without what only one or two places have: a stair beside it, a corner."""
    from scipy.ndimage import median_filter

    return median_filter(v, min(n, len(v) | 1), mode="nearest")


def _most(v, n):
    from scipy.ndimage import maximum_filter1d

    return maximum_filter1d(v, 2 * n + 1, mode="nearest")
