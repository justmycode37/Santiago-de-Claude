// Tests for the ski add-on's router (src/extensions/ski/route.ts): up the lift and down the run, the hardest runs the
// skier takes, one-way runs, lifts that ride down, and a route in every ski area of ski/ (tools/build_ski.py); and
// for measuring the skier's speed (track.ts): a run counted under its colour, lifts, coarse fixes and jumps not; and
// the piste maps' pixel for a position (src/extensions/ski/pistemap.ts, ski/maps.json); and Ski down's valley stop and
// when the skier is down there; and Ski there's top stations, and the times on skis from many starts at once.
// Offline; exit code 1 on any failure.
//
//   node tools/test_ski.mts
import fs from 'node:fs';
import { areasAt, skiRoute, skiRouteOptions, skiStations, skiTimes, distM, downAt, valleyStop, viaOnLifts, DEFAULT_PREFS, REACH_M, JOIN_M, type SkiArea, type LngLat } from '../src/extensions/ski/route.ts';
import { loadedThere, pickArea, startOn, triedIn, viaPastStop, viaToTop } from '../src/extensions/mtb/plan.ts';
import { trackFix, addStretch, tally, measuredKmh, sanitize, MAX_DAYS, type History, type Tracker } from '../src/extensions/ski/track.ts';
import { fromSwiss, nextDay, swissParts } from '../src/swiss-time.ts';
import type { Fix } from '../src/gps-filter.ts';
import { mapPixel, onMap, pickMap, type AreaMaps, type PisteMap } from '../src/extensions/ski/pistemap.ts';

let passed = 0, failed = 0;
const check = (ok: boolean, what: string) => { if (ok) passed++; else failed++; console.log(`  ${ok ? 'ok  ' : 'FAIL'}  ${what}`); };

// A valley station V, a summit S 2 km north, a red run down from S to V on the east, a black one on the west, and a
// hut H halfway down the red run. The lift's top is 25 m from the runs' start (no shared node: a join on foot).
const V: LngLat = [8, 46], S: LngLat = [8, 46.018];
const east = (t: number): LngLat => [8.012, 46.018 - t * .018];
const west = (t: number): LngLat => [7.999, 46.018 - t * .018];
const H: LngLat = [8.012, 46.009];
const area = (liftKind = 'chair_lift'): SkiArea => ({
  n: 'Test', b: [7.99, 46, 8.01, 46.02], places: [{ n: 'Hut', k: 'restaurant', c: H }],
  lifts: [{ n: 'Lift', k: liftKind, c: [V, [8, 46.009], [8, 46.0178]] }],
  pistes: [
    { n: 'Red', d: 'intermediate', c: [[8.0003, 46.018], ...[0, .25, .5, .75].map(east), [8.0003, 46.0001]] },
    { n: 'Black', d: 'advanced', c: [[7.9997, 46.018], ...[0, .5].map(west), [7.9997, 46.0001]] },
  ],
});
const kinds = (r: ReturnType<typeof skiRoute>) => r ? r.legs.filter((l) => l.kind !== 'walk').map((l) => l.kind + ':' + l.name).join(' ') : 'none';

console.log('up the lift, down the run');
const r = skiRoute(area(), V, H, DEFAULT_PREFS);
check(kinds(r) === 'lift:Lift piste:Red', `to the hut: lift then the red run (${kinds(r)})`);
check(!!r && r.legs[r.legs.length - 1].c.at(-1)![1] === H[1], 'it ends at the hut');
check(!!r && r.s > 120 && r.s < 30 * 60, `in a believable time (${r && Math.round(r.s / 60)} min)`);

console.log('the runs the skier takes');
check(kinds(skiRoute(area(), S, V, DEFAULT_PREFS)) === 'piste:Black', 'down: the black run is shorter');
check(kinds(skiRoute(area(), S, V, { ...DEFAULT_PREFS, max: 'intermediate' })) === 'piste:Red', 'no black runs: the red one');
check(skiRoute(area(), S, V, { ...DEFAULT_PREFS, max: 'easy' }) === null, 'blue runs only: no way down');

console.log('the options');
const opts = skiRouteOptions(area(), S, V, 25);
check(opts.map((o) => o.hardest).join() === 'intermediate,advanced', `down: red, then the quicker black (${opts.map((o) => o.hardest)})`);
check(opts.length === 2 && opts[1].s < opts[0].s, 'each option quicker than the one before');
check(skiRouteOptions(area(), V, S, 25).length === 1, 'up: one way, the lift (one option, not one per colour)');

console.log('which way');
check(kinds(skiRoute(area(), V, S, DEFAULT_PREFS)) === 'lift:Lift', 'up: the lift, never a run uphill');
check(skiRoute(area(), S, [8, 46.0005], { ...DEFAULT_PREFS, max: 'easy' }) === null, 'a chair lift does not ride down');
check(kinds(skiRoute(area('gondola'), S, V, { ...DEFAULT_PREFS, max: 'easy' })) === 'lift:Lift', 'a gondola does');
check(skiRoute(area('gondola'), S, V, { ...DEFAULT_PREFS, max: 'easy', skisDown: true }) === null
  && kinds(skiRouteOptions(area('gondola'), S, V, 25, undefined, true)[0]) === 'piste:Red', 'on skis down (Ski down): not the gondola, the runs');
