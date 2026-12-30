// Tests for apps/web/src/station-route.ts (fixture, synthetic, 245 real models, 1,560 layouts & stationJourneyRoute).
import { loadRules } from '../src/rules.ts';
import type { StationShape } from '../src/station-shape.ts';
import fs from 'node:fs';
import path from 'node:path';
import vm from 'node:vm';
import { mock } from 'node:test';
import {
  StationRoute as SR,
  loadRailLayout,
  stationJourneyRoute,
  type StationRouteClosedValue,
  type StationRouteDate,
  type StationRouteEndpoint,
  type StationRoutePrefs,
  type StationRouteResult,
  type StationRouteSnap,
  type StationRouteStepKind,
} from '../src/station-route.ts';
import { CLOCK } from '../src/now.ts';
import { Mode, QuayPrecision, coord } from '../src/kante-api.ts';
import { stationLayoutFile } from '../scripts/build.mts';
import {
  ROOT,
  assert,
  eq,
  finish,
  group,
  loadStation,
  near,
  test,
  testAsync,
  withGlobals,
  withMocks,
  withRules,
} from './test-util.mts';
withRules();
await loadRules();
const { INDOORLOC } = await import(new URL('../src/indoorloc.ts', import.meta.url).href);
const SHOW_SAMPLES = process.argv.includes('--samples');
const kinds = (r: StationRouteResult) => r.steps.map((s) => s.kind);
const usesKind = (r: StationRouteResult, k: StationRouteStepKind) => r.steps.some((s) => s.kind === k);
const dump = (r: StationRouteResult | null) =>
  r ? r.steps.map((s) => `${s.kind}${s.dir ? ' ' + s.dir : ''}: ${s.text}`).join(' | ') : 'null';
const rect = (x0: number, y0: number, x1: number, y1: number): XY[] => [
  [x0, y0],
  [x1, y0],
  [x1, y1],
  [x0, y1],
];
const ar = (
  level: number,
  kind: StationArea['kind'],
  r: [number, number, number, number],
  x: Partial<StationArea> = {},
): StationArea => ({ level, kind, ring: rect(...r), ...x });
const pointNear = (r: StationRouteResult, x: number, y: number, tol = 1.5) =>
  Math.hypot(r.points.at(-1)![0] - x, r.points.at(-1)![1] - y) <= tol;
const nd = (node: number): StationRouteEndpoint => ({ node });
const st = (ref?: string | number, uic: string | number | null = '0000001', sector?: string): StationRouteEndpoint => ({
  stop: sector ? { uic, ref, sector } : { uic, ref },
});
const rt = (m: StationModel, a: StationRouteEndpoint, b: StationRouteEndpoint, p?: StationRoutePrefs) =>
  SR.route(m, a, b, p);
const stp = (uic: string, ref: string, xy: XY, node: number, mode = 'train', name = 'Teststadt') => ({
  uic,
  ref,
  mode,
  name,
  level: 0,
  xy,
  node,
});
const nears = (xs: [number, number, number][]) => xs.forEach(([a, b, t]) => near(a, b, t));
const SLOPING = new WeakMap<StationModel, boolean>();
const slopingStreets = (m: StationModel) =>
  SLOPING.get(m) ??
  SLOPING.set(
    m,
    m.graph.edges.some((e) => e.kind === 'walk' && e.outdoor && m.graph.nodes[e.a][2] !== m.graph.nodes[e.b][2]),
  ).get(m);
function inRing(p: XY, ring: XY[], tol = 0) {
  let inside = false,
    best = Infinity;
  for (let i = 0, j = ring.length - 1; i < ring.length; j = i++) {
    const a = ring[i],
      b = ring[j],
      dx = b[0] - a[0],
      dy = b[1] - a[1],
      l2 = dx * dx + dy * dy;
    if (a[1] > p[1] !== b[1] > p[1] && p[0] < (dx * (p[1] - a[1])) / dy + a[0]) inside = !inside;
    const t = l2 ? Math.max(0, Math.min(1, ((p[0] - a[0]) * dx + (p[1] - a[1]) * dy) / l2)) : 0;
    best = Math.min(best, Math.hypot(p[0] - a[0] - t * dx, p[1] - a[1] - t * dy));
  }
  return inside || best <= tol;
}
function okRt(model: StationModel | null, r: StationRouteResult | null, label = ''): StationRouteResult {
  if (!r) throw new Error(`${label} expected route`);
  const last = r.steps.at(-1)!,
    okKinds = ['walk', 'stairs', 'escalator', 'ramp', 'elevator', 'arrive'];
  assert(
    Array.isArray(r.points) && r.points.length >= (model ? 1 : 2) && r.steps.length >= 1 && r.steps[0].from === 0,
    `${label} points/first`,
  );
  assert(
    last.kind === 'arrive' && last.to === r.points.length - 1 && (!model || last.to === last.from || last.len === 0),
    `${label} last step`,
  );
  assert(r.dists.length === r.points.length && r.edges.length === r.points.length - 1, `${label} dists/edges`);
  r.steps.forEach((s, i) => {
    assert(!i || s.from === r.steps[i - 1].to, `${label} steps ${i - 1}/${i}`);
    assert(
      typeof s.text === 'string' && s.text.length > 0 && s.text[0] === s.text[0].toUpperCase(),
      `${label} bad text "${s.text}"`,
    );
    assert(s.level === r.points[s.from][2] && s.toLevel === r.points[s.to][2] && okKinds.includes(s.kind), label);
    assert(
      (s.kind !== 'walk' || !/take the (ramp|stairs|lift|escalator)/i.test(s.text)) &&
        (!model || s.kind === 'arrive' || s.to > s.from),
      label,
    );
    if (model && i + 1 < r.steps.length && Math.round(s.level) !== Math.round(s.toLevel) && !slopingStreets(model))
      assert(s.kind !== 'walk', label);
  });
  if (model)
    assert(
      r.nodes.every((n) => n >= 0 && n < model.graph.nodes.length),
      `${label} bad node`,
    );
  nears([
    [r.steps.reduce((a, s) => a + s.len, 0), r.length, r.steps.length],
    [r.steps.reduce((a, s) => a + s.seconds, 0), r.seconds, r.steps.length],
  ]);
  return r;
}
const lcg = (s: number) => () => (s = (s * 16807) % 2147483647) / 2147483647;
function runNoisy(
  model: StationModel,
  route: StationRouteResult,
  stepM: number,
  noise: number,
  rng: number | (() => number),
  initFloor = false,
) {
  let prev: StationRouteSnap | null = null,
    worst = 0,
    wrong = 0,
    fixes = 0;
  const rand = typeof rng === 'function' ? rng : lcg(rng),
    len = route.dists.at(-1)!;
  for (let m = 0; m <= len; m += stepM) {
    const p = SR.pointAt(route, m)!;
    const s: StationRouteSnap = SR.snap(
      model,
      route,
      [p[0] + noise * (rand() - 0.5), p[1] + noise * (rand() - 0.5)],
      prev || (initFloor ? p[2] : null),
    )!;
    if (prev) worst = Math.min(worst, s.along - prev.along);
    if (Math.abs(s.point[2] - p[2]) > 0.5) wrong++;
    fixes++;
    prev = s;
  }
  return { prev: prev!, worst, wrong, len, fixes };
}
function checkSectors(
  m: StationModel,
  from: StationRouteEndpoint,
  to: StationRouteEndpoint,
  prefs: StationRoutePrefs,
  checkDetail = false,
  tol = 2,
) {
  const s = SR.sectorTimes(m, from, to, prefs);
  if (!s) return null;
  for (const x of s.sectors) {
    const b = rt(m, st(String(from.stop!.ref) + x.name, from.stop!.uic), to, prefs)!;
    near(x.seconds, b.seconds, 1);
    if (checkDetail) {
      near(x.length, b.length, 1);
      eq(x.via, b.steps.find((k) => !['walk', 'arrive'].includes(k.kind))?.kind ?? null);
    }
  }
  const secs = s.sectors.map((x) => x.seconds);
  if (checkDetail) eq(s.spreadSeconds, Math.max(...secs) - Math.min(...secs));
  else
    assert(
      rt(m, from, to, prefs)!.seconds <= Math.min(...secs) + tol &&
        rt(m, from, to, prefs)!.fromAssumed!.sector === s.best,
    );
  return s;
}
type TestEdge = Omit<StationEdge, 'closed'> & { closed?: StationRouteClosedValue };
type TestLink = [a: number, b: number, kind?: StationEdgeKind, extra?: Partial<StationEdge>];
type TestModel = Omit<StationModel, 'levels' | 'stops' | 'graph' | 'built' | 'attribution' | 'notices'> & {
  levels: (Omit<StationLevel, 'name'> & { name?: string })[];
  stops: Omit<StationStop, 'nodes'>[];
  graph: { nodes: XYL[]; edges: TestEdge[] };
  notices?: (StationNotice | string)[];
};
function mk(nodes: XYL[], links: TestLink[], more: Partial<TestModel> = {}): StationModel {
  const edges = links.map(([a, b, kind, extra]) =>
    Object.assign(
      {
        a,
        b,
        kind: kind || 'walk',
        len:
          kind === 'elevator'
            ? 0
            : Math.round(Math.hypot(nodes[a][0] - nodes[b][0], nodes[a][1] - nodes[b][1]) * 100) / 100,
      },
      extra || {},
    ),
  );
  return Object.assign<TestModel, Partial<TestModel>>(
    {
      key: 'test',
      name: 'Test',
      origin: [7.44, 46.95],
      bbox: [-100, -100, 100, 100],
      uics: ['1'],
      levels: [
        { id: -2, z: -9.6, name: 'Lower hall' },
        { id: -1, z: -4.8, name: 'Underpass' },
        { id: 0, z: 0, name: 'Platforms' },
        { id: 1, z: 6, name: 'Overpass' },
      ],
      areas: [],
      tracks: [],
      connectors: [],
      stops: [],
      sectors: [],
      entrances: [],
      pois: [],
      graph: { nodes, edges },
    },
    more,
  ) as StationModel;
}
const rtM = (n: XYL[], l: TestLink[], a: number, b: number, p?: StationRoutePrefs, more?: Partial<TestModel>) =>
  rt(mk(n, l, more), nd(a), nd(b), p);

group('Fixture (stations3d/_fixture.js)');
const F = loadStation('_fixture.js', '_fixture'),
  P1 = st('1'),
  P3 = st('3'),
  FENT = { entrance: 'Station square' };

