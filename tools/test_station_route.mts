// Tests for src/station-route.ts, src/station-layout.ts, and src/station-journey-route.ts.
// Covers fixture & synthetic graphs, closures, sectors, sectorTimes, why(), snapping, every real model in
// stations3d/, and all generated rail layouts. Pass --samples to also print sample routes per model.
import fs from 'node:fs';
import path from 'node:path';
import vm from 'node:vm';
import { StationRoute as SR } from '../src/station-route.ts';
import type {
  StationRouteClosedValue, StationRouteDate, StationRouteEndpoint, StationRoutePrefs,
  StationRouteResult, StationRouteSnap, StationRouteStepKind,
} from '../src/station-route.ts';
import { CLOCK } from '../src/now.ts';
import { loadRailLayout } from '../src/station-layout.ts';
import { stationJourneyRoute } from '../src/station-journey-route.ts';
import { stationLayoutFile } from '../scripts/build.mts';
import { ROOT, assert, eq, finish, group, loadStation, near, test, testAsync } from './test-util.mts';

const { INDOORLOC } = await import(new URL('../src/indoorloc.ts', import.meta.url).href);
const SHOW_SAMPLES = process.argv.includes('--samples');
const kinds = (r: StationRouteResult) => r.steps.map((s) => s.kind);
const texts = (r: StationRouteResult) => r.steps.map((s) => s.text);
const usesKind = (r: StationRouteResult, k: StationRouteStepKind) => r.steps.some((s) => s.kind === k);
const dump = (r: StationRouteResult | null) => (
  r ? r.steps.map((s) => `${s.kind}${s.dir ? ' ' + s.dir : ''}: ${s.text}`).join(' | ') : 'null'
);
const rect = (x0: number, y0: number, x1: number, y1: number): XY[] => [[x0, y0], [x1, y0], [x1, y1], [x0, y1]];
const pointNear = (r: StationRouteResult, x: number, y: number, tol = 1.5) => {
  const p = r.points[r.points.length - 1];
  return Math.hypot(p[0] - x, p[1] - y) <= tol;
};

const SLOPING = new WeakMap<StationModel, boolean>();
function slopingStreets(model: StationModel) {
  if (!SLOPING.has(model)) {
    const n = model.graph.nodes;
    SLOPING.set(model, model.graph.edges.some((e) => e.kind === 'walk' && e.outdoor && n[e.a][2] !== n[e.b][2]));
  }
  return SLOPING.get(model);
}

function inRing(p: XY, ring: XY[], tol = 0) {
  let inside = false, best = Infinity;
  for (let i = 0, j = ring.length - 1; i < ring.length; j = i++) {
    const a = ring[i], b = ring[j];
    if ((a[1] > p[1]) !== (b[1] > p[1]) && p[0] < ((b[0] - a[0]) * (p[1] - a[1])) / (b[1] - a[1]) + a[0]) inside = !inside;
    const dx = b[0] - a[0], dy = b[1] - a[1], l2 = dx * dx + dy * dy;
    const t = l2 ? Math.max(0, Math.min(1, ((p[0] - a[0]) * dx + (p[1] - a[1]) * dy) / l2)) : 0;
    best = Math.min(best, Math.hypot(p[0] - a[0] - t * dx, p[1] - a[1] - t * dy));
  }
  return inside || best <= tol;
}

function checkShape(model: StationModel | null, r: StationRouteResult | null, label = ''): asserts r is StationRouteResult {
  if (!r) throw new Error(`${label} expected route`);
  assert(Array.isArray(r.points) && r.points.length >= (model ? 1 : 2), `${label} too few points`);
  assert(Array.isArray(r.steps) && r.steps.length >= 1 && r.steps[0].from === 0, `${label} first step`);
  const last = r.steps[r.steps.length - 1];
  assert(
    last.kind === 'arrive' && last.to === r.points.length - 1 && (!model || last.to === last.from || last.len === 0),
    `${label} last step`,
  );
  for (let i = 1; i < r.steps.length; i++) assert(r.steps[i].from === r.steps[i - 1].to, `${label} steps ${i - 1}/${i} not consecutive`);
  for (const s of r.steps) {
    assert(typeof s.text === 'string' && s.text.length > 0 && s.text[0] === s.text[0].toUpperCase(), `${label} bad text "${s.text}"`);
    assert(s.level === r.points[s.from][2] && s.toLevel === r.points[s.to][2], `${label} step levels`);
    assert(['walk', 'stairs', 'escalator', 'ramp', 'elevator', 'arrive'].includes(s.kind), `${label} bad kind ${s.kind}`);
    if (s.kind === 'walk') assert(!/take the (ramp|stairs|lift|escalator)/i.test(s.text), `${label} walk text "${s.text}"`);
    if (model && s.kind !== 'arrive') assert(s.to > s.from, `${label} empty step`);
  }
  if (model) {
    for (let i = 0; i + 1 < r.steps.length; i++) {
      const s = r.steps[i];
      if (Math.round(s.level) !== Math.round(s.toLevel) && !slopingStreets(model)) assert(s.kind !== 'walk', `${label} walk changes level`);
    }
    for (const n of r.nodes) assert(n >= 0 && n < model.graph.nodes.length, `${label} bad node ${n}`);
  }
  near(r.steps.reduce((a, s) => a + s.len, 0), r.length, r.steps.length, `${label} step lengths`);
  near(r.steps.reduce((a, s) => a + s.seconds, 0), r.seconds, r.steps.length, `${label} step seconds`);
  assert(r.dists.length === r.points.length && r.edges.length === r.points.length - 1, `${label} dists/edges`);
}

type TestEdge = Omit<StationEdge, 'closed'> & { closed?: StationRouteClosedValue };
type TestLevel = Omit<StationLevel, 'name'> & { name?: string };
type TestLink = [a: number, b: number, kind?: StationEdgeKind, extra?: Partial<StationEdge>];
interface BareModel {
  origin: LngLat;
  levels: TestLevel[];
  stops: Omit<StationStop, 'nodes'>[];
  areas: StationArea[];
  graph: { nodes: XYL[]; edges: TestEdge[] };
}
interface TestModel extends BareModel, Omit<StationModel, keyof BareModel | 'built' | 'attribution' | 'notices'> {
  notices?: (StationNotice | string)[];
}

function mk(nodes: XYL[], links: TestLink[], more: Partial<TestModel> = {}): StationModel {
  const edges = links.map(([a, b, kind, extra]) => Object.assign({
    a, b, kind: kind || 'walk',
    len: kind === 'elevator' ? 0 : Math.round(Math.hypot(nodes[a][0] - nodes[b][0], nodes[a][1] - nodes[b][1]) * 100) / 100,
  }, extra || {}));
  return Object.assign<TestModel, Partial<TestModel>>({
    key: 'test', name: 'Test', origin: [7.44, 46.95], bbox: [-100, -100, 100, 100], uics: ['1'],
    levels: [
      { id: -2, z: -9.6, name: 'Lower hall' }, { id: -1, z: -4.8, name: 'Underpass' },
      { id: 0, z: 0, name: 'Platforms' }, { id: 1, z: 6, name: 'Overpass' },
    ],
    areas: [], tracks: [], connectors: [], shell: [], stops: [], sectors: [], entrances: [], pois: [],
    graph: { nodes, edges },
  }, more) as StationModel;
}

// ======================================================================
group('Fixture (stations3d/_fixture.js)');
const F = loadStation('_fixture.js', '_fixture');
const P1 = { stop: { uic: '0000001', ref: '1' } }, P3 = { stop: { uic: '0000001', ref: '3' } }, FENT = { entrance: 'Station square' };

test('entrance → platform 1: down to the underpass, through it, up the stairs', () => {
  const r = SR.route(F, FENT, P1);
  checkShape(F, r);
  eq(kinds(r), ['stairs', 'walk', 'stairs', 'arrive']);
  eq(r.steps.map((s) => s.dir), ['down', null, 'up', null]);
  eq(r.nodes, [0, 2, 3, 4, 5, 6, 10]);
  eq(r.steps[0].text, 'Take the stairs down to the underpass');
  eq(r.steps[1].text, 'Walk 40 m through the underpass');
  assert(/take the stairs up to platform 1$/i.test(r.steps[2].text), r.steps[2].text);
  eq(r.steps[3].text, 'Platform 1');
  assert(!r.relaxed);
});

test('platform 3 → platform 1 and back: same way, mirrored turns', () => {
  const a = SR.route(F, P3, P1), b = SR.route(F, P1, P3);
  checkShape(F, a);
  checkShape(F, b);
  eq(a.nodes, [7, 4, 5, 6, 10]);
  eq(b.nodes, [10, 6, 5, 4, 7]);
  eq(kinds(a), ['stairs', 'walk', 'stairs', 'arrive']);
  eq(a.steps[1].turn, 'right');
  eq(b.steps[1].turn, 'left');
  eq(a.length, b.length);
});