check(skiRoute(area(), [9, 47], H, DEFAULT_PREFS) === null, 'a start far from the area: no route');
const slow = skiRoute(area(), S, V, { ...DEFAULT_PREFS, kmh: 12 })!, fast = skiRoute(area(), S, V, { ...DEFAULT_PREFS, kmh: 40 })!;
check(slow.s > fast.s * 2, 'a slower skier takes longer');

console.log('lift waits (Lift busyness)');
const up = skiRoute(area(), V, S, DEFAULT_PREFS)!;
check(skiRoute(area(), V, S, { ...DEFAULT_PREFS, waits: [600] })!.s - up.s === 480, 'a 10 min wait instead of 2 adds 8 min');
check(skiRoute(area(), V, S, { ...DEFAULT_PREFS, waits: [Infinity] }) === null, 'a closed lift is not ridden');
// the lift drawn as two ways, the second going on from the first (tools/build_ski.py chain_lifts): one wait, one leg
const halves = (j?: 1): SkiArea => ({ ...area(), lifts: [{ n: 'Lift', k: 'chair_lift', c: [V, [8, 46.009]] }, { n: 'Lift', k: 'chair_lift', c: [[8, 46.009], [8, 46.0178]], j }] });
const two = skiRoute(halves(1), V, S, DEFAULT_PREFS)!;
check(Math.abs(two.s - up.s) < 1 && kinds(two) === 'lift:Lift', `a lift in two pieces: one wait, one leg (${Math.round(two.s - up.s)} s, ${kinds(two)})`);
check(Math.round(skiRoute(halves(), V, S, DEFAULT_PREFS)!.s - up.s) === 120, 'two lifts: a wait each');
check(!!skiRoute(halves(1), [8, 46.009], S, DEFAULT_PREFS), 'on at the station between');
const gondola = (j?: 1): SkiArea => ({ ...halves(j), lifts: halves(j).lifts.map((l) => ({ ...l, k: 'gondola' })) });
const downOne = skiRoute(gondola(1), [8, 46.0178], [8, 46.009], { ...DEFAULT_PREFS, max: 'novice' })!;
const downTwo = skiRoute(gondola(), [8, 46.0178], [8, 46.009], { ...DEFAULT_PREFS, max: 'novice' })!;
check(Math.abs(downOne.s - downTwo.s) < 1, 'riding the top piece down: boarded at the top, a wait');
const allDown = skiRoute(gondola(1), [8, 46.0178], V, { ...DEFAULT_PREFS, max: 'novice' })!;
check(Math.abs(allDown.s - skiRoute(area('gondola'), [8, 46.0178], V, { ...DEFAULT_PREFS, max: 'novice' })!.s) < 1, 'riding both down: one wait');

// Measuring the skier's speed (track.ts): fixes every second down a line, `ms` m/s, `side` m across it and back
console.log('measuring the speed');
const fixes = (from: LngLat, to: LngLat, ms: number, o: { side?: number; jitter?: number; acc?: number; speed?: number; simulated?: boolean } = {}): Fix[] => {
  const n = Math.floor(distM(from, to) / ms), dLat = 1 / 111_195, dLon = dLat / Math.cos(46 * Math.PI / 180);
  return Array.from({ length: n + 1 }, (_, i) => ({
    ll: [from[0] + (to[0] - from[0]) * i / n + ((i % 2 ? 1 : -1) * (o.side || 0)) * dLon,
      from[1] + (to[1] - from[1]) * i / n + ((i % 2 ? 1 : -1) * (o.jitter || 0)) * dLat] as LngLat,
    acc: o.acc ?? 5, t: 1e12 + i * 1000, speed: o.speed ?? null, simulated: o.simulated,
  }));
};
const ski = (fs: Fix[], a = area()) => {
  const st: Tracker = { last: null }, h: History = {};
  for (const f of fs) { const x = trackFix(st, a, f); if (x) addStretch(h, '2026-12-12', x); }
  return h;
};
// down the red run's long straight (east(0) → east(.75), 1.5 km) at 10 m/s, turning 12 m either side of its line
const red = ski(fixes(east(.05), east(.65), 10, { side: 12 }))['2026-12-12'] || {};
const rt = red.intermediate;
check(!!rt && Object.keys(red).join() === 'intermediate', `a descent of the red run counts as red (${Object.keys(red)})`);
check(!!rt && Math.abs(rt.m - 1200) < 15 && Math.abs(rt.s - 120) < 2, `1.2 km in 2 min along the run (${rt && Math.round(rt.m)} m, ${rt && rt.s} s)`);
check(!!rt && Math.abs(rt.m / rt.s * 3.6 - 36) < 1 && rt.top < 60, `36 km/h on average (${rt && (rt.m / rt.s * 3.6).toFixed(1)}), no wild top speed (${rt && Math.round(rt.top)})`);
const doppler = ski(fixes(east(.05), east(.65), 10, { side: 12, speed: 11 }))['2026-12-12']?.intermediate;
check(!!doppler && Math.round(doppler.top) === 40, `the top speed is the phone's where it gives one (${doppler && doppler.top})`);
check(!Object.keys(ski(fixes(V, [8, 46.0175], 5))).length, 'riding the lift: nothing');
check(!Object.keys(ski(fixes(west(1), west(0), 5))).length, 'going up the black run (a lift beside it): nothing');
const under = area('gondola');
under.pistes.push({ n: 'Under', d: 'easy', c: [[8.0002, 46.0178], [8.0002, 46.001]] }); // a run 15 m beside the gondola
check(!Object.keys(ski(fixes([8, 46.0175], [8, 46.001], 7), under)).length, 'riding the gondola down beside a run: nothing');
check(!!ski(fixes([8.0004, 46.0175], [8.0004, 46.001], 7), under)['2026-12-12']?.easy, 'skiing that run (nearer it than the gondola) counts');
check(!Object.keys(ski(fixes(east(.05), east(.65), 10, { acc: 40 }))).length, 'coarse fixes: nothing');
check(!Object.keys(ski(fixes(east(.3), east(.3), 1).concat(fixes(east(.3), east(.31), .5)))).length, 'standing and shuffling on the run: nothing');
const jumpy = fixes(east(.05), east(.65), 10);
jumpy[40] = { ...jumpy[40], ll: [8.02, 46.01] }; // one fix 600 m off
const gappy = fixes(east(.05), east(.65), 10).filter((_, i) => i < 30 || i > 60); // 30 s without a fix
const jt = ski(jumpy)['2026-12-12']?.intermediate, gt = ski(gappy)['2026-12-12']?.intermediate;
check(!!jt && Math.abs(jt.m - 1200) < 15 && jt.top < 40, `a GPS jump is left out (${jt && Math.round(jt.m)} m, top ${jt && Math.round(jt.top)})`);
check(!!gt && gt.s === 88, `a gap of 30 s is not measured (${gt && gt.s} s)`);
check(!Object.keys(ski(fixes(east(.05), east(.65), 10, { simulated: true }))).length, 'simulated fixes (a developer walk): nothing');
const twice = fixes(east(.05), east(.65), 10).flatMap((f) => [f, { ...f }]);
check(ski(twice)['2026-12-12']?.intermediate?.s === 120, 'a fix given twice (no time between): counted once');
const twoWay = area();
twoWay.pistes[0].w = 1;
check(!ski(fixes(east(.05), east(.65), 10), twoWay)['2026-12-12']?.intermediate, 'a two-way run: nothing (going up it is not told from skiing it)');
// two runs end to end down a straight line: each counted under its own colour, the stretch from one to the other not
const run2 = area();
run2.pistes = [{ n: 'Upper', d: 'intermediate', c: [[8.05, 46.02], [8.05, 46.01]] }, { n: 'Lower', d: 'easy', c: [[8.05, 46.01], [8.05, 46.0]] }];
const both = ski(fixes([8.05, 46.019], [8.05, 46.001], 10), run2)['2026-12-12'] || {};
check(!!both.intermediate && !!both.easy && Math.abs(both.intermediate.m + both.easy.m - 2000) < 15,
  `switching runs: red then blue (${both.intermediate && Math.round(both.intermediate.m)} + ${both.easy && Math.round(both.easy.m)} m)`);