test('a graph with an invalid level is rejected and never cached', () => {
  const m = mk(
    [
      [0, 0, 0],
      [5, 0, Number.NaN],
    ],
    [[0, 1]],
  );
  SR.warm(m);
  eq(SR.route(m, nd(0), nd(1)), null);
  eq(SR.resolve(m, nd(0)), []);
  m.graph.nodes[1][2] = 0;
  eq(SR.route(m, nd(0), nd(1))?.dists, [0, 5]);
});

test('the indoor session is seeded, isolated, released on close and replayable without sensors', () => {
  const model = new INDOORLOC.Model(F),
    [x, y, level] = F.graph.nodes[0],
    [lon, lat] = model.toLngLat(x, y),
    prior = { x, y, level, r: 10 },
    opts = { particles: 300, seed: 25 },
    filter = new INDOORLOC.Filter(model, opts),
    second = new INDOORLOC.Filter(model, opts);
  try {
    eq(filter.step({ t: 0 }).state, 'unknown');
    eq(filter.prior(prior).state, 'tracking');
    assert(filter.initialised && !second.initialised);
    eq(filter.cloud(10).length, 10);
    const first = filter.gps({ t: 1, lon, lat, acc: 10 });
    second.step({ t: 0 });
    second.prior(prior);
    eq(second.gps({ t: 1, lon, lat, acc: 10 }), first);
    const after = filter.step({ t: 2, length: 0.75, heading: 45 });
    eq(second.estimate(), first);
    eq(filter.snapshot().w.length, 300);
    filter.close();
    eq(filter.tick(3).state, 'unknown');
    eq(filter.cloud(), []);
    assert(!filter.initialised && second.initialised);
    const log = {
      events: [
        [0, 'step', {}],
        [0, 'prior', prior],
        [1, 'gps', { lon, lat, acc: 10 }],
        [2, 'step', { length: 0.75, heading: 45 }],
        [2, 'checkpoint', prior],
      ],
    };
    const recorded = INDOORLOC.replay(log, model, opts);
    eq(recorded.checkpoints[0].est, after);
    assert(Number.isFinite(recorded.checkpoints[0].d));
  } finally {
    filter.close();
    second.close();
  }
});

test('station directions and floor signs agree on the next stair and distance', () => {
  const r = okRt(F, rt(F, FENT, P1));
  const markers = SR.markers(F, r);
  eq(
    markers.map((s) => s.next),
    [0, 2, 2, null],
  );
  eq(
    markers.map((s) => s.changes),
    [true, false, true, false],
  );
  eq([SR.beacon(4), SR.beacon(7.5), SR.beacon(105)], [null, 10, 110]);
});

test('entrance/platform routing, mirrored turns, refs, unknown endpoints & escalators', () => {
  const r = okRt(F, rt(F, FENT, P1)),
    a = okRt(F, rt(F, P3, P1)),
    b = okRt(F, rt(F, P1, P3));
  eq(
    [kinds(r), r.steps.map((s) => s.dir), r.nodes],
    [
      ['stairs', 'walk', 'stairs', 'arrive'],
      ['down', null, 'up', null],
      [0, 2, 3, 4, 5, 6, 10],
    ],
  );
  eq(
    [r.steps[0].text, r.steps[1].text, r.steps[3].text],
    ['Take the stairs down to the underpass', 'Walk 40 m through the underpass', 'Platform 1'],
  );
  assert(/take the stairs up to platform 1$/i.test(r.steps[2].text) && !r.relaxed, r.steps[2].text);
  eq(
    [a.nodes, b.nodes, kinds(a), a.steps[1].turn, b.steps[1].turn, a.length],
    [[7, 4, 5, 6, 10], [10, 6, 5, 4, 7], kinds(r), 'right', 'left', b.length],
  );
  for (const ref of ['Gleis 1', '1A-C', '1 ', 1]) assert(rt(F, FENT, st(ref))?.nodes.at(-1) === 10, `ref ${ref}`);
  for (const ref of ['Kante A', 'a', 'A']) {
    const rb = rt(F, P3, st(ref, '0000002'));
    assert(rb && rb.nodes.at(-1) === 1 && rb.steps.at(-1)!.text === 'Bay A', `ref ${ref}`);
  }
  const r01 = okRt(F, rt(F, nd(0), nd(1))),
    same = okRt(F, rt(F, nd(5), nd(5)));
  const up = okRt(F, rt(F, nd(14), nd(18))),
    down = okRt(F, rt(F, nd(18), nd(14))),
    noEsc = okRt(F, rt(F, nd(14), nd(18), { noEscalators: true }));
  eq(
    [
      SR.platformKey('7A-D'),
      SR.platformKey('Kante H'),
      SR.platformKey('K1'),
      rt(F, FENT, st('99')),
      rt(F, { entrance: 'Nowhere' }, P1),
      rt(F, nd(999), P1),
    ],
    ['7', 'H', 'K1', null, null, null],
  );
  eq([kinds(r01), r01.steps[1].text, kinds(same), same.length], [['walk', 'arrive'], 'Bay A', ['arrive'], 0]);
  eq(
    [kinds(up), up.steps[0].text, down.nodes, down.steps[1].text],
    [
      ['escalator', 'walk', 'arrive'],
      'Take the escalator up to the overpass',
      [18, 17, 20, 19, 14],
      'Take the lift down to platform 1/2',
    ],
  );
  assert(
    !usesKind(down, 'escalator') && !usesKind(noEsc, 'escalator') && usesKind(noEsc, 'elevator') && !noEsc.relaxed,
    dump(down),
  );
});
test('stepFree, wheelchair, relaxation, fewerStairs, inclines, disconnected & one-way', () => {
  const sf = okRt(F, rt(F, P3, P1, { stepFree: true })),
    wc = okRt(F, rt(F, P3, P1, { wheelchair: true })),
    rel = okRt(F, rt(F, FENT, P3, { stepFree: true }));
  eq(
    [
      kinds(sf).filter((x) => x !== 'walk'),
      sf.steps.find((x) => x.kind === 'elevator')!.text,
      wc.relaxed,
      rt(F, FENT, P1, { wheelchair: true })!.relaxed,
    ],
    [['elevator', 'ramp', 'arrive'], 'Take the lift down to the underpass', ['wheelchair'], ['wheelchair', 'stepFree']],
  );
  eq(
    [rel.relaxed, rel.steps.filter((s) => s.kind === 'stairs').length, rel.notice],
    [['stepFree'], 1, 'No step-free way here: this route has stairs.'],
  );
  assert(!usesKind(sf, 'stairs') && !sf.relaxed && sf.seconds > rt(F, P3, P1)!.seconds);
  assert(
    /ramp up to platform 1$/.test(sf.steps.find((x) => x.kind === 'ramp')!.text) &&
      wc.steps.find((s) => s.kind === 'ramp')!.warn === true,
  );
  assert(usesKind(wc, 'ramp') && !usesKind(wc, 'stairs') && /wheelchair/.test(wc.notice!) && /steep/.test(wc.notice!));
  const n75 = rt(F, nd(7), nd(5))!,
    fewer = rt(F, nd(7), nd(5), { fewerStairs: true })!,
    only = rt(F, FENT, nd(5), { fewerStairs: true })!;
  assert(
    usesKind(rel, 'elevator') &&
      usesKind(n75, 'stairs') &&
      !usesKind(n75, 'elevator') &&
      usesKind(fewer, 'elevator') &&
      !usesKind(fewer, 'stairs'),
  );
  assert(usesKind(only, 'stairs') && !only.relaxed);
  const farM = mk(
    [
      [0, 0, 0],
      [10, 0, -1],
      [300, 0, 0],
      [300, 0, -1],
      [310, 0, -1],
      [0, 0, -1],
    ],
    [
      [0, 1, 'stairs'],
      [0, 2],
      [2, 3, 'elevator'],
      [3, 4],
      [4, 1],
    ],
  );
  const nearM = mk(
    [
      [0, 0, 0],
      [10, 0, -1],
      [25, 0, 0],
      [25, 0, -1],
    ],
    [
      [0, 1, 'stairs'],
      [0, 2],
      [2, 3, 'elevator'],
      [3, 1],
    ],
  );
  assert(
    usesKind(rt(farM, nd(0), nd(1), { fewerStairs: true })!, 'stairs') &&
      usesKind(rt(nearM, nd(0), nd(1), { fewerStairs: true })!, 'elevator'),
  );
  assert(usesKind(rt(nearM, nd(0), nd(1))!, 'stairs'));
  const nodes: XYL[] = [
    [0, 0, 0],
    [20, 0, 0],
    [10, 8, 0],
    [10, -30, 0],
  ];
  const m1 = mk(nodes, [
    [0, 1, 'walk', { wheelchair: false }],
    [0, 2],
    [2, 1],
    [0, 3],
    [3, 1],
  ]);
  const m2 = mk(nodes, [
    [0, 1, 'walk', { wheelchair: false }],
    [0, 2, 'walk', { incline: 0.12 }],
    [2, 1],
    [0, 3],
    [3, 1],
  ]);
  const w1 = rt(m1, nd(0), nd(1), { wheelchair: true })!,
    w2 = rt(m2, nd(0), nd(1), { wheelchair: true })!;
  eq(
    [rt(m1, nd(0), nd(1))!.nodes, w1.nodes, w2.nodes, rt(m2, nd(0), nd(1), { stepFree: true })!.nodes],
    [
      [0, 1],
      [0, 2, 1],
      [0, 3, 1],
      [0, 1],
    ],
  );
  assert(
    !w1.relaxed &&
      !w2.relaxed &&
      rtM(
        [
          [0, 0, 0],
          [10, 0, 0],
          [50, 0, 0],
          [60, 0, 0],
        ],
        [
          [0, 1],
          [2, 3],
        ],
        0,
        3,
      ) === null,
  );
  const m3 = mk(
    [
      [0, 0, 0],
      [10, 0, 1],
    ],
    [[0, 1, 'escalator', { oneway: true }]],
  );
  assert(rt(m3, nd(0), nd(1)) && rt(m3, nd(1), nd(0)) === null && rt(m3, nd(1), nd(0), { stepFree: true }) === null);
});

