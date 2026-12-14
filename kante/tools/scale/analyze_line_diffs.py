#!/usr/bin/env python3
"""Inspect every difference in same.py's diffs.jsonl beyond geometry tolerance,
grouping ride-line shape shifts (> 0.25 m) by unique trip/line/hop with coordinates,
straightHops changes, and length/vertex comparisons, and listing every non-shape
difference one by one.
"""
import argparse
import json
import sys
from collections import defaultdict
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from compare.same import coord_dist_m, polyline_dist_m  # noqa: E402


def poly_len_m(pts):
    if not pts or len(pts) < 2:
        return 0.0
    return sum(coord_dist_m(a, b) for a, b in zip(pts, pts[1:]))


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument('diffs', help='Path to diffs.jsonl from same.py')
    ap.add_argument('--out', help='Optional JSON report output')
    args = ap.parse_args()

    non_shape = []
    shape_cases = []
    unique_hops = {}

    with open(args.diffs, encoding='utf-8') as f:
        for line in f:
            if not line.strip():
                continue
            row = json.loads(line)
            rid, method = row['id'], row['method']
            a, b = row['a'], row['b']
            shape_paths = []
            other_paths = []
            for p, va, vb in row['diff']:
                leaf = p.split('.')[-1].split('[')[0]
                if leaf in ('path', 'pathAt', 'straightHops', 'point', 'heading', 'frac', 'bearing',
                            'start', 'end', 'lenM', 'accel', 'brake', 'cruise', 'distanceM',
                            'bearingDiff', 'score', 'confidence'):
                    # Keep Walk.geometry / Search / Reverse out of shape_paths
                    if method in ('Plan', 'GetTrip', 'Vehicles', 'Identify') and '.geometry' not in p:
                        shape_paths.append([p, va, vb])
                        continue
                other_paths.append([p, va, vb])

            if other_paths:
                non_shape.append({
                    'id': rid,
                    'method': method,
                    'count': len(other_paths),
                    'sample': other_paths[:10],
                })
            if shape_paths:
                # Extract trip/line context for Plan and GetTrip
                legs = []
                if method == 'Plan':
                    for ji, (ja, jb) in enumerate(zip(a.get('journeys', []), b.get('journeys', []))):
                        for li, (la, lb) in enumerate(zip(ja.get('legs', []), jb.get('legs', []))):
                            if la.get('type') == 'ride' and lb.get('type') == 'ride':
                                pa, pb_ = la.get('path') or [], lb.get('path') or []
                                d, wc = polyline_dist_m(pa, pb_)
                                sh_a, sh_b = la.get('straightHops') or [], lb.get('straightHops') or []
                                if d > 0.25 or sh_a != sh_b:
                                    rec = {
                                        'tripId': la.get('tripId'),
                                        'line': (la.get('line') or {}).get('name', ''),
                                        'mode': (la.get('line') or {}).get('mode', ''),
                                        'from': (la.get('from') or {}).get('name', ''),
                                        'to': (la.get('to') or {}).get('name', ''),
                                        'max_dist_m': round(d, 2),
                                        'worst_coord': wc,
                                        'pts_a': len(pa),
                                        'pts_b': len(pb_),
                                        'len_a_m': round(poly_len_m(pa), 1),
                                        'len_b_m': round(poly_len_m(pb_), 1),
                                        'straight_a': sh_a,
                                        'straight_b': sh_b,
                                        'example_req': rid,
                                    }
                                    legs.append(rec)
                                    key = (rec['line'], rec['mode'], rec['from'], rec['to'])
                                    if key not in unique_hops or rec['max_dist_m'] > unique_hops[key]['max_dist_m']:
                                        unique_hops[key] = rec
                elif method == 'GetTrip':
                    pa, pb_ = a.get('path') or [], b.get('path') or []
                    d, wc = polyline_dist_m(pa, pb_)
                    sh_a, sh_b = a.get('straightHops') or [], b.get('straightHops') or []
                    if d > 0.25 or sh_a != sh_b:
                        calls = a.get('calls') or []
                        rec = {
                            'tripId': a.get('tripId'),
                            'line': (a.get('line') or {}).get('name', ''),
                            'mode': (a.get('line') or {}).get('mode', ''),
                            'from': calls[0].get('name', '') if calls else '',
                            'to': calls[-1].get('name', '') if calls else '',
                            'max_dist_m': round(d, 2),
                            'worst_coord': wc,
                            'pts_a': len(pa),
                            'pts_b': len(pb_),
                            'len_a_m': round(poly_len_m(pa), 1),
                            'len_b_m': round(poly_len_m(pb_), 1),
                            'straight_a': sh_a,
                            'straight_b': sh_b,
                            'example_req': rid,
                        }
                        legs.append(rec)
                        key = (rec['line'], rec['mode'], rec['from'], rec['to'])
                        if key not in unique_hops or rec['max_dist_m'] > unique_hops[key]['max_dist_m']:
                            unique_hops[key] = rec

                shape_cases.append({
                    'id': rid,
                    'method': method,
                    'shape_paths': len(shape_paths),
                    'first': shape_paths[0],
                    'legs': legs,
                })

    print(f"=== NON-SHAPE DIFFERENCES ({len(non_shape)} requests) ===")
    for r in non_shape:
        print(f"  {r['id']} ({r['method']}, {r['count']} paths):")
        for p, va, vb in r['sample']:
            print(f"    {p}: {va!r} -> {vb!r}")

    print(f"\n=== SHAPE / LINE DIFFERENCES BEYOND TOLERANCE ({len(shape_cases)} requests) ===")
    by_m = defaultdict(int)
    for r in shape_cases:
        by_m[r['method']] += 1
    print(f"  By method: {dict(by_m)}")
    for r in shape_cases:
        print(f"  {r['id']:<16} ({r['shape_paths']} paths) first={r['first'][0]}: {str(r['first'][1])[:50]} -> {str(r['first'][2])[:70]}")

    print(f"\n=== UNIQUE MOVED RIDE LINES ({len(unique_hops)}) ===")
    for rec in sorted(unique_hops.values(), key=lambda x: -x['max_dist_m']):
        sh_note = ''
        if rec['straight_a'] != rec['straight_b']:
            sh_note = f"  straightHops {rec['straight_a']}->{rec['straight_b']}"
        print(
            f"  {rec['max_dist_m']:7.2f} m  {rec['mode']:<5} {rec['line']:<8} "
            f"{rec['from']} -> {rec['to']}  len {rec['len_a_m']}->{rec['len_b_m']} m  "
            f"pts {rec['pts_a']}->{rec['pts_b']}  at {rec['worst_coord']}  ({rec['example_req']}){sh_note}"
        )

    if args.out:
        Path(args.out).write_text(
            json.dumps({'non_shape': non_shape, 'shape_cases': shape_cases,
                        'unique_hops': list(unique_hops.values())}, indent=2, ensure_ascii=False),
            encoding='utf-8',
        )


if __name__ == '__main__':
    main()
