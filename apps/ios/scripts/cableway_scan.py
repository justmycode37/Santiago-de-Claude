#!/usr/bin/env python3
"""The laser scan (swissSURFACE3D) round the cableways: what is above the land on and beside every rope of cable cars, gondolas and chairlifts, for `make-cableways.py`.

  cableway_scan.py [--part 3/8]      one npz for each square kilometre, in ~/Library/Caches/santiago-cableways/scan: x, y, z (LV95, centimetres), cls, year
  cableway_scan.py --drags           the same in …/scan-drags, round the few drag lifts that OpenStreetMap does not have (13 squares): whether they still stand

A square is 120 to 400 MB, all of them some 270 GB, which nothing keeps: each is read as it comes and only the ropes' surroundings stay (some 100 MB).
It takes a few minutes in eight parts on machines with a good line and hours on one without; what is in the folder already is not read again."""

import argparse, importlib.util, json, os, pathlib, re, sys, tempfile, time, urllib.request
from concurrent.futures import ProcessPoolExecutor
import numpy as np

HERE = pathlib.Path(__file__).resolve().parent
sys.path[:0] = [str(HERE), str(HERE / "landmarks")]
import cableway_sources as src
from swiss_land import degrees, land

CELL, WIDE, ROUND = 2.0, 13.0, 9.0  # metres of a cell of the mask, on either side of the axis and round a support
FOLDER, DRAGS = src.FOLDER / "scan", src.FOLDER / "scan-drags"


def maker():
    s = importlib.util.spec_from_file_location("make_cableways", HERE / "make-cableways.py")
    m = importlib.util.module_from_spec(s)
    s.loader.exec_module(m)
    return m


def lowest(points, usual):
    """Places round a rope, and how high above the sea what may be part of it begins there. A rope hangs no lower than one and a half times what is usual, a support begins on the land."""
    p, s = points, np.concatenate([[0], np.cumsum(np.hypot(*np.diff(points[:, :2], axis=0).T))])
    side = np.arange(-WIDE, WIDE + 0.1, CELL / 2)
    out = []
    for i in range(len(p) - 1):
        long = s[i + 1] - s[i]
        if long < 0.1:
            continue
        d = (p[i + 1] - p[i]) / long
        q = np.arange(0, long, CELL / 2)
        t = q / long
        z = p[i, 2] + d[2] * q - 1.5 * usual * 4 * t * (1 - t) * long**2 / 8 - 6
        x, y = p[i, 0] + d[0] * q, p[i, 1] + d[1] * q
        out.append(
            np.column_stack(
                [(x[:, None] - d[1] * side).ravel(), (y[:, None] + d[0] * side).ravel(), np.repeat(z, len(side))]
            )
        )
    g = np.arange(-ROUND, ROUND + 0.1, CELL / 2)
    gx, gy = (v[np.hypot(*np.meshgrid(g, g)) <= ROUND] for v in np.meshgrid(g, g))
    for x, y, _, land in p:
        out.append(np.column_stack([x + gx, y + gy, np.full(len(gx), land + 1.5)]))
    return np.concatenate(out)


def masks(drags):
    """Of each square kilometre with ropes in it that carry people, or with drag lifts OpenStreetMap does not have: the height from which on a point is kept, for each cell."""
    mk = maker()
    ropes = (
        mk.doubtful(src.surveyed(), src.mapped()[0])
        if drags
        else [
            r
            for r in src.surveyed()
            if mk.OF_TLM.get(r["kind"], 9) <= mk.CHAIR and not r["closed"] and len(r["points"]) > 1
        ]
    )
    lines = [(r["points"], mk.USUAL[mk.OF_TLM[r["kind"]]][4]) for r in ropes]
    # (what the survey does not have: all that is higher than a chair over the land)
    for f in mk.match(ropes, src.federal(), []) if not drags else ():
        p = mk.along(f["line"], 60)
        low = land(p)
        lines.append((np.column_stack([p, low + 11, low]), 2e-3))
    out, n = {}, int(1000 / CELL)
    for at in (lowest(*l) for l in lines):
        cell = np.floor(at[:, :2] / CELL).astype(np.int64)
        tile = cell // n
        for t in np.unique(tile, axis=0):
            k = (tile == t).all(1)
            m = out.setdefault(tuple(t.tolist()), np.full(n * n, np.inf, np.float32))
            np.minimum.at(m, (cell[k, 1] - t[1] * n) * n + cell[k, 0] - t[0] * n, at[k, 2])
    return out


