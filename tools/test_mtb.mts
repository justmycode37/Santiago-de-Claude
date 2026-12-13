// Tests for the mountain biking add-on's router (src/extensions/mtb/route.ts): the speed model's worked examples,
// smoothed heights, climbing or the lift, one-way trails, the hardest trails the rider takes, and a route in every
// bike area of mtb/ (tools/build_mtb.py); and for measuring the rider's speed (track.ts): down, flat and up counted
// under the trail's difficulty, lifts, pushing, coarse fixes and jumps not, and the router's prefs read back from it.
// Offline; exit code 1 on any failure.
//
//   node tools/test_mtb.mts
import fs from 'node:fs';
import {
  areasAt, bikeStations, mtbRoute, mtbRouteOptions, nearestOn, segmentSeconds, profile, distM, DEFAULT_PREFS, PRESETS, REACH_M, JOIN_M,
  type MtbArea, type LngLat, type Trail, type Prefs, type Difficulty,
} from '../src/extensions/mtb/route.ts';
import { bikeReservation, bikesOk, pickArea } from '../src/extensions/mtb/plan.ts';
import { Bikes } from '../src/kante-api.ts';
import {
  trackFix, addStretch, tally, measuredKmh, measuredClimb, sanitize, migrateHistory, readHistory, hold, writeHistory, deleteHistory, MAX_DAYS,
  type History, type Kind, type Kept, type Tracker, type Stretch,
} from '../src/extensions/mtb/track.ts';
import { nextDay } from '../src/swiss-time.ts';
import type { Fix } from '../src/gps-filter.ts';

let passed = 0, failed = 0;
const check = (ok: boolean, what: string) => { if (ok) passed++; else failed++; console.log(`  ${ok ? 'ok  ' : 'FAIL'}  ${what}`); };
const near = (x: number, want: number, share = .03) => Math.abs(x / want - 1) <= share;

console.log('the speed model (worked examples)');
const [relaxed, steady, fast] = PRESETS.map((p): Prefs => ({ ...p, max: 5 }));
const min = (m: number, dz: number, d: 0 | 1 | 2 | 3 | 4 | 5, p: Prefs) => segmentSeconds(m, dz, d, p) / 60;
check(near(min(5000, 400, 0, steady), 44.2) && near(min(5000, 400, 0, relaxed), 65) && near(min(5000, 400, 0, fast), 30),
  `5 km at +8 % on gravel: ${[steady, relaxed, fast].map((p) => min(5000, 400, 0, p).toFixed(1))} min (44, 65, 30)`);
check(near(min(3000, -360, 2, steady), 12.5) && near(min(3000, -360, 2, relaxed), 16.7) && near(min(3000, -360, 2, fast), 9.1),
  `3 km S2 at −12 %: ${[steady, relaxed, fast].map((p) => min(3000, -360, 2, p).toFixed(1))} min (12.5, 16.7, 9.1)`);
check(near(min(1000, 150, 3, steady), 31.1), `1 km S3 at +15 %, pushed: ${min(1000, 150, 3, steady).toFixed(1)} min (31)`);
check(near(min(10_000, -500, 0, steady), 22.5) && near(min(10_000, 0, 0, steady), 37.5), 'gravel at −5 %: 22.5 min for 10 km; flat 37.5');
check(min(1000, 40, 3, steady) < min(1000, 60, 3, steady) && near(segmentSeconds(1000, 60, 3, steady), Math.hypot(1000 / .9, 60 / .1), .001),
  'S3 ridden up at 4 %, pushed at 6 %');
check(near(segmentSeconds(1000, 10, 4, steady), Math.hypot(1000 / .9, 10 / .1)), 'S4 pushed up even at 1 %');
check([relaxed, steady].every((p) => near(segmentSeconds(1000, -100, 5, p), 1000 / .9, .001)) && near(segmentSeconds(1000, -100, 5, fast), 1000 / (22 * .2 / 3.6), .001),
  'down S5: walking speed up to 16 km/h, a fast rider a little quicker');
check(segmentSeconds(0, 5, 0, steady) === 0 && segmentSeconds(1000, 900, 0, steady) === segmentSeconds(1000, 400, 0, steady),
  'no length: no time; steeper than 40 % counts as 40 %');

console.log('smoothed heights');
// 1 km straight north at 10 %, a vertex every 3–9 m (as simplified), whole metres with ±0.5 m of terrain-model error
const dLat = 1 / 111_195, lonM = 1 / (111_195 * Math.cos(46 * Math.PI / 180));
let seed = 7919;
const rnd = () => (seed = seed * 16807 % 2147483647) / 2147483647;
const along = [0];
while (along.at(-1)! < 1000) along.push(along.at(-1)! + 3 + 6 * rnd());
const noisy: Trail = { k: 'path', c: along.map((a) => [8.3, 46 + a * dLat, Math.round(1000 + a / 10 + rnd() - .5)]) };
const climbOf = (z: number[]) => z.reduce((a, x, i) => a + (i ? Math.max(0, x - z[i - 1]) : 0), 0);
const pz = profile(noisy), raw = noisy.c.map((p) => p[2]);
const gradesOf = (z: number[]) => z.slice(1).map((x, i) => (x - z[i]) / (along[i + 1] - along[i])).slice(10, -10).sort((a, b) => a - b);
const grades = gradesOf(pz), rawGrades = gradesOf(raw);
check(climbOf(raw) > 105 && Math.abs(climbOf(pz) - 100) < 3, `metres up: ${Math.round(climbOf(raw))} raw, ${Math.round(climbOf(pz))} smoothed (100)`);
check(Math.abs(grades[grades.length >> 1] - .1) < .005 && grades[0] > .08 && grades.at(-1)! < .12,
  `each edge's grade: ${(grades[0] * 100).toFixed(1)}–${(grades.at(-1)! * 100).toFixed(1)} % (raw ${(rawGrades[0] * 100).toFixed(0)}–${(rawGrades.at(-1)! * 100).toFixed(0)} %)`);
