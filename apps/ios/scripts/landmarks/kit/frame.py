"""Where things are: the list of landmarks, the shared folder, and the local frame of a model.

A model's frame is metres east, north and up from its origin (latitude/longitude in landmarks.json). East and north are true
metres on the ground, up is the height above sea (LN02) itself, so a corner at z = 541.2 is 541.2 m above sea."""

import hashlib, json, math, os
from pathlib import Path
import numpy as np

HERE = Path(__file__).resolve().parent.parent
SHARED = Path(os.environ.get('SANTIAGO_LANDMARKS', Path.home() / 'Library/Caches/santiago-landmarks'))
OUT = HERE.parent.parent / 'Santiago/Resources/Landmarks'
A, F = 6378137.0, 1 / 298.257223563
E2 = F * (2 - F)


def landmarks():
    return json.loads((HERE / 'landmarks.json').read_text())['landmarks']


def landmark(id):
    for l in landmarks():
        if l['id'] == id:
            return l
    raise SystemExit(f'{id} is not in landmarks.json')


def folder(id):
    d = SHARED / id
    d.mkdir(parents=True, exist_ok=True)
    return d


PASSED = (
    HERE / 'passed'
)  # one file for each landmark whose .slm passed check.py, with that file's sha256: only these are in the app's list


def digest(id):
    p = OUT / f'{id}.slm'
    return hashlib.sha256(p.read_bytes()).hexdigest() if p.exists() else None


def passed(id):
    """Whether the .slm that lies there now is the one that passed check.py."""
    p = PASSED / f'{id}.txt'
    return p.exists() and p.read_text().strip() == digest(id)


def note(id, ok):
    p = PASSED / f'{id}.txt'
    if ok:
        PASSED.mkdir(exist_ok=True)
        p.write_text(digest(id) + '\n')
    else:
        p.unlink(missing_ok=True)


FILES = {
    'points': 'points.npz',
    'surface': 'surface.npz',
    'ground': 'ground.npz',
    'above': 'above.json',
    'buildings': 'buildings.npz',
}


def origin(l):
    """What a file in the shared folder must have been cropped for: it keeps this, so that a moved landmark is noticed."""
    return [round(l['lat'], 7), round(l['lon'], 7), float(l['radius'])]


def lowered_land(l):
    """`ground` in landmarks.json, where the drawn land pokes into a hollow building: {"max": metres above sea, "polygon": [[east, north], …] (metres
    from the landmark's origin), "why": …}: inside the polygon the land is never higher than max; with "min" (alone or as well) never lower than that, where the ground
    was raised since it was measured. Returns it (or None) and what is wrong with it."""
    g = l.get('ground')
    if g is None:
        return None, []
    g = g if isinstance(g, dict) else {}
    number = lambda v: isinstance(v, (int, float)) and not isinstance(v, bool) and abs(v) < 1e5
    p = g.get('polygon')
    bad = []
    if not (set(g) & {'max', 'min'} and all(number(g[k]) for k in ('max', 'min') if k in g)):
        bad.append('`ground` in landmarks.json has no height (`max` or `min`)')
    if not (
        isinstance(p, list)
        and len(p) > 2
        and all(isinstance(q, list) and len(q) == 2 and all(map(number, q)) for q in p)
    ):
        bad.append('`ground` in landmarks.json has no `polygon`: [[east, north], …], at least three corners')
    if not (isinstance(g.get('why'), str) and g['why'].strip()):
        bad.append('`ground` in landmarks.json has no reason (`why`)')
    return (None if bad else g), bad


def stale(l, missing=False):
    """The measured data in the shared folder that was fetched for another origin or radius (or before files kept theirs)."""
    out = []
    for k, n in FILES.items():
        p = SHARED / l['id'] / n
        if not p.exists():
            if missing:
                out.append(k)
            continue
        if n.endswith('.json'):
            was = json.loads(p.read_text()).get('origin')
        else:
            with np.load(p) as z:
                was = z['origin'].tolist() if 'origin' in z.files else None
        if was is None or not np.allclose(was, origin(l), rtol=0, atol=2e-7):
            out.append(k)
    return out


class Frame:
    """The local frame of one landmark, with the ways into it from LV95, longitude/latitude and Earth-centred metres."""

    def __init__(self, lon, lat):
        self.lon, self.lat = lon, lat
        p, l = math.radians(lat), math.radians(lon)
        self.sp, self.cp, self.sl, self.cl = math.sin(p), math.cos(p), math.sin(l), math.cos(l)
        w = 1 - E2 * self.sp**2
        self.n, self.m = A / math.sqrt(w), A * (1 - E2) / w**1.5
        self.ecef0 = np.array([self.n * self.cp * self.cl, self.n * self.cp * self.sl, self.n * (1 - E2) * self.sp])
        self._lv95 = None

    def from_lonlat(self, lon, lat):
        return (
            np.radians(np.asarray(lon) - self.lon) * self.n * self.cp,
            np.radians(np.asarray(lat) - self.lat) * self.m,
        )

    def to_lonlat(self, x, y):
        return (
            self.lon + np.degrees(np.asarray(x) / (self.n * self.cp)),
            self.lat + np.degrees(np.asarray(y) / self.m),
        )

    def _affine(self):
        """LV95 round the origin is this frame turned and scaled a little (under 1 cm of error within 500 m)."""
        if self._lv95 is None:
            from pyproj import Transformer

            t = Transformer.from_crs(4326, 2056, always_xy=True)
            d = 300.0
            xs, ys = np.array([0, d, -d, 0, 0]), np.array([0, 0, 0, d, -d])
            e, n = t.transform(*self.to_lonlat(xs, ys))
            m = np.array(
                [[(e[1] - e[2]) / (2 * d), (e[3] - e[4]) / (2 * d)], [(n[1] - n[2]) / (2 * d), (n[3] - n[4]) / (2 * d)]]
            )
            self._lv95 = (np.array([e[0], n[0]]), m, np.linalg.inv(m))
        return self._lv95

    def from_lv95(self, e, n):
        o, _, inv = self._affine()
        de, dn = np.asarray(e, float) - o[0], np.asarray(n, float) - o[1]
        return inv[0, 0] * de + inv[0, 1] * dn, inv[1, 0] * de + inv[1, 1] * dn

    def to_lv95(self, x, y):
        o, m, _ = self._affine()
        x, y = np.asarray(x, float), np.asarray(y, float)
        return o[0] + m[0, 0] * x + m[0, 1] * y, o[1] + m[1, 0] * x + m[1, 1] * y

    def from_ecef(self, p):
        d = np.asarray(p, float) - self.ecef0
        x = -self.sl * d[:, 0] + self.cl * d[:, 1]
        y = -self.sp * self.cl * d[:, 0] - self.sp * self.sl * d[:, 1] + self.cp * d[:, 2]
        z = self.cp * self.cl * d[:, 0] + self.cp * self.sl * d[:, 1] + self.sp * d[:, 2]
        return np.stack([x, y, z + (x * x + y * y) / (2 * A)], 1)


def frame(l):
    return Frame(l['lon'], l['lat'])
