"""python -m unittest kit.test_bridge (from ios/scripts/landmarks): a bridge's deck lies on the survey's line, its parts look outwards, and the check finds what stands on the land."""
import tempfile, unittest
from pathlib import Path
import numpy as np
from kit import build
from kit.bridge import Bridge, Line
from kit.test_kit import open_edges, volume

LAND = 80.0


def bridge(points=((0, 0, 100.0), (30, 0, 100.6), (60, 6, 101.8)), kind='rail', width=3.0):
    """A bridge over level land, without measured data."""
    m = Bridge.__new__(Bridge); m.line = Line(points); m.ways = [(kind, width, (True, True), m.line)]; m.flat = {}; m.s0, m.s1 = 0.0, m.line.length; m.land = lambda x, y: np.full(np.shape(x), LAND) if np.ndim(x) else LAND; m.l = dict(bridge=dict(pieces=['0'])); return m


def built(f, lod=0, **k): m = bridge(**k); b = build.Builder(lod); f(m, b); return m, b.triangles()[0].astype(float)


def normals(T): n = np.cross(T[:, 1] - T[:, 0], T[:, 2] - T[:, 0]); return n / np.linalg.norm(n, axis=1)[:, None]


class Bridges(unittest.TestCase):
    def test_the_deck_lies_on_the_surveys_line(self):
        import check
        for lod in (0, 1, 2):
            for kind, width in (('rail', 3.0), ('road', 6.0), ('path', 2.0)):
                with self.subTest(lod=lod, kind=kind):
                    m, T = built(lambda m, b: m.deck(b, 4, 4, 1, kerb=(0.3, 0.3)), lod, kind=kind, width=width); self.assertLess(check.deck(m, T)['most'], 0.05); self.assertGreater(volume(T), 0)
        m, T = built(lambda m, b: m.deck(b, 4, 4, 1)); self.assertGreater(check.deck(m, T + [0, 0, 0.2])['most'], 0.15)

    def test_walls_over_arches_look_outwards(self):
        straight = ((0, 0, 100.0), (60, 0, 100.0)); _, T = built(lambda m, b: m.arcade(b, [(5, 25, 85, 95), (30, 50, 85, 95)], 2, 53, 2, 2, lambda s: 98, 'rubble', ends=True), points=straight); n = normals(T); c = T.mean(1); side = np.abs(n[:, 1]) > 0.9
        self.assertTrue((n[side, 1] * c[side, 1] > 0).all()); arch = ~side & (c[:, 2] > 85.1) & (np.abs(n[:, 0]) < 0.99); mid = np.where(c[:, 0] < 27.5, 15, 40)
        self.assertTrue(arch.any()); self.assertTrue((n[arch, 0] * (mid[arch] - c[arch, 0]) + n[arch, 2] * (85 - c[arch, 2]) > 0).all())   # the undersides look into the openings

    def test_legs_and_ribs_are_closed_bodies(self):
        for name, f in (('shaft', lambda m, b: m.shaft(b, [(79, 10, 14, -3, 3), (90, 10.5, 13, -2, 2), (98, 10.5, 12, -2, 2)], 'concrete', bottom=True)), ('tower', lambda m, b: m.tower(b, 12, [(79, 4, 6), (98, 3, 5)], 'concrete', bottom=True)),
                        ('rib', lambda m, b: m.rib(b, [(10, 85), (20, 95), (30, 85)], [(11, 85), (20, 94), (29, 85)], lambda z: -2 - (95 - z) * 0.1, 2, 'concrete'))):
            with self.subTest(name): _, T = built(f); self.assertEqual(open_edges(T), 0); self.assertGreater(volume(T), 1)

    def test_a_haunched_girder_is_flat_between_its_corners(self):
        q = Bridge.arc(10, 30, 95, 98, 8, 4.0); self.assertEqual(q[0], (10, 95)); self.assertAlmostEqual(q[-1][0], 30); self.assertAlmostEqual(q[-1][1], 95); self.assertTrue(all(a[0] <= c[0] for a, c in zip(q, q[1:])))
        self.assertEqual([round(s, 6) for s, z in q if abs(z - 98) < 1e-9], [14, 26])

    def test_what_stands_on_the_land_is_found(self):
        import check
        def f(m, b): m.deck(b, 3, 3, 1); m.pier(b, 15, 99, 2, 5, 'rubble'); m.shaft(b, [(None, 40, 43, -2, 2), (99, 41, 43, -2, 2)], 'rubble')
        m, T = built(f); q = check.supports(m, T); self.assertEqual(len(q), 2); self.assertTrue(q[0][0] < 15 < q[0][1] and q[1][0] < 41.5 < q[1][1], q)

    def test_a_thin_wall_is_found_where_one_is_said_to_stand(self):
        import check
        m, T = built(lambda m, b: (m.deck(b, 3, 3, 1), m.tower(b, 22.13, [(None, 0.16, 2.3), (99.5, 0.16, 2.3)], 'concrete'))); self.assertEqual(len(check.supports(m, T, [30.0])), 0)
        q = check.supports(m, T, [22.0]); self.assertEqual(len(q), 1); self.assertTrue(abs(sum(q[0]) / 2 - 22.13) < 0.06, q)

    def test_the_check_names_what_is_wrong_with_a_bridge(self):
        import check
        class mod: OFF_LINE = {'9FC3B7C5': ''}
        l = dict(id='grandfey-viadukt', unsurveyed='a bridge'); res = dict(deck=dict(most=0.07), supports=dict(model=[[2, 3], [10, 12], [14, 15], [25, 27]], given=[11.0, 40.0]))
        with tempfile.TemporaryDirectory() as d: bad = ' | '.join(check.verdict(res, mod, l, Path(d)))
        for t in ('deck: up to 0.07', 'OFF_LINE 9FC3B7C5 has no reason', 'no support in the model at 40.0', 'stands on the land 25.0 – 27.0'): self.assertIn(t, bad)
        self.assertEqual(bad.count('stands on the land'), 1)       # (not the end at 2 – 3 nor the arch's foot at 14 – 15)

    def test_a_track_lies_in_the_road_that_carries_it(self):
        import check
        low = Line(((0, 0, 99.2), (60, 6, 101.0)))
        def f(m, b): m.ways.append(('tram', 2.0, (True, True), low)); m.flat = {1: 0}; m.l = dict(bridge=dict(pieces=['0', '1'])); m.deck(b, 4, 4, 1)
        m, T = built(f, kind='road', width=6.0); self.assertLess(check.deck(m, T, off=('1',))['most'], 0.05); self.assertGreater(check.deck(m, T)['most'], 0.3)

    def test_wires_and_vehicles_are_no_part_of_a_bridge(self):
        import check
        m = bridge(points=((0, 0, 100.0), (60, 0, 100.0)), kind='road', width=6.0); column = [(20, 3.5, 100 + h) for h in np.arange(0.5, 7, 0.4)]; wire = [(x, 0.5, 106.0) for x in np.arange(5, 15, 0.5)]; arch = [(x, 0.5, 97.0) for x in np.arange(30, 40, 0.5)]
        P = np.array(column + wire + arch); k = check.overhead(m, P); self.assertEqual(k.tolist(), [False] * len(column) + [True] * len(wire) + [False] * len(arch))
        self.assertIn('wires', check.passing(m, np.array([10, 0.5, 106.0]), P, wires=True)); self.assertIsNone(check.passing(m, np.array([10, 0.5, 106.0]), P)); self.assertIsNone(check.passing(m, np.array([20, 3.5, 106.9]), P, wires=True)); self.assertIn('drove', check.passing(m, np.array([30, 1.0, 102.0]), P))

    def test_pieces_that_go_on_into_each_other_make_one_line(self):
        import kit.bridge as kb
        from unittest import mock
        q = [('A', 'road', 6.0, (True, True), np.array([(0, 0, 100.0), (30, 0, 100.0)])), ('B', 'road', 6.0, (True, True), np.array([(30, 0, 100.0), (60, 5, 101.0)]))]
        with tempfile.TemporaryDirectory() as d:
            np.savez(Path(d) / 'ground.npz', z=np.full((40, 80), LAND), x0=-5.0, y0=-10.0, step=1.0)
            with mock.patch.object(kb.fr, 'landmark', return_value={}), mock.patch.object(kb.fr, 'folder', return_value=Path(d)), mock.patch.object(kb, 'pieces', return_value=q): m = Bridge('x', '0+1'); one = Bridge('x')
        self.assertAlmostEqual(m.line.length, 30 + float(np.hypot(30, 5)), places=3); self.assertAlmostEqual(m.z(m.line.length), 101.0); self.assertAlmostEqual(one.line.length, 30.0); self.assertAlmostEqual(m.s1, m.line.length, places=3)

    def test_only_faces_over_the_ground_count_as_seen_from_behind(self):
        import make
        x = 30.0; land = np.array([[[-x, -x, 0], [x, -x, 0], [x, x, 0]], [[-x, -x, 0], [x, x, 0], [-x, x, 0]]]); b = build.Builder(0); b.box(-2, -2, -3, 2, 2, 8, 'concrete', bottom=False); from kit import slm; L = slm.level(b)
        self.assertGreater(make.inside_out(L, -20.0)[0], 0.5); self.assertLess(make.inside_out(L, -20.0, land=land)[0], 0.01)


if __name__ == '__main__': unittest.main()