// a hairpin: 500 m down, 40 m across, 500 m back; a fix nearer the other leg is not 100 m along the run
const hair = area();
const dLat = 1 / 111_195, dLon = dLat / Math.cos(46 * Math.PI / 180);
hair.pistes = [{ n: 'Hairpin', d: 'advanced', c: [[8.1, 46.02], [8.1, 46.02 - 500 * dLat], [8.1 + 40 * dLon, 46.02 - 500 * dLat], [8.1 + 40 * dLon, 46.02]] }];
const hairFix = (east: number, south: number, t: number): Fix => ({ ll: [8.1 + east * dLon, 46.02 - south * dLat], acc: 5, t: 1e12 + t * 1000 });
const hst: Tracker = { last: null };
trackFix(hst, hair, hairFix(15, 400, 0));
check(!!trackFix(hst, hair, hairFix(15, 450, 5)), 'down the hairpin\'s first leg: counted');
check(!trackFix(hst, hair, hairFix(28, 470, 10)), 'a fix snapped onto its other leg: not 100 m along the run');
// the top speed: the phone's only when it fits the stretch, else along the run over 5 s
const topOf = (o: Parameters<typeof fixes>[3]) => ski(fixes(east(.05), east(.65), 10, o))['2026-12-12']?.intermediate?.top ?? -1;
check(Math.round(topOf({ speed: 0 })) === 36, `the phone's speed 0 is not the top speed (${Math.round(topOf({ speed: 0 }))})`);
check(Math.round(topOf({ speed: 60 })) === 36, `a spike of the phone's (216 km/h) is not (${Math.round(topOf({ speed: 60 }))})`);
check(Math.round(topOf({ speed: 25 })) === 36, `nor 90 km/h on a 36 km/h stretch (${Math.round(topOf({ speed: 25 }))})`);
const noisy = ski(fixes(east(.05), east(.65), 10, { jitter: 4 }))['2026-12-12']?.intermediate;
check(!!noisy && Math.abs(noisy.m / noisy.s * 3.6 - 36) < 1 && noisy.top < 45,
  `fixes 4 m off along the run: 36 km/h on average, top ${noisy && Math.round(noisy.top)} (not the 65 of a 1 s stretch)`);
