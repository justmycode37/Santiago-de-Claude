#!/usr/bin/env python3
"""Measured data of landmarks, cropped to small files in the shared folder (~/Library/Caches/santiago-landmarks/<id>/).

  fetch.py <id> [<id> …] [--again] [--only points,surface,ground,above,buildings]
  fetch.py --group 3 | --all

Everything ends up in the landmark's local frame (kit/frame.py):
  points.npz     laser scan swissSURFACE3D: xyz (m, z above sea), cls (2 ground, 3 plants, 6 building, 1 other …), year
  surface.npz    the scan as a raster of 0.5 m (swissSURFACE3D raster): z, x0, y0, step (z[row, col] at x0 + col·step, y0 + row·step)
  ground.npz     bare ground (swissALTI3D), the same way
  above.jpg/json SWISSIMAGE 10 cm from above, north up, 0.1 m a pixel; the JSON has x and y of its upper left corner
  buildings.npz  swissBUILDINGS3D: tris (n, 3, 3), of (which building each belongs to); buildings.json has their ids and heights
Of a bridge (`bridge` in landmarks.json) only the scan within `room` metres of its lines and the bare ground are fetched, the ground on a grid of 1 m where it is long.
Each file keeps the origin and radius it was cropped for; what no longer fits landmarks.json is fetched anew, and the other tools stop until it is.
Nothing big is written to disk: the archives are read as a stream or in ranges and only what lies in the radius is kept."""

import argparse, io, json, math, re, struct, sys, time, urllib.error, urllib.request, zlib
import numpy as np
from kit import frame as fr

STAC = 'https://data.geo.admin.ch/api/stac/v0.9/collections/'
TILES = 'https://3d.geo.admin.ch/ch.swisstopo.swissbuildings3d.3d/v1/'
AGENT = {'User-Agent': 'curl/8'}


def get(url, first=None, last=None, tries=4):
    h = dict(AGENT)
    if first is not None:
        h['Range'] = f'bytes={first}-{last}'
    for i in range(tries):
        try:
            with urllib.request.urlopen(urllib.request.Request(url, headers=h), timeout=45) as r:
                if first is not None and r.status != 206:
                    raise OSError(f'{url}: {r.status}, the whole file instead of a piece')
                return r.read()
        except urllib.error.HTTPError as e:
            if e.code in (403, 404):
                raise
            if i == tries - 1:
                raise
        except OSError:
            if i == tries - 1:
                raise
        time.sleep(2**i)


class Remote(io.RawIOBase):
    """A file on a server read in blocks (cloud-optimised GeoTIFF and LAZ need only a few of them)."""

    def __init__(self, url, block=1 << 18):
        self.url, self.block, self.at, self.blocks = url, block, 0, {}
        self.size = length(url)

    def readable(self):
        return True

    def seekable(self):
        return True

    def tell(self):
        return self.at

    def seek(self, off, whence=0):
        self.at = off + (0 if whence == 0 else self.at if whence == 1 else self.size)
        return self.at

    def read(self, n=-1):
        n = self.size - self.at if n is None or n < 0 else min(n, self.size - self.at)
        if n <= 0:
            return b''
        a, b = self.at // self.block, (self.at + n - 1) // self.block
        k = a
        while k <= b:  # (missing blocks beside each other in one request)
            if k in self.blocks:
                k += 1
                continue
            e = k
            while e + 1 <= b and e + 1 not in self.blocks and e - k < 31:
                e += 1
            data = get(self.url, k * self.block, min(self.size, (e + 1) * self.block) - 1)
            for j in range(k, e + 1):
                self.blocks[j] = data[(j - k) * self.block : (j - k + 1) * self.block]
            k = e + 1
        out = b''.join(self.blocks[j] for j in range(a, b + 1))
        off = self.at - a * self.block
        self.at += n
        if len(self.blocks) > 400:
            self.blocks = {j: self.blocks[j] for j in list(self.blocks)[-100:]}
        return out[off : off + n]

    def readinto(self, b):
        d = self.read(len(b))
        b[: len(d)] = d
        return len(d)


