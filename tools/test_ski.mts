// Tests for the ski add-on's router (src/extensions/ski/route.ts): up the lift and down the run, the hardest runs the
// skier takes, one-way runs, lifts that ride down, and a route in every ski area of ski/ (tools/build_ski.py).
// Offline; exit code 1 on any failure.
//
//   node tools/test_ski.mts
import fs from 'node:fs';
import { skiRoute, DEFAULT_PREFS, type SkiArea, type LngLat } from '../src/extensions/ski/route.ts';

let passed = 0, failed = 0;
const check = (ok: boolean, what: string) => { if (ok) passed++; else failed++; console.log(`  ${ok ? 'ok  ' : 'FAIL'}  ${what}`); };

// A valley station V, a summit S 2 km north, a red run down from S to V on the east, a black one on the west, and a
// hut H halfway down the red run. The lift's top is 25 m from the runs' start (no shared node: a join on foot).
const V: LngLat = [8, 46], S: LngLat = [8, 46.018];
const east = (t: number): LngLat => [8.006, 46.018 - t * .018];
const west = (t: number): LngLat => [7.999, 46.018 - t * .018];
const H: LngLat = [8.006, 46.009];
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

console.log('which way');
check(kinds(skiRoute(area(), V, S, DEFAULT_PREFS)) === 'lift:Lift', 'up: the lift, never a run uphill');
check(skiRoute(area(), S, [8, 46.0005], { ...DEFAULT_PREFS, max: 'easy' }) === null, 'a chair lift does not ride down');
check(kinds(skiRoute(area('gondola'), S, V, { ...DEFAULT_PREFS, max: 'easy' })) === 'lift:Lift', 'a gondola does');
check(skiRoute(area(), [9, 47], H, DEFAULT_PREFS) === null, 'a start far from the area: no route');
const slow = skiRoute(area(), S, V, { ...DEFAULT_PREFS, kmh: 12 })!, fast = skiRoute(area(), S, V, { ...DEFAULT_PREFS, kmh: 40 })!;
check(slow.s > fast.s * 2, 'a slower skier takes longer');

// Every area of ski/: from the valley station of its longest lift, to each of up to 3 of its places
if (fs.existsSync('ski/areas.json')) {
  console.log('the ski areas of ski/');
  const areas: { id: string; n: string }[] = JSON.parse(fs.readFileSync('ski/areas.json', 'utf8'));
  let routed = 0, asked = 0, ms = 0;
  for (const a of areas) {
    const data: SkiArea = JSON.parse(fs.readFileSync(`ski/${a.id}.json`, 'utf8'));
    const len = (c: LngLat[]) => c.length;
    const lift = [...data.lifts].sort((x, y) => len(y.c) - len(x.c))[0];
    for (const p of data.places.slice(0, 3)) {
      asked++;
      const t = performance.now();
      if (skiRoute(data, lift.c[0], p.c, DEFAULT_PREFS)) routed++;
      ms = Math.max(ms, performance.now() - t);
    }
  }
  check(areas.length > 100, `${areas.length} areas`);
  check(routed > asked * .7, `${routed} of ${asked} places reached from a valley station`);
  check(ms < 1500, `the slowest route took ${Math.round(ms)} ms`);
}

console.log(`\n${passed} passed, ${failed} failed`);
if (failed) process.exit(1);