test('free positions, fragment merging, turns, grid, timing, pointAt & noisy snap', () => {
  const a = SR.resolve(F, { xy: [0, 7], level: -1 })[0];
  assert(a.edge != null && SR.resolve(F, { xy: [60, 0], level: -1 })[0].point[2] !== -1);
  eq(
    [a.point.map((v) => Math.round(v * 100) / 100), SR.resolve(F, { xy: [44, 0], level: 1 })[0].point],
    [
      [0, 7, -1],
      [44, 0, 1],
    ],
  );
  for (const [xy, level, want] of [
    [[0, -20], 0, 0],
    [[-2, -14], undefined, 0],
    [[-2, -14], -1, -1],
    [[25, 0], -1, -1],
  ] as [XY, number | undefined, number][]) {
    eq(SR.resolve(F, { xy, level })[0].point[2], want);
  }
  const r = okRt(F, rt(F, { xy: [0.5, -10], level: -1 }, { xy: [-0.5, 5], level: -1 })),
    r3 = okRt(F, rt(F, { xy: [20, -13], level: 0 }, P1));
  eq([kinds(r), r.nodes, r3.points[0], r3.steps.at(-1)!.text], [['walk', 'arrive'], [5], [20, -14, 0], 'Platform 1']);
  const xy = SR.toLocal(F, SR.toLngLat(F, [123.4, -56.7]));
  eq(
    [SR.toLocal(F, F.origin), [0, -1, -0.5, 1, 0.5].map((l) => SR.z(F, l)), SR.levelName(F, -1)],
    [[0, 0], [0, -5, -2.5, 6, 3], 'the underpass'],
  );
  nears([
    [SR.resolve(F, { ll: SR.toLngLat(F, [0, 7]), level: -1 })[0].point[1], 7, 0.01],
    [r.length, 15, 0.5],
    [rt(F, { xy: [0, 7], level: -1 }, { xy: [0, -10], level: -1 })!.length, 17, 0.5],
    [xy[0], 123.4, 1e-6],
    [xy[1], -56.7, 1e-6],
    [SR.toLngLat(F, [0, 110.54])[1], F.origin[1] + 0.001, 1e-9],
  ]);
  const mFrag = mk(
    [
      [0, 0, 0],
      [6, 0, -0.5],
      [6, 3, -0.5],
      [0, 3, -1],
      [-40, 3, -1],
      [-2, 0, 0],
      [-40, 0, 0],
    ],
    [
      [6, 5],
      [5, 0],
      [0, 1, 'stairs'],
      [1, 2],
      [2, 3, 'stairs'],
      [3, 4],
    ],
  );
  const rf = okRt(mFrag, rt(mFrag, nd(6), nd(4)));
  eq(
    [kinds(rf), rf.steps[1].text, kinds(rt(mFrag, nd(5), nd(4))!)],
    [['walk', 'stairs', 'walk', 'arrive'], 'Take the stairs down to the underpass', ['stairs', 'walk', 'arrive']],
  );
  const mTurn = mk(
      [
        [0, 0, 0],
        [40, 0, 0],
        [40, 40, 0],
        [15, 60, 0],
      ],
      [
        [0, 1],
        [1, 2],
        [2, 3],
      ],
    ),
    rTurn = okRt(mTurn, rt(mTurn, nd(0), nd(3)));
  eq(
    [kinds(rTurn), rTurn.steps.map((s) => s.turn || null), rTurn.steps[0].text, rTurn.steps[1].text],
    [['walk', 'walk', 'walk', 'arrive'], [null, 'left', 'bear-left', null], 'Walk 40 m', 'Turn left and walk 40 m'],
  );
  eq(
    rt(mTurn, nd(3), nd(0))!.steps.map((s) => s.turn || null),
    [null, 'bear-right', 'right', null],
  );
  eq(
    kinds(
      rtM(
        [
          [0, 0, 0],
          [20, 2, 0],
          [40, 6, 0],
          [60, 12, 0],
        ],
        [
          [0, 1],
          [1, 2],
          [2, 3],
        ],
        0,
        3,
      )!,
    ),
    ['walk', 'arrive'],
  );
  const gn: XYL[] = Array.from({ length: 25 }, (_, k) => [Math.floor(k / 5) * 10, (k % 5) * 10, 0]);
  const gl: TestLink[] = gn.flatMap((_, k): TestLink[] => [
    ...(k % 5 < 4 ? [[k, k + 1] as TestLink] : []),
    ...(k < 20 ? [[k, k + 5] as TestLink] : []),
  ]);
  const rg = rtM(gn, gl, 0, 24)!;
  const turns = rg.points.slice(2).filter((c, i) => {
    const [a, b] = [rg.points[i], rg.points[i + 1]];
    return Math.sign(b[0] - a[0]) !== Math.sign(c[0] - b[0]) || Math.sign(b[1] - a[1]) !== Math.sign(c[1] - b[1]);
  }).length;
  eq(turns, 1, 'turns');
  assert(
    !usesKind(
      rtM(
        [
          [0, 0, 0],
          [100, 0, 0],
          [0, 26, 0],
          [100, 26, 0],
          [5, 0, -1],
          [95, 0, -1],
        ],
        [
          [0, 2, 'walk', { len: 2 }],
          [2, 3, 'walk', { len: 100 }],
          [3, 1, 'walk', { len: 2 }],
          [0, 4, 'stairs', { len: 5 }],
          [4, 5],
          [5, 1, 'stairs', { len: 5 }],
        ],
        0,
        1,
      )!,
      'stairs',
    ),
  );
  const mLift = mk(
    [
      [0, 0, -2],
      [0, 0, -1],
      [0, 0, 0],
      [10, 0, 0],
      [-10, 0, -2],
    ],
    [
      [0, 1, 'elevator'],
      [1, 2, 'elevator'],
      [2, 3],
      [4, 0],
    ],
  );
  const rl = okRt(mLift, rt(mLift, nd(4), nd(3))),
    mWalk = mk(
      [
        [0, 0, 0],
        [100, 0, 0],
      ],
      [[0, 1]],
    ),
    mSt = mk(
      [
        [0, 0, 0],
        [8, 0, -1],
      ],
      [[0, 1, 'stairs']],
    );
  eq(
    [kinds(rl), rl.steps[1].text, SR.pointAt(rl, 10)![2]],
    [['walk', 'elevator', 'walk', 'arrive'], 'Take the lift up to the platforms', 0],
  );
  const down = rt(mSt, nd(0), nd(1))!.seconds,
    up = rt(mSt, nd(1), nd(0))!.seconds;
  assert(up > down && up >= 12 && up <= 20 && down >= 8 && down <= 15);
  nears([
    [rg.length, 80, 0.01],
    [rl.steps[1].seconds, 43.6, 1],
    [rt(mWalk, nd(0), nd(1))!.seconds, 100 / (4.7 / 3.6), 1],
    [rt(mWalk, nd(0), nd(1), { walkKmh: 3 })!.seconds, 120, 1],
    [
      rtM(
        [
          [0, 0, 0],
          [8.16, 0, -1],
        ],
        [[0, 1, 'stairs']],
        1,
        0,
      )!.seconds,
      4.8 / 0.34,
      1,
    ],
    [
      rtM(
        [
          [0, 0, 0],
          [30, 0, -1],
        ],
        [[0, 1, 'stairs']],
        1,
        0,
      )!.seconds,
      4.8 / 0.34 + (30 - 4.8 * 1.7) / (4.7 / 3.6),
      1,
    ],
  ]);
  const rLand = rtM(
    [
      [0, 0, 0],
      [5, 0, -0.5],
      [5, 3, -0.5],
      [0, 3, -1],
      [0, 40, 0],
      [40, 40, 0],
      [40, 3, -1],
    ],
    [
      [0, 1, 'stairs'],
      [1, 2],
      [2, 3, 'stairs'],
      [0, 4],
      [4, 5],
      [5, 6, 'stairs', { len: 8 }],
      [6, 3],
    ],
    0,
    3,
    { stepFree: true },
  )!;
  eq([rLand.nodes, rLand.relaxed, kinds(rLand)], [[0, 1, 2, 3], ['stepFree'], ['stairs', 'arrive']]);
  const rp = rt(F, FENT, P1)!,
    total = rp.dists.at(-1)!,
    sll = SR.snap(F, rp, { ll: SR.toLngLat(F, [3, 0]) }, -1)!;
  eq([SR.pointAt(rp, 0), SR.pointAt(rp, 1e9), sll.point[2]], [rp.points[0], rp.points.at(-1), -1]);
  for (let m = 0; m <= total; m += total / 37) {
    const p = SR.pointAt(rp, m)!,
      s = SR.snap(F, rp, p, p[2])!;
    nears([
      [s.along, m, 0.05],
      [s.along + s.remaining, total, 0.01],
    ]);
    assert(
      s.step >= 0 && s.step < rp.steps.length - 1 && s.index >= rp.steps[s.step].from && s.index < rp.steps[s.step].to,
    );
  }
  const mOv = mk(
    [
      [0, 0, 0],
      [60, 0, 0],
      [70, 0, -1],
      [70, -1, -1],
      [0, -1, -1],
    ],
    [
      [0, 1],
      [1, 2, 'stairs'],
      [2, 3],
      [3, 4],
    ],
  );
  const rOv = okRt(mOv, rt(mOv, nd(0), nd(4))),
    o1 = runNoisy(mOv, rOv, 1.5, 3, 7);
  const mLiftOv = mk(
    [
      [0, 0, -1],
      [40, 0, -1],
      [40, 0, 2],
      [0, 1, 2],
    ],
    [
      [0, 1],
      [1, 2, 'elevator'],
      [2, 3],
    ],
    {
      levels: [
        { id: -1, z: -5 },
        { id: 0, z: 0 },
        { id: 2, z: 10 },
      ],
    },
  );
  const o2 = runNoisy(mLiftOv, rt(mLiftOv, nd(0), nd(3))!, 1.5, 3, 3);
  assert(o1.worst > -4 && o1.wrong === 0 && runNoisy(F, rt(F, P3, P1, { stepFree: true })!, 1, 2, 7).worst > -4);
  assert(o2.wrong <= 3 && o2.worst > -4 && o2.prev.progress! >= o2.prev.along);
  nears([
    [sll.dist, 3, 0.01],
    [o1.prev.along, o1.len, 4],
    [SR.snap(mOv, rOv, [30, -0.5], -1)!.along, rOv.dists[2] + 41, 1],
    [SR.snap(mOv, rOv, [30, -0.5], 0)!.along, 30, 1],
    [o2.prev.along, o2.len, 4],
  ]);
});

