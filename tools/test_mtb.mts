// Tests for the mountain biking add-on's router (src/extensions/mtb/route.ts): the speed model's worked examples,
// smoothed heights, climbing or the lift, one-way trails, the hardest trails the rider takes, and a route in every
// bike area of mtb/ (tools/build_mtb.py); and for measuring the rider's speed (track.ts): down, flat and up counted
// under the trail's difficulty, lifts, pushing, coarse fixes and jumps not, and the router's prefs read back from it.
// Offline; exit code 1 on any failure.
//
//   node tools/test_mtb.mts
import fs from 'node:fs';
import {
  areasAt, mtbRoute, mtbRouteOptions, segmentSeconds, profile, distM, DEFAULT_PREFS, PRESETS, REACH_M, JOIN_M,
  type MtbArea, type LngLat, type Trail, type Prefs,
} from '../src/extensions/mtb/route.ts';
import { trackFix, addStretch, tally, measuredKmh, measuredClimb, sanitize, MAX_DAYS, type History, type Tracker } from '../src/extensions/mtb/track.ts';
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
const dLat = 1 / 111_195;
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
  return h['2026-12-12'] || {};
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
check(!keys(rideOn(fixes([8.2, 46.045], [8.2, 46.005], 5, { simulated: true }))), 'simulated fixes: nothing');
const full = fixes([8.2, 46.045], [8.2, 46.035], 5);
const jumpy = [...full];
jumpy[40] = { ...jumpy[40], ll: [8.25, 46.04] }; // one fix 3.5 km off
const jt = rideOn(jumpy).down2, ft = rideOn(full).down2, gt = rideOn(full.filter((_, i) => i < 30 || i > 60)).down2;
check(!!jt && near(jt.m, ft.m, .01) && jt.top < 25, `a GPS jump is left out (${jt && Math.round(jt.m)} m of ${Math.round(ft.m)}, top ${jt && Math.round(jt.top)})`);
check(!!gt && ft.s - gt.s === 32, `a gap of 31 s is not measured (${gt && ft.s - gt.s} s fewer)`);
check(Math.round(rideOn(fixes([8.2, 46.045], [8.2, 46.005], 5, { speed: 5.5 })).down2.top) === 20, "the top speed: the phone's where it fits");

console.log('what is kept');
const bad = sanitize({
  '2026-12-12': { down2: { s: 10, m: 50, dz: -5, top: 20 }, up3: { s: 10, m: 50, dz: 5, top: 9 }, up4: { s: 10, m: 50, dz: 5, top: 5 },
    down6: { s: 1, m: 1, dz: 0, top: 1 }, flat1: { s: 0, m: 1, dz: 0, top: 1 }, bogus: { s: 1, m: 1, dz: 0, top: 1 },
    down0: { s: 10, m: 'x', dz: 0, top: 1 }, down1: { s: 10, m: 5, dz: NaN, top: 1 }, flat0: { s: 10, m: 5, dz: 0, top: -1 }, up0: null },
  'garbage': { down2: { s: 1, m: 1, dz: 0, top: 1 } }, '2026-12-11': { down2: { s: 10 } }, '2026-12-10': [],
});
check(keys(bad) === '2026-12-12' && keys(bad['2026-12-12']) === 'down2,up3', `corrupt history: the good sums kept (${JSON.stringify(bad)})`);
check([null, [], 'x', 5].every((x) => keys(sanitize(x)) === '') && measuredKmh(bad) === null && tally(bad).down2?.m === 50, 'not an object: none');
const days: History = {};
for (let i = 0; i < MAX_DAYS + 5; i++) addStretch(days, nextDay('2026-01-01', i), { k: 'down', d: 1, s: 1, m: 5, dz: -1, top: 18 });
check(keys(days).split(',').length === MAX_DAYS && !days['2026-01-01'], `${MAX_DAYS} days kept, the oldest gone`);
check(tally(days).down1?.s === MAX_DAYS && measuredKmh(days) === null, 'not enough riding for a speed');

console.log("the router's prefs from what is measured");
// sums the model itself gives for a rider of 20 km/h and 750 m/h, over two days: read back, the same prefs
const P: Prefs = { kmh: 20, climb: 750, max: 5 };
const seg = (k: string, d: 0 | 1 | 2 | 3, m: number, dz: number) => ({ [k + d]: { s: segmentSeconds(m, dz, d, P), m, dz, top: 30 } });
const model: History = {
  '2026-12-11': { ...seg('down', 0, 5000, -400), ...seg('up', 0, 4000, 320), ...seg('flat', 1, 2000, -5) },
  '2026-12-12': { ...seg('down', 2, 3000, -300), ...seg('down', 3, 800, -100), ...seg('up', 1, 2000, 200), ...seg('up', 2, 1000, 100) },
};
const mk = measuredKmh(model);
check(mk === 20 && measuredClimb(model, mk) === 750, `20 km/h and 750 m/h back (${mk}, ${mk && measuredClimb(model, mk)})`);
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
} else console.log('(no mtb/areas.json: the real areas are not checked)');

console.log(`\n${passed} passed, ${failed} failed`);
if (failed) process.exit(1);
