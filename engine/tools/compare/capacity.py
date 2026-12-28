#!/usr/bin/env python3
"""One steady rate against a local Kante server, with 100 simulated clients."""

import argparse
import io
import json
import random
import struct
import sys
import threading
from collections import Counter, defaultdict
from concurrent.futures import ThreadPoolExecutor
from datetime import date, timedelta
from http.client import HTTPConnection, HTTPException
from math import ceil
from pathlib import Path
from time import perf_counter, sleep

from google.protobuf.message import DecodeError

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from kante_client import AGENT, SERVICE, Engine, KanteError, message, pb

MIX = ['Plan'] * 2 + ['Search'] * 8 + ['Departures'] * 5 + ['Refresh'] * 5
DEADLINE = 5
LOCAL = threading.local()


def connect(port):
    LOCAL.conn = HTTPConnection('127.0.0.1', port, timeout=DEADLINE)


def ask(method, request, index):
    data = request.SerializeToString()
    headers = {
        'Content-Type': 'application/grpc-web+proto',
        'X-Grpc-Web': '1',
        'User-Agent': AGENT,
        'X-Forwarded-For': f'192.0.2.{1 + index % 100}',
    }
    conn = LOCAL.conn
    try:
        conn.request('POST', f'/kante.v1.Engine/{method}', struct.pack('>BI', 0, len(data)) + data, headers)
        with conn.getresponse() as response:
            # Drain the HTTP body (including chunk framing) before reusing the connection.
            body = io.BytesIO(response.read())
            body.headers = response.headers
            if response.status != 200 and 'grpc-status' not in response.headers:
                raise KanteError(f'HTTP_{response.status}')
    except (OSError, HTTPException) as e:
        conn.close()
        raise KanteError(type(e).__name__) from e
    cls = getattr(pb, SERVICE.methods_by_name[method].output_type.name)
    return Engine._first(Engine._answers(body, cls), method)


def hold(journey):
    held = pb.HeldJourney(said=journey.said)
    for leg in journey.legs:
        if leg.HasField('ride'):
            r = leg.ride
            start = getattr(r, 'from')
            ride = pb.HeldRide(
                trip_id=r.trip_id,
                service_date=r.service_date,
                from_seq=start.seq,
                to_seq=r.to.seq,
                dep=start.dep,
                arr=r.to.arr,
                stay_on_board=r.stay_on_board,
                onboard=r.onboard,
                cancelled=r.cancelled,
            )
            held.legs.add(ride=ride)
        else:
            w = leg.walk
            walk = pb.HeldWalk(kind=w.kind, dep=w.dep, duration_s=w.duration_s, distance_m=w.distance_m)
            walk.door = w.HasField('door')
            held.legs.add(walk=walk)
    return pb.RefreshRequest(journeys=[held], t=journey.dep)


def fixtures(meta, rng):
    if meta.realtime.enabled:
        sys.exit('Use a separate local engine without live feeds')
    # Preserve the Thursday sample, moving by whole weeks for newer timetables.
    original = date(2026, 12, 10)
    start, end = date.fromisoformat(meta.valid_from), date.fromisoformat(meta.valid_to)
    day = original
    if not start <= day <= end:
        day = start + timedelta(days=(original.weekday() - start.weekday()) % 7)
        if day >= end:
            sys.exit('Need a timetable covering a Thursday and the following day')
        if day + timedelta(days=7) < end:
            day += timedelta(days=7)
    candidates = defaultdict(list)
    for line in Path(__file__).with_name('same-requests.jsonl').read_text(encoding='utf-8').splitlines():
        row = json.loads(line)
        method, body = row['method'], row['body']
        if method not in MIX or 'page' in body:
            continue
        if 'time' in body:
            body['time'] += (day - original).days * 86400
        candidates[method].append(message(getattr(pb, method + 'Request'), body))

    # Screen out unreachable endpoints and stale stop IDs before scheduling any load.
    requests = {'Search': candidates['Search'], 'Plan': [], 'Departures': [], 'Refresh': []}
    setup = Counter(GetMeta=1)
    for method in ('Plan', 'Departures'):
        for req in rng.sample(candidates[method], 100):
            setup[method] += 1
            try:
                answer = ask(method, req, setup[method])
            except KanteError as e:
                if e.code not in ('INVALID_ARGUMENT', 'NOT_FOUND'):
                    raise
                continue
            if method == 'Plan':
                journey = next((j for j in answer.journeys if j.said.leave and j.said.rides), None)
                if journey is None:
                    continue
                requests['Refresh'].append(hold(journey))
            elif not answer.departures:
                continue
            requests[method].append(req)
            if len(requests[method]) == 64:
                break
        if len(requests[method]) < 16:
            sys.exit(f'Too few valid {method} fixtures on {day} ({setup})')
    return requests, {
        'feed': meta.feed_version,
        'day': str(day),
        'calls': setup,
        'usable': {k: len(v) for k, v in requests.items()},
    }


