#!/usr/bin/env python3
"""Measures a model against the laser scan and the surveyed building, and paints the errors.

  check.py <id> [--z 0.6]     writes <shared>/<id>/report.png and report.json, prints the numbers
Of a bridge (`bridge` in landmarks.json) the deck is compared with the survey's lines, on which everything goes, and where it stands on the land with what its script says: SUPPORTS = [metres along the axis, …].
Where a way's line in the survey is measurably wrong, OFF_LINE = {'its number': (metres, 'the reason')} says how far off the deck may be there; None instead of the metres leaves the way out.
Where contact lines hang over its road, WIRES = 'the reason' leaves them out. Of its tops, this is left out by itself and counted: what drove there, wires over tracks, stays, buildings beside it, and what fewer than eight points show.
It ends with PASSED or FAILED (exit code 1); the limits are in LIMITS below. Only a file that passed gets into the app's list (passed/<id>.txt). It also judges what the last make.py found (faces seen from
behind, flicker, loose pieces, triangles). Left out of the measuring are plants, what lies under 1 m over the ground, and what a model names in
IGNORE = [(x0, y0, x1, y1, 'the reason'), …] in its own frame (scaffolding, cranes, a neighbour's roof). Without a reason it fails.
Only between two heights, and round any footprint: ([(x, y), …], z0, z1, 'the reason'): inside glass towers lie the mirror images of what stands round them.
The outline is measured against the survey, or against the scan if landmarks.json says `outline`: {"against": "scan", "why": …, "survey_offset_m": [east, north]}.
Terraces, decks and canopies that no survey draws: "open": {"the part's name": "why"} in `outline` leaves such a part out of the outline alone, if the scan has it (SEEN of its top; what lies under plants does not count, but at least half must lie open)."""

import argparse, json, math, types
import numpy as np
from PIL import Image, ImageDraw, ImageFont
from scipy import ndimage
from scipy.spatial import cKDTree
from kit import frame as fr, render, slm
from kit.ray import Scene
from kit.truth import Truth
from make import index, module, spans


LIMITS = dict(
    deck=0.05,
    support=0.75,
    scan=0.3,
    scan95=1.0,
    model=0.3,
    outline=0.3,
    top=0.5,
    behind=(0.5, 1.0, 3.0),
    hole=(0.1, 0.3, 2.0),
    flicker=(0.5, 1.0, 9.0),
    out=0.3,
    higher=0.04,
    low=10.0,
)  # metres, and m² by level
BESIDE = 4.0  # metres: what stands so near a bridge's support belongs to it (the foot of its arch, the other leg)
SEEN = 0.8  # share of an open part's top that must lie within `top` metres of scan points


def ignored(entry, x, y, z):
    """Which points an entry of IGNORE leaves out, and why."""
    if isinstance(entry[0], (list, tuple)):
        import shapely

        ring, z0, z1, *why = entry
        k = shapely.contains_xy(shapely.Polygon(ring), x, y) & (z > z0) & (z < z1)
    else:
        x0, y0, x1, y1, *why = entry
        k = (x > x0) & (x < x1) & (y > y0) & (y < y1)
    return k, why[0] if why else ''


def counted(entries, x, y, z):
    """What of the model counts when the tops are compared: not what an IGNORE between two heights leaves out of the scan (the vane over a ball the scan did catch)."""
    k = np.ones(len(x), bool)
    for i in entries:
        if isinstance(i[0], (list, tuple)):
            k &= ~ignored(i, x, y, z)[0]
    return k


def against_scan(l):
    """Whether the outline is compared with the scan and not with the survey, and what is missing for that in landmarks.json."""
    o = l.get('outline')
    if o is None or isinstance(o, dict) and set(o) == {'open'}:
        return False, []
    o = o if isinstance(o, dict) else {}
    bad = []
    m = o.get('survey_offset_m')
    number = lambda v: isinstance(v, (int, float)) and not isinstance(v, bool) and math.isfinite(v)
    if o.get('against') != 'scan':
        bad.append('`outline` in landmarks.json: `against` can only be "scan"')
    if not (isinstance(o.get('why'), str) and o['why'].strip()):
        bad.append('`outline` in landmarks.json has no reason (`why`)')
    if not (isinstance(m, (list, tuple)) and len(m) == 2 and all(map(number, m)) and any(m)):
        bad.append(
            '`outline` in landmarks.json does not say how far the survey lies from the scan (`survey_offset_m`: [east, north])'
        )
    return not bad, bad


def open_parts(l):
    """The parts left out of the outline ({name: why}), and what is missing for that in landmarks.json."""
    o = l.get('outline')
    o = o.get('open') if isinstance(o, dict) else None
    if o is None:
        return {}, []
    if not (isinstance(o, dict) and o):
        return {}, ['`open` in `outline` in landmarks.json must be {"part": "why"}']
    bad = [
        f'`open` in landmarks.json: no reason for "{k}"' for k, w in o.items() if not (isinstance(w, str) and w.strip())
    ]
    return ({} if bad else o), bad


def borne_out(x, y, z, tree, within=LIMITS['top']):
    """The share of these points of a model that have a scan point near."""
    return (
        float((tree.query(np.stack([x, y, z], 1), distance_upper_bound=within)[0] <= within).mean()) if len(x) else 0.0
    )