group('Round-2 synthetic stations: naming, sloping streets, closures, sectors, whole platforms');
function twoLevel(opts: { terraceZ?: number; edit?: (m: TestModel) => void } = {}): StationModel {
  const S = { outdoor: true, name: 'Bahnhofstrasse' },
    SC = { outdoor: true, name: 'Schanzenstrasse' },
    O = { outdoor: true };
  const m = mk(
    [
      [-60, -40, 0],
      [0, -40, 0],
      [60, -40, 0],
      [0, -25, 0],
      [0, -18, 0],
      [0, -10, -1],
      [0, 0, -1],
      [0, 10, -1],
      [10, 20, 0],
      [-60, 20, 0],
      [-20, 20, 0],
      [40, 20, 0],
      [70, 20, 0],
      [-20, 20, -1],
      [-20, 10, -1],
      [100, -40, 0.5],
      [140, -40, 1],
      [140, -30, 1],
      [120, -45, 0],
      [120, -45, 1],
    ],
    [
      [0, 1, 'walk', S],
      [1, 2, 'walk', S],
      [1, 3, 'walk', O],
      [3, 4, 'walk', O],
      [4, 5, 'stairs'],
      [5, 6],
      [6, 7],
      [7, 8, 'stairs'],
      [9, 10],
      [10, 8],
      [8, 11],
      [11, 12],
      [7, 14],
      [14, 13],
      [13, 10, 'elevator'],
      [2, 15, 'walk', SC],
      [15, 16, 'walk', SC],
      [16, 17, 'walk', O],
      [2, 18, 'walk', O],
      [18, 19, 'elevator'],
      [19, 17, 'walk', { outdoor: true, name: 'Schanzenweg' }],
    ],
    {
      key: 'twolevel',
      name: 'Teststadt',
      bbox: [-100, -60, 160, 40],
      uics: ['1', '2'],
      levels: [
        { id: -1, z: -5, name: 'Lower level' },
        { id: 0, z: 0, name: 'Platforms' },
        { id: 1, z: opts.terraceZ || 6, name: 'Terrace level' },
      ],
      areas: [
        ar(0, 'plaza', [-30, -35, 30, -15], { name: 'Bahnhofplatz' }),
        ar(0, 'platform', [-80, 15, 80, 25], { refs: ['7', '8'] }),
        ar(-1, 'floor', [-25, -12, 5, 22], { name: 'Main underpass' }),
        ar(1, 'plaza', [130, -35, 150, -20], { name: 'Upper terrace' }),
      ],
      connectors: [
        {
          kind: 'stairs',
          line: [
            [0, -18, 0],
            [0, -10, -1],
          ],
          width: 4,
        },
        {
          kind: 'stairs',
          line: [
            [0, 10, -1],
            [10, 20, 0],
          ],
          width: 2.4,
        },
        { kind: 'elevator', xy: [-20, 20], levels: [-1, 0] },
        { kind: 'elevator', xy: [120, -45], levels: [0, 1] },
      ],
      stops: [
        stp('1', '7', [10, 22], 8),
        stp('1', '8', [10, 18], 8),
        stp('2', 'A', [60, -42], 2, 'bus', 'Teststadt, Bahnhof'),
        stp('2', 'K1', [-60, -42], 0, 'bus', 'Teststadt, Bahnhof'),
      ],
      sectors: [-60, -20, 20, 60].map((x, i) => ({ ref: '7', name: 'ABCD'[i], xy: [x, 22] as XY })),
      entrances: [{ name: 'Bahnhofplatz', level: 0, xy: [0, -25], node: 3 }],
    },
  ) as unknown as TestModel;
  opts.edit?.(m);
  return m as StationModel;
}
const M = twoLevel(),
  T7 = st('7', '1'),
  T8 = st('8', '1'),
  BUS = st('A', '2'),
  ENT = { entrance: 'Bahnhofplatz' };
const ed = (edit: (m: TestModel) => void, terraceZ?: number) => twoLevel({ terraceZ, edit });
const edRt = (
  fn: (m: TestModel) => void,
  a: StationRouteEndpoint,
  b: StationRouteEndpoint,
  p?: StationRoutePrefs,
  tz?: number,
) => okRt(null, rt(ed(fn, tz), a, b, p));

