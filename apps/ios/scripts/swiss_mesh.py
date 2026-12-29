"""The land as the app draws it: swisstopo's terrain tiles (quantized mesh), asked for heights at many places at once. For the scripts that fit something of ours into that land; `swiss_land.py` asks
the height service, whose grid of 2 m knows no edge, while the tiles have the step at a tunnel's mouth within a metre."""

import gzip, hashlib, json, math, pathlib, struct, time, urllib.error, urllib.request
from concurrent.futures import ThreadPoolExecutor
import numpy as np
from swiss_land import degrees

HOME = "https://3d.geo.admin.ch/ch.swisstopo.terrain.3d/v1"
AGENT = {"User-Agent": "MapClient/1.0"}
# The day and the version the app begins with (`DatedSet.land`).
DAY, VERSION = 20250101, "1.43646.0"


def fetch(z, x, y):
    """A tile's bytes; empty where there is none."""
    for again in (2, 1, 0):
        try:
            with urllib.request.urlopen(
                urllib.request.Request(f"{HOME}/{DAY}/{z}/{x}/{y}.terrain?v={VERSION}", headers=AGENT), timeout=30
            ) as r:
                d = r.read()
            # (with the third byte, which is the same in all of them: a plain tile begins with a number that may look like the first two)
            return gzip.decompress(d) if d[:3] == b"\x1f\x8b\x08" else d
        except urllib.error.HTTPError as e:
            if e.code in (403, 404):
                return b""
            if not again:
                raise
        except OSError:
            if not again:
                raise
        time.sleep(1.5)


def decode(d, z, x, y):
    """Longitudes, latitudes, heights of a tile's points, and its triangles."""
    low, high = struct.unpack_from("<ff", d, 24)
    (n,) = struct.unpack_from("<I", d, 88)
    a = np.frombuffer(d, "<u2", 3 * n, 92).astype(np.int64).reshape(3, n)
    q, at = np.cumsum((a >> 1) ^ -(a & 1), axis=1), 92 + 6 * n
    wide = 4 if n > 65536 else 2
    at += -at % wide
    (t,) = struct.unpack_from("<I", d, at)
    c = np.frombuffer(d, f"<u{wide}", 3 * t, at + 4).astype(np.int64)
    turn = np.cumsum(c == 0)
    side = 180 / 2**z
    return (
        x * side - 180 + q[0] / 32767 * side,
        y * side - 90 + q[1] / 32767 * side,
        low + q[2] / 32767 * (high - low),
        (np.concatenate([[0], turn[:-1]]) - c).reshape(-1, 3),
    )


def heights(places, z=17, workers=8):
    """Metres above the sea at places in LV95 on the tiles of a level; nan where there are none. What is asked for lies in patches: a tile is loaded once for all of them."""
    lon, lat = degrees(places[:, 0], places[:, 1])
    column, row = (
        np.floor((lon + 180) / 180 * 2**z).astype(np.int64),
        np.floor((lat + 90) / 180 * 2**z).astype(np.int64),
    )
    out, order = np.full(len(places), np.nan), np.lexsort((row, column))
    ends = np.flatnonzero(np.diff(column[order]) | np.diff(row[order])) + 1
    some = np.split(order, ends)

    def one(i):
        x, y = int(column[i[0]]), int(row[i[0]])
        d = fetch(z, x, y)
        if not d:
            return
        X, Y, H, T = decode(d, z, x, y)
        k = math.cos(math.radians(lat[i[0]]))
        px, py = (lon[i] - X[0]) * k, lat[i] - Y[0]
        X, Y = (X - X[0]) * k, Y - Y[0]
        A, B, C = T.T
        low, high = np.minimum(np.minimum(X[A], X[B]), X[C]), np.maximum(np.maximum(X[A], X[B]), X[C])
        south, north = np.minimum(np.minimum(Y[A], Y[B]), Y[C]), np.maximum(np.maximum(Y[A], Y[B]), Y[C])
        # (in little heaps of places, each with the triangles near it)
        size = 9e-5
        heap = np.floor(px / size).astype(np.int64) << 32 | np.floor(py / size).astype(np.int64) & 0xFFFFFFFF
        o = np.argsort(heap, kind="stable")
        for j in np.split(o, np.flatnonzero(np.diff(heap[o])) + 1):
            u, v, e = px[j], py[j], 1e-8
            n = np.flatnonzero(
                (high >= u.min() - e) & (low <= u.max() + e) & (north >= v.min() - e) & (south <= v.max() + e)
            )
            if not len(n):
                continue
            a, b, c = A[n], B[n], C[n]
            bx, by, cx, cy = X[b] - X[a], Y[b] - Y[a], X[c] - X[a], Y[c] - Y[a]
            area = bx * cy - cx * by
            dx, dy = u[:, None] - X[a], v[:, None] - Y[a]
            with np.errstate(divide="ignore", invalid="ignore"):
                f, g = (dx * cy - cx * dy) / area, (bx * dy - dx * by) / area
            inside = np.minimum(np.minimum(f, g), 1 - f - g)
            inside[~np.isfinite(inside)] = -9
            k = inside.argmax(1)
            r = np.arange(len(j))
            f, g = f[r, k], g[r, k]
            h = H[a[k]] * (1 - f - g) + H[b[k]] * f + H[c[k]] * g
            out[i[j]] = np.where(inside[r, k] > -0.05, h, np.nan)

    with ThreadPoolExecutor(workers) as pool:
        list(pool.map(one, some))
    return out


def kept(cache, name, places, z=17):
    """The same, from the cache folder when just these were asked for before."""
    sign = hashlib.sha1(np.round(places, 2).tobytes() + f"{DAY}{VERSION}{z}".encode()).hexdigest()[:16]
    file = pathlib.Path(cache) / f"land-{name}-{sign}.npy"
    if file.exists():
        return np.load(file) / 100.0
    h = heights(places, z)
    np.save(file, np.where(np.isnan(h), -9999900, np.round(np.nan_to_num(h) * 100)).astype(np.int32))
    return np.load(file) / 100.0
