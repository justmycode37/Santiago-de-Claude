#!/usr/bin/env python3
"""Checks `Resources/Data/Map/bridges.bin`, as `make-bridges.py` has written it: that it reads back whole, that all of the country's bridges are in it, that known ones have their height and
length, that the ends where no other piece goes on lie on swisstopo's land (its height service), that those `make-bridges.py` has led on (`bridge-ends.json`) end at the land and go through nothing, that the
bridges a landmark stands for are there and none of the others lies in its model. With the folder `make-bridges.py` keeps its sources in it also looks at every railway, and at every road and path where it crosses something: what hangs more than
2.5 m over the land has a deck, or a word in `bridge-gaps.json`; and that no bridge ends in the air where its way goes on to the land; and that OpenStreetMap knows no railway bridge which is missing.

Usage: python apps/ios/scripts/prove-bridges.py [--ends] [--gaps folder] [--worst folder] [--before file] [--last file]        (with the Python of `landmarks/`, which reads the models; some seconds, or some minutes with the ends or the gaps)
"""

import argparse, collections, json, math, pathlib, pickle, sys
import numpy as np
import bridge_file, bridge_gaps
import bridge_proof as proof
from concurrent.futures import ThreadPoolExecutor
from swiss_land import crossed, heading, land, metres, strip, surface, things

ROOT = pathlib.Path(__file__).resolve().parents[3]
FILE = ROOT / "apps/ios/Santiago/Resources/Data/Map/bridges.bin"
LED = ROOT / "apps/ios/scripts/bridge-ends.json"
MARKS = ROOT / "apps/ios/Santiago/Resources/Landmarks/landmarks.json"
GAPS = ROOT / "apps/ios/scripts/bridge-gaps.json"
GAP_WORDS = {
    "245D8010": "the lowest steps of a staircase, which its deck in the tiles lacks",
    "1E416D49": "a staircase up to a house's roof, where its way goes on",
}
OSM_WORDS = {
    w: word
    for word, ways in {  # railway bridges of OpenStreetMap's without a deck: looked at on the aerial pictures and beside the survey's lines (24 December 2026)
        "newer than the survey, which has no height for it": (23556200, 60351588, 1307681267, 1594824618),
        "not in the survey: a siding, a hotel's, a fort's, a boat lift's or a crane's": (
            279954549,
            98251661,
            1050392705,
            1096706341,
            1097805006,
        ),
        "a gallery in the survey": (67730668, 371277840),
        "the survey's rail lies on the land": (35593209, 354933394, 456149983),
        "shorter or lower in the survey": (37341059, 209620824, 219079750),
        "three metres of open air between two tunnels": (1191483567,),
    }.items()
    for w in ways
}
# Ends led on by more than 7.5 m and high over the land: looked at on swisstopo's aerial pictures (24 December 2026), they lie on their own road or track, or go into their tunnel. Others of that kind have a word in `BY_EYE` (make-bridges.py).
LOOKED_AT = set(
    """08824C3C 382F07AA 9FC48492 AA2C9097 6D289000 8D7E03BA 999020AB A3A1EE3D 0108B8A8 05B7E63E 19471239 252539E5 5D44D3B0 77905DC4 850A59A3 87D60F3C 97525700 9BF4CCAF A49B6933 B21E3D4A B39E553C BA2E13C1 BFFAC7A4 CB3EE1E9 E5A95E3A E610E22F FD30C79D 23039F77 7D84E202 8586C97B B42C488F 44166A4D 4BB91C20 4B85E83E A709F703 CC3E829B 2F2F58A2""".split()
)
# Paths led on by a metre or three beside a road that the land's model has some metres lower, at a quay and on a stream's bank: looked at as well, and right.
BESIDE_A_ROAD = {"11211046", "661AF750"}
# Footbridges that climb more than a metre for each metre at one place, 2 m long, in the survey's own line of them: steps at an end.
STEEP = set("7354D3A0 5693064A 1A829DC3 8316CE16 516B6D6E 0FC482B1 1909625C 14CED72B".split())
# What is published of some three hundred bridges (`make-known-bridges.py`), and those of them that are otherwise here, by their name there.
PUBLISHED = ROOT / "apps/ios/scripts/bridges-known.json"
OTHERWISE = {
    "Rudolf-Brun-Brücke": "its measured piers stand 15 m apart: that makes six",
    "SBB-Reussbrücke Turgi": "its measured piers stand 25 m apart; the survey's deck begins some twelve metres before its first arch",
}
# Bridges that have less than half of the measured piers they had, by their first eight digits.
FEWER = {"7CD4C867": "it had those of both roadways' decks; its own three are there"}
# Openings that are more than half as wide again as in the file before, though nothing of the data says why.
OPENED = {}
# Openings that are as wide as they are though nothing of the data says so.
WIDE = {
    "EB8283A6": "a walk beside the Pont de Lancy, with that one's piers",
    "73503C2E": "the footbridge over the tracks west of Zürich's main station: its piers are measured",
    "DFB73F41": "a ramp that winds over itself",
    "39BE2C4B": "a walk over a road and a track that goes through the station's building between them, which holds it",
    "D81C1EEB": "a road along a slope: the piers on both sides of it are measured",
}
KINDS, STRUCTURES = (
    ["rail", "narrow", "motorway", "road", "lane", "path", "stairs", "tram"],
    ["-", "beam", "arch", "truss", "suspension", "cable-stayed", "dam", "ramp"],
)
# Name, place, kind, structure, metres above the sea of the deck there (swissTLM3D as the web app's bridges have it), and how far that may be off.
KNOWN = [
    ("Kornhausbrücke, Bern", 7.44848, 46.95061, (3,), 2, 545, 5),
    ("rails over the Aare, Bern", 7.44119, 46.95257, (0,), 2, 540, 2),
    ("Landwasserviadukt", 9.67598, 46.68095, (1,), 2, 1052.5, 2.5),
    ("Hardbrücke, Zürich", 8.51704, 47.38508, (2, 3, 4), None, 411, 5),
    ("Sitter, SOB", 9.32431, 47.39973, (0,), None, 686, 4),
    ("Ganterbrücke", 8.05227, 46.29527, (3,), None, 1450, 21),
    ("Wiesen viaduct", 9.7123, 46.6942, (1,), 2, 1190, 3),
    ("Schmittentobel viaduct", 9.6709, 46.6801, (1,), 2, 1042.6, 3),
    ("Brusio, the turn", 10.128, 46.2537, (1,), 2, 727, 3),
    # (not in the tiles, from the survey's lines; and one no map calls a bridge)
    ("Nydeggbrücke, Bern", 7.45875, 46.94845, (3,), None, 520, 1),
    ("Feldstrasse, Zug", 8.51651, 47.17995, (0,), None, 424.5, 0.4),
    # (the walks under two railway bridges, whose heights are the laser scan's)
    ("Grandfey, the walk", 7.16751, 46.82606, (5,), None, 592.9, 0.15),
    ("Sitter, SBB, the walk", 9.3222, 47.40362, (5,), None, 649.4, 0.15),
]


