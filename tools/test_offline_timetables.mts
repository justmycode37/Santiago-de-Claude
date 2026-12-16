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
const conn = (inMin: number, lines = ['IC 8']): KeptConn => ({ dep: S0 + inMin * 60, arr: S0 + inMin * 60 + 3600, rides: lines.map((line) => ({ line, w: 'Platform', pl: '7' })) });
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
  check(O.upcomingDeps([dep(0)], T0 + 25e3).length === 0 && O.upcomingConns([conn(0)], T0 + 25e3).length === 0, 'gone once its minute has begun, as on the live board (no grace)');
  check(O.expired(board(T0 - MIN, [dep(0)]), T0 + 1000), 'a board whose last departure has just left has expired');
}

console.log('a connection as timetabled, walks included');
{
  // leave 12 min before a 14:10 train (live 14:12), arrive 5 min after it gets in at 15:00 (live 15:02)
  const t = (h: number, m: number) => S0 + ((h - 12) * 60 + m) * 60;
  const span = O.connSpan({ dep: t(14, 0), arr: t(15, 7), first: t(14, 12), last: t(15, 2), aimedFirst: t(14, 10), aimedLast: t(15, 0) });
  check(span.dep === t(13, 58) && span.arr === t(15, 5), 'when you must leave (the walk to the train) and when you arrive (the walk after it)');
  check(O.upcomingConns([{ dep: span.dep, arr: span.arr, rides: [] }], (t(14, 5)) * 1000).length === 0, 'at 14:05 it is gone: the walk to the 14:10 takes 12 min');
  const noWalk = O.connSpan({ dep: t(14, 10), arr: t(15, 0), first: t(14, 10), last: t(15, 0) });
  check(noWalk.dep === t(14, 10) && noWalk.arr === t(15, 0), 'no walks, nothing live: the rides\' times');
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
  check(O.tripBetween([board(T0, [dep(1)]), t], [7.43915, 46.94904], [8.5402, 47.3782], T0) === t, 'the same two ends, within some 10 m');
  check(!O.tripBetween([t], [8.5402, 47.3782], [7.4391, 46.9490], T0), 'not the way back');
  const newer = trip(T0 - MIN, [conn(30)], 'b'), gone = trip(T0, [conn(-5)], 'c');
  check(O.tripBetween([t, newer, gone], [7.4391, 46.9490], [8.5402, 47.3782], T0) === t, 'of two with the same ends: the one asked last, not one expired');
  const a: Target = { kind: 'trip', key: 'trip:a', id: 'a', from: [7.4391, 46.9490], to: [8.5402, 47.3782], title: 'A' };
  const b: Target = { ...a, key: 'trip:b', id: 'b', from: [7.43912, 46.94901] };
  const back: Target = { ...a, key: 'trip:c', id: 'c', from: a.to, to: a.from };
  const s: Target = { kind: 'stop', key: 'stop:1', id: '1', name: 'A' };
  check(O.uniqueTargets([s, a, b, back]).map((x) => x.key).join() === 'stop:1,trip:a,trip:c', 'saved journeys with the same ends: asked once');
}

console.log('the stop that was the nearest');
{
  const nowNear: Target = { kind: 'stop', key: 'stop:2', id: '2', name: 'B', near: true };
  const old: KeptBoard = { ...board(T0, [dep(5)], '1'), near: true };
  check(O.wantedKeys([nowNear], [old]).has('stop:1'), 'kept while the stop nearest now is not kept yet');
  check(!O.wantedKeys([nowNear], [old, { ...board(T0, [dep(5)], '2'), near: true }]).has('stop:1'), 'gone once the new one is kept');
  check(!O.wantedKeys([], [old]).has('stop:1'), 'gone when no stop is near any more');
}

console.log('when a target was last asked');
{
  check(O.askedFrom(board(T0 - 5 * MIN, []), T0, 1000 * MIN) === 995 * MIN, 'by the wall clock, as long ago as by the app\'s clock');
  check(O.askedFrom(board(T0 + 5 * MIN, []), T0, 1000 * MIN) === 0, 'asked "later" than now: never (due at once)');
}

console.log('what the tabs share');
{
  check(O.cleanShared({ removed: 2, asked: { 'stop:1': T0, 'trip:x': 'no', '': 5 } })?.asked['stop:1'] === T0, 'read back');
  const c = O.cleanShared({ removed: 2, asked: { 'stop:1': T0, 'trip:x': 'no' } });
  check(!!c && !('trip:x' in c.asked), 'an entry not right left out');
  check(O.cleanShared({ removed: -1, asked: {} }) === undefined && O.cleanShared(null) === undefined, 'not one without the removals counted');
  check(O.cleanShared({ removed: 1, asked: {} })?.kept === 0 && O.cleanShared({ removed: 1, kept: 4, asked: {} })?.kept === 4, 'the changes counted; none said: 0');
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