const ends = profile({ k: 'track', c: [[8, 46, 1000], [8, 46.001, 1011], [8, 46.002, 1022]] });
check(ends[0] === 1000 && ends[2] === 1022 && Math.abs(ends[1] - 1011) < 1e-9, 'an even grade and the ends: as they are');
const peak = profile({ k: 'track', c: [[8, 46, 1000], [8, 46.001, 1013], [8, 46.002, 1001]] })[1];
check(peak < 1013 && peak > 1010, `a top between edges over 50 m long: a little lower (${peak.toFixed(1)})`);

// A valley V, a summit S 2 km north and 400 m up, a chair lift between them (its top 22 m from S: a push), a gravel
// road the long way round (6.6 km at 6 %), Flow (S2, one way down) and Steep (S4, both ways), and a hut H halfway
// down Flow.
const V: LngLat = [8, 46], S: LngLat = [8, 46.018], H: LngLat = [8.004, 46.009];
const area = (o: { lift?: string; s?: number; u?: 1; flow2way?: boolean } = {}): MtbArea => ({
  n: 'Test', b: [7.99, 46, 8.04, 46.02], places: [{ n: 'Hut', k: 'restaurant', c: H }],
  lifts: o.lift === 'none' ? [] : [{ n: 'Lift', k: o.lift || 'chair_lift', c: [V, [8, 46.0178]], s: o.s, u: o.u }],
  trails: [
    { n: 'Road', k: 'track', c: [[8, 46, 1000], [8.03, 46, 1140], [8.03, 46.018, 1260], [8, 46.018, 1400]] },
    { n: 'Flow', k: 'path', d: 2, o: o.flow2way ? undefined : 1, c: [[8, 46.018, 1400], [8.004, 46.009, 1200], [8, 46, 1000]] },
    { n: 'Steep', k: 'path', d: 4, c: [[8, 46.018, 1400], [7.998, 46.009, 1200], [8, 46, 1000]] },
  ],
});
const kinds = (r: ReturnType<typeof mtbRoute>) => r ? r.legs.filter((l) => l.kind !== 'walk').map((l) => l.kind + ':' + l.name).join(' ') : 'none';

console.log('up the lift, down the trail');
const r = mtbRoute(area(), V, H, DEFAULT_PREFS);
check(kinds(r) === 'lift:Lift trail:Flow', `to the hut: the lift then Flow (${kinds(r)})`);
check(!!r && r.legs.at(-1)!.c.at(-1)![1] === H[1] && r.up === 0 && Math.round(r.down) === 200, `it ends at the hut, 200 m down, none up (${r?.up}, ${r && Math.round(r.down)})`);
check(!!r && r.s > 600 && r.s < 30 * 60, `in a believable time (${r && Math.round(r.s / 60)} min)`);

console.log('climbing or the lift');
check(kinds(mtbRoute(area(), V, S, DEFAULT_PREFS)) === 'lift:Lift', 'up: the lift, 12 min against 47 riding');
check(kinds(mtbRoute(area({ u: 1 }), V, S, DEFAULT_PREFS)) === 'lift:Lift', 'a lift whose bikes are not confirmed: the same');
const climb = mtbRoute(area({ lift: 'none' }), V, S, { ...DEFAULT_PREFS, max: 5 });
check(kinds(climb) === 'trail:Road' && Math.round(climb!.up) === 400 && near(climb!.s, 2825, .01),
  `no lift: the road up (${kinds(climb)}, ${climb?.up} m up, ${climb && Math.round(climb.s)} s), not pushing up Steep`);
check(kinds(mtbRoute(area({ s: 3000 }), V, S, DEFAULT_PREFS)) === 'trail:Road', 'a lift of 50 min: riding up is quicker');
check(kinds(mtbRoute(area(), S, V, { ...DEFAULT_PREFS, max: 0 })) === 'trail:Road', 'a chair lift does not ride down');
check(kinds(mtbRoute(area({ lift: 'gondola' }), S, V, { ...DEFAULT_PREFS, max: 0 })) === 'lift:Lift', 'a gondola does');
check(kinds(mtbRoute(area({ lift: 'gondola' }), S, V, { ...DEFAULT_PREFS, max: 0, noLiftDown: true })) === 'trail:Road'
  && kinds(mtbRouteOptions(area({ lift: 'gondola' }), S, V, 16, 600, true).at(-1)!) === 'trail:Flow'
  && kinds(mtbRoute(area({ lift: 'gondola' }), V, S, { ...DEFAULT_PREFS, noLiftDown: true })) === 'lift:Lift',
  'down by bike only (Ride down): not down the gondola, still up it');
const T1: LngLat = [8.01, 46.01], T2: LngLat = [8.01 + 60 * lonM, 46.01], T3: LngLat = [8.02, 46.01], T4: LngLat = [8.03, 46.01];
const stations = bikeStations({ ...area(), lifts: [{ k: 'gondola', c: [V, T1] }, { k: 'cable_car', c: [V, T2] }, { k: 'funicular', c: [V, T3], u: 1 },
  { k: 'chair_lift', c: [V, T4] }, { k: 'gondola', c: [T1, S], j: 1 }] });
check(JSON.stringify(stations) === JSON.stringify([T1, S]),
  'Ride there: the tops of the gondolas, cable cars and funiculars sure to carry bikes, a mid station too; not a chair lift, one not confirmed, a top within 100 m again');
const slow = mtbRoute(area({ lift: 'none' }), V, S, { ...relaxed, max: 2 })!, quick = mtbRoute(area({ lift: 'none' }), V, S, { ...fast, max: 2 })!;
check(slow.s > quick.s * 2, 'a slower rider takes longer');
check(mtbRoute(area(), [9, 47], H, DEFAULT_PREFS) === null, 'a start far from the area: no route');

console.log('one-way trails');
check(kinds(mtbRoute(area({ lift: 'none' }), V, H, DEFAULT_PREFS)) === 'trail:Road trail:Flow', 'not up Flow: round by the road and down it');
check(kinds(mtbRoute(area({ lift: 'none', flow2way: true }), V, H, DEFAULT_PREFS)) === 'trail:Flow', 'Flow both ways: pushed up it');