test('naming by destination area/street/level & sloping streets', () => {
  const r1 = okRt(null, rt(M, ENT, T7)),
    rUp = okRt(null, rt(M, nd(6), ENT)),
    rBus = okRt(null, rt(M, BUS, ENT)),
    rUnder = okRt(null, rt(M, nd(5), nd(13)));
  eq(
    [kinds(r1), r1.steps[0].text, r1.steps[1].text, r1.steps[3].text],
    [
      ['stairs', 'walk', 'stairs', 'arrive'],
      'Take the stairs down to the main underpass',
      'Walk 20 m through the main underpass',
      'Platform 7',
    ],
  );
  eq(
    [
      rUp.steps.find((s) => s.kind === 'stairs')!.text,
      rBus.steps[0].text,
      rUnder.steps[0].text,
      rUnder.steps[1].text,
      rUnder.steps[1].place,
    ],
    [
      'Take the stairs up to Bahnhofplatz',
      'Walk 60 m along Bahnhofstrasse',
      'Walk 20 m through the main underpass',
      'Turn left and walk 30 m',
      'the main underpass',
    ],
  );
  assert(
    /take the stairs up to platform 7$/i.test(r1.steps[2].text) && !rUp.steps.some((s) => /platforms/i.test(s.text)),
  );
  assert(/^Turn right and walk 20 m across Bahnhofplatz$/.test(rBus.steps[1].text));
  const rSteep = okRt(null, rt(twoLevel({ terraceZ: 8 }), BUS, nd(17), { wheelchair: true }));
  const rNoName = edRt(
    (m) => {
      delete m.graph.edges[20].name;
    },
    BUS,
    nd(17),
    { wheelchair: true },
    8,
  );
  const rSlope = okRt(null, rt(M, BUS, nd(17))),
    rDown = rt(M, nd(17), BUS)!,
    gentle = rt(M, BUS, nd(17), { wheelchair: true })!;
  eq(
    [
      rSteep.steps.find((s) => s.kind === 'elevator')!.text,
      rNoName.steps.find((s) => s.kind === 'elevator')!.text,
      rSlope.steps[0].text,
    ],
    ['Take the lift up to Schanzenweg', 'Take the lift up to the terrace level', 'Walk 90 m along Schanzenstrasse'],
  );
  assert(
    usesKind(rSteep, 'elevator') &&
      !rSteep.relaxed &&
      rSlope.steps.every((s) => s.kind === 'walk' || s.kind === 'arrive'),
  );
  assert(
    rSlope.seconds > rDown.seconds &&
      rSlope.seconds > 90 / (4.7 / 3.6) &&
      !usesKind(gentle, 'elevator') &&
      !gentle.relaxed,
  );
});
test('closures by date, indoorloc Swiss clock, notices, closed connectors/edges/stops/areas/entrances', () => {
  const c = { closed: { from: '2026-12-01', until: '2026-12-14' } };
  eq(
    [
      SR.isClosed({ closed: true }),
      SR.isClosed({}),
      SR.isClosed({ closed: false }),
      SR.isClosed(true),
      ...['2026-11-30', '2026-12-01', '2026-12-13', '2026-12-14'].map((d) => SR.isClosed(c, d)),
      SR.isClosed({ closed: { from: '2026-12-01' } }, '2030-01-01'),
      SR.isClosed({ closed: { until: '2026-12-01' } }, '2020-01-01'),
      SR.isClosed({ closed: { until: '2026-12-01' } }, '2026-12-01'),
      SR.isClosed(c, new Date(2026, 11, 5)),
      SR.isClosed(c.closed, '2026-12-05'),
    ],
    [true, false, false, true, false, true, true, false, true, true, false, true, true],
  );
  try {
    const dc = { from: '2026-12-01', until: '2026-12-02' };
    CLOCK.start(Date.UTC(2026, 10, 30, 23, 30));
    eq([INDOORLOC.isClosed(dc), SR.isClosed(dc)], [true, true]);
    CLOCK.start(Date.UTC(2026, 11, 1, 23, 30));
    eq([INDOORLOC.isClosed(dc), SR.isClosed(dc)], [false, false]);
  } finally {
    CLOCK.stop();
  }
  const mn = ed((x) => {
    x.notices = [
      'Lifts are checked every Monday',
      { text: 'Works on platform 7', from: '2026-12-01', until: '2026-12-14' },
    ];
  });
  eq(
    [SR.notices(mn, '2026-11-30').map((n) => n.text), SR.notices(mn, '2026-12-01').map((n) => n.text)],
    [['Lifts are checked every Monday'], ['Lifts are checked every Monday', 'Works on platform 7']],
  );
  eq([SR.notices(mn, '2026-12-14').length, SR.notices(M, '2026-12-01')], [1, []]);
  const stClosed = { from: '2026-12-01', until: '2026-12-14', note: 'The stairs to platform 7 are closed for works.' };
  const mc = ed((x) => {
      x.connectors[1].closed = stClosed;
    }),
    at = (d: StationRouteDate) => okRt(null, rt(mc, nd(6), T7, { date: d }));
  const [before, first, last, after] = ['2026-11-30', '2026-12-01', '2026-12-13', '2026-12-14'].map(at);
  assert(usesKind(before, 'stairs') && !before.closed && !before.notice && usesKind(after, 'stairs') && !after.closed);
  for (const r of [first, last]) {
    assert(!usesKind(r, 'stairs') && usesKind(r, 'elevator') && !r.incomplete && r.notice!.includes(stClosed.note));
    eq(
      r.closed!.map((x) => [x.what, x.kind, x.note, x.until]),
      [['connector', 'stairs', stClosed.note, '2026-12-14']],
    );
  }
  eq([at('2026-11-30').nodes, at('2026-12-05').nodes], [before.nodes, first.nodes]);
  assert(usesKind(rt(mc, nd(6), T7, { date: new Date(2026, 11, 5) })!, 'elevator'));
  const re = edRt(
    (x) => {
      x.graph.edges[14].closed = true;
    },
    T7,
    nd(6),
    { stepFree: true, date: '2026-11-21' },
  );
  assert(
    !usesKind(re, 'elevator') &&
      re.relaxed?.includes('stepFree') &&
      /the lift on the way is closed/i.test(re.notice!) &&
      re.closed![0].what === 'edge',
  );
  const ms = ed((x) => {
    x.stops[0].closed = { from: '2026-12-01', until: '2026-12-14', note: 'Platform 7: no trains, use platform 8.' };
  });
  const rs = okRt(null, rt(ms, ENT, T7, { date: '2026-12-02' }));
  eq(
    [rs.nodes.at(-1), rs.closed![0].what, rs.closed![0].ref, SR.why(ms, ENT, T7, { date: '2026-12-02' })],
    [8, 'stop', '7', null],
  );
  assert(!rs.incomplete && rs.notice!.includes('use platform 8') && !rt(ms, ENT, T7, { date: '2026-12-20' })!.closed);
  const ma = ed((x) => {
    x.areas[1].closed = { until: '2026-12-14', note: 'Platform 7/8 is closed.' };
  });
  const ra = okRt(null, rt(ma, ENT, T7, { date: '2026-12-02' }));
  assert(ra.incomplete && ra.toDist > 5 && /closed/.test(ra.notice!) && /as close as it can/.test(ra.notice!));
  eq(
    [ra.steps.at(-1)!.text, SR.why(ma, ENT, T7, { date: '2026-12-02' }), SR.why(ma, ENT, T7, { date: '2026-12-14' })],
    ['As close as the route can get', 'closed', null],
  );
  const maOut = ed((x) => {
      x.areas[1].closed = { note: 'Platform 7/8 is closed.' };
    }),
    rOut = okRt(null, rt(maOut, T7, ENT));
  const rEnt = edRt(
    (x) => {
      x.entrances[0].closed = { note: 'Entrance Bahnhofplatz is closed tonight.' };
    },
    ENT,
    BUS,
  );
  assert(
    rOut.length > 20 &&
      rOut.throughClosed &&
      !rOut.incomplete &&
      /through the closed part/.test(rOut.notice!) &&
      SR.why(maOut, T7, ENT) === 'closed',
  );
  assert(rEnt.closed![0].what === 'entrance' && rEnt.notice!.includes('closed tonight'));
});
test('sectors, sectorTimes, why(), platform keys, same platform, far snapping', () => {
  for (const ref of ['7B', '7 B', 'Gleis 7B', '7 Sektor B']) {
    const r = okRt(null, rt(M, ENT, st(ref, '1')), ref);
    assert(pointNear(r, -20, 20));
    eq([r.steps.at(-1)!.text, r.toSectors, r.steps.at(-1)!.sector], ['Platform 7, sector B', ['B'], 'B']);
  }
  const rad = rt(M, ENT, st('7A-D', '1'))!,
    rbc = rt(M, ENT, st('7BC', '1'))!,
    rz = rt(M, ENT, st('7X', '1'))!;
  assert(
    pointNear(rad, 0, 20) &&
      pointNear(rbc, 0, 20) &&
      /along platform 7 to sector A$/.test(rt(M, ENT, st('7A', '1'))!.steps.at(-2)!.text),
  );
  eq(
    [
      rad.steps.at(-1)!.text,
      rad.steps.at(-1)!.sector,
      rbc.toSectors,
      rz.nodes.at(-1),
      rz.steps.at(-1)!.text,
      SR.resolve(M, st('K1', '2'))[0].node,
    ],
    ['Platform 7, sectors A–D', 'A–D', ['B', 'C'], 8, 'Platform 7', 0],
  );
  const sT: [StationRouteEndpoint, StationRoutePrefs][] = [
    [ENT, {}],
    [ENT, { stepFree: true }],
    [BUS, {}],
    [nd(13), { wheelchair: true }],
    [nd(17), {}],
  ];
  for (const [to, prefs] of sT) assert(checkSectors(M, T7, to, prefs, true)!.sectors.length === 4);
  const st0 = SR.sectorTimes(M, T7, ENT, {})!,
    stSf = SR.sectorTimes(M, T7, ENT, { stepFree: true })!,
    cut = ed((m) => {
      m.graph.edges.splice(4, 1);
    });
  eq(
    [st0.sectors.map((s) => s.name), st0.best, stSf.best, stSf.sectors.find((s) => s.name === 'B')!.via],
    [['A', 'B', 'C', 'D'], 'C', 'B', 'elevator'],
  );
  eq(
    [
      SR.sectorTimes(M, T8, ENT, {}),
      SR.sectorTimes(M, nd(8), ENT, {}),
      SR.sectorTimes(F, P1, FENT, {})!.sectors.length,
    ],
    [null, null, 3],
  );
  eq(
    [SR.why(M, st('99', '1'), T7), SR.why(M, { entrance: 'Nowhere' }, T7), SR.why(M, nd(999), T7)],
    ['unknown-stop', 'unknown-entrance', 'unknown-node'],
  );
  eq(
    [
      SR.why(M, ENT, T7),
      rt(cut, ENT, T7),
      SR.why(cut, ENT, T7),
      SR.resolve(F, st('11')),
      SR.resolve(F, st('31')),
      rt(F, FENT, st('11')),
    ],
    [null, null, 'not-connected', [], [], null],
  );
  assert(!SR.resolve(F, { stop: { uic: '0000001', ref: '11' }, ll: SR.toLngLat(F, [-30, 14]) })[0].stop);
  eq([SR.resolve(M, st('K', '2'))[0].stop!.ref, SR.resolve(M, st('7A-D', '1'))[0].stop!.ref], ['K1', '7']);
  const same = rt(M, T7, T7)!,
    walkSame = rt(M, st('7A', '1'), st('7D', '1'))!;
  eq(
    [same.points.length, same.length, same.same, same.steps.length, same.steps[0].text, same.dists],
    [2, 0, true, 1, 'Stay on platform 7', [0, 0]],
  );
  eq(
    [rt(M, T7, T8)!.steps[0].text, rt(M, BUS, BUS)!.steps[0].text],
    ['Platform 8 is across the same platform', 'Stay at bay A'],
  );
  assert(!walkSame.same && walkSame.length > 100);
  const keyCases: Record<string, string> = {
    Steg: 'STEG',
    'Steg 3': '3',
    'Gleis 7': '7',
    'Gl. 12': '12',
    GL12: '12',
    '7A-D': '7',
    '12 Sektor B': '12',
    'Kante H': 'H',
    K1: 'K1',
    'K 1': 'K1',
    '–': '',
    '': '',
    Kante: 'KANTE',
    'Platform 9': '9',
    'voie 3': '3',
    7: '7',
    'Perron 2': '2',
  };
  for (const [k, v] of Object.entries(keyCases)) eq(SR.platformKey(k), v);
  eq(SR.platformKey(null), '');
  const farLL = SR.toLngLat(M, [30, 900]);
  for (const level of [undefined, -1, 0]) {
    const r = okRt(null, rt(M, { ll: farLL, level }, T7)),
      e = M.graph.edges[SR.resolve(M, { ll: farLL, level })[0].edge!];
    assert(
      r.points[0][2] === 0 &&
        e.outdoor &&
        e.kind === 'walk' &&
        r.points[0][1] < 0 &&
        r.fromDist > 900 &&
        r.toDist === 0,
    );
  }
  const u = SR.resolve(M, { xy: [3, 2], level: -1 })[0];
  eq(u.point[2], -1);
  nears([
    [rt(M, { xy: [5, -25] }, T7)!.fromDist, 5, 0.01],
    [u.dist, 3, 0.01],
  ]);
});
test('whole-platform start & destination agree with sectorTimes', () => {
  const twoPlatforms = (edit?: (m: TestModel) => void) => {
    const xs = [-100, -80, -40, 0, 40, 80, 100];
    const nodes: XYL[] = [
      ...xs.map((x): XYL => [x, 20, 0]),
      ...xs.map((x): XYL => [x, 60, 0]),
      [-80, 30, 1],
      [-80, 50, 1],
      [80, 30, -1],
      [80, 50, -1],
    ];
    const links: TestLink[] = [
      ...[0, 1, 2, 3, 4, 5].flatMap((i): TestLink[] => [
        [i, i + 1],
        [7 + i, 8 + i],
      ]),
      [1, 14, 'stairs'],
      [14, 15],
      [15, 8, 'stairs'],
      [5, 16, 'stairs'],
      [16, 17],
      [17, 12, 'stairs'],
    ];
    const m = mk(nodes, links, {
      key: 'two',
      name: 'Zweigleis',
      bbox: [-110, 0, 110, 70],
      levels: [
        { id: -1, z: -4, name: 'Underpass' },
        { id: 0, z: 0, name: 'Platforms' },
        { id: 1, z: 7, name: 'Welle' },
      ],
      areas: [
        ar(0, 'platform', [-105, 15, 105, 25], { refs: ['7', '8'] }),
        ar(0, 'platform', [-105, 55, 105, 65], { refs: ['12', '13'] }),
        ar(1, 'floor', [-85, 25, -75, 55], { name: 'Welle' }),
        ar(-1, 'floor', [75, 25, 85, 55], { name: 'Underpass' }),
      ],
      stops: [
        ['7', 22, 1],
        ['8', 18, 1],
        ['12', 62, 8],
      ].map(([r, y, n]) => stp('1', r as string, [-90, y as number], n as number, 'train', 'Zweigleis')),
      sectors: [-80, -30, 30, 80].map((x, i) => ({ ref: '7', name: 'ABCD'[i], xy: [x, 22] as XY })),
    }) as unknown as TestModel;
    edit?.(m);
    return m as StationModel;
  };
  const TP = twoPlatforms(),
    P7 = st('7', '1'),
    P12 = st('12', '1'),
    r = okRt(null, rt(TP, P7, P12));
  eq(
    [r.nodes, r.steps.at(-1)!.text, r.fromAssumed, r.toAssumed],
    [
      [5, 16, 17, 12],
      'Platform 12',
      { xy: [80, 20], sector: 'D', text: 'from the stairs at sector D' },
      { xy: [80, 60], text: 'to the stairs' },
    ],
  );
  assert(r.seconds < rt(TP, nd(1), nd(8))!.seconds && rt(TP, st('7', '1', 'D'), P12)!.nodes.includes(16));
  for (const ep of [st('7A', '1'), st('7', '1', 'A')]) {
    const ra = okRt(null, rt(TP, ep, P12));
    assert(ra.nodes.includes(14) && !ra.nodes.includes(16) && !ra.fromAssumed);
    eq(ra.fromSectors, ['A']);
  }
  eq(
    [rt(TP, nd(16), P12)!.nodes, rt(TP, nd(14), P12)!.nodes, rt(TP, { xy: [20, 21], level: 0 }, P12)!.points[0]],
    [
      [16, 17, 12],
      [14, 15, 8],
      [20, 20, 0],
    ],
  );
  for (const prefs of [{}, { fewerStairs: true }]) checkSectors(TP, P7, P12, prefs, false, 1);
  const closedU = twoPlatforms((m) => {
    m.graph.edges.find((e) => e.a === 16 && e.b === 17)!.closed = true;
  });
  eq([rt(closedU, P7, P12)!.fromAssumed!.sector, SR.sectorTimes(closedU, P7, P12, {})!.best], ['A', 'A']);
  let prev: StationRouteSnap | null = null;
  for (let d = 0; d <= r.dists.at(-1)!; d += 1) {
    prev = SR.snap(TP, r, SR.pointAt(r, d)!, prev)!;
    near(prev.along, d, 0.6);
  }
  eq(
    [rt(TP, P7, st('8', '1'))!.steps[0].text, rt(M, BUS, ENT)!.nodes[0]],
    ['Platform 8 is across the same platform', 2],
  );
});

