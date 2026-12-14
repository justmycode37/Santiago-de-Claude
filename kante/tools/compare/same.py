#!/usr/bin/env python3
"""Do two engines give the same answers? Asks both every request of a fixed set (same_requests.py) and reports every
difference, exactly, and each method's latency (README.md, "Same answers").

    same.py --a http://127.0.0.1:8211 --b http://127.0.0.1:8212 --requests same-requests.jsonl --out DIR \
            [--threads 1] [--repeat 1]
    same.py --a http://127.0.0.1:8211 --requests same-requests.jsonl --out DIR --only-latency [--repeat 3]

Writes DIR/diffs.jsonl (each request whose answers differ: both answers and every path where they do) and
DIR/summary.json (per method: count, identical, different, errors; latency p50/p95/max of A and of B in ms). Exits 1
if any answer differs. Nothing is normalised but IGNORED below: fields that differ between two runs of the same
engine on the same request. An error is an answer too ({"error": "CODE: message"}), compared as any other.

Latency is the time from sending a request to the last byte of its answer (not decoding it), each engine asked in
turn on one kept-alive connection; with --threads above 1 the answers are the same but the times are not clean.
With --repeat K each request is asked K times of each engine: its time is the median, and an engine whose K answers
are not all the same is counted (`unstable`) and its request written to unstable.jsonl.
"""
import argparse, concurrent.futures as cf, http.client, io, json, os, statistics, struct, sys, threading, time
import urllib.parse
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from kante_client import SERVICE, AGENT, KanteError, _frames, _status, _trailers, as_dict, message, pb  # noqa: E402

# Fields that differ between two runs of the same engine on the same request, by method: a path pattern ([] any
# index), and why (README.md). Nothing else is left out.
IGNORED = {
    'Plan': {'tookMs': "the search's own run time in ms"},
}
# What names the build, not the data: differs between two builds by design (--ignore-build leaves it out).
BUILD = {
    'GetMeta': {'commit': 'the commit the binary was built from', 'release': "the name of the binary's folder"},
}
# What the branch for more regions (docs/dach/contracts.md) adds to an answer and `main` has not got: left out always,
# so that the Swiss gate compares what both engines say. Only additions that cannot be left unset for Switzerland are
# here; every other added field is empty in a Swiss answer.
ADDED = {
    'GetMeta': {'regions': 'the regions the engine covers: main lists none', 'tiles': 'the static tiles the engine serves: main lists none'},
}
# How many paths of one request's difference to write (the count is always whole)
MAX_PATHS = 200


class Conn(threading.local):
    """One kept-alive connection to each engine, per thread."""

    def get(self, base):
        c = self.__dict__.setdefault('c', {})
        if base not in c:
            u = urllib.parse.urlsplit(base)
            c[base] = http.client.HTTPConnection(u.hostname, u.port or 80, timeout=300)
        return c[base]

    def drop(self, base):
        c = self.__dict__.get('c', {}).pop(base, None)
        if c:
            c.close()


CONN = Conn()


def call(base, method, body):
    """(the answer as a dict, or {'error': …}; seconds from sending to the answer's last byte)."""
    m = SERVICE.methods_by_name[method]
    data = message(getattr(pb, m.input_type.name), body).SerializeToString()
    frame = struct.pack('>BI', 0, len(data)) + data
    headers = {'Content-Type': 'application/grpc-web+proto', 'X-Grpc-Web': '1', 'Accept': 'application/grpc-web+proto',
               'User-Agent': AGENT}
    for attempt in range(2):
        try:
            c = CONN.get(base)
            t = time.perf_counter()
            c.request('POST', f'/kante.v1.Engine/{method}', frame, headers)
            r = c.getresponse()
            raw = r.read()
            secs = time.perf_counter() - t
            break
        except (http.client.HTTPException, OSError) as e:
            CONN.drop(base)
            if attempt:
                return {'error': f'UNAVAILABLE: {e}'}, 0.0
    else:
        raise AssertionError('unreachable')
    hdr = {k.lower(): v for k, v in r.getheaders()}
    try:
        return decode(hdr, r.status, raw, getattr(pb, m.output_type.name)), secs
    except KanteError as e:
        return {'error': str(e)}, secs


