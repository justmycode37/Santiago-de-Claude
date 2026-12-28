"""Heights round a station: swissALTI3D (bare ground, 0.5 m) and swissSURFACE3D Raster (what the laser saw first, 0.5 m), as windows
of the federal files read by range requests. Only the crop round the station is kept."""

import json, re, struct, threading, time, urllib.error, urllib.request
import numpy as np, imagecodecs, shapely
from sources import AGENT, CACHE, SRC, get

KINDS = {'ground': 'ch.swisstopo.swissalti3d', 'surface': 'ch.swisstopo.swisssurface3d-raster'}
LIST = 'https://ogd.swisstopo.admin.ch/services/swiseld/services/assets/{}/search?format=image%2Ftiff%3B%20application%3Dgeotiff%3B%20profile%3Dcloud-optimized&resolution=0.5&srid=2056&state=current&csv=true'
CROPS = CACHE / 'crops'
_tables, _heads, _lock = {}, {}, threading.Lock()


def table(kind):
    """{(east km, north km): address} of all files of the country."""
    with _lock:
        if kind not in _tables:
            f = SRC / f'{kind}.csv'
            if not f.exists():
                SRC.mkdir(parents=True, exist_ok=True)
                f.write_bytes(get(json.loads(get(LIST.format(KINDS[kind])))['href']))
            best = {}
            for url in f.read_text().split():
                m = re.search(r'_(\d{4})_(\d{4})-(\d{4})', url)
                if m and int(m[1]) >= best.get((int(m[2]), int(m[3])), (0,))[0]:
                    best[int(m[2]), int(m[3])] = (int(m[1]), url)
            _tables[kind] = best
        return _tables[kind]


def fetch(url, a, b, tries=5):
    for i in range(tries):
        try:
            return get(url, a, b)
        except urllib.error.HTTPError as e:
            if e.code in (403, 404) or i == tries - 1:
                raise
        except OSError:
            if i == tries - 1:
                raise
        time.sleep(1.5 * 2**i)


class Head:
    """What the first kilobytes of a cloud-optimised GeoTIFF say of its finest picture."""

    def __init__(self, url):
        raw = fetch(url, 0, (1 << 16) - 1)
        o = '<' if raw[:2] == b'II' else '>'
        assert struct.unpack(o + 'H', raw[2:4])[0] == 42
        at = struct.unpack(o + 'I', raw[4:8])[0]
        n = struct.unpack(o + 'H', raw[at : at + 2])[0]
        tags = {}
        size = {1: 1, 2: 1, 3: 2, 4: 4, 5: 8, 12: 8, 11: 4}
        code = {1: 'B', 3: 'H', 4: 'I', 12: 'd', 11: 'f'}
        for i in range(n):
            tag, kind, count, _ = struct.unpack(o + 'HHI4s', raw[at + 2 + i * 12 : at + 14 + i * 12])
            p = at + 10 + i * 12
            if kind not in code:
                continue
            if size[kind] * count > 4:
                p = struct.unpack(o + 'I', raw[p : p + 4])[0]
            blob = (
                raw[p : p + size[kind] * count]
                if p + size[kind] * count <= len(raw)
                else fetch(url, p, p + size[kind] * count - 1)
            )
            tags[tag] = struct.unpack(o + code[kind] * count, blob)
        self.width, self.height, self.tw, self.tl = tags[256][0], tags[257][0], tags[322][0], tags[323][0]
        self.offsets, self.counts = tags[324], tags[325]
        self.packing, self.predictor = tags[259][0], tags.get(317, (1,))[0]
        self.step, self.e, self.n = tags[33550][0], tags[33922][3], tags[33922][4]
        self.order = o


