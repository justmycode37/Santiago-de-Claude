"""Offline tests of the bridge builder's pure parts. Run: python tools/test_build_bridges.py"""
import math
import unittest

import numpy as np
import build_bridges as builder

LON0, LAT0 = 8.0, 47.0
KX, KY = 111320 * math.cos(math.radians(LAT0)), 110540


def slab(centre, half, run_on=0.0):
    """A deck slab as swisstopo's: 1 m thick, the top and the bottom triangulated differently, walls round it. `centre`:
    x, y, z (m) of the line's points; `run_on`: how far the slab runs past the line's ends. Returns lon, lat, h; faces."""
    c = np.array(centre, float)
    d = np.diff(c[:, :2], axis=0)
    d /= np.hypot(d[:, 0], d[:, 1])[:, None]
    c[0, :2] -= d[0] * run_on
    c[-1, :2] += d[-1] * run_on
    normals = np.array([[-v[1], v[0]] for v in d])
    side = np.concatenate([[normals[0]], normals[:-1] + normals[1:], [normals[-1]]])
    side /= np.einsum('ij,ij->i', side, np.concatenate([[normals[0]], normals]))[:, None]  # mitre
    n = len(c)
    left = np.column_stack([c[:, :2] + half * side, c[:, 2]])
    right = np.column_stack([c[:, :2] - half * side, c[:, 2]])
    top = np.concatenate([left, right])                      # 0..n-1 left, n..2n-1 right
    pts = np.concatenate([top, top - [0, 0, 1]])             # + 2n: the bottom
    faces = []
    for i in range(n - 1):
        l0, l1, r0, r1 = i, i + 1, n + i, n + i + 1
        faces += [[l0, r0, l1], [r0, r1, l1]]                                     # top
        faces += [[l0 + 2 * n, r1 + 2 * n, r0 + 2 * n], [l0 + 2 * n, l1 + 2 * n, r1 + 2 * n]]  # bottom, other diagonal
        for a, b in ((l0, l1), (r0, r1)):
            faces += [[a, b, a + 2 * n], [b, b + 2 * n, a + 2 * n]]               # walls
    for a, b in ((0, n), (n - 1, 2 * n - 1)):
        faces += [[a, b, a + 2 * n], [b, b + 2 * n, a + 2 * n]]                   # end caps
    perm = np.random.default_rng(1).permutation(len(pts))  # the tiles' order is no help
    inv = np.argsort(perm)
    pts, faces = pts[perm], inv[np.array(faces)]
    return np.column_stack([LON0 + pts[:, 0] / KX, LAT0 + pts[:, 1] / KY, pts[:, 2]]), faces


def metres(line):
    return np.column_stack([(line[:, 0] - LON0) * KX, (line[:, 1] - LAT0) * KY, line[:, 2]])