def decode(hdr, status, raw, cls):
    if 'grpc-status' in hdr:  # trailers only
        err = _status(hdr)
        if err:
            raise err
        if not raw:
            raise KanteError('INTERNAL', 'no answer')
    if status != 200:
        raise KanteError('UNAVAILABLE', f'HTTP {status}')
    out = None
    for flag, data in _frames(io.BytesIO(raw).read):
        if flag & 0x80:
            err = _status(_trailers(data))
            if err:
                raise err
            break
        if out is None:
            out = as_dict(cls.FromString(data))
    if out is None:
        raise KanteError('INTERNAL', 'no answer')
    return out


def ignore(method, x):
    """The answer without the IGNORED fields of its method."""
    pats = [p.split('.') for p in {**IGNORED.get(method, {}), **ADDED.get(method, {})}]

    def drop(v, pat):
        if not pat or v is None:
            return
        head, rest = pat[0], pat[1:]
        key, idx = (head[:-2], True) if head.endswith('[]') else (head, False)
        if not isinstance(v, dict) or key not in v:
            return
        if not rest and not idx:
            del v[key]
        elif idx:
            for e in v[key]:
                drop(e, rest)
        else:
            drop(v[key], rest)
    for p in pats:
        drop(x, p)
    return x


def diff(a, b, path='', out=None):
    """Every path where a and b differ: [path, a's value, b's value] (a value missing on one side: '<absent>')."""
    out = [] if out is None else out
    if isinstance(a, dict) and isinstance(b, dict):
        for k in list(a) + [k for k in b if k not in a]:
            p = f'{path}.{k}' if path else k
            if k not in b:
                out.append([p, a[k], '<absent>'])
            elif k not in a:
                out.append([p, '<absent>', b[k]])
            else:
                diff(a[k], b[k], p, out)
    elif isinstance(a, list) and isinstance(b, list):
        for i in range(max(len(a), len(b))):
            p = f'{path}[{i}]'
            if i >= len(b):
                out.append([p, a[i], '<absent>'])
            elif i >= len(a):
                out.append([p, '<absent>', b[i]])
            else:
                diff(a[i], b[i], p, out)
    elif a != b or type(a) is not type(b):
        out.append([path, a, b])
    return out


def pct(xs, p):
    """The p-th percentile of sorted, non-empty xs (nearest rank below)."""
    return xs[min(len(xs) - 1, int(p / 100 * len(xs)))]


def lat(xs):
    ms = sorted(x * 1000 for x in xs)
    return {'p50': round(pct(ms, 50), 2), 'p95': round(pct(ms, 95), 2), 'max': round(ms[-1], 2)} if ms else None


