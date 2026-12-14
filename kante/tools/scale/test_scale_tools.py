#!/usr/bin/env python3
"""Unit tests for kante/tools/scale/ tools (no running engine needed)."""
import json
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import classify_dach_diffs as cdd  # noqa: E402
import gate_report as gr  # noqa: E402
import memlimit_bench as mb  # noqa: E402


class TestClassifyDachDiffs(unittest.TestCase):
    def test_known_added_meta(self):
        row = {
            'id': 'GetMeta/0001',
            'method': 'GetMeta',
            'diff': [['regions', '<absent>', [{'id': 'ch'}]], ['tiles', '<absent>', []]],
            'a': {},
            'b': {'regions': [{'id': 'ch'}], 'tiles': []},
        }
        cat, _ = cdd.classify_row(row)
        self.assertEqual(cat, 'known_added')

    def test_allowed_non_swiss_ride(self):
        row = {
            'id': 'Plan/0010',
            'method': 'Plan',
            'diff': [['journeys[0].legs[0].tripId', 'ch1', 'delfi:123']],
            'a': {'journeys': [{'legs': [{'type': 'ride', 'tripId': 'ch1'}]}]},
            'b': {'journeys': [{'legs': [{'type': 'ride', 'feed': 'delfi', 'tripId': 'delfi:123'}]}]},
        }
        cat, reasons = cdd.classify_row(row)
        self.assertEqual(cat, 'allowed_non_swiss')
        self.assertTrue(any('delfi' in r for r in reasons))

    def test_allowed_non_swiss_stop_outside_ch(self):
        row = {
            'id': 'Reach/0042',
            'method': 'Reach',
            'diff': [['stops[12]', '<absent>', {'stationId': 'st:de:08335:100', 'pos': {'lat': 47.90, 'lon': 9.10}}]],
            'a': {'stops': []},
            'b': {'stops': [{'stationId': 'st:de:08335:100', 'pos': {'lat': 47.90, 'lon': 9.10}}] * 13},
        }
        cat, _ = cdd.classify_row(row)
        self.assertEqual(cat, 'allowed_non_swiss')

    def test_swiss_regression_rejected(self):
        row = {
            'id': 'Plan/0001',
            'method': 'Plan',
            'diff': [['journeys[0].arr', 1796886000, 1796886300]],
            'a': {'journeys': [{'arr': 1796886000, 'legs': [{'type': 'ride', 'tripId': '123', 'from': {'quay': {'stationId': 'st:Parent8503000', 'pos': {'lat': 47.378, 'lon': 8.540}}}}]}]},
            'b': {'journeys': [{'arr': 1796886300, 'legs': [{'type': 'ride', 'tripId': '123', 'from': {'quay': {'stationId': 'st:Parent8503000', 'pos': {'lat': 47.378, 'lon': 8.540}}}}]}]},
        }
        cat, _ = cdd.classify_row(row)
        self.assertEqual(cat, 'unexpected_regression')

    def test_unexpected_added_field_in_swiss_answer(self):
        row = {
            'id': 'GetTrip/0003',
            'method': 'GetTrip',
            'diff': [['extraDebug', '<absent>', 'foo']],
            'a': {'tripId': '123'},
            'b': {'tripId': '123', 'extraDebug': 'foo'},
        }
        cat, _ = cdd.classify_row(row)
        self.assertEqual(cat, 'unexpected_added_field')


class TestGateReportHelpers(unittest.TestCase):
    def test_classify_diffs_separates_added_vs_changed(self):
        with tempfile.TemporaryDirectory() as td:
            p = Path(td) / 'diffs.jsonl'
            rows = [
                {'id': 'GetTrip/0001', 'method': 'GetTrip', 'paths': 1, 'diff': [['newField', '<absent>', 1]]},
                {'id': 'Plan/0001', 'method': 'Plan', 'paths': 1, 'diff': [['journeys[0].arr', 100, 200]]},
                {'id': 'Search/0001', 'method': 'Search', 'paths': 1, 'diff': [['results[2]', '<absent>', {'id': 'x'}]]},
            ]
            p.write_text('\n'.join(json.dumps(r) for r in rows) + '\n', encoding='utf-8')
            res = gr.classify_diffs(str(p))
            self.assertEqual(len(res['added_only']), 1)
            self.assertEqual(res['added_only'][0]['id'], 'GetTrip/0001')
            self.assertEqual(len(res['changed']), 2)

    def test_parse_time_v(self):
        with tempfile.TemporaryDirectory() as td:
            p = Path(td) / 'build.log'
            p.write_text(
                '== timetable done in 39.2s\n'
                '== search done in 34.6s\n'
                '\tElapsed (wall clock) time (h:mm:ss or m:ss): 24:46.63\n'
                '\tMaximum resident set size (kbytes): 5100524\n'
                '\tMajor (requiring I/O) page faults: 7580\n'
                '\tExit status: 0\n',
                encoding='utf-8',
            )
            info = gr.parse_time_v(p)
            self.assertAlmostEqual(info['wall_s'], 1486.63, places=2)
            self.assertAlmostEqual(info['max_rss_mb'], 4981.0, places=1)
            self.assertEqual(len(info['steps']), 2)