def items(collection, l, wanted):
    """The newest asset of each square kilometre that touches the landmark: {tile: (year, address)}."""
    f = fr.frame(l)
    r = l['radius']
    w, s = f.to_lonlat(-r, -r)
    e, n = f.to_lonlat(r, r)
    url, out = f'{STAC}{collection}/items?bbox={w:.6f},{s:.6f},{e:.6f},{n:.6f}&limit=100', {}
    while url:
        d = json.loads(get(url))
        url = next((k['href'] for k in d.get('links', []) if k.get('rel') == 'next'), None)
        for it in d['features']:
            m = re.search(r'_(\d{4})_(\d{4}-\d{4})', it['id'])
            if not m:
                continue
            hit = [a['href'] for a in it['assets'].values() if re.search(wanted, a['href'])]
            if hit and (m[2] not in out or out[m[2]][0] < int(m[1])):
                out[m[2]] = (int(m[1]), hit[0])
    # (a tile whose edge only touches the box is left out)
    ex, ny = f.to_lv95(np.array([-r, r, -r, r]), np.array([-r, -r, r, r]))
    return {
        k: v
        for k, v in out.items()
        if (
            lambda a, b: (
                a * 1000 < ex.max() and (a + 1) * 1000 > ex.min() and b * 1000 < ny.max() and (b + 1) * 1000 > ny.min()
            )
        )(*map(int, k.split('-')))
    }


# --- the laser scan


def length(url, tries=4):
    """How many bytes a file has."""
    for i in range(tries):
        try:
            with urllib.request.urlopen(urllib.request.Request(url, method='HEAD', headers=AGENT), timeout=30) as r:
                return int(r.headers['Content-Length'])
        except urllib.error.HTTPError as e:
            if e.code in (403, 404) or i == tries - 1:
                raise
        except (TypeError, OSError):
            if i == tries - 1:
                raise
        time.sleep(2**i)


def ranges(url, piece=1 << 23, at_once=4):
    """A big file in order, piece by piece, some of them under way at the same time: one that gets stuck is asked for again by itself, not the whole file."""
    from collections import deque
    from concurrent.futures import ThreadPoolExecutor

    size = length(url)
    ask, under_way = iter(range(0, size, piece)), deque()
    with ThreadPoolExecutor(at_once) as pool:
        try:
            while True:
                while len(under_way) < at_once and (a := next(ask, None)) is not None:
                    under_way.append((a, pool.submit(get, url, a, min(size, a + piece) - 1)))
                if not under_way:
                    return
                a, f = under_way.popleft()
                d = f.result()
                if len(d) != min(size, a + piece) - a:
                    raise OSError(f'{url}: {len(d)} bytes instead of a piece')
                yield d
        finally:
            for _, f in under_way:
                f.cancel()


def las_stream(url):
    """The points of a zipped LAS file as they come over the wire: (x, y, z, class) in chunks."""
    z, buf, hdr, first = zlib.decompressobj(-15), b'', None, True
    for raw in ranges(url):
        if first:
            assert raw[:4] == b'PK\3\4'
            raw = raw[30 + sum(struct.unpack('<HH', raw[26:30])) :]
            first = False
        buf += z.decompress(raw)
        if hdr is None:
            if len(buf) < 400:
                continue
            offset, fmt, size = struct.unpack('<I', buf[96:100])[0], buf[104] & 63, struct.unpack('<H', buf[105:107])[0]
            scale, shift = struct.unpack('<3d', buf[131:155]), struct.unpack('<3d', buf[155:179])
            hdr = True
            skip = offset
        if skip:
            k = min(skip, len(buf))
            buf = buf[k:]
            skip -= k
            if skip:
                continue
        n = len(buf) // size
        if n < 50000 and not z.eof:
            continue
        a = np.frombuffer(buf[: n * size], np.uint8).reshape(n, size)
        buf = buf[n * size :]
        xyz = np.ascontiguousarray(a[:, :12]).view('<i4')
        cls = a[:, 16] if fmt >= 6 else a[:, 15] & 31
        yield xyz[:, 0] * scale[0] + shift[0], xyz[:, 1] * scale[1] + shift[1], xyz[:, 2] * scale[2] + shift[2], cls
        if z.eof:
            return


