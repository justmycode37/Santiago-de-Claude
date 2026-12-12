// Tests for the ski add-on's router (src/extensions/ski/route.ts): up the lift and down the run, the hardest runs the
// skier takes, one-way runs, lifts that ride down, and a route in every ski area of ski/ (tools/build_ski.py); and the
// piste maps' pixel for a position (src/extensions/ski/pistemap.ts, ski/maps.json). Offline; exit code 1 on any failure.
//
//   node tools/test_ski.mts
import fs from 'node:fs';
import { skiRoute, skiRouteOptions, DEFAULT_PREFS, REACH_M, JOIN_M, type SkiArea, type LngLat } from '../src/extensions/ski/route.ts';
import { mapPixel, onMap, type PisteMap } from '../src/extensions/ski/pistemap.ts';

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
check(skiRoute(area(), [9, 47], H, DEFAULT_PREFS) === null, 'a start far from the area: no route');
const slow = skiRoute(area(), S, V, { ...DEFAULT_PREFS, kmh: 12 })!, fast = skiRoute(area(), S, V, { ...DEFAULT_PREFS, kmh: 40 })!;
check(slow.s > fast.s * 2, 'a slower skier takes longer');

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
check(onMap(bent, [8, 46.005]) !== null && onMap(bent, [8.2, 46.005]) === null, 'off the map beyond its points: no position');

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

  // ski/maps.json: an area of the list, enough points on the picture, and each point where the others put it, within
  // 6 % of the picture's width at the median (a point read wrong stands out)
  const maps: Record<string, PisteMap> = JSON.parse(fs.readFileSync('ski/maps.json', 'utf8'));
  for (const [id, m] of Object.entries(maps)) {
    const area = areas.find((a) => a.id === id);
    const ok = m.p.length >= 4 && m.p.every(([, , x, y]) => x >= 0 && x <= m.w && y >= 0 && y <= m.h);
    const miss = m.p.map(([lon, lat, x, y], i) => {
      const [px, py] = mapPixel({ ...m, p: m.p.filter((_, j) => j !== i) }, [lon, lat]);
      return Math.hypot(px - x, py - y);
    }).sort((a, b) => a - b)[m.p.length >> 1];
    check(!!area && ok && miss < m.w * .06, `piste map of ${id}: ${m.p.length} points, a point left out is ${Math.round(miss)} px off (median, ${m.w} px wide)`);
  }
}

console.log(`\n${passed} passed, ${failed} failed`);
if (failed) process.exit(1);
