#!/usr/bin/env python3
"""Measure cold-start first-request latency and private memory after the first Plan
for both the main reference engine and a candidate engine.

Guards against start-up cost deferral (e.g. moving warm_up / OnceLock work from startup
onto the first Plan or first Plan on a new service day).
"""
import argparse
import json
import os
import re
import signal
import socket
import subprocess
import sys
import time
import urllib.request
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from compare.same import call as rpc_call  # noqa: E402


def find_free_port(start=8180, end=8299):
    used = {8101, 8137, 8141}
    try:
        out = subprocess.check_output(['ss', '-ltn'], text=True)
        for line in out.splitlines():
            for tok in line.split():
                if ':' in tok and tok.rsplit(':', 1)[-1].isdigit():
                    used.add(int(tok.rsplit(':', 1)[-1]))
    except Exception:
        pass
    for p in range(start, end):
        if p in used:
            continue
        s = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        try:
            s.bind(('127.0.0.1', p))
            return p
        except OSError:
            pass
        finally:
            s.close()
    raise RuntimeError('no free port')


def read_rss(pid):
    out = {}
    try:
        with open(f'/proc/{pid}/status', encoding='utf-8') as f:
            for line in f:
                m = re.match(r'^(VmRSS|RssAnon|RssFile|VmHWM):\s+(\d+)\s+kB', line)
                if m:
                    out[m.group(1)] = round(int(m.group(2)) / 1024.0, 1)
    except OSError:
        return None
    return out


def wait_ready(url, proc, timeout_s=90):
    t0 = time.perf_counter()
    body = b'\x00\x00\x00\x00\x00'
    hdrs = {'Content-Type': 'application/grpc-web+proto', 'X-Grpc-Web': '1'}
    while time.perf_counter() - t0 < timeout_s:
        if proc.poll() is not None:
            return False, round(time.perf_counter() - t0, 3)
        try:
            req = urllib.request.Request(f'{url}/kante.v1.Engine/GetMeta', data=body, headers=hdrs, method='POST')
            with urllib.request.urlopen(req, timeout=2) as r:
                if r.status == 200:
                    return True, round(time.perf_counter() - t0, 3)
        except Exception:
            pass
        time.sleep(0.05)
    return False, round(time.perf_counter() - t0, 3)


def pick_sample_requests(reqs_path):
    """Pick the first request of each method, plus a second Plan (same day) and a Plan shifted +1 day."""
    first_by_method = {}
    plans = []
    with open(reqs_path, encoding='utf-8') as f:
        for line in f:
            if not line.strip():
                continue
            r = json.loads(line)
            m = r['method']
            if m not in first_by_method:
                first_by_method[m] = r
            if m == 'Plan':
                plans.append(r)
    order = ['GetMeta', 'Search', 'Reverse', 'PlanWalk', 'Reach', 'Departures', 'Due', 'GetTrip', 'Vehicles', 'Identify', 'Match']
    samples = [(m, first_by_method[m]) for m in order if m in first_by_method]
    plan1 = plans[0] if plans else None
    plan2 = plans[1] if len(plans) > 1 else plan1
    plan_next_day = None
    if plan1:
        b = json.loads(json.dumps(plan1['body']))
        if isinstance(b.get('when'), int):
            b['when'] += 86400
        elif isinstance(b.get('t'), int):
            b['t'] += 86400
        elif isinstance(b.get('time'), int):
            b['time'] += 86400
        plan_next_day = {'id': plan1['id'] + '+1d', 'method': 'Plan', 'body': b}
    return samples, plan1, plan2, plan_next_day