def las_copc(url, boxes):
    import laspy
    from laspy.copc import CopcReader, Bounds

    with CopcReader(Remote(url)) as c:
        for x0, y0, x1, y1 in boxes:
            p = c.query(Bounds(mins=np.array([x0, y0]), maxs=np.array([x1, y1])))
            yield np.asarray(p.x), np.asarray(p.y), np.asarray(p.z), np.asarray(p.classification)


def touched(l, key):
    """Whether a square kilometre has anything of a bridge: each is some 300 MB, and those before 2024 can only be read whole."""
    from kit.bridge import beside

    e, n = (int(v) * 1000 for v in key.split('-'))
    gx, gy = np.meshgrid(np.linspace(e, e + 1000, 251), np.linspace(n, n + 1000, 251))
    return bool(beside(l, *fr.frame(l).from_lv95(gx.ravel(), gy.ravel())).any())


def points(ls):
    """Several landmarks at once, so that each square kilometre is only asked for once."""
    tiles, got = {}, {l['id']: ([], [], set()) for l in ls}
    for l in ls:
        for key, (year, url) in items('ch.swisstopo.swisssurface3d', l, r'\.(las\.zip|copc\.laz|laz)$').items():
            if 'bridge' in l and not touched(l, key):
                continue
            tiles.setdefault((year, url), []).append(l)
    for (year, url), here in tiles.items():
        print(f'  scan {url.rsplit("/", 1)[-1]} for {", ".join(l["id"] for l in here)}', flush=True)
        fs = [(l, fr.frame(l)) for l in here]
        boxes = []
        for l, f in fs:
            e, n = f.to_lv95(0, 0)
            boxes.append((e - l['radius'], n - l['radius'], e + l['radius'], n + l['radius']))
        for x, y, z, c in las_stream(url) if url.endswith('.zip') else las_copc(url, boxes):
            for (l, f), b in zip(fs, boxes):
                k = (x > b[0]) & (x < b[2]) & (y > b[1]) & (y < b[3])
                if not k.any():
                    continue
                u, v = f.from_lv95(x[k], y[k])
                near = u * u + v * v < l['radius'] ** 2
                if 'bridge' in l:
                    from kit.bridge import beside

                    near[near] = beside(l, u[near], v[near])
                got[l['id']][0].append(np.stack([u, v, z[k]], 1)[near].astype(np.float32))
                got[l['id']][1].append(c[k][near].astype(np.uint8))
                got[l['id']][2].add(year)
    for l in ls:
        p, c, y = got[l['id']]
        if not p:
            print(f'  {l["id"]}: no laser scan here')
            continue
        p, c = np.concatenate(p), np.concatenate(c)
        _, one = np.unique(
            np.round(p * 100).astype(np.int32), axis=0, return_index=True
        )  # (overlapping queries give a point twice)
        p, c = p[one], c[one]
        np.savez_compressed(fr.folder(l['id']) / 'points.npz', xyz=p, cls=c, year=max(y), origin=fr.origin(l))
        print(f'  {l["id"]}: {len(p)} points, {len(p) / (math.pi * l["radius"] ** 2):.0f} per m², scanned {sorted(y)}')


# --- rasters


