#!/usr/bin/env python3
"""Makes `Resources/Data/Map/cableway-feet.txt`: how high the land is under each of the four legs of a cableway's tower (docs/cableways.md, "Legs on steep land"). `CablewayFeet` in the app reads it.

`cableways.bin` has the land in the middle of a mast's foot. A tower's legs stand up to 14 m apart, on steep land one of them many metres lower than another. A leg is a straight line down from the tower's head, as `CablewayMesh.lattice` has it
(`legs` here says the same); where it meets swisstopo's land first, that is its foot. Run it after `make-cableways.py`; `prove-cableways.py` looks at each leg again.

Usage: apps/ios/scripts/make-cableway-feet.py      (numpy)"""

import math, sys
from concurrent.futures import ThreadPoolExecutor
import numpy as np
import cableway_file, cableway_sources as src
from swiss_land import degrees

FILE = src.ROOT / "apps/ios/Santiago/Resources/Data/Map/cableway-feet.txt"
CORNERS = [(-1, -1), (1, -1), (1, 1), (-1, 1)]
UP, DOWN, STEP = 24, 48, 4  # metres from the land in the middle in which a leg's foot is looked for
MOST = 22  # metres two legs of one tower end apart at most (Gant - Hohtälli: 21.5): more is a tower over the edge of a cliff, whose foot is in the wrong place


def towers(lines):
    """Of each support on four legs: its place in the file (2 millionths of a degree), the land in its middle, and for each leg a place and what it moves by for each metre further down, in LV95."""
    out = []
    for l in lines:
        spots = l["spots"]
        keep = [0] + [i for i in range(1, len(spots)) if math.dist(spots[i, :2], spots[i - 1, :2]) > 0.5]
        for n, i in enumerate(keep):
            s = spots[i]
            over = max(1.0, s[3] - s[7])
            high, half = math.hypot(over, s[6]), max(l["gauge"] / 2, 0.3)
            if not (
                s[4] == cableway_file.LATTICE
                or s[4] == cableway_file.TUBE
                and l["kind"] == 1
                and l["ropes"] > 1
                and high > 14
            ):
                continue
            came, goes = [
                (b - a) / math.hypot(*(b - a))
                for a, b in (
                    (spots[keep[k - 1], :2], spots[keep[k], :2]) for k in (max(1, n), min(len(keep) - 1, n + 1))
                )
            ]
            ahead = came + goes if math.hypot(*(came + goes)) > 0.2 else goes
            ahead = ahead / math.hypot(*ahead)
            right = np.array([ahead[1], -ahead[0]])
            top, tall = min(1.5, 0.8 + 0.008 * high), max(1.0, s[3] - 0.6 - s[7])
            legs = [
                (
                    s[:2] + right * x * (top + 0.062 * tall) + ahead * (y * (top + 0.062 * tall) + s[6]),
                    right * x * 0.062 + ahead * (y * 0.062 + s[6] / over),
                )
                for x, y in CORNERS
            ]
            e, b = degrees(*s[:2])
            out.append(((round(float(e) * 5e5), round(float(b) * 5e5)), s[7], legs, l["name"] or str(l["id"])))
    return out


def lands(places):
    with ThreadPoolExecutor(4) as pool:
        return np.concatenate(list(pool.map(src.land, [places[i : i + 1900] for i in range(0, len(places), 1900)])))


def meet(all_):
    """Metres above the land in the middle at which each leg meets the land first, coming from above."""
    legs = [(p, move, t[1]) for t in all_ for p, move in t[2]]

    def over(deep):  # how far the land is above each leg so many metres down
        places = np.array([p + move * d for (p, move, _), ds in zip(legs, deep) for d in ds])
        return lands(places).reshape(deep.shape) - np.array([l[2] for l in legs])[:, None] + deep

    def first(deep):
        under = over(deep)
        i, row = np.argmax(under >= 0, 1), np.arange(len(legs))
        if not (np.isfinite(under).all() and (under[row, i] >= 0).all() and (i > 0).all()):
            raise SystemExit("A leg does not meet the land")
        return deep[row, i - 1], under[row, i - 1], under[row, i]

    high, *_ = first(np.tile(np.arange(-UP, DOWN + 1.0, STEP), (len(legs), 1)))
    high, a, b = first(high[:, None] + np.arange(0, STEP + 1.0))
    feet = -(high + a / (a - b)).reshape(-1, 4)
    if over_ := [t[3] for t, f in zip(all_, feet) if np.ptp(f) > MOST]:
        raise SystemExit(f"A leg is over the edge of a cliff: {over_}")
    return feet


def read():
    out = {}
    for t in FILE.read_text().splitlines():
        if not t.startswith("#"):
            v = t.split()
            out[tuple(round(float(x) * 5e5) for x in v[:2])] = np.array(v[2:], float) / 10
    return out


def problems(lines):
    """What is wrong with the file: a tower it does not have, or a leg whose land is elsewhere."""
    all_, known = towers(lines), read()
    lost = [t[3] for t in all_ if t[0] not in known]
    if lost or len(known) != len({t[0] for t in all_}):
        return len(all_), [f"{len(lost)} towers are not in it, and it has {len(known)} for {len(all_)}: {lost[:5]}"]
    off = meet(all_) - np.array([known[t[0]] for t in all_])
    return len(all_), [
        f"{t[3]}: a leg meets the land {o[abs(o).argmax()]:.1f} m from where the file has its foot"
        for t, o in zip(all_, off)
        if abs(o).max() > 1
    ]


def main():
    all_ = towers(cableway_file.read((FILE.parent / "cableways.bin").read_bytes()))
    feet = meet(all_)
    rows = {
        t[0]: f"{t[0][0] / 5e5:.6f} {t[0][1] / 5e5:.6f} " + " ".join(str(round(z * 10)) for z in f)
        for t, f in zip(all_, feet)
    }
    FILE.write_text(
        "# How high the land is under each leg of a tower, made by scripts/make-cableway-feet.py (docs/cableways.md). Land: © swisstopo.\n"
        "# longitude and latitude as in cableways.bin, then for each leg decimetres above the land in the tower's middle: back left, back right, front right, front left, looking up the line.\n"
        + "\n".join(rows[k] for k in sorted(rows))
        + "\n"
    )
    low = -feet.min(1)
    print(
        f"{len(all_)} towers, {FILE.stat().st_size} bytes; the lowest leg is {np.median(low):.1f} m below the middle at half of them, more than 4 m at {(low > 4).sum()}, more than 8 at {(low > 8).sum()}, {low.max():.1f} at most ({all_[low.argmax()][3]}); two legs differ by more than 2 m at {(np.ptp(feet, 1) > 2).sum()}"
    )


if __name__ == "__main__":
    main()