class TestInterleave(unittest.TestCase):
    def test_interleave_far_apart_alternates_cells(self):
        reqs = [
            {'id': 'h1', 'method': 'Reverse', 'body': {'pos': {'lat': 53.55, 'lon': 10.0}}},
            {'id': 'h2', 'method': 'Reverse', 'body': {'pos': {'lat': 53.56, 'lon': 10.01}}},
            {'id': 'm1', 'method': 'Reverse', 'body': {'pos': {'lat': 48.14, 'lon': 11.58}}},
            {'id': 'm2', 'method': 'Reverse', 'body': {'pos': {'lat': 48.15, 'lon': 11.59}}},
            {'id': 'z1', 'method': 'Reverse', 'body': {'pos': {'lat': 47.37, 'lon': 8.54}}},
            {'id': 'z2', 'method': 'Reverse', 'body': {'pos': {'lat': 47.38, 'lon': 8.55}}},
        ]
        out = mb.interleave_far_apart(reqs)
        self.assertEqual(len(out), 6)
        # No two consecutive items should be from the same city cell
        cells = [(int(r['body']['pos']['lat'] / 0.7), int(r['body']['pos']['lon'] / 1.0)) for r in out]
        for a, b in zip(cells, cells[1:]):
            self.assertNotEqual(a, b)


class TestDachRequestSets(unittest.TestCase):
    def test_de_and_at_sets_valid_protobuf_and_classes(self):
        sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
        from kante_client import SERVICE, message, pb

        need_methods = {
            'GetMeta', 'Search', 'Reverse', 'Plan', 'PlanWalk', 'Reach',
            'Departures', 'Due', 'GetTrip', 'Vehicles', 'Identify', 'Match',
        }
        scale_dir = Path(__file__).resolve().parent
        for fn, cb_need in [
            ('at-requests.jsonl', {'cross_border_at_ch', 'cross_border_at_de'}),
            ('de-requests.jsonl', {'cross_border_ch_de', 'cross_border_at_de'}),
        ]:
            p = scale_dir / fn
            self.assertTrue(p.exists(), f'missing {p}')
            methods = set()
            plan_classes = set()
            with open(p, encoding='utf-8') as f:
                for line in f:
                    r = json.loads(line)
                    m = SERVICE.methods_by_name[r['method']]
                    message(getattr(pb, m.input_type.name), r['body']).SerializeToString()
                    methods.add(r['method'])
                    if r['method'] == 'Plan' and r.get('class'):
                        plan_classes.add(r['class'])
            self.assertEqual(methods, need_methods)
            for cls in {'city', 'regional_20_50km', 'intercity_100_300km', 'long_over_500km'} | cb_need:
                self.assertIn(cls, plan_classes, f'{fn} missing Plan class {cls}')


