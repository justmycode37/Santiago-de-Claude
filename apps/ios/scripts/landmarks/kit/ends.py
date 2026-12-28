"""Where the deck of a bridge's model ends on the land: how wide it is there, and how wide what runs on it. The app has that way go over from there into the ground's own picture of it
(`BridgeMesh.apron`), which is drawn as wide as a map has it: 6.7 m for a street whose bridge is 21 m wide with its pavements.

Read from the model as it lies in the app, at both ends of each of the survey's pieces it stands for, where no other piece goes on; to the left and to the right of one who walks off the bridge."""

import json, math
import numpy as np
from . import bridge, frame as fr, slm
from .materials import MATERIALS
from .ray import Scene

WAYS = {'ballast', 'rail', 'road', 'road-edge', 'motorway', 'motorway-edge', 'rail-in-road'}
EDGE, ROADS = ('road-edge', 'motorway-edge'), ('road', 'lane', 'motorway')
BENDS = fr.HERE / 'bends.json'  # how the way runs on behind an end (bends.py)
KERB, LEDGE = (
    0.363,
    -0.34,
)  # what is higher is no pavement (the Teufelsbrücke's lies 35 cm over its road, the rim of the Wettsteinbrücke 38 cm), what is lower a ledge outside (Mittlere Brücke, 35 cm)
X = np.arange(-260, 261) * 0.1
MID = 260  # places across a deck, metres


class Deck:
    """What of a model looks up."""

    def __init__(d, id):
        q = slm.read(fr.OUT / f'{id}.slm')['levels'][0]
        T = np.asarray(q['tris'], float)
        n = np.cross(T[:, 1] - T[:, 0], T[:, 2] - T[:, 0])
        d.up = n[:, 2] > 0.7 * np.linalg.norm(n, axis=1)
        d.scene = Scene(T)
        d.way = np.array([(m.name in WAYS) + (m.name in EDGE) for m in MATERIALS])[np.asarray(q['mat'])]

    def at(d, P, z, over=0.4):
        """Its highest face at each place that is no more than so much over z, metres over that, and whether it is a way (2: the line at its edge): a parapet, a rail or a roof is looked through."""
        h, way, left, at = np.full(len(P), np.nan), np.zeros(len(P), int), np.arange(len(P)), np.full(len(P), 3.0)
        for _ in range(12):
            if not len(left):
                break
            t, far, _, _ = d.scene.hit(np.c_[P[left], z + at[left]], np.tile([0, 0, -1.0], (len(left), 1)))
            hit = t >= 0
            left, t = left[hit], t[hit]
            at[left] -= far[hit]
            ok = d.up[t] & (at[left] < over)
            h[left[ok]], way[left[ok]] = at[left[ok]], d.way[t[ok]]
            left = left[~ok]
            at[left] -= 1e-3
        return h, way


def own(l):
    return [i[3:11] for i in l.get('replaces', []) if int(i[3:11], 16) in bridge.survey()['id']]


def spans(l):
    """Whether it stands for bridges: the app leaves the houses under those where they are."""
    return 'bridge' in l or bool(l.get('replaces')) and len(own(l)) == len(l['replaces'])


def goes_on(l, id, p, z, d, own):
    """Whether a bridge of the survey goes on behind an end of a piece. (Often there is one of two metres, up to where the survey cuts the road, and then the land.)"""
    f, F = bridge.survey(), fr.frame(l)
    first, P = np.asarray(f['first']), f['line']
    lon, lat = (float(np.ravel(v)[0]) for v in F.to_lonlat(p[0], p[1]))
    near = np.flatnonzero((abs(P[:, :2] - [lon, lat]) < [0.004, 0.003]).all(1))
    for n in np.unique(np.searchsorted(first, near, 'right') - 1):
        if int(f['id'][n]) == int(id, 16):
            continue
        c = P[first[n] : first[n + 1]]
        o = bridge.Line(np.stack([*F.from_lonlat(c[:, 0], c[:, 1]), c[:, 2]], 1))
        is_own = f"{int(f['id'][n]):08X}" in own
        tips = np.array([o.p[0, :2], o.p[-1, :2]]) - p
        i = int(np.argmin(np.hypot(*tips.T)))
        if is_own and np.hypot(*tips[i]) < 1 and tips[1 - i] @ d > 0.5:
            return True

        def off(q):
            s = float(np.clip(o.to(*q)[0][0], 0, o.length))
            return float(np.hypot(*(o.at(s)[0] - q))) + max(0, abs(o.z(s) - z) - 1)

        if off(p) < 1.5 and off(p + d * 6) < (3 if is_own else 1.5):
            return True
    return False


