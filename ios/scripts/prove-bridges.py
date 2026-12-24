#!/usr/bin/env python3
"""Checks `Resources/Data/Map/bridges.bin`, as `make-bridges.py` has written it: that it reads back whole, that all of the country's bridges are in it, that known ones have their height and
length, that the ends where no other piece goes on lie on swisstopo's land (its height service), that those `make-bridges.py` has led on (`bridge-ends.json`) end at the land and go through nothing, and that the
bridges a landmark or a station stands for are there.

Usage: python ios/scripts/prove-bridges.py [--ends]        (numpy; some seconds, or some minutes with the ends)
"""
import argparse, collections, json, math, pathlib, struct, sys, zlib
import numpy as np
from concurrent.futures import ThreadPoolExecutor
from swiss_land import crossed, heading, land, metres, strip, surface, things

ROOT = pathlib.Path(__file__).resolve().parents[2]
FILE = ROOT / "ios/Santiago/Resources/Data/Map/bridges.bin"
LED = ROOT / "ios/scripts/bridge-ends.json"
# Ends led on by more than 7.5 m and high over the land: looked at on swisstopo's aerial pictures (24 December 2026), they lie on their own road or track, or go into their tunnel. Others of that kind have a word in `BY_EYE` (make-bridges.py).
LOOKED_AT = set("""0108B8A8 05B7E63E 19471239 252539E5 5D44D3B0 77905DC4 850A59A3 87D60F3C 97525700 9BF4CCAF A49B6933 B21E3D4A B39E553C BA2E13C1 BFFAC7A4 CB3EE1E9 E5A95E3A E610E22F FD30C79D 23039F77 7D84E202 8586C97B B42C488F""".split())
KINDS, STRUCTURES = ["rail", "narrow", "motorway", "road", "lane", "path", "stairs", "tram"], ["-", "beam", "arch", "truss", "suspension", "cable-stayed"]
# Name, place, kind, structure, metres above the sea of the deck there (swissTLM3D as the web app's bridges have it), and how far that may be off.
KNOWN = [("Kornhausbrücke, Bern", 7.44848, 46.95061, (3,), 2, 545, 5), ("rails over the Aare, Bern", 7.44119, 46.95257, (0,), 2, 540, 2), ("Landwasserviadukt", 9.67598, 46.68095, (1,), 2, 1052.5, 2.5),
         ("Hardbrücke, Zürich", 8.51704, 47.38508, (2, 3, 4), None, 411, 5), ("Sitter, SOB", 9.32431, 47.39973, (0,), None, 686, 4), ("Ganterbrücke", 8.05227, 46.29527, (3,), None, 1450, 21),
         ("Wiesen viaduct", 9.7123, 46.6942, (1,), 2, 1190, 3), ("Schmittentobel viaduct", 9.6709, 46.6801, (1,), 2, 1042.6, 3), ("Brusio, the turn", 10.128, 46.2537, (1,), 2, 727, 3)]


def read(data=None):
    data = data or FILE.read_bytes()
    magic, version, size = data[:4], *struct.unpack("<II", data[4:12])
    raw = zlib.decompress(data[12:], -15)
    assert magic == b"SNBR" and version == 1 and len(raw) == size
    n, m = struct.unpack("<II", raw[:8])
    cols, at = [], 8
    while at < len(raw):
        k, = struct.unpack("<I", raw[at:at + 4])
        cols.append(raw[at + 4:at + 4 + k])
        at += 4 + k
    assert at == len(raw) and len(cols) == 16

    def numbers(c):
        b = np.frombuffer(c, np.uint8)
        ends = np.flatnonzero(b < 128)
        starts = np.concatenate([[0], ends[:-1] + 1])
        out = np.zeros(len(ends), np.int64)
        for k in range(int((ends - starts).max(initial=0)) + 1):
            on = starts + k <= ends
            out[on] |= (b[(starts + k)[on]] & 127).astype(np.int64) << (7 * k)
        return out
    steps = lambda c: np.cumsum((lambda v: (v >> 1) ^ -(v & 1))(numbers(c)))
    counts, way = numbers(cols[0]), np.frombuffer(cols[1], np.uint8)
    out = dict(counts=counts, way=way & 15, joined=way >> 4, structure=np.frombuffer(cols[2], np.uint8), width=numbers(cols[3]) / 100, id=np.frombuffer(cols[4], "<u4"), body=numbers(cols[5]) - 1,
               line=np.stack([steps(cols[6]) / 4e6, steps(cols[7]) / 4e6, steps(cols[8]) / 100], axis=1), bodies=numbers(cols[9]), body_structure=np.frombuffer(cols[10], np.uint8) & 15,
               spine=np.stack([steps(cols[11]) / 4e6, steps(cols[12]) / 4e6, steps(cols[13]) / 100, steps(cols[14]) / 100, steps(cols[15]) / 100], axis=1))
    assert len(way) == len(out["structure"]) == len(out["width"]) == len(out["id"]) == len(out["body"]) == n and len(out["bodies"]) == m
    assert counts.sum() == len(out["line"]) and out["bodies"].sum() == len(out["spine"]) and out["body"].max() < m
    out["first"] = np.concatenate([[0], np.cumsum(counts)])
    return out


