"""Bridges: the line they lie on, as the app's own file of all bridges has it (Data/Map/bridges.bin), and what viaducts are made of.

A landmark with "bridge": {"pieces": ["72299C31", …], "room": 20} in landmarks.json stands for those pieces of the survey (first eight digits of their UUIDs; `replaces` has the
same ones). What runs over it takes its height from that file, so the deck of the model has to lie exactly there: `Bridge(id)` gives the lines in the model's frame.

Places are (s, o, z): metres along the axis, metres to its right, metres above sea. The axis is the line a bridge was measured along, and stays (axes.json): the survey's pieces are now and then drawn
the other way round, begin some metres further on or lie half a metre further to the side in the next file, and the places in a script would all be wrong. Only its heights are those of the file of today."""

import functools, importlib.util, json, math, sys
import numpy as np
from . import frame as fr

FILE = fr.HERE.parent.parent / 'Santiago/Resources/Data/Map/bridges.bin'
AXES = json.loads(
    (fr.HERE / 'axes.json').read_text()
)  # {landmark: [[longitude, latitude], …]}; "landmark/1+0": that of its ways 1 and 0 (Bridge.along)
KINDS = ('rail', 'narrow', 'motorway', 'road', 'lane', 'path', 'stairs', 'tram')
MARGIN = dict(
    rail=0.8, narrow=0.6, motorway=0.5, road=0.45, lane=0.35, path=0.15, stairs=0.1, tram=0.3
)  # as BridgeMesh: a deck is drawn this much wider than it was measured
GAUGE = dict(rail=0.7175, narrow=0.5, tram=0.5)
PAINT = 51  # the tone of 'road' and 'motorway': with it they have in the drawn map's light the colour of the ground's picture
ZERO = {
    'taminabruecke': 13.015,
    'kander-viadukt': 7.497,
}  # at how many metres of a bridge's axis its measures begin to count: what was added in front of them has negative ones
PAST = 0.02  # metres a deck goes on beyond an end where another piece begins: no hair's breadth between them
MOST = 2.5  # as BridgeMesh: an end where no other piece goes on comes to the land if it is not further off than so many metres …
ease = lambda gap: min(24.0, max(9.0, abs(gap) * 14))  # … over so many


@functools.lru_cache(1)
def survey():
    sys.path.insert(0, str(fr.HERE.parent))
    s = importlib.util.spec_from_file_location('prove_bridges', fr.HERE.parent / 'prove-bridges.py')
    m = importlib.util.module_from_spec(s)
    s.loader.exec_module(m)
    return m.read(FILE.read_bytes())


def pieces(l):
    """The survey's pieces a landmark stands for: [(id, kind, width, whether another one goes on at its first and at its last end, points in the model's frame)]."""
    f, F, out = survey(), fr.frame(l), []
    for i in l['bridge']['pieces']:
        for n in np.flatnonzero(f['id'] == int(i, 16)):
            p = f['line'][f['first'][n] : f['first'][n + 1]]
            x, y = F.from_lonlat(p[:, 0], p[:, 1])
            out.append(
                (
                    i,
                    KINDS[f['way'][n]],
                    float(f['width'][n]),
                    (bool(f['joined'][n] & 1), bool(f['joined'][n] & 2)),
                    np.stack([x, y, p[:, 2]], 1),
                )
            )
    if len(out) < len(l['bridge']['pieces']):
        raise SystemExit(f"{l['id']}: not all of its pieces are in bridges.bin")
    return out


def beside(l, x, y):
    """Which places lie within `room` metres of a bridge's lines."""
    import shapely

    return shapely.contains_xy(
        shapely.union_all([shapely.LineString(p[4][:, :2]) for p in pieces(l)]).buffer(l['bridge'].get('room', 20)),
        x,
        y,
    )