def overgrown(x, y, z, xyz, cls, near=0.5):
    """Which points of a model lie under a plant in the scan (class 3), which hides them from above."""
    p = xyz[cls == 3]
    out = np.zeros(len(x), bool)
    if len(p) and len(x):
        d, i = cKDTree(p[:, :2]).query(np.stack([x, y], 1), k=min(4, len(p)), distance_upper_bound=near)
        d, i = d.reshape(len(x), -1), i.reshape(len(x), -1)
        out = np.append(p[:, 2], -np.inf)[i].max(1) > z + LIMITS['top']
    return out


def footprint(x, y, x0, y0, shape, step, reach=0.45):
    """The ground covered by scan points as a mask: gaps up to twice `reach` between them are filled, the border stays where the outermost points are."""
    m = np.ones(shape, bool)
    i, j = ((x - x0) / step).round().astype(int), ((y - y0) / step).round().astype(int)
    ok = (i >= 0) & (j >= 0) & (i < shape[1]) & (j < shape[0])
    m[j[ok], i[ok]] = False
    near = np.pad(ndimage.distance_transform_edt(m) * step <= reach, 1)
    return ndimage.binary_opening(ndimage.distance_transform_edt(near)[1:-1, 1:-1] * step > reach, iterations=2)


def moved(m, east, north, step):
    """A mask moved by metres."""
    return ndimage.shift(m.astype(np.uint8), (north / step, east / step), order=0).astype(bool)


def higher(levels):
    """By how much the highest of the other levels stands over the near one: the app takes the height of the box from all of them."""
    return float(max(x[:, :, 2].max() for x in levels) - levels[0][:, :, 2].max())


def sticks_out(levels):
    """How far each coarser level reaches beyond the box of level 0, in metres: what only shows from far must not stand out of the building."""
    B = [(p.min(0), p.max(0)) for p in (np.asarray(t, np.float64).reshape(-1, 3) for t in levels)]
    return [max(0.0, float(max((hi - B[0][1]).max(), (B[0][0] - lo).max()))) for lo, hi in B[1:]]


def verdict(res, mod, l, d):
    """What is not good enough yet, in words."""
    bad = []
    say = lambda ok, text: None if ok else bad.append(text)
    L = LIMITS
    if 'scan' in res:
        say(
            res['scan']['median'] <= L['scan'],
            f"scan to model: median {res['scan']['median']:.2f} m, at most {L['scan']}",
        )
        say(res['scan']['p95'] <= L['scan95'], f"scan to model: 95 % {res['scan']['p95']:.2f} m, at most {L['scan95']}")
        say(
            res['model']['median'] <= L['model'],
            f"model to scan: median {res['model']['median']:.2f} m, at most {L['model']}",
        )
        for q in res['tops']:
            say(abs(q['error']) <= L['top'], f"top at {q['x']}, {q['y']}: {q['error']:+.2f} m, at most {L['top']}")
    else:
        bad.append('no laser scan: say in the notes what was measured against instead')
    bad += against_scan(l)[1] + open_parts(l)[1] + fr.lowered_land(l)[1]
    w = res.get('outline', {})
    for k, v in res.get('open', {}).items():
        say(v is not None, f'`open` in landmarks.json: the model has no part "{k}"')
        say(
            v is None or v >= SEEN,
            f'open part "{k}": the scan has only {(v or 0) * 100:.0f} % of its top, at least {SEEN * 100:.0f} %',
        )
    if 'survey_moved' in w:
        say(
            w['survey_moved'] < w['survey'],
            f"`survey_offset_m` is not borne out: moved back by it the survey lies {w['survey_moved']:.2f} m from the scan's outline, as it is {w['survey']:.2f} m",
        )
    if 'outline' in res:
        say(
            res['outline']['median'] <= L['outline'],
            f"outline: median {res['outline']['median']:.2f} m, at most {L['outline']}",
        )
    elif not l.get('unsurveyed'):
        bad.append(
            '`replaces` in landmarks.json names no surveyed building (a bridge or a dam: say so in `unsurveyed`)'
        )
    for k, v in enumerate(res.get('out', []), 1):
        say(v <= L['out'], f'level {k} reaches {v:.2f} m beyond level 0, at most {L["out"]}')
    if 'higher' in res:
        say(
            res['higher'] <= L['higher'],
            f"level 1 or 2 is {res['higher']:.2f} m higher than level 0, at most {L['higher']}",
        )
    if 'low' in res:
        say(
            res['low'] <= L['low'],
            f"it goes down {res['low']:.1f} m below its `foot`, at most {L['low']} (the app looks for it from 15 m below that)",
        )
    if 'deck' in res:
        say(
            res['deck']['most'] <= L['deck'],
            f"deck: up to {res['deck']['most']:.2f} m off the survey's height, at most {L['deck']}",
        )
    for i, (most, why) in getattr(mod, 'OFF_LINE', {}).items():
        say(why.strip(), f'OFF_LINE {i} has no reason')
        q = res.get('off', {}).get(i)
        if q and most is not None:
            say(
                q['most'] <= most,
                f"deck: up to {q['most']:.2f} m off the line of {i}, at most {most}, as OFF_LINE says",
            )
    if 'supports' in res:
        q = res['supports']
        say(q['given'], 'the model has no SUPPORTS: where its bridge stands on the land, and where that is from')
        for x in q['given']:
            say(
                any(a - L['support'] <= x <= b + L['support'] for a, b in q['model']),
                f'no support in the model at {x:.1f} m along the bridge',
            )
        near = []
        for a, b in q['model']:
            near[-1:] = [[near[-1][0], b]] if near and a - near[-1][1] < BESIDE else [*near[-1:], [a, b]]
        for a, b in near:  # (before the first and behind the last one the bridge comes to the land)
            if q['given'] and b > min(q['given']) and a < max(q['given']):
                say(
                    any(a - L['support'] <= x <= b + L['support'] for x in q['given']),
                    f'the model stands on the land {a:.1f} – {b:.1f} m along the bridge, and SUPPORTS has nothing there',
                )
    for i in getattr(mod, 'IGNORE', []):
        say(isinstance(i[-1], str) and i[-1], f'IGNORE {i[:4]} has no reason')
    w = getattr(mod, 'WIRES', 'none')
    say(isinstance(w, str) and w.strip(), 'WIRES has no reason')
    p = d / 'make.json'
    m = json.loads(p.read_text()) if p.exists() else None
    say(m, 'make.py has not run')
    if m and m.get('file') != fr.digest(l['id']):
        bad.append(
            'make.json is not about this .slm (built elsewhere since, or by an older kit): run make.py, then check.py at once'
        )
        m = None
    if m:
        for k in range(len(m['behind'])):
            say(
                m['behind'][k] <= L['behind'][k],
                f"level {k}: {m['behind'][k]} m² of faces seen from behind, at most {L['behind'][k]}",
            )
            say(
                m['flicker'][k] <= L['flicker'][k],
                f"level {k}: {m['flicker'][k]} m² of flicker, at most {L['flicker'][k]}",
            )
        if l.get('bridge'):  # (thin things in the open sky: the mean of all sides says little of a hole)
            for k, most in enumerate(L['hole']):
                v = m.get('hole', [9, 9, 9])[k]
                say(
                    v <= most,
                    f'level {k}: one place with {v} m² of faces seen from behind from one side, at most {most} on a bridge',
                )
        for k, (n, most) in enumerate(zip(m['triangles'], m['budget'])):
            say(n <= most * 1.05, f'level {k}: {n} triangles, at most {most}')
        say(not m['floats'], f"{m['floats']} loose pieces")
    return bad


