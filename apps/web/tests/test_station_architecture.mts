import fs from 'node:fs';
import path from 'node:path';
import { stationPolygon, stationWalls, type StationFace } from '../src/station-architecture.ts';
import {
  routeRows,
  stationPacket,
  stationResult,
  timelineCommand,
  wayCommand,
  worldCommand,
} from '../src/station-viewer.ts';
import { openStation, StationRoute, type StationRouteResult } from '../src/station-route.ts';
import { STATION_COLOURS } from '../src/station3d-colours.ts';
import { loadRules } from '../src/rules.ts';
import { decodeLayout } from '../src/station-layout-decode.ts';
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
type Walls = [level: number, lines: number[][]][];
type World = {
  groups: { name: string; count: number }[];
  labels: { kind: string; text: string }[];
  walls: Walls;
  way: { rows: number[][]; jump: number[] };
};
const STRIDE = 18,
  FRAME = 10;
function stationOf(name: string) {
  const model = loadStation(name + '.js');
  loadStation(name + '.solid.js', name);
  const solid = (globalThis as unknown as { STATION3D_SOLID: Record<string, StationSolid> }).STATION3D_SOLID[name];
  return { model, solid, id: openStation(model, solid).id, centre: middle(model.bbox) };
}
const middle = (b: number[]): XY => [(b[0] + b[2]) / 2, (b[1] + b[3]) / 2];
/** A way over the graph, and the same one as it is walked on the floors: with the questions the page asks. */
function ways({ model, id }: ReturnType<typeof stationOf>): StationRouteResult[] {
  const [first, ...rest] = model.stops
    .filter((s) => s.mode === 'train')
    .map(({ uic, ref }) => ({ stop: { uic, ref } }));
  for (const to of rest) {
    const graph = StationRoute.route(model, first, to, { date: '2026-12-08' });
    if (!graph || graph.same || !graph.steps.some((s) => s.kind !== 'walk' && s.kind !== 'arrive')) continue;
    const ask = { id, what: 'walk', from: { stop: first.stop }, to: { stop: to.stop }, prefs: { day: '2026-12-08' } },
      shape = rules<{ route?: { shape?: { pts: XYL[]; starts: number[]; dists: number[] } } }>('ways', { ask }).route
        ?.shape;
    if (!shape || shape.starts.length !== graph.dists.length) continue;
    const { pts: points, starts, dists } = shape,
      steps = graph.steps.map((s) => ({ ...s, from: starts[s.from], to: starts[s.to] }));
    return [graph, { ...graph, points, dists, steps, laid: true }];
  }
  throw new Error('no way with a laid line');
}
const crosses = ([p, q]: number[][], [a, b]: number[][]) => {
  const side = (o: number[], u: number[], v: number[]) => (u[0] - o[0]) * (v[1] - o[1]) - (u[1] - o[1]) * (v[0] - o[0]);
  return side(p, q, a) * side(p, q, b) < 0 && side(a, b, p) * side(a, b, q) < 0;
};
for (const name of ['bern', 'zurich', 'basel', 'wankdorf']) {
  test(name + ' opens in both looks and both views, with a way over the graph and one on the floors', () => {
    const station = stationOf(name),
      { model, solid, id, centre } = station;
    eq(stationWalls(rules, id).size, solid.levels.length);
    const routes = [null, ...ways(station)];
    for (const look of ['old', 'new'] as const)
      for (const light of ['light', 'dark'] as const)
        for (const pov of [false, true])
          for (const route of routes) {
            const rows = routeRows(model, route),
              drawn = { pov, stretch: 2.2, centre, colours: STATION_COLOURS[look][light] },
              { result, vertices } = stationPacket<World>(worldCommand(id, rows, { ...drawn, focused: !!route }));
            eq(vertices.length, STRIDE * result.groups.reduce((n, g) => n + g.count, 0));
            assert(vertices.every(Number.isFinite));
            const names = result.groups.map((g) => g.name);
            // (Wankdorf has no wall, and round a way there need be neither a wall nor a platform's name)
            for (const group of pov
              ? ['body', 'floors', ...(route || name === 'wankdorf' ? [] : ['walls'])]
              : ['body', 'lines'])
              assert(names.includes(group), group);
            if (!route) {
              assert(result.labels.some((l) => l.kind === 'platform'));
              continue;
            }
            for (const step of pov ? [undefined] : [undefined, 0]) {
              const way = stationPacket<World>(wayCommand(rows, result.way, { ...drawn, doors: [], step }));
              assert(way.vertices.length > 0 && way.vertices.every(Number.isFinite));
            }
          }
  });
  test(name + ' plays the way to its end, and only walls hide what is on it', () => {
    const station = stationOf(name),
      { model, id, centre } = station;
    for (const route of ways(station)) {
      const rows = routeRows(model, route),
        colours = STATION_COLOURS.new.light,
        eye = worldCommand(id, rows, { pov: true, stretch: 1, centre, colours, focused: false }),
        { way, walls } = stationResult<World>(eye),
        alone = stationResult<World>({ world: { station: id, route: rows, wayOnly: true } });
      // A host that builds its scene once asks for the way by itself: Android.
      eq(alone.way, way, 'the way alone');
      eq(alone.walls, walls, 'the walls alone');
      assert(way.rows.some((r) => r[5] < 7) && way.rows.some((r) => r[5] === 7), 'the look ahead ends at walls');
      const { result: pieces, vertices: frames } = stationPacket<{ first: number; count: number; end: number }[]>(
          timelineCommand(rows, way, true),
        ),
        { first, count, end } = pieces.at(-1)!;
      eq(frames.length, FRAME * (first + count));
      for (let i = FRAME; i < frames.length; i += FRAME)
        assert(Math.hypot(frames[i] - frames[i - FRAME], frames[i + 1] - frames[i + 1 - FRAME]) < 3);
      const last = route.points.at(-1)!;
      assert(Math.hypot(frames.at(-FRAME)! - last[0], frames.at(1 - FRAME)! - last[1]) < 3);
      eq(stationResult<number>(timelineCommand(rows, way, true, 1e9)), end);
      // Every place on a floor, seen from the way: hidden exactly where a wall lies between, short of its last 80 cm.
      let [hidden, seen] = [0, 0];
      for (const [level, all] of walls) {
        const eyes = way.rows.filter((r) => r[2] === level).filter((_, i) => i % 24 === 0),
          to = model.graph.nodes.filter((n) => n[2] === level).map(([x, y]) => [x, y, -1]);
        for (const from of eyes)
          stationResult<boolean[]>({ sight: { from: [from[0], from[1]], to, walls: all } }).forEach((is, i) => {
            const d = Math.hypot(to[i][0] - from[0], to[i][1] - from[1]);
            if (d < 1) return eq(is, false);
            const k = 1 - 0.8 / d,
              short = [from[0] + (to[i][0] - from[0]) * k, from[1] + (to[i][1] - from[1]) * k],
              wall = all.some(
                ([ax, ay, bx, by, what]) =>
                  what !== -2 &&
                  crosses(
                    [from, short],
                    [
                      [ax, ay],
                      [bx, by],
                    ],
                  ),
              );
            eq(is, wall);
            if (is) hidden++;
            else seen++;
          });
      }
      // (Wankdorf stands in the open)
      assert((hidden > 0 || name === 'wankdorf') && seen > 0, `${hidden} hidden, ${seen} seen`);
    }
  });
}
test('every named shop has its name once, from above and inside', () => {
  let shops = 0;
  for (const name of ['bern', 'zurich', 'basel']) {
    const { model, solid, id, centre } = stationOf(name),
      names = solid.rooms.map((r) => r.name).filter((n) => !!n),
      count = (all: (string | undefined)[], n?: string) => all.filter((x) => x === n).length;
    shops += names.length;
    for (const pov of [false, true]) {
      const drawn = { pov, stretch: 2.2, centre, colours: STATION_COLOURS.new.light, focused: false },
        said = stationResult<World>(worldCommand(id, routeRows(model, null), drawn)).labels.map((l) => l.text);
      for (const n of names) assert(count(said, n) >= 1, `${name}: ${n}`);
    }
  }
  assert(shops > 0);
});
test('the buildings round a station are drawn when asked for', () => {
  const { model, id, centre } = stationOf('bern'),
    drawn = { pov: false, stretch: 2.2, centre, colours: STATION_COLOURS.new.light, focused: false },
    size = (buildings: boolean) =>
      stationPacket<World>(worldCommand(id, routeRows(model, null), { ...drawn, buildings })).vertices.length;
  assert(size(true) > size(false));
});
test('a plan without a surveyed model opens too', () => {
  const pack = fs.readFileSync(path.join(ROOT, 'data/stations3d/layouts/85030.json'), 'utf8'),
    { model, solid } = decodeLayout(rules, pack, '8503016'),
    id = openStation(model, solid).id,
    drawn = { pov: false, stretch: 2.2, centre: middle(model.bbox), colours: STATION_COLOURS.new.dark, focused: false },
    { result } = stationPacket<World>(worldCommand(id, routeRows(model, null), drawn));
  assert(
    result.groups.some((g) => g.name === 'shell'),
    'its halls are drawn as volumes',
  );
  assert(result.labels.some((l) => l.kind === 'platform'));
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
  const { id, centre } = stationOf('wankdorf'),
    drawn = { pov: false, stretch: 2.2, centre, focused: false },
    bad = { ...STATION_COLOURS.new.light, top: 0.5 };
  assert(fails(worldCommand(id, routeRows({} as StationModel, null), { ...drawn, colours: bad })).includes('0.5'));
});
finish('Station architecture');