test('ref matching is forgiving: "Gleis 1", "1A-C", "1 ", bus "Kante A" / "a"', () => {
  for (const ref of ['Gleis 1', '1A-C', '1 ', 1]) assert(SR.route(F, FENT, { stop: { uic: '0000001', ref } })?.nodes.at(-1) === 10, `ref ${ref}`);
  for (const ref of ['Kante A', 'a', 'A']) {
    const r = SR.route(F, P3, { stop: { uic: '0000002', ref } });
    assert(r && r.nodes.at(-1) === 1, `ref ${ref}`);
    eq(r!.steps.at(-1)!.text, 'Bay A');
  }
  eq(SR.platformKey('7A-D'), '7');
  eq(SR.platformKey('Kante H'), 'H');
  eq(SR.platformKey('K1'), 'K1');
});

test('unknown endpoints → null; node / entrance endpoints work', () => {
  eq(SR.route(F, FENT, { stop: { uic: '0000001', ref: '99' } }), null);
  eq(SR.route(F, { entrance: 'Nowhere' }, P1), null);
  eq(SR.route(F, { node: 999 }, P1), null);
  const r = SR.route(F, { node: 0 }, { node: 1 });
  checkShape(F, r);
  eq(kinds(r), ['walk', 'arrive']);
  eq(r.steps[1].text, 'Bay A');
  const same = SR.route(F, { node: 5 }, { node: 5 });
  checkShape(F, same);
  eq(kinds(same), ['arrive']);
  eq(same.length, 0);
});

test('one-way escalator: taken up, never down; noEscalators uses lift', () => {
  const up = SR.route(F, { node: 14 }, { node: 18 });
  checkShape(F, up);
  eq(kinds(up), ['escalator', 'walk', 'arrive']);
  eq(up.steps[0].text, 'Take the escalator up to the overpass');
  const down = SR.route(F, { node: 18 }, { node: 14 });
  checkShape(F, down);
  assert(!usesKind(down, 'escalator'), dump(down));
  eq(down.nodes, [18, 17, 20, 19, 14]);
  eq(down.steps[1].text, 'Take the lift down to platform 1/2');
  const noEsc = SR.route(F, { node: 14 }, { node: 18 }, { noEscalators: true });
  checkShape(F, noEsc);
  assert(!usesKind(noEsc, 'escalator') && usesKind(noEsc, 'elevator') && !noEsc.relaxed, dump(noEsc));
});

test('stepFree, wheelchair, relaxation, and fewerStairs preferences', () => {
  const sf = SR.route(F, P3, P1, { stepFree: true });
  checkShape(F, sf);
  eq(kinds(sf).filter((x) => x !== 'walk'), ['elevator', 'ramp', 'arrive']);
  assert(!usesKind(sf, 'stairs') && !sf.relaxed && sf.seconds > SR.route(F, P3, P1)!.seconds, dump(sf));
  eq(sf.steps.find((x) => x.kind === 'elevator')!.text, 'Take the lift down to the underpass');
  assert(/ramp up to platform 1$/.test(sf.steps.find((x) => x.kind === 'ramp')!.text), dump(sf));

  const wc = SR.route(F, P3, P1, { wheelchair: true });
  checkShape(F, wc);
  assert(usesKind(wc, 'ramp') && !usesKind(wc, 'stairs'), dump(wc));
  eq(wc.relaxed, ['wheelchair']);
  assert(/wheelchair/.test(wc.notice!) && /steep/.test(wc.notice!), wc.notice);
  assert(wc.steps.find((s) => s.kind === 'ramp')!.warn === true);

  const rel = SR.route(F, FENT, P3, { stepFree: true });
  checkShape(F, rel);
  eq(rel.relaxed, ['stepFree']);
  eq(rel.steps.filter((s) => s.kind === 'stairs').length, 1);
  assert(usesKind(rel, 'elevator'), dump(rel));
  eq(rel.notice, 'No step-free way here: this route has stairs.');
  eq(SR.route(F, FENT, P1, { wheelchair: true })!.relaxed, ['wheelchair', 'stepFree']);

  assert(usesKind(SR.route(F, { node: 7 }, { node: 5 })!, 'stairs') && !usesKind(SR.route(F, { node: 7 }, { node: 5 })!, 'elevator'));
  const fewer = SR.route(F, { node: 7 }, { node: 5 }, { fewerStairs: true })!;
  assert(usesKind(fewer, 'elevator') && !usesKind(fewer, 'stairs'), dump(fewer));
  const only = SR.route(F, FENT, { node: 5 }, { fewerStairs: true })!;
  assert(usesKind(only, 'stairs') && !only.relaxed, dump(only));
  const farM = mk(
    [[0, 0, 0], [10, 0, -1], [300, 0, 0], [300, 0, -1], [310, 0, -1], [0, 0, -1]],
    [[0, 1, 'stairs'], [0, 2], [2, 3, 'elevator'], [3, 4], [4, 1]],
  );
  assert(usesKind(SR.route(farM, { node: 0 }, { node: 1 }, { fewerStairs: true })!, 'stairs'));
  const nearM = mk([[0, 0, 0], [10, 0, -1], [25, 0, 0], [25, 0, -1]], [[0, 1, 'stairs'], [0, 2], [2, 3, 'elevator'], [3, 1]]);
  assert(usesKind(SR.route(nearM, { node: 0 }, { node: 1 }, { fewerStairs: true })!, 'elevator'));
  assert(usesKind(SR.route(nearM, { node: 0 }, { node: 1 })!, 'stairs'));
});

test('wheelchair avoids wheelchair:false & steep inclines; disconnected & one-way → null', () => {
  const nodes: XYL[] = [[0, 0, 0], [20, 0, 0], [10, 8, 0], [10, -30, 0]];
  const m1 = mk(nodes, [[0, 1, 'walk', { wheelchair: false }], [0, 2], [2, 1], [0, 3], [3, 1]]);
  eq(SR.route(m1, { node: 0 }, { node: 1 })!.nodes, [0, 1]);
  const w1 = SR.route(m1, { node: 0 }, { node: 1 }, { wheelchair: true })!;
  eq(w1.nodes, [0, 2, 1]);
  assert(!w1.relaxed);
  const m2 = mk(nodes, [[0, 1, 'walk', { wheelchair: false }], [0, 2, 'walk', { incline: 0.12 }], [2, 1], [0, 3], [3, 1]]);
  const w2 = SR.route(m2, { node: 0 }, { node: 1 }, { wheelchair: true })!;
  eq(w2.nodes, [0, 3, 1]);
  assert(!w2.relaxed);
  eq(SR.route(m2, { node: 0 }, { node: 1 }, { stepFree: true })!.nodes, [0, 1]);

  eq(SR.route(mk([[0, 0, 0], [10, 0, 0], [50, 0, 0], [60, 0, 0]], [[0, 1], [2, 3]]), { node: 0 }, { node: 3 }), null);
  const m3 = mk([[0, 0, 0], [10, 0, 1]], [[0, 1, 'escalator', { oneway: true }]]);
  assert(SR.route(m3, { node: 0 }, { node: 1 }));
  eq(SR.route(m3, { node: 1 }, { node: 0 }), null);
  eq(SR.route(m3, { node: 1 }, { node: 0 }, { stepFree: true }), null);
});

test('free positions snap on right floor, route between free points, coords & heights', () => {
  const a = SR.resolve(F, { xy: [0, 7], level: -1 })[0];
  assert(a.edge != null);
  eq(a.point.map((v) => Math.round(v * 100) / 100), [0, 7, -1]);
  eq(SR.resolve(F, { xy: [0, -20], level: 0 })[0].point[2], 0);
  eq(SR.resolve(F, { xy: [-2, -14] })[0].point[2], 0);
  eq(SR.resolve(F, { xy: [-2, -14], level: -1 })[0].point[2], -1);
  eq(SR.resolve(F, { xy: [25, 0], level: -1 })[0].point[2], -1);
  assert(SR.resolve(F, { xy: [60, 0], level: -1 })[0].point[2] !== -1);
  eq(SR.resolve(F, { xy: [44, 0], level: 1 })[0].point, [44, 0, 1]);
  near(SR.resolve(F, { ll: SR.toLngLat(F, [0, 7]), level: -1 })[0].point[1], 7, 0.01);

  const r = SR.route(F, { xy: [0.5, -10], level: -1 }, { xy: [-0.5, 5], level: -1 });
  checkShape(F, r);
  eq(kinds(r), ['walk', 'arrive']);
  near(r.length, 15, 0.5);
  eq(r.nodes, [5]);
  near(SR.route(F, { xy: [0, 7], level: -1 }, { xy: [0, -10], level: -1 })!.length, 17, 0.5);
  const r3 = SR.route(F, { xy: [20, -13], level: 0 }, P1);
  checkShape(F, r3);
  eq(r3.points[0], [20, -14, 0]);
  eq(r3.steps.at(-1)!.text, 'Platform 1');

  const xy = SR.toLocal(F, SR.toLngLat(F, [123.4, -56.7]));
  near(xy[0], 123.4, 1e-6);
  near(xy[1], -56.7, 1e-6);
  eq(SR.toLocal(F, F.origin), [0, 0]);
  near(SR.toLngLat(F, [0, 110.54])[1], F.origin[1] + 0.001, 1e-9);
  eq([0, -1, -0.5, 1, 0.5].map((l) => SR.z(F, l)), [0, -5, -2.5, 6, 3]);
  eq(SR.levelName(F, -1), 'the underpass');
});

