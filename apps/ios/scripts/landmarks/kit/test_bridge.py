"""python -m unittest kit.test_bridge (from apps/ios/scripts/landmarks): a bridge's deck lies on the survey's line, its parts look outwards, and the check finds what stands on the land."""

import tempfile, unittest
from pathlib import Path
import numpy as np
from kit import build
from kit.bridge import PAST, Bridge, Line
from kit.materials import MATERIALS
from kit.test_kit import open_edges, volume

LAND = 80.0


def bridge(points=((0, 0, 100.0), (30, 0, 100.6), (60, 6, 101.8)), kind='rail', width=3.0):
    """A bridge over level land, without measured data."""
    m = Bridge.__new__(Bridge)
    m.line = Line(points)
    m.ways = [(kind, width, (True, True), m.line)]
    m.flat = {}
    m.s0, m.s1 = -PAST, m.line.length + PAST
    m.land = lambda x, y: np.full(np.shape(x), LAND) if np.ndim(x) else LAND
    m.l = dict(bridge=dict(pieces=['0']))
    return m


def built(f, lod=0, **k):
    m = bridge(**k)
    b = build.Builder(lod)
    f(m, b)
    return m, b.triangles()[0].astype(float)


def normals(T):
    n = np.cross(T[:, 1] - T[:, 0], T[:, 2] - T[:, 0])
    return n / np.linalg.norm(n, axis=1)[:, None]