// GPS error along the run that lasts (each fix's ~70 % of the one before's), `hz` fixes a second down a straight run at
// `ms` m/s, standing `stop` s of every 40: a backwards or too-slow stretch's error is not carried into the next one
const straight: SkiArea = { n: 'Straight', b: [8.2, 46, 8.2, 46.05], lifts: [], places: [], pistes: [{ n: 'Long', d: 'easy', c: [[8.2, 46.05], [8.2, 46.0]] }] };
const noisyRun = (ms: number, sigma: number, hz: number, stop = 0) => {
  let seed = 7919, e = 0, at = 0;
  const rnd = () => (seed = seed * 16807 % 2147483647) / 2147483647;
  const fs = Array.from({ length: 400 * hz }, (_, i): Fix => {
    e = .7 * e + Math.sqrt(-2 * Math.log(rnd())) * Math.cos(2 * Math.PI * rnd()) * sigma * Math.sqrt(1 - .49);
    if (i && (i / hz) % 40 < 40 - stop) at += ms / hz;
    return { ll: [8.2, 46.05 - (at + e) * dLat], acc: 5, t: 1e12 + i / hz * 1000 };
  });
  const t = ski(fs, straight)['2026-12-12']?.easy;
  return { kmh: t ? t.m / t.s * 3.6 : 0, s: t?.s ?? 0 };
};
for (const [ms, sigma, hz, lo, hi] of [[3, 3, 1, 10.3, 11.3], [2, 4, 1, 7.2, 10.5], [10, 2, 5, 35.5, 36.5], [2, 2, 5, 7, 8], [25, 3, 5, 88.5, 91.5]] as const) {
  const r = noisyRun(ms, sigma, hz);
  check(r.kmh >= lo && r.kmh <= hi, `${ms * 3.6} km/h at ${hz} Hz, ${sigma} m of error: ${r.kmh.toFixed(1)} km/h`);
}
for (const [sigma, hz] of [[1, 1], [2, 5]] as const) {
  const r = noisyRun(8, sigma, hz, 15);
  check(r.kmh > 23 && r.kmh < 30 && r.s < 305, `28.8 km/h with stops of 15 s in 40, ${hz} Hz: ${r.kmh.toFixed(1)} km/h over ${r.s.toFixed(0)} s of 400`);
}
for (const [sigma, hz] of [[3, 1], [2, 5]] as const) {
  const r = noisyRun(0, sigma, hz);
  check(r.s < 100, `standing at ${hz} Hz, ${sigma} m of error: mostly not skiing (${r.s.toFixed(0)} s of 400)`);
}
// (seconds, metres down the straight run): a fix held is not where jumps and gaps are measured from
const along = (pts: [number, number][]) => ski(pts.map(([t, m]): Fix => ({ ll: [8.2, 46.05 - m * dLat], acc: 5, t: 1e12 + t * 1000 })), straight)['2026-12-12']?.easy;
check(!along([[0, 100], [1, 100], [2, 100], [3, 100], [4, 100], [5, 250], [6, 100], [7, 100]]), 'standing, a jump 5 s after the fix held: nothing');
check(along([[0, 100], [1, 100], [2, 100], [3, 100], [4, 100], [21, 270]])?.m.toFixed() === '170', 'a gap of 17 s after fixes held: counted');
check(!along([[0, 100], [.2, 85], [.4, 85], [.6, 100], [.9, 100]]), 'standing, two wrong fixes that agree: the way back is not skiing');
// a wrong fix that says it is good, first or after a gap: the right ones after it are not all jumps
const wrongFirst = ski([{ ll: [8.02, 46.01], acc: 5, t: 1e12 - 1000 } as Fix, ...fixes(east(.05), east(.65), 10)])['2026-12-12']?.intermediate;
check(!!wrongFirst && Math.abs(wrongFirst.m - 1200) < 25, `a wrong first fix: the run after it is still measured (${wrongFirst && Math.round(wrongFirst.m)} m)`);
const twoOff = fixes(east(.05), east(.65), 10);
twoOff[40] = { ...twoOff[40], ll: [8.02, 46.01] };
twoOff[41] = { ...twoOff[41], ll: [8.02, 46.0101] };
const tt = ski(twoOff)['2026-12-12']?.intermediate;
check(!!tt && tt.m < 1215 && tt.m > 1100 && tt.top < 40, `two wrong fixes that agree: nothing skied between them and the run (${tt && Math.round(tt.m)} m, top ${tt && Math.round(tt.top)})`);
// what is kept, read back: only well-formed days and sums
const bad = sanitize({
  '2026-12-12': { easy: null, bogus: { s: 1, m: 1, top: 1 }, intermediate: { s: 0, m: 1, top: 1 }, advanced: { s: 10, m: 'x', top: 1 },
    expert: { s: 10, m: 5, top: -1 }, freeride: { s: Infinity, m: 5, top: 1 }, novice: { s: 10, m: 50, top: 20 } },
  'garbage': { easy: { s: 1, m: 1, top: 1 } }, '2026-12-11': { easy: { s: 10 } }, '2026-12-10': [],
});
check(JSON.stringify(bad) === '{"2026-12-12":{"novice":{"s":10,"m":50,"top":20}}}', `corrupt history: the good sums kept (${JSON.stringify(bad)})`);
check([null, [], 'x', 5].every((x) => JSON.stringify(sanitize(x)) === '{}') && measuredKmh(bad) === null && tally(bad).novice?.m === 50, 'not an object: none');
const days: History = {};
for (let i = 0; i < MAX_DAYS + 5; i++) addStretch(days, nextDay('2026-01-01', i), { d: 'easy', s: 1, m: 5, top: 18 });
check(Object.keys(days).length === MAX_DAYS && !days['2026-01-01'], `${MAX_DAYS} days kept, the oldest gone`);
check(tally(days).easy?.s === MAX_DAYS && measuredKmh(days) === null, 'not enough skiing for a speed');
// 10 min on red at 36 km/h is the time the router gives an easy-run speed of 40 (red at 90 %)
check(measuredKmh({ d: { intermediate: { s: 600, m: 6000, top: 50 } } }) === 40, `the router's speed from it (${measuredKmh({ d: { intermediate: { s: 600, m: 6000, top: 50 } } })})`);
// 5 min on blue at 36 km/h and 5 min on black at 27 (75 %): 36 on an easy run
check(measuredKmh({ a: { easy: { s: 300, m: 3000, top: 40 } }, b: { advanced: { s: 300, m: 2250, top: 30 } } }) === 36, 'over several colours and days');
check(measuredKmh({ d: { easy: { s: 600, m: 24000, top: 0 } } }) === 80 && measuredKmh({ d: { easy: { s: 600, m: 300, top: 0 } } }) === 5, 'kept within the router\'s 5–80 km/h');