test('fragment merging, turn hints, no zig-zag, no pointless level change, lift & stairs timing', () => {
  const mFrag = mk(
    [[0, 0, 0], [6, 0, -0.5], [6, 3, -0.5], [0, 3, -1], [-40, 3, -1], [-2, 0, 0], [-40, 0, 0]],
    [[6, 5], [5, 0], [0, 1, 'stairs'], [1, 2], [2, 3, 'stairs'], [3, 4]],
  );
  const rf = SR.route(mFrag, { node: 6 }, { node: 4 });
  checkShape(mFrag, rf);
  eq(kinds(rf), ['walk', 'stairs', 'walk', 'arrive'], dump(rf));
  eq(rf.steps[1].text, 'Take the stairs down to the underpass');
  eq(kinds(SR.route(mFrag, { node: 5 }, { node: 4 })!), ['stairs', 'walk', 'arrive']);

  const mTurn = mk([[0, 0, 0], [40, 0, 0], [40, 40, 0], [15, 60, 0]], [[0, 1], [1, 2], [2, 3]]);
  const rt = SR.route(mTurn, { node: 0 }, { node: 3 });
  checkShape(mTurn, rt);
  eq(kinds(rt), ['walk', 'walk', 'walk', 'arrive']);
  eq(rt.steps.map((s) => s.turn || null), [null, 'left', 'bear-left', null]);
  eq(rt.steps[0].text, 'Walk 40 m');
  eq(rt.steps[1].text, 'Turn left and walk 40 m');
  eq(SR.route(mTurn, { node: 3 }, { node: 0 })!.steps.map((s) => s.turn || null), [null, 'bear-right', 'right', null]);
  eq(kinds(SR.route(mk([[0, 0, 0], [20, 2, 0], [40, 6, 0], [60, 12, 0]], [[0, 1], [1, 2], [2, 3]]), { node: 0 }, { node: 3 })!), ['walk', 'arrive']);

  const gn: XYL[] = [], gl: TestLink[] = [], id = (i: number, j: number) => i * 5 + j;
  for (let i = 0; i < 5; i++) for (let j = 0; j < 5; j++) gn.push([i * 10, j * 10, 0]);
  for (let i = 0; i < 5; i++) {
    for (let j = 0; j < 5; j++) {
      if (i < 4) gl.push([id(i, j), id(i + 1, j)]);
      if (j < 4) gl.push([id(i, j), id(i, j + 1)]);
    }
  }
  const rg = SR.route(mk(gn, gl), { node: id(0, 0) }, { node: id(4, 4) })!;
  let turns = 0;
  for (let k = 2; k < rg.points.length; k++) {
    const [a, b, c] = [rg.points[k - 2], rg.points[k - 1], rg.points[k]];
    if (Math.sign(b[0] - a[0]) !== Math.sign(c[0] - b[0]) || Math.sign(b[1] - a[1]) !== Math.sign(c[1] - b[1])) turns++;
  }
  eq(turns, 1, 'turns');
  near(rg.length, 80, 0.01);

  const mFlat = mk(
    [[0, 0, 0], [100, 0, 0], [0, 26, 0], [100, 26, 0], [5, 0, -1], [95, 0, -1]],
    [
      [0, 2, 'walk', { len: 2 }], [2, 3, 'walk', { len: 100 }], [3, 1, 'walk', { len: 2 }],
      [0, 4, 'stairs', { len: 5 }], [4, 5], [5, 1, 'stairs', { len: 5 }],
    ],
  );
  assert(!usesKind(SR.route(mFlat, { node: 0 }, { node: 1 })!, 'stairs'));

  const mLift = mk([[0, 0, -2], [0, 0, -1], [0, 0, 0], [10, 0, 0], [-10, 0, -2]], [[0, 1, 'elevator'], [1, 2, 'elevator'], [2, 3], [4, 0]]);
  const rl = SR.route(mLift, { node: 4 }, { node: 3 });
  checkShape(mLift, rl);
  eq(kinds(rl), ['walk', 'elevator', 'walk', 'arrive']);
  eq(rl.steps[1].text, 'Take the lift up to the platforms');
  near(rl.steps[1].seconds, SR.TIME.liftWait + 2 * SR.TIME.liftPerEdge + 9.6 / SR.TIME.liftSpeed, 1);
  eq(SR.pointAt(rl, 10)![2], 0);

  const mWalk = mk([[0, 0, 0], [100, 0, 0]], [[0, 1]]);
  near(SR.route(mWalk, { node: 0 }, { node: 1 })!.seconds, 100 / (4.7 / 3.6), 1);
  near(SR.route(mWalk, { node: 0 }, { node: 1 }, { walkKmh: 3 })!.seconds, 120, 1);
  const mSt = mk([[0, 0, 0], [8, 0, -1]], [[0, 1, 'stairs']]);
  const down = SR.route(mSt, { node: 0 }, { node: 1 })!.seconds, up = SR.route(mSt, { node: 1 }, { node: 0 })!.seconds;
  assert(up > down && up >= 12 && up <= 20 && down >= 8 && down <= 15);
  near(SR.route(mk([[0, 0, 0], [8.16, 0, -1]], [[0, 1, 'stairs']]), { node: 1 }, { node: 0 })!.seconds, 4.8 / 0.34, 1);
  near(
    SR.route(mk([[0, 0, 0], [30, 0, -1]], [[0, 1, 'stairs']]), { node: 1 }, { node: 0 })!.seconds,
    4.8 / 0.34 + (30 - 4.8 * 1.7) / (4.7 / 3.6),
    1,
  );
  const mLand = mk(
    [[0, 0, 0], [5, 0, -0.5], [5, 3, -0.5], [0, 3, -1], [0, 40, 0], [40, 40, 0], [40, 3, -1]],
    [[0, 1, 'stairs'], [1, 2], [2, 3, 'stairs'], [0, 4], [4, 5], [5, 6, 'stairs', { len: 8 }], [6, 3]],
  );
  const rLand = SR.route(mLand, { node: 0 }, { node: 3 }, { stepFree: true })!;
  eq(rLand.nodes, [0, 1, 2, 3]);
  eq(rLand.relaxed, ['stepFree']);
  eq(kinds(rLand), ['stairs', 'arrive']);
});

test('pointAt and snap agree and stay monotonic across overlapping floors & lifts', () => {
  const r = SR.route(F, FENT, P1)!;
  eq(SR.pointAt(r, 0), r.points[0]);
  eq(SR.pointAt(r, 1e9), r.points.at(-1));
  const total = r.dists.at(-1)!;
  for (let m = 0; m <= total; m += total / 37) {
    const p = SR.pointAt(r, m)!, s = SR.snap(F, r, p, p[2])!;
    near(s.along, m, 0.05);
    near(s.along + s.remaining, total, 0.01);
    assert(s.step >= 0 && s.step < r.steps.length - 1 && s.index >= r.steps[s.step].from && s.index < r.steps[s.step].to);
  }
  const sll = SR.snap(F, r, { ll: SR.toLngLat(F, [3, 0]) }, -1)!;
  near(sll.dist, 3, 0.01);
  eq(sll.point[2], -1);

  const runNoisy = (model: StationModel, route: StationRouteResult, stepM: number, noise: number, seed: number) => {
    let rng = seed, prev: StationRouteSnap | null = null, worst = 0, wrong = 0;
    const rand = () => (rng = (rng * 16807) % 2147483647) / 2147483647 - 0.5;
    const len = route.dists.at(-1)!;
    for (let m = 0; m <= len; m += stepM) {
      const p = SR.pointAt(route, m)!;
      const s: StationRouteSnap = SR.snap(model, route, [p[0] + noise * rand(), p[1] + noise * rand()], prev)!;
      if (prev) worst = Math.min(worst, s.along - prev.along);
      if (Math.abs(s.point[2] - p[2]) > 0.5) wrong++;
      prev = s;
    }
    return { prev: prev!, worst, wrong, len };
  };
  const mOv = mk([[0, 0, 0], [60, 0, 0], [70, 0, -1], [70, -1, -1], [0, -1, -1]], [[0, 1], [1, 2, 'stairs'], [2, 3], [3, 4]]);
  const rOv = SR.route(mOv, { node: 0 }, { node: 4 });
  checkShape(mOv, rOv);
  const o1 = runNoisy(mOv, rOv, 1.5, 3, 7);
  assert(o1.worst > -4);
  eq(o1.wrong, 0);
  near(o1.prev.along, o1.len, 4);
  near(SR.snap(mOv, rOv, [30, -0.5], -1)!.along, rOv.dists[2] + 1 + 40, 1);
  near(SR.snap(mOv, rOv, [30, -0.5], 0)!.along, 30, 1);
  assert(runNoisy(F, SR.route(F, P3, P1, { stepFree: true })!, 1, 2, 7).worst > -4);

  const mLiftOv = mk(
    [[0, 0, -1], [40, 0, -1], [40, 0, 2], [0, 1, 2]],
    [[0, 1], [1, 2, 'elevator'], [2, 3]],
    { levels: [{ id: -1, z: -5 }, { id: 0, z: 0 }, { id: 2, z: 10 }] },
  );
  const o2 = runNoisy(mLiftOv, SR.route(mLiftOv, { node: 0 }, { node: 3 })!, 1.5, 3, 3);
  assert(o2.wrong <= 3 && o2.worst > -4 && o2.prev.progress! >= o2.prev.along);
  near(o2.prev.along, o2.len, 4);
});