def _tile(h, raw):
    if h.packing == 5:
        d = imagecodecs.lzw_decode(raw)
    elif h.packing in (8, 32946):
        d = imagecodecs.zlib_decode(raw)
    elif h.packing == 50000:
        d = imagecodecs.zstd_decode(raw)
    elif h.packing == 1:
        d = raw
    else:
        raise ValueError(f'packing {h.packing}')
    a = np.frombuffer(d, np.uint8)[: h.tw * h.tl * 4]
    if h.predictor == 3:
        return imagecodecs.floatpred_decode(a.reshape(h.tl, h.tw * 4).view(h.order + 'f4').copy()).astype(np.float32)
    a = a.view(h.order + 'f4').reshape(h.tl, h.tw)
    if h.predictor == 2:
        a = np.cumsum(a.view(h.order + 'i4'), 1, dtype=np.int32).view(np.float32)
    return a.astype(np.float32)


def window(kind, e0, n0, e1, n1, area=None):
    """Heights on a grid of 0.5 m whose first pixel's middle is (e0 + .25, n0 + .25), rows to the north; NaN where there is none. Borders are multiples of 0.5 m.
    Blocks of the file that do not touch `area` are not asked for."""
    w, l = int(round((e1 - e0) * 2)), int(round((n1 - n0) * 2))
    out = np.full((l, w), np.nan, np.float32)
    for ek in range(int(e0 // 1000), int((e1 - 0.01) // 1000) + 1):
        for nk in range(int(n0 // 1000), int((n1 - 0.01) // 1000) + 1):
            hit = table(kind).get((ek, nk))
            if not hit:
                continue
            url = hit[1]
            h = _heads.get(url) or Head(url)
            _heads[url] = h
            c0, c1 = max(0, int(round((e0 - h.e) / h.step))), min(h.width, int(round((e1 - h.e) / h.step)))
            r0, r1 = max(0, int(round((h.n - n1) / h.step))), min(h.height, int(round((h.n - n0) / h.step)))
            across = (h.width + h.tw - 1) // h.tw
            for tr in range(r0 // h.tl, (r1 - 1) // h.tl + 1):
                want = [
                    tc
                    for tc in range(c0 // h.tw, (c1 - 1) // h.tw + 1)
                    if h.counts[tr * across + tc]
                    and (
                        area is None
                        or area.intersects(
                            shapely.box(
                                h.e + tc * h.tw * h.step,
                                h.n - (tr + 1) * h.tl * h.step,
                                h.e + (tc + 1) * h.tw * h.step,
                                h.n - tr * h.tl * h.step,
                            )
                        )
                    )
                ]
                while want:  # (tiles that lie beside each other in the file come in one request)
                    run = [want.pop(0)]
                    while (
                        want
                        and want[0] == run[-1] + 1
                        and h.offsets[tr * across + want[0]]
                        - h.offsets[tr * across + run[-1]]
                        - h.counts[tr * across + run[-1]]
                        in range(0, 64)
                    ):
                        run.append(want.pop(0))
                    a = h.offsets[tr * across + run[0]]
                    b = h.offsets[tr * across + run[-1]] + h.counts[tr * across + run[-1]]
                    blob = fetch(url, a, b - 1)
                    for tc in run:
                        k = tr * across + tc
                        d = _tile(h, blob[h.offsets[k] - a : h.offsets[k] - a + h.counts[k]])
                        a0, a1, b0, b1 = (
                            max(r0, tr * h.tl),
                            min(r1, (tr + 1) * h.tl),
                            max(c0, tc * h.tw),
                            min(c1, (tc + 1) * h.tw),
                        )
                        piece = d[a0 - tr * h.tl : a1 - tr * h.tl, b0 - tc * h.tw : b1 - tc * h.tw]
                        x = int(round((h.e + b0 * h.step - e0) * 2))
                        y = int(round((h.n - a1 * h.step - n0) * 2))
                        out[y : y + a1 - a0, x : x + b1 - b0] = np.where(piece[::-1] < -100, np.nan, piece[::-1])
    return out


def crop(key, area):
    """Both rasters in `area` round a station, kept as centimetres: {'e0', 'n0', 'ground', 'surface'}; NaN outside. Kept as long as the area stays the same."""
    b = area.bounds
    e0, n0, e1, n1 = np.floor(b[0]), np.floor(b[1]), np.ceil(b[2]), np.ceil(b[3])
    f = CROPS / f'{key}.npz'
    if f.exists():
        z = np.load(f)
        if tuple(z['box']) == (e0, n0, e1, n1):
            return unpack(z)
    CROPS.mkdir(parents=True, exist_ok=True)
    kept = {'box': np.array([e0, n0, e1, n1])}
    shapely.prepare(area)
    x, y = np.meshgrid(np.arange(e0 + 0.25, e1, 0.5), np.arange(n0 + 0.25, n1, 0.5))
    inside = shapely.contains_xy(area, x, y)
    for kind in KINDS:
        w = window(kind, e0, n0, e1, n1, area)
        w[~inside] = np.nan
        low = np.floor(np.nanmin(w)) if np.isfinite(w).any() else 0
        kept[kind] = np.where(np.isfinite(w), np.clip(np.round((w - low) * 100), 0, 65534), 65535).astype(np.uint16)
        kept[kind + '_low'] = low
        kept[kind] = np.diff(kept[kind], axis=1, prepend=np.uint16(0))  # (packs far better)
    t = f.with_suffix('.tmp.npz')
    np.savez_compressed(t, **kept)
    t.rename(f)
    return unpack(np.load(f))


def area(s):
    """Where a station's heights are needed: round its platforms and stops, and along its tracks 100 m on."""
    from catalogue import rails, rail_tree

    core = shapely.union_all([p for p, _ in s['platforms']] + [shapely.Point(x, y) for x, y, *_ in s['places']][:200])
    reach = shapely.simplify(core.buffer(130, 6), 2)
    lines = [
        shapely.intersection(rails()['line'][k], reach)
        for k in rail_tree().query(core, predicate='dwithin', distance=30)
    ]
    return shapely.simplify(shapely.union_all([core.buffer(35, 6), shapely.union_all(lines).buffer(9, 4)]), 0.5)


def unpack(z):
    out = {'e0': float(z['box'][0]), 'n0': float(z['box'][1])}
    for kind in KINDS:
        v = np.cumsum(z[kind], axis=1, dtype=np.uint16)
        out[kind] = np.where(v == 65535, np.nan, v / 100.0 + float(z[kind + '_low'])).astype(np.float32)
    return out


def sample(c, kind, x, y):
    """Heights at places (LV95), between the four pixels round each."""
    a = c[kind]
    u, v = (np.asarray(x) - c['e0']) * 2 - 0.5, (np.asarray(y) - c['n0']) * 2 - 0.5
    i, j = np.clip(np.floor(u).astype(int), 0, a.shape[1] - 2), np.clip(np.floor(v).astype(int), 0, a.shape[0] - 2)
    fu, fv = np.clip(u - i, 0, 1), np.clip(v - j, 0, 1)
    return (a[j, i] * (1 - fu) + a[j, i + 1] * fu) * (1 - fv) + (a[j + 1, i] * (1 - fu) + a[j + 1, i + 1] * fu) * fv


if __name__ == '__main__':
    # All stations, a few at a time; what is there already stays.
    import sys
    from concurrent.futures import ThreadPoolExecutor
    from catalogue import stations

    every = [s for s in stations() if len(sys.argv) < 2 or s['name'] in sys.argv[1:] or s['key'] in sys.argv[1:]]
    done = [0, 0]
    began = time.time()

    def one(s):
        try:
            crop(s['key'], area(s))
        except Exception as e:
            done[1] += 1
            print(s['key'], s['name'], repr(e)[:200], flush=True)
        done[0] += 1
        [_heads.pop(k, None) for k in list(_heads)[:-600]]
        if done[0] % 50 == 0:
            print(done, len(every), round(time.time() - began), 's', flush=True)

    with ThreadPoolExecutor(5) as pool:
        list(pool.map(one, every))
    print('done', done, round(time.time() - began), 's')
    if done[1]:
        sys.exit(f'{done[1]} stations are missing: run it again')