def ask(engines, req, repeat):
    """Each engine's answer (its first, IGNORED fields left out), its time (median of the repeats), and whether its
    repeats all agree."""
    res = []
    for _ in range(repeat):
        for e in engines:
            res.append((e, *call(e, req['method'], req['body'])))
    out = []
    for e in engines:
        mine = [(ignore(req['method'], a), s) for x, a, s in res if x == e]
        answers = [json.dumps(a, sort_keys=True) for a, _ in mine]
        out.append({'answer': mine[0][0], 'secs': statistics.median(s for _, s in mine), 'stable': len(set(answers)) == 1})
    return out


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument('--a', required=True, help='the reference engine')
    ap.add_argument('--b', help='the engine compared with it')
    ap.add_argument('--requests', required=True, help='same_requests.py output (JSON lines)')
    ap.add_argument('--out', required=True)
    ap.add_argument('--threads', type=int, default=1)
    ap.add_argument('--repeat', type=int, default=1)
    ap.add_argument('--only', help='methods to ask, comma-separated (default: all)')
    ap.add_argument('--only-latency', action='store_true', help='ask only --a, and report its latency')
    ap.add_argument('--ignore-build', action='store_true', help="leave out what names the build (BUILD): GetMeta's commit and release")
    ap.add_argument('--no-ignore', action='store_true', help='leave out nothing (to find what differs run to run)')
    args = ap.parse_args()
    if not args.only_latency and not args.b:
        ap.error('--b is needed (or --only-latency)')
    with open(args.requests, encoding='utf-8') as f:
        reqs = [json.loads(x) for x in f if x.strip()]
    if args.only:
        only = set(args.only.split(','))
        reqs = [r for r in reqs if r['method'] in only]
    engines = [args.a] if args.only_latency else [args.a, args.b]
    if args.no_ignore:
        IGNORED.clear()
        ADDED.clear()
    elif args.ignore_build:
        for m, fields in BUILD.items():
            IGNORED.setdefault(m, {}).update(fields)
    os.makedirs(args.out, exist_ok=True)

    t0 = time.time()
    with cf.ThreadPoolExecutor(args.threads) as pool:
        futs = [pool.submit(ask, engines, r, args.repeat) for r in reqs]
        results = []
        for i, f in enumerate(futs):
            results.append(f.result())
            if i % 500 == 499:
                print(f'  {i + 1}/{len(reqs)}', file=sys.stderr)

    summary, methods = {}, []
    for r in reqs:
        if r['method'] not in methods:
            methods.append(r['method'])
    for m in methods:
        summary[m] = {'count': 0, 'identical': 0, 'different': 0, 'errors_a': 0, 'unstable_a': 0}
        if not args.only_latency:
            summary[m].update(errors_b=0, unstable_b=0)
    secs = {m: [[] for _ in engines] for m in methods}
    ndiff = 0
    with open(os.path.join(args.out, 'diffs.jsonl'), 'w', encoding='utf-8', newline='\n') as fd, \
            open(os.path.join(args.out, 'unstable.jsonl'), 'w', encoding='utf-8', newline='\n') as fu:
        for r, res in zip(reqs, results):
            s = summary[r['method']]
            s['count'] += 1
            for name, x, sec in zip('ab', res, secs[r['method']]):
                sec.append(x['secs'])
                if 'error' in x['answer']:
                    s[f'errors_{name}'] += 1
                if not x['stable']:
                    s[f'unstable_{name}'] += 1
                    fu.write(json.dumps({'id': r['id'], 'engine': name, 'request': r['body']}, ensure_ascii=False) + '\n')
            if args.only_latency:
                continue
            d = diff(res[0]['answer'], res[1]['answer'])
            if d:
                ndiff += 1
                s['different'] += 1
                fd.write(json.dumps({'id': r['id'], 'method': r['method'], 'request': r['body'], 'paths': len(d),
                                     'diff': d[:MAX_PATHS], 'a': res[0]['answer'], 'b': res[1]['answer']}, ensure_ascii=False) + '\n')
            else:
                s['identical'] += 1
    for m in methods:
        for name, sec in zip('ab', secs[m]):
            summary[m][f'latency_ms_{name}'] = lat(sec)
        if args.only_latency:
            del summary[m]['identical'], summary[m]['different']
    total = {k: sum(s.get(k, 0) for s in summary.values()) for k in ('count', 'identical', 'different', 'errors_a', 'errors_b')}
    out = {'a': args.a, 'b': args.b, 'requests': args.requests, 'threads': args.threads, 'repeat': args.repeat,
           'seconds': round(time.time() - t0, 1), 'ignored': IGNORED, 'total': total, 'methods': summary}
    with open(os.path.join(args.out, 'summary.json'), 'w', encoding='utf-8', newline='\n') as f:
        json.dump(out, f, indent=1, ensure_ascii=False)
    w = max(len(m) for m in methods)
    for m in methods:
        s = summary[m]
        la, lb = s['latency_ms_a'], s.get('latency_ms_b')
        line = f"{m:<{w}} {s['count']:5}"
        if not args.only_latency:
            line += f"  same {s['identical']:5}  differ {s['different']:4}  err {s['errors_a']}/{s['errors_b']}"
        line += f"  A p50/p95/max {la['p50']:.1f}/{la['p95']:.1f}/{la['max']:.1f} ms"
        if lb:
            line += f"  B {lb['p50']:.1f}/{lb['p95']:.1f}/{lb['max']:.1f} ms"
        print(line)
    if not args.only_latency:
        print(f'{ndiff} of {len(reqs)} requests differ ({args.out}/diffs.jsonl)')
    sys.exit(1 if ndiff else 0)


if __name__ == '__main__':
    main()
