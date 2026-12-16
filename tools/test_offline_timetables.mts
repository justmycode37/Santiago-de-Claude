// Timetables kept for offline use (src/offline-timetables.ts): what is kept of an answer, what is due to be asked
// again, what is still to come, what has expired, how much is kept at most, and that what was kept and is not right is
// left out. Offline; exit code 1 on any failure.
//
//   node tools/test_offline_timetables.mts
import * as O from '../src/offline-timetables.ts';
import type { KeptBoard, KeptConn, KeptDep, KeptTrip, Target } from '../src/offline-timetables.ts';

let passed = 0, failed = 0;
const check = (ok: unknown, what: string) => { if (ok) passed++; else failed++; console.log(`  ${ok ? 'ok  ' : 'FAIL'}  ${what}`); };

const T0 = Date.UTC(2026, 11, 16, 12); // ms
const S0 = T0 / 1000;
const MIN = 60e3;
const dep = (inMin: number, extra: Partial<KeptDep> = {}): KeptDep => ({ t: S0 + inMin * 60, c: 'B', n: '10', to: 'Ostring', pl: 'A', ...extra });
const conn = (inMin: number, lines = ['IC 8']): KeptConn => ({ dep: S0 + inMin * 60, arr: S0 + inMin * 60 + 3600, rides: lines.map((line) => ({ line, pl: '7' })) });
const board = (at: number, deps: KeptDep[], id = '8507000'): KeptBoard => ({ kind: 'stop', key: O.stopKey(id), id, name: 'Bern', at, deps });
const trip = (at: number, conns: KeptConn[], id = 'abc'): KeptTrip => ({ kind: 'trip', key: O.tripKey(id), id, from: [7.4391, 46.9490], to: [8.5402, 47.3782], title: 'Bern → Zürich HB', at, conns });

console.log('what is kept of an answer');
{
  const kept = O.keepDeps([dep(30), dep(-5), dep(5), dep(5, {}), dep(200), dep(179)], T0);
  check(kept.map((d) => d.t - S0).join() === String([5, 30, 179].map((m) => m * 60)), 'the next three hours, soonest first, the same departure once; not one gone, not one past the window');
  const twoTrips = O.keepDeps([dep(5, { trip: 'a', day: 'd', seq: 1 }), dep(5, { trip: 'b', day: 'd', seq: 1 })], T0);
  check(twoTrips.length === 2, 'two trips leaving at the same minute are both kept');
  const many = O.keepDeps(Array.from({ length: 500 }, (_, i) => dep(i * 0.3, { trip: `t${i}` })), T0);
  check(many.length === O.MAX_DEPS && many[0].t === S0, `at most ${O.MAX_DEPS} departures of a stop, the first ones`);
  const conns = O.keepConns([conn(40), conn(10), conn(10), conn(-20), conn(300), ...Array.from({ length: 20 }, (_, i) => conn(60 + i, ['S3']))], T0);
  check(conns.length === O.MAX_CONNS && conns[0].dep === S0 + 600 && conns[1].dep === S0 + 2400, `connections: in the window, soonest first, once each, at most ${O.MAX_CONNS}`);
}

console.log('due to be asked again');
check(O.due(0, T0), 'never asked: due');
check(!O.due(T0 - 14 * MIN, T0), 'asked 14 min ago: not due');
check(O.due(T0 - O.REFRESH_MS, T0), 'asked 15 min ago: due');
check(O.due(T0 + 5 * MIN, T0), 'asked "later" than now (the clock was set back): due');
{
  const targets: Target[] = [
    { kind: 'stop', key: 'stop:1', id: '1', name: 'A' },
    { kind: 'stop', key: 'stop:2', id: '2', name: 'B' },
    { kind: 'trip', key: 'trip:x', id: 'x', from: [7, 46], to: [8, 47], title: 'A → B' },
  ];
  const asked = new Map([['stop:1', T0 - 2 * MIN], ['trip:x', T0 - 20 * MIN]]);
  check(O.dueTargets(targets, asked, T0).map((t) => t.key).join() === 'stop:2,trip:x', 'only the targets due, in their order');
}

console.log('the connection');
check(O.connectionOk(undefined) && O.connectionOk({ effectiveType: '4g' }) && O.connectionOk({ effectiveType: '3g', saveData: false }), 'a normal connection, or one the browser says nothing about');
check(!O.connectionOk({ saveData: true, effectiveType: '4g' }), 'not with the data saver on');
check(!O.connectionOk({ effectiveType: '2g' }) && !O.connectionOk({ effectiveType: 'slow-2g' }), 'not on 2G');