def passing(m, q, P, wires=False, clear=(1.5, 3.5), high=(4.3, 10.8)):
    """What of the scan is no part of a bridge at a point q over its deck, and why; else None. P: the scan's points round it. wires: whether some hang over its road, too."""
    for kind, w, _, line in m.ways:
        s, o = (float(v[0]) for v in line.to(q[:1], q[1:2]))
        rail = kind in ('rail', 'narrow', 'tram')
        if not -1 < s < line.length + 1:
            continue
        h = q[2] - line.z(s)
        if abs(o) < (1.7 if rail else w / 2 + 0.3) and h < high[0]:
            return 'on what drove there'
        if (rail and abs(o) < 3.6 or wires and abs(o) < w / 2 + 6) and high[0] < h < high[1]:
            near = np.hypot(P[:, 0] - q[0], P[:, 1] - q[1]) < 0.8  # (a mast has points all the way down)
            if not (near & (P[:, 2] > q[2] - h + clear[0]) & (P[:, 2] < q[2] - h + clear[1])).any():
                return 'on overhead wires'
    return None


def overhead(m, P, clear=(1.5, 3.5), high=(4.3, 10.8)):
    """Which points of the scan are wires over a bridge's roads and tracks (WIRES): so high over them, with nothing under them where a mast has points."""
    out = np.zeros(len(P), bool)
    for kind, w, _, line in m.ways:
        if kind == 'path':
            continue
        s, o = line.to(P[:, 0], P[:, 1])
        h = P[:, 2] - np.interp(s, line.s, line.p[:, 2])
        on = (np.abs(o) < w / 2 + 6) & (s > 0.01) & (s < line.length - 0.01)
        k = np.nonzero(on & (h > high[0]) & (h < high[1]))[0]
        low = P[on & (h > clear[0]) & (h < clear[1]), :2]
        out[k] = cKDTree(low).query(P[k, :2])[0] > 0.8 if len(low) else True
    return out


def deck(m, tris, off=(), high=2.5, only=None):
    """How far the model's deck lies over or under the survey's lines, on which trains, buses and walkers go: every metre along each of them, the first face that looks up on the way down from where a roof would be. At an end where another piece goes on it has to reach a centimetre further."""
    n = np.cross(tris[:, 1] - tris[:, 0], tris[:, 2] - tris[:, 0])
    up = n[:, 2] > 0.5 * np.maximum(1e-12, np.linalg.norm(n, axis=1))
    S, out = Scene(tris), []
    for i, (_, _, on, line) in zip(m.l['bridge']['pieces'], m.ways):
        if i in off or only not in (None, i):
            continue
        ss = np.unique(
            np.r_[
                -0.01 if on[0] else 0.1,
                np.arange(1, line.length - 0.1, 1.0),
                line.s[1:-1],
                line.length + 0.01 if on[1] else line.length - 0.1,
            ]
        )
        P = np.array([line.P(s, 0, line.z(s)) for s in ss])
        e, left, z = np.full(len(P), -99.0), np.arange(len(P)), np.full(len(P), high)
        while len(left):  # (through what looks down or aside: the underside of a deck that lies too high)
            p, d, _, _ = S.hit(
                P[left] + np.c_[0 * z[left], 0 * z[left], z[left]], np.tile([0, 0, -1.0], (len(left), 1))
            )
            left, p, d = left[p >= 0], p[p >= 0], d[p >= 0]
            z[left] -= d
            e[left[up[p]]] = z[left[up[p]]]
            left = left[~up[p]]
            z[left] -= 1e-4
        out.append(e)
    e = np.concatenate(out or [np.zeros(1)])
    return dict(most=float(np.abs(e).max()), median=float(np.median(np.abs(e))), places=len(e) if out else 0)