group('Zürich HB SZU & Bern checks');
test('Zürich HB: SZU island has three ShopVille accesses, two west lifts, and connects to every SBB track', () => {
  const m = loadStation('zurich.js', 'zurich');
  for (const f of ['index.js', 'zurich.solid.js'])
    vm.runInThisContext(fs.readFileSync(path.join(ROOT, 'data/stations3d', f), 'utf8'));
  const solid = window.STATION3D_SOLID!.zurich,
    { nodes, edges } = m.graph,
    szu = m.stops.filter((s) => s.uic === '8503088');
  eq([window.STATION3D_INDEX['8503088'], szu.map((s) => s.ref).sort()], ['zurich', ['21', '22']]);
  const floor = szu[0].level,
    shop = m.levels.find((l) => l.name === 'ShopVille')!.id,
    z = SR.z(m, floor),
    depth = solid.trackBedDepths![floor];
  assert(
    szu.every((s) => s.level === floor && !s.closed) &&
      z < SR.z(m, shop) &&
      z > SR.z(m, m.stops.find((s) => s.ref === '43')!.level),
  );
  near(depth - 0.15, 0.55, 0.001);
  for (const s of szu) {
    const line = JSON.stringify(m.tracks.find((t) => t.level === floor && t.ref === s.ref)!.line);
    assert(solid.labels.some((l) => l.kind === 'platform' && l.text === s.ref && l.z === z));
    assert(solid.tracks.some((t) => Math.abs(t.z - (z - depth)) < 0.001 && JSON.stringify(t.line) === line));
  }
  const accesses = edges.filter(
    (e) => (nodes[e.a][2] === floor && nodes[e.b][2] === shop) || (nodes[e.a][2] === shop && nodes[e.b][2] === floor),
  );
  eq(accesses.filter((e) => e.kind === 'elevator').length, 2);
  for (const name of ['Sihl', 'Mitte', 'Limmat']) {
    const bank = accesses.filter((e) => e.name === 'Aufgang ' + name);
    const stairs = bank.filter((e) => e.kind === 'stairs'),
      esc = bank.filter((e) => e.kind === 'escalator');
    assert([floor, shop].every((lv) => solid.labels.some((l) => l.text === 'Aufgang ' + name && l.z === SR.z(m, lv))));
    assert(esc.every((e) => e.oneway && !e.closed));
    eq(
      [stairs.length, esc.map((e) => nodes[e.a][2]).sort()],
      [1, (name === 'Mitte' ? [floor] : [floor, shop]).sort()],
      name,
    );
    assert(
      bank.every((e) =>
        [e.a, e.b].every((end) => edges.some((w) => w.kind === 'walk' && (w.a === end || w.b === end))),
      ),
    );
    const { a, b } = stairs[0],
      si = edges.indexOf(stairs[0]),
      climb = (date: string) => rt(m, nd(a), nd(b), { noEscalators: true, date })!.edges.includes(si);
    assert((!(name === 'Sihl' && m.built < '2026-12-23') || !climb('2026-12-22')) && climb('2026-12-23'));
  }
  const sbb = m.stops.filter((s) => s.uic === '8503000' && s.mode === 'train');
  assert(sbb.length > 0);
  for (const ref of ['21', '22'])
    for (const stop of sbb) {
      const from = st(ref, '8503088'),
        to = st(stop.ref, stop.uic);
      for (const [a, b] of [
        [from, to],
        [to, from],
      ])
        for (const stepFree of [false, true]) {
          const r = okRt(m, rt(m, a, b, { stepFree, date: '2026-12-13' }), `${ref}↔${stop.ref}`);
          assert(
            !r.relaxed &&
              !r.incomplete &&
              (!stepFree || (usesKind(r, 'elevator') && !usesKind(r, 'stairs') && !usesKind(r, 'escalator'))),
          );
        }
    }
});
test('Bern: endpoints, sectorTimes, whole-platform agreement, from Zürich street entry', () => {
  const B = loadStation('bern.js', 'bern');
  const blocked = rt(B, st('10', '8507000'), st('3', '8507000'), { date: '2026-12-10' })!;
  eq(
    blocked.closed?.map((c) => c.what),
    ['stop', 'edge'],
  );
  eq(blocked.closed![0].note, blocked.closed![1].note);
  const find = (mode: string | null, ref: string) =>
    B.stops.find((s) => (!mode || s.mode === mode) && SR.platformKey(s.ref) === SR.platformKey(ref)) || null;
  const ep = (s: StationStop | null) => (s ? st(s.ref, s.uic) : null),
    p7 = ep(find('train', '7'))!;
  const reqs = [
    ['train', '7'],
    ['tram', 'B'],
    ['train', '3'],
    [null, '22'],
    ['bus', 'T'],
    ['train', '12'],
    ['train', '13'],
    ['train', '4'],
  ] as const;
  assert(reqs.every(([m, ref]) => find(m, ref)));
  for (const to of [ep(find(null, '23'))!, ep(find('bus', 'R'))!])
    for (const prefs of [{}, { stepFree: true }]) checkSectors(B, p7, to, prefs);
  const fromZh = rt(B, { ll: [8.5402, 47.3782] }, p7);
  assert(fromZh && Math.abs(fromZh.points[0][2]) <= 0.6 && fromZh.fromDist > 90000);
});

test('Belp: cumulative sloped lengths preserve the rounded metres of the next instruction', () => {
  const model = loadStation('belp.js', 'belp');
  const walk = rt(model, { entrance: 'Belpbergstrasse (Bus F & E)' }, st('A', '8571632'), {
    date: '2026-12-10',
    wheelchair: true,
  })!;
  eq(
    walk.steps.map((s) => s.len),
    [25, 30, 0],
  );
  eq(walk.seconds, 43);
});

group("From where one train stands to where the next one does (the engine's changes of 25 and 28 December 2026)");
// (the walk's seconds as the engine has them)
const CHANGES: [string, string, string, LngLat, string, LngLat, number][] = [
  ['zurich', '8503000', '33', [8.5367565, 47.3785234], '7', [8.5363921, 47.3786289], 76],
  ['bern', '8507000', '5', [7.4385269, 46.9490868], '8', [7.4367793, 46.9486417], 155],
  ['basel', '8500010', '20', [7.5874321, 47.546604], '5', [7.5902628, 47.5469201], 247],
  ['luzern', '8505000', '5', [8.310196, 47.0482899], '6', [8.3103148, 47.0482417], 116],
];
const farM = (m: StationModel, p: XYL, q: LngLat) => ((xy) => Math.hypot(p[0] - xy[0], p[1] - xy[1]))(SR.toLocal(m, q));
test("the way begins and ends at the quays' own points, not where the platforms are nearest", () => {
  let short = 0;
  for (const [key, uic, a, pa, b, pb, engineS] of CHANGES) {
    const m = loadStation(`${key}.js`, key),
      end = (ref: string, p: LngLat, spot?: boolean): StationRouteEndpoint => ({ stop: { uic, ref }, ll: p, spot }),
      prefs = { walkKmh: 4.7, date: '2026-12-28' };
    const r = okRt(m, rt(m, end(a, pa, true), end(b, pb, true), prefs), key),
      whole = rt(m, end(a, pa), end(b, pb), prefs)!;
    assert(
      farM(m, r.points[0], pa) < 4 && farM(m, r.points.at(-1)!, pb) < 4 && r.fromAt && r.toAt && r.toStop?.ref === b,
      `${key}: ${farM(m, r.points[0], pa)} m, ${farM(m, r.points.at(-1)!, pb)} m off`,
    );
    assert(Math.abs(r.seconds - engineS) <= 45, `${key}: ${r.seconds} s, the engine ${engineS} s`);
    assert(whole.seconds <= r.seconds, `${key}: the platforms as a whole ${whole.seconds} s`);
    short += +(engineS - whole.seconds > 60);
  }
  eq(short, 3, 'too short before in three of them');
  const [, uic, , pa, , pb] = CHANGES[1],
    m = loadStation('bern.js', 'bern'),
    from: StationRouteEndpoint = { stop: { uic, ref: '5A-C' }, ll: pa, spot: true };
  const r = rt(m, { stop: { uic, ref: '8' } }, from)!,
    sectors = rt(m, { stop: { uic, ref: '8' } }, { ...from, spot: false } as StationRouteEndpoint)!.toSectors;
  assert(farM(m, r.points.at(-1)!, pa) < 4 && sectors!.length > 0, 'sectors known: at its place in them');
  eq(r.toSectors, sectors, 'and they are still named');
  const off: StationRouteEndpoint = { stop: { uic, ref: '8' }, ll: [pb[0], pb[1] + 0.001], spot: true };
  eq(
    rt(m, from, off)!.length,
    rt(m, from, { ...off, spot: false } as StationRouteEndpoint)!.length,
    'a point that is not on the platform: anywhere along it',
  );
});
await testAsync(
  "a journey's walk asks for them (s3Plan), but not by the station's own position; the best coach is asked for the platform as a whole",
  async () => {
    const nothing = () => {},
      journey = { steps: [] as object[], dest: null },
      key = (c: { quay: { stationId: string } }) => c.quay.stationId;
    await withMocks(
      [
        ['location.ts', { userLngLat: null }],
        ['quick-line.ts', { lineDrawn: nothing }],
        ['live-vehicles.ts', { platformOf: (c: { quay: { label: string } }) => c.quay.label || '–' }],
        ['journey-steps.ts', { stopName: key, stopUic: key, viasAt: () => [] }],
        ['trip-ends.ts', { dateValue: String }],
        ['state.ts', { journey, searchState: {} }],
        ['platforms.ts', { PLATFORMS: new Map(), startPlatforms: async () => {} }],
        ['../settings.ts', { SETTINGS: { journey: () => ({}) } }],
        ['../station3d.ts', { Station3D: { has: () => 'bern' }, stationRouter: nothing }],
      ],
      async () => {
        const W = await import(new URL('../src/app/station-walk.ts?spot', import.meta.url).href),
          [, uic, , pa, , pb] = CHANGES[1];
        const stop = (label: string, p: LngLat, precision: QuayPrecision) => ({
          quay: { stationId: uic, label, pos: coord(p), precision },
        });
        const leg = {
          line: { mode: Mode.RAIL, category: 'IC', name: '1' },
          tripId: 't',
          serviceDate: '2026-12-28',
          straightHops: [],
          intermediate: [],
          geometry: '',
          path: '',
          from: { seq: 1 },
        };
        const change = (precision: QuayPrecision) => {
          const [off, on] = [stop('5', pa, QuayPrecision.EDGE), stop('8', pb, precision)],
            ride = (from: object, to: object) => ({
              type: 'ride',
              s: { legs: [leg], stops: [from, to], from, to },
              path: [],
            });
          const [r1, r2] = [ride(on, off), ride(on, off)],
            st = {
              type: 'change',
              prev: r1.s,
              next: r2.s,
              prevRide: r1,
              nextRide: r2,
              points: [pa, pb],
              lines: [[pa, pb]],
            };
          journey.steps = [r1, st, r2];
          return W.s3Plan(st);
        };
        const plan = change(QuayPrecision.EDGE),
          spots = (p: { from: { spot?: boolean }; to: { spot?: boolean } }) => [!!p.from.spot, !!p.to.spot];
        Object.assign(journey, { options: { request: { publicTrip: true } } });
        const open = change(QuayPrecision.EDGE);
        eq(
          [plan.board.publicTrip, plan.alight.publicTrip, open.board.publicTrip, open.alight.publicTrip],
          [false, false, true, true],
        );
        eq(
          [spots(plan), plan.from.ll.map((x: number) => +x.toFixed(5)), plan.to.stop],
          [[true, true], pa.map((x) => +x.toFixed(5)), { uic, ref: '8' }],
        );
        eq(
          spots(change(QuayPrecision.EDGE_AT_STATION)),
          [true, false],
          "the station's position is no place on a platform",
        );
        eq(
          [plan.board.board.walk.stop, !!plan.board.board.walk.spot],
          [{ uic, ref: '5' }, false],
          'which coach: from anywhere on the platform',
        );
      },
    );
  },
);