def read(data=None):
    return bridge_file.read(data or FILE.read_bytes())


def on_their_bodies(f):
    """The share of the pieces on a body whose middle lies on it: between its left and its right side."""
    first, spines, good = f["first"], np.concatenate([[0], np.cumsum(f["bodies"])]), []
    for i in np.flatnonzero(f["body"] >= 0):
        l, b = f["line"][first[i] : first[i + 1]], f["spine"][spines[f["body"][i]] : spines[f["body"][i] + 1]]
        j, k = (len(l) - 1) // 2, (math.cos(math.radians(l[0, 1])) * 111320, 111320)
        m, p = (l[j, :2] + l[j + 1, :2]) / 2 * k, b[:, :2] * k
        d, u = np.diff(p, axis=0), m - p[:-1]
        t = np.clip((d * u).sum(1) / np.maximum((d * d).sum(1), 1e-9), 0, 1)
        o = u - d * t[:, None]
        n = int(np.argmin(np.hypot(*o.T)))
        left = (d[n, 0] * o[n, 1] - d[n, 1] * o[n, 0]) / max(1e-9, math.hypot(*d[n]))
        sides = b[n, 3:] + (b[n + 1, 3:] - b[n, 3:]) * t[n]
        good.append(-sides[1] - 0.3 <= left <= sides[0] + 0.3)
    return float(np.mean(good))


def heights(f):
    """How far each piece lies above the body it is on, every 4 m along it where that is under it: metres."""
    first, spines, out = f["first"], np.concatenate([[0], np.cumsum(f["bodies"])]), []
    for i in np.flatnonzero(f["body"] >= 0):
        l, b = f["line"][first[i] : first[i + 1]], f["spine"][spines[f["body"][i]] : spines[f["body"][i] + 1]]
        k = np.array([math.cos(math.radians(l[0, 1])) * 111320, 111320])
        p, q = l[:, :2] * k, b[:, :2] * k
        run = np.concatenate([[0], np.cumsum(np.hypot(*np.diff(p, axis=0).T))])
        at = np.unique(np.concatenate([run, np.arange(0, run[-1], 4.0)]))
        x, y, z = np.interp(at, run, p[:, 0]), np.interp(at, run, p[:, 1]), np.interp(at, run, l[:, 2])
        d = np.diff(q, axis=0)
        u, v = x[:, None] - q[None, :-1, 0], y[:, None] - q[None, :-1, 1]
        t = (u * d[:, 0] + v * d[:, 1]) / np.maximum((d * d).sum(1), 1e-9)
        c = np.clip(t, 0, 1)
        n = np.argmin(np.hypot(u - c * d[:, 0], v - c * d[:, 1]), axis=1)
        r = np.arange(len(x))
        long, c = np.maximum(np.hypot(*d[n].T), 1e-9), c[r, n]
        side = (d[n, 0] * v[r, n] - d[n, 1] * u[r, n]) / long
        here = b[n] + (b[n + 1] - b[n]) * c[:, None]
        under = (np.abs(t[r, n] - c) * long < 0.5) & (side < here[:, 3]) & (-side < here[:, 4])
        out.append((z - here[:, 2])[under])
    return np.concatenate(out)


def ends(f):
    """Every end where no other piece goes on: piece, end (0, 1), and `heading`: its place in LV95 and its height, the way on from there, how it climbs, and how long the piece is."""
    out = []
    for i, (a, b) in enumerate(zip(f["first"][:-1], f["first"][1:])):
        l = np.column_stack([*metres(f["line"][a:b, 0], f["line"][a:b, 1]), f["line"][a:b, 2]])
        out += [(i, e, *heading(l if e else l[::-1])) for e in (0, 1) if not f["joined"][i] >> e & 1]
    return np.array(out)


