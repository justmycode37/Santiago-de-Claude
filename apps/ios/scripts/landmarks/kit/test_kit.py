"""python -m unittest kit.test_kit (from apps/ios/scripts/landmarks): roofs close, solids look outwards, a file reads back as it was written."""

import io, json, sys, tempfile, unittest, urllib.error
from unittest import mock
from pathlib import Path
import numpy as np
from shapely.geometry import Polygon
from kit import build, frame, materials, slm

BLOCK, ELL = [(-15, 0), (15, 0), (15, 17), (-15, 17)], [(0, 0), (30, 0), (30, 10), (12, 10), (12, 28), (0, 28)]


def volume(T):
    return float(np.einsum('ij,ij->i', T[:, 0], np.cross(T[:, 1], T[:, 2])).sum() / 6)


def open_edges(T):
    """Edges that no second face shares the other way round."""
    v = np.unique(np.round(T.reshape(-1, 3) * 500).astype(int), axis=0, return_inverse=True)[1].reshape(-1, 3)
    n = {}
    for t in v:
        for a, b in ((t[0], t[1]), (t[1], t[2]), (t[2], t[0])):
            n[(a, b)] = n.get((a, b), 0) + 1
            n[(b, a)] = n.get((b, a), 0) - 1
    return sum(abs(q) for q in n.values()) // 2


