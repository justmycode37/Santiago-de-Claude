import fs from 'node:fs';
import path from 'node:path';
import { stationPolygon, stationWalls, type StationFace } from '../src/station-architecture.ts';
import { routeRows, stationPacket, timelineCommand, wayCommand, worldCommand } from '../src/station-viewer.ts';
import { openStation, StationRoute } from '../src/station-route.ts';
import { STATION_COLOURS } from '../src/station3d-colours.ts';
import { loadRules } from '../src/rules.ts';
import { ROOT, assert, eq, finish, loadStation, test, testAsync, withRules } from './test-util.mts';

withRules();
await testAsync('levels worker can load its own rules without the page or a base URL', async () => {
  const host = globalThis as unknown as {
    __RULES__?: string;
    onmessage: (message: object) => Promise<void>;
    postMessage: (answer: { error?: string; scene?: { indices: Uint32Array } }) => void;
  };
  const wasm = host.__RULES__!;
  delete host.__RULES__;
  try {
    await import(new URL('../src/app/levels/worker.ts', import.meta.url).href);
    const file = (name: string) =>
      `data:text/javascript;base64,${fs.readFileSync(path.join(ROOT, 'data/stations3d', name)).toString('base64')}`;
    let triangles = 0,
      issue = '';
    host.postMessage = ({ scene, error }) => {
      issue = error ?? '';
      triangles = scene?.indices.length ?? 0;
    };
    const urls = [file('baden.js'), file('baden.solid.js')];
    await host.onmessage({ data: { id: 1, key: 'baden', rules: wasm, urls } });
    eq(issue, '');
    assert(triangles > 0);
    // Another station's survey is refused, not drawn under the wrong name.
    await host.onmessage({ data: { id: 2, key: 'bern', rules: wasm, urls } });
    assert(issue.includes('wrong station key') && !triangles, issue);
  } finally {
    host.__RULES__ = wasm;
  }
});
const rules = await loadRules();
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
// (what is drawn has its tests in Rust: here it is that the questions of the page are understood, and the answers read as they are packed)
type World = { groups: { name: string; count: number }[]; labels: { kind: string }[]; way: object };
const model = loadStation('bern.js');
loadStation('bern.solid.js', 'bern');
const solid = (globalThis as unknown as { STATION3D_SOLID: Record<string, StationSolid> }).STATION3D_SOLID.bern,
  { id } = openStation(model, solid),
  [w, s, e, n] = model.bbox,
  drawn = { stretch: 2.2, centre: [(w + e) / 2, (s + n) / 2] as XY, colours: STATION_COLOURS.new.light };
test('a station opens in both views, with a way through it that plays to its end', () => {
  eq(stationWalls(rules, id).size, solid.levels.length);
  const [from, to] = ['1', '49'].map((ref) => {
      const { uic } = model.stops.find((s) => s.mode === 'train' && s.ref === ref)!;
      return { stop: { uic, ref } };
    }),
    route = StationRoute.route(model, from, to)!,
    last = route.points.at(-1)!;
  for (const pov of [false, true])
    for (const way of [null, route]) {
      const rows = routeRows(model, way),
        { result, vertices } = stationPacket<World>(worldCommand(id, rows, { ...drawn, pov, focused: !!way })),
        names = result.groups.map((g) => g.name);
      eq(vertices.length, 18 * result.groups.reduce((n, g) => n + g.count, 0));
      assert(vertices.every(Number.isFinite) && names.includes('body') && names.includes(pov ? 'floors' : 'lines'));
      if (!way) {
        assert(result.labels.some((l) => l.kind === 'platform'));
        continue;
      }
      assert(stationPacket(wayCommand(rows, result.way, { ...drawn, pov, doors: [] })).vertices.length > 0);
      const frames = stationPacket(timelineCommand(rows, result.way, pov)).vertices;
      assert(Math.hypot(frames.at(-10)! - last[0], frames.at(-9)! - last[1]) < 3, 'at the platform');
    }
});
test('a question the viewer cannot answer fails with the reason', () => {
  const fails = (command: object) => {
    try {
      stationPacket(command);
    } catch (e) {
      return (e as Error).message;
    }
    return '';
  };
  assert(fails({ world: { station: 1e9 } }).includes('unknown station'));
  const colours = { ...drawn.colours, top: 0.5 };
  assert(
    fails(worldCommand(id, routeRows(model, null), { ...drawn, pov: false, focused: false, colours })).includes('0.5'),
  );
});
finish('Station architecture');