def led_right(f, free, rows):
    """The ends that were led on, as the file has them: each at the land, as steep as a way is, and through no house and over nothing that lies deeper. An end that could be led on and has no word why it is not counts, too.
    - Returns: what is wrong, one line each"""
    bad, by_name, of = [], collections.defaultdict(list), {}
    for n, (i, e) in enumerate(free[:, :2].astype(int)):
        by_name[f"{f['id'][i]:08X}", e].append(n)
    for id8, e, x, y, by, word in rows:
        # (two pieces may have the same first eight digits)
        n = min(
            by_name[id8.upper(), e], key=lambda n: abs(math.hypot(free[n, 2] - x, free[n, 3] - y) - by), default=None
        )
        if n is None or abs(math.hypot(free[n, 2] - x, free[n, 3] - y) - by) > 0.4:
            bad.append(f"{id8} {e} is not {by} m from {x:.0f}, {y:.0f}")
        else:
            of[n] = by, word
    on = np.array([n for n, (by, _) in of.items() if by], int)
    by = np.array([of[n][0] for n in on])
    piece, under = free[on, 0].astype(int), surface(free[on, 2:4]) - free[on, 4]
    grows = np.bincount(piece, by, len(f["way"]))
    t = np.arange(16)
    old = free[on, 2:4] - free[on, 5:7] * by[:, None]
    below = (free[on, 4:5] + free[on, 7:8] * (t - by[:, None])) - surface(
        (old[:, None] + free[on, None, 5:7] * t[None, :, None]).reshape(-1, 2)
    ).reshape(len(on), -1)
    print(
        f"  {len(on)} are led on, by {np.median(by):.1f} m and at most {by.max():.1f}; they end {np.median(-under):.2f} m over the land, at most {np.nanmax(under):.2f} m under and {np.nanmax(-under):.2f} m over it"
    )

    def through(k):
        n = on[k]
        ring = strip(old[k], free[n, 5:7], by[k], f["width"][piece[k]])
        return [
            what
            for what, at in crossed(ring, old[k], free[n, 2:4], things(ring))
            if what == "house" or what != "water" and 2.7 < np.interp(at, t, below[k]) < 4.3
        ]

    with ThreadPoolExecutor(4) as p:
        met = list(p.map(through, range(len(on))))
    high = []
    for k, n in enumerate(on):
        i, kind = piece[k], KINDS[f["way"][piece[k]]]
        why = [
            w
            for w, no in (
                ("under the land", not under[k] <= 0.3),
                ("still in the air", under[k] < -2.5),
                ("stairs", kind == "stairs"),
                ("a long path", kind == "path" and by[k] > 5.05),
                ("steep", abs(free[n, 7]) > 0.22),
                ("longer than the piece was", grows[i] > free[n, 8] - grows[i] + 0.1),
            )
            if no
        ] + [f"through a {w}" if w == "house" else f"over {w}" for w in dict.fromkeys(met[k])]
        if why == ["over road"] and f"{f['id'][i]:08X}" in BESIDE_A_ROAD:
            why = []
        name = f"{f['id'][i]:08X} {free[n, 1]:.0f}, {kind} at {free[n, 2]:.0f}, {free[n, 3]:.0f}, led {by[k]:.1f} m"
        if why:
            bad.append(f"{name}: {', '.join(why)}" + (f" ({under[k]:.1f} m)" if under[k] > 0.3 else ""))
        new = below[k][: int(by[k]) + 1]
        if by[k] > 7.5 and (new > 4).mean() >= 0.5:
            high.append(f"{name}, {new.max():.0f} m over the land")
            if name[:8] not in LOOKED_AT:
                bad.append(f"{high[-1]}: nobody has looked at it")
    print(
        f"  long ones high over the land, all looked at but those named below: {len(high)}"
        + "".join("\n    " + h for h in high)
    )
    # An end may hang in the air over water or where a ramp was never finished, but not a few metres before its own bank without a word why.
    kind = f["way"][free[:, 0].astype(int)]
    rides, cut = ~np.isin(kind, (KINDS.index("path"), KINDS.index("stairs"))), f["cut"][free[:, 0].astype(int)] > 0
    over = free[:, 4] - land(free[:, 2:4])
    # (the service's steps of 2 m are not good enough where it matters)
    maybe = np.flatnonzero((over > 1) | rides & (over > -0.5))
    over[maybe] = free[maybe, 4] - surface(free[maybe, 2:4])
    # (a deck no map has begins and ends where its way leaves the land, `bridge_gaps.cut`: none of its ends is in the air)
    air = np.flatnonzero(
        cut & (over > np.where(np.isin(kind, [KINDS.index(k) for k in ("motorway", "road", "lane")]), 1.6, 2.6))
    )
    first = f["first"]
    beside = bridge_gaps.Beside(
        [
            np.column_stack([*metres(f["line"][a:b, 0], f["line"][a:b, 1]), f["line"][a:b, 2]])
            for a, b in zip(first[:-1], first[1:])
        ],
        f["width"],
    )
    air = [n for n in air if not beside(int(free[n, 0]), free[n, 2:5])]
    print(
        f"  {cut.sum()} ends are of decks cut from their way: nine tenths within {np.nanpercentile(over[cut], 90):.2f} m over the land, {len(air)} in the air"
    )
    bad += [
        f"{f['id'][int(free[n, 0])]:08X} {free[n, 1]:.0f}, {KINDS[kind[n]]} at {free[n, 2]:.0f}, {free[n, 3]:.0f}: a cut deck ends {over[n]:.1f} m over the land"
        for n in air
    ]
    hang = np.flatnonzero((over > 2.55) & ~cut)
    comes = (
        surface((free[hang, None, 2:4] + free[hang, None, 5:7] * t[None, 1:, None]).reshape(-1, 2)).reshape(
            len(hang), -1
        )
        >= free[hang, 4:5] + free[hang, 7:8] * t[1:] - 0.45
    )
    without = [n for n in hang[comes.any(1)] if n not in of]
    # An end up to 2.5 m over the land is brought down to it by the app (`BridgeMesh.eased`, over 14 m for each metre, 9 at least and 24 at most, or half the piece): a road or a railway that dives there by more than a tenth has its bank too far away, a word, or is short.
    long = np.minimum(np.clip(14 * np.abs(over - 0.06), 9, 24), np.maximum(1, free[:, 8] / 2))
    dives = np.flatnonzero(rides & ~cut & (over < 2.5) & (1.5 * (over - 0.06) / long > 0.1))
    bank = (
        surface((free[dives, None, 2:4] + free[dives, None, 5:7] * t[None, 1:8, None]).reshape(-1, 2)).reshape(
            len(dives), -1
        )
        >= free[dives, 4:5] + free[dives, 7:8] * t[1:8] - 0.05
    ).any(1)
    why = [
        "a word"
        if n in of and not of[n][0]
        else "led on to 0.6 m over it"
        if n in of
        else "short, 0.65 m at most"
        if over[n] <= 0.66
        else "no bank within 8 m"
        if not b
        else ""
        for n, b in zip(dives, bank)
    ]
    print(
        f"  {len(dives)} ends of roads and rails fall by more than a tenth in their last metres: "
        + ", ".join(f"{n} {w or 'without a reason'}" for w, n in collections.Counter(why).most_common())
    )
    diving = [
        f"{f['id'][int(free[n, 0])]:08X} {free[n, 1]:.0f}, {KINDS[kind[n]]} at {free[n, 2]:.0f}, {free[n, 3]:.0f} dives {over[n]:.1f} m, its bank is near"
        for n, w in zip(dives, why)
        if not w
    ]
    for d in diving[:20]:
        print("   ", d)
    # (a few lie at the limit, by the centimetres the file rounds by)
    if len(diving) > 10:
        bad.append(f"{len(diving)} roads and rails dive though their bank is near")
    words = collections.Counter(w for b, w in of.values() if not b)
    print(
        f"  {len(hang)} hang more than 2.5 m over the land; to {comes.any(1).sum()} of them it comes up within 15 m, left with a word: "
        + ", ".join(f"{n} {w}" for w, n in words.most_common())
    )
    bad += [
        f"{f['id'][int(free[n, 0])]:08X} {free[n, 1]:.0f} at {free[n, 2]:.0f}, {free[n, 3]:.0f} ends before its bank, and no word why"
        for n in without
    ]
    return bad