console.log('Ski down');
// journeys as parts: a ride by its category and where you get off, walks between
const ride = (category: string, to: string) => ({ type: 'ride', line: { category }, to: { quay: { stationName: to } } });
const walk = { type: 'walk' };
type Trip = Parameters<typeof valleyStop>[0]['best'];
const trip = (...parts: object[]) => ({ parts }) as Trip;
const valley = (best: Trip, ...list: Trip[]) => valleyStop({ best, list: [best, ...list] })?.quay?.stationName ?? null;
check(valley(trip(walk, ride('PB', 'Mid'), walk, ride('GB', 'Valley'), walk, ride('B', 'Village'), ride('GB', 'Other'))) === 'Valley', 'a cable car, then a gondola: down at the gondola\'s foot');
check(valley(trip(ride('B', 'Village')), trip(ride('FUN', 'Foot'), ride('IR', 'City'))) === 'Foot', 'the first that starts with a lift (the one shown first by bus)');
check(valley(trip(walk), trip(ride('B', 'Village'), ride('GB', 'Up'))) === null, 'none starts with a lift: none');
// the trip's via on the lifts down (none then: skiing down passes it by), or on from the valley stop (Ski down goes through it)
const lift = (category: string, ...stops: string[]) => ({ type: 'ride', line: { category }, stops: stops.map((s) => ({ quay: { stationId: s } })) });
const viaIn = (via: { kanteId?: string } | null, ...parts: object[]) => viaOnLifts({ best: trip(...parts) as never, list: [] }, via);
const lifts = [lift('PB', 'st:top', 'st:mid'), walk, lift('GB', 'st:mid2', 'st:valley'), lift('IR', 'st:valley', 'st:town', 'st:city')];
check(viaIn({ kanteId: 'st:mid' }, ...lifts) && viaIn({ kanteId: 'st:mid2' }, ...lifts), 'a via where the lifts change: on the way down');
check(!viaIn({ kanteId: 'st:valley' }, ...lifts), 'the valley stop itself: Ski down gets there');
check(!viaIn({ kanteId: 'st:town' }, ...lifts) && !viaIn(null, ...lifts), 'a via on from the valley, or none: Ski down');
check(viaIn({}, lift('PB', 'st:top', 'st:mid'), { type: 'walk', kind: 5 }, { type: 'walk' }, lift('GB', 'st:mid2', 'st:valley')), 'a place walked to between the lifts: on the way down');
check(!viaIn({}, ...lifts.slice(0, 3), { type: 'walk', kind: 5 }), 'a place walked to from the valley stop: Ski down');
const hm = (t: number) => `${swissParts(t).date} ${swissParts(t).time}`;
check(hm(downAt({ date: '', time: '' }, fromSwiss('2026-12-13', '11:00') + 20_000, 840)) === '2026-12-13 11:15', 'now: 14 min later, to the next minute');
check(hm(downAt({ date: '', time: '' }, fromSwiss('2026-12-13', '23:50'), 900)) === '2026-12-14 00:05', 'past midnight: the next day');
check(hm(downAt({ date: '2026-12-14', time: '09:00' }, fromSwiss('2026-12-13', '23:50'), 600)) === '2026-12-14 09:10', 'a later time asked: from then');
check(hm(downAt({ date: '', time: '08:00' }, fromSwiss('2026-12-13', '11:00'), 600)) === '2026-12-13 11:10', 'a time asked that has passed: from now');

console.log('Ski there');
const starts: LngLat[] = [S, V, H, [8, 46.009], [9, 47]];
const one = starts.map((f) => skiRoute(area('gondola'), f, H, DEFAULT_PREFS)?.s ?? Infinity);
const many = skiTimes(area('gondola'), starts, H, DEFAULT_PREFS);
check(many.every((s, i) => s === one[i] || Math.abs(s - one[i]) < 1e-6), `many starts at once: each as skiRoute finds it (${many.map(Math.round)})`);
// the gondola's top T; a cable car up beside it (its top 33 m from T: the same station); a chair lift (not in the
// timetable); a gondola to halfway up, beside the black run
const tops: SkiArea = { ...area('gondola'), lifts: [...area('gondola').lifts, { k: 'cable_car', c: [[7.9996, 46], [7.9996, 46.0179]] },
  { k: 'chair_lift', c: [[8.012, 46], east(.02)] }, { k: 'gondola', c: [V, [8, 46.009]] }] };
const st = skiStations(tops, H, DEFAULT_PREFS);
check(st.map((x) => x.ll.join()).join(' ') === '8,46.0178 8,46.009', `to the hut: the gondola's top, then halfway up; a station once, no chair lift (${st.map((x) => x.ll.join()).join(' ')})`);
check(Math.abs(st[0].s - skiRoute(tops, st[0].ll, H, DEFAULT_PREFS)!.s) < 1e-6, 'with the time on skis from there');

