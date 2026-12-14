#!/usr/bin/env python3
"""Benchmark a Kante engine under a real memory limit (FOOTPRINT.md method).

Enforces MemoryMax + MemorySwapMax=0 using:
  1. `systemd-run --user --scope -p MemoryMax=<cap> -p MemorySwapMax=0` (cgroup v2,
     verified working in WSL2 with systemd + delegated memory controller),
  2. direct cgroup v2 via `sudo -n` if available (never prompts for a password),
  3. otherwise reports exactly what is missing and runs uncapped (never pretends
     `ulimit -v` is a resident memory limit for an engine that mmaps GBs of files).

Drops file cache before the cold pass via `/proc/sys/vm/drop_caches` (if sudo -n
works) or `posix_fadvise(POSIX_FADV_DONTNEED)` on all files in `<data>/built/`.

Workloads:
  - cold1:        cold cache, 1 request at a time
  - warm1:        warm cache, 1 request at a time
  - warm8:        warm cache, 8 requests at once
  - interleaved1: requests reordered to alternate far-apart cities, 1 at a time
  - interleaved8: requests reordered to alternate far-apart cities, 8 at once

Records p50/p95/p99 per method (and per distance class if tagged), major page
faults (majflt), RssAnon/RssFile (peak + after), cgroup memory.peak/oom_kill,
and whether the engine was killed or returned errors.
"""
import argparse
import concurrent.futures as cf
import json
import os
import re
import signal
import socket
import subprocess
import sys
import threading
import time
import urllib.request
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from compare.same import call as rpc_call  # noqa: E402


def pct(xs, p):
    if not xs:
        return None
    s = sorted(xs)
    idx = min(len(s) - 1, int(p / 100.0 * len(s)))
    return round(s[idx], 2)


def lat_stats(secs):
    ms = [x * 1000.0 for x in secs]
    if not ms:
        return None
    return {
        'p50': pct(ms, 50),
        'p95': pct(ms, 95),
        'p99': pct(ms, 99),
        'max': round(max(ms), 2),
    }


def detect_limiter():
    """Probe what memory-limiting mechanism works in this environment."""
    # 1. systemd-run --user --scope with delegated memory controller
    try:
        r = subprocess.run(
            [
                'systemd-run', '--user', '--scope',
                '-p', 'MemoryMax=256M', '-p', 'MemorySwapMax=0',
                '--', 'bash', '-c',
                'c=$(cut -d: -f3 /proc/self/cgroup); '
                'test "$(cat /sys/fs/cgroup$c/memory.max)" = "268435456"',
            ],
            stdout=subprocess.DEVNULL,
            stderr=subprocess.PIPE,
            text=True,
            timeout=15,
        )
        if r.returncode == 0:
            return 'systemd-user-scope', 'systemd-run --user --scope (cgroup v2 MemoryMax + MemorySwapMax=0)'
    except Exception as e:
        sd_err = str(e)
    else:
        sd_err = r.stderr.strip().splitlines()[-1] if r.stderr.strip() else f'rc={r.returncode}'

    # 2. sudo -n cgroup v2
    try:
        r = subprocess.run(['sudo', '-n', 'true'], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=5)
        if r.returncode == 0 and os.path.exists('/sys/fs/cgroup/cgroup.controllers'):
            return 'sudo-cgroup-v2', 'direct cgroup v2 via sudo -n'
    except Exception:
        pass

    return (
        'none',
        f'UNAVAILABLE: systemd-run --user memory delegation failed ({sd_err}) and sudo -n is unavailable. '
        'Not falling back to ulimit -v because virtual address space != resident memory for mmap caches.',
    )