class Bridges(unittest.TestCase):
    def test_encode_round_trip(self):
        line = np.array([[9.675143, 46.680978, 1050.9], [9.675195, 46.680987, 1051.1], [9.676639, 46.680559, 1054.2]])
        p = builder.encode(line)
        self.assertEqual(p[:3], [9675143, 46680978, 10509])
        self.assertEqual(p[3:6], [52, 9, 2])
        self.assertTrue(np.allclose(builder.decode(p), line, atol=1e-6))

    def test_straight_deck_with_a_grade(self):
        centre = [[0, 0, 500], [30, 0, 500.6], [60, 0, 501.2]]
        lonlath, faces = slab(centre, 2.5)
        line, how = builder.deck_line(lonlath, faces, length=60, width=5)
        self.assertEqual(how, 'sides')
        xyz = metres(line)
        self.assertEqual(len(xyz), 2)  # the middle point is on the straight line
        self.assertTrue(np.allclose(xyz[[0, -1]], [[0, 0, 500], [60, 0, 501.2]], atol=0.05))

    def test_curved_rail_deck_running_on(self):
        # a quarter circle of radius 50 m, the slab 1.3 m past each end as the rail slabs are
        a = np.linspace(0, math.pi / 2, 12)
        centre = np.column_stack([50 * np.sin(a), 50 - 50 * np.cos(a), 1000 + a * 2])
        length = float(np.hypot(*np.diff(centre[:, :2], axis=0).T).sum())
        lonlath, faces = slab(centre, 1.3, run_on=1.3)
        line, how = builder.deck_line(lonlath, faces, length=length, width=2.6)
        self.assertEqual(how, 'sides')
        xyz = metres(line)
        self.assertAlmostEqual(builder.plan_length(xyz), length, delta=0.3)
        self.assertTrue(np.allclose(xyz[0], centre[0], atol=0.1) or np.allclose(xyz[0], centre[-1], atol=0.1))
        r = np.hypot(xyz[:, 0], xyz[:, 1] - 50)
        self.assertLess(np.abs(r - 50).max(), 0.2)  # on the centre line, not a side
        self.assertTrue(np.all((xyz[:, 2] > 999.9) & (xyz[:, 2] < 1003.2)))  # the top, not the bottom

    def test_trim_a_short_bridge_at_both_ends(self):
        line = np.array([[0, 0, 0], [4, 0, 0]], float)  # 4 m long, run-on 2.5 m: its middle half, centred
        out = builder.trim(line, 2.5)
        xs = sorted(out[:, 0])
        self.assertAlmostEqual(xs[0], 1.0)
        self.assertAlmostEqual(xs[-1], 3.0)
        long = builder.trim(np.array([[0, 0, 0], [20, 0, 0]], float), 2.5)
        self.assertEqual(sorted(long[:, 0]), [2.5, 17.5])

    def test_tiles_across_an_edge(self):
        x, y = builder.tile_xy(8.6, 47.4)
        west = x * 360 / 4096 - 180  # the tile's west edge
        tiles = builder.tiles_of([[west - 0.0005, 47.4, 0], [west + 0.0005, 47.4, 0]])
        self.assertEqual(tiles, [(x - 1, y), (x, y)])
        self.assertEqual(builder.tiles_of([[8.6, 47.4, 0], [8.6001, 47.4, 0]]), [(x, y)])

    def test_structure_values(self):
        self.assertEqual(builder.structure('simple-suspension'), 'suspension')
        self.assertEqual(builder.structure('cantilever'), 'beam')
        self.assertEqual(builder.structure('beam;truss'), 'beam')
        self.assertEqual(builder.structure('arch'), 'arch')
        self.assertIsNone(builder.structure('floating'))
        self.assertIsNone(builder.structure(None))

    def test_match_along_the_line(self):
        deg = lambda pts: np.column_stack([LON0 + np.array(pts)[:, 0] / KX, LAT0 + np.array(pts)[:, 1] / KY])
        line = np.column_stack([deg([[0, 0], [100, 0]]), [500, 500]])
        way = lambda pts, s, kind='road': {'s': s, 'kind': kind, 'pts': deg(pts)}
        self.assertEqual(builder.match_structure(line, 'road', [way([[10, 5], [90, 5]], 'arch')]), 'arch')
        self.assertIsNone(builder.match_structure(line, 'road', [way([[10, 20], [90, 20]], 'arch')]))   # too far
        self.assertIsNone(builder.match_structure(line, 'road', [way([[50, -40], [50, 40]], 'arch')]))  # across it
        self.assertIsNone(builder.match_structure(line, 'road', [way([[10, 3], [90, 3]], 'truss', 'rail')]))
        # the nearer of two along it; a man_made=bridge outline round it
        self.assertEqual(builder.match_structure(line, 'rail', [way([[0, 7], [100, 7]], 'beam', None),
                                                                  way([[0, 1], [100, 1]], 'truss', 'rail')]), 'truss')
        area = way([[-5, -6], [105, -6], [105, 6], [-5, 6], [-5, -6]], 'cable-stayed', 'area')
        self.assertEqual(builder.match_structure(line, 'road', [area]), 'cable-stayed')


if __name__ == '__main__':
    unittest.main()