// the trip's via at a top station itself (a pin 8 m off it): not asked of the engine with it (it refuses a via at the
// destination), its stay counted at the top; a via elsewhere goes along, no stay added
const pin = { title: 'Dropped pin', lngLat: [8.0001, 46.0178] as LngLat, stayS: 900 }, top: LngLat = [8, 46.0178];
check(JSON.stringify(viaToTop(pin, top)) === '{"via":null,"stayS":900}', 'a via at the top station: planned there without it, its stay added');
check(viaToTop({ ...pin, lngLat: [8.01, 46.0178] }, top).via?.stayS === 900 && viaToTop({ ...pin, lngLat: [8.01, 46.0178] }, top).stayS === 0
  && viaToTop(null, top).via === null, 'a via elsewhere, or none: as the list\'s journeys go');
// the platform the journeys get off at, 100 m below the top: tapped, Ski there plans to it through that via (it is not
// at the platform), so the row times that stop by journeys through it; a via at the platform itself is set aside there
const platform: LngLat = [8, 46.0178 - 100 / 111_195];
check(viaPastStop(pin, true, platform) && !viaPastStop(pin, true, [8.0001, 46.01785]), 'a via dropped at the top: through it to a platform 100 m away, not to one at the via');
check(!viaPastStop(pin, false, platform) && !viaPastStop(null, true, platform), 'a via the top station\'s journeys went through, or none: the platform as those journeys reach it');

console.log('the piste maps');
// a map that is a plain affine picture of the ground, then the same with one point drawn 40 px off
const affine = (ll: LngLat): [number, number] => [1000 + (ll[0] - 8) * 20_000 - (ll[1] - 46) * 3000, 800 - (ll[1] - 46) * 25_000 + (ll[0] - 8) * 2000];
const corners: LngLat[] = [[7.98, 45.99], [8.02, 45.99], [7.98, 46.02], [8.02, 46.02], [8, 46.005]];
const flat: PisteMap = { url: '', w: 2000, h: 1200, p: corners.map((c) => [...c, ...affine(c)] as [number, number, number, number]) };
const near = (a: [number, number], b: [number, number], px: number) => Math.hypot(a[0] - b[0], a[1] - b[1]) <= px;
check(near(mapPixel(flat, [8.011, 46.013]), affine([8.011, 46.013]), 1e-6), 'an affine picture: exact everywhere');
const bent: PisteMap = { ...flat, p: flat.p.map((q, i) => (i === 4 ? [q[0], q[1], q[2] + 40, q[3]] : q)) };
check(bent.p.every((q) => near(mapPixel(bent, [q[0], q[1]]), [q[2], q[3]], 1e-6)), 'exact at every control point');
const half = mapPixel(bent, [8.01, 46.005]);
check(near(half, affine([8.01, 46.005]), 40) && half[0] > affine([8.01, 46.005])[0], `between them: a part of the bend (${Math.round(half[0] - affine([8.01, 46.005])[0])} of 40 px)`);
check(onMap(bent, [8, 46.005]) !== null && onMap(bent, [8.2, 46.005]) === null && onMap(bent, [8, 46.02]) === null,
  'over 1.5 km from all its points (also between them): no position');
const line: PisteMap = { ...flat, p: [0, 1, 2, 3, 4].map((i) => [8 + i * .005, 46 + i * .003, 100 + i * 200, 100 + i * 150]) };
check(mapPixel(line, [8.01, 46.01]).every(Number.isNaN) && onMap(line, [8.01, 46.006]) === null,
  `control points in a line: no fit, no position (${mapPixel(line, [8.01, 46.01])})`);
// which map, where area boxes overlap: `moved` is `flat` drawn 0.01° further east; `l` has only a link
const moved: PisteMap = { ...flat, p: flat.p.map(([lon, ...q]) => [lon + .01, ...q] as [number, number, number, number]) };
const pick = (ids: string[], ll: LngLat) => { const r = pickMap({ x: flat, z: [{ url: 'l' }, moved], l: { url: 'l' } }, ids, ll); return r && r.id + (r.m === moved ? ':moved' : ''); };
check(pick(['x', 'z'], [8.012, 46.005]) === 'z:moved' && pick(['x', 'z'], [7.99, 46.005]) === 'x',
  `on both pictures: the map whose points' centre is nearer (${pick(['x', 'z'], [8.012, 46.005])}, ${pick(['x', 'z'], [7.99, 46.005])})`);
check(pick(['x', 'l'], [7.95, 46.005]) === 'x' && pick(['x'], [9, 47]) === 'x' && pick(['z', 'x'], [9, 47]) === 'z', 'on no picture: the first map of the best-ranked area');
check(pick(['l', 'x'], [9, 47]) === 'l' && pick(['l', 'x'], [8, 46.005]) === 'x' && pick(['y'], [8, 46.005]) === null, 'a link only: when no picture has you');
check(pick(['y', 'l'], [9, 47]) === null && pick(['y', 'x'], [8, 46.005]) === 'x', 'the best-ranked area has none: not a neighbour\'s, unless its picture has you');