def drop_file_cache(built_dir):
    """Evict built cache files from the OS page cache."""
    # Try global drop_caches if sudo -n works
    try:
        r = subprocess.run(
            ['sudo', '-n', 'sh', '-c', 'sync && echo 3 > /proc/sys/vm/drop_caches'],
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            timeout=15,
        )
        if r.returncode == 0:
            return {'method': 'drop_caches', 'files': 0, 'mb': 0.0}
    except Exception:
        pass

    # Otherwise posix_fadvise(POSIX_FADV_DONTNEED) on every cache file
    files = 0
    total_bytes = 0
    for p in sorted(Path(built_dir).rglob('*')):
        if not p.is_file():
            continue
        try:
            fd = os.open(str(p), os.O_RDONLY)
            try:
                st = os.fstat(fd)
                os.posix_fadvise(fd, 0, st.st_size, os.POSIX_FADV_DONTNEED)
                files += 1
                total_bytes += st.st_size
            finally:
                os.close(fd)
        except OSError:
            pass
    return {'method': 'posix_fadvise_dontneed', 'files': files, 'mb': round(total_bytes / (1024 * 1024), 1)}


def read_proc_metrics(pid):
    """Read RssAnon, RssFile, VmRSS, VmHWM (MB) and major page faults from /proc/<pid>."""
    out = {}
    try:
        with open(f'/proc/{pid}/status', encoding='utf-8') as f:
            for line in f:
                m = re.match(r'^(VmRSS|RssAnon|RssFile|VmHWM):\s+(\d+)\s+kB', line)
                if m:
                    out[m.group(1)] = round(int(m.group(2)) / 1024.0, 1)
        with open(f'/proc/{pid}/stat', encoding='utf-8') as f:
            raw = f.read()
        # Fields after the closing ')' of comm: state is field 3 (idx 0), majflt is field 12 (idx 9)
        after_comm = raw.rsplit(')', 1)[1].split()
        out['majflt'] = int(after_comm[9])
        out['minflt'] = int(after_comm[7])
    except OSError:
        return None
    return out


def read_cgroup_metrics(pid):
    """Read cgroup v2 memory.current, memory.peak, memory.events for pid."""
    try:
        cg = Path(f'/proc/{pid}/cgroup').read_text(encoding='utf-8').strip().splitlines()[-1].split(':', 2)[2]
        base = Path('/sys/fs/cgroup' + cg)
        out = {'cgroup': cg}
        for name in ('memory.max', 'memory.current', 'memory.peak'):
            p = base / name
            if p.exists():
                v = p.read_text(encoding='utf-8').strip()
                out[name] = int(v) if v.isdigit() else v
        ev_p = base / 'memory.events'
        if ev_p.exists():
            ev = {}
            for line in ev_p.read_text(encoding='utf-8').splitlines():
                k, v = line.split()
                ev[k] = int(v)
            out['events'] = ev
        return out
    except OSError:
        return None


def find_free_port(start=8150, end=8299):
    used = {8101, 8137, 8141}
    try:
        out = subprocess.check_output(['ss', '-ltn'], text=True)
        for line in out.splitlines():
            for tok in line.split():
                if ':' in tok:
                    p = tok.rsplit(':', 1)[-1]
                    if p.isdigit():
                        used.add(int(p))
    except Exception:
        pass
    for port in range(start, end):
        if port in used:
            continue
        s = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        try:
            s.bind(('127.0.0.1', port))
            return port
        except OSError:
            pass
        finally:
            s.close()
    raise RuntimeError('no free port found')


def req_coord(req):
    """Extract an approximate (lat, lon) from a request body for geographic city interleaving."""
    b = req.get('body', {})
    for path in (
        ('near',),
        ('pos',),
        ('from', 'pos'),
        ('to', 'pos'),
        ('bbox', 'southWest'),
        ('within', 'southWest'),
    ):
        cur = b
        for k in path:
            if isinstance(cur, dict) and k in cur:
                cur = cur[k]
            else:
                cur = None
                break
        if isinstance(cur, dict) and 'lat' in cur and 'lon' in cur:
            return float(cur['lat']), float(cur['lon'])
    # Fallback: hash station/query string into synthetic bucket so even station-only reqs spread
    return None