console.log('the trails the rider takes');
check(kinds(mtbRoute(area(), S, V, { ...DEFAULT_PREFS, max: 1 })) === 'trail:Road', 'S1 at most: the road down');
check(kinds(mtbRoute(area(), S, V, DEFAULT_PREFS)) === 'trail:Flow', 'S2: Flow, quicker');
check(kinds(mtbRoute(area(), S, V, { ...DEFAULT_PREFS, max: 5 })) === 'trail:Flow', 'S5: still Flow (Steep is slow)');
const opts = mtbRouteOptions(area(), S, V, 16, 600);
check(opts.map((o) => o.hardest).join() === '0,2' && opts[1].s < opts[0].s - 60,
  `down: the road, then the quicker Flow; Steep not offered (${opts.map((o) => o.hardest)})`);
check(mtbRouteOptions(area(), V, S, 16, 600).length === 1, 'up: one way, the lift (one option, not one per difficulty)');

console.log('starting and ending between vertices');
// a road 2.2 km long drawn as one edge (simplified), north and up 100 m; Steep's vertices far away
const road = (o?: 1): MtbArea => ({ ...area({ lift: 'none' }), trails: [{ n: 'Long', k: 'track', o, c: [[8.1, 46, 1000], [8.1, 46.02, 1100]] }] });
const mid: LngLat = [8.1007, 46.01], north: LngLat = [8.1, 46.0195], south: LngLat = [8.1, 46.0005];
const onRoad = mtbRoute(road(), mid, north, DEFAULT_PREFS);
check(kinds(onRoad) === 'trail:Long' && near(onRoad!.legs[0].m, 54, .05) && Math.round(onRoad!.up) === 48,
  `from the middle of a long edge, 54 m off it: on at the nearest point (${kinds(onRoad)}, a walk of ${onRoad && Math.round(onRoad.legs[0].m)} m, ${onRoad && Math.round(onRoad.up)} m up)`);
check(kinds(mtbRoute(road(), [8.1007, 46.005], mid, DEFAULT_PREFS)) === 'trail:Long', 'both on the one edge: along it between them');
check(mtbRoute(road(1), mid, south, DEFAULT_PREFS) === null && kinds(mtbRoute(road(1), south, mid, DEFAULT_PREFS)) === 'trail:Long',
  'one way: on it from the middle only its way');
// either side of a long straight trail, 230 m off it: not across it on foot (a zero-length ride), round by a road
const across: MtbArea = { ...road(), trails: [{ n: 'Long', k: 'path', c: [[8.1, 46, 1000], [8.1, 46.02, 1000]] },
  { n: 'Round', k: 'track', c: [[8.1 - 230 * lonM, 46.01, 1000], [8.1 - 230 * lonM, 46.025, 1000], [8.1 + 230 * lonM, 46.025, 1000], [8.1 + 230 * lonM, 46.01, 1000]] }] };
const crossed = mtbRoute(across, [8.1 - 230 * lonM, 46.01], [8.1 + 230 * lonM, 46.01], DEFAULT_PREFS);
check(kinds(crossed) === 'trail:Round', `either side of a trail: round by the road, not across on foot (${kinds(crossed)})`);
const nOn = nearestOn(road(), mid);
check(!!nOn && near(nOn.m, 54, .05) && Math.abs(nOn.ll[0] - 8.1) < 1e-9 && Math.abs(nOn.ll[1] - 46.01) < 1e-6 && nearestOn(road(), [8.11, 46.01]) === null,
  `nearestOn: the point on the line, ${nOn && Math.round(nOn.m)} m; none over ${REACH_M} m`);

console.log('walks pushed uphill');
// A at the foot of a switchback road, B at its top 150 m up, 520 m east; a stub of track 8 m long halfway between
// them and 75 m up. Timed flat, walking up to the stub, along it and on up (10 min) beat riding the road (18 min).
const low: LngLat = [8.2, 46.2], high: LngLat = [8.2 + 520 * lonM, 46.2];
const hill: MtbArea = {
  n: 'Hill', b: [8.2, 46.2, 8.21, 46.21], lifts: [], places: [],
  trails: [{ n: 'Switchback', k: 'track', c: [[...low, 1000], [8.2, 46.2 + 700 * dLat, 1075], [high[0], 46.2 + 700 * dLat, 1075], [...high, 1150]] },
    { n: 'Stub', k: 'track', c: [[8.2 + 256 * lonM, 46.2, 1075], [8.2 + 264 * lonM, 46.2, 1075]] }],
};
const upHill = mtbRoute(hill, low, high, DEFAULT_PREFS);
check(kinds(upHill) === 'trail:Switchback' && !!upHill && near(upHill.s, 1071, .02),
  `up: ridden round, not pushed up 150 m by the stub (${kinds(upHill)}, ${upHill && Math.round(upHill.s / 60)} min)`);
check(kinds(mtbRoute(hill, high, low, DEFAULT_PREFS)) === 'trail:Switchback', 'down: ridden too (walks down are on the flat)');

