#!/usr/bin/env python3
"""Makes `Resources/Data/Map/cableways.bin`: every cableway of Switzerland for the 3D map, with its supports, how high the rope is on each and how far it hangs between them.
What it is made from and how good it is: `ios/docs/cableways.md`. `CablewayFile` in the app reads it, `prove-cableways.py` checks it.

The file: "SNCW", a version, how long the rest is, then all of it packed with raw deflate: the numbers of lines and spots, and columns, each with its length before it (see `write`).

Usage: ~/Library/Caches/santiago-landmarks/venv/bin/python ios/scripts/make-cableways.py [--only "Titlis,Eiger Express"]      (numpy, scipy)"""
import argparse, collections, json, math, pathlib, struct, sys, zlib
from concurrent.futures import ThreadPoolExecutor
import numpy as np
from scipy.spatial import cKDTree
import cableway_sources as src
from swiss_land import degrees, land

OUT, FACTS = src.ROOT / "ios/Santiago/Resources/Data/Map/cableways.bin", src.ROOT / "ios/scripts/cableway-facts.json"
VERSION = 1
KINDS = TRAM, GONDOLA, CHAIR, MIXED, FUNITEL, DRAG, GOODS = range(7)
KIND_NAMES = "tram gondola chair mixed funitel drag goods".split()
SPOTS = STATION, TUBE, LATTICE, PORTAL, ROCK, BEND = range(6)
OF_TLM = {"Luftseilbahn": TRAM, "Gondelbahn": GONDOLA, "Sesselbahn": CHAIR, "Skilift": DRAG, "Transportseil": GOODS}
# What is usual where nothing says it: metres between the directions, carrying ropes, vehicles, persons; the rope's weight for each metre over its pull (1/m: how far it hangs), and metres of the rope above the land in a station.
USUAL = {TRAM: (8.0, 1, 2, 0, 2.8e-4, 6.0), GONDOLA: (6.1, 1, 0, 8, 6.7e-4, 5.5), CHAIR: (5.6, 1, 0, 4, 6.5e-4, 4.6), MIXED: (6.1, 1, 0, 6, 6.7e-4, 5.0), FUNITEL: (9.0, 2, 0, 24, 4.0e-4, 8.0), DRAG: (2.6, 1, 0, 2, 5.0e-4, 4.4), GOODS: (0.0, 1, 1, 0, 2.5e-4, 1.5)}
# Metres between the vehicles of one direction.
APART = {GONDOLA: 90, CHAIR: 30, MIXED: 50, FUNITEL: 160, DRAG: 12}
NEAR = 30  # metres two sources may have one line apart
PULL_3S = 2.8e-4  # of a cabin's that runs on ropes of its own, as a tram's does
# Metres the rope has to be above the land for what hangs on it to pass (a person on a drag lift stands on the snow).
NEEDS = {TRAM: 8.0, GONDOLA: 5.0, CHAIR: 4.5, MIXED: 5.0, FUNITEL: 7.0, DRAG: 2.2, GOODS: 1.5}


def chain(p): return np.concatenate([[0], np.cumsum(np.hypot(*np.diff(p[:, :2], axis=0).T))])


def beside(points, line):
    """Of each point: how far from the line, and how many metres along it the nearest place is."""
    a, d, s = line[:-1, :2], np.diff(line[:, :2], axis=0), chain(line)
    v = np.asarray(points, float)[:, None, :2] - a
    t = np.clip((v * d).sum(2) / np.maximum(1e-9, (d * d).sum(1)), 0, 1)
    off = np.hypot(*np.moveaxis(v - d * t[..., None], 2, 0))
    k = off.argmin(1)
    i = np.arange(len(k))
    return off[i, k], s[k] + t[i, k] * np.diff(s)[k]


def along(line, step=40.0):
    s = chain(line)
    q = np.linspace(0, s[-1], max(2, int(s[-1] / step) + 1))
    return np.column_stack([np.interp(q, s, line[:, c]) for c in (0, 1)])


def share(one, other):
    """What part of the one line runs along the other, and how far from it in the middle."""
    off = beside(along(one), other)[0]
    return (off < NEAR).mean(), float(np.median(off))


class Index:
    """Which lines have a point near a place."""
    def __init__(self, lines):
        some = [along(l) for l in lines]
        self.tree, self.of = cKDTree(np.concatenate(some)), np.repeat(np.arange(len(some)), [len(s) for s in some])

    def near(self, line, far=NEAR + 25): return sorted({int(self.of[k]) for ks in self.tree.query_ball_point(along(line), far) for k in ks})


