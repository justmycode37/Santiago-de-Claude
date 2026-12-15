#!/usr/bin/env python3
"""Classify differences in same.py's diffs.jsonl when comparing a Swiss-only
engine (A) against a DACH-loaded engine (B) on Swiss requests.

A difference in a Swiss request is allowed ONLY if:
  1. It is a known additive API field listed in same.py's ADDED (GetMeta.regions/tiles), or
  2. The new answer (B) uses a non-Swiss trip, stop, or footpath (e.g. a German or
     Austrian train/bus, border station, or walk/footpath outside CH/LI), or
  3. A line that had no colour in A has one in B (the Swiss list of line colours); the
     rest of such a difference is judged by 1 and 2.

Any other difference is an unexpected Swiss regression. Exits 0 iff regressions == 0.
"""
import argparse
import json
import re
import sys

from same import ADDED

# Approximate outer bounding box of Switzerland + Liechtenstein (with ~2 km margin).
# Coordinates outside this box are unambiguously in DE/AT/FR/IT.
CH_LI_BBOX = (45.80, 5.93, 47.82, 10.52)  # (south, west, north, east)

# Known non-Swiss feed/country id prefixes (docs/engine-contract.md, "Station ids").
NON_SWISS_ID_RE = re.compile(
    r'^(?:st:)?(?:de|at|fr|it|delfi|oebb|wl|vbb|mvv|hvv|rmv|vrr|vrs|vvs|db):',
    re.IGNORECASE,
)


def outside_ch_li(lat, lon):
    if lat is None or lon is None:
        return False
    s, w, n, e = CH_LI_BBOX
    return not (s <= lat <= n and w <= lon <= e)


def has_non_swiss_id(val):
    if not isinstance(val, str) or not val:
        return False
    if NON_SWISS_ID_RE.match(val):
        return True
    # Bare foreign UIC stations in the Swiss feed: e.g. Parent80... (DE), Parent81... (AT)
    m = re.match(r'^(?:st:)?(?:Parent)?(\d{7})$', val)
    if m:
        prefix = m.group(1)[:2]
        if prefix not in ('85',):  # 85 = Switzerland / Liechtenstein
            return True
    return False


def walk_value_non_swiss_reasons(obj, reasons, path=''):
    """Recursively inspect a decoded protobuf dict for non-Swiss trips, stops, or footpaths."""
    if isinstance(obj, dict):
        # Feed field on Trip / RideLeg / Departure
        feed = obj.get('feed')
        if isinstance(feed, str) and feed and feed.lower() != 'ch':
            reasons.add(f'non-swiss feed={feed}')
        # Country field on Place
        country = obj.get('country')
        if isinstance(country, str) and country and country.lower() not in ('ch', 'li'):
            reasons.add(f'non-swiss country={country}')
        # Station / quay / trip / sloid identifiers
        for k in ('stationId', 'stationKey', 'tripId', 'id', 'sloid'):
            v = obj.get(k)
            if has_non_swiss_id(v):
                reasons.add(f'non-swiss {k}={v}')
        # Coordinates: LatLon object {'lat': ..., 'lon': ...}
        if 'lat' in obj and 'lon' in obj and isinstance(obj['lat'], (int, float)) and isinstance(obj['lon'], (int, float)):
            if outside_ch_li(obj['lat'], obj['lon']):
                reasons.add(f'coords outside CH/LI ({obj["lat"]:.4f},{obj["lon"]:.4f})')
        for k, v in obj.items():
            walk_value_non_swiss_reasons(v, reasons, f'{path}.{k}' if path else k)
    elif isinstance(obj, list):
        for i, item in enumerate(obj):
            walk_value_non_swiss_reasons(item, reasons, f'{path}[{i}]')


def only_known_added(method, diff_paths):
    known = set(ADDED.get(method, {}))
    if not known or not diff_paths:
        return False
    for p, va, _vb in diff_paths:
        top = p.split('.')[0].split('[')[0]
        if va != '<absent>' or top not in known:
            return False
    return True


def extract_changed_b_slices(b_ans, diff_paths):
    """Collect the sub-objects in B touched by the differing paths (e.g. differing journeys/legs/results)."""
    slices = []
    # Top-level list indices that differ (journeys[i], results[i], departures[i], vehicles[i], stops[i])
    top_lists = {}
    for p, _va, vb in diff_paths:
        m = re.match(r'^([A-Za-z0-9_]+)\[(\d+)\]', p)
        if m and isinstance(b_ans, dict) and isinstance(b_ans.get(m.group(1)), list):
            top_lists.setdefault(m.group(1), set()).add(int(m.group(2)))
        elif vb != '<absent>':
            slices.append(vb)
    for k, idxs in top_lists.items():
        lst = b_ans[k]
        for idx in sorted(idxs):
            if 0 <= idx < len(lst):
                slices.append(lst[idx])
    return slices if slices else [b_ans]