class Kit(unittest.TestCase):
    def test_roofs(self):
        for p, pitches in (
            (BLOCK, (30, [90, 20, 90, 20], [20, 90, 20, 90], [27, 90, 27, 27], [90, 30, 30, 30], [70, 25, 70, 25])),
            (ELL, (35, [90, 35, 35, 35, 90, 35], [35, 90, 35, 35, 35, 35], [30, 30, 45, 45, 30, 30])),
        ):
            for q in pitches:
                with self.subTest(p=len(p), q=q):
                    faces, rest = build.skeleton(p, q)
                    self.assertFalse(rest)
                    qs = [q] * len(p) if isinstance(q, int) else q
                    self.assertAlmostEqual(
                        sum(Polygon([v[:2] for v in f]).area for f, k in zip(faces, qs) if k < 89 and len(f) > 2),
                        Polygon(p).area,
                        places=2,
                    )  # the slopes cover the plan, once
                    b = build.Builder(0)
                    b.roof(p, 100, q, 'tile')
                    b.flat(p, 100, 'tile', up=False)
                    T = b.triangles()[0].astype(float)
                    self.assertEqual(open_edges(T), 0)
                    self.assertGreater(volume(T), 0)

    def test_solids(self):
        b = build.Builder(0)
        for f in (
            lambda b: b.box(1, 2, 3, 4, 6, 8, 'plaster', bottom=True),
            lambda b: b.prism(ELL, 0, 5, 'plaster', bottom=True),
            lambda b: b.ball(0, 0, 9, 2, 'gold'),
            lambda b: b.hull([(0, 0, 0), (1, 0, 0), (0, 1, 0), (0, 0, 1), (1, 1, 2)], 'plaster'),
        ):
            b = build.Builder(0)
            f(b)
            T = b.triangles()[0].astype(float)
            self.assertEqual(open_edges(T), 0)
            self.assertGreater(volume(T), 0)

    def test_mirrored_solids_look_outwards_too(self):
        b = build.Builder(0)
        with b.at(5, 5, 0, turn=30, mirror=True):
            b.box(1, 2, 3, 4, 6, 8, 'plaster', bottom=True)
        self.assertAlmostEqual(volume(b.triangles()[0].astype(float)), 3 * 4 * 5, places=3)

    def test_no_drawn_lines(self):
        self.assertTrue(all(m.course == 0 for m in materials.MATERIALS))
        b = build.Builder(0)
        b.seam([(0, 0, 0), (0, 3, 0)], 0.12, 0.1, 'copper', lambda p: (0, 0, 1))
        self.assertEqual(len(b.parts), 0)

    def test_seams_look_away_from_the_surface(self):
        b = build.Builder(0)
        b.seam([(0, 0, 0), (0, 3, 0), (0, 6, 1)], 0.25, 0.1, 'copper', lambda p: (0, 0, 1))
        T = b.triangles()[0].astype(float)
        self.assertTrue((np.cross(T[:, 1] - T[:, 0], T[:, 2] - T[:, 0])[:, 2] > 0).all())

    def test_what_is_left_out_of_the_measuring(self):
        from check import ignored

        x, y, z = np.array([1.0, 1, 9]), np.array([1.0, 1, 1]), np.array([5.0, 50, 5])
        self.assertEqual(ignored((0, 0, 2, 2, 'a crane'), x, y, z)[0].tolist(), [True, True, False])
        self.assertEqual(
            ignored(([(0, 0), (3, 0), (0, 3)], 0, 10, 'mirrored'), x, y, z)[0].tolist(), [True, False, False]
        )
        self.assertEqual(ignored((0, 0, 2, 2), x, y, z)[1], '')

    def test_a_top_just_beside_a_long_edge(self):
        import check

        z = np.full((40, 40), 10.0)
        z[:, 20:26] = 12.0
        z[:, 26:] = np.nan  # (a parapet at the rim, nothing beyond it)
        for x, h in ((2.6, 12.0), (1.6, 12.0), (0.5, 10.0), (3.7, 0.0)):
            self.assertEqual(check.highest(z, 0, 0, 0.1, x, 2.0), h)

    def test_a_rail_too_thin_for_the_grid_is_a_top_all_along(self):
        import check

        rail = np.array([[(0, 0, 5), (40, 0, 9), (0, 0.05, 5)]], float)  # it rises from 5 to 9 m
        self.assertAlmostEqual(check.crest(rail, 20.0, 0.6), 7.0 + 0.1 * np.sqrt(0.8**2 - 0.6**2), delta=0.01)
        self.assertEqual(check.crest(rail, 20.0, 1.0), 0.0)
        self.assertEqual(check.crest(rail, 43.0, 0.0), 0.0)

    def test_file(self):
        def L(lod):
            b = build.Builder(lod)
            b.box(-3, -2, 500, 3, 2, 510, 'bern', top='slate')
            b.lathe(0, 0, [(1, 510), (0, 512)], 'copper')
            return slm.level(b)

        levels = [L(0), L(1), L(2)]
        with tempfile.TemporaryDirectory() as d:
            slm.write(
                Path(d) / 'a.slm',
                dict(id='a', lat=47, lon=8, replaces=['ID_A2011620-C2F2-43F3-9DF8-F7B318D23896']),
                levels,
                500.0,
            )
            r = slm.read(Path(d) / 'a.slm')
        for a, c in zip(levels, r['levels']):
            key = lambda T: np.sort(np.round(np.asarray(T, float).mean(1), 1).view('f8,f8,f8').ravel())
            self.assertEqual(len(a['tris']), len(c['tris']))
            self.assertLess(
                np.abs(np.asarray(a['tris']).reshape(-1, 3).min(0) - np.asarray(c['tris']).reshape(-1, 3).min(0)).max(),
                0.01,
            )

    def test_a_file_keeps_every_corner_as_it_was(self):
        rng = np.random.default_rng(4)
        levels = []
        for n, m in ((900, 700), (90, 60), (4, 2)):  # (corners that share places and looks, and some no triangle uses)
            V = np.c_[
                rng.integers(-32767, 32768, (n // 3 + 1, 3))[rng.integers(0, n // 3 + 1, n)],
                rng.integers(0, 40, n) // 9,
                rng.integers(0, 64, n) * 255 // 63,
                rng.integers(-127, 128, (5, 3))[np.sort(rng.integers(0, 5, n))],
                rng.integers(28, 229, 3)[rng.integers(0, 3, n)],
            ]
            I = np.array([rng.choice(n, 3, replace=False) for _ in range(m)])
            levels.append((V, I[[len({tuple(V[i]) for i in t}) == 3 for t in I]], 0.5))
        with tempfile.TemporaryDirectory() as d:
            p = Path(d) / 'a.slm'
            p.write_bytes(slm.pack((8.0, 47.0, 1.0, 2.0, 3.0, 0, 0, 0, 0.01, 0, 0, 0, 1, 1, 1, [bytes(16)]), levels)[0])
            h, ids, back = slm.raw(p)
            self.assertEqual((h[3], h[4], ids), (8.0, 47.0, [bytes(16)]))
            for (V, I, e), (W, J, f) in zip(levels, back):
                np.testing.assert_array_equal(V[I], W[J])
                self.assertEqual(e, f)
                self.assertEqual(len(W), len(np.unique(V[I].reshape(-1, 9), axis=0)))

    def test_a_closed_body_shows_no_backs(self):
        import make

        b = build.Builder(0)
        with b.at(3, 5, turn=10.24):
            b.box(-7, 40, 0, 7, 42, 14, 'concrete', bottom=True)
            b.box(-7, -42, 0, 7, -40, 14, 'concrete', bottom=True)
        T, N, M, St, Q = b.triangles()
        L = dict(tris=T, mat=M, part=Q)
        self.assertLess(make.inside_out(L, -5.0)[0], 0.02)
        k = np.ones(len(T), bool)
        k[:2] = False
        self.assertGreater(make.inside_out({a: v[k] for a, v in L.items()}, -5.0)[0], 1.0)  # (one side missing)

    def test_a_flat_course_still_closes_the_wall_from_far(self):
        import make

        for lod in (0, 1, 2):
            b = build.Builder(lod)
            q = build.rect(-5, -4, 5, 4)
            b.prism(q, 0, 5, 'bern', top=False)
            b.band(q, 5, 5.6, 0.1, 'bern')
            b.prism(q, 5.6, 10, 'bern', bottom=False)
            T, N, M, S, Q = b.triangles()
            m2 = make.inside_out(dict(tris=T, mat=M, part=Q), 0.0)[0]
            self.assertLess(m2, 0.1)
            z = T[..., 2]
            side = np.ptp(z, axis=1) > 0.1
            self.assertTrue(
                ((z[side].min(1) < 5.3) & (z[side].max(1) > 5.3)).any()
            )  # (something stands between the storeys)

    def test_outline_against_the_scan(self):
        import check

        ok = dict(against='scan', why='the survey lies beside the scan', survey_offset_m=[0.3, -0.35])
        self.assertEqual(check.against_scan({}), (False, []))
        self.assertEqual(check.against_scan(dict(outline=ok)), (True, []))
        for wrong in (
            dict(why=''),
            dict(why=None),
            dict(survey_offset_m=None),
            dict(survey_offset_m=[0.3]),
            dict(survey_offset_m=['a', 1]),
            dict(survey_offset_m=[0, 0]),
            dict(against='photo'),
        ):
            use, bad = check.against_scan(dict(outline={**ok, **wrong}))
            self.assertFalse(use)
            self.assertEqual(len(bad), 1)
        rng = np.random.default_rng(1)
        x, y = rng.uniform(5, 15, 3000), rng.uniform(4, 16, 3000)
        step = 0.1
        scan = check.footprint(x, y, 0, 0, (200, 200), step)
        gx, gy = np.meshgrid(np.arange(200) * step, np.arange(200) * step)
        true = (gx > 5) & (gx < 15) & (gy > 4) & (gy < 16)
        far = lambda m: float(np.median(check.outline(m, scan, step)))
        self.assertLess(far(true), 0.15)
        survey = check.moved(true, 0.5, -0.5, step)
        self.assertGreater(far(survey), 0.3)
        self.assertLess(far(check.moved(survey, -0.5, 0.5, step)), 0.15)
        self.assertGreater(far((gx > 5.6) & (gx < 14.4) & (gy > 4.6) & (gy < 15.4)), 0.3)

    def test_only_what_passed_is_in_the_apps_list(self):
        import make

        with (
            tempfile.TemporaryDirectory() as d,
            mock.patch.object(frame, 'OUT', Path(d)),
            mock.patch.object(frame, 'PASSED', Path(d) / 'passed'),
        ):
            b = lambda lod: slm.level(self.box(lod))
            l = frame.landmark('eth')
            ids = lambda: [q['id'] for q in json.loads((Path(d) / 'landmarks.json').read_text())['landmarks']]
            write = lambda foot: (slm.write(Path(d) / 'eth.slm', l, [b(0), b(1), b(2)], foot), make.index())
            write(450.0)
            self.assertEqual(ids(), [])
            frame.note('eth', True)
            make.index()
            self.assertEqual(ids(), ['eth'])
            write(451.0)
            self.assertEqual(ids(), [])  # (built anew: to be checked again)
            frame.note('eth', True)
            (Path(d) / 'eth.slm').unlink()
            make.index()
            self.assertEqual(ids(), [])
            frame.note('eth', False)
            self.assertFalse(frame.passed('eth'))

    def box(self, lod):
        b = build.Builder(lod)
        b.box(-3, -2, 450, 3, 2, 460, 'bern')
        return b

    def test_the_committed_list_is_whole(self):
        for q in json.loads((frame.OUT / 'landmarks.json').read_text())['landmarks']:
            self.assertTrue(frame.passed(q['id']), q['id'])
            self.assertEqual((frame.OUT / f"{q['id']}.slm").stat().st_size, q['bytes'])

    def test_what_git_would_commit_is_whole(self):
        import hashlib, subprocess

        top = Path(
            subprocess.run(
                ['git', 'rev-parse', '--show-toplevel'], cwd=frame.OUT, capture_output=True, text=True
            ).stdout.strip()
            or '.'
        )
        at = lambda p: (
            subprocess.run(
                ['git', 'show', f':{p.resolve().relative_to(top.resolve())}'], cwd=top, capture_output=True
            ).stdout
        )
        if not (top / '.git').exists():
            self.skipTest('not a git checkout')
        for q in json.loads(at(frame.OUT / 'landmarks.json'))[
            'landmarks'
        ]:  # (the staged files, not those on disk: a check that ends while one commits changes the list)
            b = at(frame.OUT / f"{q['id']}.slm")
            self.assertEqual(len(b), q['bytes'], f"{q['id']}: listed, but its .slm is not staged or committed")
            self.assertIn(
                hashlib.sha256(b).hexdigest(),
                at(frame.PASSED / f"{q['id']}.txt").decode(),
                f"{q['id']}: this .slm has not passed",
            )

    def test_tops_leave_out_the_same_in_both(self):
        """A pole between two heights is left out of the model too when tops are compared; a whole footprint is not."""
        import check

        x, y, z = np.array([0.0, 0.0, 3.0]), np.zeros(3), np.array([5.0, 12.0, 12.0])
        round_ = [(-1, -1), (1, -1), (1, 1), (-1, 1)]
        self.assertEqual(check.counted([(round_, 10, 20, 'a vane')], x, y, z).tolist(), [True, False, True])
        self.assertEqual(check.counted([(-1, -1, 1, 1, 'a crane')], x, y, z).tolist(), [True] * 3)
        self.assertEqual(check.counted([], x, y, z).tolist(), [True] * 3)

    def test_open_parts_need_a_reason_and_the_scan(self):
        import check
        from scipy.spatial import cKDTree

        self.assertEqual(check.open_parts({}), ({}, []))
        self.assertEqual(
            check.open_parts(dict(outline={'open': {'deck': 'no survey draws it'}})),
            ({'deck': 'no survey draws it'}, []),
        )
        self.assertEqual(check.against_scan(dict(outline={'open': {'deck': 'so'}})), (False, []))
        for wrong in ([], ['deck'], {}, {'deck': ''}, {'deck': None}):
            use, bad = check.open_parts(dict(outline={'open': wrong}))
            self.assertEqual(use, {})
            self.assertEqual(len(bad), 1)
        x, y = (q.ravel() for q in np.meshgrid(np.arange(0, 10, 0.4), np.arange(0, 10, 0.4)))
        tree = cKDTree(np.stack([x, y, np.full(len(x), 5.0)], 1))
        self.assertEqual(check.borne_out(x + 0.2, y, np.full(len(x), 5.1), tree), 1.0)
        self.assertLess(check.borne_out(x + 5, y, np.full(len(x), 5.0), tree), check.SEEN)
        self.assertEqual(check.borne_out(x, y, np.full(len(x), 6.0), tree), 0.0)
        self.assertEqual(check.borne_out(x[:0], y[:0], y[:0], tree), 0.0)
        l = dict(replaces=['x'], outline={'open': {'deck': 'so', 'wall': 'so', 'gone': 'so'}})
        res = dict(open={'deck': 0.9, 'wall': 0.5, 'gone': None}, outline=dict(median=0.1))
        with tempfile.TemporaryDirectory() as d:
            bad = [q for q in check.verdict(res, None, l, Path(d)) if 'open' in q]
        self.assertEqual(len(bad), 2)
        self.assertIn('wall', bad[0])
        self.assertIn('gone', bad[1])

    def test_a_dormer_with_a_gable_is_closed(self):
        import make

        b = build.Builder(0)
        b.box(-1, -3, 0, 1, 4, 6, 'plaster', bottom=True)
        b.box(-1, -0.1, 5.9, 1, 4, 9.5, 'plaster')
        b.dormer(
            0, -3, 180, 5.9, 2.0, 1.8, 3.0
        )  # (no wider than its cheeks, so that one sees the eaves from below and from behind)
        total, rows = make.inside_out(slm.level(b, cull=True), -50.0, step=0.04)
        self.assertLess(total, 0.01, rows[:5])

    def test_a_coarser_level_must_not_stick_out(self):
        import check

        def level(lod, top):
            b = build.Builder(lod)
            b.box(0, 0, 0, 10, 10, top, 'plaster')
            return b.triangles()[0]

        self.assertEqual(check.sticks_out([level(0, 8), level(1, 8), level(2, 7)]), [0, 0])
        self.assertAlmostEqual(check.sticks_out([level(0, 8), level(1, 8), level(2, 18)])[1], 10, places=3)
        self.assertAlmostEqual(check.higher([level(0, 8), level(0, 8.3), level(0, 7)]), 0.3, places=3)
        self.assertEqual(check.higher([level(0, 8), level(0, 7)]), 0)  # (the Poyabrücke's pylons)
        l = dict(id='eth', replaces=['ch.1'])
        with tempfile.TemporaryDirectory() as d:
            self.assertTrue([q for q in check.verdict(dict(out=[0.0, 9.7]), None, l, Path(d)) if 'beyond level 0' in q])
            self.assertFalse(
                [q for q in check.verdict(dict(out=[0.17, 0.0]), None, l, Path(d)) if 'beyond level 0' in q]
            )

    def test_a_roof_over_a_court_keeps_its_underside(self):
        b = build.Builder(
            0
        )  # (four high walls round a court, a floor on one of them: only who stands in the court sees it from below)
        for x0, y0, x1, y1 in ((-10, -10, 10, -9), (-10, 9, 10, 10), (-10, -9, -9, 9), (9, -9, 10, 9)):
            b.box(x0, y0, 0, x1, y1, 20, 'plaster', bottom=False)
        b.box(-4, 5, 8, 4, 9.1, 8.3, 'wood', bottom=True)
        under = lambda L: ((L['tris'][..., 2].max(1) < 8.1) & (L['tris'][..., 2].min(1) > 7.9)).sum()
        import make

        self.assertEqual(under(slm.level(b, cull=True, foot=0.0)), 2)
        self.assertLess(make.inside_out(slm.level(b, cull=True, foot=0.0), 0.0)[0], 0.01)

    def test_the_floor_of_a_passage_stays_however_dark_it_is_there(self):
        for name, up in (
            ('deck', False),
            ('passage', True),
        ):  # (a closed pipe with a floor in it: nobody sees that from outside)
            b = build.Builder(0)
            b.box(0, 0, 0, 40, 4, 5, 'wood', bottom=True)
            with b.part(name):
                b.box(5, 1, 1, 30, 2, 0.4, 'wood', bottom=True)
            L = slm.level(b)
            inner = np.array([q == name for q in L['part']], bool)
            self.assertEqual(bool(inner.any()), up)
            self.assertTrue((L['normals'][inner][:, :, 2] > 0.5).all())

    def test_the_drawn_light_tones_are_the_houses_neutral_white(self):
        for m in materials.MATERIALS:
            r, g, b = materials.rgb(m.light)
            accent = m.name in ('glass', 'glass-green', 'glass-roof', 'dark', 'black', 'door')
            self.assertLessEqual(max(r, g, b) - min(r, g, b), 3 if accent else 0, m.name)

    def test_a_front_of_glass_all_over_is_one_plain_wall(self):
        for lod in (0, 1, 2):
            b = build.Builder(lod)
            b.curtain((0, 0), (20, 0), 0, 30, 9, 2.0)
            T, N, M, S, Q = b.triangles()
            self.assertEqual(len(T), 2)
            self.assertEqual({materials.MATERIALS[int(m)].name for m in M}, {'glass-wall'})
        b = build.Builder(0)
        b.curtain((0, 0), (20, 0), 0, 30, 9, 2.0, glass='glass')
        self.assertGreater(len(b.triangles()[0]), 50)

    def test_a_bent_wall_is_shaded_as_one(self):
        b = build.Builder(0)
        b.bow(
            0,
            0,
            15,
            -90,
            90,
            0,
            10,
            'bern',
            [build.Opening(15 * np.radians(t + 90), 3, 1.6, 3, 'arch', 0.4) for t in range(-75, 76, 30)],
        )
        b.lathe(0, 0, [(14.9, 10), (16.5, 10), (16.5, 11), (0, 11)], 'bern', 64)
        L = slm.level(b, cull=True)
        T, n = L['tris'], np.cross(L['tris'][:, 1] - L['tris'][:, 0], L['tris'][:, 2] - L['tris'][:, 0])
        n /= np.linalg.norm(n, axis=1)[:, None]
        mid = T.mean(1)
        wall = (
            (np.abs(n[:, 2]) < 0.01)
            & (np.abs(np.hypot(mid[:, 0], mid[:, 1]) - 14.98) < 0.04)
            & ((n[:, :2] * mid[:, :2]).sum(1) > 14)
            & (mid[:, 2] < 10)
        )
        self.assertGreater(wall.sum(), 100)
        z, v = T[wall][..., 2].ravel(), L['shade'][wall].ravel()
        fit = np.polyfit(z, v, 1)
        self.assertLess(
            np.abs(v - np.polyval(fit, z)).max(), 0.08
        )  # (no dark wedges between the windows and the cornice)

    def test_a_check_wants_the_notes_of_this_very_file(self):
        import check

        l = frame.landmark('eth')
        m = dict(behind=[0, 0, 0], flicker=[0, 0, 0], triangles=[1, 1, 1], budget=[9, 9, 9], floats=0)
        res = dict(outline=dict(median=0.1))
        with tempfile.TemporaryDirectory() as d, mock.patch.object(frame, 'OUT', Path(d)):
            (Path(d) / 'eth.slm').write_bytes(b'one')
            p = Path(d) / 'make.json'
            stale = lambda: [q for q in check.verdict(res, None, l, Path(d)) if 'make.json' in q]
            p.write_text(json.dumps({**m, 'file': frame.digest('eth')}))
            self.assertEqual(stale(), [])
            (Path(d) / 'eth.slm').write_bytes(b'two')
            self.assertEqual(len(stale()), 1)
            p.write_text(json.dumps(m))
            self.assertEqual(len(stale()), 1)

    def test_what_lies_under_plants_is_not_expected_in_the_scan(self):
        import check

        scan = np.array([[0, 0, 5.0], [0.2, 0, 8.0], [5, 0, 5.0], [10, 0, 5.1], [15, 0, 9.0]])
        cls = np.array([6, 3, 6, 3, 1])  # a creeper above, nothing, a plant no higher than the deck, a mast
        self.assertEqual(
            check.overgrown(np.array([0, 5.0, 10, 15]), np.zeros(4), np.full(4, 5.0), scan, cls).tolist(),
            [True, False, False, False],
        )
        self.assertFalse(check.overgrown(np.zeros(1), np.zeros(1), np.zeros(1), scan, np.full(5, 6)).any())

    def test_land_lowered_under_a_hollow_building(self):
        from kit.truth import Truth

        hole = dict(max=3.0, polygon=[[-4, -4], [4, -4], [4, 4], [-4, 4]], why='a hump in the terrain')
        self.assertEqual(frame.lowered_land({}), (None, []))
        self.assertEqual(frame.lowered_land(dict(ground=hole)), (hole, []))
        for wrong in (
            dict(max=None),
            dict(max=True),
            dict(polygon=[[0, 0], [1, 1]]),
            dict(polygon=[[0, 0], [1, 1], [2]]),
            dict(why=' '),
        ):
            use, bad = frame.lowered_land(dict(ground={**hole, **wrong}))
            self.assertIsNone(use)
            self.assertEqual(len(bad), 1)
        with tempfile.TemporaryDirectory() as d:
            np.savez(Path(d) / 'ground.npz', z=np.full((41, 41), 5.0), x0=-10.0, y0=-10.0, step=0.5)
            t = Truth.__new__(Truth)
            t.d, t.l = Path(d), dict(ground=hole)
            self.assertEqual(t.height([0, 7], [0, 7]).tolist(), [3.0, 5.0])
            T = t.land(4)
            c = T.mean(1)
            area = np.cross(T[:, 1] - T[:, 0], T[:, 2] - T[:, 0])[:, 2].sum() / 2
            self.assertAlmostEqual(float(area), 400.0, 3)
            inside = np.abs(c[:, :2]).max(1) < 3.4
            self.assertLess(c[inside, 2].max(), 3.001)
            self.assertGreater(c[np.abs(c[:, :2]).max(1) > 4.6, 2].min(), 4.999)
            t.l = dict(ground={**hole, 'max': 9.0})
            self.assertEqual(t.height(0, 0).tolist(), [5.0])
            up = {k: v for k, v in hole.items() if k != 'max'}
            self.assertEqual(len(frame.lowered_land(dict(ground=up))[1]), 1)
            t.l = dict(ground={**up, 'min': 6.5})
            self.assertEqual(t.height([0, 7], [0, 7]).tolist(), [6.5, 5.0])

    def test_the_app_gets_the_lowered_land(self):
        import make

        l = dict(lat=46.5475, lon=7.985, ground=dict(max=3557, polygon=[[-20, -3], [0, 0], [10, 40]], why='a hump'))
        self.assertEqual(make.ground(dict(lat=46, lon=7)), {})
        (g,) = make.ground(l)['ground']
        self.assertEqual((g['max'], 'min' in g, 'why' in g), (3557, False, False))
        x, y = frame.frame(l).from_lonlat(*np.array(g['polygon']).T)
        self.assertLess(np.abs(np.stack([x, y], 1) - l['ground']['polygon']).max(), 0.002)

    def test_a_moved_landmark_is_noticed(self):
        l = dict(id='a', lat=47.1234567, lon=8.1, radius=50)
        with tempfile.TemporaryDirectory() as d, mock.patch.object(frame, 'SHARED', Path(d)):
            f = Path(d) / 'a'
            f.mkdir()
            np.savez(f / 'points.npz', xyz=np.zeros((1, 3)), origin=frame.origin(l))
            np.savez(f / 'ground.npz', z=np.zeros(1))
            (f / 'above.json').write_text(json.dumps({'origin': frame.origin(l)}))
            self.assertEqual(frame.stale(l), ['ground'])
            self.assertEqual(frame.stale(l, missing=True), ['surface', 'ground', 'buildings'])
            for change in (dict(lat=47.12346), dict(radius=60)):
                self.assertEqual(frame.stale({**l, **change}), ['points', 'ground', 'above'])

    def test_photos_wait_when_turned_away(self):
        sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
        import photos

        self.assertEqual([photos.ready(w) for w in (100, 1280, 1600, 9000)], [250, 1280, 1920, 3840])
        no = urllib.error.HTTPError('u', 429, 'too many', {'Retry-After': '7'}, None)
        waits = []
        with (
            tempfile.TemporaryDirectory() as d,
            mock.patch.object(frame, 'SHARED', Path(d)),
            mock.patch.object(photos.time, 'sleep', waits.append),
            mock.patch.object(photos.urllib.request, 'urlopen', side_effect=[no, io.BytesIO(b'picture')]),
        ):
            self.assertEqual(photos.ask('https://example.org/a', 1), b'picture')
        self.assertEqual(waits, [7, 1, 1])


if __name__ == '__main__':
    unittest.main()