class TestSameGeometryTolerance(unittest.TestCase):
    def test_polyline_different_vertex_counts_within_tol(self):
        sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
        from compare import same

        # Straight line with an extra collinear midpoint shifted by ~2 cm
        a = [{'lat': 47.0000000, 'lon': 8.0000000}, {'lat': 47.0010000, 'lon': 8.0000000}]
        b = [
            {'lat': 47.0000000, 'lon': 8.0000000},
            {'lat': 47.0005000, 'lon': 8.0000002},  # ~1.5 cm east
            {'lat': 47.0010000, 'lon': 8.0000000},
        ]
        d, _ = same.polyline_dist_m(a, b)
        self.assertLess(d, 0.05)

        ride_a = {'journeys': [{'legs': [{'type': 'ride', 'path': a, 'pathAt': [0, 1], 'straightHops': []}]}]}
        ride_b = {'journeys': [{'legs': [{'type': 'ride', 'path': b, 'pathAt': [0, 2], 'straightHops': []}]}]}
        devs = []
        diffs = same.diff(ride_a, ride_b, geom_tol={'m': 0.25, 'deg': 5.0}, devs=devs, method='Plan')
        self.assertEqual(diffs, [])
        self.assertTrue(any(dv['kind'] == 'path_m' and dv['within'] for dv in devs))

    def test_polyline_beyond_tol_fails(self):
        sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
        from compare import same

        a = [{'lat': 47.0000000, 'lon': 8.0000000}, {'lat': 47.0010000, 'lon': 8.0000000}]
        b = [{'lat': 47.0000000, 'lon': 8.0000000}, {'lat': 47.0005000, 'lon': 8.0000500}, {'lat': 47.0010000, 'lon': 8.0000000}]
        ride_a = {'journeys': [{'legs': [{'type': 'ride', 'path': a}]}]}
        ride_b = {'journeys': [{'legs': [{'type': 'ride', 'path': b}]}]}
        diffs = same.diff(ride_a, ride_b, geom_tol={'m': 0.25, 'deg': 5.0}, devs=[], method='Plan')
        self.assertEqual(len(diffs), 1)

    def test_walk_geometry_stays_byte_exact(self):
        sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
        from compare import same

        a = {'journeys': [{'legs': [{'type': 'walk', 'geometry': [{'lat': 47.0000000, 'lon': 8.0000000}]}]}]}
        b = {'journeys': [{'legs': [{'type': 'walk', 'geometry': [{'lat': 47.0000001, 'lon': 8.0000000}]}]}]}
        diffs = same.diff(a, b, geom_tol={'m': 0.25, 'deg': 5.0}, devs=[], method='Plan')
        self.assertEqual(len(diffs), 1)

    def test_straight_hops_stays_byte_exact(self):
        sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
        from compare import same

        a = {'straightHops': [2]}
        b = {'straightHops': []}
        diffs = same.diff(a, b, geom_tol={'m': 0.25, 'path_m': 2.0, 'deg': 5.0}, devs=[], method='GetTrip')
        self.assertEqual(len(diffs), 1)

    def test_accepted_list_allows_better_rejects_worse_and_doors(self):
        sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
        from compare import same

        acc = same.load_accepted(same.DEFAULT_ACCEPTED)
        self.assertIsNotNone(acc)
        # Bus 37 Salez-Sennwald -> Sennwald, Hof is accepted as 'better'
        p_a = [{'lat': 47.23, 'lon': 9.50}, {'lat': 47.24, 'lon': 9.50}]
        p_b = [{'lat': 47.23, 'lon': 9.50}, {'lat': 47.235, 'lon': 9.505}, {'lat': 47.24, 'lon': 9.50}]
        leg_ok_a = {
            'type': 'ride', 'line': {'mode': 'bus', 'name': '37'},
            'from': {'quay': {'stationName': 'Salez-Sennwald, Bahnhof'}},
            'to': {'quay': {'stationName': 'Sennwald, Hof'}},
            'path': p_a, 'pathAt': [0, 1],
        }
        leg_ok_b = {**leg_ok_a, 'path': p_b, 'pathAt': [0, 2]}
        hits = []
        bad = []
        d = same.diff(
            {'journeys': [{'legs': [leg_ok_a]}]}, {'journeys': [{'legs': [leg_ok_b]}]},
            geom_tol={'m': 0.25, 'path_m': 2.0, 'deg': 5.0}, devs=[], method='Plan',
            accepted=acc, accepted_hits=hits, req_id='Plan/0286', unaccepted_hops=bad,
        )
        self.assertEqual(d, [])
        self.assertEqual(bad, [])
        self.assertTrue(any(h['kind'] == 'hop' and h['verdict'] == 'better' for h in hits))

        # A hop marked 'worse' or unlisted MUST FAIL
        acc_with_worse = {
            **acc,
            'hops_worse': {('bus', '999', 'Stop A', 'Stop B'): {'verdict': 'worse'}},
        }
        leg_bad_a = {
            'type': 'ride', 'line': {'mode': 'bus', 'name': '999'},
            'from': {'quay': {'stationName': 'Stop A'}},
            'to': {'quay': {'stationName': 'Stop B'}},
            'path': p_a, 'pathAt': [0, 1],
        }
        leg_bad_b = {**leg_bad_a, 'path': p_b, 'pathAt': [0, 2]}
        bad2 = []
        d2 = same.diff(
            {'journeys': [{'legs': [leg_bad_a]}]}, {'journeys': [{'legs': [leg_bad_b]}]},
            geom_tol={'m': 0.25, 'path_m': 2.0, 'deg': 5.0}, devs=[], method='Plan',
            accepted=acc_with_worse, accepted_hits=[], req_id='Plan/9999', unaccepted_hops=bad2,
        )
        self.assertEqual(len(d2), 1)
        self.assertEqual(len(bad2), 1)
        self.assertEqual(bad2[0]['verdict'], 'worse')

        # GetMeta/0001 counts.doors MUST NOT be accepted
        d_meta = same.diff(
            {'counts': {'doors': 2945792}}, {'counts': {'doors': 2945790}},
            geom_tol={'m': 0.25, 'path_m': 2.0, 'deg': 5.0}, devs=[], method='GetMeta',
            accepted=acc, accepted_hits=[], req_id='GetMeta/0001',
        )
        self.assertEqual(len(d_meta), 1)

    def test_paired_median_ci(self):
        sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
        from compare import same

        # B is consistently +10 ms slower than A across 50 requests
        a = [0.100] * 50
        b = [0.110] * 50
        res = same.paired_median_ci(a, b)
        self.assertAlmostEqual(res['median_ms'], 10.0, places=2)
        self.assertAlmostEqual(res['ci95_low_ms'], 10.0, places=2)
        self.assertAlmostEqual(res['ci95_high_ms'], 10.0, places=2)
        self.assertAlmostEqual(res['median_pct'], 10.0, places=1)

    def test_dach_scale_eval_correctness(self):
        import dach_scale_eval as dse

        self.assertEqual(dse.dist_class(8.0), 'city (<15km)')
        self.assertEqual(dse.dist_class(35.0), 'regional (15-50km)')
        self.assertEqual(dse.dist_class(180.0), 'intercity (100-300km)')
        self.assertEqual(dse.dist_class(620.0), 'long (>500km)')

        # 0s/0m walk transfer at Hannover Hbf must be caught, whereas stayOnBoard is NOT flagged
        resp = {
            'journeys': [
                {
                    'legs': [
                        {'ride': {'line': {'name': 'ICE 70', 'mode': 'MODE_RAIL'}, 'to': {'quay': {'stationName': 'Hannover Hbf'}, 'arr': 1000}}},
                        {'walk': {'durationS': 0, 'distanceM': 0}},
                        {'ride': {'line': {'name': 'ICE 90', 'mode': 'MODE_RAIL'}, 'from': {'quay': {'stationName': 'Hannover Hbf'}, 'dep': 1300}}},
                    ]
                },
                {
                    'legs': [
                        {'ride': {'line': {'name': 'EC 95', 'mode': 'MODE_RAIL'}, 'to': {'quay': {'stationName': 'Bregenz'}, 'arr': 2000}}},
                        {'ride': {'line': {'name': 'EC 95', 'mode': 'MODE_RAIL'}, 'stayOnBoard': True, 'from': {'quay': {'stationName': 'Bregenz'}, 'dep': 2000}}},
                    ]
                },
                {
                    'legs': [
                        {'ride': {'tripId': 'ch:1', 'line': {'name': '908', 'mode': 'MODE_BUS'}, 'from': {'quay': {'stationName': 'Konstanz'}, 'dep': 3000}, 'to': {'quay': {'stationName': 'Kreuzlingen'}, 'arr': 3600}}},
                    ]
                },
                {
                    'legs': [
                        {'ride': {'tripId': 'de:2', 'line': {'name': '908', 'mode': 'MODE_BUS'}, 'from': {'quay': {'stationName': 'Konstanz'}, 'dep': 3060}, 'to': {'quay': {'stationName': 'Kreuzlingen'}, 'arr': 3660}}},
                    ]
                },
            ]
        }
        zt, db = dse.inspect_plan_correctness('TEST/1', resp)
        self.assertEqual(len(zt), 1)
        self.assertEqual(zt[0]['station'], 'Hannover Hbf')
        self.assertEqual(len(db), 1)
        self.assertEqual(db[0]['line'], '908')


if __name__ == '__main__':
    unittest.main()