def rnd(q):
    return {k: round(v, 3) if isinstance(v, float) else v for k, v in q.items()}


def decks(m, tris, off):
    """How far the deck lies off the survey's lines, and off those that OFF_LINE names."""
    all_, own = deck(m, tris, off), {i: deck(m, tris, only=i) for i, (most, _) in off.items() if most is not None}
    print(f'  deck: {rnd(all_)}')
    for i, (most, why) in off.items():
        print(
            f'  deck, {i}: '
            + ('left out' if most is None else f'{rnd(own[i])}, at most {most}')
            + f", {why or 'NO REASON GIVEN'}"
        )
    return all_, own


def plain(l, skip=24.0):
    """The survey's lines a bridge stands for that was made without `kit/bridge.py`, as `aBridgesDeckLiesOnItsLine` takes them: without the last metres before an end where no other piece goes on."""
    from kit.bridge import Line, pieces

    l = {**l, 'bridge': dict(pieces=[i[3:11] for i in l['replaces']])}
    ways = []
    for _, k, w, on, p in pieces(l):
        q = Line(p)
        a, c = (0.0 if on[0] else skip), q.length - (0.0 if on[1] else skip)
        a, c = (a, c) if c - a > 1 else (q.length / 2 - 0.5, q.length / 2 + 0.5)
        ways.append((k, w, on, Line([q.P(s, 0, q.z(s)) for s in (a, *(s for s in q.s if a < s < c), c)])))
    return types.SimpleNamespace(l=l, ways=ways)


def supports(m, tris, given=(), high=3.0, step=0.25, low=0.2, reach=2.5):
    """Where the model stands on the land: from – to along its axis, `high` metres above the land, less where the deck lies low over it (over water); around the places `given` finer and lower, for a thin wall on a slope close under the deck.
    From inside a pier a level ray across the bridge meets the back of a face, to the left and to the right, or in all more backs than fronts. What does not go down to the land is no support: there, too, something solid has to be within `reach` metres along the bridge (an arch leans)."""
    n = np.cross(tris[:, 1] - tris[:, 0], tris[:, 2] - tris[:, 0])
    S = Scene(tris)
    w = max(abs(o) for q in m.ways for o in m.line.to(*q[3].p[:, :2].T)[1]) + 6
    oo = np.arange(-w, w + 0.1, step)

    def inside(ss, high):
        P = np.array([m.line.P(s, o, 0) for s in ss for o in oo])
        land = m.land(P[:, 0], P[:, 1])
        air = np.repeat([m.z(s) for s in ss], len(oo)) - land
        P[:, 2] = land + np.minimum(high, 0.4 * air)
        r = np.repeat([[*m.line.at(s)[1], 0.0] for s in ss], len(oo), axis=0)
        ok = air > 1.5
        for d in (r, -r):
            o, k, first, left = P.copy(), np.zeros(len(P), int), np.zeros(len(P), bool), np.flatnonzero(ok)
            for j in range(12):  # (bodies may stand in each other: a cutwater's own back lies inside its pier)
                i, t, _, _ = S.hit(o[left], d[left])
                hit = i >= 0
                left, i, t = left[hit], i[hit], t[hit]
                back = (n[i] * d[left]).sum(1) > 0
                k[left] += np.where(back, 1, -1)
                o[left] += d[left] * (t + 1e-3)[:, None]
                if not j:
                    first[left] = back
            ok &= first | (k > 0)
        return ss[ok.reshape(len(ss), -1).any(1)]

    def rows(ss, most):
        out = []
        for s in map(float, ss):
            if out and s - out[-1][1] < most:
                out[-1][1] = s
            else:
                out.append([s, s])
        return out

    found = [
        q
        for q in rows(inside(np.arange(m.s0, m.s1, step), high), 0.6)
        if q[1] - q[0] > 0.2 and len(inside(np.arange(q[0] - reach, q[1] + reach, step), low))
    ]
    for x in given:
        if any(a <= x <= b for a, b in found):
            continue
        near = x + np.arange(-0.75, 0.76, 0.05)
        found += rows(inside(near, high / 3), 0.6) if len(inside(near, low)) else []
        soil = float(m.land(*m.line.P(x, 0, 0)[:2]))
        if (
            m.z(x) - soil <= 1.5
        ):  # (an end that lies on the ground, too low to look through under it: its block has to reach into the ground)
            v = tris.reshape(-1, 3)
            s, o = map(np.asarray, m.line.to(v[:, 0], v[:, 1]))
            k = (abs(s - x) < 3) & (abs(o) < 3)
            if k.any() and v[k, 2].min() < soil - 0.5:
                found.append([x, x])
    return sorted(found)


def samples(T, per=60, most=900000):
    area = np.linalg.norm(np.cross(T[:, 1] - T[:, 0], T[:, 2] - T[:, 0]), axis=1) / 2
    per = min(per, most / area.sum())
    rng = np.random.default_rng(5)
    k = np.maximum(1, rng.poisson(area * per))
    own = np.repeat(np.arange(len(T)), k)
    r, q = np.sqrt(rng.random(len(own))), rng.random(len(own))
    A = T[own]
    return A[:, 0] * (1 - r)[:, None] + A[:, 1] * (r * (1 - q))[:, None] + A[:, 2] * (r * q)[:, None], own


