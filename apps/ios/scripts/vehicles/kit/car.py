"""A vehicle's cars: each a body with its painted faces, and what is on, under and beside it. See ../README.md."""

from contextlib import contextmanager
import numpy as np
from . import shape as S
from .paint import Canvas, shade

REGISTRY = {}
#: No painted lines of their own, but the dark under a car and the usual greys of what is on roofs.
DARK, STEEL, ROOFGEAR, RUBBER = '#26282a', '#8d9296', '#b3b7ba', '#1b1c1e'


def vehicle(id, **k):
    """@vehicle('sbb-rabe511') over a function that is given the `Vehicle` and adds its cars."""

    def keep(f):
        REGISTRY[id] = (f, k)
        return f

    return keep


class Vehicle:
    def __init__(self, id, px=40, notes=''):
        self.id, self.px, self.cars, self.notes = id, px, [], notes

    def car(self, name, length, width, height, z0=0.35, px=None, **k):
        c = Car(self, name, length, width, height, z0, px or self.px, **k)
        self.cars.append(c)
        return c


class Car:
    """`length` from end to end of the body, `height` of the roof over the rail (road), `z0` where the body's lower edge is.

    Canvases: `side` (the right one; the left is the same mirrored, so what is at the front is at the front on both), `left` (only if it is touched: paint it as if one could
    see it through the car, x = metres from the rear), `front`, `rear` and `roof`. `px`: pixels a metre, fewer where the car would not fit on a page. Paint `side` over its whole height: from z0 up over the round of the roof."""

    def __init__(self, v, name, length, width, height, z0, px, join=None):
        self.v, self.name, self.length, self.width, self.height, self.z0, self.px = (
            v,
            name,
            float(length),
            float(width),
            float(height),
            float(z0),
            min(px, 1010 / length),
        )
        px = self.px
        L, w = self.length, self.width / 2
        self.side, self.left = Canvas(0, L, z0, height, px), Canvas(0, L, z0, height, px)
        self.front, self.rear = Canvas(-w, w, z0, height, px), Canvas(-w, w, z0, height, px)
        self.roof = Canvas(0, L, -w, w, px, '#a9adb0')
        self.mesh = [S.Mesh(), S.Mesh()]
        self.doors = []
        self.shell = None
        self.lean = 0.0
        self.nose = self.tail = None
        #: Its own bogies (where, metres between the axles); whether it shares one with the next car at its rear and at its front; what stays level (`level`).
        self.bogies, self.shared, self.turns = [], [0, 0], []
        #: What joins it to the next car: how wide, from which height to which (None: as wide as rubber gangways of coaches are). False: nothing.
        self.join = join

    # -- the body
    def body(self, profile, nose=None, tail=None, radius=0.12, n=4, front_from=0.62, roof_from=0.72, end=0.04):
        """`profile`: the right half of the cross-section, [(half width, z[, radius]), ...] from the floor to the middle of the roof (0, height). `nose` / `tail`: a `Nose` where
        there is a cab, None for a flat end. Which picture a face gets goes by where it looks: ahead by more than `front_from`: front; up by more than `roof_from`: roof; else a side."""
        p = [tuple(q) for q in profile]
        p = ([(0, p[0][1])] if p[0][0] > 0 else []) + p
        z0, z1 = p[0][1], p[-1][1]
        L = self.length
        self.nose, self.tail = nose, tail
        for lod in (0, 1):
            prof = S.rounded(p, radius, n if lod == 0 else 1)
            R = []

            def rings(end_, at):
                if end_ is None:
                    e = end if lod == 0 else 0
                    return (
                        [
                            (at(0), S.ring(prof, 1 - e / self.width * 2, z0 + e, z1 - e, z0, z1)),
                            (at(e), S.ring(prof, 1, z0, z1, z0, z1)),
                        ]
                        if e
                        else [(at(0), S.ring(prof, 1, z0, z1, z0, z1))]
                    )
                return [(at(d), S.ring(prof, w, lo, hi, z0, z1)) for d, w, lo, hi in end_.rings(z0, z1, lod)]

            R = rings(tail, lambda d: d) + rings(nose, lambda d: L - d)[::-1]
            P, F = S.loft(R)
            self._skin(P, F, lod, front_from, roof_from)
            if lod == 0:
                self.shell = (P, F)
        # (how much the front leans back: for the simple shape far away)
        self.lean = (
            float(
                min(
                    3.0,
                    sum(
                        np.interp(q, [z for _, z in sorted(nose.top)], [d for d, _ in sorted(nose.top)])
                        for q in (z0 + (z1 - z0) * 0.85,)
                    ),
                )
            )
            if nose
            else 0.0
        )
        return self

    def _skin(self, P, F, lod, front_from=0.62, roof_from=0.72, shade_=None):
        n = np.cross(P[F[:, 1]] - P[F[:, 0]], P[F[:, 2]] - P[F[:, 0]])
        l = np.linalg.norm(n, axis=1)
        ok = l > 1e-9
        # (a loft's triangles come in pairs: both take the same picture, or the edges between two pictures would have teeth)
        two = len(n) // 2 * 2
        both = n[:two:2] + n[1:two:2]
        n[:two:2] = both
        n[1:two:2] = both
        n = n / np.maximum(np.linalg.norm(n, axis=1), 1e-12)[:, None]
        F, n = F[ok], n[ok]
        face = np.where(
            n[:, 0] > front_from,
            'front',
            np.where(
                n[:, 0] < -front_from,
                'rear',
                np.where(n[:, 2] > roof_from, 'roof', np.where(n[:, 1] > 0, 'left', 'side')),
            ),
        )
        C = P[F].reshape(-1, 3)
        of = np.repeat(face, 3)
        self.mesh[lod].add(P, F, 0, uv=np.zeros((len(C), 2)), crease=42)
        p = self.mesh[lod].parts[-1]
        self.mesh[lod].parts[-1] = (p[0], p[1], of, 'face', p[4], np.where(p[0][:, 2] < self.z0 + 0.02, 0.55, 1.0))

    def painted(self, P, F, lods=(0, 1), **k):
        """Any other shape in the car's own picture, as the body has it at that place (a dome, a spoiler)."""
        for l in lods:
            self._skin(np.asarray(P, float), np.asarray(F), l, **k)
        return self

    def add(self, P, F, colour, gloss=0.0, lods=(0,), mat=1, shade=1.0, crease=38):
        """Any shape in one plain colour. `lods`: 0 near, 1 further away; the size of today's box beyond that has only the painted faces."""
        for l in lods:
            self.mesh[l].add(P, F, mat, colour=colour, gloss=gloss, shade=shade, crease=crease)
        return self

    def on(self, y, z, front=True):
        """Where the front (or rear) of the body is at (y, z): its x."""
        P, F = self.shell
        A, B, C = P[F[:, 0]], P[F[:, 1]], P[F[:, 2]]
        p = np.array([y, z])
        a, b, c = A[:, 1:], B[:, 1:], C[:, 1:]
        v0, v1, v2 = b - a, c - a, p - a
        d = v0[:, 0] * v1[:, 1] - v1[:, 0] * v0[:, 1]
        ok = np.abs(d) > 1e-9
        d = np.where(ok, d, 1)
        u = (v2[:, 0] * v1[:, 1] - v1[:, 0] * v2[:, 1]) / d
        w = (v0[:, 0] * v2[:, 1] - v2[:, 0] * v0[:, 1]) / d
        hit = ok & (u >= -1e-6) & (w >= -1e-6) & (u + w <= 1 + 1e-6)
        x = A[:, 0] + u * (B[:, 0] - A[:, 0]) + w * (C[:, 0] - A[:, 0])
        return float(x[hit].max() if front else x[hit].min()) if hit.any() else (self.length if front else 0.0)

    @contextmanager
    def level(self, x, z):
        """What is added meanwhile stays level however steep the way is, and turns about an axle at (x, z). Four a car at most, all at the same height."""
        self.turns.append((float(x), float(z)))
        n = [len(m.parts) for m in self.mesh]
        yield
        for m, k in zip(self.mesh, n):
            m.turns.update({i: len(self.turns) for i in range(k, len(m.parts))})

    # -- lamps
    def lamps(self, places, r=0.09, front=True, n=10, bar=None):
        """Lamps on an end, at [(y, z), ...] (y to the left; give one side, the other is the same): white while this end leads, red while it is the last. `bar` = (wide, high): flat strips."""
        for y, z in places:
            for s in (1, -1) if y else (1,):
                x = self.on(s * y, z, front) + (0.02 if front else -0.02)
                d = 1 if front else -1
                if bar:
                    w, h = bar
                    q = [
                        (s * y - w / 2, z - h / 2),
                        (s * y + w / 2, z - h / 2),
                        (s * y + w / 2, z + h / 2),
                        (s * y - w / 2, z + h / 2),
                    ]
                    P = np.array([(self.on(a, b, front) + 0.02 * d, a, b) for a, b in q])
                    F = np.array([(0, 1, 2), (0, 2, 3)]) if front else np.array([(0, 2, 1), (0, 3, 2)])
                else:
                    P, F = S.disc((x, s * y, z), r, 'x', d, n)
                self.add(P, F, '#ffffff', gloss=0.5, lods=(0, 1), mat=2 if front else 3)
        return self

    # -- roofs
    def gear(self, x0, x1, wide, high, z=None, colour=ROOFGEAR, y=0.0, bevel=0.08, lods=(0, 1)):
        """A box on the roof (air conditioning, converters), from x0 to x1. `z`: its foot; else it stands on the roof."""
        z = self.height - 0.12 if z is None else z
        P, F = S.box(x0, x1, y - wide / 2, y + wide / 2, z, z + high, bevel)
        return self.add(P, F, colour, lods=lods)

    def fairing(self, x0, x1, wide, high, slope=0.6, z=None, colour=None):
        """A long hood over a roof's gear with sloping ends; colour None: painted with the roof's picture."""
        z = self.height - 0.15 if z is None else z
        w = wide / 2
        prof = S.rounded([(0, z), (w, z), (w * 0.94, z + high * 0.75), (w * 0.7, z + high), (0, z + high)], 0.08, 2)
        R = [
            (x, S.ring(prof, k, z, z + high * h, z, z + high))
            for x, k, h in ((x0, 0.9, 0.05), (x0 + slope, 1, 1), (x1 - slope, 1, 1), (x1, 0.9, 0.05))
        ]
        P, F = S.loft(R)
        return self.painted(P, F, roof_from=0.35) if colour is None else self.add(P, F, colour, lods=(0, 1))

    def pantograph(self, x, up=True, ahead=True, z=None, reach=None, colour='#5b2d2a', wide=1.6):
        """A half pantograph with its elbow behind (ahead=True: the elbow points to the front). Up it reaches the wire, 5.6 m over the rail (narrow gauge 5.2, trams 5.0: `reach`)."""
        z = self.height + 0.12 if z is None else z
        top = reach or 5.6
        d = 1 if ahead else -1
        dark = '#3a3c3e'

        def b(p, q, w, c=colour, lods=(0,)):
            P, F = S.bar(p, q, w)
            self.add(P, F, c, lods=lods)

        for s in (-1, 1):
            b((x - 0.75, s * 0.5, z), (x + 0.75, s * 0.5, z), 0.07)
        for q in (-0.75, 0.75):
            b((x + q, -0.5, z), (x + q, 0.5, z), 0.07)
        for q in (-0.7, 0.7):
            for s in (-0.45, 0.45):
                P, F = S.box(x + q - 0.06, x + q + 0.06, s - 0.06, s + 0.06, z - 0.25, z)
                self.add(P, F, '#8a5a3c')
        if up:
            elbow = (x + d * 1.05, 0, z + (top - z) * 0.47)
            head = (x - d * 0.35, 0, top)
        else:
            elbow = (x + d * 1.0, 0, z + 0.16)
            head = (x - d * 0.75, 0, z + 0.22)
        foot = (x - d * 0.55, 0, z)
        b(foot, elbow, 0.09, lods=(0, 1))
        b((foot[0] - d * 0.25, 0, z), (elbow[0] - d * 0.1, 0, elbow[2] - 0.12), 0.035)
        for s in (-1, 1):
            b((elbow[0], s * 0.22, elbow[2]), (head[0], s * 0.32, head[2] - 0.08), 0.05, lods=(0, 1) if s > 0 else (0,))
        for q in (-0.16, 0.16):
            b(
                (head[0] + q, -wide / 2 + 0.2, head[2]),
                (head[0] + q, wide / 2 - 0.2, head[2]),
                0.05,
                dark,
                lods=(0, 1) if q > 0 else (0,),
            )
            [
                b((head[0] + q, s * (wide / 2 - 0.2), head[2]), (head[0] + q, s * wide / 2, head[2] - 0.16), 0.04, dark)
                for s in (-1, 1)
            ]
        return self

    # -- below
    def bogie(
        self,
        x,
        base=2.5,
        wheel=0.86,
        gauge=1.435,
        frame='#3b3e41',
        outside=True,
        discs='#6f7376',
        length=None,
        both=None,
        whole=False,
    ):
        """A bogie round x; `outside`: its frame hides half of the wheels, as with most coaches.
        At an end of the car (x = -0.2, the middle of the joint) it is one that two cars share: each has the half on its own side, so it does not matter which car comes next and which way round it is. Without a cab
        there is one at the other end, too; `both` says otherwise. `whole`: this car alone brings it, both halves (its neighbour comes in trains where it has none, too). `fleet_table.py` checks that the halves meet."""
        L = self.length
        ends = (
            [x]
            if 0.7 <= x <= L - 0.7
            else [x, L - x]
            if (not (self.nose or self.tail or whole) if both is None else both)
            else [x]
        )
        g = gauge / 2 + 0.03
        l = (length or base + 0.9) / 2
        o = g + (0.2 if outside else -0.2)
        for x in ends:
            half = 1 if x < 0.7 else -1 if x > L - 0.7 else 0
            at = [d * base / 2 for d in (-1, 1) if d * half >= 0]
            if half:
                self.shared[0 if half > 0 else 1] = [
                    2 if whole else 1,
                    round(float(-x if half > 0 else x - L), 2),
                    base,
                ]
            else:
                self.bogies.append((round(float(x), 2), base))
            if whole:
                half, at = 0, [-base / 2, base / 2]
            # (the halves go a little over the middle)
            span = lambda q: (x - (0.08 if half > 0 else q), x + (0.08 if half < 0 else q))
            for dx in at:
                for s in (-1, 1):
                    P, F = S.disc((x + dx, s * (g + 0.06), wheel / 2), wheel / 2, 'y', s, 16, 0.13)
                    self.add(P, F, discs)
                P, F = S.bar((x + dx, -g, wheel / 2), (x + dx, g, wheel / 2), 0.16)
                self.add(P, F, DARK)
            for s in (-1, 1):
                a, b = sorted((s * o, s * (o + 0.16)))
                P, F = S.box(*span(l), a, b, wheel * 0.42, wheel * 0.95, 0.06, foot=True)
                self.add(P, F, frame)
                if outside:
                    for dx in at:
                        P, F = S.disc((x + dx, s * (o + 0.18), wheel / 2), 0.15, 'y', s, 8, 0.1)
                        self.add(P, F, shade(frame, 1.35))
            P, F = S.box(*span(l * 0.95), -g - 0.1, g + 0.1, 0.12, max(self.z0 + 0.05, wheel * 0.9), 0)
            self.add(P, F, DARK, lods=(1,))
            P, F = S.box(*span(0.35), -o, o, wheel * 0.4, max(self.z0 + 0.1, wheel * 0.8))
            self.add(P, F, DARK)
        return self

    def under(self, x0, x1, wide=None, z=0.3, colour=DARK, lods=(0, 1), top=None):
        """What hangs between the bogies: a dark box."""
        w = (wide or self.width * 0.86) / 2
        P, F = S.box(x0, x1, -w, w, z, top or self.z0 + 0.06, 0, foot=False)
        return self.add(P, F, colour, lods=lods, shade=0.8)

    def wheels(self, xs, r=0.48, rim='#a9adb0', tyre='#1a1b1d', out=0.012):
        """The wheels of a bus: tyres and rims a hand's breadth inside or flush with its sides, in the arches painted there (`arches`)."""
        w = self.width / 2 + out
        for x in xs:
            for s in (-1, 1):
                P, F = S.disc((x, s * w, r), r, 'y', s, 18, 0.28)
                self.add(P, F, tyre)
                P, F = S.disc((x, s * w, r), r, 'y', s, 8)
                self.add(P, F, tyre, lods=(1,))
                P, F = S.disc((x, s * (w + 0.006), r), r * 0.56, 'y', s, 14)
                self.add(P, F, rim)
        return self

    def arches(self, xs, r=0.58, z=0.48):
        """Paints a wheel's arch on both sides."""
        for x in xs:
            self.side.arch(x, r, z)
            if self.left.touched:
                self.left.arch(x, r, z)
        return self

    def mirrors(self, x=None, z=2.35, out=0.32, colour='#1b1d1f', drop=0.62, ahead=0.35):
        """The two big mirrors of a bus, hanging before its front corners."""
        x = self.length - 0.05 if x is None else x
        for s in (-1, 1):
            y = s * (self.width / 2 - 0.1)
            P, F = S.bar((x - 0.2, y, z + 0.35), (x + ahead, s * (self.width / 2 + out - 0.14), z + 0.3), 0.06)
            self.add(P, F, colour)
            a, b = sorted((s * (self.width / 2 + out - 0.28), s * (self.width / 2 + out)))
            P, F = S.box(x + ahead - 0.1, x + ahead + 0.06, a, b, z + 0.3 - drop, z + 0.33, 0.04, foot=True)
            self.add(P, F, colour)
        return self

    def coupler(self, z=0.95, out=0.35, front=True, size=0.34, colour='#4a4d50'):
        """An automatic coupler, half hidden in the front."""
        x = self.on(0, z, front)
        a, b = (x - 0.3, x + out) if front else (x - out, x + 0.3)
        P, F = S.box(a, b, -size / 2, size / 2, z - size / 2, z + size / 2, 0.05, foot=True)
        return self.add(P, F, colour)

    def buffers(self, z=1.06, y=0.875, front=True, out=0.6, colour='#3f4244'):
        """Two round buffers, as main line engines and coaches have them."""
        x = self.on(0, z, front) if self.shell else (self.length if front else 0)
        d = 1 if front else -1
        for s in (-1, 1):
            P, F = S.disc((x + d * out, s * y, z), 0.24, 'x', d, 12, 0.06)
            self.add(P, F, colour)
            P, F = S.bar((x - d * 0.1, s * y, z), (x + d * (out - 0.05), s * y, z), 0.2)
            self.add(P, F, colour)
        return self

    # -- doors
    def door(self, x, z0=None, z1=None, both=True, **k):
        """Paints a door round x (see `Canvas.door`) and notes it, so that the app can point to it. `both`: on the left side, too, where that is painted by itself."""
        self.doors.append(round(float(x), 2))
        z0 = self.z0 + 0.05 if z0 is None else z0
        z1 = z0 + 2.05 if z1 is None else z1
        self.side.door(x, z0, z1, **k)
        if both and self.left.touched:
            self.left.door(x, z0, z1, **k)
        return self