def match(ropes, federal, mapped):
    """Gives each rope the lines of the BAV and of OpenStreetMap that run along it; and the BAV's lines that no rope runs along."""
    at, left = Index([r["points"] for r in ropes]), []
    people = [OF_TLM[r["kind"]] <= CHAIR for r in ropes]
    for r in ropes: r["federal"], r["map"] = [], None
    for f in federal:
        found = []
        for k in at.near(f["line"]):
            if not people[k]: continue
            (one, off), (other, _) = share(f["line"], ropes[k]["points"]), share(ropes[k]["points"], f["line"])
            # (one of them may be several sections of the other)
            if max(one, other) > 0.85 and min(one, other) > 0.12: found.append((k, one, other, off))
        whole = [m for m in found if m[1] > 0.85]
        best = [min(whole, key=lambda m: m[3])] if whole else [m for m in found if m[2] > 0.85]
        # (the rope that lies nearest for each part; two side by side are two lines)
        best = [m for m in best if not any(n is not m and n[3] < m[3] and share(ropes[m[0]]["points"], ropes[n[0]]["points"])[0] > 0.7 for n in best)]
        covered = np.zeros(len(along(f["line"])), bool)
        for k, *_ in best: covered |= beside(along(f["line"]), ropes[k]["points"])[0] < NEAR
        if covered.mean() > 0.8:
            for k, *_ in best: ropes[k]["federal"].append(f)
        else: left.append(f)
    if not mapped: return left
    osm = Index([m["line"] for m in mapped])
    for r in ropes + [dict(points=f["line"], new=f) for f in left]:
        found = [(share(r["points"], mapped[k]["line"]), mapped[k]) for k in osm.near(r["points"])]
        found = [(off, m) for (part, off), m in found if part > 0.7 and m["tags"]["aerialway"] not in ("station", "zip_line", "magic_carpet")]
        r.get("new", r)["map"] = min(found, key=lambda m: m[0])[1] if found else None
    return left


def number(text):
    """The first number in a tag."""
    t = "".join(c if c.isdigit() or c == "." else " " for c in text or "").split()
    return float(t[0]) if t and t[0] != "." else 0.0


def kind_of(kind, r, facts):
    tags, on = (r["map"] or {"tags": {}})["tags"], {f["on"] for f in r.get("federal", [])}
    if "kind" in facts: return KIND_NAMES.index(facts["kind"])
    if "Sessel_Kabine" in on or tags.get("aerialway") == "mixed_lift": return MIXED
    if kind == TRAM and tags.get("aerialway") == "gondola" and number(tags.get("aerialway:capacity")) > 900: return GONDOLA
    return kind


def seconds(tags, long):
    """How long the ride takes, by OpenStreetMap (minutes, or minutes:seconds); nothing if no cableway is that fast or slow."""
    t = tags.get("aerialway:duration", "")
    try: s = 60 * sum(float(v) / 60 ** i for i, v in enumerate(t.split(":")[-2:]))
    except ValueError: return 0
    return s if s and 0.8 < long / s < 13 else 0


def vehicles(kind, long, tags, facts):
    """How many there are on the line, and for how many persons."""
    _, _, some, seats, *_ = USUAL[kind]
    seats = facts.get("seats") or int(number(tags.get("aerialway:occupancy"))) or seats
    if "cabins" in facts: return facts["cabins"], seats
    if kind in (TRAM, GOODS): return some, seats
    an_hour, ride = number(tags.get("aerialway:capacity")), seconds(tags, long)
    if an_hour and ride and seats:
        n = 2 * ride * an_hour / 3600 / seats
        if 8 < 2 * long / n < 400: return round(n), seats
    return max(2, round(2 * long / APART[kind])), seats


def spots(kind, points, supports, ends_at):
    """The spots of a rope from its surveyed points (east, north, rope, land) and the places where the others have supports: (east, north, land, rope, kind).
    A point near an end is the station's own saddle, one further out a support; one that hangs below its neighbours, where none has a support, is only a point of the rope."""
    p, s = points, chain(points)
    near = cKDTree(supports[:, :2]).query(p[:, :2])[0] if len(supports) else np.full(len(p), np.inf)
    out = []
    for i in range(len(p)):
        x, y, z, g = p[i]
        end = min(s[i], s[-1] - s[i])
        if i in (0, len(p) - 1): k = STATION
        elif any(np.hypot(*(e - (x, y))) < 25 for e in ends_at) and end > 40: k = STATION
        elif near[i] < 12: k = None
        elif end < (30 if kind in (TRAM, FUNITEL) else 14): k = BEND
        else: k = None
        if k is None:
            over = z - g
            if kind == TRAM: k = ROCK if over < 3 else LATTICE if over > 14 else TUBE
            elif kind == GOODS: k = ROCK if over < 1.5 else TUBE
            elif kind == FUNITEL: k = PORTAL
            else: k = TUBE if over > 1.8 else BEND
        out.append((x, y, g, z, k))
    # (of two stations beside each other in the middle of a line the first counts)
    return [o for i, o in enumerate(out) if not (o[4] == STATION and 0 < i < len(out) - 1 and out[i - 1][4] == STATION)]