def to_triangle(p, t):
    """Distance of points to triangles, pairwise."""
    a, b, c = t[:, 0], t[:, 1], t[:, 2]
    ab, ac, ap = b - a, c - a, p - a
    n = np.cross(ab, ac)
    nn = np.maximum(1e-12, (n * n).sum(1))
    w = (np.cross(ab, ap) * n).sum(1) / nn
    v = (np.cross(ap, ac) * n).sum(1) / nn
    ok = (v >= 0) & (w >= 0) & (v + w <= 1)
    d = np.abs((ap * n).sum(1)) / np.sqrt(nn)

    def seg(q, r):
        e = r - q
        s = np.clip(((p - q) * e).sum(1) / np.maximum(1e-12, (e * e).sum(1)), 0, 1)
        return np.linalg.norm(q + e * s[:, None] - p, axis=1)

    return np.where(ok, d, np.minimum(np.minimum(seg(a, b), seg(b, c)), seg(c, a)))


def distance(P, T, S, own, k=6):
    _, i = cKDTree(S).query(P, k=k, workers=4)
    return np.min([to_triangle(P, T[own[i[:, j]]]) for j in range(k)], axis=0)


def colours(e, most=0.6):
    """Blue below, white right, red above (signed), full at ±most."""
    f = np.clip(e / most, -1, 1)[:, None]
    w = np.array([225, 225, 215.0])
    return np.where(
        f > 0,
        w + (np.array([215, 30, 30.0]) - w) * np.sqrt(np.abs(f)),
        w + (np.array([30, 70, 220.0]) - w) * np.sqrt(np.abs(f)),
    ).astype(np.uint8)


def outline(m1, m2, step):
    """How far the border of one mask lies from the other's, both ways."""
    edge = lambda m: m ^ ndimage.binary_erosion(m)
    a, b = edge(m1), edge(m2)
    da, db = ndimage.distance_transform_edt(~a) * step, ndimage.distance_transform_edt(~b) * step
    return np.concatenate([db[a], da[b]])


def highest(z, x0, y0, step, x, y, within=0.5):
    """The highest place of a grid of heights near (x, y): a scan point on a long edge, far from its corners, may lie a little beside it."""
    i, j, k = int(round((x - x0) / step)), int(round((y - y0) / step)), int(round(within / step))
    part = z[max(0, j - k) : j + k + 1, max(0, i - k) : i + k + 1]
    return float(np.nanmax(part)) if np.isfinite(part).any() else 0.0


def crest(tris, x, y, within=0.8):
    """The highest place of the model's edges within so many metres of (x, y): on a long bridge the grid is too coarse for a rail, and its corners lie far apart."""
    p = tris[
        (tris[:, :, 0].min(1) < x + within)
        & (tris[:, :, 0].max(1) > x - within)
        & (tris[:, :, 1].min(1) < y + within)
        & (tris[:, :, 1].max(1) > y - within)
    ]
    a = p.reshape(-1, 3) - (x, y, 0)
    d = np.roll(p, -1, 1).reshape(-1, 3) - (x, y, 0) - a
    A, B, C = (d[:, :2] ** 2).sum(1), (a[:, :2] * d[:, :2]).sum(1), (a[:, :2] ** 2).sum(1) - within**2
    flat = A < 1e-12
    r = np.sqrt(np.maximum(0, B * B - A * C))
    t0, t1 = (
        np.where(flat, 0, np.clip((-B - r) / np.where(flat, 1, A), 0, 1)),
        np.where(flat, 1, np.clip((-B + r) / np.where(flat, 1, A), 0, 1)),
    )
    on = np.where(flat, C <= 0, (B * B >= A * C) & (t1 > t0))
    return float(np.maximum(a[:, 2] + t0 * d[:, 2], a[:, 2] + t1 * d[:, 2])[on].max()) if on.any() else 0.0