def odd_builds(f):
    """What holds a bridge, where nobody could build it like that: one foot of an arch without the other one, or both at one place, or a foot where there is no arch; a pylon where nothing hangs from ropes; a support that is there
    twice (two arches side by side may stand on one place), or beyond the ends.
    - Returns: one line each"""
    out, great, ropes = [], 0, 0
    starts = np.concatenate([[0], np.cumsum(f["bodies"])])
    for (what, i), b in f["builds"].items():
        a, z = (starts[i], starts[i + 1]) if what == "body" else (f["first"][i], f["first"][i + 1])
        l = f["spine" if what == "body" else "line"][a:z]
        long = bridge_gaps.run(np.column_stack(metres(l[:, 0], l[:, 1])))[-1]
        name = f"{f['id'][np.flatnonzero(f['body'] == i)[0] if what == 'body' else i]:08X}"
        feet = [s.at for s in b.supports if s.kind == bridge_file.FOOT]
        if len(feet) % 2 or any(v - u < 8 for u, v in zip(feet[::2], feet[1::2])):
            out.append(f"{name}: an arch with its feet at {', '.join(f'{x:.1f}' for x in feet)} m")
        word = STRUCTURES[(f["body_structure"] if what == "body" else f["structure"])[i]]
        if feet and word != "arch":
            out.append(f"{name}: a foot of an arch, and it is of the kind {word}")
        if any(s.kind == bridge_file.PYLON for s in b.supports) and word not in ("suspension", "cable-stayed"):
            out.append(f"{name}: a pylon, and it is of the kind {word}")
        if any(
            abs(s.at - r.at) < 0.3 and abs(s.beside - r.beside) < 0.3 and not s.kind == r.kind == bridge_file.FOOT
            for s, r in zip(b.supports, b.supports[1:])
        ):
            out.append(f"{name}: a support that is there twice")
        if b.supports and (min(s.at for s in b.supports) < 0 or max(s.at for s in b.supports) > long + 0.5):
            out.append(f"{name}: a support beyond its end")
        great, ropes = great + len(feet) // 2, ropes + any(s.kind == bridge_file.PYLON for s in b.supports)
    print(
        f"  of {len(f['builds'])} bridges it is known or worked out what holds them; {great} great arches with both feet, {ropes} bridges with pylons"
    )
    return out


def in_landmarks(f, marks):
    """Decks that lie in a landmark's model, by half of their length or more, and are drawn all the same: two of one thing, not more than 0.6 m higher or lower (a staircase leaves the walk it begins on).
    - Returns: one line each"""
    sys.path.insert(0, str(ROOT / "apps/ios/scripts/landmarks"))
    from kit import slm

    out, starts = [], f["line"][f["first"][:-1], :2]
    for m in marks:
        model = slm.read(ROOT / f"apps/ios/Santiago/Resources/Landmarks/{m['id']}.slm")
        t, k, o = (
            model["levels"][0]["tris"],
            np.array([math.cos(math.radians(model["lat"])) * 111320, 111320]),
            np.array([model["lon"], model["lat"]]),
        )
        n = np.cross(t[:, 1] - t[:, 0], t[:, 2] - t[:, 0])
        t = t[np.abs(n[:, 2]) > 0.7 * np.linalg.norm(n, axis=1)]
        a, u, v = t[:, 0], t[:, 1] - t[:, 0], t[:, 2] - t[:, 0]
        turn = u[:, 0] * v[:, 1] - u[:, 1] * v[:, 0]
        gone = {int(i.removeprefix("ID_").strip("{}")[:8], 16) for i in m.get("replaces", [])}
        for i in np.flatnonzero((np.abs((starts - o) * k) < model["reach"] + 800).all(1)):
            if int(f["id"][i]) in gone:
                continue
            l = f["line"][f["first"][i] : f["first"][i + 1]]
            p = np.column_stack([(l[:, :2] - o) * k, l[:, 2]])
            r = bridge_gaps.run(p)
            p = bridge_gaps.at(p, np.linspace(0, r[-1], max(2, int(r[-1]) + 1)))
            if not (np.hypot(*p[:, :2].T) < model["reach"]).any():
                continue
            w = p[:, None, :2] - a[None, :, :2]
            s, q = (
                (w[..., 0] * v[:, 1] - w[..., 1] * v[:, 0]) / turn,
                (u[:, 0] * w[..., 1] - u[:, 1] * w[..., 0]) / turn,
            )
            level = np.abs(a[:, 2] + s * u[:, 2] + q * v[:, 2] - p[:, None, 2]) < 0.6
            here = (level & (s >= 0) & (q >= 0) & (s + q <= 1)).any(1)
            if here.mean() >= 0.5 and here.sum() >= 3:
                out.append(
                    f"{f['id'][i]:08X} ({KINDS[f['way'][i]]}, {r[-1]:.0f} m) lies in {m['id']}, which does not stand for it"
                )
    return out


