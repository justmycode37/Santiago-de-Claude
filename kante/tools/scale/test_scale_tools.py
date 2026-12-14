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


if __name__ == '__main__':
    unittest.main()
