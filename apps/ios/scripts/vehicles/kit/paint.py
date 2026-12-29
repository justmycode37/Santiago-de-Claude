"""Pictures of a vehicle's faces, drawn like the drawings in a data sheet: in metres, straight on, z up."""

import re
import numpy as np
import skia


def _c(s):
    if isinstance(s, (tuple, list)):
        return tuple(s)
    s = s.lstrip('#')
    return tuple(int(s[i : i + 2], 16) for i in (0, 2, 4))


def mix(a, b, t):
    a, b = _c(a), _c(b)
    return '#%02x%02x%02x' % tuple(round(p + (q - p) * t) for p, q in zip(a, b))


def shade(c, f):
    """Below 1 darker, above 1 lighter."""
    return mix(c, '#000000', 1 - f) if f <= 1 else mix(c, '#ffffff', f - 1)


GLASS, FRAME, SEAM = '#1d2328', '#15181b', '#00000050'


class _Moved:
    def __init__(self, c, by):
        self.c, self.by = c, by

    def __enter__(self):
        for s in (self.c.colour, self.c.mask):
            s.getCanvas().save()
            s.getCanvas().translate(-self.by, 0)
        self.c.x0 += self.by
        self.c.x1 += self.by
        return self.c

    def __exit__(self, *_):
        for s in (self.c.colour, self.c.mask):
            s.getCanvas().restore()
        self.c.x0 -= self.by
        self.c.x1 -= self.by