def gaps(f, cache):
    """Railways and roads metres over the land where the file has no deck, without a word why; and railway bridges of OpenStreetMap's where the land falls away and there is none.
    - Returns: what is wrong, one line each"""
    g = bridge_gaps
    bad, first = [], f["first"]
    lines = [
        np.column_stack([*metres(f["line"][a:b, 0], f["line"][a:b, 1]), f["line"][a:b, 2]])
        for a, b in zip(first[:-1], first[1:])
    ]
    # (a cut deck has the id of the line it is a part of: only that part counts)
    decks, words = g.Decks(f["way"], lines, np.where(f["cut"], 0, f["id"])), collections.defaultdict(list)
    for name, id8, x, y, long, high, word in json.loads(GAPS.read_text()):
        words[name, id8].append((x, y, long, word))
    rail, road, water = g.survey(cache)
    for name, l, places, kind in (
        ("rail", rail, g.rail_places(rail, cache), g.rail_kind),
        ("road", road, g.road_places(road, rail, water, cache).themselves(), g.road_kind),
    ):
        carried, why, built = (
            decks.carried(l, places.of, places.p, name == "rail"),
            collections.Counter(),
            l.kinds["KUNSTBAUTE"],
        )
        for a, b in g.hanging(places, np.zeros(len(carried), bool), g.CHECKED):
            why["there are"] += 1
        for a, b in g.hanging(places, carried, g.CHECKED):
            # (the last metres of a bridge, where the survey's line has a step or its deck in the tiles is shorter)
            if (
                places.s[b - 1] - places.s[a] < 3.1
                and decks.carry(places.p[a:b], name == "rail", beside=5.5, off=5).all()
            ):
                continue
            i, j = places.of[a], a + int(np.nanargmax(places.over[a:b]))
            id8, (x, y) = f"{l.t['id'][i]:08X}", places.p[j, :2]
            w = next(
                (
                    w
                    for u, v, long, w in words[name, id8]
                    if math.hypot(u - x, v - y) < long + places.s[b - 1] - places.s[a] + 5
                ),
                GAP_WORDS.get(id8),
            )
            # (asked for in steps of 2 m the land may be beside a wall; between them it is up at the way)
            if not w and (fine := np.nanmax(places.p[a:b, 2] - surface(places.p[a:b, :2]))) < g.CHECKED:
                w = "less than that, measured finer"
            why[w or "without a word"] += 1
            if not w:
                bad.append(
                    f"{name} {id8} ({built[i]}) hangs {fine:.1f} m over the land at {x:.0f}, {y:.0f} for {places.s[b - 1] - places.s[a]:.0f} m, and there is no deck"
                )
        n = why.pop("there are")
        print(
            f"  {name}: {n} parts of ways hang more than {g.CHECKED} m over the land; without a deck: "
            + (", ".join(f"{n} {w}" for w, n in why.most_common()) or "none")
        )
    # A deck is as high as the survey's own line of it (stairs and paths have their corners elsewhere in the tiles).
    where = {int(v): l[i] for l in (road, rail) for i, v in enumerate(l.t["id"])}
    off = np.array(
        [
            g.apart(l, where[int(v)], winds=True)
            if int(v) in where and k not in (KINDS.index("path"), KINDS.index("stairs"))
            else np.nan
            for v, k, l in zip(f["id"], f["way"], lines)
        ]
    )
    known, wrong = off[~np.isnan(off)], np.flatnonzero(off > 1.3)
    print(
        f"  of {len(known)} decks of rails and roads {(known < 0.3).mean():.1%} are within 0.3 m of the survey's height, {len(wrong)} more than 1.3 m off it; not compared: {np.isnan(off).sum()} paths, stairs and those of another number"
    )
    bad += [
        f"{f['id'][i]:08X} ({KINDS[f['way'][i]]}) at {lines[i][:, 0].mean():.0f}, {lines[i][:, 1].mean():.0f} is {off[i]:.1f} m off the survey's height"
        for i in wrong
    ]
    # A funicular's deck ends on the land, if its track gets there: its cars stay on the track.
    climbs = g.climbing(rail, f["id"], lines, f["joined"], g.CLIMBS + 0.1)
    print(f"  {len(climbs)} ends of funiculars' decks hang over the land though the track is on it within {g.ALONG} m")
    bad += [
        f"{f['id'][n]:08X} (funicular) ends over the land at {lines[n][-e, 0]:.0f}, {lines[n][-e, 1]:.0f}, though the track goes on to it"
        for n, e, _ in climbs
    ]
    # A bridge goes on to the land where its way does: with a deck no map has, or there is a word why not.
    # (that it cannot be led on straight is no reason, for a deck along the way can: only a house is, or what was looked at, `BY_EYE`)
    led = {
        (i, e)
        for i, e, _, _, by, w in json.loads(LED.read_text())
        if not by and w in ("motorway", "ramp", "bend", "house", "roundabout")
    }
    air = [
        (n, e, o, m)
        for n, e, o, m, *_ in g.in_the_air(rail, road, f["id"], f["way"], f["width"], lines, f["joined"])
        if (f"{f['id'][n]:08X}", e) not in led
    ]
    print(f"  {len(air)} ends hang more than {g.CHECKED} m over the land though their way is on it within {g.WIDE} m")
    # (nor is one that is not drawn, as a landmark stands for it)
    modelled = {
        int(i.removeprefix("ID_")[:8], 16)
        for m in json.loads(MARKS.read_text())["landmarks"]
        for i in m.get("replaces", [])
    }
    known = lambda n, e: next(
        (
            w
            for v in ("road", "rail")
            for u, y, long, w in words[v, f"{f['id'][n]:08X}"]
            if math.hypot(u - lines[n][-e, 0], y - lines[n][-e, 1]) < long + g.WIDE
        ),
        None,
    )
    bad += [
        f"{f['id'][n]:08X} ({KINDS[f['way'][n]]}) ends {o:.1f} m over the land at {lines[n][-e, 0]:.0f}, {lines[n][-e, 1]:.0f}, and its way is on it {m} m further on"
        for n, e, o, m in air
        if not known(n, e) and int(f["id"][n]) not in modelled and f"{f['id'][n]:08X}" not in GAP_WORDS
    ]
    # A deck lies along its way: not across it, though it may be wider than long, and without a hook. (Winding stairs turn back too: where the deck is the survey's line, point by point, it is right.)
    is_line = lambda l, q: len(l) == len(q) and min(np.hypot(*(l - p)[:, :2].T).max() for p in (q, q[::-1])) < 0.3

    # (a short one whose last part is led round into another road still begins along its way; one with its side taken for its middle does so at neither end)
    def led_round(l, q):
        r, d = g.run(l)[-1], q[-1, :2] - q[0, :2]
        ends = [np.diff(g.at(l, v)[:, :2], axis=0)[0] for v in ([0, min(3, r / 3)], [r - min(3, r / 3), r])]
        return any(abs(e @ d) > 0.9 * np.hypot(*e) * np.hypot(*d) for e in ends)

    turned, own = [], [{int(v): i for i, v in enumerate(l.t["id"]) if len(l[i]) > 1} for l in (road, rail)]
    for n, l in enumerate(lines):
        rides = int(KINDS[f["way"][n]] in ("rail", "narrow", "tram"))
        i = own[rides].get(int(f["id"][n]))
        # (eight digits are not enough to be sure: another thing somewhere else may have them too)
        if (
            i is not None
            and not f["cut"][n]
            and np.hypot(*((q := (road, rail)[rides][i])[:, :2].mean(0) - l[:, :2].mean(0))) < 500
            and (
                g.across(l, q)
                and not led_round(l, q)
                or g.turns_back(l, 0.5, -0.1)
                and not g.turns_back(q, 0.1, 0.1)
                and not is_line(l, q)
            )
        ):
            turned.append(n)
    print(f"  {len(turned)} decks lie across their way or have a hook")
    bad += [
        f"{f['id'][n]:08X} ({KINDS[f['way'][n]]}) at {lines[n][0, 0]:.0f}, {lines[n][0, 1]:.0f} lies across its way or has a hook"
        for n in turned
    ]
    # Two decks that go on into each other meet.
    joints = g.open_gaps(f["way"], lines, f["joined"], 1.0)
    print(f"  {len(joints)} open joints between two decks")
    bad += [
        f"{f['id'][i]:08X} ({KINDS[f['way'][i]]}) at {lines[i][-e, 0]:.0f}, {lines[i][-e, 1]:.0f} ends {np.hypot(*(p - lines[i][-e])[:2]):.1f} m before the deck that goes on there"
        for i, e, p in joints
    ]
    # An end that lies on another deck is joined to it: else the app would build a wall under a junction, or bring the road down to the land in the middle of a bridge.
    free = [(n, e) for n in range(len(lines)) for e in (0, 1) if not f["joined"][n] >> e & 1]
    on = [k for k, v in zip(free, g.on_another(f["width"], lines, free)) if v]
    print(f"  {len(on)} ends lie on another deck and are not joined to it")
    bad += [
        f"{f['id'][n]:08X} ({KINDS[f['way'][n]]}) ends on another deck at {lines[n][-e, 0]:.0f}, {lines[n][-e, 1]:.0f} and is not joined to it"
        for n, e in on
    ]
    # A road that ends in the air beside another one on a bridge goes on to it, if the survey has a level link there.
    links = g.linked(road, f["way"], f["width"], lines, f["joined"])
    print(f"  {len(links)} roads end in the air beside a bridge the survey links them to")
    bad += [
        f"the survey's link {i:08X} at {l[0, 0]:.0f}, {l[0, 1]:.0f} joins two roads on a bridge and has no deck"
        for i, _, _, l in links
    ]
    # What has a deck gets no other one.
    twice = g.doubles(f["way"], f["width"], lines, f["cut"])
    print(f"  {len(twice)} decks no map has lie on another one, {sum(m for _, _, m in twice)} m of them")
    bad += [
        f"{f['id'][n]:08X} ({KINDS[f['way'][n]]}, cut) at {lines[n][:, 0].mean():.0f}, {lines[n][:, 1].mean():.0f} lies on {f['id'][m]:08X} for {long} m"
        for n, m, long in twice
    ]
    # What no map calls a bridge is no steeper than a way of its kind is: else it is a lift, a ladder or a step in the survey's line. Of the others only stairs and funiculars climb more than a metre for each metre.
    climb = np.array([g.steepest(l) for l in lines])
    most = np.where(f["cut"], [g.STEEPEST[int(k)] + 0.03 for k in f["way"]], 1.0)
    steep = np.flatnonzero((climb > most) & (f["way"] != KINDS.index("stairs")) & (f["climbs"] == 0))
    print(
        "  the steepest 2 m of a deck no map has: "
        + ", ".join(
            f"{k} {climb[m].max():.2f}" for n, k in enumerate(KINDS) if (m := (f["way"] == n) & (f["cut"] > 0)).any()
        )
        + "; of the others: "
        + ", ".join(
            f"{k} {climb[m].max():.2f}" for n, k in enumerate(KINDS) if (m := (f["way"] == n) & (f["cut"] == 0)).any()
        )
    )
    bad += [
        f"{f['id'][n]:08X} ({KINDS[f['way'][n]]}{', cut' if f['cut'][n] else ''}) at {lines[n][:, 0].mean():.0f}, {lines[n][:, 1].mean():.0f} climbs {climb[n]:.2f} m for each metre"
        for n in steep
        if f"{f['id'][n]:08X}" not in STEEP
    ]
    # What is left in the air, and what the survey has there: most are right so, but nobody has looked at each.
    left = [
        (n, w if int(f["id"][n]) not in modelled else "a landmark stands for it")
        for n, e, _, w in g.loose(rail, road, f["id"], f["way"], f["width"], lines, f["joined"])
    ]
    for name, these in (("roads and rails", False), ("paths and stairs", True)):
        c = collections.Counter(w for n, w in left if (KINDS[f["way"][n]] in ("path", "stairs")) == these)
        print(
            f"  {c.total()} free ends of {name} hang more than {g.CHECKED} m over the land: "
            + ", ".join(f"{n} {w}" for w, n in c.most_common())
        )
    # Below a deck the app draws what the maps have as a tunnel as a road or a track on the land: only what is there.
    cuts = np.flatnonzero(f["cut"])
    shallow = g.open_below(rail, road, [lines[i] for i in cuts])
    print(f"  below {shallow.sum()} of the {len(cuts)} decks no map has a way goes through on the land")
    bad += [
        f"{f['id'][i]:08X} at {lines[i][0, 0]:.0f}, {lines[i][0, 1]:.0f}: what is below it is {'not ' if on else ''}deep under the land"
        for i, on in zip(cuts, shallow)
        if on != f["opens"][i]
    ]
    bad += [
        f"{f['id'][i]:08X} is a known bridge and opens what is below"
        for i in np.flatnonzero(f["opens"] & ~f["cut"] & 1)
    ]
    # OpenStreetMap's: another survey, drawn by other people, so without heights: the land falls below the line from one end to the other.
    P, of = [], []
    ways = [
        e
        for e in pickle.loads((pathlib.Path(cache) / "osm.pickle").read_bytes())
        if e["tags"].get("railway") in ("rail", "light_rail", "subway", "tram", "narrow_gauge", "funicular")
        and e["tags"].get("bridge", "no") != "no"
    ]
    for n, e in enumerate(ways):
        q = np.array([(p["lon"], p["lat"]) for p in e["geometry"] if p])
        q = np.column_stack([*metres(q[:, 0], q[:, 1]), np.zeros(len(q))])
        v = np.linspace(0, g.run(q)[-1], max(3, int(g.run(q)[-1] / 3) + 1))
        P.append(g.at(q, v))
        of.append(np.full(len(v), n))
    P, of = np.concatenate(P), np.concatenate(of)
    on, under = decks.carry(P, True, beside=6, off=1e9), g._heights(P, land, pathlib.Path(cache) / "osm-land.npz")
    known = collections.Counter()
    for n, e in enumerate(ways):
        a, b = np.searchsorted(of, n), np.searchsorted(of, n, "right")
        if on[a:b].mean() >= 0.5:
            known["have a deck"] += 1
            continue
        down = np.linspace(under[a], under[b - 1], b - a) - under[a:b]
        if np.nanmax(down) < g.CHECKED:
            known["none, but the land does not fall away"] += 1
            continue
        x, y = P[(a + b) // 2, :2]
        known["none"] += 1
        w = OSM_WORDS.get(e["id"])
        if w:
            known[w] += 1
        else:
            bad.append(
                f"OpenStreetMap's way {e['id']} ({e['tags']['railway']}) at {x:.0f}, {y:.0f}, {np.nanmax(down):.1f} m over the land, has no deck"
            )
    print(f"  of OpenStreetMap's {len(ways)} railway bridges: " + ", ".join(f"{n} {w}" for w, n in known.most_common()))
    return bad


if __name__ == "__main__":
    a = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    a.add_argument("--ends", action="store_true")
    a.add_argument("--gaps", metavar="folder", help="the folder of make-bridges.py's --cache")
    a.add_argument(
        "--worst",
        metavar="folder",
        help="the same: how the ends meet the land and their way, what holds the bridges, and the 30 places still worst",
    )
    a.add_argument("--file", type=pathlib.Path, default=FILE, help="another one, to compare with")
    a.add_argument(
        "--before",
        type=pathlib.Path,
        metavar="file",
        help="an older one: which bridges have lost their measured piers since",
    )
    a.add_argument(
        "--last",
        type=pathlib.Path,
        metavar="file",
        help="the one before: where a bridge opens far wider since, for a pier nobody has measured has gone",
    )
    a = a.parse_args()
    f, bad = read(a.file.read_bytes()), []
    first, line = f["first"], f["line"]
    kx = np.cos(np.radians(line[:, 1])) * 111320
    run = np.hypot(np.diff(line[:, 0]) * kx[:-1], np.diff(line[:, 1]) * 111320)
    run[first[1:-1] - 1] = 0
    length = np.add.reduceat(np.append(run, 0), first[:-1])
    print(
        f"{len(f['way'])} pieces, {len(line)} points, {length.sum() / 1000:.0f} km, {(f['body'] >= 0).sum()} on {len(f['bodies'])} bodies; {a.file.stat().st_size / 1e6:.2f} MB"
    )
    print(
        "  "
        + ", ".join(f"{KINDS[k]} {n}" for k, n in sorted(collections.Counter(f["way"].tolist()).items()))
        + "; "
        + ", ".join(f"{STRUCTURES[k]} {n}" for k, n in sorted(collections.Counter(f["structure"].tolist()).items()))
    )
    if len(f["way"]) < 55_000:
        bad.append("too few pieces")
    if line[:, 0].min() < 5.9 or line[:, 0].max() > 10.6 or line[:, 1].min() < 45.8 or line[:, 1].max() > 47.9:
        bad.append("a bridge outside the country")
    if line[:, 2].min() < 150 or line[:, 2].max() > 4000:
        bad.append(f"heights {line[:, 2].min()} to {line[:, 2].max()}")
    if f["width"].min() < 0.3 or f["width"].max() > 60:
        bad.append(f"widths {f['width'].min()} to {f['width'].max()}")
    if min(f["spine"][:, 3].min(), f["spine"][:, 4].min()) < 0 or f["spine"][:, 3:].max() > 120:
        bad.append("a body with odd sides")
    share = on_their_bodies(f)
    print(f"  {share * 100:.1f} % of those on a body lie between its sides")
    if share < 0.98:
        bad.append("bodies beside what they carry")
    # (a road lower than its body is hidden in it, one that is more than its own 1.2 m and what the body is sunk above it hangs in the air: `BridgeMesh`)
    above = heights(f)
    hidden, hangs = (above < -0.3).sum(), (above > 1.34).sum()
    print(
        f"  of {len(above)} places on a body {hidden} lie more than 0.3 m under its top (lowest {above.min():.2f} m), {hangs} more than 1.34 m over it (highest {above.max():.2f} m)"
    )
    # (one place is a kink of the survey's own, in a ramp by Bellinzona)
    if hidden > 3 or above.min() < -0.6 or hangs:
        bad.append("bodies higher or lower than what they carry")
    odd = odd_builds(f)
    for w in odd[:20]:
        print("   ", w)
    if odd:
        bad.append(f"{len(odd)} supports nobody could build")
    held, table = proof.Held(f, [None, *STRUCTURES[1:]]), json.loads(PUBLISHED.read_text())
    wrong = proof.as_published(
        held,
        table,
        pathlib.Path(folder) / f"proof-{a.file.stem}-known-{'worst' if a.worst else 'gaps'}.npz"
        if (folder := a.worst or a.gaps)
        else None,
        OTHERWISE,
    )
    for w in wrong[:40]:
        print("   ", w)
    if wrong:
        bad.append(f"{len(wrong)} well-known bridges not as they are published")
    wrong = proof.aside(f)
    for w in wrong[:40]:
        print("   ", w)
    if wrong:
        bad.append(f"{len(wrong)} measured piers beside their deck")
    wrong = proof.crowded(held)
    for w in wrong[:40]:
        print("   ", w)
    if wrong:
        bad.append(f"{len(wrong)} worked-out piers up against another one")
    inside, beside, places = proof.edge_in_lane(f)
    was = proof.edge_in_lane(read(a.before.read_bytes())) if a.before else None
    print(
        f"  the edge of a slab lies in one of its own lanes for {inside} m, and {beside} m of lanes are beside their slab, at {len(places)} places"
        + (f" (in the older file {was[0]} m and {was[1]} m, at {len(was[2])})" if was else "")
    )
    wrong = [
        f"{i} is up to {far:.1f} m beyond the edge of its slab for {n} m at {x:.0f}, {y:.0f}"
        for n, _, far, i, x, y in places
        if n > proof.CROSSES
    ]
    for w in wrong[:40]:
        print("   ", w)
    if wrong:
        bad.append(f"{len(wrong)} lanes beside their slab")
    if was and inside + beside > was[0] + was[1]:
        bad.append("more of the lanes beside their slab than in the older file")
    if a.before:
        wrong = proof.lost(f, read(a.before.read_bytes()), FEWER)
        for w in wrong[:40]:
            print("   ", w)
        if wrong:
            bad.append(f"{len(wrong)} bridges have lost their measured piers")
    if a.last:
        wrong = proof.opened(held, read(a.last.read_bytes()), [None, *STRUCTURES[1:]], table, OPENED)
        for w in wrong[:60]:
            print("   ", w)
        if wrong:
            bad.append(f"{len(wrong)} openings have become far wider")
    of = np.repeat(np.arange(len(f["way"])), f["counts"])
    # (between two points a piece is straight: the nearest point of a line, not of its corners)
    for name, x, y, ways, structure, height, off in KNOWN:
        k = math.cos(math.radians(y)) * 111320
        p, q = line[:-1], line[1:]
        same = of[:-1] == of[1:]
        d, u = (q - p)[:, :2] * (k, 111320), ((x, y) - p[:, :2]) * (k, 111320)
        t = np.clip((d * u).sum(1) / np.maximum((d * d).sum(1), 1e-9), 0, 1)
        away = np.where(same & np.isin(f["way"][of[:-1]], ways), np.hypot(*(u - d * t[:, None]).T), np.inf)
        j = int(np.argmin(away))
        i = of[j]
        h = p[j, 2] + (q - p)[j, 2] * t[j]
        ok = away[j] < 60 and abs(h - height) <= off and (structure is None or structure == f["structure"][i])
        print(
            f"  {name}: {h:.1f} m, {length[i]:.0f} m long, {KINDS[f['way'][i]]}, {STRUCTURES[f['structure'][i]]}, {away[j]:.0f} m from the place asked for{'' if ok else '   <- not as known'}"
        )
        if not ok:
            bad.append(name)
    ids, wanted = set(f["id"].tolist()), collections.Counter()
    if MARKS.exists():
        for m in json.loads(MARKS.read_text())["landmarks"]:
            there = [u for u in m.get("replaces", []) if int(u.removeprefix("ID_").strip("{}")[:8], 16) in ids]
            if there:
                print(f"  {m['id']} stands for {len(there)} of them")
        # (their models lie on these lines)
        of = {
            int(i, 16): np.array(l)
            for i, l in json.loads((ROOT / "apps/ios/scripts/bridge-marks.json").read_text()).items()
        }

        def as_it_is(i, l):
            """Whether a piece of that number passes every point of a line, to 5 cm."""
            q = np.column_stack([*metres(l[:, 0], l[:, 1]), l[:, 2]])
            for a, b in zip(f["first"][:-1][f["id"] == i], f["first"][1:][f["id"] == i]):
                p = np.column_stack([*metres(f["line"][a:b, 0], f["line"][a:b, 1]), f["line"][a:b, 2]])
                d = np.diff(p, axis=0)
                t = np.clip(
                    ((q[:, None] - p[:-1])[:, :, :2] * d[:, :2]).sum(2) / np.maximum((d[:, :2] ** 2).sum(1), 1e-9), 0, 1
                )
                if (np.abs(q[:, None] - p[:-1] - d * t[:, :, None]).max(2).min(1) < 0.05).all():
                    return True
            return False

        off = [f"{i:08X}" for i, l in of.items() if not as_it_is(i, l)]
        print(f"  {len(of) - len(off)} of {len(of)} pieces are as the model of their landmark has them")
        if off:
            bad.append("not as their landmark has them: " + ", ".join(off))
        twice = in_landmarks(f, json.loads(MARKS.read_text())["landmarks"])
        for w in twice[:20]:
            print("   ", w)
        if twice:
            bad.append(f"{len(twice)} decks in a landmark's model")
    if a.ends:
        free = ends(f)
        over = free[:, 4] - land(free[:, 2:4])
        known = ~np.isnan(over)
        d = np.abs(over[known])
        print(
            f"  {len(free)} ends meet the land ({(~known).sum()} where it has no height): half within {np.median(d):.2f} m of it, nine tenths within {np.quantile(d, 0.9):.2f} m, {np.mean(d < 2.5) * 100:.1f} % within 2.5 m"
        )
        if known.mean() < 0.95 or np.median(d) > 0.6 or np.mean(d < 2.5) < 0.95:
            bad.append("ends off the land")
        wrong = led_right(f, free, json.loads(LED.read_text()))
        for w in wrong[:40]:
            print("   ", w)
        if wrong:
            bad.append(f"{len(wrong)} ends led on wrongly, or not")
    if a.gaps:
        wrong = gaps(f, a.gaps)
        for w in wrong[:60]:
            print("   ", w)
        if wrong:
            bad.append(f"{len(wrong)} ways without their bridge")
    if a.worst:
        kept = lambda name: pathlib.Path(a.worst) / f"proof-{a.file.stem}-{name}.npz"
        lines = [
            np.column_stack([*metres(line[u:v, 0], line[u:v, 1]), line[u:v, 2]]) for u, v in zip(first[:-1], first[1:])
        ]
        rail, road, water = bridge_gaps.survey(a.worst)
        rows, wrong = proof.standing(f, lines, road, rail)
        rows += (
            proof.steps(f, lines, road, rail, kept("ends"))
            + proof.beside(f, lines, road, rail)
            + proof.buried(f, lines, road, rail, kept("decks"))
            + proof.others(f, lines, road, rail, a.worst, kept("others"))
        )
        bad += (
            wrong[:20]
            + proof.doubled(f, lines)[:20]
            + proof.parted(f, lines, bridge_gaps.survey(a.worst, by_scan=False)[:2])[:20]
        )
        wrong = proof.in_walls(f, lines, (rail, road), a.worst)
        for w in wrong[:20]:
            print("   ", w)
        if wrong:
            bad.append(f"{len(wrong)} decks stick out of the house of their covered bridge")
        wrong = proof.too_wide(held, table, kept("spans"), (rail, road, water), WIDE)
        for w in wrong[:40]:
            print("   ", w)
        if wrong:
            bad.append(f"{len(wrong)} openings without a pier that should have one")
        print("  the 30 places still worst:")
        for w in proof.worst(rows, f):
            print("   ", w)
    print("all as it should be" if not bad else "NOT RIGHT: " + "; ".join(bad))
    sys.exit(bool(bad))