console.log('what is still to come');
{
  const deps = [dep(-10), dep(0), dep(3), dep(60)];
  check(O.upcomingDeps(deps, T0).map((d) => (d.t - S0) / 60).join() === '0,3,60', 'departures gone are left out; one leaving now stays');
  check(O.upcomingDeps(deps, T0 + 61 * MIN).length === 0, 'none once all have left');
  check(O.upcomingConns([conn(-1), conn(2)], T0).length === 1, 'connections gone are left out');
}

console.log('expiry');
{
  const b = board(T0, [dep(10), dep(90)]);
  check(!O.expired(b, T0 + 30 * MIN), 'kept while a departure is still to come');
  check(O.expired(b, T0 + 91 * MIN), 'expired once all have left');
  check(O.expired(board(T0, []), T0), 'expired when it holds nothing');
  const old = board(T0 - O.MAX_AGE_MS - MIN, [dep(30)]);
  check(O.expired(old, T0), 'expired when asked longer ago than MAX_AGE_MS');
  check(O.expired(board(T0 + 10 * MIN, [dep(30)]), T0), 'expired when asked "later" than now (the clock was set back)');
  check(O.until(b) === (S0 + 90 * 60) * 1000, 'covers until its last departure');
}

console.log('the size cap and what is dropped');
{
  const wanted = new Set(['stop:1', 'stop:2', 'stop:3', 'trip:abc']);
  const big = (id: string, at: number) => board(at, Array.from({ length: 200 }, (_, i) => dep(1 + i * 0.5, { trip: `${id}-${i}`, to: 'A long destination name' })), id);
  const recs = [big('1', T0 - 3 * MIN), big('2', T0 - MIN), big('3', T0 - 2 * MIN), trip(T0, [conn(20)])];
  const one = O.sizeOf(recs[0]);
  const { keep, drop } = O.prune(recs, wanted, T0, one * 2 + O.sizeOf(recs[3]) + 10);
  check(keep.map((r) => r.key).sort().join() === 'stop:2,stop:3,trip:abc' && drop.join() === 'stop:1', 'over the cap: the one asked longest ago goes');
  const notWanted = O.prune([board(T0, [dep(10)], '9'), trip(T0, [conn(10)], 'gone')], wanted, T0);
  check(!notWanted.keep.length && notWanted.drop.sort().join() === 'stop:9,trip:gone', 'a stop unstarred or a journey removed: dropped');
  const exp = O.prune([board(T0 - 2 * 3600e3, [dep(-60)], '1')], wanted, T0);
  check(!exp.keep.length && exp.drop.join() === 'stop:1', 'expired: dropped');
}

console.log('the summary');
{
  const s = O.summary([board(T0, [dep(10), dep(100)], '1'), board(T0, [dep(5)], '2'), board(T0, [dep(-5)], '3'), trip(T0, [conn(20), conn(140)])], T0);
  check(s.stops === 2 && s.journeys === 1 && s.until === (S0 + 140 * 60) * 1000, '2 stops, 1 journey, until the last time kept (an expired one does not count)');
  check(O.summary([], T0).until === 0, 'nothing kept: until 0');
}

console.log('finding a journey by its ends');
{
  const t = trip(T0, [conn(20)]);
  check(O.tripBetween([board(T0, [dep(1)]), t], [7.43915, 46.94904], [8.5402, 47.3782]) === t, 'the same two ends, within some 10 m');
  check(!O.tripBetween([t], [8.5402, 47.3782], [7.4391, 46.9490]), 'not the way back');
}

console.log('reading what was kept');
{
  const b = board(T0, [dep(10, { e: [0, 2], trip: 't', day: '2026-12-16', seq: 3, nm: 'IC 1', op: 'SBB' }), { t: -1 } as unknown as KeptDep]);
  const back = O.clean(JSON.parse(JSON.stringify(b)));
  check(back?.kind === 'stop' && back.deps.length === 1 && back.deps[0].e?.join() === '0,2' && back.deps[0].seq === 3, 'a board read back as it was, a departure that is not right left out');
  const t = O.clean(JSON.parse(JSON.stringify(trip(T0, [conn(10), { dep: 5, arr: 1, rides: [] } as KeptConn]))));
  check(t?.kind === 'trip' && t.conns.length === 1, 'a trip read back, a connection that is not right left out');
  check(O.clean(null) === null && O.clean({ kind: 'stop', key: 'stop:x', id: 'x', at: T0, name: 'A', deps: [] }) === null, 'not a stop without a number');
  check(O.clean({ ...board(T0, []), key: 'stop:999' }) === null, 'not one whose key is not its own');
  check(O.clean({ ...trip(T0, []), from: [1] }) === null, 'not a trip without both ends');
  check(O.clean({ ...board(T0, []), at: 'soon' }) === null, 'not one without when it was asked');
}

console.log(`\n${passed} passed, ${failed} failed`);
if (failed) process.exit(1);
