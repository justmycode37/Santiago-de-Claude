#!/usr/bin/env python3
"""Summarise a Swiss gate run and decide PASS / FAIL.

Reads build logs, serve logs, /proc/<pid>/status snapshots, cache sizes/hashes,
raw GetMeta diff, and alternating same.py runs (best of N) for the reference
engine (main @ 31b4cd9f) and a candidate commit.
"""
import argparse
import hashlib
import json
import os
import re
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from kante_client import Engine, KanteError  # noqa: E402
from compare.same import ADDED, BUILD, IGNORED, diff as json_diff  # noqa: E402


MEM_LIMIT_RATIO = 1.05
LAT_LIMIT_RATIO = 1.05
START_LIMIT_RATIO = 1.05
# Sub-millisecond methods fluctuate by 0.1-0.3 ms even between two identical runs;
# enforce the strict 5% gate on Plan and on any method with > 0.5 ms absolute regression.
LAT_ABS_NOISE_MS = 0.5


def parse_proc_status(path):
    """Parse /proc/<pid>/status snapshot saved to a file -> dict of MB floats."""
    if not path or not os.path.exists(path):
        return None
    out = {}
    with open(path, encoding='utf-8', errors='replace') as f:
        for line in f:
            m = re.match(r'^(VmRSS|RssAnon|RssFile|RssShmem|VmHWM):\s+(\d+)\s+kB', line)
            if m:
                out[m.group(1)] = round(int(m.group(2)) / 1024.0, 1)
    return out or None


def parse_serve_log(path):
    """Extract ready_s, warm_s, start_private_mb, start_file_mb, last_mem_line from serve.log."""
    info = {
        'ready_s': None,
        'warm_s': None,
        'start_private_mb': None,
        'start_file_mb': None,
        'start_heap_mb': None,
        'last_scratch': None,
        'last_mem': None,
    }
    if not path or not os.path.exists(path):
        return info
    with open(path, encoding='utf-8', errors='replace') as f:
        for line in f:
            m = re.search(r'ready in ([0-9.]+)s:', line)
            if m and info['ready_s'] is None:
                info['ready_s'] = float(m.group(1))
            m = re.search(r'warm: .*? in ([0-9.]+)\s*s', line)
            if m and info['warm_s'] is None:
                info['warm_s'] = float(m.group(1))
            m = re.search(
                r'memory: heap (\d+) MB .*?private (\d+) MB, file-backed (\d+) MB',
                line,
            )
            if m:
                if info['start_private_mb'] is None:
                    info['start_heap_mb'] = int(m.group(1))
                    info['start_private_mb'] = int(m.group(2))
                    info['start_file_mb'] = int(m.group(3))
                info['last_mem'] = line.strip()
            if 'scratch:' in line:
                info['last_scratch'] = line.strip()
    return info


def parse_time_v(path):
    """Extract wall time, user/sys time, max RSS MB, exit status from /usr/bin/time -v log."""
    info = {
        'wall_s': None,
        'wall_str': None,
        'max_rss_mb': None,
        'major_faults': None,
        'exit_status': None,
        'steps': [],
    }
    if not path or not os.path.exists(path):
        return info
    with open(path, encoding='utf-8', errors='replace') as f:
        for line in f:
            m = re.search(r'== (\S+) done in ([0-9.]+)s', line)
            if m:
                info['steps'].append({'step': m.group(1), 'secs': float(m.group(2))})
            m = re.search(r'Elapsed \(wall clock\) time \([^)]*\):\s*(\S+)', line)
            if m:
                s = m.group(1)
                info['wall_str'] = s
                parts = [float(x) for x in s.split(':')]
                if len(parts) == 3:
                    info['wall_s'] = round(parts[0] * 3600 + parts[1] * 60 + parts[2], 2)
                elif len(parts) == 2:
                    info['wall_s'] = round(parts[0] * 60 + parts[1], 2)
            m = re.search(r'Maximum resident set size \(kbytes\):\s*(\d+)', line)
            if m:
                info['max_rss_mb'] = round(int(m.group(1)) / 1024.0, 1)
            m = re.search(r'Major \(requiring I/O\) page faults:\s*(\d+)', line)
            if m:
                info['major_faults'] = int(m.group(1))
            m = re.search(r'Exit status:\s*(\d+)', line)
            if m:
                info['exit_status'] = int(m.group(1))
    return info