class Line:
    """A line in space; beyond its ends it goes on straight and level."""

    def __init__(m, pts):
        p = np.asarray(pts, float)
        keep = [0]
        for i in range(1, len(p)):
            if math.dist(p[i][:2], p[keep[-1]][:2]) > 0.05:
                keep.append(i)
        m.p = p[keep]
        d = np.diff(m.p[:, :2], axis=0)
        l = np.hypot(*d.T)
        m.s = np.r_[0, np.cumsum(l)]
        m.d = d / l[:, None]
        m.k = np.ones(len(l))
        m.length = float(m.s[-1])  # (k: how many metres one of `s` is, if it counts another line's: Bridge.aside)

    def z(m, s):
        return float(np.interp(s, m.s, m.p[:, 2]))

    def at(m, s):
        """x, y, and the direction across: to the right, a little longer in a bend so that what runs beside keeps its distance."""
        i = int(np.clip(np.searchsorted(m.s, s, 'right') - 1, 0, len(m.d) - 1))
        q = m.p[i, :2] + m.d[i] * (s - m.s[i]) * m.k[i]
        d = m.d[i]
        for k in (i, i + 1):
            if 0 < k < len(m.d) and abs(m.s[k] - s) < 0.02:
                e = m.d[k - 1] + m.d[k]
                e /= np.hypot(*e)
                d = e / max(0.5, float(e @ m.d[k]))
        return q, np.array([d[1], -d[0]])

    def P(m, s, o, z):
        q, r = m.at(s)
        return (*(q + r * o), z)

    def way(m, s):
        i = int(np.clip(np.searchsorted(m.s, s, 'right') - 1, 0, len(m.d) - 1))
        return m.d[i]

    def turn(m, s):
        """Degrees counter-clockwise by which a part has to be turned (`b.at`) so that its x runs along the line."""
        d = m.way(s)
        return math.degrees(math.atan2(d[1], d[0]))

    def corners(m, tol):
        """The places along it where it bends or changes its slope by more than `tol` metres."""
        p = m.p

        def dp(i, j):
            if j <= i + 1:
                return []
            t = ((m.s[i + 1 : j] - m.s[i]) / (m.s[j] - m.s[i]))[:, None]
            e = np.linalg.norm(p[i + 1 : j] - (p[i] + (p[j] - p[i]) * t), axis=1)
            k = int(np.argmax(e))
            return dp(i, i + 1 + k) + [i + 1 + k] + dp(i + 1 + k, j) if e[k] > tol else []

        return [float(m.s[i]) for i in [0, *dp(0, len(p) - 1), len(p) - 1]]

    def cross(m, q, r):
        """Where the line goes through the plane that stands at q across a direction r (to the right): how far to the right of q, and how high."""
        a = (m.p[:, :2] - q) @ np.array([-r[1], r[0]])
        best = None
        for i in range(len(a) - 1):
            lo, hi = (i == 0), (i == len(a) - 2)
            t = -a[i] / (a[i + 1] - a[i]) if abs(a[i + 1] - a[i]) > 1e-9 else 0.5
            if (t < -1e-9 and not lo) or (t > 1 + 1e-9 and not hi):
                continue
            x = m.p[i, :2] + (m.p[i + 1, :2] - m.p[i, :2]) * t
            z = m.p[i, 2] + (m.p[i + 1, 2] - m.p[i, 2]) * min(1, max(0, t))
            o = float((x - q) @ r) / float(r @ r)
            if best is None or abs(o) < abs(best[0]):
                best = (o, float(z))
        return best

    def to(m, x, y):
        """(s, o) of places: arrays of metres along and to the right of the line."""
        P = np.stack([np.ravel(x), np.ravel(y)], 1)
        far, S, O = np.full(len(P), np.inf), np.zeros(len(P)), np.zeros(len(P))
        for i in range(len(m.d)):
            v = P - m.p[i, :2]
            t = v @ m.d[i]
            o = v @ np.array([m.d[i][1], -m.d[i][0]])
            lo = -np.inf if i == 0 else 0
            hi = np.inf if i == len(m.d) - 1 else (m.s[i + 1] - m.s[i]) * m.k[i]
            c = np.clip(t, lo, hi)
            d = np.hypot(t - c, o)
            k = d < far
            far[k], S[k], O[k] = d[k], m.s[i] + c[k] / m.k[i], np.where(o[k] < 0, -d[k], d[k])
        return S, O


def bank(end, under, behind):
    """How high the land is that an end comes down to: under it, or up to 3 m behind it where that is higher (BridgeMesh.bank)."""
    return under if under >= end - 0.25 else max(under, min(end - 0.06, max(behind(1.5), behind(3.0))))