// ======================================================================
group('Round-2 synthetic stations: naming, sloping streets, closures, sectors, whole platforms');
function twoLevel(opts: { terraceZ?: number; edit?: (m: TestModel) => void } = {}): StationModel {
  const nodes: XYL[] = [
    [-60, -40, 0], [0, -40, 0], [60, -40, 0], [0, -25, 0], [0, -18, 0],
    [0, -10, -1], [0, 0, -1], [0, 10, -1], [10, 20, 0],
    [-60, 20, 0], [-20, 20, 0], [40, 20, 0], [70, 20, 0], [-20, 20, -1], [-20, 10, -1],
    [100, -40, 0.5], [140, -40, 1], [140, -30, 1], [120, -45, 0], [120, -45, 1],
  ];
  const S = { outdoor: true, name: 'Bahnhofstrasse' }, SC = { outdoor: true, name: 'Schanzenstrasse' };
  const m = mk(nodes, [
    [0, 1, 'walk', S], [1, 2, 'walk', S], [1, 3, 'walk', { outdoor: true }], [3, 4, 'walk', { outdoor: true }],
    [4, 5, 'stairs'], [5, 6], [6, 7], [7, 8, 'stairs'], [9, 10], [10, 8], [8, 11], [11, 12],
    [7, 14], [14, 13], [13, 10, 'elevator'],
    [2, 15, 'walk', SC], [15, 16, 'walk', SC], [16, 17, 'walk', { outdoor: true }],
    [2, 18, 'walk', { outdoor: true }], [18, 19, 'elevator'], [19, 17, 'walk', { outdoor: true, name: 'Schanzenweg' }],
  ], {
    key: 'twolevel', name: 'Teststadt', bbox: [-100, -60, 160, 40], uics: ['1', '2'],
    levels: [{ id: -1, z: -5, name: 'Lower level' }, { id: 0, z: 0, name: 'Platforms' }, { id: 1, z: opts.terraceZ || 6, name: 'Terrace level' }],
    areas: [
      { level: 0, kind: 'plaza', ring: rect(-30, -35, 30, -15), name: 'Bahnhofplatz' },
      { level: 0, kind: 'platform', ring: rect(-80, 15, 80, 25), refs: ['7', '8'] },
      { level: -1, kind: 'floor', ring: rect(-25, -12, 5, 22), name: 'Main underpass' },
      { level: 1, kind: 'plaza', ring: rect(130, -35, 150, -20), name: 'Upper terrace' },
    ],
    connectors: [
      { kind: 'stairs', line: [[0, -18, 0], [0, -10, -1]], width: 4 },
      { kind: 'stairs', line: [[0, 10, -1], [10, 20, 0]], width: 2.4 },
      { kind: 'elevator', xy: [-20, 20], levels: [-1, 0] },
      { kind: 'elevator', xy: [120, -45], levels: [0, 1] },
    ],
    stops: [
      { uic: '1', ref: '7', mode: 'train', name: 'Teststadt', level: 0, xy: [10, 22], node: 8 },
      { uic: '1', ref: '8', mode: 'train', name: 'Teststadt', level: 0, xy: [10, 18], node: 8 },
      { uic: '2', ref: 'A', mode: 'bus', name: 'Teststadt, Bahnhof', level: 0, xy: [60, -42], node: 2 },
      { uic: '2', ref: 'K1', mode: 'bus', name: 'Teststadt, Bahnhof', level: 0, xy: [-60, -42], node: 0 },
    ],
    sectors: [-60, -20, 20, 60].map((x, i) => ({ ref: '7', name: 'ABCD'[i], xy: [x, 22] as XY })),
    entrances: [{ name: 'Bahnhofplatz', level: 0, xy: [0, -25], node: 3 }],
  }) as unknown as TestModel;
  opts.edit?.(m);
  return m as StationModel;
}
const M = twoLevel(), T7 = { stop: { uic: '1', ref: '7' } }, T8 = { stop: { uic: '1', ref: '8' } };
const BUS = { stop: { uic: '2', ref: 'A' } }, ENT = { entrance: 'Bahnhofplatz' };

test('naming by destination area/street/level & sloping streets', () => {
  const r1 = SR.route(M, ENT, T7);
  checkShape(null, r1);
  eq(kinds(r1), ['stairs', 'walk', 'stairs', 'arrive']);
  eq(r1.steps[0].text, 'Take the stairs down to the main underpass');
  eq(r1.steps[1].text, 'Walk 20 m through the main underpass');
  assert(/take the stairs up to platform 7$/i.test(r1.steps[2].text));
  eq(r1.steps[3].text, 'Platform 7');

  const rUp = SR.route(M, { node: 6 }, ENT);
  checkShape(null, rUp);
  eq(rUp.steps.find((s) => s.kind === 'stairs')!.text, 'Take the stairs up to Bahnhofplatz');
  assert(!texts(rUp).some((t) => /platforms/i.test(t)));

  const rBus = SR.route(M, BUS, ENT);
  checkShape(null, rBus);
  eq(rBus.steps[0].text, 'Walk 60 m along Bahnhofstrasse');
  assert(/^Turn right and walk 20 m across Bahnhofplatz$/.test(rBus.steps[1].text));

  const rUnder = SR.route(M, { node: 5 }, { node: 13 });
  checkShape(null, rUnder);
  eq(rUnder.steps[0].text, 'Walk 20 m through the main underpass');
  eq(rUnder.steps[1].text, 'Turn left and walk 30 m');
  eq(rUnder.steps[1].place, 'the main underpass');

  const steep = twoLevel({ terraceZ: 8 });
  const rSteep = SR.route(steep, BUS, { node: 17 }, { wheelchair: true });
  checkShape(null, rSteep);
  assert(usesKind(rSteep, 'elevator') && !rSteep.relaxed);
  eq(rSteep.steps.find((s) => s.kind === 'elevator')!.text, 'Take the lift up to Schanzenweg');
  const rNoName = SR.route(
    twoLevel({ terraceZ: 8, edit: (m) => { delete m.graph.edges[20].name; } }),
    BUS, { node: 17 }, { wheelchair: true },
  )!;
  eq(rNoName.steps.find((s) => s.kind === 'elevator')!.text, 'Take the lift up to the terrace level');

  const rSlope = SR.route(M, BUS, { node: 17 });
  checkShape(null, rSlope);
  assert(rSlope.steps.every((s) => s.kind === 'walk' || s.kind === 'arrive'));
  eq(rSlope.steps[0].text, 'Walk 90 m along Schanzenstrasse');
  const rDown = SR.route(M, { node: 17 }, BUS)!;
  assert(rSlope.seconds > rDown.seconds && rSlope.seconds > 90 / (4.7 / 3.6));
  const gentle = SR.route(M, BUS, { node: 17 }, { wheelchair: true })!;
  assert(!usesKind(gentle, 'elevator') && !gentle.relaxed);
});