def sha256_file(path):
    h = hashlib.sha256()
    with open(path, 'rb') as f:
        while True:
            chunk = f.read(1 << 20)
            if not chunk:
                break
            h.update(chunk)
    return h.hexdigest()


# Build-only caches stay on the build host / are not loaded by `kante serve`
BUILD_ONLY_CACHES = {'shapes-net.bin', 'links-cache.bin'}


def compare_caches(ref_dir, cand_dir):
    """Compare built/ cache files by size and byte equality (SHA-256), splitting deploy set vs build-only."""
    ref_p = Path(ref_dir)
    cand_p = Path(cand_dir)
    names = sorted(
        {p.name for p in ref_p.iterdir() if p.is_file()}
        | {p.name for p in cand_p.iterdir() if p.is_file()}
    )
    rows = []
    ref_total = 0
    cand_total = 0
    ref_deploy = 0
    cand_deploy = 0
    cand_build_only = 0
    for name in names:
        rf = ref_p / name
        cf = cand_p / name
        rs = rf.stat().st_size if rf.exists() else None
        cs = cf.stat().st_size if cf.exists() else None
        is_build_only = name in BUILD_ONLY_CACHES
        if rs is not None:
            ref_total += rs
            if not is_build_only:
                ref_deploy += rs
        if cs is not None:
            cand_total += cs
            if is_build_only:
                cand_build_only += cs
            else:
                cand_deploy += cs
        if rs is None:
            status = 'new (build-only)' if is_build_only else 'new'
        elif cs is None:
            status = 'removed'
        elif rs != cs:
            status = 'changed'
        else:
            status = 'identical' if sha256_file(rf) == sha256_file(cf) else 'same-size-diff'
        rows.append({
            'file': name,
            'ref_mb': round(rs / (1024 * 1024), 2) if rs is not None else None,
            'cand_mb': round(cs / (1024 * 1024), 2) if cs is not None else None,
            'build_only': is_build_only,
            'status': status,
        })
    return {
        'ref_total_mb': round(ref_total / (1024 * 1024), 1),
        'cand_total_mb': round(cand_total / (1024 * 1024), 1),
        'ref_deploy_mb': round(ref_deploy / (1024 * 1024), 1),
        'cand_deploy_mb': round(cand_deploy / (1024 * 1024), 1),
        'cand_build_only_mb': round(cand_build_only / (1024 * 1024), 1),
        'files': rows,
    }


def classify_diffs(diffs_path):
    """Split same.py diffs.jsonl into added-only fields vs changed answers."""
    added_only = []
    changed = []
    if not diffs_path or not os.path.exists(diffs_path):
        return {'added_only': added_only, 'changed': changed}
    with open(diffs_path, encoding='utf-8') as f:
        for line in f:
            if not line.strip():
                continue
            row = json.loads(line)
            paths = row.get('diff', [])
            is_added_only = bool(paths) and all(
                p[1] == '<absent>' and not p[0].endswith(']')
                for p in paths
            )
            entry = {
                'id': row['id'],
                'method': row['method'],
                'paths': row.get('paths', len(paths)),
                'sample_paths': [p[0] for p in paths[:5]],
            }
            if is_added_only:
                added_only.append(entry)
            else:
                changed.append(entry)
    return {'added_only': added_only, 'changed': changed}


def probe_raw_meta(ref_url, cand_url):
    """Compare raw GetMeta (without ADDED stripping) to classify added API fields."""
    if not ref_url or not cand_url:
        return None
    try:
        a = Engine(ref_url).ask('GetMeta', {}, 30)
        b = Engine(cand_url).ask('GetMeta', {}, 30)
    except Exception as e:
        return {'error': str(e)}
    for k in BUILD.get('GetMeta', {}):
        a.pop(k, None)
        b.pop(k, None)
    raw = json_diff(a, b)
    known_added = []
    other_added = []
    changed = []
    known_keys = set(ADDED.get('GetMeta', {}))
    for path, va, vb in raw:
        top = path.split('.')[0].split('[')[0]
        if va == '<absent>' and top in known_keys:
            known_added.append(path)
        elif va == '<absent>':
            other_added.append(path)
        else:
            changed.append([path, va, vb])
    return {
        'known_added': known_added,
        'other_added': other_added,
        'changed': changed,
    }