def interleave_far_apart(reqs):
    """Reorder requests to alternate across geographically distant cells (maximizes page-cache thrashing)."""
    buckets = {}
    no_coord = []
    for r in reqs:
        c = req_coord(r)
        if c is None:
            no_coord.append(r)
        else:
            # 0.7 deg lat x 1.0 deg lon (~75 km x 75 km city/region cells)
            cell = (int(c[0] / 0.7), int(c[1] / 1.0))
            buckets.setdefault(cell, []).append(r)
    if not buckets:
        return list(reqs)
    # Order cells so consecutive buckets are maximally far apart (greedy farthest-next from SW corner)
    cells = sorted(buckets.keys())
    order = [cells.pop(0)]
    while cells:
        last = order[-1]
        best_i = max(range(len(cells)), key=lambda i: (cells[i][0] - last[0]) ** 2 + (cells[i][1] - last[1]) ** 2)
        order.append(cells.pop(best_i))
    # Round-robin across the far-apart cells, mixing in coordinate-less requests evenly
    out = []
    idx = 0
    while True:
        added = False
        for cell in order:
            lst = buckets[cell]
            if idx < len(lst):
                out.append(lst[idx])
                added = True
        if idx < len(no_coord):
            out.append(no_coord[idx])
            added = True
        if not added:
            break
        idx += 1
    return out


def wait_ready(url, proc, timeout_s=90):
    t0 = time.perf_counter()
    deadline = t0 + timeout_s
    body = b'\x00\x00\x00\x00\x00'
    hdrs = {'Content-Type': 'application/grpc-web+proto', 'X-Grpc-Web': '1'}
    while time.perf_counter() < deadline:
        if proc.poll() is not None:
            return False, round(time.perf_counter() - t0, 2)
        try:
            req = urllib.request.Request(f'{url}/kante.v1.Engine/GetMeta', data=body, headers=hdrs, method='POST')
            with urllib.request.urlopen(req, timeout=2) as resp:
                if resp.status == 200:
                    return True, round(time.perf_counter() - t0, 2)
        except Exception:
            pass
        time.sleep(0.25)
    return False, round(time.perf_counter() - t0, 2)


def find_kante_pid(proc, port):
    """When launched via systemd-run --scope, proc.pid is systemd-run; find the child kante serve PID."""
    try:
        out = subprocess.check_output(['pgrep', '-f', f'kante serve.*--port {port}'], text=True)
        for line in out.splitlines():
            if not line.strip().isdigit():
                continue
            pid = int(line.strip())
            try:
                comm = Path(f'/proc/{pid}/comm').read_text(encoding='utf-8').strip()
                if comm == 'kante':
                    return pid
            except OSError:
                continue
    except Exception:
        pass
    return proc.pid