console.log('one walk at a time, the same joins for every option');
// F and G 500 m apart; a vertex of an S3 trail halfway (250 m from each: a stepping stone); an S2 trail round (1.7 km)
// and a gravel road further round (3.2 km). Walking from vertex to vertex would be quicker than either.
const F: LngLat = [8, 46.1], G: LngLat = [8, 46.1045];
const round = (w: number): [number, number, number][] => [[8, 46.1, 1000], [8 + w * lonM, 46.1, 1000], [8 + w * lonM, 46.1045, 1000], [8, 46.1045, 1000]];
const stones: MtbArea = {
  n: 'Stones', b: [8, 46.1, 8.02, 46.105], lifts: [], places: [],
  trails: [{ n: 'Round', k: 'track', c: round(1350) }, { n: 'Loop', k: 'path', d: 2, c: round(600) }, { n: 'Spur', k: 'path', d: 3, c: [[8, 46.10225, 1000], [8.01, 46.10225, 1000]] }],
};
const ladder = mtbRouteOptions(stones, F, G, 16, 600);
check(ladder.map((o) => o.hardest).join() === '0,2', `the road, then the S2 loop; no walk over the stepping stone (${ladder.map((o) => o.hardest)})`);
check(kinds(mtbRoute(stones, F, G, { ...DEFAULT_PREFS, max: 3 })) === 'trail:Loop', 'S3 allowed: still the loop, not 500 m on foot');
const spurOnly = mtbRoute({ ...stones, trails: [stones.trails[2]] }, F, G, { ...DEFAULT_PREFS, max: 3 });
check(!!spurOnly && spurOnly.legs.some((l) => l.kind === 'trail' && l.m > 0), 'the ends over 300 m apart: never on foot only (here out along the spur and back)');
// a point drawn twice halfway (a trail of no length): not a way back from on foot, which would hide the road
const dot: MtbArea = { ...stones, trails: [stones.trails[0], { n: 'Dot', k: 'track', c: [[8, 46.10225, 1000], [8, 46.10225, 1000]] }] };
check(kinds(mtbRoute(dot, F, G, DEFAULT_PREFS)) === 'trail:Round', `a trail of one point drawn twice halfway: still the road round (${kinds(mtbRoute(dot, F, G, DEFAULT_PREFS))})`);

console.log('a lift in two pieces');
const M: LngLat = [8, 46.009], top: LngLat = [8, 46.0178];
const pieces = (j?: 1): MtbArea => ({ ...area(), lifts: [{ n: 'G', k: 'gondola', c: [V, M] }, { n: 'G', k: 'gondola', c: [M, top], j }] });
const ride1 = distM(V, M) / 5.5, ride2 = distM(M, top) / 5.5, at0 = { ...DEFAULT_PREFS, max: 0 as Difficulty };
const sOf = (a: MtbArea, x: LngLat, y: LngLat) => mtbRoute(a, x, y, at0)?.s ?? NaN;
check(near(sOf(pieces(1), V, top), 240 + ride1 + ride2, .001), 'up from the bottom: one wait');
check(near(sOf(pieces(1), M, top), 240 + ride2, .001) && near(sOf(pieces(), M, top), 240 + ride2, .001), 'boarding at the middle station: a wait');
check(near(sOf(pieces(1), top, V), 240 + ride1 + ride2, .001) && near(sOf(pieces(1), M, V), 240 + ride1, .001), 'and down: one wait from the top, a wait boarding in the middle');
check(near(sOf(pieces(), V, top), 480 + ride1 + ride2, .001), 'two lifts: a wait each');
const unnamed = (j?: 1): MtbArea => ({ ...area(), lifts: pieces(j).lifts.map((l) => ({ ...l, n: undefined })) });
const liftLegs = (a: MtbArea, x: LngLat, y: LngLat) => mtbRoute(a, x, y, at0)?.legs.filter((l) => l.kind === 'lift').length;
check(liftLegs(unnamed(1), V, top) === 1 && liftLegs(unnamed(1), top, V) === 1 && liftLegs(unnamed(), V, top) === 2,
  'pieces with no name, ridden through: one lift, up and down; boarded twice: two');
const looped = mtbRoute({ ...area(), lifts: [{ n: 'Lift', k: 'gondola', c: [V, [8, 46.0178]], s: -1000 }] }, V, S, at0);
check(!!looped && near(looped.s, 240 + distM(V, [8, 46.0178]) / 5.5 + 22 / .9, .02), 'a lift time below 0 in the data: the line speed, no endless loop');

// Measuring the rider's speed (track.ts): trails straight down a meridian, a vertex every 111 m; fixes every second
// along a line at `ms` m/s
const line = (lon: number, z0: number, z1: number, t: Partial<Trail> = {}): Trail =>
  ({ k: 'path', ...t, c: Array.from({ length: 51 }, (_, i) => [lon, 46.05 - i * .001, z0 + (z1 - z0) * i / 50]) });
const ride: MtbArea = {
  n: 'Ride', b: [8.2, 46, 8.24, 46.05], places: [],
  lifts: [{ n: 'Chair', k: 'chair_lift', c: [[8.23, 46.0], [8.23, 46.05]] }],
  trails: [
    line(8.2, 1500, 1000, { n: 'Down', d: 2 }), // 9 %
    line(8.21, 1500, 1000, { n: 'Steep', d: 3 }),
    line(8.22, 1010, 1000, { n: 'Flat', d: 1, o: 1 }),
    line(8.2302, 1000, 1000, { n: 'Under', k: 'track' }), // 15 m beside the chair lift
    line(8.24, 1000, 1111, { n: 'Gentle', d: 4 }), // 2 %, rising southwards
    line(8.25, 1000, 1000, { n: 'Level', k: 'track' }), // drawn southwards, both ways
  ],
};
const fixes = (from: LngLat, to: LngLat, ms: number, o: { acc?: number; speed?: number; simulated?: boolean } = {}): Fix[] => {
  const n = Math.floor(distM(from, to) / ms);
  return Array.from({ length: n + 1 }, (_, i) => ({
    ll: [from[0] + (to[0] - from[0]) * i / n, from[1] + (to[1] - from[1]) * i / n] as LngLat,
    acc: o.acc ?? 5, t: 1e12 + i * 1000, speed: o.speed ?? null, simulated: o.simulated,
  }));
};
const rideOn = (fs: Fix[]) => {
  const st: Tracker = { last: null }, h: History = {};
  for (const f of fs) { const x = trackFix(st, ride, f); if (x) addStretch(h, '2026-12-12', x); }
  return tally(h);
};
const keys = (d: Record<string, unknown>) => Object.keys(d).join();
console.log('measuring the speed');
const down = rideOn(fixes([8.2, 46.045], [8.2, 46.005], 5))['down2'];
check(!!down && near(down.m, 4448, .01) && near(down.dz, -400, .01) && near(down.m / down.s * 3.6, 18, .01),
  `down Down: down2, ${down && Math.round(down.m)} m, ${down && Math.round(down.dz)} m, ${down && (down.m / down.s * 3.6).toFixed(1)} km/h`);