LINE_COLOUR_RE = re.compile(r'(?:^|\.)line\.(?:color|textColor)$')


def coloured_line(p, va, _vb):
    """A line that had no colour and has one now: the lines the Swiss list of line colours colours
    (docs/line-colours.md), which an engine built without it leaves grey. A colour changed from one to
    another is no such case."""
    return bool(LINE_COLOUR_RE.search(p)) and va in ('', '<absent>')


def classify_row(row):
    method = row['method']
    diff_paths = row.get('diff', [])
    if only_known_added(method, diff_paths):
        return 'known_added', ['known ADDED fields']
    rest = [d for d in diff_paths if not coloured_line(*d)]
    if diff_paths and not rest:
        return 'known_added', ['line colours']
    diff_paths = rest

    b_ans = row.get('b', {})
    # Inspect the differing parts of B first; if a Plan/Search/Reach/etc. differs because B's
    # new/changed journey, leg, stop, place, or footpath involves non-Swiss data, allow it.
    reasons = set()
    for sl in extract_changed_b_slices(b_ans, diff_paths):
        walk_value_non_swiss_reasons(sl, reasons)
    # Also check if a request itself is on/near the border and B replaced a walk/footpath with
    # one outside CH/LI (captured by coords outside CH/LI above). For Plan, if B dropped an A
    # journey or reordered journeys because B inserted a faster non-Swiss journey, checking all
    # of B catches the newly inserted non-Swiss journey too.
    if not reasons and method in ('Plan', 'Search', 'Departures', 'Due', 'Vehicles', 'Reach'):
        walk_value_non_swiss_reasons(b_ans, reasons)

    if reasons:
        return 'allowed_non_swiss', sorted(reasons)[:5]

    # Check if purely added fields not in ADDED
    if diff_paths and all(p[1] == '<absent>' and not p[0].endswith(']') for p in diff_paths):
        return 'unexpected_added_field', [p[0] for p in diff_paths[:5]]

    return 'unexpected_regression', [p[0] for p in diff_paths[:5]]


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument('diffs', help='Path to diffs.jsonl from same.py')
    ap.add_argument('--out', help='Optional JSON summary output path')
    ap.add_argument('--show', type=int, default=20, help='Max sample regressions to print (default: 20)')
    args = ap.parse_args()

    counts = {
        'known_added': 0,
        'allowed_non_swiss': 0,
        'unexpected_added_field': 0,
        'unexpected_regression': 0,
    }
    by_method = {}
    regressions = []
    allowed_samples = []

    with open(args.diffs, encoding='utf-8') as f:
        for line in f:
            if not line.strip():
                continue
            row = json.loads(line)
            cat, reasons = classify_row(row)
            counts[cat] += 1
            m = row['method']
            by_method.setdefault(m, dict.fromkeys(counts, 0))[cat] += 1
            rec = {'id': row['id'], 'method': m, 'category': cat, 'reasons': reasons, 'paths': row.get('paths', 0)}
            if cat in ('unexpected_regression', 'unexpected_added_field'):
                regressions.append(rec)
            elif cat == 'allowed_non_swiss' and len(allowed_samples) < 20:
                allowed_samples.append(rec)

    bad = counts['unexpected_regression'] + counts['unexpected_added_field']
    result = {
        'pass': bad == 0,
        'counts': counts,
        'by_method': by_method,
        'regressions': regressions[:200],
        'allowed_samples': allowed_samples,
    }
    if args.out:
        with open(args.out, 'w', encoding='utf-8', newline='\n') as f:
            json.dump(result, f, indent=2, ensure_ascii=False)

    print(f"DACH Swiss-diff classification: {'PASS' if result['pass'] else 'FAIL'}")
    print(
        f"  known_added={counts['known_added']}  "
        f"allowed_non_swiss={counts['allowed_non_swiss']}  "
        f"unexpected_added_field={counts['unexpected_added_field']}  "
        f"unexpected_regression={counts['unexpected_regression']}"
    )
    for m, mc in sorted(by_method.items()):
        print(
            f"  {m:<12} allowed_non_swiss={mc['allowed_non_swiss']:4}  "
            f"unexpected_added={mc['unexpected_added_field']:3}  "
            f"regression={mc['unexpected_regression']:4}"
        )
    if regressions:
        print(f"\nSample unexpected regressions (showing {min(len(regressions), args.show)} of {len(regressions)}):")
        for r in regressions[: args.show]:
            print(f"  {r['id']} [{r['category']}] ({r['paths']} paths): {r['reasons']}")
    sys.exit(0 if result['pass'] else 1)


if __name__ == '__main__':
    main()