def eased(p, joined, land):
    """A piece's points as the app draws and rides it (BridgeMesh.settled): where no other piece goes on, its last metres come to the land."""
    q = Line(p)
    n = q.length
    gaps, over = [0.0, 0.0], [9.0, 9.0]
    for k in (0, 1):
        if joined[k]:
            continue
        a, d = q.p[-k], q.d[-k] * (1 if k else -1)
        g = bank(a[2], float(land(a[0], a[1])), lambda t: float(land(*(a[:2] + d * t)))) + 0.06 - a[2]
        gaps[k] = min(g, 0.6) if abs(g) < MOST else 0.0
        if abs(gaps[k]) <= 0.005:
            gaps[k] = 0.0
        over[k] = min(ease(gaps[k]), max(1, n / 2))
    if not any(gaps):
        return q.p
    s = list(q.s)
    for k in (0, 1):
        for t in (
            (i / 5 * min(over[k], n / 2) for i in range(1, 6)) if gaps[k] else ()
        ):  # (only where an end comes down or up; none nearer than 5 cm to another)
            t = n - t if k else t
            i = int(np.searchsorted(s, t))
            if 0.05 < t < n - 0.05 and s[i] - t > 0.05 and t - s[i - 1] > 0.05:
                s.insert(i, t)
    s = np.array(s)
    soft = lambda t, e: (lambda u: u * u * (3 - 2 * u))(np.clip(t / e, 0, 1))
    x, y, z = (np.interp(s, q.s, q.p[:, k]) for k in range(3))
    return np.stack([x, y, z + gaps[0] * (1 - soft(s, over[0])) + gaps[1] * (1 - soft(n - s, over[1]))], 1)


def measured(xy, ways, mean=False):
    """The axis a bridge was measured along (places in the model's frame) at the height the ways have today (lines; mean: that between them, else that of the nearest one that reaches so far, beyond all of them that of the nearest end). It keeps all its own bends."""
    a = Line(np.c_[xy, np.zeros(len(xy))])
    own = set(map(float, a.s))
    ss = []
    for s in sorted({*own, *(float(s) for w in ways for s in a.to(*w.p[:, :2].T)[0])}):
        if not ss or s - ss[-1] > 0.05:
            ss.append(s)
        elif s in own and ss[-1] not in own:
            ss[-1] = s

    def height(s):
        q, r = a.at(s)
        c = []
        for w in ways:
            o, z = w.cross(q, r)
            at = float(w.to(*(q + r * o))[0][0])
            past = max(0.0, -at, at - w.length)
            c.append((past if past > 0.02 else 0.0, abs(o), z))
        return float(np.mean([z for *_, z in c])) if mean else min(c)[2]

    l = Line([(*a.at(s)[0], height(s)) for s in ss])
    l.s = l.s + ss[0]
    return l