def sags(kind, sp, pull=None):
    """How far the rope hangs through after each spot: by its weight, its pull and the span."""
    c, out = pull or USUAL[kind][4], []
    for a, b in zip(sp, sp[1:]):
        wide, high = math.hypot(b[0] - a[0], b[1] - a[1]), b[3] - a[3]
        out.append(c * wide * wide * (1 + (high / max(1, wide)) ** 2) / 8)
    return out + [0.0]


def clear(lines, step=20.0):
    """No rope hangs lower than what runs on it needs: where the usual sag would bring it down to the land, it is pulled tighter. Returns the spans where even a straight rope would touch it."""
    spans = [(l, i, a, b) for l in lines for i, (a, b) in enumerate(zip(l["spots"], l["spots"][1:]))]
    count = np.array([max(1, int(math.hypot(b[0] - a[0], b[1] - a[1]) / step)) for _, _, a, b in spans])
    of = np.repeat(np.arange(len(spans)), count)
    t = (np.arange(len(of)) - np.repeat(np.cumsum(count) - count, count) + 0.5) / count[of]
    a, b = (np.array([s[k][:4] for s in spans])[of] for k in (2, 3))
    p = a + (b - a) * t[:, None]
    f = src.FOLDER / "land-below.npz"
    if not f.exists() or not np.array_equal((kept := np.load(f))["at"], p[:, :2].round(1)):
        with ThreadPoolExecutor(4) as pool: high = np.concatenate(list(pool.map(land, [p[i:i + 1500, :2] for i in range(0, len(p), 1500)])))
        np.savez(f, at=p[:, :2].round(1), high=high)
        kept = np.load(f)
    need = np.array([NEEDS[s[0]["kind"]] for s in spans])[of]
    # (near a station or a low support what hangs there comes down to the land by itself)
    need = np.minimum(need, np.minimum(a[:, 3] - a[:, 2] + 40 * t, b[:, 3] - b[:, 2] + 40 * (1 - t)))
    room = (p[:, 3] - kept["high"] - need) / (4 * t * (1 - t))
    most, low = np.full(len(spans), np.inf), []
    np.minimum.at(most, of, room)
    for (l, i, *_), m in zip(spans, most):
        if m < l["sags"][i]: l["sags"][i] = max(0.0, float(m))
        if m < 0: low.append((l, i, float(m)))
    return low


def varints(values):
    out = bytearray()
    for v in values:
        v = int(v)
        while v > 127: out.append(v & 127 | 128); v >>= 7
        out.append(v)
    return bytes(out)


def signed(values): return varints([(int(v) << 1) ^ (int(v) >> 63) for v in values])


def write(lines):
    """Lines: how many spots, kind (+ 128: measured), id, lower and upper stop, gauge (cm), ropes, vehicles, persons, names (a line each). Spots: kind; longitude, latitude (half a millionth of a degree · 4) and land (dm), each as the step
    from the one before; the rope over the land and its sag (dm)."""
    n, sp = lines, [s for l in lines for s in l["spots"]]
    lon, lat = degrees([s[0] for s in sp], [s[1] for s in sp])
    steps = lambda v: signed(np.diff(np.concatenate([[0], np.rint(v).astype(np.int64)])))
    cols = [varints(len(l["spots"]) for l in n), bytes(l["kind"] | l["measured"] << 7 for l in n), b"".join(struct.pack("<I", l["id"]) for l in n), varints(l["stops"][0] for l in n), varints(l["stops"][1] for l in n),
            varints(round(l["gauge"] * 100) for l in n), bytes(l["ropes"] for l in n), varints(l["cabins"] for l in n), varints(l["seats"] for l in n), "\n".join(l["name"].replace("\n", " ") for l in n).encode(),
            bytes(s[4] for s in sp), steps(lon * 5e5), steps(lat * 5e5), steps(np.array([s[2] for s in sp]) * 10)]
    cols += [signed(round(s[3] * 10) - round(s[2] * 10) for s in sp), varints(round(v * 10) for l in n for v in l["sags"])]
    raw = struct.pack("<II", len(n), len(sp)) + b"".join(struct.pack("<I", len(c)) + c for c in cols)
    c = zlib.compressobj(9, zlib.DEFLATED, -15)
    return b"SNCW" + struct.pack("<II", VERSION, len(raw)) + c.compress(raw) + c.flush()