def window(url, e0, n0, e1, n1):
    """A window of a cloud-optimised GeoTIFF: values, and LV95 east and north of the middle of its upper left pixel, and the step."""
    import tifffile

    with tifffile.TiffFile(Remote(url)) as t:
        p = t.pages[0]
        step = p.tags['ModelPixelScaleTag'].value[0]
        tie = p.tags['ModelTiepointTag'].value
        E, N = tie[3], tie[4]
        c0, c1 = max(0, int((e0 - E) / step)), min(p.imagewidth, int((e1 - E) / step) + 1)
        r0, r1 = max(0, int((N - n1) / step)), min(p.imagelength, int((N - n0) / step) + 1)
        if c0 >= c1 or r0 >= r1:
            return None
        shape = (r1 - r0, c1 - c0) + ((p.samplesperpixel,) if p.samplesperpixel > 1 else ())
        out = np.zeros(shape, p.dtype)
        tw, tl = p.tilewidth, p.tilelength
        across = (p.imagewidth + tw - 1) // tw
        fh = t.filehandle
        for tr in range(r0 // tl, (r1 - 1) // tl + 1):
            for tc in range(c0 // tw, (c1 - 1) // tw + 1):
                k = tr * across + tc
                n = p.databytecounts[k]
                if not n:
                    continue
                fh.seek(p.dataoffsets[k])
                raw = fh.read(n)  # (before `decode`, which reads in the file itself)
                d = p.decode(raw, k, jpegtables=p.jpegtables)[0]
                if d is None:
                    continue
                d = d.reshape(d.shape[-3:] if p.samplesperpixel > 1 else d.shape[-3:-1] if d.ndim > 2 else d.shape)
                a, b = max(r0, tr * tl), min(r1, tr * tl + d.shape[0])
                u, v = max(c0, tc * tw), min(c1, tc * tw + d.shape[1])
                if a < b and u < v:
                    out[a - r0 : b - r0, u - c0 : v - c0] = d[a - tr * tl : b - tr * tl, u - tc * tw : v - tc * tw]
    return out, E + (c0 + 0.5) * step, N - (r0 + 0.5) * step, step


def raster(l, collection, wanted, step):
    """All windows of a landmark, resampled onto a grid along its own axes: (array, x0, y0) with rows going north."""
    from scipy.ndimage import map_coordinates

    f, r = fr.frame(l), l['radius']
    n = int(round(2 * r / step)) + 1
    gx, gy = np.meshgrid(-r + np.arange(n) * step, -r + np.arange(n) * step)
    E, N = f.to_lv95(gx, gy)
    out = None
    years = set()
    for key, (year, url) in items(collection, l, wanted).items():
        w = window(url, E.min() - 2 * step, N.min() - 2 * step, E.max() + 2 * step, N.max() + 2 * step)
        if w is None:
            continue
        d, e0, n0, s = w
        years.add(year)
        if out is None:
            out = np.full((n, n) + d.shape[2:], np.nan, np.float32)
        rr, cc = (n0 - N) / s, (E - e0) / s
        ok = (rr > -0.51) & (cc > -0.51) & (rr < d.shape[0] - 0.49) & (cc < d.shape[1] - 0.49)
        for k in np.ndindex(d.shape[2:]):
            band = d[(slice(None), slice(None)) + k].astype(np.float32)
            if collection != 'ch.swisstopo.swissimage-dop10':
                band[band < -100] = np.nan
            v = map_coordinates(band, [rr[ok], cc[ok]], order=1, mode='nearest')
            o = out[(slice(None), slice(None)) + k]
            o[ok] = v
    return out, -r, years


def heights(l, name, collection):
    step = 1.0 if 'bridge' in l and l['radius'] > 250 else 0.5
    out, o, years = raster(l, collection, r'_0\.5_2056.*\.tif$', step)
    if out is None:
        print(f'  {l["id"]}: no {name}')
        return
    np.savez_compressed(
        fr.folder(l['id']) / f'{name}.npz',
        z=np.round(out, 2).astype(np.float32),
        x0=o,
        y0=o,
        step=step,
        year=max(years),
        origin=fr.origin(l),
    )
    print(
        f'  {l["id"]}: {name} {out.shape[1]}×{out.shape[0]}, {np.nanmin(out):.1f}–{np.nanmax(out):.1f} m, {sorted(years)}'
    )


def above(l):
    from PIL import Image

    out, o, years = raster(l, 'ch.swisstopo.swissimage-dop10', r'_0\.1_2056.*\.tif$', 0.1)
    if out is None:
        print(f'  {l["id"]}: no picture from above')
        return
    d = fr.folder(l['id'])
    Image.fromarray(np.nan_to_num(out[::-1, :, :3]).clip(0, 255).astype(np.uint8)).save(d / 'above.jpg', quality=90)
    (d / 'above.json').write_text(
        json.dumps({'x0': -l['radius'], 'y1': l['radius'], 'step': 0.1, 'year': max(years), 'origin': fr.origin(l)})
    )
    print(f'  {l["id"]}: picture from above {out.shape[1]}×{out.shape[0]}, {sorted(years)}')


# --- the surveyed buildings


def b3dm(buf):
    import DracoPy

    fj, fb, bj, bb = struct.unpack('<4I', buf[12:28])
    at = 28 + fj + fb
    g = at + bj + bb
    js = lambda b: json.loads(b.rstrip(b'\0 ') or b'{}')
    ft, batch = js(buf[28 : 28 + fj]), js(buf[at : at + bj])
    jl = struct.unpack('<I', buf[g + 12 : g + 16])[0]
    gl = js(buf[g + 20 : g + 20 + jl])
    b0 = g + 20 + jl + 8
    parts = []

    def visit(i, m):
        nd = gl['nodes'][i]
        if 'matrix' in nd:
            m = m @ np.array(nd['matrix'], float).reshape(4, 4).T
        else:
            t = np.eye(4)
            x, y, z, w = nd.get('rotation', [0, 0, 0, 1])
            t[:3, :3] = np.array(
                [
                    [1 - 2 * (y * y + z * z), 2 * (x * y - z * w), 2 * (x * z + y * w)],
                    [2 * (x * y + z * w), 1 - 2 * (x * x + z * z), 2 * (y * z - x * w)],
                    [2 * (x * z - y * w), 2 * (y * z + x * w), 1 - 2 * (x * x + y * y)],
                ]
            ) * np.array(nd.get('scale', [1, 1, 1]))
            t[:3, 3] = nd.get('translation', [0, 0, 0])
            m = m @ t
        if 'mesh' in nd:
            for pr in gl['meshes'][nd['mesh']]['primitives']:
                d = pr.get('extensions', {}).get('KHR_draco_mesh_compression')
                if not d:
                    continue
                v = gl['bufferViews'][d['bufferView']]
                o = b0 + v.get('byteOffset', 0)
                mesh = DracoPy.decode(buf[o : o + v['byteLength']])
                ids = next(
                    (a['data'] for a in mesh.attributes if a['unique_id'] == d['attributes'].get('_BATCHID')), None
                )
                p = np.asarray(mesh.points, float) @ m[:3, :3].T + m[:3, 3]
                p = np.stack([p[:, 0], -p[:, 2], p[:, 1]], 1) + np.array(ft.get('RTC_CENTER', [0, 0, 0]))
                parts.append(
                    (
                        p,
                        np.asarray(mesh.faces),
                        np.zeros(len(p), int) if ids is None else np.round(np.asarray(ids)).astype(int).ravel(),
                    )
                )
        for c in nd.get('children', []):
            visit(c, m)

    for r in gl['scenes'][gl.get('scene', 0)]['nodes']:
        visit(r, np.eye(4))
    return parts, batch


_sets = None


def datasets():
    global _sets
    if _sets is None:
        _sets = []
        for c in json.loads(get(TILES + 'tileset.json'))['root']['children']:
            m = re.search(r'([\w-]+)/tileset\.json$', c['content']['uri'])
            if m and m[1] in ('sb3_0', 'sb2_0'):
                u = TILES + c['content']['uri']
                _sets.append(
                    (
                        m[1],
                        u[: -len('tileset.json')],
                        json.loads(get(u))['root']['boundingVolume']['region'],
                        {'sb3_0': 11, 'sb2_0': 9}[m[1]],
                    )
                )
    return _sets


def buildings(l):
    f, r = fr.frame(l), l['radius']
    w, s = map(math.radians, f.to_lonlat(-r, -r))
    e, n = map(math.radians, f.to_lonlat(r, r))
    tris, of, info, known = [], [], [], {}
    for name, base, reg, level in datasets():
        k = 2**level
        dx, dy = (reg[2] - reg[0]) / k, (reg[3] - reg[1]) / k
        for x in range(max(0, int((w - reg[0]) // dx)), min(k - 1, int((e - reg[0]) // dx)) + 1):
            for y in range(max(0, int((s - reg[1]) // dy)), min(k - 1, int((n - reg[1]) // dy)) + 1):
                try:
                    parts, batch = b3dm(get(f'{base}{level}/{x}/{y}.b3dm'))
                except urllib.error.HTTPError:
                    continue
                for p, t, b in parts:
                    q = f.from_ecef(p)
                    for i in np.unique(b):
                        tt = t[b[t[:, 0]] == i]
                        v = q[tt]
                        lo, hi = v.min((0, 1)), v.max((0, 1))
                        if np.hypot(*np.maximum(0, np.maximum(lo[:2], -hi[:2]))) > r:
                            continue
                        gid = str(batch.get('gml:id', [None] * (i + 1))[i])
                        if gid not in known:
                            known[gid] = len(info)
                            info.append(
                                {
                                    'id': gid,
                                    'data': name,
                                    **{
                                        a: batch[a][i]
                                        for a in batch
                                        if a != 'gml:id' and i < len(batch[a]) and batch[a][i] not in (None, '')
                                    },
                                    'lo': [1e9] * 3,
                                    'hi': [-1e9] * 3,
                                }
                            )
                        j = known[gid]
                        o = info[j]
                        o['lo'] = [round(float(min(a, c)), 2) for a, c in zip(o['lo'], lo)]
                        o['hi'] = [round(float(max(a, c)), 2) for a, c in zip(o['hi'], hi)]
                        tris.append(v)
                        of.append(np.full(len(v), j))
    if not tris:
        print(f'  {l["id"]}: no surveyed buildings')
        return
    tris, of = np.concatenate(tris).astype(np.float32), np.concatenate(of)
    key = np.sort(
        np.round(tris * 20).astype(np.int64) @ np.array([1, 1 << 20, 1 << 40]), 1
    )  # (each face is there twice, once for each side)
    _, one = np.unique(np.concatenate([key, of[:, None]], 1), axis=0, return_index=True)
    tris, of = tris[one], of[one]
    area = np.linalg.norm(np.cross(tris[:, 1] - tris[:, 0], tris[:, 2] - tris[:, 0]), axis=1)
    tris, of = tris[area > 1e-4], of[area > 1e-4]
    d = fr.folder(l['id'])
    np.savez_compressed(d / 'buildings.npz', tris=tris, of=of.astype(np.int32), origin=fr.origin(l))
    (d / 'buildings.json').write_text(json.dumps(info, indent=1, ensure_ascii=False))
    print(f'  {l["id"]}: {len(info)} surveyed buildings, {len(tris)} triangles')


def main():
    a = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    a.add_argument('ids', nargs='*')
    a.add_argument('--group', type=int)
    a.add_argument('--all', action='store_true')
    a.add_argument('--again', action='store_true', help='also what is there already')
    a.add_argument('--only', default='buildings,surface,ground,above,points')
    a = a.parse_args()
    ls = [l for l in fr.landmarks() if a.all or l['id'] in a.ids or (a.group is not None and l['group'] == a.group)]
    if not ls:
        sys.exit('Which landmark? See landmarks.json')
    old = {l['id']: fr.stale(l, missing=True) for l in ls}
    need = lambda l, k: (
        k in a.only.split(',') and ('bridge' not in l or k in ('ground', 'points')) and (a.again or k in old[l['id']])
    )
    for l in ls:
        if need(l, 'buildings'):
            buildings(l)
        if need(l, 'surface'):
            heights(l, 'surface', 'ch.swisstopo.swisssurface3d-raster')
        if need(l, 'ground'):
            heights(l, 'ground', 'ch.swisstopo.swissalti3d')
        if need(l, 'above'):
            above(l)
    scan = [l for l in ls if need(l, 'points')]
    if scan:
        points(scan)


if __name__ == '__main__':
    main()
