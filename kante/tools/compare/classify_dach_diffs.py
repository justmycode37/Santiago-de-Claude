#!/usr/bin/env python3
"""Classify differences in same.py's diffs.jsonl when comparing a Swiss-only engine (A)
against a DACH engine (B) on Swiss requests. Exits 0 iff regressions == 0."""
import argparse, json, re, sys
from same import ADDED

CH_LI_BBOX = (45.80, 5.93, 47.82, 10.52)  # outer CH+LI bbox with ~2 km margin
NON_SWISS_ID_RE = re.compile(r'^(?:st:)?(?:de|at|fr|it|delfi|oebb|wl|vbb|mvv|hvv|rmv|vrr|vrs|vvs|db):', re.I)
UIC_RE = re.compile(r'^(?:st:)?(?:Parent)?(\d{7})$')
LINE_COLOUR_RE = re.compile(r'(?:^|\.)line\.(?:color|textColor)$')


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
    m = UIC_RE.match(val)
    return bool(m and not m.group(1).startswith('85'))


def walk_value_non_swiss_reasons(obj, reasons, path=''):
    if isinstance(obj, dict):
        feed, country = obj.get('feed'), obj.get('country')
        if isinstance(feed, str) and feed and feed.lower() != 'ch':
            reasons.add(f'non-swiss feed={feed}')
        if isinstance(country, str) and country and country.lower() not in ('ch', 'li'):
            reasons.add(f'non-swiss country={country}')
        for k in ('stationId', 'stationKey', 'tripId', 'id', 'sloid'):
            if has_non_swiss_id(obj.get(k)):
                reasons.add(f'non-swiss {k}={obj[k]}')
        if isinstance(obj.get('lat'), (int, float)) and isinstance(obj.get('lon'), (int, float)) and outside_ch_li(obj['lat'], obj['lon']):
            reasons.add(f'coords outside CH/LI ({obj["lat"]:.4f},{obj["lon"]:.4f})')
        for k, v in obj.items():
            walk_value_non_swiss_reasons(v, reasons, f'{path}.{k}' if path else k)
    elif isinstance(obj, list):
        for i, item in enumerate(obj):
            walk_value_non_swiss_reasons(item, reasons, f'{path}[{i}]')


def only_known_added(method, diff_paths):
    known = set(ADDED.get(method, {}))
    return bool(known and diff_paths) and all(va == '<absent>' and p.split('.')[0].split('[')[0] in known for p, va, _ in diff_paths)


def extract_changed_b_slices(b_ans, diff_paths):
    slices, top_lists = [], {}
    for p, _va, vb in diff_paths:
        m = re.match(r'^([A-Za-z0-9_]+)\[(\d+)\]', p)
        if m and isinstance(b_ans, dict) and isinstance(b_ans.get(m.group(1)), list):
            top_lists.setdefault(m.group(1), set()).add(int(m.group(2)))
        elif vb != '<absent>':
            slices.append(vb)
    for k, idxs in top_lists.items():
        lst = b_ans[k]
        slices.extend(lst[i] for i in sorted(idxs) if 0 <= i < len(lst))
    return slices or [b_ans]


def coloured_line(p, va, _vb):
    return bool(LINE_COLOUR_RE.search(p)) and va in ('', '<absent>')


def classify_row(row):
    method, diff_paths = row['method'], row.get('diff', [])
    if only_known_added(method, diff_paths):
        return 'known_added', ['known ADDED fields']
    rest = [d for d in diff_paths if not coloured_line(*d)]
    if diff_paths and not rest:
        return 'known_added', ['line colours']
    diff_paths, b_ans, reasons = rest, row.get('b', {}), set()
    for sl in extract_changed_b_slices(b_ans, diff_paths):
        walk_value_non_swiss_reasons(sl, reasons)
    if not reasons and method in ('Plan', 'Search', 'Departures', 'Due', 'Vehicles', 'Reach'):
        walk_value_non_swiss_reasons(b_ans, reasons)
    if reasons:
        return 'allowed_non_swiss', sorted(reasons)[:5]
    if diff_paths and all(p[1] == '<absent>' and not p[0].endswith(']') for p in diff_paths):
        return 'unexpected_added_field', [p[0] for p in diff_paths[:5]]
    return 'unexpected_regression', [p[0] for p in diff_paths[:5]]


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument('diffs', help='Path to diffs.jsonl from same.py')
    ap.add_argument('--out', help='Optional JSON summary output path')
    ap.add_argument('--show', type=int, default=20, help='Max sample regressions to print (default: 20)')
    args = ap.parse_args()

    counts = dict.fromkeys(('known_added', 'allowed_non_swiss', 'unexpected_added_field', 'unexpected_regression'), 0)
    by_method, regressions, allowed_samples = {}, [], []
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
    result = {'pass': bad == 0, 'counts': counts, 'by_method': by_method, 'regressions': regressions[:200], 'allowed_samples': allowed_samples}
    if args.out:
        with open(args.out, 'w', encoding='utf-8', newline='\n') as f:
            json.dump(result, f, indent=2, ensure_ascii=False)
    print(f"DACH Swiss-diff classification: {'PASS' if result['pass'] else 'FAIL'}")
    print('  ' + '  '.join(f'{k}={v}' for k, v in counts.items()))
    for m, mc in sorted(by_method.items()):
        print(f"  {m:<12} allowed_non_swiss={mc['allowed_non_swiss']:4}  unexpected_added={mc['unexpected_added_field']:3}  regression={mc['unexpected_regression']:4}")
    if regressions:
        print(f"\nSample unexpected regressions (showing {min(len(regressions), args.show)} of {len(regressions)}):")
        for r in regressions[:args.show]:
            print(f"  {r['id']} [{r['category']}] ({r['paths']} paths): {r['reasons']}")
    sys.exit(0 if result['pass'] else 1)


if __name__ == '__main__':
    main()