def build():
    facts = json.loads(FACTS.read_text())
    ropes = [r for r in src.surveyed() if r["kind"] in OF_TLM and not r["closed"] and len(r["points"]) > 1]
    federal, (mapped, pylons), stops = src.federal(), src.mapped(), src.stops()
    left = match(ropes, federal, mapped)
    # what the survey does not have yet: the BAV's own line, its supports at a usual height
    for f in left:
        p = f["line"]
        if len(f["supports"]):
            _, s = beside(f["supports"], p)
            p = np.concatenate([p[:1], f["supports"][np.argsort(s)], p[-1:]])
        kind = {"Sessel": "Sesselbahn", "Kabine": "Gondelbahn" if f["nr"].startswith("72") else "Luftseilbahn"}.get(f["on"], "Gondelbahn")
        g = land(p)
        up = {"Sesselbahn": 11.5, "Gondelbahn": 14.0, "Luftseilbahn": 25.0}[kind]
        z = g + np.where(np.isin(np.arange(len(p)), (0, len(p) - 1)), 5.5, up)
        ropes.append(dict(id=f["nr"], kind=kind, name=f["name"], year=f["since"], points=np.column_stack([p, z, g]), federal=[f], map=f["map"], usual=True))
    at, out = cKDTree([s[2] for s in stops]), []
    for r in ropes:
        nrs = [f["nr"] for f in r["federal"]]
        fact = next((facts[k] for k in (*nrs, r["id"][:8]) if k in facts), {})
        kind, p = kind_of(OF_TLM[r["kind"]], r, fact), r["points"]
        if p[0, 2] > p[-1, 2]: p = p[::-1]
        long = chain(p)[-1]
        known = [st for f in r["federal"] for st in f["stations"]]
        supports = np.concatenate([f["supports"] for f in r["federal"]] + [pylons[beside(pylons, p)[0] < 12] if kind < DRAG else np.zeros((0, 2))]) if kind < DRAG else np.zeros((0, 2))
        middle = [st[3] for st in known if min(np.hypot(*(st[3] - e[:2])) for e in (p[0], p[-1])) > 60]
        sp = spots(kind, p, supports, middle)

        def stop(e):
            """The timetable's number of a station: the BAV's, or the nearest stop of a cableway."""
            for n, _, _, q in known:
                if n and np.hypot(*(q - e[:2])) < 90: return n
            if kind >= DRAG: return 0
            d, k = at.query(e[:2])
            return stops[k][0] if d < 120 else 0
        gauge, carry, *_ = USUAL[kind]
        if kind == GONDOLA and "3S" in r["name"]: gauge, carry = 12.0, 2
        gauge, carry = fact.get("gauge", gauge), fact.get("ropes", carry)
        cabins, seats = vehicles(kind, long, (r["map"] or {"tags": {}})["tags"], fact)
        name = fact.get("name") or r["name"] or (nrs and r["federal"][0]["name"]) or (r["map"] or {"tags": {}})["tags"].get("name", "")
        out.append(dict(kind=kind, id=zlib.crc32(r["id"].encode()), name=name if kind != GOODS else "", stops=(stop(p[0]), stop(p[-1])), gauge=gauge, ropes=carry, cabins=min(2000, cabins), seats=seats,
                        spots=sp, sags=sags(kind, sp, PULL_3S if kind == GONDOLA and carry > 1 else None), measured=not r.get("usual"), year=r["year"], nrs=nrs, federal=r["federal"]))
    low = clear(out)
    print(f"{len(low)} spans go through the land: " + ", ".join(f"{l['name'] or KIND_NAMES[l['kind']]} {m:.0f} m" for l, _, m in sorted(low, key=lambda v: v[2])[:12]))
    return sorted(out, key=lambda l: (round(l["spots"][0][0] / 5000), l["spots"][0][1]))


def main():
    a = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    a.add_argument("--only", help="lines whose names have one of these words in them")
    a = a.parse_args()
    lines = build()
    if a.only: lines = [l for l in lines if any(w.strip().lower() in l["name"].lower() for w in a.only.split(","))]
    OUT.write_bytes(write(lines))
    n = collections.Counter(l["kind"] for l in lines)
    print(f"{OUT.name}: {len(lines)} lines ({', '.join(f'{n[k]} {w}' for k, w in enumerate(KIND_NAMES))}), {sum(len(l['spots']) for l in lines)} spots, {OUT.stat().st_size / 1000:.0f} KB")


if __name__ == "__main__": main()
