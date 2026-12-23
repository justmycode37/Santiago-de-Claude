"""Where things are: the list of landmarks, the shared folder, and the local frame of a model.

A model's frame is metres east, north and up from its origin (latitude/longitude in landmarks.json). East and north are true
metres on the ground, up is the height above sea (LN02) itself, so a corner at z = 541.2 is 541.2 m above sea."""
import json, math, os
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
        if l['id'] == id: return l
    raise SystemExit(f'{id} is not in landmarks.json')


def folder(id):
    d = SHARED / id
    d.mkdir(parents=True, exist_ok=True)
    return d


class Frame:
    """The local frame of one landmark, with the ways into it from LV95, longitude/latitude and Earth-centred metres."""

    def __init__(self, lon, lat):
        self.lon, self.lat = lon, lat
        p, l = math.radians(lat), math.radians(lon)
        self.sp, self.cp, self.sl, self.cl = math.sin(p), math.cos(p), math.sin(l), math.cos(l)
        w = 1 - E2 * self.sp ** 2
        self.n, self.m = A / math.sqrt(w), A * (1 - E2) / w ** 1.5
        self.ecef0 = np.array([self.n * self.cp * self.cl, self.n * self.cp * self.sl, self.n * (1 - E2) * self.sp])
        self._lv95 = None

    def from_lonlat(self, lon, lat):
        return (np.radians(np.asarray(lon) - self.lon) * self.n * self.cp, np.radians(np.asarray(lat) - self.lat) * self.m)

    def to_lonlat(self, x, y):
        return (self.lon + np.degrees(np.asarray(x) / (self.n * self.cp)), self.lat + np.degrees(np.asarray(y) / self.m))

    def _affine(self):
        """LV95 round the origin is this frame turned and scaled a little (under 1 cm of error within 500 m)."""
        if self._lv95 is None:
            from pyproj import Transformer
            t = Transformer.from_crs(4326, 2056, always_xy=True)
            d = 300.0
            xs, ys = np.array([0, d, -d, 0, 0]), np.array([0, 0, 0, d, -d])
            e, n = t.transform(*self.to_lonlat(xs, ys))
            m = np.array([[(e[1] - e[2]) / (2 * d), (e[3] - e[4]) / (2 * d)], [(n[1] - n[2]) / (2 * d), (n[3] - n[4]) / (2 * d)]])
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
