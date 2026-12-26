"""What holds each bridge, for `make-bridges.py`: where its piers stand, how thick they are and how they are turned, the feet of its great arch, its pylons.

Known are 27,000 pillars of the cadastral survey (`bridge_sources.py`), some 200 of OpenStreetMap's, and the spans that are published (`bridges-known.json`). Where none is known they are worked out (`worked_out`): at the distances
those that are known have, and never in a road, on a track or in a small river that runs below."""
import collections, math
import numpy as np
from bridge_file import Build, FOOT, PIER, PYLON, Support
from bridge_gaps import run
from swiss_land import surface

# A deck that is no higher over the land than this at a place shows no pier there.
LOW = 2.0
# Metres a pillar may stand out from under its deck (a cap, an edge drawn from another survey), and how near to an end it is no longer a pier but the abutment.
OUT, ABUTMENT = 1.0, 1.5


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
        # (the longer side is the one across where it looks that way more than along)
        along, across = ax * d[0] + ay * d[1], ax * d[1] - ay * d[0]
        if abs(across) >= abs(along): long, wide, turn = b, a, math.atan(along / across) if across else 0
        else: long, wide, turn = a, b, -math.atan(across / along)
        out[n].append(Support(PYLON if all_[x][7] == "pylon" else PIER, s, beside, long, wide, 0.0 if is_round else turn, 0.0, bool(is_round)))
    return {n: sorted(v, key=lambda s: (s.at, s.beside)) for n, v in out.items()}