def main():
    a = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    a.add_argument('id')
    a.add_argument('--out')
    a = a.parse_args()
    t = Truth(a.id)
    T = slm.read(fr.OUT / f'{a.id}.slm')['levels'][0]['tris'].astype(np.float64)
    r = t.l['radius']
    mod = module(a.id)
    res = {}
    lo, hi = T.reshape(-1, 3).min(0), T.reshape(-1, 3).max(0)
    step = max(0.1, math.sqrt((hi[0] - lo[0] + 4) * (hi[1] - lo[1] + 4) / 9e6))
    nx, ny = int((hi[0] - lo[0] + 4) / step), int((hi[1] - lo[1] + 4) / step)
    gx, gy = np.meshgrid(lo[0] - 2 + np.arange(nx) * step, lo[1] - 2 + np.arange(ny) * step)
    land = t.height(gx.ravel(), gy.ravel()).reshape(gx.shape)

    def above(tris):
        p, d, _, _ = Scene(tris).hit(
            np.stack([gx.ravel(), gy.ravel(), np.full(gx.size, 9000.0 if hi[2] > 4500 else hi[2] + 50)], 1),
            np.tile([0, 0, -1.0], (gx.size, 1)),
        )
        z = np.where(p >= 0, (9000.0 if hi[2] > 4500 else hi[2] + 50) - d, np.nan).reshape(gx.shape)
        return z

    zm = above(T)
    mask = np.isfinite(zm) & (zm > land + 1.5)
    mask = ndimage.binary_opening(mask, iterations=2)
    ax, ay, tr = t.l.get('axis') or (0, 0, 0)
    c, s = math.cos(math.radians(tr)), math.sin(math.radians(tr))
    own = lambda P: ((P[:, 0] - ax) * c + (P[:, 1] - ay) * s, -(P[:, 0] - ax) * s + (P[:, 1] - ay) * c)
    pt = t.points
    if pt:
        P, cl = pt['xyz'].astype(np.float64), pt['cls']
        roofs = P[np.isin(cl, (6, 17))]
        ix, iy = ((P[:, 0] - gx[0, 0]) / step).round().astype(int), ((P[:, 1] - gy[0, 0]) / step).round().astype(int)
        ok = (
            (ix >= 0)
            & (iy >= 0)
            & (ix < nx)
            & (iy < ny)
            & np.isin(cl, (0, 1, 6, 9, 17, *((15, 27) if 'bridge' in t.l else ())))
        )
        ix, iy, P = ix[ok], iy[ok], P[ok]
        grown = ndimage.binary_dilation(mask, iterations=6)
        k = grown[iy, ix] & (P[:, 2] > land[iy, ix] + 1)
        P, ix, iy = P[k], ix[k], iy[k]
        ox, oy = own(P)
        for i in getattr(mod, 'IGNORE', []):
            out, why = ignored(i, ox, oy, P[:, 2])
            k = ~out
            P, ix, iy, ox, oy = P[k], ix[k], iy[k], ox[k], oy[k]
            print(f"  left out: {out.sum()} points, {why or 'NO REASON GIVEN'}")
            roofs = roofs[~ignored(i, *own(roofs), roofs[:, 2])[0]]
        if hasattr(mod, 'WIRES'):
            from kit.bridge import Bridge

            k = overhead(Bridge(a.id, getattr(mod, 'AXIS', 0)), P)
            print(f"  left out: {k.sum()} points on overhead wires, {mod.WIRES or 'NO REASON GIVEN'}")
            P, ix, iy, ox, oy = P[~k], ix[~k], iy[~k], ox[~k], oy[~k]
        S, so = samples(T)
        d = distance(P, T, S, so)
        res['scan'] = dict(
            year=int(pt['year']),
            points=len(P),
            median=float(np.median(d)),
            p95=float(np.percentile(d, 95)),
            within_half=float((d < 0.5).mean()),
        )
        up = np.isfinite(zm)
        zs = zm[
            np.clip(((S[:, 1] - gy[0, 0]) / step).round().astype(int), 0, ny - 1),
            np.clip(((S[:, 0] - gx[0, 0]) / step).round().astype(int), 0, nx - 1),
        ]
        seen = (np.abs(S[:, 2] - zs) < 0.15) & (S[:, 0] ** 2 + S[:, 1] ** 2 < (r - 1) ** 2)
        Sv = S[seen][:120000]
        Sv = S[seen][np.random.default_rng(1).permutation(seen.sum())[:120000]]
        dm = np.maximum(0, cKDTree(pt['xyz']).query(Sv, workers=4)[0] - 0.1)
        res['model'] = dict(median=float(np.median(dm)), p95=float(np.percentile(dm, 95)))
        # the tops: what stands out of its surroundings in the scan
        ign = getattr(mod, 'IGNORE', [])
        V = T.reshape(-1, 3)
        V = V[counted(ign, *own(V), V[:, 2])]
        zt = np.where(
            counted(ign, *own(np.stack([gx.ravel(), gy.ravel()], 1)), zm.ravel()).reshape(zm.shape), zm, np.nan
        )
        g = 0.5
        w, h = int((hi[0] - lo[0] + 4) / g) + 1, int((hi[1] - lo[1] + 4) / g) + 1
        Z = np.full((h, w), -1e9)
        jx, jy = ((P[:, 0] - lo[0] + 2) / g).astype(int), ((P[:, 1] - lo[1] + 2) / g).astype(int)
        np.maximum.at(Z, (jy, jx), P[:, 2])
        peak = (Z == ndimage.maximum_filter(Z, size=13)) & (Z > 0)
        tops = []
        others = {}
        stays = None
        if 'bridge' in t.l:
            from kit.bridge import Bridge
            from make import builder

            bridge = Bridge(a.id, getattr(mod, 'AXIS', 0))
            B, _, _, _, Q = builder(a.id, 0).triangles()
            k = np.array([str(q).split('/')[0] in ('stays', 'cables') for q in Q], bool)
            stays = (
                cKDTree(samples(np.asarray(B, np.float64)[k])[0]) if k.any() else None
            )  # (a stay slopes: over a point of it another one may lie)
        for y, x in zip(*np.nonzero(peak)):
            round_ = Z[max(0, y - 8) : y + 9, max(0, x - 8) : x + 9]
            low = np.percentile(round_[round_ > 0], 30)
            if Z[y, x] - low < 2.0:
                continue
            i = np.nonzero((jy == y) & (jx == x))[0]
            q = P[i[np.argmax(P[i, 2])]]
            near = np.hypot(V[:, 0] - q[0], V[:, 1] - q[1]) < 1.3
            zz = max([highest(zt, gx[0, 0], gy[0, 0], step, q[0], q[1])] + ([V[near, 2].max()] if near.any() else []))
            if 'bridge' in t.l and zz < q[2] - LIMITS['top']:
                zz = max(zz, crest(T[counted(ign, *own(T.mean(1)), T[:, :, 2].max(1))].astype(np.float64), q[0], q[1]))
            if 'bridge' in t.l and abs(zz - q[2]) > LIMITS['top']:
                k = np.hypot(P[:, 0] - q[0], P[:, 1] - q[1]) < 0.9
                high = max(0.8, q[2] - max(low, bridge.z(float(bridge.line.to(q[:1], q[1:2])[0][0])) + 1.0))
                thin = (k & (P[:, 2] > q[2] - 0.6 * high)).sum() < 8  # (it begins at the parapet)
                why = (
                    'on its stays, and not further than that from the model\'s'
                    if stays is not None and stays.query(q)[0] < LIMITS['top']
                    else passing(bridge, q, P, hasattr(mod, 'WIRES'))
                    or (
                        'on a building, which the app draws by itself'
                        if zz < q[2] and pt['cls'][np.argmin(np.abs(pt['xyz'] - q).sum(1))] == 6
                        else 'on something thin that fewer than eight points show (a lamp, a post)'
                        if thin
                        else None
                    )
                )
                if why:
                    others[why] = others.get(why, 0) + 1
                    continue
            u, v = own(q[None])
            tops.append(
                dict(
                    x=round(float(u[0]), 1),
                    y=round(float(v[0]), 1),
                    scan=round(float(q[2]), 2),
                    model=round(float(zz), 2),
                    error=round(float(zz - q[2]), 2),
                )
            )
        res['tops'] = sorted(tops, key=lambda x: -x['scan'])
        for why, n in others.items():
            print(f'  left out of the tops: {n} {why}')
    sv = [] if 'bridge' in t.l else t.survey()[0]
    leave = open_parts(t.l)[0]  # (a chapel on a bridge is not its outline)
    if leave and pt:  # (the parts' names are in the script, not in the file)
        from make import builder

        B, _, _, _, Q = builder(a.id, 0).triangles()
        B = np.asarray(B, np.float64)
        Q = np.array([str(q).split('/')[0] for q in Q])
        res['open'] = {}
        tree = cKDTree(pt['xyz'])
        stands = lambda z: np.isfinite(z) & (z > land + 1.5)
        for k, why in leave.items():
            if not (Q == k).any():
                res['open'][k] = None
                continue
            z = above(B[Q == k])
            on = np.isfinite(z) & np.isfinite(zm) & (np.abs(z - zm) < 0.05)
            n = on.sum()
            on[on] = ~overgrown(gx[on], gy[on], z[on], pt['xyz'], pt['cls'])
            res['open'][k] = borne_out(gx[on], gy[on], z[on], tree) if on.sum() > n / 2 else 0.0
            print(f"  left out of the outline: {k} ({why}); the scan has {res['open'][k] * 100:.0f} % of its top")
        mask &= ndimage.binary_opening(stands(above(B[~np.isin(Q, list(leave))])), iterations=2)
    if len(sv):
        ms = np.isfinite(above(sv.astype(np.float64)))
        ms = ndimage.binary_opening(ms, iterations=2)
        o = outline(mask, ms, step)
        res['outline'] = dict(
            median=float(np.median(o)),
            p95=float(np.percentile(o, 95)),
            area_model=float(mask.sum() * step**2),
            area_survey=float(ms.sum() * step**2),
        )
        if pt and against_scan(t.l)[0]:
            ix_, iy_ = (
                ((roofs[:, 0] - gx[0, 0]) / step).round().astype(int),
                ((roofs[:, 1] - gy[0, 0]) / step).round().astype(int),
            )
            k = (ix_ >= 0) & (iy_ >= 0) & (ix_ < nx) & (iy_ < ny)
            q = roofs[k]
            q = q[q[:, 2] > land[iy_[k], ix_[k]] + 1.5]
            mp = footprint(q[:, 0], q[:, 1], gx[0, 0], gy[0, 0], land.shape, step)
            east, north = t.l['outline']['survey_offset_m']
            if mp.any():
                n = res['outline']
                o = outline(mask, mp, step)
                res['outline'] = dict(
                    against='scan',
                    median=float(np.median(o)),
                    p95=float(np.percentile(o, 95)),
                    area_model=n['area_model'],
                    area_scan=float(mp.sum() * step**2),
                    model_to_survey=n['median'],
                    survey=float(np.median(outline(ms, mp, step))),
                    survey_moved=float(np.median(outline(moved(ms, -east, -north, step), mp, step))),
                )
            else:
                print('  no building points in the scan: the outline stays with the survey')
        zs = above(sv.astype(np.float64))
        b = np.isfinite(zs) & np.isfinite(zm) & mask
        dz = np.abs(zm - zs)[b]
        res['survey'] = dict(median=float(np.median(dz)), p95=float(np.percentile(dz, 95)))
    # the picture
    if pt:
        W = 1000
        panels = []
        near = zm[iy, ix]
        signed = np.where(np.isfinite(near) & (np.abs(P[:, 2] - near) < 6), np.sign(near - P[:, 2]) * d, d)
        LL = np.array([lo - 1, hi + 1])
        for side in ('top', 180 - tr, 90 - tr, 0 - tr, 270 - tr):
            asp = 1.15 if side == 'top' else 1.5
            H = int(W / asp)
            cam = render.level(LL[0], LL[1], side, aspect=asp)
            im = np.array(
                Image.fromarray(
                    render.picture(
                        [render.plain_layer(T, (222, 222, 222))],
                        cam,
                        W,
                        H,
                        aa=False,
                        shadow=False,
                        sun=(200, 60) if side == 'top' else (side + 30, 35),
                    )
                )
            )
            p, z = cam.project(P, W, H)
            k = np.argsort(-z) if side == 'top' else np.argsort(-z)
            if side != 'top':
                k = k[z[k] < np.percentile(z, 60)]
            q = p[k].astype(int)
            col = colours(signed[k])
            for dx in (0, 1):
                ok = (q[:, 0] + dx < W) & (q[:, 0] >= 0) & (q[:, 1] >= 0) & (q[:, 1] < H)
                im[q[ok, 1], q[ok, 0] + dx] = col[ok]
            panels.append(Image.fromarray(im))
        has = (t.d / 'above.json').exists()
        j = json.loads((t.d / 'above.json').read_text()) if has else dict(x0=gx[0, 0], y1=gy[-1, 0], step=step)
        src = Image.open(t.d / 'above.jpg').copy() if has else Image.new('RGB', (nx, ny), 'white')
        dr = ImageDraw.Draw(src)  # (of a bridge there is no picture from above)
        for m, colour in ((ms if len(sv) else mask, (60, 160, 255)), (mask, (255, 50, 30))):
            e = m ^ ndimage.binary_erosion(m)
            yy, xx = np.nonzero(e)
            for x, y in zip(gx[0, xx], gy[yy, 0]):
                u, v = (x - j['x0']) / j['step'], (j['y1'] - y) / j['step']
                dr.rectangle((u, v, u + 1, v + 1), fill=colour)
        src.thumbnail((W, int(W / 1.15)))
        panels.append(src)
        sheet = Image.new('RGB', (W * 3, int(W / 1.15) + int(W / 1.5) + 30), 'white')
        dr = ImageDraw.Draw(sheet)
        for i, p in enumerate([panels[0], panels[5], panels[1], panels[2], panels[3]][:5]):
            sheet.paste(p, ((i % 3) * W, (i // 3) * int(W / 1.15)) if i < 2 else ((i - 2) * W, int(W / 1.15)))
        font = ImageFont.load_default(24)
        lines = (
            [
                f"{t.l['name']}: scan of {res['scan']['year']}, {res['scan']['points']} points",
                f"scan to model: median {res['scan']['median']:.2f} m, 95 % {res['scan']['p95']:.2f} m",
                f"model to scan: median {res['model']['median']:.2f} m, 95 % {res['model']['p95']:.2f} m",
            ]
            + (
                [
                    f"outline to the {res['outline'].get('against', 'survey')}: median {res['outline']['median']:.2f} m, 95 % {res['outline']['p95']:.2f} m"
                ]
                if 'outline' in res
                else []
            )
            + [
                '',
                'red: the model is too high, blue: too low, full at 0.6 m',
                'outline: red the model, blue the survey (roofs lean in the photo)',
                '',
                'tops (x, y in the own frame): scan, model, error',
            ]
            + [
                f"{q['x']:7.1f} {q['y']:7.1f}   {q['scan']:.2f}  {q['model']:.2f}  {q['error']:+.2f}"
                for q in res['tops'][:22]
            ]
        )
        for i, s_ in enumerate(lines):
            dr.text((2 * W + 20, 16 + 25 * i), s_, fill='black', font=font)
        out = a.out or str(t.d / 'report.png')
        sheet.save(out)
        print(out)
    (t.d / 'report.json').write_text(json.dumps(res, indent=1))
    for k in ('scan', 'model', 'outline', 'survey'):
        if k in res:
            print(f'  {k}: {rnd(res[k])}')
    if 'model_to_survey' in res.get('outline', {}):
        print(
            f"  note: the outline is measured against the scan ({t.l['outline']['why']}); to the survey it is {res['outline']['model_to_survey']:.2f} m"
        )
    for q in res.get('tops', []):
        print(
            f"  top {q['x']:7.1f} {q['y']:7.1f}: scan {q['scan']:.2f}, model {q['model']:.2f}, {q['error']:+.2f}{'   LOOK' if abs(q['error']) > 0.5 else ''}"
        )
    off = getattr(mod, 'OFF_LINE', {})
    if 'bridge' not in t.l and spans(t.l):
        res['deck'], res['off'] = decks(plain(t.l), T, off)
    if 'bridge' in t.l:
        from kit.bridge import Bridge

        m = Bridge(a.id, getattr(mod, 'AXIS', 0))
        res['deck'], res['off'] = decks(m, T, off)
        q = slm.read(fr.OUT / f'{a.id}.slm')
        res['low'] = float(q['foot'] - q['lo'][2])
        print(f"  foot: {q['foot']:.2f} m, its lowest point {-res['low']:+.2f} m from that")
        given = [float(x) for x in getattr(mod, 'SUPPORTS', [])]
        res['supports'] = dict(model=supports(m, T, given), given=given)
        (t.d / 'report.json').write_text(json.dumps(res, indent=1))
        print(
            f"  supports: {len(res['supports']['model'])} in the model, {len(res['supports']['given'])} given; from – to "
            + ', '.join(f'{x:.1f}–{y:.1f}' for x, y in res['supports']['model'])
        )
    levels = [q['tris'] for q in slm.read(fr.OUT / f'{a.id}.slm')['levels']]
    res['out'] = sticks_out(levels)
    res['higher'] = higher(levels)
    bad = verdict(res, mod, t.l, t.d)
    fr.note(a.id, not bad)
    index()
    print('  PASSED' if not bad else '  FAILED\n' + '\n'.join('    ' + q for q in bad))
    raise SystemExit(1 if bad else 0)


if __name__ == '__main__':
    main()