console.log('the area a point is in, where boxes overlap');
// `big`'s box has `small`'s inside it; P is in both, on a run of big's, 1.5 km from small's lift
const P: LngLat = [8.005, 46.005];
const big = { id: 'big', b: [7.99, 46, 8.03, 46.03] as [number, number, number, number] };
const small = { id: 'small', b: [8, 46, 8.01, 46.01] as [number, number, number, number] };
const at = (loaded: [string, SkiArea][], ll = P, m = 0) => areasAt([big, small], new Map(loaded), ll, m).map((a) => a.id).join();
const bigData: SkiArea = { ...area(), b: big.b, pistes: [{ d: 'easy', c: [[8.005, 46.006], [8.005, 46.004]] }], lifts: [] };
const smallData: SkiArea = { ...area(), b: small.b, pistes: [], lifts: [{ k: 'drag_lift', c: [[8.009, 46.018], [8.0095, 46.019]] }] };
check(at([['big', bigData], ['small', smallData]]) === 'big,small', 'both loaded: the one whose runs and lifts are nearest');
check(at([]) === 'small,big', 'neither loaded: the smaller box');
check(at([['small', smallData]]) === 'small,big', 'only one loaded: it comes first');
check(at([], [8.0105, 46.005], .001) === 'big,small', 'neither loaded: a box that has it without the margin first');
check(at([], [9, 47]) === '', 'in no box: none');
// 0.001° of latitude is 111 m; east of big's box by 0.0012° of longitude is 93 m at 46°: in its margin
check(at([], [8.0312, 46.005], .001) === 'big', 'the margin is as many metres east and west as north and south');

console.log('which area a route is planned in, and from where (pickArea), where boxes overlap');
{
  // A: the test area; B overlaps it east (its one drag lift far off), and holds the hut H, which A's margin holds too.
  // S, A's lift top, is in A only; inB in B only
  const A = { id: 'A', n: 'A', b: area().b, d: area() };
  const B = { id: 'B', n: 'B', b: [8.005, 46, 8.03, 46.02] as [number, number, number, number],
    d: { ...area(), b: [8.005, 46, 8.03, 46.02], places: [], pistes: [], lifts: [{ k: 'drag_lift', c: [[8.025, 46.005], [8.026, 46.01]] }] } as SkiArea };
  const inB: LngLat = [8.025, 46.012], m = REACH_M / 111_195;
  const pick = (near: typeof A[], lost: typeof A[], start: LngLat | null, you: LngLat | null) => {
    const p = pickArea(near, lost, start && { title: 'the lift top', ll: start }, you, m, (a, f) => skiRouteOptions(a.d, f, H, 25));
    return p && `${p.area.id} ${p.from?.title ?? '-'} ${p.options.length ? 'way' : 'none'}`;
  };
  check(pick([B, A], [], S, inB) === 'A the lift top way', 'a start picked in A, B nearer the hut, you in B: from the start, in A');
  check(pick([B, A], [], inB, V) === 'B the lift top none' && pick([A], [B], inB, V) === null,
    'a start picked in B with no way there: none from it, not from your position in A (or the connection, if B failed)');
  check(pick([A], [B], null, V) === 'A your position way', 'B failed to load: the way in A still found');
  // plan()'s areas (loadedThere): `named` (areasFor: the copy tapped first), those in the cache (`got`, as named), areasAt's after loading
  const there = (named: typeof A[], got: unknown[], at: typeof A[], tapped: typeof A) => {
    const t = loadedThere(named, (a) => !!got[named.indexOf(a)], at, tapped);
    return `${t.near.map((a) => a.id)}/${t.lost.map((a) => a.id)}`;
  };
  check(there([A, B], [1, 1], [B], A) === 'A,B/' && there([A, B], [1, 1], [B, A], A) === 'A,B/',
    'all loaded: each tried, the copy tapped first (also where areasAt does not list it), not it alone');
  check(there([A, B], [1, null], [B, A], A) === 'A/B' && there([A, B], [null, 1], [B], A) === 'B/A', 'one failed to load: lost, not tried');
  const plan = (got: unknown[], start: LngLat | null, you: LngLat | null) => {
    const t = loadedThere([B, A], (a) => !!got[[B, A].indexOf(a)], [B, A], B);
    return pick(t.near, t.lost, start, you);
  };
  // A tapped, its first answer null (plan()'s), then loaded by a retry (ask()) while B was still loading: the cache counts
  const cache = new Set([B]), retried = () => {
    const t = loadedThere([A, B], (a) => cache.has(a), [B, A], A);
    return `${t.near.map((a) => a.id)}/${t.lost.map((a) => a.id)} ${pick(t.near, t.lost, S, inB)}`;
  };
  check(retried() === 'B/A null', 'A not loaded: from a start in it, the connection to blame');
  cache.add(A);
  check(retried() === 'A,B/ A the lift top way', 'A loaded by a retry since its first answer: tried, not lost, its way found');
  check(plan([null, 1], null, V) === 'A your position way' && plan([null, 1], inB, V) === null,
    'B tapped, but failed to load: the way in A still found; from a start in B, the connection to blame');
  check(plan([1, 1], S, inB) === 'A the lift top way', 'B tapped, a start picked in A: from it, in A');
  const ids = (l: typeof A[]) => l.map((a) => a.id).join();
  check(ids(triedIn([B, A], { title: 'the lift top', ll: S }, inB, m)) === 'A' && ids(triedIn([A, B], null, inB, m)) === 'B,A',
    'the areas tried: with a start picked, those holding it alone; else yours first');
  // the card's button and the long press (startOn), as pickArea: the start picked, else a trip's start, else you
  const on = (list: typeof A[], start: LngLat | null, trip: LngLat | null, you: LngLat | null) => {
    const o = startOn(list, start, trip, you, m);
    return o.outside ? 'outside' : o.on ? 'on' : '-';
  };
  check(on([B], S, inB, inB) === 'outside', 'the hut in B, a start picked in A, a trip\'s start and you in B: from the start, none on skis');
  check(on([A], S, [9, 47], null) === 'on', 'a start picked in A, a trip\'s start far off: on skis, from the start');
  check(on([A], null, [9, 47], V) === 'outside' && on([A], null, null, V) === 'on' && on([A], null, V, null) === '-',
    'no start picked: a trip\'s start far off, the journey; you there, on skis; a trip\'s start there and no position, neither');
}