def best_of_runs(runs_meta):
    """Aggregate median-of-occasions p50/p95 and paired-difference medians + 95% CIs across runs."""
    methods = []
    ref_p50, ref_p95 = {}, {}
    cand_p50, cand_p95 = {}, {}
    paired_med, paired_lo, paired_hi = {}, {}, {}
    paired_pct, paired_lo_pct, paired_hi_pct = {}, {}, {}
    load_notes = []
    for r in runs_meta:
        summary_path = r['summary']
        if not os.path.exists(summary_path):
            continue
        with open(summary_path, encoding='utf-8') as f:
            s = json.load(f)
        swapped = r.get('swapped', False)
        load_notes.append({
            'run': r['run'],
            'order': 'interleaved' if r.get('interleaved') else ('cand-then-ref' if swapped else 'ref-then-cand'),
            'ref_cpus': r.get('ref_cpus'),
            'cand_cpus': r.get('cand_cpus'),
            'load_before': r.get('load_before'),
            'load_after': r.get('load_after'),
            'seconds': s.get('seconds'),
        })
        for m, ms in s['methods'].items():
            if m not in methods:
                methods.append(m)
            la = ms['latency_ms_a']
            lb = ms['latency_ms_b']
            l_ref, l_cand = (lb, la) if swapped else (la, lb)
            ref_p50.setdefault(m, []).append(l_ref['p50'])
            ref_p95.setdefault(m, []).append(l_ref['p95'])
            cand_p50.setdefault(m, []).append(l_cand['p50'])
            cand_p95.setdefault(m, []).append(l_cand['p95'])
            pd = ms.get('paired_diff_ms')
            if pd:
                sign = -1.0 if swapped else 1.0
                paired_med.setdefault(m, []).append(round(sign * pd['median_ms'], 3))
                lo_v = round(sign * (pd['ci95_high_ms'] if swapped else pd['ci95_low_ms']), 3)
                hi_v = round(sign * (pd['ci95_low_ms'] if swapped else pd['ci95_high_ms']), 3)
                paired_lo.setdefault(m, []).append(lo_v)
                paired_hi.setdefault(m, []).append(hi_v)
                if 'median_pct' in pd:
                    paired_pct.setdefault(m, []).append(round(sign * pd['median_pct'], 1))
                    paired_lo_pct.setdefault(m, []).append(round(sign * (pd['ci95_high_pct'] if swapped else pd['ci95_low_pct']), 1))
                    paired_hi_pct.setdefault(m, []).append(round(sign * (pd['ci95_low_pct'] if swapped else pd['ci95_high_pct']), 1))

    table = {}
    for m in methods:
        rp50_sorted = sorted(ref_p50[m])
        rp95_sorted = sorted(ref_p95[m])
        cp50_sorted = sorted(cand_p50[m])
        cp95_sorted = sorted(cand_p95[m])
        mid = len(rp50_sorted) // 2
        rp50 = rp50_sorted[mid]
        rp95 = rp95_sorted[mid]
        cp50 = cp50_sorted[mid]
        cp95 = cp95_sorted[mid]
        row = {
            'ref_p50': rp50,
            'cand_p50': cp50,
            'ratio_p50': round(cp50 / rp50, 3) if rp50 > 0 else None,
            'ref_p95': rp95,
            'cand_p95': cp95,
            'ratio_p95': round(cp95 / rp95, 3) if rp95 > 0 else None,
            'best_ref_p50': rp50_sorted[0],
            'best_cand_p50': cp50_sorted[0],
            'best_ref_p95': rp95_sorted[0],
            'best_cand_p95': cp95_sorted[0],
            'all_ref_p50': ref_p50[m],
            'all_cand_p50': cand_p50[m],
            'all_ref_p95': ref_p95[m],
            'all_cand_p95': cand_p95[m],
        }
        if m in paired_med and paired_med[m]:
            pm_idx = len(paired_med[m]) // 2
            row['paired_median_ms'] = sorted(paired_med[m])[pm_idx]
            row['paired_ci95_low_ms'] = sorted(paired_lo[m])[pm_idx]
            row['paired_ci95_high_ms'] = sorted(paired_hi[m])[pm_idx]
            row['all_paired_median_ms'] = paired_med[m]
            if m in paired_pct and paired_pct[m]:
                row['paired_median_pct'] = sorted(paired_pct[m])[pm_idx]
                row['paired_ci95_low_pct'] = sorted(paired_lo_pct[m])[pm_idx]
                row['paired_ci95_high_pct'] = sorted(paired_hi_pct[m])[pm_idx]
        table[m] = row
    return table, load_notes