const up = rideOn(fixes([8.2, 46.005], [8.2, 46.045], 2));
check(keys(up) === 'up2' && near(up.up2.dz, 400, .01) && near(up.up2.dz / up.up2.s * 3600, 648, .01),
  `up Down at 7 km/h: up2, ${Math.round(up.up2?.dz)} m at ${Math.round(up.up2?.dz / up.up2?.s * 3600)} m/h`);
check(!keys(rideOn(fixes([8.2, 46.005], [8.2, 46.045], 6))), 'up it at 22 km/h (1,940 m/h): a lift, not counted');
check(!keys(rideOn(fixes([8.21, 46.005], [8.21, 46.045], 2))), 'up S3 at 9 %: pushing, not counted');
check(keys(rideOn(fixes([8.21, 46.045], [8.21, 46.005], 4))) === 'down3', 'down it: down3');
check(keys(rideOn(fixes([8.22, 46.045], [8.22, 46.005], 5))) === 'flat1', 'along Flat its way: flat1');
check(!keys(rideOn(fixes([8.22, 46.005], [8.22, 46.045], 5))), 'against the way of one-way Flat: nothing');
check(!keys(rideOn(fixes([8.23, 46.005], [8.23, 46.045], 3))), 'riding the chair lift beside a track: nothing');
check(keys(rideOn(fixes([8.2302, 46.005], [8.2302, 46.045], 5))) === 'flat0', 'riding that track (nearer it than the lift): flat0');
check(!keys(rideOn(fixes([8.2, 46.045], [8.2, 46.005], 5, { acc: 40 }))), 'coarse fixes: nothing');
check(!keys(rideOn(fixes([8.24, 46.045], [8.24, 46.005], 2))) && keys(rideOn(fixes([8.24, 46.005], [8.24, 46.045], 4))) === 'flat4',
  'S4 rising 2 %: pushing, not flat4; falling 2 %: flat4');
// standing 10 min: fixes 4 m apart along the trail every second, 5 m accurate, the phone's speed 0 or none
const standing = (speed: number | null) => Array.from({ length: 600 }, (_, i): Fix => ({ ll: [8.2, 46.02 + (i % 2 ? 2 : -2) * dLat], acc: 5, t: 1e12 + i * 1000, speed }));
check(!keys(rideOn(standing(0))) && !keys(rideOn(standing(null))), 'standing, the fixes 4 m apart every second: nothing');
// a hairpin: 500 m down, 40 m across, 500 m back; a fix nearer the other leg is not 100 m along the trail
const hair: MtbArea = { ...ride, lifts: [], trails: [{ n: 'Hairpin', k: 'path', d: 2, c: [[8.1, 46.02, 1500], [8.1, 46.02 - 500 * dLat, 1450], [8.1 + 40 * lonM, 46.02 - 500 * dLat, 1446], [8.1 + 40 * lonM, 46.02, 1396]] }] };
const hairFix = (east: number, south: number, t: number, acc = 5): Fix => ({ ll: [8.1 + east * lonM, 46.02 - south * dLat], acc, t: 1e12 + t * 1000 });
const hst: Tracker = { last: null };
trackFix(hst, hair, hairFix(15, 400, 0));
check(!!trackFix(hst, hair, hairFix(15, 450, 5)), 'down the hairpin\'s first leg: counted');
check(!trackFix(hst, hair, hairFix(28, 470, 10)), 'a fix snapped onto its other leg: not 100 m along the trail');
// round the hairpin at 5 km/h, 20 m accurate: held for long, it is not taken for the other leg
const round20: Fix[] = [];
for (let a = 300, i = 0; a < 740; a += 1.39, i++) round20.push(hairFix(a < 500 ? 0 : a < 540 ? a - 500 : 40, a < 500 ? a : a < 540 ? 500 : 1040 - a, i, 20));
const hst2: Tracker = { last: null }, hh: History = {};
for (const f of round20) { const x = trackFix(hst2, hair, f); if (x) addStretch(hh, '2026-12-12', x); }
const roundM = Object.values(tally(hh)).reduce((a, t) => a + t.m, 0);
check(roundM > 440 * .75, `round the hairpin at 5 km/h, 20 m accurate: ${Math.round(roundM)} m of 440 counted`);
// GPS error that lasts (each fix's 90 % of the one before's), `sigma` m each way, `acc` m said
const wander = (fs: Fix[], sigma: number, acc: number) => {
  let ex = 0, ey = 0;
  return fs.map((f) => {
    ex = .9 * ex + (rnd() * 2 - 1) * sigma * .75; ey = .9 * ey + (rnd() * 2 - 1) * sigma * .75;
    return { ...f, acc, ll: [f.ll[0] + ex * lonM, f.ll[1] + ey * dLat] as LngLat };
  });
};
const slow20 = rideOn(wander(fixes([8.2, 46.005], [8.2, 46.045], 1.39), 8, 20)).up2;
check(!!slow20 && slow20.m > 4448 * .8 && near(slow20.m / slow20.s * 3.6, 5, .15),
  `climbing at 5 km/h, fixes 20 m accurate: ${slow20 && Math.round(slow20.m)} m of 4448 at ${slow20 && (slow20.m / slow20.s * 3.6).toFixed(1)} km/h`);