// Every area of ski/: from the valley station of its longest lift, to each of up to 3 of its places
if (fs.existsSync('ski/areas.json')) {
  console.log('the ski areas of ski/');
  const areas: { id: string; n: string }[] = JSON.parse(fs.readFileSync('ski/areas.json', 'utf8'));
  let routed = 0, asked = 0, ms = 0, longWalks = 0, twins = 0;
  for (const a of areas) {
    const data: SkiArea = JSON.parse(fs.readFileSync(`ski/${a.id}.json`, 'utf8'));
    const len = (c: LngLat[]) => c.length;
    const lift = [...data.lifts].sort((x, y) => len(y.c) - len(x.c))[0];
    for (const p of data.places.slice(0, 3)) {
      asked++;
      const t = performance.now();
      if (skiRoute(data, lift.c[0], p.c, DEFAULT_PREFS)) routed++;
      ms = Math.max(ms, performance.now() - t);
      // every option: no walk on from vertex to vertex (to and from the runs, and one join, at most), no two as hard
      const opts = skiRouteOptions(data, lift.c[0], p.c, DEFAULT_PREFS.kmh);
      for (const r of opts) longWalks += r.legs.filter((l) => l.kind === 'walk' && l.m > 2 * REACH_M + JOIN_M + 1).length;
      twins += opts.length - new Set(opts.map((r) => r.hardest)).size;
    }
  }
  check(areas.length > 100, `${areas.length} areas`);
  check(routed > asked * .7, `${routed} of ${asked} places reached from a valley station`);
  check(!longWalks, `${longWalks} walks longer than ${2 * REACH_M + JOIN_M} m in the options`);
  check(!twins, `${twins} options as hard as another`);
  check(ms < 1500, `the slowest route took ${Math.round(ms)} ms`);
  // each area's places are in it (boxes overlap: Engelberg's in Brunni's, Gstaad's in Wispile's)
  const all = new Map(areas.map((a) => [a.id, JSON.parse(fs.readFileSync(`ski/${a.id}.json`, 'utf8')) as SkiArea]));
  const boxes = [...all].map(([id, d]) => ({ id, b: d.b }));
  const astray = [...all].flatMap(([id, d]) => d.places.filter((p) => areasAt(boxes, all, p.c, REACH_M / 111_195)[0]?.id !== id).map((p) => `${p.n} (${id})`));
  check(!astray.length, `every place in its own area${astray.length ? ': not ' + astray.slice(0, 5).join(', ') : ''}`);

  // ski/maps.json: an area of the list, an https address and no other keys; a map with a dot: enough points on the
  // picture, each a vertex of a lift or a run, or a place, of the area (or of one sharing the picture), and each point where
  // the others put it, within 6 % of the picture's width at the median (a point read wrong stands out); a link: its
  // address only
  const maps: Record<string, AreaMaps> = JSON.parse(fs.readFileSync('ski/maps.json', 'utf8'));
  const known = (id: string) => {
    const d: SkiArea = JSON.parse(fs.readFileSync(`ski/${id}.json`, 'utf8'));
    return [...d.lifts, ...d.pistes].flatMap((l) => l.c).concat(d.places.map((p) => p.c)).map(String);
  };
  for (const [id, entry] of Object.entries(maps)) {
    const all = [entry].flat(), area = areas.find((a) => a.id === id);
    check(!!area && all.length > 0 && all.every((e) => /^https:\/\//.test(e.url) && Object.keys(e).every((k) => ['url', 'w', 'h', 'p'].includes(k))),
      `piste maps of ${id}: ${all.length}, an area of the list, https, no other keys`);
    for (const m of all) {
      if (!('p' in m)) { check(Object.keys(m).join() === 'url', `the link of ${id}: an address only`); continue; }
      const ok = m.p.length >= 4 && new Set(m.p.map(([lon, lat]) => lon + ',' + lat)).size === m.p.length && m.p.every(([, , x, y]) => x >= 0 && x <= m.w && y >= 0 && y <= m.h);
      const errs = m.p.map(([lon, lat, x, y], i) => {
        const [px, py] = mapPixel({ ...m, p: m.p.filter((_, j) => j !== i) }, [lon, lat]);
        return Math.hypot(px - x, py - y);
      }), miss = [...errs].sort((a, b) => a - b)[m.p.length >> 1];
      check(ok && errs.every(Number.isFinite) && miss < m.w * .06, `piste map of ${id}: ${m.p.length} points, a point left out is ${Math.round(miss)} px off (median, ${m.w} px wide)`);
      const at = new Set(Object.keys(maps).filter((i) => [maps[i]].flat().some((e) => e.url === m.url)).flatMap(known));
      const stray = m.p.filter(([lon, lat]) => !at.has(`${lon},${lat}`)).map(([lon, lat]) => `[${lon}, ${lat}]`);
      check(!stray.length, `piste map of ${id}: every point a vertex of a lift or a run, or a place${stray.length ? `; not: ${stray.join(' ')}` : ''}`);
    }
  }
}

console.log(`\n${passed} passed, ${failed} failed`);
if (failed) process.exit(1);