def on_their_bodies(f):
    """The share of the pieces on a body whose middle lies on it: between its left and its right side."""
    first, spines, good = f["first"], np.concatenate([[0], np.cumsum(f["bodies"])]), []
    for i in np.flatnonzero(f["body"] >= 0):
        l, b = f["line"][first[i]:first[i + 1]], f["spine"][spines[f["body"][i]]:spines[f["body"][i] + 1]]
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
        l, b = f["line"][first[i]:first[i + 1]], f["spine"][spines[f["body"][i]]:spines[f["body"][i] + 1]]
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
    for n, (i, e) in enumerate(free[:, :2].astype(int)): by_name[f"{f['id'][i]:08X}", e].append(n)
    for id8, e, x, y, by, word in rows:
        # (two pieces may have the same first eight digits)
        n = min(by_name[id8.upper(), e], key=lambda n: abs(math.hypot(free[n, 2] - x, free[n, 3] - y) - by), default=None)
        if n is None or abs(math.hypot(free[n, 2] - x, free[n, 3] - y) - by) > 0.4: bad.append(f"{id8} {e} is not {by} m from {x:.0f}, {y:.0f}")
        else: of[n] = by, word
    on = np.array([n for n, (by, _) in of.items() if by], int)
    by = np.array([of[n][0] for n in on])
    piece, under = free[on, 0].astype(int), surface(free[on, 2:4]) - free[on, 4]
    grows = np.bincount(piece, by, len(f["way"]))
    t = np.arange(16)
    old = free[on, 2:4] - free[on, 5:7] * by[:, None]
    below = (free[on, 4:5] + free[on, 7:8] * (t - by[:, None])) - surface((old[:, None] + free[on, None, 5:7] * t[None, :, None]).reshape(-1, 2)).reshape(len(on), -1)
    print(f"  {len(on)} are led on, by {np.median(by):.1f} m and at most {by.max():.1f}; they end {np.median(-under):.2f} m over the land, at most {np.nanmax(under):.2f} m under and {np.nanmax(-under):.2f} m over it")

    def through(k):
        n = on[k]
        ring = strip(old[k], free[n, 5:7], by[k], f["width"][piece[k]])
        return [what for what, at in crossed(ring, old[k], free[n, 2:4], things(ring)) if what == "house" or what != "water" and 2.6 < np.interp(at, t, below[k]) < 4.4]

    with ThreadPoolExecutor(4) as p: met = list(p.map(through, range(len(on))))
    high = []
    for k, n in enumerate(on):
        i, kind = piece[k], KINDS[f["way"][piece[k]]]
        why = [w for w, no in (("under the land", not under[k] <= 0.3), ("still in the air", under[k] < -2.5), ("stairs", kind == "stairs"), ("a long path", kind == "path" and by[k] > 5.05), ("steep", abs(free[n, 7]) > 0.22),
                               ("longer than the piece was", grows[i] > free[n, 8] - grows[i] + 0.1)) if no] + [f"through a {w}" if w == "house" else f"over {w}" for w in dict.fromkeys(met[k])]
        name = f"{f['id'][i]:08X} {free[n, 1]:.0f}, {kind} at {free[n, 2]:.0f}, {free[n, 3]:.0f}, led {by[k]:.1f} m"
        if why: bad.append(f"{name}: {', '.join(why)}" + (f" ({under[k]:.1f} m)" if under[k] > 0.3 else ""))
        new = below[k][:int(by[k]) + 1]
        if by[k] > 7.5 and (new > 4).mean() >= 0.5:
            high.append(f"{name}, {new.max():.0f} m over the land")
            if name[:8] not in LOOKED_AT: bad.append(f"{high[-1]}: nobody has looked at it")
    print(f"  long ones high over the land, all looked at but those named below: {len(high)}" + "".join("\n    " + h for h in high))
    # An end may hang in the air over water or where a ramp was never finished, but not a few metres before its own bank without a word why.
    kind = f["way"][free[:, 0].astype(int)]
    rides = ~np.isin(kind, (KINDS.index("path"), KINDS.index("stairs")))
    over = free[:, 4] - land(free[:, 2:4])
    # (the service's steps of 2 m are not good enough where it matters)
    maybe = np.flatnonzero((over > 1) | rides & (over > -0.5))
    over[maybe] = free[maybe, 4] - surface(free[maybe, 2:4])
    hang = np.flatnonzero(over > 2.55)
    comes = surface((free[hang, None, 2:4] + free[hang, None, 5:7] * t[None, 1:, None]).reshape(-1, 2)).reshape(len(hang), -1) >= free[hang, 4:5] + free[hang, 7:8] * t[1:] - 0.45
    without = [n for n in hang[comes.any(1)] if n not in of]
    # An end up to 2.5 m over the land is brought down to it by the app (`BridgeMesh.eased`, over 9 m or half the piece): a road or a railway that dives there by more than a tenth has its bank too far away, a word, or is short.
    long = np.minimum(9, np.maximum(1, free[:, 8] / 2))
    dives = np.flatnonzero(rides & (over < 2.5) & (1.5 * (over - 0.06) / long > 0.1))
    bank = (surface((free[dives, None, 2:4] + free[dives, None, 5:7] * t[None, 1:8, None]).reshape(-1, 2)).reshape(len(dives), -1) >= free[dives, 4:5] + free[dives, 7:8] * t[1:8] - 0.05).any(1)
    why = ["a word" if n in of and not of[n][0] else "led on to 0.6 m over it" if n in of else "short, 0.65 m at most" if over[n] <= 0.66 else "no bank within 8 m" if not b else "" for n, b in zip(dives, bank)]
    print(f"  {len(dives)} ends of roads and rails fall by more than a tenth in their last metres: " + ", ".join(f"{n} {w or 'without a reason'}" for w, n in collections.Counter(why).most_common()))
    diving = [f"{f['id'][int(free[n, 0])]:08X} {free[n, 1]:.0f}, {KINDS[kind[n]]} at {free[n, 2]:.0f}, {free[n, 3]:.0f} dives {over[n]:.1f} m, its bank is near" for n, w in zip(dives, why) if not w]
    for d in diving[:20]: print("   ", d)
    # (a few lie at the limit, by the centimetres the file rounds by)
    if len(diving) > 10: bad.append(f"{len(diving)} roads and rails dive though their bank is near")
    words = collections.Counter(w for b, w in of.values() if not b)
    print(f"  {len(hang)} hang more than 2.5 m over the land; to {comes.any(1).sum()} of them it comes up within 15 m, left with a word: " + ", ".join(f"{n} {w}" for w, n in words.most_common()))
    bad += [f"{f['id'][int(free[n, 0])]:08X} {free[n, 1]:.0f} at {free[n, 2]:.0f}, {free[n, 3]:.0f} ends before its bank, and no word why" for n in without]
    return bad