test('closures by date, indoorloc Swiss clock, notices, closed connectors/edges/stops/areas/entrances', () => {
  const c = { closed: { from: '2026-12-01', until: '2026-12-14' } };
  eq([SR.isClosed({ closed: true }), SR.isClosed({}), SR.isClosed({ closed: false }), SR.isClosed(true)], [true, false, false, true]);
  eq(['2026-11-30', '2026-12-01', '2026-12-13', '2026-12-14'].map((d) => SR.isClosed(c, d)), [false, true, true, false]);
  eq([
    SR.isClosed({ closed: { from: '2026-12-01' } }, '2030-01-01'),
    SR.isClosed({ closed: { until: '2026-12-01' } }, '2020-01-01'),
    SR.isClosed({ closed: { until: '2026-12-01' } }, '2026-12-01'),
    SR.isClosed(c, new Date(2026, 11, 5)),
    SR.isClosed(c.closed, '2026-12-05'),
  ], [true, true, false, true, true]);
  try {
    const dc = { from: '2026-12-01', until: '2026-12-02' };
    CLOCK.start(Date.UTC(2026, 10, 30, 23, 30));
    eq([INDOORLOC.isClosed(dc), SR.isClosed(dc)], [true, true]);
    CLOCK.start(Date.UTC(2026, 11, 1, 23, 30));
    eq([INDOORLOC.isClosed(dc), SR.isClosed(dc)], [false, false]);
  } finally {
    CLOCK.stop();
  }

  const mn = twoLevel({
    edit: (x) => {
      x.notices = ['Lifts are checked every Monday', { text: 'Works on platform 7', from: '2026-12-01', until: '2026-12-14' }];
    },
  });
  eq(SR.notices(mn, '2026-11-30').map((n) => n.text), ['Lifts are checked every Monday']);
  eq(SR.notices(mn, '2026-12-01').map((n) => n.text), ['Lifts are checked every Monday', 'Works on platform 7']);
  eq(SR.notices(mn, '2026-12-14').length, 1);
  eq(SR.notices(M, '2026-12-01'), []);

  const stClosed = { from: '2026-12-01', until: '2026-12-14', note: 'The stairs to platform 7 are closed for works.' };
  const mc = twoLevel({ edit: (x) => { x.connectors[1].closed = stClosed; } });
  const at = (d: StationRouteDate) => SR.route(mc, { node: 6 }, T7, { date: d })!;
  const before = at('2026-11-30'), first = at('2026-12-01'), last = at('2026-12-13'), after = at('2026-12-14');
  for (const r of [before, first, last, after]) checkShape(null, r);
  assert(usesKind(before, 'stairs') && !before.closed && !before.notice);
  for (const r of [first, last]) {
    assert(!usesKind(r, 'stairs') && usesKind(r, 'elevator') && !r.incomplete && r.notice!.includes(stClosed.note));
    eq(r.closed!.map((x) => [x.what, x.kind, x.note, x.until]), [['connector', 'stairs', stClosed.note, '2026-12-14']]);
  }
  assert(usesKind(after, 'stairs') && !after.closed);
  eq(at('2026-11-30').nodes, before.nodes);
  eq(at('2026-12-05').nodes, first.nodes);
  assert(usesKind(SR.route(mc, { node: 6 }, T7, { date: new Date(2026, 11, 5) })!, 'elevator'));

  const re = SR.route(
    twoLevel({ edit: (x) => { x.graph.edges[14].closed = true; } }),
    T7, { node: 6 }, { stepFree: true, date: '2026-11-21' },
  );
  checkShape(null, re);
  assert(!usesKind(re, 'elevator') && re.relaxed?.includes('stepFree') && /the lift on the way is closed/i.test(re.notice!));
  eq(re.closed![0].what, 'edge');

  const ms = twoLevel({
    edit: (x) => { x.stops[0].closed = { from: '2026-12-01', until: '2026-12-14', note: 'Platform 7: no trains, use platform 8.' }; },
  });
  const rs = SR.route(ms, ENT, T7, { date: '2026-12-02' });
  checkShape(null, rs);
  eq(rs.nodes.at(-1), 8);
  assert(!rs.incomplete && rs.notice!.includes('use platform 8'));
  eq([rs.closed![0].what, rs.closed![0].ref], ['stop', '7']);
  eq(SR.why(ms, ENT, T7, { date: '2026-12-02' }), null);
  assert(!SR.route(ms, ENT, T7, { date: '2026-12-20' })!.closed);

  const ma = twoLevel({ edit: (x) => { x.areas[1].closed = { until: '2026-12-14', note: 'Platform 7/8 is closed.' }; } });
  const ra = SR.route(ma, ENT, T7, { date: '2026-12-02' });
  checkShape(null, ra);
  assert(ra.incomplete && ra.toDist > 5 && /closed/.test(ra.notice!) && /as close as it can/.test(ra.notice!));
  eq(ra.steps.at(-1)!.text, 'As close as the route can get');
  eq(SR.why(ma, ENT, T7, { date: '2026-12-02' }), 'closed');
  eq(SR.why(ma, ENT, T7, { date: '2026-12-14' }), null);

  const maOut = twoLevel({ edit: (x) => { x.areas[1].closed = { note: 'Platform 7/8 is closed.' }; } });
  const rOut = SR.route(maOut, T7, ENT);
  checkShape(null, rOut);
  assert(rOut.length > 20 && rOut.throughClosed && !rOut.incomplete && /through the closed part/.test(rOut.notice!));
  eq(SR.why(maOut, T7, ENT), 'closed');

  const rEnt = SR.route(twoLevel({ edit: (x) => { x.entrances[0].closed = { note: 'Entrance Bahnhofplatz is closed tonight.' }; } }), ENT, BUS);
  checkShape(null, rEnt);
  eq(rEnt.closed![0].what, 'entrance');
  assert(rEnt.notice!.includes('closed tonight'));
});

test('sectors, sectorTimes, why(), platform keys, same platform, far snapping', () => {
  for (const ref of ['7B', '7 B', 'Gleis 7B', '7 Sektor B']) {
    const r = SR.route(M, ENT, { stop: { uic: '1', ref } });
    checkShape(null, r, ref);
    assert(pointNear(r, -20, 20));
    eq(r.steps.at(-1)!.text, 'Platform 7, sector B');
    eq(r.toSectors, ['B']);
    eq(r.steps.at(-1)!.sector, 'B');
  }
  const rad = SR.route(M, ENT, { stop: { uic: '1', ref: '7A-D' } })!;
  assert(pointNear(rad, 0, 20));
  eq(rad.steps.at(-1)!.text, 'Platform 7, sectors A–D');
  eq(rad.steps.at(-1)!.sector, 'A–D');
  const rbc = SR.route(M, ENT, { stop: { uic: '1', ref: '7BC' } })!;
  assert(pointNear(rbc, 0, 20));
  eq(rbc.toSectors, ['B', 'C']);
  const rz = SR.route(M, ENT, { stop: { uic: '1', ref: '7X' } })!;
  eq(rz.nodes.at(-1), 8);
  eq(rz.steps.at(-1)!.text, 'Platform 7');
  eq(SR.resolve(M, { stop: { uic: '2', ref: 'K1' } })[0].node, 0);
  assert(/along platform 7 to sector A$/.test(SR.route(M, ENT, { stop: { uic: '1', ref: '7A' } })!.steps.at(-2)!.text));

  const sectorTargets: [StationRouteEndpoint, StationRoutePrefs][] = [
    [ENT, {}], [ENT, { stepFree: true }], [BUS, {}], [{ node: 13 }, { wheelchair: true }], [{ node: 17 }, {}],
  ];
  for (const [to, prefs] of sectorTargets) {
    const st = SR.sectorTimes(M, T7, to, prefs)!;
    assert(st && st.sectors.length === 4);
    st.sectors.forEach((s) => {
      const b = SR.route(M, { stop: { uic: '1', ref: '7' + s.name } }, to, prefs)!;
      near(s.seconds, b.seconds, 1);
      near(s.length, b.length, 1);
      eq(s.via, b.steps.find((x) => !['walk', 'arrive'].includes(x.kind))?.kind ?? null);
    });
    const secs = st.sectors.map((s) => s.seconds);
    eq(st.spreadSeconds, Math.max(...secs) - Math.min(...secs));
  }
  const st0 = SR.sectorTimes(M, T7, ENT, {})!;
  eq(st0.sectors.map((s) => s.name), ['A', 'B', 'C', 'D']);
  eq(st0.best, 'C');
  const stSf = SR.sectorTimes(M, T7, ENT, { stepFree: true })!;
  eq(stSf.best, 'B');
  eq(stSf.sectors.find((s) => s.name === 'B')!.via, 'elevator');
  eq(SR.sectorTimes(M, T8, ENT, {}), null);
  eq(SR.sectorTimes(M, { node: 8 }, ENT, {}), null);
  eq(SR.sectorTimes(F, P1, FENT, {})!.sectors.length, 3);

  eq(SR.why(M, { stop: { uic: '1', ref: '99' } }, T7), 'unknown-stop');
  eq(SR.why(M, { entrance: 'Nowhere' }, T7), 'unknown-entrance');
  eq(SR.why(M, { node: 999 }, T7), 'unknown-node');
  eq(SR.why(M, ENT, T7), null);
  const cut = twoLevel({ edit: (m) => { m.graph.edges.splice(4, 1); } });
  eq(SR.route(cut, ENT, T7), null);
  eq(SR.why(cut, ENT, T7), 'not-connected');

  eq(SR.resolve(F, { stop: { uic: '0000001', ref: '11' } }), []);
  eq(SR.resolve(F, { stop: { uic: '0000001', ref: '31' } }), []);
  eq(SR.route(F, FENT, { stop: { uic: '0000001', ref: '11' } }), null);
  assert(!SR.resolve(F, { stop: { uic: '0000001', ref: '11' }, ll: SR.toLngLat(F, [-30, 14]) })[0].stop);
  eq(SR.resolve(M, { stop: { uic: '2', ref: 'K' } })[0].stop!.ref, 'K1');
  eq(SR.resolve(M, { stop: { uic: '1', ref: '7A-D' } })[0].stop!.ref, '7');

  const same = SR.route(M, T7, T7)!;
  eq([same.points.length, same.length, same.same, same.steps.length, same.steps[0].text], [2, 0, true, 1, 'Stay on platform 7']);
  eq(same.dists, [0, 0]);
  eq(SR.route(M, T7, T8)!.steps[0].text, 'Platform 8 is across the same platform');
  eq(SR.route(M, BUS, BUS)!.steps[0].text, 'Stay at bay A');
  const walkSame = SR.route(M, { stop: { uic: '1', ref: '7A' } }, { stop: { uic: '1', ref: '7D' } })!;
  assert(!walkSame.same && walkSame.length > 100);

  const keyCases: Record<string, string> = {
    Steg: 'STEG', 'Steg 3': '3', 'Gleis 7': '7', 'Gl. 12': '12', GL12: '12', '7A-D': '7', '12 Sektor B': '12',
    'Kante H': 'H', K1: 'K1', 'K 1': 'K1', '–': '', '': '', Kante: 'KANTE', 'Platform 9': '9', 'voie 3': '3', 7: '7', 'Perron 2': '2',
  };
  for (const [k, v] of Object.entries(keyCases)) eq(SR.platformKey(k), v);
  eq(SR.platformKey(null), '');

  const farLL = SR.toLngLat(M, [30, 900]);
  for (const level of [undefined, -1, 0]) {
    const r = SR.route(M, { ll: farLL, level }, T7);
    checkShape(null, r);
    const e = M.graph.edges[SR.resolve(M, { ll: farLL, level })[0].edge!];
    eq(r.points[0][2], 0);
    assert(e.outdoor && e.kind === 'walk' && r.points[0][1] < 0 && r.fromDist > 900);
    eq(r.toDist, 0);
  }
  near(SR.route(M, { xy: [5, -25] }, T7)!.fromDist, 5, 0.01);
  const u = SR.resolve(M, { xy: [3, 2], level: -1 })[0];
  eq(u.point[2], -1);
  near(u.dist, 3, 0.01);
});