def run_workload(url, reqs, threads, kante_pid):
    """Run requests with `threads` concurrency while sampling RSS and major page faults."""
    before = read_proc_metrics(kante_pid) or {}
    cg_before = read_cgroup_metrics(kante_pid)

    peak = {'RssAnon': before.get('RssAnon', 0.0), 'RssFile': before.get('RssFile', 0.0), 'VmRSS': before.get('VmRSS', 0.0)}
    stop_evt = threading.Event()

    def sampler():
        while not stop_evt.is_set():
            m = read_proc_metrics(kante_pid)
            if m:
                for k in ('RssAnon', 'RssFile', 'VmRSS'):
                    if m.get(k, 0.0) > peak[k]:
                        peak[k] = m[k]
            stop_evt.wait(0.25)

    th = threading.Thread(target=sampler, daemon=True)
    th.start()

    t0 = time.perf_counter()
    load_before = Path('/proc/loadavg').read_text().strip()
    by_method = {}
    by_class = {}
    errors = 0

    def one(r):
        ans, secs = rpc_call(url, r['method'], r['body'])
        return r, ans, secs

    try:
        with cf.ThreadPoolExecutor(max_workers=threads) as pool:
            for r, ans, secs in pool.map(one, reqs):
                m = r['method']
                by_method.setdefault(m, {'secs': [], 'errors': 0})
                by_method[m]['secs'].append(secs)
                if 'error' in ans:
                    by_method[m]['errors'] += 1
                    errors += 1
                cls = r.get('class')
                if cls:
                    by_class.setdefault(cls, {'secs': [], 'errors': 0})
                    by_class[cls]['secs'].append(secs)
                    if 'error' in ans:
                        by_class[cls]['errors'] += 1
    finally:
        stop_evt.set()
        th.join(timeout=2)

    elapsed = round(time.perf_counter() - t0, 2)
    load_after = Path('/proc/loadavg').read_text().strip()
    after = read_proc_metrics(kante_pid)
    cg_after = read_cgroup_metrics(kante_pid)

    alive = after is not None
    majflt_delta = (after['majflt'] - before.get('majflt', 0)) if (after and 'majflt' in before) else None

    methods_out = {
        m: {'count': len(d['secs']), 'errors': d['errors'], 'latency_ms': lat_stats(d['secs'])}
        for m, d in by_method.items()
    }
    classes_out = {
        c: {'count': len(d['secs']), 'errors': d['errors'], 'latency_ms': lat_stats(d['secs'])}
        for c, d in by_class.items()
    }

    oom_kills = 0
    if cg_after and cg_after.get('events'):
        oom_kills = cg_after['events'].get('oom_kill', 0)

    return {
        'threads': threads,
        'requests': len(reqs),
        'seconds': elapsed,
        'errors': errors,
        'alive_after': alive,
        'oom_kills': oom_kills,
        'majflt_delta': majflt_delta,
        'rss_peak_mb': peak,
        'rss_after_mb': after,
        'cgroup_after': cg_after,
        'load_before': load_before,
        'load_after': load_after,
        'methods': methods_out,
        'classes': classes_out,
    }


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument('--bin', required=True, help='Path to kante binary')
    ap.add_argument('--data', required=True, help='Path to data dir (containing built/)')
    ap.add_argument('--requests', required=True, help='Path to requests JSONL')
    ap.add_argument('--memory-max', default='1500M', help='cgroup MemoryMax limit, or "none" (default: 1500M)')
    ap.add_argument('--plan-slots', type=int, default=0, help='Optional KANTE_PLAN_SLOTS override')
    ap.add_argument('--workloads', default='cold1,warm1,warm8,interleaved8', help='Comma-separated workloads')
    ap.add_argument('--only', help='Optional comma-separated RPC methods to filter requests')
    ap.add_argument('--limit-reqs', type=int, default=0, help='Optional cap on request count (for smoke tests)')
    ap.add_argument('--port', type=int, default=0, help='Port >= 8110 (default: auto)')
    ap.add_argument('--out', required=True, help='Output JSON path')
    args = ap.parse_args()

    limiter_kind, limiter_desc = detect_limiter()
    print(f'Memory limiter: {limiter_kind} ({limiter_desc})')

    with open(args.requests, encoding='utf-8') as f:
        reqs = [json.loads(ln) for ln in f if ln.strip()]
    if args.only:
        only = set(args.only.split(','))
        reqs = [r for r in reqs if r['method'] in only]
    if args.limit_reqs > 0:
        reqs = reqs[: args.limit_reqs]

    workloads = [w.strip() for w in args.workloads.split(',') if w.strip()]
    port = args.port or find_free_port()
    url = f'http://127.0.0.1:{port}'
    out_path = Path(args.out)
    out_path.parent.mkdir(parents=True, exist_ok=True)
    serve_log = out_path.with_suffix('.serve.log')

    drop_info = None
    if any(w.startswith('cold') for w in workloads):
        drop_info = drop_file_cache(Path(args.data) / 'built')
        print(f'Cache drop: {drop_info}')

    env = os.environ.copy()
    env['KANTE_MEM'] = '1'
    if args.plan_slots > 0:
        env['KANTE_PLAN_SLOTS'] = str(args.plan_slots)

    kante_cmd = [args.bin, 'serve', '--data', args.data, '--port', str(port), '--app', 'none']
    if args.memory_max.lower() != 'none' and limiter_kind == 'systemd-user-scope':
        cmd = [
            'systemd-run', '--user', '--scope',
            '-p', f'MemoryMax={args.memory_max}',
            '-p', 'MemorySwapMax=0',
            '--', *kante_cmd,
        ]
    else:
        if args.memory_max.lower() != 'none' and limiter_kind != 'systemd-user-scope':
            print(f'WARNING: requested MemoryMax={args.memory_max} cannot be enforced ({limiter_desc})', file=sys.stderr)
        cmd = kante_cmd

    print(f'Starting engine on {url} (MemoryMax={args.memory_max}, plan_slots={args.plan_slots or "default"}) ...')
    log_f = open(serve_log, 'w', encoding='utf-8')
    proc = subprocess.Popen(cmd, stdout=log_f, stderr=subprocess.STDOUT, env=env)
    results = {}
    killed = False
    kante_pid = None
    start_s = None
    start_rss = None

    try:
        ok, start_s = wait_ready(url, proc, timeout_s=120)
        kante_pid = find_kante_pid(proc, port)
        start_rss = read_proc_metrics(kante_pid) if ok else None
        if not ok:
            killed = True
            print(f'FAIL: engine did not become ready (rc={proc.poll()}) after {start_s}s')
        else:
            print(f'Engine ready in {start_s}s (PID={kante_pid}, start RSS={start_rss})')
            interleaved = interleave_far_apart(reqs)
            for w in workloads:
                if proc.poll() is not None:
                    killed = True
                    print(f'Engine died before workload {w} (rc={proc.poll()})')
                    break
                if w == 'cold1':
                    rset, threads = reqs, 1
                elif w == 'warm1':
                    rset, threads = reqs, 1
                elif w == 'warm8':
                    rset, threads = reqs, 8
                elif w == 'interleaved1':
                    rset, threads = interleaved, 1
                elif w == 'interleaved8':
                    rset, threads = interleaved, 8
                else:
                    raise ValueError(f'unknown workload {w}')
                print(f'Running workload {w} ({len(rset)} reqs, {threads} threads) ...')
                res = run_workload(url, rset, threads, kante_pid)
                results[w] = res
                plan_lat = res['methods'].get('Plan', {}).get('latency_ms')
                print(
                    f"  {w}: {res['seconds']}s  errors={res['errors']}  alive={res['alive_after']}  "
                    f"oom_kills={res['oom_kills']}  majflt={res['majflt_delta']}  "
                    f"peak_anon={res['rss_peak_mb']['RssAnon']}MB  peak_file={res['rss_peak_mb']['RssFile']}MB  "
                    f"Plan={plan_lat}"
                )
                if not res['alive_after'] or res['oom_kills'] > 0:
                    killed = True
                    break
    finally:
        if kante_pid and kante_pid != proc.pid:
            try:
                os.kill(kante_pid, signal.SIGTERM)
            except OSError:
                pass
        if proc.poll() is None:
            proc.terminate()
            try:
                proc.wait(timeout=10)
            except subprocess.TimeoutExpired:
                proc.kill()
                proc.wait()
        log_f.close()

    report = {
        'bin': args.bin,
        'data': args.data,
        'requests': args.requests,
        'memory_max': args.memory_max,
        'plan_slots': args.plan_slots,
        'limiter': {'kind': limiter_kind, 'description': limiter_desc},
        'cache_drop': drop_info,
        'start_s': start_s,
        'start_rss_mb': start_rss,
        'killed': killed,
        'proc_returncode': proc.returncode,
        'serve_log': str(serve_log),
        'workloads': results,
    }
    out_path.write_text(json.dumps(report, indent=2, ensure_ascii=False), encoding='utf-8')
    print(f'Wrote {out_path}')
    sys.exit(1 if killed or any(w['errors'] > 0 for w in results.values()) else 0)


if __name__ == '__main__':
    main()