const back = rideOn(wander(fixes([8.25, 46.005], [8.25, 46.045], 5), 6, 15)).flat0;
check(!!back && back.m > 4448 * .9 && near(back.m / back.s * 3.6, 18, .1), `against the way a two-way track is drawn, 15 m accurate: ${back && Math.round(back.m)} m at ${back && (back.m / back.s * 3.6).toFixed(1)} km/h`);
const still = rideOn(wander(Array.from({ length: 600 }, (_, i): Fix => ({ ll: [8.2, 46.02], acc: 15, t: 1e12 + i * 1000 })), 8, 15));
check(Object.values(still).reduce((a, t) => a + t.m, 0) < 30, `standing 10 min, fixes 15 m accurate wandering: ${Math.round(Object.values(still).reduce((a, t) => a + t.m, 0))} m counted`);
const slowUp = rideOn(fixes([8.2, 46.005], [8.2, 46.045], 1.4)).up2;
check(!!slowUp && near(slowUp.m, 4448, .02), `climbing at 5 km/h, 1.4 m a second: counted (${slowUp && Math.round(slowUp.m)} m)`);
check(!keys(rideOn(fixes([8.2, 46.045], [8.2, 46.005], 5, { simulated: true }))), 'simulated fixes: nothing');
const full = fixes([8.2, 46.045], [8.2, 46.035], 5);
const jumpy = [...full];
jumpy[40] = { ...jumpy[40], ll: [8.25, 46.04] }; // one fix 3.5 km off
const jt = rideOn(jumpy).down2, ft = rideOn(full).down2, gt = rideOn(full.filter((_, i) => i < 30 || i > 60)).down2;
check(!!jt && near(jt.m, ft.m, .01) && jt.top < 25, `a GPS jump is left out (${jt && Math.round(jt.m)} m of ${Math.round(ft.m)}, top ${jt && Math.round(jt.top)})`);
check(!!gt && Math.abs(ft.s - gt.s - 32) <= 2, `a gap of 31 s is not measured (${gt && ft.s - gt.s} s fewer)`);
check(Math.round(rideOn(fixes([8.2, 46.045], [8.2, 46.005], 5, { speed: 5.5 })).down2.top) === 20, "the top speed: the phone's where it fits");

console.log('what is kept');
// two tabs on one storage: B holds a stretch, A deletes the history, B saves before its storage event comes
{
  const store = new Map<string, string>();
  let full = false;
  const st = { get: (k: string) => store.get(k) ?? null, set: (k: string, v: string) => !full && !!store.set(k, v), remove: (k: string) => void store.delete(k) };
  const ride: Stretch = { k: 'down', d: 2, s: 10, m: 50, dz: -5, top: 20 };
  const tabA: Kept = { seen2: null, unsaved: [] }, tabB: Kept = { seen2: null, unsaved: [] };
  hold(st, tabA, '2026-12-11', ride);
  writeHistory(st, tabA);
  readHistory(st, tabB);
  hold(st, tabB, '2026-12-12', ride);
  deleteHistory(st);
  writeHistory(st, tabB);
  check(!store.has('history2') && !keys(readHistory(st, { seen2: null, unsaved: [] })), 'deleted in another tab: riding held before it not written back');
  full = true;
  hold(st, tabB, '2026-12-13', ride);
  writeHistory(st, tabB);
  full = false;
  writeHistory(st, tabB);
  check(keys(readHistory(st, tabA)) === '2026-12-13', 'riding after the deletion kept, and written once there is room');
}
const bad = migrateHistory({
  '2026-12-12': { down2: { s: 10, m: 50, dz: -5, top: 20 }, up3: { s: 10, m: 50, dz: 5, top: 9 }, up4: { s: 10, m: 50, dz: 5, top: 5 },
    down6: { s: 1, m: 1, dz: 0, top: 1 }, flat1: { s: 0, m: 1, dz: 0, top: 1 }, bogus: { s: 1, m: 1, dz: 0, top: 1 },
    down0: { s: 10, m: 'x', dz: 0, top: 1 }, down1: { s: 10, m: 5, dz: NaN, top: 1 }, flat0: { s: 10, m: 5, dz: 0, top: -1 }, up0: null },
  'garbage': { down2: { s: 1, m: 1, dz: 0, top: 1 } }, '2026-12-11': { down2: { s: 10 } }, '2026-12-10': [],
});
check(keys(bad) === '2026-12-12' && keys(bad['2026-12-12']) === 'down2:-10,up3:+10', `corrupt first-version history: the good sums kept (${JSON.stringify(bad)})`);
check([null, [], 'x', 5].every((x) => keys(sanitize(x)) === '') && measuredKmh(bad) === null && tally(bad).down2?.m === 50, 'not an object: none');
const dated = sanitize({ '2026-99-99': { 'down2:-10': { s: 10, m: 50, dz: -5, top: 1 } }, '2026-02-30': { 'down2:-10': { s: 10, m: 50, dz: -5, top: 1 } },
  '2026-02-28': { 'down2:-10': { s: 10, m: 50, dz: -5, top: 1 }, 'down2:x': { s: 1, m: 1, dz: 0, top: 0 } } });
check(keys(dated) === '2026-02-28' && keys(dated['2026-02-28']) === 'down2:-10', `only real days and keys (${JSON.stringify(dated)})`);
const days: History = {};
for (let i = 0; i < MAX_DAYS + 5; i++) addStretch(days, nextDay('2026-01-01', i), { k: 'down', d: 1, s: 1, m: 5, dz: -1, top: 18 });
check(keys(days).split(',').length === MAX_DAYS && !days['2026-01-01'], `${MAX_DAYS} days kept, the oldest gone`);
check(tally(days).down1?.s === MAX_DAYS && measuredKmh(days) === null, 'not enough riding for a speed');

console.log("the router's prefs from what is measured");
// what the model itself gives a rider, stretch by stretch: read back, the same prefs
const measure = (P: Prefs, xs: [Kind, Difficulty, number, number][]) => {
  const h: History = {};
  xs.forEach(([k, d, m, dz], i) => addStretch(h, nextDay('2026-12-01', i % 3), { k, d, m, dz, s: segmentSeconds(m, dz, d, P), top: 30 }));
  return h;
};
const roundTrip = (P: Prefs, xs: [Kind, Difficulty, number, number][]) => { const h = measure(P, xs), k = measuredKmh(h); return [k, k && measuredClimb(h, k)]; };
const mixed: [Kind, Difficulty, number, number][] = [['down', 0, 5000, -400], ['down', 2, 3000, -300], ['down', 5, 1000, -200], ['flat', 1, 2000, -20],
  ['flat', 0, 2000, 40], ['up', 0, 4000, 320], ['up', 1, 2000, 200], ['up', 2, 1000, 100]];
