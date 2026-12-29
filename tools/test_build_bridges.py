"""Offline tests of the bridge builder's pure parts. Run: python tools/test_build_bridges.py"""

import math, os, sys, unittest
import numpy as np

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import build_bridges as builder

LON0, LAT0 = 8.0, 47.0
KX, KY = builder.local_proj(LON0, LAT0)
metres = lambda line: np.column_stack([(line[:, 0] - LON0) * KX, (line[:, 1] - LAT0) * KY, line[:, 2]])


def slab(centre, half, run_on=0.0):
    c = np.array(centre, float)
    d = (d := np.diff(c[:, :2], axis=0)) / np.hypot(*d.T)[:, None]
    c[0, :2], c[-1, :2] = c[0, :2] - d[0] * run_on, c[-1, :2] + d[-1] * run_on
    nm = np.column_stack([-d[:, 1], d[:, 0]])
    side = (s := np.vstack([nm[:1], nm[:-1] + nm[1:], nm[-1:]])) / np.einsum('ij,ij->i', s, np.vstack([nm[:1], nm]))[
        :, None
    ]
    n, top = len(c), np.vstack([np.column_stack([c[:, :2] + s * half * side, c[:, 2]]) for s in (1, -1)])
    pts, perm = np.vstack([top, top - [0, 0, 1]]), np.random.default_rng(1).permutation(4 * n)
    sides = (
        [(i, i + 1) for i in range(n - 1)] + [(n + i, n + i + 1) for i in range(n - 1)] + [(0, n), (n - 1, 2 * n - 1)]
    )
    faces = [
        t
        for i in range(n - 1)
        for l0, l1, r0, r1 in ((i, i + 1, n + i, n + i + 1),)
        for t in (
            [l0, r0, l1],
            [r0, r1, l1],
            [l0 + 2 * n, r1 + 2 * n, r0 + 2 * n],
            [l0 + 2 * n, l1 + 2 * n, r1 + 2 * n],
        )
    ] + [t for a, b in sides for t in ([a, b, a + 2 * n], [b, b + 2 * n, a + 2 * n])]
    pts, faces = pts[perm], np.argsort(perm)[np.array(faces)]
    return np.column_stack([LON0 + pts[:, 0] / KX, LAT0 + pts[:, 1] / KY, pts[:, 2]]), faces


class Bridges(unittest.TestCase):
    def test_encode_round_trip(self):
        line = np.array([[9.675143, 46.680978, 1050.9], [9.675195, 46.680987, 1051.1], [9.676639, 46.680559, 1054.2]])
        p = builder.encode(line)
        self.assertEqual(p[:6], [9675143, 46680978, 10509, 52, 9, 2])
        self.assertTrue(np.allclose(builder.decode(p), line, atol=1e-6))

    def test_straight_deck_with_a_grade(self):
        line, how = builder.deck_line(*slab([[0, 0, 500], [30, 0, 500.6], [60, 0, 501.2]], 2.5), length=60, width=5)
        xyz = metres(line)
        self.assertEqual((how, len(xyz)), ('sides', 2))
        self.assertTrue(np.allclose(xyz[[0, -1]], [[0, 0, 500], [60, 0, 501.2]], atol=0.05))

    def test_curved_rail_deck_running_on(self):
        a = np.linspace(0, math.pi / 2, 12)
        centre = np.column_stack([50 * np.sin(a), 50 - 50 * np.cos(a), 1000 + a * 2])
        length = float(np.hypot(*np.diff(centre[:, :2], axis=0).T).sum())
        line, how = builder.deck_line(*slab(centre, 1.3, run_on=1.3), length=length, width=2.6)
        xyz = metres(line)
        self.assertEqual(how, 'sides')
        self.assertAlmostEqual(builder.plan_length(xyz), length, delta=0.3)
        self.assertTrue(
            (np.allclose(xyz[0], centre[0], atol=0.1) or np.allclose(xyz[0], centre[-1], atol=0.1))
            and np.abs(np.hypot(xyz[:, 0], xyz[:, 1] - 50) - 50).max() < 0.2
            and np.all((xyz[:, 2] > 999.9) & (xyz[:, 2] < 1003.2))
        )

    def test_trim_a_short_bridge_at_both_ends(self):
        self.assertTrue(
            np.allclose(sorted(builder.trim(np.array([[0, 0, 0], [4, 0, 0]], float), 2.5)[:, 0]), [1.0, 3.0])
        )
        self.assertEqual(sorted(builder.trim(np.array([[0, 0, 0], [20, 0, 0]], float), 2.5)[:, 0]), [2.5, 17.5])

    def test_tiles_across_an_edge(self):
        x, y = builder.tile_xy(8.6, 47.4)
        west = x * 360 / 4096 - 180
        self.assertEqual(
            (
                builder.tiles_of([[west - 0.0005, 47.4, 0], [west + 0.0005, 47.4, 0]]),
                builder.tiles_of([[8.6, 47.4, 0], [8.6001, 47.4, 0]]),
            ),
            ([(x - 1, y), (x, y)], [(x, y)]),
        )

    def test_structure_values(self):
        for r, e in (
            ('simple-suspension', 'suspension'),
            ('cantilever', 'beam'),
            ('beam;truss', 'beam'),
            ('arch', 'arch'),
            ('floating', None),
            (None, None),
        ):
            self.assertEqual(builder.structure(r), e)

    def test_match_along_the_line(self):
        deg = lambda pts: np.column_stack([LON0 + np.array(pts)[:, 0] / KX, LAT0 + np.array(pts)[:, 1] / KY])
        line, way = (
            np.column_stack([deg([[0, 0], [100, 0]]), [500, 500]]),
            lambda pts, s, kind='road': {'s': s, 'kind': kind, 'pts': deg(pts)},
        )
        for cls, ways, exp in (
            ('road', [way([[10, 5], [90, 5]], 'arch')], 'arch'),
            ('road', [way([[10, 20], [90, 20]], 'arch')], None),
            ('road', [way([[50, -40], [50, 40]], 'arch')], None),
            ('road', [way([[10, 3], [90, 3]], 'truss', 'rail')], None),
            ('rail', [way([[0, 7], [100, 7]], 'beam', None), way([[0, 1], [100, 1]], 'truss', 'rail')], 'truss'),
            ('road', [way([[-5, -6], [105, -6], [105, 6], [-5, 6], [-5, -6]], 'cable-stayed', 'area')], 'cable-stayed'),
        ):
            self.assertEqual(builder.match_structure(line, cls, ways), exp)


if __name__ == '__main__':
    unittest.main()