class Canvas:
    """One face of a car. (x, z) are the car's own metres: along it (from the rear) or, on front and rear, from its middle to the right of who looks at it; on the
    roof z is the distance from the middle, up is the car's left. Everything drawn later lies over what is there."""

    def __init__(self, x0, x1, z0, z1, px, base='#cccccc'):
        self.x0, self.x1, self.z0, self.z1, self.px = x0, x1, z0, z1, px
        self.w, self.h = max(4, round((x1 - x0) * px)), max(4, round((z1 - z0) * px))
        self.colour, self.mask = skia.Surface(self.w, self.h), skia.Surface(self.w, self.h)
        for s in (self.colour, self.mask):
            c = s.getCanvas()
            c.translate(0, self.h)
            c.scale(self.w / (x1 - x0), -self.h / (z1 - z0))
            c.translate(-x0, -z0)
        self.touched = False
        self.fill(base)
        self.touched = False

    def moved(self, by):
        """`with c.moved(a):` what is drawn in there counts its x from `a` metres further on: to paint a whole tram or bus as one, car by car."""
        return _Moved(self, by)

    # -- everything goes through here
    def _draw(self, path, colour, glass=0.0, width=0.0, alpha=1.0, gradient=None, blur=0.0):
        self.touched = True
        a = alpha
        if isinstance(colour, str) and len(colour.lstrip('#')) == 8:
            a *= int(colour.lstrip('#')[6:], 16) / 255
            colour = '#' + colour.lstrip('#')[:6]
        for s, v in ((self.colour, _c(colour)), (self.mask, (round(255 * glass),) * 3)):
            p = skia.Paint(AntiAlias=True, Color=skia.Color(*v, round(255 * a)))
            if width:
                p.setStyle(skia.Paint.kStroke_Style)
                p.setStrokeWidth(width)
                p.setStrokeJoin(skia.Paint.kRound_Join)
            if gradient and s is self.colour:
                (ax, az), (bx, bz), c0, c1 = gradient
                p.setShader(
                    skia.GradientShader.MakeLinear(
                        [(ax, az), (bx, bz)], [skia.Color(*_c(c0), round(255 * a)), skia.Color(*_c(c1), round(255 * a))]
                    )
                )
            if blur:
                p.setMaskFilter(skia.MaskFilter.MakeBlur(skia.kNormal_BlurStyle, blur))
            s.getCanvas().drawPath(path, p)
        return self

    @staticmethod
    def _poly(points, closed=True, smooth=False):
        """Corners; a corner (x, z, r) is rounded. `smooth`: one soft curve through all of them."""
        q = skia.Path()
        P = [tuple(map(float, p[:2])) for p in points]
        n = len(P)
        if smooth:
            q.moveTo(*P[0])
            idx = (lambda i: P[i % n]) if closed else (lambda i: P[max(0, min(n - 1, i))])
            for i in range(n if closed else n - 1):
                a, b, c, d = idx(i - 1), idx(i), idx(i + 1), idx(i + 2)
                q.cubicTo(
                    b[0] + (c[0] - a[0]) / 6,
                    b[1] + (c[1] - a[1]) / 6,
                    c[0] - (d[0] - b[0]) / 6,
                    c[1] - (d[1] - b[1]) / 6,
                    *c,
                )
        elif any(len(p) > 2 and p[2] for p in points) and closed:
            m = lambda a, b: ((a[0] + b[0]) / 2, (a[1] + b[1]) / 2)
            q.moveTo(*m(P[-1], P[0]))
            for i in range(n):
                q.arcTo(*P[i], *m(P[i], P[(i + 1) % n]), points[i][2] if len(points[i]) > 2 else 0) if len(
                    points[i]
                ) > 2 and points[i][2] else q.lineTo(*P[i])
                q.lineTo(*m(P[i], P[(i + 1) % n]))
        else:
            q.moveTo(*P[0])
            [q.lineTo(*p) for p in P[1:]]
        if closed:
            q.close()
        return q

    # -- shapes
    def fill(self, colour):
        return self.rect(self.x0 - 1, self.z0 - 1, self.x1 + 1, self.z1 + 1, colour)

    def rect(self, x0, z0, x1, z1, colour, r=0.0, glass=0.0, **k):
        p = skia.Path()
        b = skia.Rect.MakeLTRB(min(x0, x1), min(z0, z1), max(x0, x1), max(z0, z1))
        p.addRoundRect(b, r, r) if r else p.addRect(b)
        return self._draw(p, colour, glass, **k)

    def band(self, z0, z1, colour, **k):
        """From end to end."""
        return self.rect(self.x0 - 1, z0, self.x1 + 1, z1, colour, **k)

    def poly(self, points, colour, glass=0.0, smooth=False, **k):
        return self._draw(self._poly(points, smooth=smooth), colour, glass, **k)

    def line(self, points, width, colour, smooth=False, **k):
        return self._draw(self._poly(points, closed=False, smooth=smooth), colour, width=width, **k)

    def path(self, svg, colour, glass=0.0, **k):
        """An SVG path in metres (z up), of M, L, C, Q and Z with absolute places."""
        p = skia.Path()
        go = {'M': p.moveTo, 'L': p.lineTo, 'C': p.cubicTo, 'Q': p.quadTo, 'Z': p.close}
        for c, n in re.findall(r'([MLCQZ])([^MLCQZ]*)', svg):
            go[c](*map(float, n.replace(',', ' ').split()))
        return self._draw(p, colour, glass, **k)

    def circle(self, x, z, r, colour, glass=0.0, **k):
        p = skia.Path()
        p.addCircle(x, z, r)
        return self._draw(p, colour, glass, **k)

    def fade(self, z0, z1, c0, c1, x0=None, x1=None, **k):
        """From colour c0 at z0 to c1 at z1."""
        return self.rect(
            self.x0 - 1 if x0 is None else x0,
            z0,
            self.x1 + 1 if x1 is None else x1,
            z1,
            c0,
            gradient=((0, z0), (0, z1), c0, c1),
            **k,
        )

    # -- what vehicles have
    def window(self, x0, z0, x1, z1, r=0.08, frame=0.03, tint=GLASS, rim=FRAME):
        """A pane, a little lighter at its top where the sky is in it, in a dark rubber."""
        if frame:
            self.rect(x0 - frame, z0 - frame, x1 + frame, z1 + frame, rim, r=r + frame)
        return self.rect(
            x0,
            z0,
            x1,
            z1,
            tint,
            r=r,
            glass=1.0,
            gradient=((0, z0), (0, z1), shade(tint, 0.85), mix(tint, '#5d6c78', 0.35)),
        )

    def windows(self, x0, x1, z0, z1, count=None, wide=None, gap=0.3, skip=(), **k):
        """A row of panes from x0 to x1: `count` of them, or as many about `wide` metres wide as fit; none where it would touch one of `skip` [(x0, x1), ...]."""
        n = count or max(1, round((x1 - x0 + gap) / ((wide or 1.4) + gap)))
        w = (x1 - x0 + gap) / n - gap
        for i in range(n):
            a = x0 + i * (w + gap)
            if not any(a + w > s and a < e for s, e in skip):
                self.window(a, z0, a + w, z1, **k)
        return self

    def glazing(self, x0, x1, z0, z1, posts=(), r=0.12, tint=GLASS, post=None):
        """One long band of glass; its posts are only just seen."""
        self.window(x0, z0, x1, z1, r=r, tint=tint)
        for p in posts:
            self.rect(p - 0.03, z0, p + 0.03, z1, post or mix(tint, '#000000', 0.45))
        return self

    def door(
        self, x, z0, z1, wide=1.3, colour=None, leaves=2, pane=(1.0, 0.25), side=0.13, r=0.1, seam='#1a1d20', tint=GLASS
    ):
        """A door round x. `colour` None: as the wall behind it. `pane`: its glass begins so many metres over its foot and ends so many below its top (None: no glass)."""
        a, b = x - wide / 2, x + wide / 2
        if colour:
            self.rect(a, z0, b, z1, colour, r=r)
        self.rect(a, z0, b, z1, seam, r=r, width=0.035, alpha=0.75)
        w = wide / leaves
        for i in range(leaves):
            if i:
                self.rect(a + i * w - 0.012, z0, a + i * w + 0.012, z1, seam, alpha=0.75)
            if pane:
                self.window(
                    a + i * w + side, z0 + pane[0], a + (i + 1) * w - side, z1 - pane[1], r=r, frame=0, tint=tint
                )
        return self

    def grille(self, x0, z0, x1, z1, colour='#4a4d50', lines=None):
        self.rect(x0, z0, x1, z1, colour, r=0.02)
        n = lines or max(2, int((z1 - z0) / 0.12))
        for i in range(n):
            z = z0 + (z1 - z0) * (i + 0.5) / n
            self.rect(x0 + 0.03, z - 0.02, x1 - 0.03, z + 0.02, shade(colour, 0.6))
        return self

    def arch(self, x, r, z=None, colour='#17191b'):
        """The dark of a wheel's arch round x."""
        return self.circle(x, r if z is None else z, r, colour)

    def pixels(self):
        c, m = (
            self.colour.toarray(colorType=skia.kRGBA_8888_ColorType),
            self.mask.toarray(colorType=skia.kRGBA_8888_ColorType),
        )
        return np.dstack([c[:, :, :3], m[:, :, :1]])