for (const P of [{ kmh: 20, climb: 750, max: 5 }, { kmh: 32, climb: 600, max: 5 }, { kmh: 9, climb: 300, max: 5 }] as Prefs[]) {
  const [k, c] = roundTrip(P, mixed);
  check(k === P.kmh && c === P.climb, `${P.kmh} km/h and ${P.climb} m/h back, past the top speed and the walking floor, level rises too (${k}, ${c})`);
}
for (const P of [{ kmh: 24, climb: 900, max: 5 }, { kmh: 12, climb: 450, max: 5 }] as Prefs[]) {
  const k = measuredKmh(measure(P, [['flat', 0, 5000, 149], ['flat', 1, 2000, 50], ['flat', 2, 1000, 20]]));
  check(k === P.kmh, `only gentle rises, no climbs: ${P.kmh} km/h back at the presets' climbing rate (${k})`);
}
const twoSlopes = measuredKmh(measure({ ...DEFAULT_PREFS, max: 5 }, [['down', 2, 1000, -40], ['down', 2, 1000, -300], ['down', 2, 1000, -40], ['down', 2, 1000, -300]]));
check(twoSlopes === 16, `S2 at −4 % and −30 % at Steady: 16 back, not the mean slope's (${twoSlopes})`);
const v1 = { '2026-12-12': { down2: { s: 700, m: 3000, dz: -300, top: 20 }, 'flat0:0': { s: 60, m: 300, dz: 1.5, top: 20 }, flat4: { s: 700, m: 1000, dz: 20, top: 9 } } };
const moved = migrateHistory(v1);
check(keys(moved['2026-12-12']) === 'down2:-10,flat0:+0,flat4:+2' && measuredKmh(moved) !== null && measuredClimb(moved, 16) === null,
  `history of the first versions: each sum at its mean grade, level ones to the speed only (${keys(moved['2026-12-12'])})`);
check(keys(sanitize(v1)) === '' && keys(sanitize({ d: { 'up0:6': { s: 1, m: 5, dz: .3, top: 9 } } })) === '', 'kept now: the old keys are not read as new');
const signs: History = {};
addStretch(signs, '2026-12-12', { k: 'flat', d: 0, s: 60, m: 300, dz: -3, top: 18 });
addStretch(signs, '2026-12-12', { k: 'flat', d: 0, s: 60.04, m: 300.04, dz: 5.004, top: 18.04 });
check(keys(signs['2026-12-12']) === 'flat0:-2,flat0:+2' && JSON.stringify(signs['2026-12-12']['flat0:+2']) === '{"s":60,"m":300,"dz":5,"top":18}',
  `level falling and rising apart, kept to 0.1 (${JSON.stringify(signs)})`);
const levelUp: History = {};
for (let i = 0; i < 40; i++) addStretch(levelUp, '2026-12-12', { k: 'flat', d: 0, s: 30, m: 120, dz: 2.4, top: 16 });
check(measuredClimb(levelUp, 16) === null && measuredKmh(levelUp) !== null, 'rising on the level: the speed, never the climbing rate');
check(measuredClimb({ d: { up0: { s: 599, m: 2000, dz: 150, top: 10 } } }, 16) === null, 'under 10 min of climbing: no rate');
check(measuredKmh({ d: { down0: { s: 600, m: 30000, dz: -2000, top: 0 } } }) === 40 && measuredKmh({ d: { down0: { s: 600, m: 300, dz: -20, top: 0 } } }) === 6,
  "kept within the router's 6–40 km/h");
check(measuredClimb({ d: { up0: { s: 600, m: 100, dz: 10, top: 0 } } }, 16) === 100 && measuredClimb({ d: { up0: { s: 600, m: 10000, dz: 1000, top: 0 } } }, 16) === 2000,
  'and 100–2000 m/h');

console.log('the area a point is in, where boxes overlap');
const P0: LngLat = [8.005, 46.005];
const big = { id: 'big', b: [7.99, 46, 8.03, 46.03] as [number, number, number, number] };
const small = { id: 'small', b: [8, 46, 8.01, 46.01] as [number, number, number, number] };
const at = (loaded: [string, MtbArea][], ll = P0) => areasAt([big, small], new Map(loaded), ll).map((a) => a.id).join();
const bigData: MtbArea = { ...area(), b: big.b, trails: [{ k: 'path', c: [[8.005, 46.006, 0], [8.005, 46.004, 0]] }], lifts: [] };
const smallData: MtbArea = { ...area(), b: small.b, trails: [], lifts: [{ k: 'gondola', c: [[8.009, 46.018], [8.0095, 46.019]] }] };
check(at([['big', bigData], ['small', smallData]]) === 'big,small', 'both loaded: the one whose trails and lifts are nearest');
check(at([]) === 'small,big' && at([], [9, 47]) === '', 'neither loaded: the smaller box; in no box: none');
// big's trail passes through the point, its vertices 1.7 km off; small's lift ends 200 m off
const longLine: MtbArea = { ...bigData, trails: [{ k: 'track', c: [[8.005, 45.99, 0], [8.005, 46.02, 0]] }] };
const liftNear: MtbArea = { ...smallData, lifts: [{ k: 'gondola', c: [[8.005, 46.0068], [8.006, 46.008]] }] };
check(at([['big', longLine], ['small', liftNear]]) === 'big,small', 'nearest by the lines, not their vertices');