group('All real station models (stations3d/*.js)');
const SKIP_MODELS = new Set(['_fixture', 'index', 'solid-index', 'basel', 'geneve', 'lausanne', 'luzern', 'zurich']);
const modelKeys = fs
  .readdirSync(path.join(ROOT, 'data/stations3d'))
  .filter((f) => f.endsWith('.js') && !f.endsWith('.solid.js'))
  .map((f) => f.slice(0, -3))
  .filter((k) => !SKIP_MODELS.has(k))
  .sort();
for (const key of modelKeys) {
  test(`${key}: loads & passes graph, stop, routing, snapping checks`, () => {
    const B = loadStation(`${key}.js`, key),
      g = B.graph,
      levels = new Set(B.levels.map((l) => l.id)),
      bad: string[] = [];
    assert(B && g && g.nodes.length > 0 && B.key === key);
    for (const s of B.stops) {
      const n = g.nodes[s.node],
        pk = SR.platformKey(s.ref);
      const badS =
        !n ||
        n[2] !== s.level ||
        Math.hypot(n[0] - s.xy[0], n[1] - s.xy[1]) > 0.05 ||
        (Number.isInteger(s.level) && !levels.has(s.level));
      if (badS) bad.push(`s:${s.ref}`);
      if (
        s.mode === 'train' &&
        s.ref &&
        !B.areas.some(
          (a) =>
            a.kind === 'platform' &&
            a.level === s.level &&
            (a.refs || []).some((r) => SR.platformKey(r) === pk) &&
            inRing(s.xy, a.ring, 1.5),
        )
      )
        bad.push(`off:${s.ref}`);
    }
    for (const en of B.entrances || [])
      if (!g.nodes[en.node] || g.nodes[en.node][2] !== en.level) bad.push(`en:${en.name}`);
    for (const c of B.connectors.filter((x) => x.kind === 'elevator')) {
      const at = c.levels.map((l) =>
        g.nodes
          .map((n, i) => (n[2] === l && Math.hypot(n[0] - c.xy[0], n[1] - c.xy[1]) < 0.05 ? i : -1))
          .filter((i) => i >= 0),
      );
      if (at.some((l) => !l.length)) bad.push(`lift:${c.xy}`);
      else
        for (let i = 0; i + 1 < at.length; i++)
          if (
            !g.edges.some(
              (e) =>
                e.kind === 'elevator' &&
                ((at[i].includes(e.a) && at[i + 1].includes(e.b)) || (at[i].includes(e.b) && at[i + 1].includes(e.a))),
            )
          )
            bad.push(`link:${c.xy}`);
    }
    g.edges.forEach((e, i) => {
      const a = g.nodes[e.a],
        b = g.nodes[e.b];
      if (!a || !b) bad.push(`missing:${i}`);
      else {
        if (e.kind === 'walk' && a[2] !== b[2] && (!e.outdoor || (Number.isInteger(a[2]) && Number.isInteger(b[2]))))
          bad.push(`walk:${i}`);
        const rise = Math.abs(SR.z(B, a[2]) - SR.z(B, b[2]));
        if (
          (e.kind === 'ramp' || e.kind === 'walk') &&
          rise > 0.5 &&
          rise / Math.max(Math.hypot(a[0] - b[0], a[1] - b[1]), 0.3) > 0.35
        )
          bad.push(`slope:${i}`);
      }
    });
    assert(!bad.length, bad.slice(0, 8).join('; '));
    const ent0 = (B.entrances || [])[0],
      seen = new Set<number>();
    if (ent0)
      for (const s of B.stops)
        assert(rt(B, { entrance: ent0.name }, st(s.ref, s.uic), { stepFree: true }), `no stepFree to ${s.ref}`);
    const stops = B.stops.filter((s) => !seen.has(s.node) && seen.add(s.node));
    const trains = stops.filter((s) => s.mode === 'train'),
      others = stops.filter((s) => s.mode !== 'train');
    const sample = trains
      .concat(others.filter((_, i) => i % Math.max(1, Math.ceil(others.length / 25)) === 0))
      .slice(0, 50);
    for (const prefs of [{}, { stepFree: true }])
      for (const a of sample)
        for (const b of sample) {
          if (a !== b) okRt(B, rt(B, st(a.ref, a.uic), st(b.ref, b.uic), prefs), `${key} ${a.ref}→${b.ref}`);
        }
    let worstAll = 0,
      fixes = 0,
      wrongFloor = 0;
    const rand = lcg(11),
      srand = lcg(5),
      target = trains[0] || stops[0],
      [x0, y0, x1, y1] = B.bbox;
    for (const en of B.entrances || []) assert(rt(B, { entrance: en.name }, st(target.ref, target.uic)));
    for (const l of B.levels)
      for (let k = 0; k < 5; k++) {
        const xy: XY = [x0 + rand() * (x1 - x0), y0 + rand() * (y1 - y0)];
        assert(SR.resolve(B, { xy, level: l.id })[0] && rt(B, { xy, level: l.id }, st(target.ref, target.uic)));
      }
    for (const s of B.stops)
      if (!s.ref) {
        if (!s.at) throw new Error(`${s.name} no at`);
        for (const level of [null, s.level + 1, s.level - 1]) {
          const c = SR.resolve(B, level == null ? { xy: s.at } : { xy: s.at, level });
          assert(c.length && c.every((x) => x.stop === s), `${s.name} level ${level}`);
        }
      }
    for (let k = 0; k < sample.length; k++) {
      const a = sample[k],
        b = sample[(k * 7 + 3) % sample.length],
        r = a === b ? null : rt(B, st(a.ref, a.uic), st(b.ref, b.uic));
      if (!r || r.points.length < 2) continue;
      const o = runNoisy(B, r, 2, 3, srand, true);
      worstAll = Math.min(worstAll, o.worst);
      wrongFloor += o.wrong;
      fixes += o.fixes;
    }
    assert(
      worstAll > -5 && wrongFloor < Math.max(2, fixes * 0.01),
      `snap worst=${worstAll} wrong=${wrongFloor}/${fixes}`,
    );
    if (SHOW_SAMPLES && trains.length >= 2) {
      const [t0, t1] = [trains[0], trains.at(-1)!];
      console.log(`        sample: ${dump(rt(B, st(t0.ref, t0.uic), st(t1.ref, t1.uic)))}`);
    }
  });
}

