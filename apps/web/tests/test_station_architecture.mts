import { stationArchitecture, stationPolygon, type StationFace } from '../src/station-architecture.ts';
import { StationRoute } from '../src/station-route.ts';
import { loadRules } from '../src/rules.ts';
import { assert, eq, deepEq, finish, loadStation, test, testAsync, withRules } from './test-util.mts';

withRules();
await testAsync('levels worker can load its own rules without the page or a base URL', async () => {
  const host = globalThis as unknown as {
    __RULES__?: string;
    onmessage: (message: object) => Promise<void>;
    postMessage: (answer: { error?: string; scene?: { indices: Uint32Array } }) => void;
    importScripts: (...files: string[]) => void;
  };
  const wasm = host.__RULES__!;
  delete host.__RULES__;
  try {
    await import(new URL('../src/app/levels/worker.ts', import.meta.url).href);
    host.importScripts = (...files) => {
      for (const file of files) loadStation(file, 'baden');
    };
    let triangles = 0,
      issue = '';
    host.postMessage = ({ scene, error }) => {
      issue = error ?? '';
      triangles = scene?.indices.length ?? 0;
    };
    await host.onmessage({ data: { id: 1, key: 'baden', rules: wasm, urls: ['baden.js', 'baden.solid.js'] } });
    eq(issue, '');
    assert(triangles > 0);
  } finally {
    host.__RULES__ = wasm;
  }
});
const rules = await loadRules();
const all = () => true;
function area(face: StationFace) {
  const { triangles: t, sides: s } = face;
  eq(t.length % 6, 0);
  eq(s.length % 4, 0);
  assert(s.every(Number.isFinite));
  let a = 0;
  for (let i = 0; i < t.length; i += 6) {
    const d = (t[i + 2] - t[i]) * (t[i + 5] - t[i + 1]) - (t[i + 3] - t[i + 1]) * (t[i + 4] - t[i]);
    assert(Number.isFinite(d) && d >= -0.001);
    a += 0.5 * d;
  }
  return a;
}

test('standalone polygons retain every courtyard, independent of winding', () => {
  const box = (x: number, y: number, r: number): XY[] => [
    [x - r, y - r],
    [x + r, y - r],
    [x + r, y + r],
    [x - r, y + r],
  ];
  const face = stationPolygon(rules, [box(10, 10, 10), box(2, 2, 1), box(8, 8, 2).reverse(), box(15, 15, 1)]);
  eq(area(face), 376);
  eq(face.sides.length, 16 * 4);
});
for (const name of ['bern', 'zurich', 'basel']) {
  test(name + ' builds full and cutaway floors with the shared renderer', () => {
    const m = loadStation(name + '.js');
    loadStation(name + '.solid.js', name);
    const solid = (globalThis as unknown as { STATION3D_SOLID: Record<string, StationSolid> }).STATION3D_SOLID[name];
    const level = (t: StationSolidTrack) =>
      solid.levels.reduce((best, l) => {
        const d = (a: StationLevel) =>
          Math.abs(a.z - t.z - (t.kind === 'tram' ? 0 : (solid.trackBedDepths?.[a.id] ?? 1.1)));
        return d(l) < d(best) ? l : best;
      }).id;
    const build = (detail: 'firstPerson' | 'levels' | 'overview') =>
      stationArchitecture(rules, m, solid, [], detail, (id) => StationRoute.z(m, id), level, all, all, all);
    const overview = build('overview'),
      eye = build('firstPerson'),
      levels = build('levels');
    let ground = 0,
      open = 0,
      ceilings = 0,
      walls = 0;
    for (const [id, storey] of eye) {
      deepEq(levels.get(id)!.walls, storey.walls);
      eq(levels.get(id)!.floors.length, 0);
      eq(storey.floors.length, solid.slabs.filter((s) => s.level === id).length);
      const whole = overview.get(id)!.overview;
      eq(storey.floors.length, whole.length);
      for (let i = 0; i < whole.length; i++) {
        ground += area(whole[i]);
        open += area(storey.floors[i]);
      }
      walls += storey.walls.length;
      for (const face of storey.ceilings) ceilings += area(face);
    }
    assert(walls > 0 && ceilings > 0);
    assert(open > 0 && open < ground);
    assert(open > ground * 0.8);
  });
}
finish('Station architecture');