test('whole-platform start & destination agree with sectorTimes', () => {
  const twoPlatforms = (edit?: (m: TestModel) => void) => {
    const nodes: XYL[] = [
      ...[-100, -80, -40, 0, 40, 80, 100].map((x): XYL => [x, 20, 0]),
      ...[-100, -80, -40, 0, 40, 80, 100].map((x): XYL => [x, 60, 0]),
      [-80, 30, 1], [-80, 50, 1], [80, 30, -1], [80, 50, -1],
    ];
    const links: TestLink[] = [
      ...[0, 1, 2, 3, 4, 5].flatMap((i): TestLink[] => [[i, i + 1], [7 + i, 8 + i]]),
      [1, 14, 'stairs'], [14, 15], [15, 8, 'stairs'], [5, 16, 'stairs'], [16, 17], [17, 12, 'stairs'],
    ];
    const m = mk(nodes, links, {
      key: 'two', name: 'Zweigleis', bbox: [-110, 0, 110, 70],
      levels: [{ id: -1, z: -4, name: 'Underpass' }, { id: 0, z: 0, name: 'Platforms' }, { id: 1, z: 7, name: 'Welle' }],
      areas: [
        { level: 0, kind: 'platform', ring: rect(-105, 15, 105, 25), refs: ['7', '8'] },
        { level: 0, kind: 'platform', ring: rect(-105, 55, 105, 65), refs: ['12', '13'] },
        { level: 1, kind: 'floor', ring: rect(-85, 25, -75, 55), name: 'Welle' },
        { level: -1, kind: 'floor', ring: rect(75, 25, 85, 55), name: 'Underpass' },
      ],
      stops: [
        { uic: '1', ref: '7', mode: 'train', name: 'Zweigleis', level: 0, xy: [-90, 22], node: 1 },
        { uic: '1', ref: '8', mode: 'train', name: 'Zweigleis', level: 0, xy: [-90, 18], node: 1 },
        { uic: '1', ref: '12', mode: 'train', name: 'Zweigleis', level: 0, xy: [-90, 62], node: 8 },
      ],
      sectors: [-80, -30, 30, 80].map((x, i) => ({ ref: '7', name: 'ABCD'[i], xy: [x, 22] as XY })),
    }) as unknown as TestModel;
    edit?.(m);
    return m as StationModel;
  };
  const TP = twoPlatforms(), P7 = { stop: { uic: '1', ref: '7' } }, P12 = { stop: { uic: '1', ref: '12' } };
  const r = SR.route(TP, P7, P12);
  checkShape(null, r);
  eq(r.nodes, [5, 16, 17, 12]);
  eq(r.fromAssumed, { xy: [80, 20], sector: 'D', text: 'from the stairs at sector D' });
  eq(r.toAssumed, { xy: [80, 60], text: 'to the stairs' });
  eq(r.steps.at(-1)!.text, 'Platform 12');
  assert(r.seconds < SR.route(TP, { node: 1 }, { node: 8 })!.seconds);
  for (const ep of [{ stop: { uic: '1', ref: '7A' } }, { stop: { uic: '1', ref: '7', sector: 'A' } }]) {
    const ra = SR.route(TP, ep, P12);
    checkShape(null, ra);
    assert(ra.nodes.includes(14) && !ra.nodes.includes(16) && !ra.fromAssumed);
    eq(ra.fromSectors, ['A']);
  }
  assert(SR.route(TP, { stop: { uic: '1', ref: '7', sector: 'D' } }, P12)!.nodes.includes(16));
  eq(SR.route(TP, { node: 16 }, P12)!.nodes, [16, 17, 12]);
  eq(SR.route(TP, { node: 14 }, P12)!.nodes, [14, 15, 8]);
  eq(SR.route(TP, { xy: [20, 21], level: 0 }, P12)!.points[0], [20, 20, 0]);
  for (const prefs of [{}, { fewerStairs: true }]) {
    const st = SR.sectorTimes(TP, P7, P12, prefs)!, rr = SR.route(TP, P7, P12, prefs)!;
    eq(rr.fromAssumed!.sector, st.best);
    assert(rr.seconds <= Math.min(...st.sectors.map((s) => s.seconds)) + 1);
  }
  const closedU = twoPlatforms((m) => { m.graph.edges.find((e) => e.a === 16 && e.b === 17)!.closed = true; });
  eq(SR.route(closedU, P7, P12)!.fromAssumed!.sector, 'A');
  eq(SR.sectorTimes(closedU, P7, P12, {})!.best, 'A');
  let prev: StationRouteSnap | null = null;
  for (let d = 0; d <= r.dists.at(-1)!; d += 1) {
    const s: StationRouteSnap = SR.snap(TP, r, SR.pointAt(r, d)!, prev)!;
    near(s.along, d, 0.6);
    prev = s;
  }
  eq(SR.route(TP, P7, { stop: { uic: '1', ref: '8' } })!.steps[0].text, 'Platform 8 is across the same platform');
  eq(SR.route(M, BUS, ENT)!.nodes[0], 2);
});