def newest(tile):
    """The newest scan of a square: its year and its address."""
    e, n = tile
    lon, lat = degrees([e * 1000 + 400, e * 1000 + 600], [n * 1000 + 400, n * 1000 + 600])
    d = json.loads(
        src._get(
            f"https://data.geo.admin.ch/api/stac/v0.9/collections/ch.swisstopo.swisssurface3d/items?bbox={lon[0]:.6f},{lat[0]:.6f},{lon[1]:.6f},{lat[1]:.6f}&limit=100",
            timeout=60,
        )
    )
    found = [
        (int(m[1]), a["href"])
        for i in d["features"]
        if (m := re.search(rf"_(\d{{4}})_{e}-{n}$", i["id"]))
        for a in i["assets"].values()
        if re.search(r"\.(las\.zip|laz)$", a["href"])
    ]
    return max(found, default=None)


def chunks(url):
    if url.endswith(".zip"):
        import fetch

        yield from fetch.las_stream(url)
        return
    import laspy

    with tempfile.NamedTemporaryFile(suffix=".laz") as f:
        with urllib.request.urlopen(urllib.request.Request(url, headers=src.AGENT), timeout=120) as r:
            while d := r.read(1 << 22):
                f.write(d)
        f.flush()
        with laspy.open(f.name) as r:
            for p in r.chunk_iterator(2_000_000):
                yield np.asarray(p.x), np.asarray(p.y), np.asarray(p.z), np.asarray(p.classification)


def crop(job):
    tile, mask, out = job
    f = out / f"{tile[0]}-{tile[1]}.npz"
    if f.exists():
        return f"{f.stem}: there"
    began, n = time.time(), int(1000 / CELL)
    for again in (3, 2, 1, 0):
        try:
            found, kept, all_ = newest(tile), [], 0
            # (nothing is kept of a square without a scan: it may only not have been told of this time)
            if not found:
                return f"{f.stem}: no scan"
            for x, y, z, c in chunks(found[1]):
                all_ += len(x)
                i, j = ((v / CELL).astype(np.int64) - k * n for v, k in ((x, tile[0]), (y, tile[1])))
                ok = np.flatnonzero((i >= 0) & (i < n) & (j >= 0) & (j < n))
                ok = ok[z[ok] > mask[j[ok] * n + i[ok]]]
                ok = ok[~np.isin(c[ok], (2, 3, 9))]  # (land, plants, water)
                if len(ok):
                    kept.append(
                        np.column_stack(
                            [
                                np.rint(np.column_stack([x[ok], y[ok], z[ok]]) * 100).astype(np.int32),
                                c[ok].astype(np.int32),
                            ]
                        )
                    )
            if not all_:
                raise OSError("a scan without a point")
            break
        except Exception as e:
            if not again:
                return f"{f.stem}: FAILED {e!r}"
            time.sleep(5)
    a = np.concatenate(kept) if kept else np.zeros((0, 4), np.int32)
    half = f.with_suffix(f".{os.getpid()}.npz")
    np.savez_compressed(half, p=a[:, :3], cls=a[:, 3].astype(np.uint8), year=found[0])
    half.replace(f)
    return f"{f.stem}: {len(a)} points of {found[0]}, {time.time() - began:.0f} s"


def main():
    a = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    a.add_argument("--part", default="1/1")
    a.add_argument("--out", type=pathlib.Path, help="another folder")
    a.add_argument("--only", help="squares, as 2743-1235,2744-1235")
    a.add_argument("--drags", action="store_true", help="round the drag lifts that OpenStreetMap does not have")
    a = a.parse_args()
    k, of = map(int, a.part.split("/"))
    a.out = a.out or (DRAGS if a.drags else FOLDER)
    a.out.mkdir(parents=True, exist_ok=True)
    all_ = masks(a.drags)
    mine = (
        [t for t in sorted(all_)][k - 1 :: of]
        if not a.only
        else [t for t in all_ if f"{t[0]}-{t[1]}" in a.only.split(",")]
    )
    print(f"{len(mine)} of {len(all_)} squares", flush=True)
    failed = 0
    with ProcessPoolExecutor(os.cpu_count() if of > 1 else 2) as pool:
        for line in pool.map(crop, [(t, all_[t], a.out) for t in mine]):
            print(line, flush=True)
            failed += "FAILED" in line
    sys.exit(failed > 0)


if __name__ == "__main__":
    main()