group('Generated station layouts & stationJourneyRoute');
await testAsync('all generated rail layouts load cleanly and reviewed outlines match', async () => {
  const win = {} as typeof globalThis,
    rd = (rel: string) => fs.readFileSync(path.join(ROOT, rel), 'utf8'),
    rdJson = (rel: string) => JSON.parse(rd(rel));
  await withGlobals(
    {
      window: win,
      fetch: async (url: string) => {
        const one = /^stations3d\/layouts\/(\d{7})\.json$/.exec(String(url));
        return new Response(
          one
            ? stationLayoutFile(rdJson(`data/stations3d/layouts/${one[1].slice(0, 5)}.json`), one[1])
            : rd(`data/${url}`),
        );
      },
    },
    async () => {
      for (const f of ['data/stops/platforms.js', 'data/stations3d/index.js', 'data/stations3d/layouts/index.js'])
        vm.runInNewContext(rd(f), { window: win });
      const expected = Object.entries(win.PLATFORM_DATA!.stops)
        .filter(([, s]) => s[1] === 't')
        .map(([id]) => id)
        .filter((id) => !win.STATION3D_INDEX[id]);
      eq([...win.STATION_LAYOUT_IDS!].sort(), expected.sort());
      const fin = (xs: number[]) => xs.every(Number.isFinite);
      for (const uic of expected) {
        const key = 'rail-' + uic;
        await loadRailLayout(key);
        const solid = win.STATION3D_SOLID![key],
          model = win.STATION3D![key];
        eq(model.name, win.PLATFORM_DATA!.stops[uic][0]);
        assert(
          model.layoutNote &&
            solid.levels.length &&
            solid.labels.length &&
            solid.tracks.length > 0 &&
            model.graph.edges.length === 0,
          uic,
        );
        assert(
          solid.shell.every(
            (sh) => sh.ring.length >= 3 && fin(sh.ring.flat()) && Number.isFinite(sh.top) && sh.top > sh.base,
          ),
          uic,
        );
        assert(
          solid.slabs.every(
            (sl) =>
              solid.levels.some((l) => l.id === sl.level) && sl.rings.every((r) => r.length >= 3 && fin(r.flat())),
          ),
          uic,
        );
        assert(
          solid.tracks.every((tr) => tr.line.length >= 2 && fin(tr.line.flat())),
          uic,
        );
      }
      const reviewed = rdJson('tools/station3d_data/platform-outlines.geojson') as {
        features: { properties: { uic: string; level: number; credit: string } }[];
      };
      for (const uic of new Set(
        reviewed.features.map((f) => f.properties.uic).filter((u) => !win.STATION3D_INDEX[u]),
      )) {
        const feats = reviewed.features.filter((f) => f.properties.uic === uic);
        const indices: number[] = rdJson(`data/stations3d/layouts/${uic.slice(0, 5)}.json`).stations[uic].officialSlabs,
          solid = win.STATION3D_SOLID!['rail-' + uic];
        eq([indices?.length, new Set(indices).size], [feats.length, indices.length], uic);
        feats.forEach(({ properties }, i) =>
          assert(
            solid.slabs[indices[i]]?.level === properties.level && solid.attribution?.includes(properties.credit),
            uic,
          ),
        );
      }
      const model = { ...win.STATION3D!['rail-8509251'], bbox: [-20, -20, 20, 20] as StationModel['bbox'] };
      const cs = [-50, -12, -7, 0, 5, 14, 15].map((x) => SR.toLngLat(model, [x, 0]));
      const sjr = (walks: Parameters<typeof stationJourneyRoute>[1]['walks'], boarding: boolean) =>
        stationJourneyRoute(model, { walks, boarding });
      const dir = (kind: 'stairs-up' | 'stairs-down', text: string, coords: LngLat[]) => [
        { kind, text, connector: 'stairs', coords },
      ];
      const upD = dir('stairs-up', 'Take the stairs up', structuredClone(cs.slice(3, 5)));
      const dnD = dir('stairs-down', 'Take the stairs down', cs.slice(3, 5).reverse());
      const route = sjr([{ coords: cs, approxFrom: 5, levels: [-1, null, -1, -1, 0, null, null], dirs: upD }], true)!;
      const rev = { coords: [...cs].reverse(), levels: [null, null, 0, -1, -1, null, -1], approxTo: 1, dirs: dnD };
      const gap = { coords: cs, approx: true },
        walks = [{ coords: cs.slice(0, 2) }, gap, { coords: cs.slice(4) }];
      nears([
        [route.points[0][0], -32, 0.01],
        [route.points.at(-1)![0], 14, 0.01],
      ]);
      eq(
        route.points.map((p) => p[2]),
        [-1, -1, -1, -1, 0, 0],
      );
      eq(
        route.steps.map((s) => [s.kind, s.dir]),
        [
          ['walk', null],
          ['stairs', 'up'],
          ['walk', null],
          ['arrive', null],
        ],
      );
      eq([sjr([rev], false)!.steps.find((s) => s.kind === 'stairs')?.dir, sjr([gap], true)], ['down', null]);
      assert(sjr(walks, false)!.points.at(-1)![0] < 0 && sjr(walks, true)!.points[0][0] > 0);
    },
  );
});

group('The line somebody walks');
// (the real worker's own code, in this process)
const beside: { station: number; load?: object }[] = [];
class Beside {
  static stops = 0;
  static transform?: (line: StationShape) => unknown;
  static last?: StationShape;
  onmessage: ((e: { data: unknown }) => void) | null = null;
  constructor() {
    Object.assign(globalThis, {
      postMessage: (data: { reply?: { route?: { shape?: StationShape } } }) => {
        const line = data.reply?.route?.shape;
        if (line) Beside.last = line;
        const reply =
          line && Beside.transform
            ? { ...data, reply: { route: { ...data.reply?.route, shape: Beside.transform(line) } } }
            : data;
        this.onmessage?.({ data: reply });
      },
    });
  }
  postMessage(data: (typeof beside)[number]) {
    beside.push(data);
    (globalThis as unknown as { onmessage: (e: { data: unknown }) => void }).onmessage({ data: structuredClone(data) });
  }
  terminate() {
    Beside.stops++;
  }
}
// Run the worker's idle timeout on a virtual clock so each shard can exit as soon as it finishes.
mock.timers.enable({ apis: ['setTimeout'] });
Object.assign(globalThis, { Worker: Beside, __WAYS_WORKER__: 'data:,' });
await import(new URL('../src/ways-worker.ts', import.meta.url).href);
const { walkSolid, soon } = await import(new URL('../src/station-shape.ts', import.meta.url).href);
const solidOf = (key: string) => (
  loadStation(`${key}.solid.js`, key),
  (globalThis as unknown as { STATION3D_SOLID: Record<string, StationSolid> }).STATION3D_SOLID[key]
);
await testAsync(
  'platform to platform at Zürich HB, Bern and Olten: on the floors, with the times and steps it had',
  async () => {
    for (const [key, uic, a, b] of [
      ['zurich', '8503000', '7', '43'],
      ['bern', '8507000', '3', '12'],
      ['olten', '8500218', '4', '11'],
    ]) {
      const m = loadStation(`${key}.js`),
        solid = solidOf(key),
        ask = [m, st(a, uic), st(b, uic), { date: '2026-12-29' }] as const,
        was = SR.route(...ask)!;
      assert(!was.laid, 'only once it is there');
      assert(await SR.shape(m, solid, ask[1], ask[2], ask[3]), key);
      const now = SR.route(...ask)!;
      assert(now.laid && now.points.length === now.dists.length && now.edges.length === now.points.length - 1, key);
      const line = Beside.last!;
      eq(now.dists, line.dists);
      eq(
        now.edges,
        line.segs.map((i) => was.edges[i]),
      );
      eq(
        now.steps.map((s) => [s.from, s.to]),
        was.steps.map((s) => [line.starts[s.from], line.starts[s.to]]),
      );
      eq([now.length, now.seconds, now.notice], [was.length, was.seconds, was.notice]);
      eq(now.points[0], was.points[0]);
      eq(now.points.at(-1), was.points.at(-1));
      eq(
        now.steps.map(({ from: _f, to: _t, ...s }) => s),
        was.steps.map(({ from: _f, to: _t, ...s }) => s),
      );
      now.steps.forEach((s, k) => {
        near(now.dists[s.from], was.dists[was.steps[k].from], 0.05);
        near(now.dists[s.to], was.dists[was.steps[k].to], 0.05);
        eq(now.points[s.from][2], was.points[was.steps[k].from][2], `${key}: step ${k} begins on its level`);
      });
      // no walk goes through a shop where the graph's did not
      const through = (r: StationRouteResult) =>
        r.points.filter((p) => solid.rooms.some((q) => q.level === p[2] && inRing([p[0], p[1]], q.ring, -0.3))).length;
      assert(through(now) <= through(was), `${key}: ${through(now)} points in shops, ${through(was)} before`);
      assert(!(await SR.shape(m, solid, ask[1], ask[2], ask[3])), 'asked once');
    }
    eq(
      beside.map((q) => !!q.load),
      [true, true, true],
    );
  },
);
await testAsync('a station the worker has let go of is loaded again', async () => {
  const m = loadStation('zurich.js'),
    solid = solidOf('zurich');
  await SR.shape(m, solid, st('3', '8503000'), st('9', '8503000'));
  for (const key of ['basel', 'winterthur', 'geneve', 'olten', 'bern']) {
    const other = loadStation(`${key}.js`),
      [p, q] = other.stops.filter((s) => s.ref);
    await SR.shape(other, solidOf(key), st(p.ref, p.uic), st(q.ref, q.uic));
  }
  const n = beside.length;
  assert(await SR.shape(m, solid, st('3', '8503000'), st('41', '8503000')));
  eq(
    beside.slice(n).map((q) => !!q.load),
    [false, true],
  );
});
await testAsync('asked for again while it is being worked out: one question, the same answer', async () => {
  const m = loadStation('olten.js'),
    walk = [m, solidOf('olten'), st('2', '8500218'), st('12', '8500218')] as const;
  await SR.shape(m, walk[1], st('4', '8500218'), st('12', '8500218'));
  const n = beside.length;
  eq(await Promise.all([SR.shape(...walk), SR.shape(...walk)]), [true, true]);
  eq(beside.length - n, 1);
  assert(SR.route(m, walk[2], walk[3])!.laid);
});
await testAsync('invalid worker drawings are rejected before caching and can be retried', async () => {
  const m = loadStation('olten.js'),
    solid = solidOf('olten'),
    a = st('7', '8500218'),
    b = st('1', '8500218'),
    opts = { date: '2026-12-28' },
    graph = SR.route(m, a, b, opts)!;
  const invalid: ((line: StationShape) => unknown)[] = [
    () => 'invalid',
    (line) => ({ ...line, starts: null }),
    (line) => ({ ...line, dists: line.dists.map((d, i) => (i ? d + 0.01 : d)) }),
    (line) => ({ ...line, starts: line.starts.slice(0, -1) }),
    (line) => ({ ...line, segs: [-1, ...line.segs.slice(1)] }),
    (line) => ({ ...line, dists: [0, -1, ...line.dists.slice(2)] }),
  ];
  try {
    for (const transform of invalid) {
      Beside.transform = transform;
      assert(!(await SR.shape(m, solid, a, b, opts)));
      eq(SR.route(m, a, b, opts), graph);
    }
  } finally {
    Beside.transform = undefined;
  }
  assert(await SR.shape(m, solid, a, b, opts));
  assert(SR.route(m, a, b, opts)!.laid);
});
await testAsync('without a worker, or when it fails, the line stays as it was', async () => {
  const m = loadStation('olten.js'),
    solid = solidOf('olten'),
    [a, b] = [st('7', '8500218'), st('1', '8500218')];
  await withGlobals({ Worker: undefined }, async () => {
    assert(!(await SR.shape(m, solid, a, b)) && !SR.route(m, a, b)!.laid);
  });
  const payload = walkSolid(solid);
  assert(payload.slabs.length > 0 && !('shell' in payload) && !('labels' in payload));
  eq(
    payload.walls.map((w: { kind: string }) => w.kind),
    solid.walls.map((w) => w.kind),
  );
  eq(
    payload.tracks.map((t: { z: number }) => t.z),
    solid.tracks.map((t) => t.z),
  );
  eq(await soon(Promise.resolve(true)), true);
});

await testAsync('the worker is released after one idle minute', async () => {
  const m = loadStation('olten.js');
  assert(await SR.shape(m, solidOf('olten'), st('7', '8500218'), st('1', '8500218')));
  const before = Beside.stops;
  mock.timers.tick(59_999);
  eq(Beside.stops, before);
  mock.timers.tick(1);
  eq(Beside.stops, before + 1);
});
mock.timers.reset();
finish('station_route');