// ======================================================================
group('Zürich HB SZU & Bern checks');
test('Zürich HB: SZU island has three ShopVille accesses, two west lifts, and connects to every SBB track', () => {
  const m = loadStation('zurich.js', 'zurich');
  for (const f of ['index.js', 'zurich.solid.js']) vm.runInThisContext(fs.readFileSync(path.join(ROOT, 'stations3d', f), 'utf8'));
  eq(window.STATION3D_INDEX['8503088'], 'zurich');
  const solid = window.STATION3D_SOLID!.zurich, { nodes, edges } = m.graph;
  const szu = m.stops.filter((s) => s.uic === '8503088');
  eq(szu.map((s) => s.ref).sort(), ['21', '22']);
  const floor = szu[0].level, shop = m.levels.find((l) => l.name === 'ShopVille')!.id, z = SR.z(m, floor);
  assert(szu.every((s) => s.level === floor && !s.closed) && z < SR.z(m, shop) && z > SR.z(m, m.stops.find((s) => s.ref === '43')!.level));
  const depth = solid.trackBedDepths![floor];
  near(depth - 0.15, 0.55, 0.001);
  for (const s of szu) {
    assert(solid.labels.some((l) => l.kind === 'platform' && l.text === s.ref && l.z === z));
    const track = m.tracks.find((t) => t.level === floor && t.ref === s.ref)!;
    assert(solid.tracks.some((t) => Math.abs(t.z - (z - depth)) < 0.001 && JSON.stringify(t.line) === JSON.stringify(track.line)));
  }
  const accesses = edges.filter((e) => (
    (nodes[e.a][2] === floor && nodes[e.b][2] === shop) || (nodes[e.a][2] === shop && nodes[e.b][2] === floor)
  ));
  eq(accesses.filter((e) => e.kind === 'elevator').length, 2);
  for (const name of ['Sihl', 'Mitte', 'Limmat']) {
    const bank = accesses.filter((e) => e.name === 'Aufgang ' + name);
    for (const level of [floor, shop]) assert(solid.labels.some((l) => l.text === 'Aufgang ' + name && l.z === SR.z(m, level)));
    const stairs = bank.filter((e) => e.kind === 'stairs'), esc = bank.filter((e) => e.kind === 'escalator');
    eq(stairs.length, 1, name);
    assert(esc.every((e) => e.oneway && !e.closed));
    eq(esc.map((e) => nodes[e.a][2]).sort(), (name === 'Mitte' ? [floor] : [floor, shop]).sort(), name);
    for (const e of bank) for (const end of [e.a, e.b]) assert(edges.some((w) => w.kind === 'walk' && (w.a === end || w.b === end)));
    const { a, b } = stairs[0];
    const climb = (date: string) => SR.route(m, { node: a }, { node: b }, { noEscalators: true, date })!;
    if (name === 'Sihl' && m.built < '2026-12-23') assert(!climb('2026-12-22').edges.includes(edges.indexOf(stairs[0])));
    assert(climb('2026-12-23').edges.includes(edges.indexOf(stairs[0])));
  }
  const sbb = m.stops.filter((s) => s.uic === '8503000' && s.mode === 'train');
  assert(sbb.length > 0);
  for (const ref of ['21', '22']) {
    for (const stop of sbb) {
      const from = { stop: { uic: '8503088', ref } }, to = { stop: { uic: stop.uic, ref: stop.ref } };
      for (const [a, b] of [[from, to], [to, from]]) {
        for (const stepFree of [false, true]) {
          const r = SR.route(m, a, b, { stepFree, date: '2026-12-13' });
          checkShape(m, r, `${a.stop.ref}→${b.stop.ref}`);
          assert(!r.relaxed && !r.incomplete);
          if (stepFree) assert(usesKind(r, 'elevator') && !usesKind(r, 'stairs') && !usesKind(r, 'escalator'));
        }
      }
    }
  }
});

test('Bern: endpoints, sectorTimes, whole-platform agreement, from Zürich street entry', () => {
  const B = loadStation('bern.js', 'bern');
  const find = (mode: string | null, ref: string) => (
    B.stops.find((s) => (!mode || s.mode === mode) && SR.platformKey(s.ref) === SR.platformKey(ref)) || null
  );
  const ep = (s: StationStop | null) => (s ? { stop: { uic: s.uic, ref: s.ref } } : null);
  for (const s of [
    find('train', '7'), find('tram', 'B'), find('train', '3'), find(null, '22'),
    find('bus', 'T'), find('train', '12'), find('train', '13'), find('train', '4'),
  ]) assert(s);
  const p7 = ep(find('train', '7'))!;
  for (const to of [ep(find(null, '23'))!, ep(find('bus', 'R'))!]) {
    for (const prefs of [{}, { stepFree: true }]) {
      const st = SR.sectorTimes(B, p7, to, prefs);
      if (!st) continue;
      for (const s of st.sectors) near(s.seconds, SR.route(B, { stop: { uic: p7.stop.uic, ref: '7' + s.name } }, to, prefs)!.seconds, 1);
      const r = SR.route(B, p7, to, prefs)!;
      assert(r.seconds <= Math.min(...st.sectors.map((s) => s.seconds)) + 2);
      eq(r.fromAssumed!.sector, st.best);
    }
  }
  const fromZh = SR.route(B, { ll: [8.5402, 47.3782] }, p7);
  assert(fromZh && Math.abs(fromZh.points[0][2]) <= 0.6 && fromZh.fromDist > 90000);
});

// ======================================================================
group('All real station models (stations3d/*.js)');
const SKIP_MODELS = new Set(['_fixture', 'index', 'solid-index', 'basel', 'geneve', 'lausanne', 'luzern', 'zurich']);
const modelKeys = fs.readdirSync(path.join(ROOT, 'stations3d'))
  .filter((f) => f.endsWith('.js') && !f.endsWith('.solid.js'))
  .map((f) => f.slice(0, -3))
  .filter((k) => !SKIP_MODELS.has(k))
  .sort();

for (const key of modelKeys) {
  let B!: StationModel;
  test(`${key}: loads & passes graph, stop, routing, snapping checks`, () => {
    B = loadStation(`${key}.js`, key);
    assert(B && B.graph && B.graph.nodes.length > 0 && B.key === key);
    const g = B.graph, levels = new Set(B.levels.map((l) => l.id)), bad: string[] = [];
    for (const s of B.stops) {
      const n = g.nodes[s.node];
      const badNode = !n || n[2] !== s.level || Math.hypot(n[0] - s.xy[0], n[1] - s.xy[1]) > 0.05
        || (Number.isInteger(s.level) && !levels.has(s.level));
      if (badNode) bad.push(`stop ${s.uic} ${s.ref}`);
      if (s.mode === 'train' && s.ref) {
        const pk = SR.platformKey(s.ref);
        const onPlat = B.areas.some((a) => (
          a.kind === 'platform' && a.level === s.level
          && (a.refs || []).some((r) => SR.platformKey(r) === pk) && inRing(s.xy, a.ring, 1.5)
        ));
        if (!onPlat) bad.push(`train stop ${s.ref} off platform`);
      }
    }
    for (const en of B.entrances || []) {
      const n = g.nodes[en.node];
      if (!n || n[2] !== en.level) bad.push(`entrance ${en.name}`);
    }
    for (const c of B.connectors) {
      if (c.kind !== 'elevator') continue;
      const at = c.levels.map((l) => g.nodes
        .map((n, i) => (n[2] === l && Math.hypot(n[0] - c.xy[0], n[1] - c.xy[1]) < 0.05 ? i : -1))
        .filter((i) => i >= 0));
      if (at.some((l) => !l.length)) {
        bad.push(`lift ${c.xy}`);
        continue;
      }
      for (let i = 0; i + 1 < at.length; i++) {
        const linked = g.edges.some((e) => (
          e.kind === 'elevator'
          && ((at[i].includes(e.a) && at[i + 1].includes(e.b)) || (at[i].includes(e.b) && at[i + 1].includes(e.a)))
        ));
        if (!linked) bad.push(`lift link ${c.xy}`);
      }
    }
    assert(!bad.length, bad.join('; '));

    const badEdges: string[] = [];
    g.edges.forEach((e, i) => {
      const a = g.nodes[e.a], b = g.nodes[e.b];
      if (!a || !b) {
        badEdges.push(`missing ${i}`);
        return;
      }
      if (e.kind === 'walk' && a[2] !== b[2] && (!e.outdoor || (Number.isInteger(a[2]) && Number.isInteger(b[2])))) {
        badEdges.push(`walk between ${i}`);
      }
      const geo = Math.hypot(a[0] - b[0], a[1] - b[1]), rise = Math.abs(SR.z(B, a[2]) - SR.z(B, b[2]));
      if ((e.kind === 'ramp' || e.kind === 'walk') && rise > 0.5 && rise / Math.max(geo, 0.3) > 0.35) {
        badEdges.push(`walk between slope ${i}`);
      }
    });
    assert(!badEdges.length, badEdges.slice(0, 8).join('; '));

    const ent0 = (B.entrances || [])[0];
    if (ent0) {
      for (const s of B.stops) {
        assert(SR.route(B, { entrance: ent0.name }, { stop: { uic: s.uic, ref: s.ref } }, { stepFree: true }), `no stepFree to ${s.ref}`);
      }
    }

    const seen = new Set<number>();
    const stops = B.stops.filter((s) => !seen.has(s.node) && seen.add(s.node));
    const trains = stops.filter((s) => s.mode === 'train'), others = stops.filter((s) => s.mode !== 'train');
    const sample = trains.concat(others.filter((_, i) => i % Math.max(1, Math.ceil(others.length / 25)) === 0)).slice(0, 50);
    for (const prefs of [{}, { stepFree: true }]) {
      for (const a of sample) {
        for (const b of sample) {
          if (a === b) continue;
          const r = SR.route(B, { stop: { uic: a.uic, ref: a.ref } }, { stop: { uic: b.uic, ref: b.ref } }, prefs);
          checkShape(B, r, `${key} ${a.ref}→${b.ref}`);
        }
      }
    }

    let rng = 11;
    const rand = () => (rng = (rng * 16807) % 2147483647) / 2147483647;
    const target = trains[0] || stops[0];
    for (const en of B.entrances || []) assert(SR.route(B, { entrance: en.name }, { stop: { uic: target.uic, ref: target.ref } }));
    const [x0, y0, x1, y1] = B.bbox;
    for (const l of B.levels) {
      for (let k = 0; k < 5; k++) {
        const xy: XY = [x0 + rand() * (x1 - x0), y0 + rand() * (y1 - y0)];
        assert(SR.resolve(B, { xy, level: l.id })[0] && SR.route(B, { xy, level: l.id }, { stop: { uic: target.uic, ref: target.ref } }));
      }
    }
    for (const s of B.stops) {
      if (s.ref) continue;
      if (!s.at) throw new Error(`${s.name} no at`);
      for (const level of [null, s.level + 1, s.level - 1]) {
        const c = SR.resolve(B, level == null ? { xy: s.at } : { xy: s.at, level });
        assert(c.length && c.every((x) => x.stop === s), `${s.name} level ${level}`);
      }
    }

    let srng = 5, worstAll = 0, fixes = 0, wrongFloor = 0;
    const srand = () => (srng = (srng * 16807) % 2147483647) / 2147483647 - 0.5;
    for (let k = 0; k < sample.length; k++) {
      const a = sample[k], b = sample[(k * 7 + 3) % sample.length];
      if (a === b) continue;
      const r = SR.route(B, { stop: { uic: a.uic, ref: a.ref } }, { stop: { uic: b.uic, ref: b.ref } });
      if (!r || r.points.length < 2) continue;
      let prev: StationRouteSnap | null = null;
      for (let m = 0; m <= r.dists.at(-1)!; m += 2) {
        const p = SR.pointAt(r, m)!;
        const s: StationRouteSnap = SR.snap(B, r, [p[0] + 3 * srand(), p[1] + 3 * srand()], prev || p[2])!;
        if (prev) worstAll = Math.min(worstAll, s.along - prev.along);
        if (Math.abs(s.point[2] - p[2]) > 0.5) wrongFloor++;
        fixes++;
        prev = s;
      }
    }
    assert(worstAll > -5 && wrongFloor < Math.max(2, fixes * 0.01), `snap worst=${worstAll} wrong=${wrongFloor}/${fixes}`);
    if (SHOW_SAMPLES && trains.length >= 2) {
      const r = SR.route(B, { stop: { uic: trains[0].uic, ref: trains[0].ref } }, { stop: { uic: trains.at(-1)!.uic, ref: trains.at(-1)!.ref } });
      console.log(`        sample ${trains[0].ref}→${trains.at(-1)!.ref}: ${dump(r)}`);
    }
  });
}