def ends(l):
    """[{piece, end, on, deck, way, rise}]: `on`: metres the deck goes on beyond the survey's line; `rise`: how much higher than the line's end it is at its left edge, at the way's, in the middle, at the way's right edge, at its own; `back`: that in the middle 8 m before the end, if it is another there."""
    deck, out = Deck(l['id']), []
    pieces = bridge.pieces({**l, 'bridge': {'pieces': own(l)}})
    lines = [bridge.Line(p[4]) for p in pieces]
    bends = json.loads(BENDS.read_text()).get(l['id'], {}) if BENDS.exists() else {}
    for n, ((id, kind, width, joined, _), line) in enumerate(zip(pieces, lines)):
        for e in (0, 1):
            s = line.length * e
            p = line.at(s)[0]
            d = line.way(s) * (1 if e else -1)
            if joined[e] and (kind == 'path' and line.length < 25 or goes_on(l, id, p, line.z(s), d, own(l))):
                continue
            r = np.array([d[1], -d[0]])
            across = lambda a, x: p + d * a + np.multiply.outer(x, r)
            mid = slice(MID - 2, MID + 3)
            # (the line may end some way over or under the land, to which the deck comes down)
            z = line.z(s)
            h, _ = deck.at(across(-1.0, X[mid]), z, 1.0)
            if not np.isfinite(h).any() or not -2.6 < np.nanmedian(h) < 1:
                continue
            z += float(np.nanmedian(h))
            on = -1.0

            def go(on, z, step, most, width=()):
                while on < most - 1e-6:
                    h, _ = deck.at(across(on + step, X[mid]), z)
                    if np.isfinite(h).sum() < 2 or abs(np.nanmedian(h)) > 0.12:
                        break
                    if len(width) and not np.isfinite(deck.at(across(on + step - 0.02, width), z)[0]).all():
                        break
                    on += step
                    z += float(np.nanmedian(h))
                return on, z

            on, z = go(on, z, 0.25, 25)
            if on >= 25 or on < -0.5:
                continue
            h, way = deck.at(across(on - 0.3, X), z)
            more, _ = deck.at(across(on + 1.0, X), z)
            is_on = np.isfinite(h) & (abs(h) < 0.6)
            goes = is_on & np.isfinite(more) & (abs(more - h) < 0.15)

            def edge(g):
                """The last place to this side on which it lies without a gap or a step, and beside which nothing goes on. (A path ends at its railing, a pavement lies behind the one of its road.)"""
                last, was, j = MID, 0.0, MID
                while 0 <= j < len(X) and abs(j - last) < (3 if kind == 'path' else 7) and not goes[j]:
                    if is_on[j] and LEDGE < h[j] - was < KERB:
                        last, was = j, h[j]
                    j += g
                return abs(X[last]) + 0.05

            half, is_in = [edge(-1), edge(1)], False
            # Of what lies between it and another way it has a half. (A slip road that begins under lanes it crosses ends on their deck, not on the land.)
            for m, o in enumerate(lines):
                c = o.cross(p, r)
                other = pieces[m][1]
                by, far = (float(v[0]) for v in o.to(*p))
                is_in |= (
                    m != n and kind in ROADS and other in ROADS and abs(far) < 10 and abs(float(o.way(by) @ d)) < 0.8
                )
                if (
                    m == n
                    or c is None
                    or abs(c[1] - z) > 1.5
                    or not -half[0] - 1 < c[0] < half[1] + 1
                    or not -5 < by < o.length + 5
                ):
                    continue
                if kind == 'tram' and other in ROADS:
                    half = [min(h, 1.2) for h in half]
                    continue  # (rails in a road go on for themselves, over its strip)
                if abs(c[0]) < 0.8 or other == 'tram' and kind != 'tram':
                    continue
                i = int(c[0] > 0)
                half[i] = min(
                    half[i], max((abs(c[0]) + (width - pieces[m][2]) / 2) / 2, 0.3 if kind == 'path' else width / 2)
                )
            if is_in or max(half) < 0.2:
                continue

            def bed(g, most):
                """To the line at its edge, or as far as it lies there, if that is more than half a metre further."""
                last, line_, j = MID, None, MID
                while 0 <= j < len(X) and abs(j - last) < 4 and abs(X[j]) <= most:
                    if way[j]:
                        last = j
                    if way[j] > 1 and abs(X[j]) > 0.8:
                        line_ = j
                    j += g
                return (
                    min(most, abs(X[line_ if line_ and kind in ROADS and abs(last - line_) <= 5 else last]) + 0.05)
                    if way[mid].any()
                    else min(most, width / 2)
                    if kind in ROADS
                    else 0.0
                )

            ways = [bed(-1, half[0]), bed(1, half[1])]
            # Its end to within 5 cm, as far as it reaches in its whole width: on a slope the way would else begin a finger's breadth over or under the deck, and beyond a corner cut off slantwise with a hole.
            whole = X[np.isfinite(h) & (abs(h) < 1) & (X > -half[0]) & (X < half[1])]
            reaches = lambda a: np.isfinite(deck.at(across(a - 0.02, whole), z)[0]).all()
            less = next((a for a in on - np.arange(0, 0.26, 0.05) if a >= -0.5 and reaches(a)), on)
            if less < on:
                h_, _ = deck.at(across(less - 0.02, X[mid]), z)
                on, z = less, z + (float(np.nanmedian(h_)) if np.isfinite(h_).any() else 0)
            else:
                on, z = go(on, z, 0.05, on + 0.2, whole)
            # Heights across it against its middle: at the very end, and where it is cut off slantwise there, 30 cm before.
            last, _ = deck.at(across(on - 0.02, X), z)
            level = lambda q: q - m if np.isfinite(q[mid]).any() and abs(m := np.nanmedian(q[mid])) < 0.12 else q
            flat, tip = level(h), level(last)
            flat = np.where(np.isfinite(tip) & (abs(tip - flat) < 0.1), tip, flat)

            def rise(x, inside):
                q = (
                    is_on
                    & (abs(X - x) < 0.6)
                    & (np.sign(X - x) == (-1 if inside == (x > 0) else 1))
                    & (X > -half[0])
                    & (X < half[1])
                )
                return float(np.nanmedian(flat[q])) if q.any() else 0.0

            up = [
                rise(-half[0], True),
                rise(-ways[0], True) if ways[0] else 0.0,
                0.0,
                rise(ways[1], True) if ways[1] else 0.0,
                rise(half[1], True),
            ]
            # The strip is straight from its edge to its middle and level along; where the deck is not, or is cut off slantwise, it is lifted over the highest it ends at, by 3 cm at most.
            tops = np.full(len(X), np.nan)
            for q in np.arange(on - 0.3, on + 0.5, 0.05):
                t, _ = deck.at(across(q, X), z, 0.4)
                k = np.isfinite(t) & (abs(t) < 0.1)
                tops[k] = t[k]
            L, R = [w or min(1.0, h) for w, h in zip(ways, half)]
            over = [
                np.median(t) - np.interp(x, (-L, 0, R), (up[1], up[2], up[3]))
                for x in (-0.9 * L, -0.5 * L, 0, 0.5 * R, 0.9 * R)
                for t in [tops[(abs(X - x) < 0.16) & np.isfinite(tops)]]
                if len(t)
            ]
            lift = min(0.03, max([0.0, *over]))
            up = [math.ceil((u + lift + z - line.z(s)) * 100 - 0.1) / 100 for u in up]
            row = {'piece': id, 'end': e, 'deck': [round(x, 1) for x in half], 'way': [round(x, 1) for x in ways]}
            # (up to the next centimetre: what goes on lies on the deck's end, whose cut would else show as a hair)
            if any(up):
                row['rise'] = up
            if abs(on) > 0.02:
                row['on'] = round(on, 2)
            if line.length > 16:
                b = 8.0 if e == 0 else line.length - 8
                q, side = line.at(b)
                h, _ = deck.at(q + np.multiply.outer(X[mid], side), line.z(b) + up[2], 1.0)
                if np.isfinite(h).any() and abs(np.nanmedian(h)) > 0.03:
                    row['back'] = round(float(np.nanmedian(h)) + up[2], 2)
            if f'{id}/{e}' in bends:
                row['bend'] = bends[f'{id}/{e}']
            out.append(row)
    return out