class Bridges(unittest.TestCase):
    def test_the_deck_lies_on_the_surveys_line(self):
        import check

        for lod in (0, 1, 2):
            for kind, width in (('rail', 3.0), ('road', 6.0), ('path', 2.0)):
                with self.subTest(lod=lod, kind=kind):
                    m, T = built(lambda m, b: m.deck(b, 4, 4, 1, kerb=(0.3, 0.3)), lod, kind=kind, width=width)
                    self.assertLess(check.deck(m, T)['most'], 0.05)
                    self.assertGreater(volume(T), 0)
        m, T = built(lambda m, b: m.deck(b, 4, 4, 1))
        self.assertGreater(check.deck(m, T + [0, 0, 0.2])['most'], 0.15)

    def test_walls_over_arches_look_outwards(self):
        straight = ((0, 0, 100.0), (60, 0, 100.0))
        _, T = built(
            lambda m, b: m.arcade(
                b, [(5, 25, 85, 95), (30, 50, 85, 95)], 2, 53, 2, 2, lambda s: 98, 'rubble', ends=True
            ),
            points=straight,
        )
        n = normals(T)
        c = T.mean(1)
        side = np.abs(n[:, 1]) > 0.9
        self.assertTrue((n[side, 1] * c[side, 1] > 0).all())
        arch = ~side & (c[:, 2] > 85.1) & (np.abs(n[:, 0]) < 0.99)
        mid = np.where(c[:, 0] < 27.5, 15, 40)
        self.assertTrue(arch.any())
        self.assertTrue(
            (n[arch, 0] * (mid[arch] - c[arch, 0]) + n[arch, 2] * (85 - c[arch, 2]) > 0).all()
        )  # the undersides look into the openings

    def test_a_dam_goes_down_into_a_dip_at_every_level(self):
        for lod in (0, 1, 2):
            m = bridge(points=((0, 0, 100.0), (60, 0, 100.0)))
            land = lambda x, y: 95.0 - 10 * np.exp(-(((np.asarray(x) - 27) / 6) ** 2))
            m.land = lambda x, y: land(x, y) if np.ndim(x) else float(land(x, y))
            b = build.Builder(lod)
            m.dam(b, 0, 60, 3, 3, lambda s: 99.0, 'rubble')
            T = b.triangles()[0].astype(float)
            V = T.reshape(-1, 3)
            foot = V[V[:, 2] < 98.5]
            x = np.linspace(0.5, 59.5, 60)
            k = np.argsort(foot[:, 0])
            self.assertTrue((np.interp(x, foot[k, 0], foot[k, 2]) < land(x, 0) - 0.5).all(), lod)

    def test_legs_and_ribs_are_closed_bodies(self):
        for name, f in (
            (
                'shaft',
                lambda m, b: m.shaft(
                    b, [(79, 10, 14, -3, 3), (90, 10.5, 13, -2, 2), (98, 10.5, 12, -2, 2)], 'concrete', bottom=True
                ),
            ),
            ('tower', lambda m, b: m.tower(b, 12, [(79, 4, 6), (98, 3, 5)], 'concrete', bottom=True)),
            (
                'rib',
                lambda m, b: m.rib(
                    b,
                    [(10, 85), (20, 95), (30, 85)],
                    [(11, 85), (20, 94), (29, 85)],
                    lambda z: -2 - (95 - z) * 0.1,
                    2,
                    'concrete',
                ),
            ),
        ):
            with self.subTest(name):
                _, T = built(f)
                self.assertEqual(open_edges(T), 0)
                self.assertGreater(volume(T), 1)

    def test_a_haunched_girder_is_flat_between_its_corners(self):
        q = Bridge.arc(10, 30, 95, 98, 8, 4.0)
        self.assertEqual(q[0], (10, 95))
        self.assertAlmostEqual(q[-1][0], 30)
        self.assertAlmostEqual(q[-1][1], 95)
        self.assertTrue(all(a[0] <= c[0] for a, c in zip(q, q[1:])))
        self.assertEqual([round(s, 6) for s, z in q if abs(z - 98) < 1e-9], [14, 26])

    def test_what_stands_on_the_land_is_found(self):
        import check

        def f(m, b):
            m.deck(b, 3, 3, 1)
            m.pier(b, 15, 99, 2, 5, 'rubble')
            m.shaft(b, [(None, 40, 43, -2, 2), (99, 41, 43, -2, 2)], 'rubble')

        m, T = built(f)
        q = check.supports(m, T)
        self.assertEqual(len(q), 2)
        self.assertTrue(q[0][0] < 15 < q[0][1] and q[1][0] < 41.5 < q[1][1], q)

    def test_a_thin_wall_is_found_where_one_is_said_to_stand(self):
        import check

        def cutwater(m, b):
            m.deck(b, 3, 3, 1)
            m.tower(b, 20.0, [(None, 2.4, 5.9), (99.5, 2.4, 5.9)], 'concrete')
            [m.tower(b, 20.0, [(None, 2.6, 2.0), (97.0, 2.6, 2.0)], 'concrete', o=e * 3.9) for e in (-1, 1)]

        m, T = built(cutwater)
        q = check.supports(m, T, [20.0])
        self.assertEqual(len(q), 1)
        self.assertTrue(
            q[0][0] < 20 < q[0][1], q
        )  # (its cutwaters begin inside the pier: from in there one first meets their backs)
        m, T = built(
            lambda m, b: (m.deck(b, 3, 3, 1), m.tower(b, 22.13, [(None, 0.16, 2.3), (99.5, 0.16, 2.3)], 'concrete'))
        )
        self.assertEqual(len(check.supports(m, T, [30.0])), 0)
        q = check.supports(m, T, [22.0])
        self.assertEqual(len(q), 1)
        self.assertTrue(abs(sum(q[0]) / 2 - 22.13) < 0.06, q)

    def test_an_end_that_lies_on_the_ground_is_a_support(self):
        import check

        low = dict(points=((0, 0, 81.0), (30, 0, 95.0), (60, 6, 81.2)))
        block = lambda foot: (
            lambda m, b: (
                m.deck(b, 1, 1, 0.2),
                m.shaft(b, [(foot, -1.5, 0.5, -1, 1), (80.95, -1.5, 0.5, -1, 1)], 'concrete'),
            )
        )
        for foot, n in ((None, 1), (80.2, 0)):
            m, T = built(block(foot), **low)
            self.assertEqual(len(check.supports(m, T, [0.0])), n, foot)  # (its block has to reach into the ground)

    def test_the_check_names_what_is_wrong_with_a_bridge(self):
        import check

        class mod:
            OFF_LINE = {
                '9FC3B7C5': (None, ''),
                'DEE0E08F': (0.17, 'the road over its tracks'),
                '8316CE16': (1.2, 'stairs'),
            }

        l = dict(id='grandfey-viadukt', unsurveyed='a bridge')
        res = dict(
            low=43.4,
            deck=dict(most=0.07),
            off={'DEE0E08F': dict(most=0.21), '8316CE16': dict(most=1.1)},
            supports=dict(model=[[2, 3], [10, 12], [14, 15], [25, 27]], given=[11.0, 40.0]),
        )
        with tempfile.TemporaryDirectory() as d:
            bad = ' | '.join(check.verdict(res, mod, l, Path(d)))
        for t in (
            'goes down 43.4 m below its `foot`',
            'deck: up to 0.07',
            'OFF_LINE 9FC3B7C5 has no reason',
            'up to 0.21 m off the line of DEE0E08F, at most 0.17',
            'no support in the model at 40.0',
            'stands on the land 25.0 – 27.0',
        ):
            self.assertIn(t, bad)
        self.assertEqual(bad.count('stands on the land'), 1)  # (not the end at 2 – 3 nor the arch's foot at 14 – 15)

    def test_a_track_lies_in_the_road_that_carries_it(self):
        import check

        low = Line(((0, 0, 99.2), (60, 6, 101.0)))

        def f(m, b):
            m.ways.append(('tram', 2.0, (True, True), low))
            m.flat = {1: 0}
            m.l = dict(bridge=dict(pieces=['0', '1']))
            m.deck(b, 4, 4, 1)

        m, T = built(f, kind='road', width=6.0)
        self.assertLess(check.deck(m, T, off=('1',))['most'], 0.05)
        self.assertGreater(check.deck(m, T)['most'], 0.3)

    def test_wires_and_vehicles_are_no_part_of_a_bridge(self):
        import check

        m = bridge(points=((0, 0, 100.0), (60, 0, 100.0)), kind='road', width=6.0)
        column = [(20, 3.5, 100 + h) for h in np.arange(0.5, 7, 0.4)]
        wire = [(x, 0.5, 106.0) for x in np.arange(5, 15, 0.5)]
        arch = [(x, 0.5, 97.0) for x in np.arange(30, 40, 0.5)]
        P = np.array(column + wire + arch)
        k = check.overhead(m, P)
        self.assertEqual(k.tolist(), [False] * len(column) + [True] * len(wire) + [False] * len(arch))
        self.assertIn('wires', check.passing(m, np.array([10, 0.5, 106.0]), P, wires=True))
        self.assertIsNone(check.passing(m, np.array([10, 0.5, 106.0]), P))
        self.assertIsNone(check.passing(m, np.array([20, 3.5, 106.9]), P, wires=True))
        self.assertIn('drove', check.passing(m, np.array([30, 1.0, 102.0]), P))

    def test_pieces_that_go_on_into_each_other_make_one_line(self):
        import kit.bridge as kb
        from unittest import mock

        q = [
            ('A', 'road', 6.0, (True, True), np.array([(0, 0, 100.0), (30, 0, 100.0)])),
            ('B', 'road', 6.0, (True, True), np.array([(30, 0, 100.0), (60, 5, 101.0)])),
        ]
        with tempfile.TemporaryDirectory() as d:
            np.savez(Path(d) / 'ground.npz', z=np.full((40, 80), LAND), x0=-5.0, y0=-10.0, step=1.0)
            with (
                mock.patch.object(kb.fr, 'landmark', return_value={}),
                mock.patch.object(kb.fr, 'folder', return_value=Path(d)),
                mock.patch.object(kb, 'pieces', return_value=q),
            ):
                m = Bridge('x', '0+1')
                one = Bridge('x')
        self.assertAlmostEqual(m.line.length, 30 + float(np.hypot(30, 5)), places=3)
        self.assertAlmostEqual(m.z(m.line.length), 101.0)
        self.assertAlmostEqual(one.line.length, 30.0)
        self.assertAlmostEqual(m.s1, m.line.length + PAST, places=3)

    def test_places_stay_where_they_were_measured_when_the_line_is_drawn_anew(self):
        import kit.bridge as kb
        from unittest import mock

        # Measured along the first line; in the next file it runs the other way round, begins 2 m further out and ends 1 m earlier, 0.4 m further to the side and 0.3 m higher.
        old, new = (
            np.array([(0, 0, 100.0), (30, 0, 100.6), (60, 0, 100.0)]),
            np.array([(59, 0.4, 100.32), (30, 0.4, 100.9), (-2, 0.4, 100.26)]),
        )
        q = [('A', 'road', 6.0, (True, False), new)]
        F = kb.fr.Frame(8.0, 47.0)
        with tempfile.TemporaryDirectory() as d:
            np.savez(Path(d) / 'ground.npz', z=np.full((40, 90), LAND), x0=-10.0, y0=-20.0, step=1.0)
            with (
                mock.patch.object(kb.fr, 'landmark', return_value={}),
                mock.patch.object(kb.fr, 'frame', return_value=F),
                mock.patch.object(kb.fr, 'folder', return_value=Path(d)),
                mock.patch.object(kb, 'pieces', return_value=q),
                mock.patch.dict(kb.AXES, {'x': np.stack(F.to_lonlat(old[:, 0], old[:, 1]), 1).tolist()}),
            ):
                m = Bridge('x')
        for s in (0.0, 12.5, 30.0, 59.0):
            np.testing.assert_allclose(m.line.P(s, 1.0, 0)[:2], (s, -1.0), atol=1e-3)
            self.assertAlmostEqual(m.z(s), float(np.interp(s, new[::-1, 0], new[::-1, 2])), places=3)
        self.assertAlmostEqual(m.s0, -2.0, places=3)
        self.assertAlmostEqual(m.s1, 59.02, places=3)
        self.assertAlmostEqual(m.ways[0][3].cross(*m.line.at(20.0))[0], -0.4, places=3)
        np.testing.assert_allclose(m.ends(0), (m.s0, m.s1), atol=1e-6)

    def test_a_line_measured_long_ago_takes_the_height_of_the_way_that_reaches_there(self):
        from kit.bridge import measured

        # Two pieces that go on into each other at 30 m, the second much steeper: gone on straight beyond its end it would come nearer to the axis than the first.
        a, c = Line([(0, 0.3, 100.0), (30, 0.3, 100.6)]), Line([(30, 0.3, 100.6), (60, 0, 104.6)])
        q = measured(np.array([(0, 0.0), (30, 0), (60, 0)]), [a, c])
        for s, z in ((0, 100.0), (15, 100.3), (29, 100.58), (45, 102.6), (60, 104.6)):
            self.assertAlmostEqual(q.z(s), z, places=2, msg=str(s))
        # Ways side by side: that of the nearest, and between them the mean.
        a, c = Line([(0, 1.0, 100.0), (60, 1.0, 100.0)]), Line([(0, -4.0, 101.0), (60, -4.0, 101.0)])
        xy = np.array([(0, 0.0), (60, 0)])
        self.assertAlmostEqual(measured(xy, [a, c]).z(30), 100.0)
        self.assertAlmostEqual(measured(xy, [a, c], mean=True).z(30), 100.5)

    def test_a_measured_line_keeps_its_bends_where_todays_way_is_shorter(self):
        from kit.bridge import measured

        t = np.linspace(0, 1, 9)
        xy = np.stack([60 * np.sin(t), 60 * (1 - np.cos(t))], 1)
        own = Line(np.c_[xy, 0 * t])
        way = Line(np.c_[xy, 100 + own.s / 50][2:7])
        q = measured(xy, [way])
        self.assertAlmostEqual(q.length, own.length, places=6)
        self.assertAlmostEqual(float(q.s[0]), 0.0)
        for s in own.s:
            np.testing.assert_allclose(q.at(float(s))[0], own.at(float(s))[0], atol=1e-6)
        for s, z in ((0.0, way.p[0, 2]), (float(own.s[4]), 100 + own.s[4] / 50), (own.length, way.p[-1, 2])):
            self.assertAlmostEqual(q.z(s), z, places=2)

    def test_places_along_another_way_stay_too(self):
        import kit.bridge as kb
        from unittest import mock

        F = kb.fr.Frame(8.0, 47.0)
        walk = np.array([(58, 5, 98.0), (3, 5, 97.0)])
        q = [
            ('A', 'road', 6.0, (True, True), np.array([(0, 0, 100.0), (60, 0, 100.0)])),
            ('B', 'path', 2.0, (False, False), walk),
        ]
        pin = {'x/1': np.stack(F.to_lonlat(np.array([0.0, 60.0]), np.array([5.0, 5.0])), 1).tolist()}
        with tempfile.TemporaryDirectory() as d:
            np.savez(Path(d) / 'ground.npz', z=np.full((40, 90), LAND), x0=-10.0, y0=-20.0, step=1.0)
            with (
                mock.patch.object(kb.fr, 'landmark', return_value=dict(id='x')),
                mock.patch.object(kb.fr, 'frame', return_value=F),
                mock.patch.object(kb.fr, 'folder', return_value=Path(d)),
                mock.patch.object(kb, 'pieces', return_value=q),
                mock.patch.dict(kb.AXES, pin),
            ):
                m = Bridge('x')
                own = m.along(1, at=-20.0)
        self.assertAlmostEqual(own.s0, 3 - 20.0, places=2)
        self.assertAlmostEqual(own.s1, 58 - 20.0, places=2)
        np.testing.assert_allclose(own.line.P(10.0, 0, 0)[:2], (30, 5), atol=1e-3)
        self.assertAlmostEqual(own.z(10.0), 97 + 27 / 55, places=2)

    def test_a_free_end_comes_to_the_land(self):
        import check
        from unittest import mock
        import kit.bridge as kb

        q = [
            ('A', 'path', 2.0, (False, True), np.array([(0, 0, LAND + 1.0), (30, 0, LAND + 1.4), (60, 0, LAND + 1.0)]))
        ]
        with tempfile.TemporaryDirectory() as d:
            np.savez(Path(d) / 'ground.npz', z=np.full((40, 90), LAND), x0=-10.0, y0=-20.0, step=1.0)
            with (
                mock.patch.object(kb.fr, 'landmark', return_value=dict(bridge=dict(pieces=['A']))),
                mock.patch.object(kb.fr, 'folder', return_value=Path(d)),
                mock.patch.object(kb, 'pieces', return_value=q),
            ):
                m = Bridge('x')
        self.assertAlmostEqual(m.z(0), LAND + 0.06)  # (as the app: a little over it)
        self.assertAlmostEqual(m.z(13.5), LAND + 1 + 0.4 * 13.5 / 30, places=2)
        self.assertLess(m.z(9.5), LAND + 1 + 0.4 * 9.5 / 30 - 0.03)  # (0.94 m over 13 m)
        self.assertAlmostEqual(m.z(60), LAND + 1.0)
        self.assertAlmostEqual(m.s0, 0.0)
        self.assertAlmostEqual(m.s1, 60.02, places=3)
        b = build.Builder(0)
        m.deck(b, 1.5, 1.5, 0.5)
        self.assertLess(check.deck(m, b.triangles()[0].astype(float))['most'], 0.05)

    def test_an_end_does_not_dip_where_the_land_falls_away_before_its_abutment(self):
        import kit.bridge as kb

        p = np.array([(0, 0, 100.0), (60, 0, 100.0)])
        land = lambda x, y: (
            99.9 if x < -1 else 98.0
        )  # (the road behind it lies 10 cm lower, the ground under the end 2 m)
        q = kb.eased(p, (False, True), land)
        self.assertAlmostEqual(q[0, 2], 99.96)
        self.assertAlmostEqual(q[-1, 2], 100.0)
        self.assertEqual(kb.ease(0.04), 9.0)
        self.assertEqual(kb.ease(-2.4), 24.0)
        q = kb.eased(p, (False, True), lambda x, y: 98.0)
        self.assertAlmostEqual(q[0, 2], 98.06)
        self.assertAlmostEqual(np.interp(24, q[:, 0], q[:, 2]), 100.0, places=3)

    def test_a_short_piece_keeps_its_stations_in_order(self):
        import kit.bridge as kb

        # (as the app: five new places at the end that comes down, none at the one another piece joins, none outside the piece)
        for n in (1.5, 5.0, 40.0):
            for ends in ((True, False), (False, True), (False, False)):
                p = np.array([(0, 0, 100.0), (n, 0, 100.0)])
                q = kb.eased(p, ends, lambda x, y: 99.0)
                self.assertTrue((np.diff(q[:, 0]) > 0.04).all(), (n, ends, q))
                self.assertEqual((q[0, 0], q[-1, 0]), (0, n))
                for k in (0, -1):
                    self.assertAlmostEqual(q[k, 2], 100.0 if ends[k] else 99.06)
        q = kb.eased(np.array([(0, 0, 100.0), (40, 0, 100.0)]), (True, False), lambda x, y: 99.0)
        np.testing.assert_allclose(
            q[:, 0], [0, 40 - 13.16, 40 - 0.8 * 13.16, 40 - 0.6 * 13.16, 40 - 0.4 * 13.16, 40 - 0.2 * 13.16, 40]
        )

    def test_the_foot_of_a_bridge_is_the_lowest_land_under_it(self):
        import make

        class t:
            height = staticmethod(lambda x, y: 50.0 - 0.5 * np.asarray(x))

        b = build.Builder(0)
        b.box(0, 0, 47, 4, 4, 70, 'concrete', bottom=True)
        b.box(40, 0, 27, 44, 4, 70, 'concrete', bottom=True)
        b.box(-10, 0, 70, 90, 4, 72, 'concrete', bottom=True)
        self.assertAlmostEqual(make.lowest(t, b.triangles()[0]), 5.0)

        class gorge:
            height = staticmethod(
                lambda x, y: np.where(np.abs(np.asarray(x) - 65) < 5, 10.0, 47.0)
            )  # (under the deck's middle, where it has no corner)

        self.assertAlmostEqual(make.lowest(gorge, b.triangles()[0]), 10.0)

    def test_rails_in_a_road_have_a_tone_of_their_own(self):
        for kind, tone in (('tram', 'rail-in-road'), ('narrow', 'rail')):
            b = build.Builder(0)
            bridge(kind=kind, width=2.0).deck(b, 4, 4, 1)
            self.assertEqual({MATERIALS[i].name for i in b.triangles()[2]} & {'rail', 'rail-in-road'}, {tone})

    def test_a_line_beside_the_bridge_has_no_jumps(self):
        a = np.linspace(0, 1, 15)
        m = bridge([(70 * np.sin(t), 70 * (1 - np.cos(t)), 100 + t) for t in a])
        q = m.aside(lambda s: 0.0)
        f = m.aside(lambda s: 3.0)
        for s in np.arange(0.05, m.line.length, 0.37):
            self.assertLess(np.hypot(*(q.line.at(s)[0] - m.line.at(s)[0])), 0.003)
            x, y, _ = f.line.P(s, 0, 0)
            u, o = m.line.to(np.array([x]), np.array([y]))
            self.assertAlmostEqual(float(u[0]), s, delta=0.12)
            self.assertAlmostEqual(float(o[0]), 3.0, delta=0.02)
            v, o = f.line.to(np.array([x]), np.array([y]))
            self.assertAlmostEqual(float(v[0]), s, places=3)
            self.assertAlmostEqual(float(o[0]), 0, places=3)
        e = 1e-6
        for s in f.line.s[1:-1]:
            self.assertLess(np.hypot(*(f.line.at(s + e)[0] - f.line.at(s - e)[0])), 1e-4)

    def test_a_way_may_lie_at_the_height_of_one_that_is_not_drawn(self):
        import check

        def f(m, b):
            m.ways.append(('road', 6.0, (True, True), Line(((0, 0, 100.3), (60, 6, 102.1)))))
            m.flat = {0: 1}
            m.l = dict(bridge=dict(pieces=['0', '1']))
            m.deck(b, 4, 4, 1, only=(0,))

        m, T = built(f, kind='tram', width=2.0)
        self.assertLess(check.deck(m, T, off=('0',))['most'], 0.05)

    def test_a_deck_too_high_by_its_own_thickness_is_found(self):
        import check

        m, T = built(lambda m, b: m.deck(b, 4, 4, 0.8))
        self.assertLess(check.deck(m, T)['most'], 0.05)
        for up in (0.8, 0.5, -0.8):
            self.assertAlmostEqual(check.deck(m, T + [0, 0, up])['most'], abs(up), delta=0.03)

    def test_a_deck_goes_on_a_little_where_another_piece_begins(self):
        import check

        m, T = built(lambda m, b: m.deck(b, 4, 4, 1, s0=0, s1=m.line.length))
        self.assertGreater(check.deck(m, T)['most'], 1)
        m.ways[0] = (*m.ways[0][:2], (False, False), m.line)
        self.assertLess(check.deck(m, T)['most'], 0.05)

    def test_a_pier_that_hangs_over_the_land_is_no_support(self):
        import check

        for foot, n in ((78.0, 2), (82.0, 0)):
            m, T = built(
                lambda m, b: (
                    m.deck(b, 3, 3, 1),
                    m.tower(b, 15, [(foot, 2, 5), (99, 2, 5)], 'rubble', bottom=True),
                    m.tower(b, 40, [(foot, 0.16, 5), (99.5, 0.16, 5)], 'rubble', bottom=True),
                )
            )
            self.assertEqual(len(check.supports(m, T, [15.0, 40.0])), n, foot)

        def arch(m, b):
            m.deck(b, 3, 3, 1)
            m.rib(
                b,
                [(10, 79), (14, 87), (30, 96), (46, 87), (50, 79)],
                [(11.5, 79), (15, 86), (30, 95), (45, 86), (48.5, 79)],
                -2,
                2,
                'concrete',
            )

        m, T = built(arch)
        self.assertEqual(len(check.supports(m, T)), 2)

    def test_a_pier_in_low_water_is_a_support(self):
        import check

        # The deck lies 3.6 m over the water, its flat arches 1.8 m: 3 m over the water one would look above them.
        low = ((0, 0, LAND + 3.6), (60, 0, LAND + 3.6))
        f = lambda m, b: (
            m.deck(b, 3, 3, 0.8),
            m.tower(b, 20, [(None, 2.5, 6), (LAND + 2.9, 2.5, 6)], 'rubble'),
            m.tower(b, 42, [(None, 2.5, 6), (LAND + 2.9, 2.5, 6)], 'rubble'),
        )
        m, T = built(f, points=low)
        q = check.supports(m, T, [20.0])
        self.assertEqual(len(q), 2, q)
        self.assertTrue(q[0][0] < 20 < q[0][1] and q[1][0] < 42 < q[1][1], q)

    def test_a_bridge_made_without_the_kit_is_compared_with_its_lines_too(self):
        import check
        import kit.bridge as kb
        from unittest import mock

        q = [
            ('A', 'rail', 3.0, (False, True), np.array([(0, 0, 100.0), (60, 0, 101.0)])),
            ('B', 'path', 2.0, (False, False), np.array([(60, 0, 101.0), (71, 0, 101.0)])),
        ]
        T = built(lambda m, b: m.deck(b, 4, 4, 1), points=((0, 0, 100.0), (60, 0, 101.0), (71, 0, 101.0)))[1]
        with mock.patch.object(kb, 'pieces', return_value=q):
            m = check.plain(dict(id='x', replaces=['ID_AAAAAAAA-0', 'ID_BBBBBBBB-0']))
        self.assertEqual(m.l['bridge']['pieces'], ['AAAAAAAA', 'BBBBBBBB'])
        self.assertAlmostEqual(m.ways[0][3].length, 36, delta=0.01)
        self.assertAlmostEqual(m.ways[1][3].length, 1.0)
        self.assertAlmostEqual(float(m.ways[1][3].p[:, 0].mean()), 65.5, places=3)  # (of a short one its middle)
        self.assertLess(check.deck(m, T)['most'], 0.01)
        all_, own = check.decks(m, T + [0, 0, 0.1], {'BBBBBBBB': (0.2, 'a reason')})
        self.assertAlmostEqual(all_['most'], 0.1, places=2)
        self.assertAlmostEqual(own['BBBBBBBB']['most'], 0.1, places=2)
        self.assertEqual(check.decks(m, T, {'AAAAAAAA': (None, 'x'), 'BBBBBBBB': (None, 'x')})[0]['places'], 0)

    def test_only_faces_over_the_ground_count_as_seen_from_behind(self):
        import make

        x = 30.0
        land = np.array([[[-x, -x, 0], [x, -x, 0], [x, x, 0]], [[-x, -x, 0], [x, x, 0], [-x, x, 0]]])
        b = build.Builder(0)
        b.box(-2, -2, -3, 2, 2, 8, 'concrete', bottom=False)
        from kit import slm

        L = slm.level(b)
        self.assertGreater(make.inside_out(L, -20.0)[0], 0.5)
        self.assertLess(make.inside_out(L, -20.0, land=land)[0], 0.01)
        # On a slope one stands as high as the land is there, not in it: an underside turned the wrong way is seen from the lower side.
        slope = land * [1, 1, 0] + [0, 0, 1] * (land[..., :1] * 0.6 + 40)
        b = build.Builder(0)
        b.box(-4, -2, 48, 4, 2, 49, 'concrete', bottom=False)
        L = slm.level(b)
        found = make.inside_out(L, 20.0, land=slope)[1]
        self.assertTrue(any(r[4] not in ('up',) and r[0] > 0.05 for r in found), found)
        b = build.Builder(0)
        b.box(-4, -2, 48, 4, 2, 49, 'concrete', bottom=True)
        self.assertLess(make.inside_out(slm.level(b), 20.0, land=slope)[0], 0.01)

    def test_who_stands_in_a_wall_is_asked_of_the_whole_model(self):
        # The land goes on inside a dam, nobody stands there. Its top is hidden by the deck, and beyond it a thin body's back in a pier: both are taken away, and counted without them a look out of the dam would come from outside.
        import make

        turn = np.array([[np.cos(0.7), np.sin(0.7), 0], [-np.sin(0.7), np.cos(0.7), 0], [0, 0, 1]])
        land = np.array([[(-7, -10, 2), (1, -10, 2), (1, 10, 2)], [(-7, -10, 2), (1, 10, 2), (-7, 10, 2)]]) @ turn
        b = build.Builder(0)
        b.box(-6, -9, 0, 0, 9, 6, 'concrete', bottom=False)
        b.box(-6, -9, 5.9, 0, 9, 6.5, 'concrete', bottom=True)
        b.box(2, -9, 0, 6, 9, 6, 'concrete', bottom=True)
        b.box(1.9, -9, 1, 2.3, 9, 6, 'concrete', bottom=True)
        T, _, M, _, Q = b.triangles()
        hidden = (T[..., 2] == 6).all(1) & (T[..., 0].max(1) < 1) | (np.abs(T[..., 0] - 2.3) < 0.01).all(1)
        self.assertEqual(hidden.sum(), 4)
        W = T.astype(float) @ turn
        L = dict(tris=W[~hidden], mat=M[~hidden], part=Q[~hidden])
        self.assertGreater(make.inside_out(L, 0.0, step=0.1, land=land)[0], 0.1)
        self.assertLess(make.inside_out({**L, 'whole': W}, 0.0, step=0.1, land=land)[0], 0.01)

    def test_a_slit_is_not_taken_for_a_hole(self):
        # On a long bridge the rays are 30 cm apart: one that falls into a slit of 3 cm must not count for 30, and a real hole stays one.
        import make
        from kit import slm

        x = 40.0
        land = np.array([[[-x, -x, 0], [x, -x, 0], [x, x, 0]], [[-x, -x, 0], [x, x, 0], [-x, x, 0]]])

        def worst(gap):
            b = build.Builder(0)
            y = 2.0
            g = gap / 2
            for q in (
                [(-2, -y, 9), (2, -y, 9), (2, -g, 9), (-2, -g, 9)],
                [(-2, g, 9), (2, g, 9), (2, y, 9), (-2, y, 9)],
                [(-2, -y, 5), (-2, y, 5), (2, y, 5), (2, -y, 5)],
                [(-2, -y, 5), (2, -y, 5), (2, -y, 9), (-2, -y, 9)],
                [(2, -y, 5), (2, y, 5), (2, y, 9), (2, -y, 9)],
                [(2, y, 5), (-2, y, 5), (-2, y, 9), (2, y, 9)],
                [(-2, y, 5), (-2, -y, 5), (-2, -y, 9), (-2, y, 9)],
            ):
                b.face(q, 'concrete')
            return max([r[5] for r in make.inside_out(slm.level(b), -20.0, step=0.3, land=land)[1]] or [0])

        self.assertLess(worst(0.03), 0.16)
        self.assertGreater(worst(0.4), 0.8)

    def test_what_goes_on_begins_where_the_whole_deck_ends(self):
        # At the Kirchenfeldbrücke two ends are cut off slantwise: beyond the deck's corner there would be a hole. And what goes on lies on the deck's end, never under it: the end's cut would show as a hair.
        import kit.bridge as kb
        from kit import ends, frame as fr

        l = fr.landmark('kirchenfeldbruecke')
        deck, own = ends.Deck(l['id']), {p[0]: Line(p[4]) for p in kb.pieces({**l, 'bridge': {'pieces': ends.own(l)}})}
        rows = ends.ends(l)
        self.assertEqual(len(rows), 6)
        for r in rows:
            line = own[r['piece']]
            s = line.length * r['end']
            d = line.way(s) * (1 if r['end'] else -1)
            (left, right), on, up = r['deck'], r.get('on', 0), r.get('rise', [0] * 5)[2]
            high = lambda x, back=0.02: deck.at(
                line.at(s)[0] + d * (on - back) + np.multiply.outer(x, [d[1], -d[0]]), line.z(s) + up, 0.6
            )[0]
            with self.subTest(piece=r['piece'], end=r['end']):
                self.assertGreaterEqual(on, -0.5)
                self.assertLess(np.nanmedian(high(np.arange(-2, 3) * 0.1)), 0.001, 'under the deck')
                for x in (np.array([0.2, 0.4]) - left, right - np.array([0.2, 0.4])):
                    self.assertTrue(np.isfinite(high(x, 0.4)).any(), 'its corner lies behind the deck')
                if (r['piece'], r['end']) == ('F99F2593', 0):
                    self.assertTrue(
                        np.isfinite(high(np.arange(0.1 - left, right - 0.05, 0.1))).all(), 'not in its whole width'
                    )

    def test_rails_in_a_road_go_on_for_themselves(self):
        # Behind a bridge the road's strip lies over the rails the ground's picture has. Without a row of their own the tram's end there sooner than that, and lie lower than the road: two gaps in them.
        import json
        import kit.bridge as kb
        from kit import ends, frame as fr

        list_ = {l['id']: l for l in json.loads((fr.OUT / 'landmarks.json').read_text())['landmarks']}
        seen = 0
        for l in fr.landmarks():
            if l['id'] not in list_ or not ends.own(l):
                continue
            has = {(r['piece'], r['end']) for r in list_[l['id']].get('ends', [])}
            for id, kind, _, joined, _ in kb.pieces({**l, 'bridge': {'pieces': ends.own(l)}}):
                for e in (0, 1):
                    if kind == 'tram' and not joined[e]:
                        seen += 1
                        self.assertIn((id, e), has, l['id'])
        self.assertGreater(seen, 10)

    def test_a_way_is_painted_up_to_the_end_of_its_deck(self):
        # The app's own picture of a road or a track begins there: on a bare deck it would be a dark rectangle.
        import json
        from kit import ends, frame as fr
        import kit.bridge as kb

        bare = {('polybahn', '5E009CBC'), ('quaibruecke', 'AF011092')}
        found = set()
        for l in (l for l in json.loads((fr.OUT / 'landmarks.json').read_text())['landmarks'] if l.get('ends')):
            own = {p[0]: p for p in kb.pieces({**fr.landmark(l['id']), 'bridge': {'pieces': ends.own(l)}})}
            deck = ends.Deck(l['id'])
            for r in l['ends']:
                _, kind, _, _, p = own[r['piece']]
                line = Line(p)
                if kind in ('path', 'stairs') or (l['id'], r['end']) == ('spreuerbruecke', 1):
                    continue  # (under its roof that one is dark up to the museum's wall, where no road goes on)
                for back in (6, 3, 1):
                    s = min(back, line.length / 2) - min(0, r.get('on', 0))
                    s = line.length - s if r['end'] else s
                    w = line.way(s)
                    up = r.get('rise', [0] * 5)[2]
                    _, way = deck.at(
                        line.at(s)[0] + np.multiply.outer(np.arange(-15, 16) * 0.1, [w[1], -w[0]]), line.z(s) + up, 1.0
                    )
                    if (way > 0).mean() < 0.6:
                        found.add((l['id'], r['piece']))
        self.assertEqual(found, bare)


if __name__ == '__main__':
    unittest.main()