if __name__ == "__main__":
    a = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    a.add_argument("--ends", action="store_true")
    a = a.parse_args()
    f, bad = read(), []
    first, line = f["first"], f["line"]
    kx = np.cos(np.radians(line[:, 1])) * 111320
    run = np.hypot(np.diff(line[:, 0]) * kx[:-1], np.diff(line[:, 1]) * 111320)
    run[first[1:-1] - 1] = 0
    length = np.add.reduceat(np.append(run, 0), first[:-1])
    print(f"{len(f['way'])} pieces, {len(line)} points, {length.sum() / 1000:.0f} km, {(f['body'] >= 0).sum()} on {len(f['bodies'])} bodies; {FILE.stat().st_size / 1e6:.2f} MB")
    print("  " + ", ".join(f"{KINDS[k]} {n}" for k, n in sorted(collections.Counter(f["way"].tolist()).items())) + "; " + ", ".join(f"{STRUCTURES[k]} {n}" for k, n in sorted(collections.Counter(f["structure"].tolist()).items())))
    if len(f["way"]) < 55_000: bad.append("too few pieces")
    if line[:, 0].min() < 5.9 or line[:, 0].max() > 10.6 or line[:, 1].min() < 45.8 or line[:, 1].max() > 47.9: bad.append("a bridge outside the country")
    if line[:, 2].min() < 150 or line[:, 2].max() > 4000: bad.append(f"heights {line[:, 2].min()} to {line[:, 2].max()}")
    if f["width"].min() < 0.3 or f["width"].max() > 60: bad.append(f"widths {f['width'].min()} to {f['width'].max()}")
    if min(f["spine"][:, 3].min(), f["spine"][:, 4].min()) < 0 or f["spine"][:, 3:].max() > 120: bad.append("a body with odd sides")
    share = on_their_bodies(f)
    print(f"  {share * 100:.1f} % of those on a body lie between its sides")
    if share < 0.98: bad.append("bodies beside what they carry")
    # (a road lower than its body is hidden in it, one that is more than its own 1.2 m and what the body is sunk above it hangs in the air: `BridgeMesh`)
    above = heights(f)
    hidden, hangs = (above < -0.3).sum(), (above > 1.34).sum()
    print(f"  of {len(above)} places on a body {hidden} lie more than 0.3 m under its top (lowest {above.min():.2f} m), {hangs} more than 1.34 m over it (highest {above.max():.2f} m)")
    # (one place is a kink of the survey's own, in a ramp by Bellinzona)
    if hidden > 3 or above.min() < -0.6 or hangs: bad.append("bodies higher or lower than what they carry")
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
        print(f"  {name}: {h:.1f} m, {length[i]:.0f} m long, {KINDS[f['way'][i]]}, {STRUCTURES[f['structure'][i]]}, {away[j]:.0f} m from the place asked for{'' if ok else '   <- not as known'}")
        if not ok: bad.append(name)
    ids, wanted = set(f["id"].tolist()), collections.Counter()
    marks = ROOT / "ios/Santiago/Resources/Landmarks/landmarks.json"
    if marks.exists():
        for m in json.loads(marks.read_text())["landmarks"]:
            there = [u for u in m.get("replaces", []) if int(u.removeprefix("ID_").strip("{}")[:8], 16) in ids]
            if there: print(f"  {m['id']} stands for {len(there)} of them")
    if a.ends:
        free = ends(f)
        over = free[:, 4] - land(free[:, 2:4])
        known = ~np.isnan(over)
        d = np.abs(over[known])
        print(f"  {len(free)} ends meet the land ({(~known).sum()} where it has no height): half within {np.median(d):.2f} m of it, nine tenths within {np.quantile(d, 0.9):.2f} m, {np.mean(d < 2.5) * 100:.1f} % within 2.5 m")
        if known.mean() < 0.95 or np.median(d) > 0.6 or np.mean(d < 2.5) < 0.95: bad.append("ends off the land")
        wrong = led_right(f, free, json.loads(LED.read_text()))
        for w in wrong[:40]: print("   ", w)
        if wrong: bad.append(f"{len(wrong)} ends led on wrongly, or not")
    print("all as it should be" if not bad else "NOT RIGHT: " + "; ".join(bad))
    sys.exit(bool(bad))