def pct_str(cand, ref):
    if cand is None or ref is None or ref == 0:
        return 'n/a'
    delta = (cand / ref - 1.0) * 100.0
    return f'{delta:+.1f}%'


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument('--commit', required=True)
    ap.add_argument('--work', required=True)
    ap.add_argument('--ref-url', required=True)
    ap.add_argument('--cand-url', default='')
    ap.add_argument('--ref-dir', required=True)
    ap.add_argument('--cand-dir', required=True)
    ap.add_argument('--runs-json', required=True)
    ap.add_argument('--out', required=True)
    args = ap.parse_args()

    work = Path(args.work)
    ref_dir = Path(args.ref_dir)
    cand_dir = Path(args.cand_dir)

    with open(args.runs_json, encoding='utf-8') as f:
        runs_meta = json.load(f)

    build_info = parse_time_v(work / 'build.log')
    incr_info = parse_time_v(work / 'build-incr.log') if (work / 'build-incr.log').exists() else None
    cold_first = json.load(open(work / 'cold-first.json', encoding='utf-8')) if (work / 'cold-first.json').exists() else None
    ref_build_info = parse_time_v(ref_dir.parent / 'build-ch-main.log')
    cargo_info = parse_time_v(work / 'cargo.log')
    ref_serve = parse_serve_log(ref_dir / 'serve.log')
    cand_serve = parse_serve_log(work / 'serve.log')

    mem = {
        'ref_start_log': {
            'RssAnon': ref_serve['start_private_mb'],
            'RssFile': ref_serve['start_file_mb'],
        },
        'cand_start_log': {
            'RssAnon': cand_serve['start_private_mb'],
            'RssFile': cand_serve['start_file_mb'],
        },
        'cand_start_proc': parse_proc_status(work / 'mem-cand-start.txt'),
        'ref_before': parse_proc_status(work / 'mem-ref-before.txt'),
        'cand_after': parse_proc_status(work / 'mem-cand-after.txt'),
        'ref_after': parse_proc_status(work / 'mem-ref-after.txt'),
        'cand_idle': parse_proc_status(work / 'mem-cand-idle.txt'),
        'ref_idle': parse_proc_status(work / 'mem-ref-idle.txt'),
    }

    first_run = runs_meta[0]
    first_summary = json.load(open(first_run['summary'], encoding='utf-8'))
    diffs = classify_diffs(first_run['diffs'])
    meta_diff = probe_raw_meta(args.ref_url, args.cand_url) if args.cand_url else None
    lat_table, load_notes = best_of_runs(runs_meta)
    caches = compare_caches(ref_dir / 'built', cand_dir / 'built')

    # Gate checks
    failures = []
    warnings = []

    if first_summary['total'].get('errors_a', 0) > 0 or first_summary['total'].get('errors_b', 0) > 0:
        failures.append(
            f"RPC errors during comparison: ref={first_summary['total'].get('errors_a', 0)}, "
            f"cand={first_summary['total'].get('errors_b', 0)}"
        )
    if len(diffs['changed']) > 0:
        failures.append(f"{len(diffs['changed'])} requests have changed answers")
    if len(diffs['added_only']) > 0:
        failures.append(
            f"{len(diffs['added_only'])} requests have unexpected added-only fields (not in same.py ADDED)"
        )
    if meta_diff and meta_diff.get('other_added'):
        failures.append(f"GetMeta has unlisted added fields: {meta_diff['other_added']}")
    if meta_diff and meta_diff.get('changed'):
        failures.append(f"GetMeta has changed fields: {[c[0] for c in meta_diff['changed']]}")

    # Check private memory (RssAnon): start, after request set, idle
    def check_mem(label, c_val, r_val):
        if c_val is None or r_val is None or r_val <= 0:
            warnings.append(f'missing memory sample for {label}')
            return
        if c_val > r_val * MEM_LIMIT_RATIO:
            failures.append(
                f'private memory ({label}) {c_val:.1f} MB vs ref {r_val:.1f} MB ({pct_str(c_val, r_val)} > +5%)'
            )

    check_mem('start', mem['cand_start_log']['RssAnon'], mem['ref_start_log']['RssAnon'])
    if mem['cand_after'] and mem['ref_after']:
        check_mem('after', mem['cand_after']['RssAnon'], mem['ref_after']['RssAnon'])
    if mem['cand_idle'] and mem['ref_idle']:
        check_mem('idle', mem['cand_idle']['RssAnon'], mem['ref_idle']['RssAnon'])

    # Start time
    if cand_serve['ready_s'] is not None and ref_serve['ready_s'] is not None:
        if cand_serve['ready_s'] > ref_serve['ready_s'] * START_LIMIT_RATIO and (
            cand_serve['ready_s'] - ref_serve['ready_s'] > 0.25
        ):
            failures.append(
                f"start time {cand_serve['ready_s']:.2f}s vs ref {ref_serve['ready_s']:.2f}s "
                f"({pct_str(cand_serve['ready_s'], ref_serve['ready_s'])} > +5%)"
            )

    # Latency
    max_load = 0.0
    for ln in load_notes:
        for k in ('load_before', 'load_after'):
            v = ln.get(k) or ''
            if v:
                try:
                    max_load = max(max_load, float(v.split()[0]))
                except ValueError:
                    pass
    under_load = max_load >= 2.0

    for m, row in lat_table.items():
        if 'paired_median_ms' in row:
            p_lo_ms = row['paired_ci95_low_ms']
            p_med_ms = row['paired_median_ms']
            p_hi_ms = row['paired_ci95_high_ms']
            p_lo_pct = row.get('paired_ci95_low_pct', 0.0)
            p_med_pct = row.get('paired_median_pct', 0.0)
            # Load-robust paired gate: fail when the 95% CI lower bound itself exceeds +5% AND (> 0.5 ms or Plan)
            if p_lo_pct > 5.0 and (m == 'Plan' or p_lo_ms > LAT_ABS_NOISE_MS):
                failures.append(
                    f'paired latency {m} {p_med_ms:+.2f} ms (95% CI [{p_lo_ms:+.2f}, {p_hi_ms:+.2f}] ms, '
                    f'{p_med_pct:+.1f}%, CI low {p_lo_pct:+.1f}% > +5%)'
                )
            elif p_med_pct > 5.0 and (m == 'Plan' or p_med_ms > LAT_ABS_NOISE_MS):
                warnings.append(
                    f'paired latency {m} {p_med_ms:+.2f} ms ({p_med_pct:+.1f}%), '
                    f'95% CI [{p_lo_ms:+.2f}, {p_hi_ms:+.2f}] ms crosses +5%/0 (load noise or borderline)'
                )
        else:
            for stat in ('p50', 'p95'):
                r_v = row[f'ref_{stat}']
                c_v = row[f'cand_{stat}']
                if r_v > 0 and c_v > r_v * LAT_LIMIT_RATIO:
                    delta_ms = c_v - r_v
                    if m == 'Plan' or delta_ms > LAT_ABS_NOISE_MS:
                        msg = (
                            f'latency {m} {stat} {c_v:.1f} ms vs ref {r_v:.1f} ms '
                            f'({pct_str(c_v, r_v)}, +{delta_ms:.1f} ms)'
                        )
                        if under_load:
                            warnings.append(msg + f' [TAKEN UNDER LOAD: max 1m loadavg {max_load:.2f}; re-measure quiet]')
                        else:
                            failures.append(msg)
                    else:
                        warnings.append(
                            f'latency {m} {stat} {c_v:.1f} vs {r_v:.1f} ms (+{delta_ms:.1f} ms, sub-ms noise)'
                        )

    if cold_first:
        cf_ref = (cold_first.get('ref') or {}).get('first_request_ms') or {}
        cf_cand = (cold_first.get('cand') or {}).get('first_request_ms') or {}
        for key in ('Plan_first', 'Plan_new_day'):
            rv, cv = cf_ref.get(key), cf_cand.get(key)
            if rv and cv and cv > max(rv * 1.5, rv + 250.0):
                failures.append(
                    f'cold-start {key} latency regressed: cand {cv:.1f} ms vs ref {rv:.1f} ms '
                    f'(deferred start-up work on first request)'
                )
        r_p1 = ((cold_first.get('ref') or {}).get('rss_after_first_plan') or {}).get('RssAnon')
        c_p1 = ((cold_first.get('cand') or {}).get('rss_after_first_plan') or {}).get('RssAnon')
        if r_p1 and c_p1 and c_p1 > r_p1 * MEM_LIMIT_RATIO:
            failures.append(
                f'private memory (after first Plan) {c_p1:.1f} MB vs ref {r_p1:.1f} MB ({pct_str(c_p1, r_p1)} > +5%)'
            )

    geom_tol_info = first_summary.get('geom_tol')
    report = {
        'commit': args.commit,
        'pass': len(failures) == 0,
        'failures': failures,
        'warnings': warnings,
        'under_load': under_load,
        'max_load_1m': max_load,
        'cold_first': cold_first,
        'answers': {
            'total': first_summary['total'],
            'geom_tol': geom_tol_info,
            'changed_count': len(diffs['changed']),
            'added_only_count': len(diffs['added_only']),
            'changed_by_method': {},
            'added_only_by_method': {},
            'meta_raw': meta_diff,
            'sample_changed': diffs['changed'][:50],
            'sample_added_only': diffs['added_only'][:50],
        },
        'memory_mb': mem,
        'start_time_s': {
            'ref_ready': ref_serve['ready_s'],
            'cand_ready': cand_serve['ready_s'],
            'ref_warm': ref_serve['warm_s'],
            'cand_warm': cand_serve['warm_s'],
            'cand_last_scratch': cand_serve['last_scratch'],
        },
        'latency_ms': lat_table,
        'runs': load_notes,
        'build': {
            'cargo': cargo_info,
            'cand': build_info,
            'cand_incremental': incr_info,
            'ref': ref_build_info,
        },
        'caches': caches,
    }
    for d in diffs['changed']:
        report['answers']['changed_by_method'][d['method']] = (
            report['answers']['changed_by_method'].get(d['method'], 0) + 1
        )
    for d in diffs['added_only']:
        report['answers']['added_only_by_method'][d['method']] = (
            report['answers']['added_only_by_method'].get(d['method'], 0) + 1
        )

    with open(args.out, 'w', encoding='utf-8', newline='\n') as f:
        json.dump(report, f, indent=2, ensure_ascii=False)

    # Human-readable summary
    print('=' * 78)
    print(f"SWISS GATE: {args.commit}  ->  {'PASS' if report['pass'] else 'FAIL'}")
    print('=' * 78)

    tot = first_summary['total']
    print(
        f"Answers ({tot['count']} requests): "
        f"exact={tot.get('identical', 0)}, "
        f"within_geom_tol={tot.get('within_tol', 0)}, "
        f"accepted_known={tot.get('accepted', 0)}, "
        f"unaccepted={len(diffs['changed'])}, "
        f"unexpected_added_only={len(diffs['added_only'])}, "
        f"errors ref/cand={tot['errors_a']}/{tot['errors_b']}"
    )
    if geom_tol_info:
        path_tol = geom_tol_info.get('path_tol_m', geom_tol_info['tol_m'])
        print(
            f"  Geometry tolerance (lines <= {path_tol} m, positions <= {geom_tol_info['tol_m']} m, "
            f"headings <= {geom_tol_info['tol_deg']} deg): "
            f"{geom_tol_info['within_tol_requests']} within tol, "
            f"{geom_tol_info.get('accepted_requests', 0)} accepted known"
        )
        for k, ds in (geom_tol_info.get('deviations') or {}).items():
            if ds:
                print(
                    f"    {k:<16} n={ds['count']:5}  p50={ds['p50']}  p95={ds['p95']}  max={ds['max']}  "
                    f"(worst: {ds['worst_id']} {ds['worst_path']})"
                )
        if geom_tol_info.get('unaccepted_hops'):
            print("  Unaccepted moved hops:")
            for h in geom_tol_info['unaccepted_hops']:
                print(
                    f"    [{h['verdict']}] {h['max_m']:7.2f} m  {h['mode']:<5} {h['line']:<8} "
                    f"{h['from']} -> {h['to']}  reqs={h['requests'][:5]}"
                )
    if meta_diff:
        print(
            f"  GetMeta known added fields (same.py ADDED): {meta_diff.get('known_added', [])}"
        )
        if meta_diff.get('other_added'):
            print(f"  GetMeta UNLISTED added fields: {meta_diff['other_added']}")
        if meta_diff.get('changed'):
            print(f"  GetMeta changed fields: {meta_diff['changed']}")
    if diffs['changed']:
        print(f"  Changed by method: {report['answers']['changed_by_method']}")
        for s in diffs['changed'][:10]:
            print(f"    {s['id']} ({s['paths']} paths): {s['sample_paths']}")
    if diffs['added_only']:
        print(f"  Unexpected added-only by method: {report['answers']['added_only_by_method']}")

    print('\nStart time & memory (MB):')
    print(
        f"  ready:      ref={ref_serve['ready_s']}s  cand={cand_serve['ready_s']}s  "
        f"({pct_str(cand_serve['ready_s'], ref_serve['ready_s'])})"
    )
    print(
        f"  warm:       ref={ref_serve['warm_s']}s  cand={cand_serve['warm_s']}s"
    )
    print(
        f"  start:      RssAnon ref={mem['ref_start_log']['RssAnon']} cand={mem['cand_start_log']['RssAnon']} "
        f"({pct_str(mem['cand_start_log']['RssAnon'], mem['ref_start_log']['RssAnon'])})  "
        f"RssFile ref={mem['ref_start_log']['RssFile']} cand={mem['cand_start_log']['RssFile']}"
    )
    for phase in ('after', 'idle'):
        rm = mem[f'ref_{phase}']
        cm = mem[f'cand_{phase}']
        if rm and cm:
            print(
                f"  {phase:<10}  RssAnon ref={rm['RssAnon']} cand={cm['RssAnon']} "
                f"({pct_str(cm['RssAnon'], rm['RssAnon'])})  "
                f"RssFile ref={rm['RssFile']} cand={cm['RssFile']} "
                f"({pct_str(cm['RssFile'], rm['RssFile'])})"
            )
    if cand_serve['last_scratch']:
        print(f"  {cand_serve['last_scratch']}")
    if cold_first:
        cfr, cfc = cold_first.get('ref') or {}, cold_first.get('cand') or {}
        print('\nCold-start first-request probe (deferred work check):')
        print(
            f"  ready:        ref={cfr.get('ready_log_s')}s  cand={cfc.get('ready_log_s')}s  |  "
            f"RssAnon start: ref={(cfr.get('rss_start') or {}).get('RssAnon')} MB  cand={(cfc.get('rss_start') or {}).get('RssAnon')} MB"
        )
        print(
            f"  after Plan1:  RssAnon ref={(cfr.get('rss_after_first_plan') or {}).get('RssAnon')} MB  "
            f"cand={(cfc.get('rss_after_first_plan') or {}).get('RssAnon')} MB  |  "
            f"new-day RssAnon: ref={(cfr.get('rss_after_new_day_plan') or {}).get('RssAnon')} MB  "
            f"cand={(cfc.get('rss_after_new_day_plan') or {}).get('RssAnon')} MB"
        )
        rfm, cfm = cfr.get('first_request_ms') or {}, cfc.get('first_request_ms') or {}
        for k in ('Plan_first', 'Plan_second', 'Plan_new_day', 'Vehicles', 'Departures', 'Due', 'PlanWalk', 'Search'):
            if k in rfm and k in cfm:
                print(f"  first {k:<12} ref={rfm[k]:8.1f} ms  cand={cfm[k]:8.1f} ms  ({pct_str(cfm[k], rfm[k])})")

    has_paired = any('paired_median_ms' in r for r in lat_table.values())
    print(
        f"\nLatency median-of-{len(load_notes)} {'paired interleaved' if has_paired else 'alternating'} occasions (ms)"
        + f"  [max 1m loadavg {max_load:.2f}]"
        + ':'
    )
    if has_paired:
        print(f"  {'Method':<12} {'Ref p50':>7} {'Cand p50':>8}  {'Paired med':>10} {'95% CI (ms)':>19} {'Paired %':>9}  {'Ref p95':>7} {'Cand p95':>8}")
        for m, row in lat_table.items():
            ci_s = f"[{row['paired_ci95_low_ms']:+.2f}, {row['paired_ci95_high_ms']:+.2f}]" if 'paired_median_ms' in row else 'n/a'
            pm_s = f"{row['paired_median_ms']:+.2f}" if 'paired_median_ms' in row else 'n/a'
            pp_s = f"{row['paired_median_pct']:+.1f}%" if 'paired_median_pct' in row else 'n/a'
            print(
                f"  {m:<12} {row['ref_p50']:7.1f} {row['cand_p50']:8.1f}  {pm_s:>10} {ci_s:>19} {pp_s:>9}  "
                f"{row['ref_p95']:7.1f} {row['cand_p95']:8.1f}"
            )
    else:
        print(f"  {'Method':<12} {'Ref p50':>8} {'Cand p50':>9} {'Delta':>7}   {'Ref p95':>8} {'Cand p95':>9} {'Delta':>7}")
        for m, row in lat_table.items():
            print(
                f"  {m:<12} {row['ref_p50']:8.1f} {row['cand_p50']:9.1f} {pct_str(row['cand_p50'], row['ref_p50']):>7}   "
                f"{row['ref_p95']:8.1f} {row['cand_p95']:9.1f} {pct_str(row['cand_p95'], row['ref_p95']):>7}"
            )

    print('\nBuild & caches:')
    print(
        f"  cargo build: wall={cargo_info['wall_str']} max_rss={cargo_info['max_rss_mb']} MB"
    )
    print(
        f"  kante build: wall={build_info['wall_str']} (ref {ref_build_info['wall_str']})  "
        f"max_rss={build_info['max_rss_mb']} MB (ref {ref_build_info['max_rss_mb']} MB)"
    )
    if build_info['steps']:
        steps_s = ', '.join(f"{x['step']} {x['secs']:.1f}s" for x in build_info['steps'])
        print(f"  cold steps:  {steps_s}")
    if incr_info and incr_info.get('steps'):
        isteps = ', '.join(f"{x['step']} {x['secs']:.1f}s" for x in incr_info['steps'])
        print(f"  incr build:  wall={incr_info['wall_str']}  steps: {isteps}")
    print(
        f"  deploy set:  ref={caches['ref_deploy_mb']} MB  cand={caches['cand_deploy_mb']} MB "
        f"({pct_str(caches['cand_deploy_mb'], caches['ref_deploy_mb'])})  "
        f"[build-only: {caches['cand_build_only_mb']} MB; total built/: {caches['cand_total_mb']} MB]"
    )
    for c in caches['files']:
        if c['status'] != 'identical':
            print(
                f"    {c['file']:<22} {c['status']:<15} ref={c['ref_mb']} MB  cand={c['cand_mb']} MB"
            )
    same_cnt = sum(1 for c in caches['files'] if c['status'] == 'identical')
    print(f"    ({same_cnt} cache files byte-identical to reference)")

    if warnings:
        print('\nWarnings:')
        for w in warnings:
            print(f'  - {w}')
    if failures:
        print('\nFAILURES:')
        for fail in failures:
            print(f'  * {fail}')

    sys.exit(0 if report['pass'] else 1)


if __name__ == '__main__':
    main()