console.log('which area a route is planned in, and from where');
{
  // A (west) and B (east) overlap around the end; a way there only from inside A
  const A = { id: 'A', b: [8, 46, 8.02, 46.02] as [number, number, number, number] };
  const B = { id: 'B', b: [8.01, 46, 8.03, 46.02] as [number, number, number, number] };
  const inA: LngLat = [8.002, 46.01], inB: LngLat = [8.028, 46.01], away: LngLat = [9, 47];
  const route = (a: { id: string }, f: LngLat) => (a.id === 'A' && f[0] < 8.01 ? [`${a.id} from ${f[0]}`] : []);
  const pick = (near: typeof A[], lost: typeof A[], start: LngLat | null, you: LngLat | null) => {
    const p = pickArea(near, lost, start && { title: 'the lift top', ll: start }, you, 0, route);
    return p && `${p.area.id} ${p.from?.title ?? '-'} ${p.options.length}`;
  };
  check(pick([A], [B], null, inA) === 'A your position 1', 'an overlapping area that failed to load does not hide a way in one that loaded');
  check(pick([A], [B], null, inB) === null && pick([], [A, B], null, inA) === null,
    'no way there and the failed area holds you, or none loaded: the connection');
  check(pick([A, B], [], inA, inB) === 'A the lift top 1', 'a start picked in A, you in B: from the start');
  check(pick([B], [], inA, inB) === 'B the lift top 0' && pick([B], [A], inA, inB) === null,
    'a start in an area not at the end: no way from it, never your position (or the connection, if that area failed)');
  check(pick([A, B], [], away, inA) === 'A the lift top 0', 'a start in no area there: still that start, not your position');
}

console.log('the journeys the rows take a bike on');
{
  // rides of these trips' bikes (a ride of two trips: stayed seated), and a walk
  const j = (...rides: Bikes[][]) => ({ parts: [{ type: 'walk' as const }, ...rides.map((legs) => ({ type: 'ride' as const, legs: legs.map((bikes) => ({ bikes })) }))] });
  check(bikesOk(j()) && !bikeReservation(j()), 'on foot all the way');
  check(bikesOk(j([Bikes.UNSPECIFIED], [Bikes.ALLOWED])) && !bikeReservation(j([Bikes.UNSPECIFIED], [Bikes.ALLOWED])), 'nothing said, or bikes taken');
  check(bikesOk(j([Bikes.ALLOWED], [Bikes.RESERVATION])) && bikeReservation(j([Bikes.ALLOWED], [Bikes.RESERVATION])), 'a reservation needed: taken, and said');
  check(!bikesOk(j([Bikes.ALLOWED], [Bikes.ALLOWED, Bikes.NONE])) && !bikesOk(j([Bikes.NONE, Bikes.RESERVATION])), 'a trip that takes no bikes: not taken');
}

// Every area of mtb/: from the valley station of its longest lift, to each of up to 3 of its places
if (fs.existsSync('mtb/areas.json')) {
  console.log('the bike areas of mtb/');
  const areas: { id: string; n: string }[] = JSON.parse(fs.readFileSync('mtb/areas.json', 'utf8'));
  const all = new Map(areas.map((a) => [a.id, JSON.parse(fs.readFileSync(`mtb/${a.id}.json`, 'utf8')) as MtbArea]));
  let routed = 0, asked = 0, ms = 0, longWalks = 0, twins = 0;
  for (const data of all.values()) {
    const len = (c: LngLat[]) => c.reduce((s, p, i) => (i ? s + distM(c[i - 1], p) : 0), 0);
    const lift = [...data.lifts].sort((x, y) => len(y.c) - len(x.c))[0];
    for (const p of data.places.slice(0, 3)) {
      asked++;
      const t = performance.now();
      if (mtbRoute(data, lift.c[0], p.c, DEFAULT_PREFS)) routed++;
      ms = Math.max(ms, performance.now() - t);
      // every option: no walk on from vertex to vertex (to and from the trails, and one join, at most), no two as hard
      const opts = mtbRouteOptions(data, lift.c[0], p.c, DEFAULT_PREFS.kmh, DEFAULT_PREFS.climb);
      for (const r of opts) longWalks += r.legs.filter((l) => l.kind === 'walk' && l.m > 2 * REACH_M + JOIN_M + 1).length;
      twins += opts.length - new Set(opts.map((r) => r.hardest)).size;
    }
  }
  check(areas.length > 100, `${areas.length} areas`);
  check(routed > asked * .7, `${routed} of ${asked} places reached from a valley station`);
  check(!longWalks, `${longWalks} walks longer than ${2 * REACH_M + JOIN_M} m in the options`);
  check(!twins, `${twins} options as hard as another`);
  check(ms < 1500, `the slowest route took ${Math.round(ms)} ms`);
  const boxes = [...all].map(([id, d]) => ({ id, b: d.b }));
  const astray = [...all].flatMap(([id, d]) => d.places.filter((p) => !areasAt(boxes, all, p.c, REACH_M / 111_195).some((a) => a.id === id)).map((p) => `${p.n} (${id})`));
  check(!astray.length, `every place in its own area's box${astray.length ? ': not ' + astray.slice(0, 5).join(', ') : ''}`);
  const unreached = [...all].flatMap(([id, d]) => d.places.filter((p) => !nearestOn(d, p.c)).map((p) => `${p.n} (${id})`));
  check(!unreached.length, `every place where a route can end${unreached.length ? ': not ' + unreached.slice(0, 5).join(', ') : ''}`);
  // a trail passing within JOIN_M of a lift end has a vertex that close (the router joins lift ends to vertices only)
  const seg = (p: LngLat, a: number[], b: number[]) => {
    const kx = Math.cos(p[1] * Math.PI / 180) * 111_195, ax = (a[0] - p[0]) * kx, ay = (a[1] - p[1]) * 111_195;
    const dx = (b[0] - a[0]) * kx, dy = (b[1] - a[1]) * 111_195, t = Math.max(0, Math.min(1, -(ax * dx + ay * dy) / (dx * dx + dy * dy || 1e-18)));
    return Math.hypot(ax + t * dx, ay + t * dy);
  };
  const apart = [...all].flatMap(([id, d]) => d.lifts.flatMap((l) => [l.c[0], l.c[l.c.length - 1]].flatMap((e) => d.trails
    .filter((t) => t.c.some((q, i) => i && seg(e, t.c[i - 1], q) < JOIN_M - 1) && !t.c.some((q) => distM(q, e) <= JOIN_M)).map(() => `${l.n} (${id})`))));
  check(!apart.length, `every lift end joined to the trails passing it${apart.length ? ': not ' + apart.slice(0, 5).join(', ') : ''}`);
} else console.log('(no mtb/areas.json: the real areas are not checked)');

console.log(`\n${passed} passed, ${failed} failed`);
if (failed) process.exit(1);