class Bridge:
    """A bridge's ways and its axis, the bare ground under it, and the parts it is built of. `b` is the Builder."""

    def __init__(m, id, axis=None):
        """axis: which piece the measures run along: its number; several, [0, 1]: the line between them; '0+1': pieces that go on into each other. Its places are those of axes.json where that has the bridge; else it runs as the survey's piece does."""
        m.flat = {}
        m.l = fr.landmark(id)
        g = np.load(fr.folder(id) / 'ground.npz')
        m.gz, m.gx, m.gy, m.gs = g['z'], float(g['x0']), float(g['y0']), float(g['step'])
        m.ways = [(k, w, j, Line(eased(p, j, m.land))) for _, k, w, j, p in pieces(m.l)]
        join = isinstance(axis, str)
        a = [int(i) for i in axis.split('+')] if join else [axis or 0] if not isinstance(axis, (list, tuple)) else axis
        m.line = m.ways[a[0]][3]
        if join:
            m.line = Line(np.concatenate([m.ways[i][3].p for i in a]))
        elif len(a) > 1:
            rows = []
            for s in m.line.corners(0.02):
                q, r = m.line.at(s)
                c = [m.ways[k][3].cross(q, r) for k in a]
                rows.append((*(q + r * np.mean([o for o, _ in c])), np.mean([z for _, z in c])))
            m.line = Line(rows)
        if id in AXES:
            m.line = measured(
                np.stack(fr.frame(m.l).from_lonlat(*np.array(AXES[id]).T), 1),
                [m.ways[i][3] for i in a],
                not join and len(a) > 1,
            )
        ends = sorted((float(s), j) for w in m.ways for s, j in zip(m.line.to(*w[3].p[[0, -1], :2].T)[0], w[2]))
        zero = ZERO.get(id, 0.0)
        m.s0, m.s1 = ends[0][0] - PAST * ends[0][1] - zero, ends[-1][0] + PAST * ends[-1][1] - zero
        m.line.s = m.line.s - zero

    # -- the land

    def land(m, x, y):
        from scipy.ndimage import map_coordinates

        r = map_coordinates(
            m.gz, [(np.atleast_1d(y) - m.gy) / m.gs, (np.atleast_1d(x) - m.gx) / m.gs], order=1, mode='nearest'
        )
        return r if np.ndim(x) else float(r[0])

    def ground(m, s, o=0.0, along=0.0, across=0.0):
        """The lowest land under a foot so long and so wide."""
        return min(
            m.land(*m.line.P(s + a * along / 2, o + c * across / 2, 0)[:2]) for a in (-1, 0, 1) for c in (-1, 0, 1)
        )

    def z(m, s):
        return m.line.z(s)

    def ends(m, i):
        """From where to where along the axis the deck of one of its ways goes."""
        (s0, j0), (s1, j1) = sorted(
            (float(s), j) for s, j in zip(m.line.to(*m.ways[i][3].p[[0, -1], :2].T)[0], m.ways[i][2])
        )
        return s0 - PAST * j0, s1 + PAST * j1

    def along(m, *i, at=0.0):
        """The same bridge measured along another of its ways (or several that go on into each other), which begins at `at`: a walk below it, a second line that leaves it, a road in two pieces. axes.json has it, too."""
        import copy

        q = copy.copy(m)
        w = [m.ways[k][3] for k in i]
        own = AXES.get(f"{m.l.get('id')}/{'+'.join(map(str, i))}")
        q.line = (
            measured(np.stack(fr.frame(m.l).from_lonlat(*np.array(own).T), 1), w)
            if own
            else w[0]
            if len(w) == 1
            else Line(np.concatenate([l.p for l in w]))
        )
        s = np.concatenate([q.line.to(*l.p[[0, -1], :2].T)[0] for l in w])
        q.s0, q.s1 = float(min(s)) + at, float(max(s)) + at
        if at:
            q.line = copy.copy(q.line)
            q.line.s = q.line.s + at
        return q

    def aside(m, o, s0=None, s1=None):
        """The same bridge measured along a line o(s) metres to the right of its own, for a body that does not lie quite as the survey's line does. Its places are still counted along the bridge's own line."""
        import copy

        q = copy.copy(m)
        ss = np.array([m.s0, *(s for s in m.line.corners(0.02) if m.s0 + 0.1 < s < m.s1 - 0.1), m.s1])
        q.line = l = Line([m.line.P(s, o(s), m.z(s)) for s in ss])
        l.k = np.diff(l.s) / np.diff(ss)
        l.s = ss
        return q

    # -- along the line

    def stations(m, b, s0, s1, step=None, more=()):
        """Where a part that runs along the line needs a cross-section: its corners, every `step` metres, and `more`."""
        out = [
            s0,
            s1,
            *(s for s in m.line.corners(b.pick(0.03, 0.15, 0.6)) if s0 + 0.3 < s < s1 - 0.3),
            *(s for s in more if s0 < s < s1),
        ]
        if step:
            n = max(1, round((s1 - s0) / step))
            out += [s0 + (s1 - s0) * i / n for i in range(1, n)]
        out = sorted(out)
        keep = [out[0]]
        must = {s0, s1, *more}
        for s in out[1:]:
            if s - keep[-1] > 0.25:
                keep.append(s)
            elif s in must and keep[-1] not in must:
                keep[-1] = s
            elif s in must and s - keep[-1] > 1e-6:
                keep.append(s)
        return keep

    def bends(m, b, s0, s1, only=None):
        """Where the other ways on the deck bend or change their slope, measured along this line."""
        out = []
        for i, (_, _, _, l) in enumerate(m.ways):
            if l is m.line or i in m.flat or (only is not None and i not in {m.flat.get(k, k) for k in only}):
                continue
            out += [
                float(s)
                for s in m.line.to(*np.array([l.P(s, 0, 0) for s in l.corners(b.pick(0.03, 0.15, 0.6))])[:, :2].T)[0]
                if s0 + 0.3 < s < s1 - 0.3
            ]
        return out

    def run(m, b, ss, section, mats, closed=True, ends=True, crease=25, tone=None):
        """A cross-section carried along the line. section(s): [(o, z), …], counter-clockwise as seen looking along the line; mats: one material, or one for each side of it ((name, tone) with a tone; None: open)."""
        R = [section(s) for s in ss]
        n = len(R[0])
        k = n if closed else n - 1
        mats = [mats] * k if isinstance(mats, str) else list(mats)
        V = np.array([[m.line.P(s, o, z) for o, z in r] for s, r in zip(ss, R)])
        by = {}
        for j in range(k):
            if mats[j] is None:
                continue
            f = by.setdefault(mats[j], [])
            for i in range(len(ss) - 1):
                a0, c0, a1, c1 = i * n + j, i * n + (j + 1) % n, (i + 1) * n + j, (i + 1) * n + (j + 1) % n
                f += [(a0, a1, c1), (a0, c1, c0)]
        for q, f in by.items():
            name, t = q if isinstance(q, tuple) else (q, tone)
            b.add(V.reshape(-1, 3), f, name, crease, tone=t)
        if closed and ends:
            q = next(q for q in mats if q)
            q = q[0] if isinstance(q, tuple) else q
            q = ends if isinstance(ends, str) else q
            b.face(V[0], q)
            b.face(V[-1][::-1], q)

    def bar(m, b, s0, s1, o0, o1, h0, h1, mat, step=None, ends=True, z=None, more=()):
        """A box along the deck from h0 to h1 metres over its height (z(s): over another line)."""
        z = z or m.z
        m.run(
            b,
            m.stations(b, s0, s1, step, more),
            lambda s: [(o0, z(s) + h0), (o1, z(s) + h0), (o1, z(s) + h1), (o0, z(s) + h1)],
            mat,
            ends=ends,
        )

    def top(m, b, only=None, between='concrete'):
        """What is painted on the deck (flat = {way: another one}: it lies at that one's height): (points(s) from left to right, a material for each strip between two of them). `between`: what lies between the ways."""
        ways = {i: w for i, w in enumerate(m.ways) if only is None or i in only}
        mid = (m.s0 + m.s1) / 2
        at = lambda i, s: m.ways[i][3].cross(*m.line.at(s))
        marks = []
        strips = []
        for i, (k, w, _, _) in ways.items():
            c = at(i, mid)[0]
            add = lambda d0, d1, q, p: (
                strips.append((c + d0, c + d1, q, p)),
                marks.extend([(c + d0, i, d0), (c + d1, i, d1)]),
            )
            if k in ('rail', 'narrow'):
                add(-w / 2 - 0.25, w / 2 + 0.25, 'ballast', 2)
            elif k in ('road', 'lane', 'motorway'):
                add(-w / 2, w / 2, ('motorway' if k == 'motorway' else 'road', PAINT), 1)
                if b.lod == 0:
                    e = 'motorway-edge' if k == 'motorway' else 'road-edge'
                    add(-w / 2 - 0.06, -w / 2 + 0.06, e, 3)
                    add(w / 2 - 0.06, w / 2 + 0.06, e, 3)
            elif k == 'tram':
                pass
            else:
                add(-w / 2, w / 2, 'paving', 1)
            if k in GAUGE and b.lod == 0:
                r = 'rail-in-road' if k == 'tram' else 'rail'
                add(-GAUGE[k] - 0.045, -GAUGE[k] + 0.045, r, 4)
                add(GAUGE[k] - 0.045, GAUGE[k] + 0.045, r, 4)
        marks.sort()
        mats = []
        for (a, *_), (c, *_) in zip(marks, marks[1:]):
            on = [q for q in strips if q[0] <= (a + c) / 2 <= q[1]]
            mats.append(max(on, key=lambda q: q[3])[2] if on else between)

        def points(s):
            here = {i: at(i, s) for i in {*ways, *(m.flat.get(i, i) for i in ways)}}
            high = {i: here[m.flat.get(i, i)][1] for i in ways}
            o = np.maximum.accumulate([here[i][0] + d for _, i, d in marks])
            return [(float(q), high[i]) for q, (_, i, _) in zip(o, marks)]

        return points, mats

    def deck(
        m,
        b,
        left,
        right,
        thick,
        mat='concrete',
        kerb=(0.0, 0.0),
        rim=0.3,
        s0=None,
        s1=None,
        step=None,
        soffit=None,
        more=(),
        only=None,
        between=None,
        edge=None,
        shade=0,
    ):
        """The deck: what runs on it at the survey's height, a kerb or a wall along both edges, and its body.
        left, right: metres to the edges (numbers, or functions of s; left counts positive); kerb: (metres high, metres wide) for both, or one for each side; soffit(s): [(o, metres below the deck), …] from left to right, the underside, else flat.
        shade: the tone of what one walks on where it lies under a roof (the app has no shadow in there), instead of the ways' own."""
        s0, s1 = m.s0 if s0 is None else s0, m.s1 if s1 is None else s1
        points, mats = m.top(b, only, between or mat)
        if shade:
            mats = [('paving', shade)] * len(mats)
            between = (between or mat, shade)
        f = lambda v: v if callable(v) else (lambda s: v)
        L, R = f(left), f(right)
        kl, kr = kerb if isinstance(kerb[0], (list, tuple)) else (kerb, kerb)

        def section(s):
            p = points(s)
            z = m.z(s)
            l, r = -L(s), R(s)
            p = [(min(max(o, l + kl[1]), r - kr[1]), h) for o, h in p]
            zl, zr = p[0][1], p[-1][1]
            low = [(o, z - d) for o, d in soffit(s)] if soffit else [(l, z - thick), (r, z - thick)]
            return (
                low
                + [(r, zr + kr[0]), (r - kr[1], zr + kr[0]), (r - kr[1], zr)]
                + p[::-1]
                + [(l + kl[1], zl), (l + kl[1], zl + kl[0]), (l, zl + kl[0])]
            )

        n = len(soffit(s0)) if soffit else 2
        e = edge or mat
        m.run(
            b,
            m.stations(b, s0, s1, step, [*more, *m.bends(b, s0, s1, only)]),
            section,
            [mat] * (n - 1) + [mat, e, e, between or mat] + mats[::-1] + [between or mat, e, e, mat],
            ends=mat,
        )

    # -- what stands under it

    def tower(m, b, s, levels, mat, o=0.0, cap=True, turn=0.0, bottom=False):
        """A pier with its middle at s: levels from its foot up [(z, along, across), …]. A foot of None stands in the land, 2.5 m down."""
        q, r = m.line.at(s)
        r = r / np.hypot(*r)
        d = np.array([-r[1], r[0]])
        if turn:
            c, k = math.cos(math.radians(turn)), math.sin(math.radians(turn))
            r, d = r * c - d * k, d * c + r * k
        q = q + r * o
        lv = [((m.ground(s, o, a, c) - 2.5) if z is None else z, a, c) for z, a, c in levels]
        lv = [v for i, v in enumerate(lv) if i == 0 or v[0] > lv[0][0] + 0.01]
        b.rings(
            [
                [(*(q + d * a * x / 2 + r * c * y / 2), z) for x, y in ((-1, 1), (-1, -1), (1, -1), (1, 1))][::-1]
                for z, a, c in lv
            ],
            mat,
            cap1=mat if cap else None,
            cap0=mat if bottom else None,
        )

    def shaft(m, b, levels, mat, cap=True, bottom=False):
        """A leg that leans or widens as it likes: levels from its foot up [(z, from, to along the line, from, to across), …]; a foot of None stands in the land, 2.5 m down."""
        lv = [
            ((m.ground((p + q) / 2, (u + v) / 2, q - p, v - u) - 2.5) if z is None else z, p, q, u, v)
            for z, p, q, u, v in levels
        ]
        lv = [v for i, v in enumerate(lv) if i == 0 or v[0] > lv[0][0] + 0.01]
        b.rings(
            [[m.line.P(p, u, z), m.line.P(p, v, z), m.line.P(q, v, z), m.line.P(q, u, z)] for z, p, q, u, v in lv],
            mat,
            cap1=mat if cap else None,
            cap0=mat if bottom else None,
        )

    def pier(m, b, s, top, along, across, mat, lean=(0.02, 0.02), o=0.0, foot=None, head=None, cap=True):
        """A plain pier from the land up to `top`, `along` × `across` metres there and wider by `lean` for each metre down. head: (metres high, metres out), a ledge at its top."""
        g = m.ground(s, o, along, across) - 2.5 if foot is None else foot
        h = top - g
        if h <= 0.3:
            return
        lv = [(g, along + 2 * lean[0] * h, across + 2 * lean[1] * h)]
        if head and b.lod < 2:
            y, x = head
            lv += [
                (top - y, along + 2 * lean[0] * y, across + 2 * lean[1] * y),
                (top - y + 0.01, along + 2 * x, across + 2 * x),
            ]
            lv.append((top, along + 2 * x, across + 2 * x))
        else:
            lv.append((top, along, across))
        m.tower(b, s, lv, mat, o, cap)

    def dam(m, b, s0, s1, left, right, top, mat, lean=(0.0, 0.0), step=3.0, deep=1.5):
        """The solid end of a bridge, between its last arch and where its line comes to the land: a wall on both sides, down into the land. top(s): its upper edge; lean: how much further out for each metre down, left and right."""
        near = b.pick(step / 2, step, s1 - s0)
        low = lambda s, o: float(
            np.min(
                m.land(
                    *np.array(
                        [
                            m.line.P(u, o, 0)[:2]
                            for u in np.linspace(max(s0, s - near), min(s1, s + near), 3 + int(near))
                        ]
                    ).T
                )
            )
        )  # (the land may dip between two cross-sections)

        def section(s):
            t = top(s)
            g = [min(t - 0.5, low(s, o) - deep) for o in (-left, right)]
            return [(-left - lean[0] * (t - g[0]), g[0]), (right + lean[1] * (t - g[1]), g[1]), (right, t), (-left, t)]

        m.run(b, m.stations(b, s0, s1, b.pick(step, 2 * step, None)), section, [None, mat, mat, mat])

    @staticmethod
    def arc(s0, s1, spring, crown, n, shape='round'):
        """Points (s, z) of an arch from one springing to the other: 'round' (a part of a circle, half a one if it is as high as half as wide), 'ellipse', 'parabola', or a number: flat, with its corners rounded over so many metres (the haunches of a girder)."""
        a, h, c = (s1 - s0) / 2, crown - spring, (s0 + s1) / 2
        if not isinstance(shape, str):
            k = max(1, n // 2)
            q = [
                (shape * (1 - math.cos(math.pi / 2 * i / k)), spring + h * math.sin(math.pi / 2 * i / k))
                for i in range(k + 1)
            ]
            return [(s0 + u, v) for u, v in q] + [(s1 - u, v) for u, v in q[::-1]]
        if shape == 'parabola':
            return [(c + a * t, spring + h * (1 - t * t)) for t in np.linspace(-1, 1, n + 1)]
        if shape == 'ellipse' or h > a * 0.99:
            return [(c - a * math.cos(math.pi * i / n), spring + h * math.sin(math.pi * i / n)) for i in range(n + 1)]
        r = (a * a + h * h) / (2 * h)
        f = math.asin(min(1, a / r))
        return [(c + r * math.sin(f * t), crown - r + r * math.cos(f * t)) for t in np.linspace(-1, 1, n + 1)]

    def arcade(
        m,
        b,
        arches,
        s0,
        s1,
        left,
        right,
        top,
        mat,
        lean=0.0,
        n=(12, 6, 3),
        shape='round',
        soffit=True,
        crease=30,
        ends=False,
    ):
        """The walls over a row of arches [(s0, s1, spring, crown), …] with the arches' undersides: a body from s0 to s1 whose upper edge is top(s). Between two arches it ends at the springing: piers go there.
        left, right: metres to its faces at the top; lean: how much wider for each metre down (or a pair: left, right)."""
        la, lb = lean if isinstance(lean, (list, tuple)) else (lean, lean)
        n = n if isinstance(n, int) else b.pick(*n)
        low = []
        last = None
        for i, (a, c, spring, crown, *kind) in enumerate(arches):
            if i == 0 and a > s0 + 0.01:
                low.append((s0, spring))
            if last is not None and abs(last - spring) > 0.02 and i:
                x = (low[-1][0] + a) / 2
                low += [(x - 0.005, last), (x + 0.005, spring)]
            low += m.arc(a, c, spring, crown, n, kind[0] if kind else shape)
            last = spring
        if low[-1][0] < s1 - 0.01:
            low.append((s1, last))
        for s in m.line.corners(b.pick(0.03, 0.15, 0.6)):  # (its own bends, too)
            i = next((i for i in range(1, len(low)) if low[i - 1][0] + 0.2 < s < low[i][0] - 0.2), None)
            if i:
                (u, v), (x, y) = low[i - 1], low[i]
                low.insert(i, (s, v + (y - v) * (s - u) / (x - u)))
        for i in range(1, len(low)):
            if low[i][0] - low[i - 1][0] < 1e-4:
                low[i] = (low[i - 1][0] + 1e-4, low[i][1])
        t = [top(s) for s, _ in low]
        V = (
            [m.line.P(s, -left - la * (h - z), z) for (s, z), h in zip(low, t)]
            + [m.line.P(s, -left, h) for (s, _), h in zip(low, t)]
            + [m.line.P(s, right, h) for (s, _), h in zip(low, t)]
            + [m.line.P(s, right + lb * (h - z), z) for (s, z), h in zip(low, t)]
        )
        k = len(low)
        f, g = [], []
        for i in range(k - 1):
            f += [
                (k + i, k + i + 1, i),
                (i, k + i + 1, i + 1),
                (2 * k + i + 1, 2 * k + i, 3 * k + i + 1),
                (3 * k + i + 1, 2 * k + i, 3 * k + i),
            ]
            g += [(3 * k + i, i, 3 * k + i + 1), (3 * k + i + 1, i, i + 1)]
        b.add(V, f, mat, 12)
        if soffit:
            b.add(V, g, mat, crease)
        if ends:
            b.face([V[0], V[3 * k], V[2 * k], V[k]], mat)
            b.face([V[2 * k - 1], V[3 * k - 1], V[4 * k - 1], V[k - 1]], mat)

    def rib(m, b, up, low, o0, o1, mat, crease=25, ends=True):
        """A bent band seen from the side: points (s, z) along its upper and along its lower edge, from o0 to o1 across (numbers, or functions of the height)."""
        f, g = (v if callable(v) else (lambda z, v=v: v) for v in (o0, o1))
        R = [
            [
                m.line.P(u[0], f(u[1]), u[1]),
                m.line.P(v[0], f(v[1]), v[1]),
                m.line.P(v[0], g(v[1]), v[1]),
                m.line.P(u[0], g(u[1]), u[1]),
            ]
            for u, v in zip(up, low)
        ]
        V = np.array(R).reshape(-1, 3)
        by = [[], []]
        for i in range(len(R) - 1):
            for j in range(4):
                a0, c0, a1, c1 = 4 * i + j, 4 * i + (j + 1) % 4, 4 * i + 4 + j, 4 * i + 4 + (j + 1) % 4
                by[j % 2] += [(a0, a1, c1), (a0, c1, c0)]
        for f, c in zip(by, (0, crease)):
            b.add(V, f, mat, c)
        if ends:
            b.face(R[0], mat)
            b.face(R[-1][::-1], mat)

    def stick(m, b, p, q, w, out, d=0.1, mat='steel', caps=False):
        """A flat bar from p to q (s, o, z) as one sees it from the side `out` (along, right, up): w wide, its back a ridge (six triangles). caps: True, or 'q' for the end at q alone."""
        s = (p[0] + q[0]) / 2
        e = m.line.way(s)
        r = np.array([e[1], -e[0]])
        o = np.array([*(e * out[0] + r * out[1]), out[2]])
        p, q = np.array(m.line.P(*p)), np.array(m.line.P(*q))
        t = q - p
        o = o - t * (o @ t) / (t @ t)
        o /= np.linalg.norm(o)
        k = np.cross(t, o)
        k *= w / 2 / np.linalg.norm(k)
        b.add(
            [p - k, p + k, p - o * d, q - k, q + k, q - o * d],
            [(0, 1, 4), (0, 4, 3), (1, 2, 5), (1, 5, 4), (2, 0, 3), (2, 3, 5)]
            + ([(0, 2, 1)] if caps is True else [])
            + ([(3, 4, 5)] if caps else []),
            mat,
        )

    def beam(m, b, p, q, w, h, mat, caps=True):
        b.beam(m.line.P(*p), m.line.P(*q), w, h, mat, caps=caps)

    def rail(m, b, s0, s1, o, h=1.05, step=2.5, mat='steel', base=0.0, rows=(1.0, 0.5), w=0.07, z=None, more=()):
        """A railing `base` metres over the deck: near all of it, further away its upper bar. more: places where it follows a height of its own."""
        if b.lod == 2:
            return
        z0, f0 = z or m.z, o if callable(o) else (lambda s: o)
        ss = m.stations(b, s0, s1, more=[s for s in more if s0 < s < s1])
        F, H = [f0(s) for s in ss], [z0(s) for s in ss]
        f, z = (
            (lambda s: float(np.interp(s, ss, F))),
            (lambda s: float(np.interp(s, ss, H))),
        )  # (the posts stand where the bars run, straight from station to station)
        for r in rows if b.lod == 0 else rows[:1]:
            e = w / 2 if b.lod == 0 else 0.07
            m.run(
                b,
                ss,
                lambda s: [
                    (f(s) - e, z(s) + base + h * r - 2 * e),
                    (f(s) + e, z(s) + base + h * r - 2 * e),
                    (f(s), z(s) + base + h * r),
                ],
                mat,
                ends=False,
                crease=0,
            )
        if b.lod == 0:
            n = max(1, round((s1 - s0) / step))
            for i in range(n + 1):
                s = s0 + (s1 - s0) * i / n
                k = 1 if f(s) > 0 else -1
                m.stick(
                    b,
                    (s, f(s) + k * 0.03, z(s) + base - 0.05),
                    (s, f(s) + k * 0.03, z(s) + base + h),
                    w,
                    (0, k, 0),
                    w,
                    mat,
                    caps='q',
                )

    def mast(m, b, s, o, h, to=0.0, mat='steel', wire=5.6, r=0.11, base=-0.3):
        """A mast of the overhead line, h metres over the rails, with its arm to the track at `to` (None: a bare pole)."""
        if b.lod == 2:
            return
        x, y, z = m.line.P(s, o, m.z(s))
        b.lathe(x, y, [(r, z + base), (r * 0.8, z + h), (0, z + h + 0.02)], mat, b.pick(6, 12), 60)
        if base < -0.35:
            k = 1 if o > 0 else -1
            m.beam(
                b, (s, o + k * 0.1, z + base + 0.12), (s, o - k * 1.1, z + base + 0.12), 0.2, 0.24, mat
            )  # (it stands beside the deck, on a bracket)
        if b.lod == 0 and to is not None:
            m.beam(b, (s, o, z + wire + 0.9), (s, to, z + wire + 0.75), 0.07, 0.07, mat)
            m.beam(b, (s, o, z + wire), (s, o + (to - o) * 0.75, z + wire + 0.75), 0.05, 0.05, mat)