def measure(method, request, index, due):
    lag = perf_counter() - due
    error = plan_ms = None
    try:
        if lag >= DEADLINE:
            raise KanteError('EXPIRED_BEFORE_SEND')
        result = ask(method, request, index)
        if method == 'Plan':
            if not result.journeys:
                raise KanteError('EMPTY_PLAN')
            plan_ms = result.took_ms
        if method == 'Departures' and not result.departures:
            raise KanteError('EMPTY_BOARD')
        if method == 'Refresh':
            held = request.journeys[0]
            expected = {(leg.ride.trip_id, leg.ride.service_date) for leg in held.legs if leg.HasField('ride')}
            if (
                len(result.said) != 1
                or not result.said[0].leave
                or len(result.said[0].rides) != len(held.said.rides)
                or not expected
                or expected != {(t.trip_id, t.service_date) for t in result.trips}
            ):
                raise KanteError('INVALID_REFRESH')
    except KanteError as e:
        error = e.code
    except DecodeError:
        error = 'DECODE_ERROR'
    return perf_counter() - due, lag, error, plan_ms


def summary(rows):
    def p95(values):
        ordered = sorted(values)
        return round(ordered[ceil(0.95 * len(ordered)) - 1], 2)

    errors = Counter(code for _, _, code, _ in rows if code)
    plans = [ms for _, _, _, ms in rows if ms is not None]
    # Pair by request. Subtracting two percentiles would compare different plans.
    outside = [(t - lag) * 1000 - ms for t, lag, _, ms in rows if ms is not None]
    return {
        'count': len(rows),
        'sent': len(rows) - errors['EXPIRED_BEFORE_SEND'],
        'p95_ms': p95(t * 1000 for t, _, _, _ in rows),
        'dispatch_p95_ms': p95(lag * 1000 for _, lag, _, _ in rows),
        **({'plan_took_p95_ms': p95(plans), 'outside_plan_p95_ms': p95(outside)} if plans else {}),
        'errors': sum(errors.values()),
        'codes': errors,
        'deadlines': sum(t >= DEADLINE or code in ('TimeoutError', 'DEADLINE_EXCEEDED') for t, _, code, _ in rows),
    }


def run(args, requests):
    warmup = 5 * args.rate
    samples = defaultdict(list)
    with ThreadPoolExecutor(64, initializer=connect, initargs=(args.port,)) as pool:
        start = perf_counter()
        for i in range(warmup + args.rate * args.duration):
            # Restart the seeded sequence at the measurement boundary without draining the warm-up.
            if i in (0, warmup):
                rng = random.Random(args.seed + (i == 0))
                mix = []
            if not mix:
                mix = rng.sample(MIX, len(MIX))
            method = mix.pop()
            request = rng.choice(requests[method])
            due = start + i / args.rate
            if (delay := due - perf_counter()) > 0:
                sleep(delay)
            key = 'warmup' if i < warmup else method
            samples[key].append(pool.submit(measure, method, request, i, due))
    return {k: summary([f.result() for f in jobs]) for k, jobs in samples.items()}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--port', type=int, required=True)
    parser.add_argument('--rate', type=int, required=True, help='requests per second (1–1000)')
    parser.add_argument('--duration', type=int, default=20, help='measured seconds (1–60)')
    parser.add_argument('--seed', type=int, default=1)
    args = parser.parse_args()
    if not 1 <= args.port <= 65535 or not 1 <= args.rate <= 1000 or not 1 <= args.duration <= 60:
        parser.error('expected port 1–65535, rate 1–1000 and duration 1–60')
    if args.rate * args.duration % len(MIX):
        parser.error('rate × duration must be a multiple of 20 for the exact mix')
    connect(args.port)
    try:
        requests, setup = fixtures(ask('GetMeta', pb.MetaRequest(), 0), random.Random(args.seed))
    except KanteError as e:
        sys.exit(f'Setup failed: {e}')
    finally:
        LOCAL.conn.close()
    results = run(args, requests)
    measured = sum(stats['count'] for name, stats in results.items() if name != 'warmup')
    print(json.dumps(dict(**vars(args), deadline_s=DEADLINE, setup=setup, measured=measured, **results), indent=2))


if __name__ == '__main__':
    main()