def probe_engine(label, bin_path, data_dir, samples, plan1, plan2, plan_next_day, cpus=None):
    port = find_free_port()
    url = f'http://127.0.0.1:{port}'
    env = os.environ.copy()
    env['KANTE_MEM'] = '1'
    cmd = [bin_path, 'serve', '--data', data_dir, '--port', str(port), '--app', 'none']
    if cpus:
        cmd = ['taskset', '-c', cpus, *cmd]
    proc = subprocess.Popen(cmd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, env=env, text=True)
    res = {'label': label, 'bin': bin_path, 'data': data_dir, 'cpus': cpus}
    try:
        ok, ready_wall_s = wait_ready(url, proc)
        res['ready_wall_s'] = ready_wall_s
        if not ok:
            res['error'] = f'did not become ready (rc={proc.poll()})'
            return res
        res['rss_start'] = read_rss(proc.pid)
        first_ms = {}
        for m, req in samples:
            ans, secs = rpc_call(url, req['method'], req['body'])
            first_ms[m] = round(secs * 1000.0, 2)
            if 'error' in ans:
                res.setdefault('errors', []).append(f"{m}: {ans['error']}")
        res['rss_before_plan'] = read_rss(proc.pid)

        if plan1:
            ans1, s1 = rpc_call(url, 'Plan', plan1['body'])
            first_ms['Plan_first'] = round(s1 * 1000.0, 2)
            res['rss_after_first_plan'] = read_rss(proc.pid)
            if 'error' in ans1:
                res.setdefault('errors', []).append(f"Plan_first: {ans1['error']}")
        if plan2:
            ans2, s2 = rpc_call(url, 'Plan', plan2['body'])
            first_ms['Plan_second'] = round(s2 * 1000.0, 2)
            if 'error' in ans2:
                res.setdefault('errors', []).append(f"Plan_second: {ans2['error']}")
        if plan_next_day:
            ans3, s3 = rpc_call(url, 'Plan', plan_next_day['body'])
            first_ms['Plan_new_day'] = round(s3 * 1000.0, 2)
            res['rss_after_new_day_plan'] = read_rss(proc.pid)
            if 'error' in ans3:
                res.setdefault('errors', []).append(f"Plan_new_day: {ans3['error']}")

        res['first_request_ms'] = first_ms
    finally:
        if proc.poll() is None:
            proc.send_signal(signal.SIGINT)
            try:
                out_txt, _ = proc.communicate(timeout=10)
            except subprocess.TimeoutExpired:
                proc.kill()
                out_txt, _ = proc.communicate()
        else:
            out_txt = proc.stdout.read() if proc.stdout else ''
        m = re.search(r'ready in ([0-9.]+)s:', out_txt)
        if m:
            res['ready_log_s'] = float(m.group(1))
    return res


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument('--ref-bin', required=True)
    ap.add_argument('--ref-data', required=True)
    ap.add_argument('--cand-bin', required=True)
    ap.add_argument('--cand-data', required=True)
    ap.add_argument('--requests', required=True)
    ap.add_argument('--out', required=True)
    ap.add_argument('--ref-cpus', default='0-7')
    ap.add_argument('--cand-cpus', default='8-15')
    args = ap.parse_args()

    samples, plan1, plan2, plan_next_day = pick_sample_requests(args.requests)
    load_before = Path('/proc/loadavg').read_text().strip()
    ref = probe_engine('ref', args.ref_bin, args.ref_data, samples, plan1, plan2, plan_next_day, args.ref_cpus)
    cand = probe_engine('cand', args.cand_bin, args.cand_data, samples, plan1, plan2, plan_next_day, args.cand_cpus)
    load_after = Path('/proc/loadavg').read_text().strip()

    report = {
        'load_before': load_before,
        'load_after': load_after,
        'ref': ref,
        'cand': cand,
    }
    Path(args.out).write_text(json.dumps(report, indent=2), encoding='utf-8')
    print(f"Cold-start first-request probe (load: {load_before} -> {load_after}):")
    print(f"  start ready:        ref={ref.get('ready_log_s')}s  cand={cand.get('ready_log_s')}s")
    print(f"  RssAnon start:      ref={(ref.get('rss_start') or {}).get('RssAnon')} MB  cand={(cand.get('rss_start') or {}).get('RssAnon')} MB")
    print(f"  RssAnon after Plan1:ref={(ref.get('rss_after_first_plan') or {}).get('RssAnon')} MB  cand={(cand.get('rss_after_first_plan') or {}).get('RssAnon')} MB")
    print(f"  RssAnon new-day:    ref={(ref.get('rss_after_new_day_plan') or {}).get('RssAnon')} MB  cand={(cand.get('rss_after_new_day_plan') or {}).get('RssAnon')} MB")
    rf = ref.get('first_request_ms') or {}
    cf = cand.get('first_request_ms') or {}
    for k in rf:
        print(f"  first {k:<14} ref={rf[k]:8.1f} ms  cand={cf.get(k, 0):8.1f} ms")


if __name__ == '__main__':
    main()