// ======================================================================
group('Generated station layouts & stationJourneyRoute');
await testAsync('all generated rail layouts load cleanly and reviewed outlines match', async () => {
  const win = {} as typeof globalThis;
  const prevWin = globalThis.window, prevFetch = globalThis.fetch;
  Object.assign(globalThis, { window: win });
  try {
    for (const file of ['platforms.js', 'stations3d/index.js', 'stations3d/layouts/index.js']) {
      vm.runInNewContext(fs.readFileSync(path.join(ROOT, file), 'utf8'), { window: win });
    }
    const rail = Object.entries(win.PLATFORM_DATA!.stops).filter(([, stop]) => stop[1] === 't').map(([id]) => id);
    const expected = rail.filter((id) => !win.STATION3D_INDEX[id]);
    eq([...win.STATION_LAYOUT_IDS!].sort(), expected.sort());
    globalThis.fetch = async (url) => {
      const one = /^stations3d\/layouts\/(\d{7})\.json$/.exec(String(url));
      if (!one) return new Response(fs.readFileSync(path.join(ROOT, String(url)), 'utf8'));
      const pack = JSON.parse(fs.readFileSync(path.join(ROOT, 'stations3d/layouts', `${one[1].slice(0, 5)}.json`), 'utf8'));
      return new Response(stationLayoutFile(pack, one[1]));
    };
    for (const uic of expected) {
      const key = 'rail-' + uic;
      await loadRailLayout(key);
      const solid = win.STATION3D_SOLID![key], model = win.STATION3D![key];
      eq(model.name, win.PLATFORM_DATA!.stops[uic][0]);
      assert(model.layoutNote && solid.levels.length && solid.labels.length && solid.tracks.length > 0 && model.graph.edges.length === 0, uic);
      for (const sh of solid.shell) {
        assert(sh.ring.length >= 3 && sh.ring.flat().every(Number.isFinite) && Number.isFinite(sh.top) && sh.top > sh.base, uic);
      }
      for (const sl of solid.slabs) {
        assert(solid.levels.some((l) => l.id === sl.level));
        for (const ring of sl.rings) assert(ring.length >= 3 && ring.flat().every(Number.isFinite), uic);
      }
      for (const tr of solid.tracks) assert(tr.line.length >= 2 && tr.line.flat().every(Number.isFinite), uic);
    }
    const reviewed = JSON.parse(fs.readFileSync(path.join(ROOT, 'tools/station3d_data/platform-outlines.geojson'), 'utf8')) as {
      features: { properties: { uic: string; level: number; credit: string } }[];
    };
    for (const uic of new Set(reviewed.features.map((f) => f.properties.uic).filter((u) => !win.STATION3D_INDEX[u]))) {
      const feats = reviewed.features.filter((f) => f.properties.uic === uic);
      const pack = JSON.parse(fs.readFileSync(path.join(ROOT, 'stations3d/layouts', `${uic.slice(0, 5)}.json`), 'utf8'));
      const indices: number[] = pack.stations[uic].officialSlabs;
      const solid = win.STATION3D_SOLID!['rail-' + uic];
      eq(indices?.length, feats.length, uic);
      eq(new Set(indices).size, indices.length, uic);
      feats.forEach(({ properties }, i) => {
        eq(solid.slabs[indices[i]]?.level, properties.level, uic);
        assert(solid.attribution?.includes(properties.credit), uic);
      });
    }

    const model = { ...win.STATION3D!['rail-8509251'], bbox: [-20, -20, 20, 20] as StationModel['bbox'] };
    const coords = [-50, -12, -7, 0, 5, 14, 15].map((x) => SR.toLngLat(model, [x, 0]));
    const walk = {
      coords, approxFrom: 5, levels: [-1, null, -1, -1, 0, null, null],
      dirs: [{ kind: 'stairs-up' as const, text: 'Take the stairs up', connector: 'stairs', coords: structuredClone(coords.slice(3, 5)) }],
    };
    const route = stationJourneyRoute(model, { walks: [walk], boarding: true })!;
    near(route.points[0][0], -32, 0.01);
    near(route.points.at(-1)![0], 14, 0.01);
    eq(route.points.map((p) => p[2]), [-1, -1, -1, -1, 0, 0]);
    eq(route.steps.map((s) => [s.kind, s.dir]), [['walk', null], ['stairs', 'up'], ['walk', null], ['arrive', null]]);
    const rev = {
      coords: [...coords].reverse(), levels: [null, null, 0, -1, -1, null, -1], approxTo: 1,
      dirs: [{ kind: 'stairs-down' as const, text: 'Take the stairs down', connector: 'stairs', coords: coords.slice(3, 5).reverse() }],
    };
    eq(stationJourneyRoute(model, { walks: [rev], boarding: false })!.steps.find((s) => s.kind === 'stairs')?.dir, 'down');
    const gap = { coords, approx: true };
    eq(stationJourneyRoute(model, { walks: [gap], boarding: true }), null);
    const walks = [{ coords: coords.slice(0, 2) }, gap, { coords: coords.slice(4) }];
    assert(stationJourneyRoute(model, { walks, boarding: false })!.points.at(-1)![0] < 0);
    assert(stationJourneyRoute(model, { walks, boarding: true })!.points[0][0] > 0);
  } finally {
    Object.assign(globalThis, { window: prevWin, fetch: prevFetch });
  }
});

finish('station_route');
