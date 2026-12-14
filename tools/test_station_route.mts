// Tests for src/station-route.ts (StationRoute). Run: node tools/test_station_route.mts
// Plain assertions, no framework. Uses stations3d/_fixture.js, small made-up graphs built here, and every real
// model listed in MODELS below that exists in stations3d/ (then also prints sample routes and outliers for a human
// to judge).
import fs from 'node:fs';
import path from 'node:path';
import vm from 'node:vm';
import { fileURLToPath } from 'node:url';
import { StationRoute as SR } from '../src/station-route.ts';
import type { StationRouteEndpoint, StationRoutePrefs, StationRouteResult, StationRouteSnap, StationRouteStepKind } from '../src/station-route.ts';

declare global {
  // The station models (stations3d/<key>.js) put themselves on `window`, which here is the global object itself.
  var window: typeof globalThis;
}

const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
globalThis.window = globalThis;
const loadModel = (file: string, key: string) => {
  vm.runInThisContext(fs.readFileSync(path.join(ROOT, 'stations3d', file), 'utf8'), { filename: file });
  return window.STATION3D![key];
};

let passed = 0, failed = 0;
const failures: string[] = [];
function test(name: string, fn: () => void) {
  try { fn(); passed++; console.log(`  ok    ${name}`); }
  catch (e) { failed++; failures.push(name); console.log(`  FAIL  ${name}\n        ${(e as Error).message.split('\n').join('\n        ')}`); }
}
function assert(cond: unknown, msg?: string): asserts cond { if (!cond) throw new Error(msg || 'assertion failed'); }
function eq(a: unknown, b: unknown, msg?: string) {
  const sa = JSON.stringify(a), sb = JSON.stringify(b);
  if (sa !== sb) throw new Error(`${msg || 'not equal'}\n        got:      ${sa}\n        expected: ${sb}`);
}
const near = (a: number, b: number, tol: number, msg?: string) => assert(Math.abs(a - b) <= tol, `${msg || 'not near'}: ${a} vs ${b} (±${tol})`);
const kinds = (r: StationRouteResult) => r.steps.map((s) => s.kind);
const dirs = (r: StationRouteResult) => r.steps.map((s) => s.dir);
const usesKind = (r: StationRouteResult, k: StationRouteStepKind) => r.steps.some((s) => s.kind === k);
const dump = (r: StationRouteResult | null) => (r ? r.steps.map((s) => `${s.kind}${s.dir ? ' ' + s.dir : ''}: ${s.text}`).join(' | ') : 'null');

// Route shape that every route must have, whatever the model
const SLOPING = new WeakMap<StationModel, boolean>();
function slopingStreets(model: StationModel) {
  if (!SLOPING.has(model)) {
    const n = model.graph.nodes;
    SLOPING.set(model, model.graph.edges.some((e) => e.kind === 'walk' && e.outdoor && n[e.a][2] !== n[e.b][2]));
  }
  return SLOPING.get(model);
}

// Is the point inside the ring, or within tol metres of its outline?
function inRing(p: XY, ring: XY[], tol = 0) {
  let inside = false, near = Infinity;
  for (let i = 0, j = ring.length - 1; i < ring.length; j = i++) {
    const a = ring[i], b = ring[j];
    if ((a[1] > p[1]) !== (b[1] > p[1]) && p[0] < ((b[0] - a[0]) * (p[1] - a[1])) / (b[1] - a[1]) + a[0]) inside = !inside;
    const dx = b[0] - a[0], dy = b[1] - a[1], l2 = dx * dx + dy * dy;
    const t = l2 ? Math.max(0, Math.min(1, ((p[0] - a[0]) * dx + (p[1] - a[1]) * dy) / l2)) : 0;
    near = Math.min(near, Math.hypot(p[0] - a[0] - t * dx, p[1] - a[1] - t * dy));
  }
  return inside || near <= tol;
}

function checkShape(model: StationModel, r: StationRouteResult | null, label = ''): asserts r is StationRouteResult {
  assert(r && Array.isArray(r.points) && r.points.length >= 1, `${label} no points`);
  assert(Array.isArray(r.steps) && r.steps.length >= 1, `${label} no steps`);
  const last = r.steps[r.steps.length - 1];
  // (two edges of one platform: one "arrive" step over a path of no length)
  assert(last.kind === 'arrive' && last.to === r.points.length - 1 && (last.to === last.from || last.len === 0), `${label} last step is not arrive at the end`);
  assert(r.steps[0].from === 0, `${label} first step does not start at point 0`);
  for (let i = 1; i < r.steps.length; i++) assert(r.steps[i].from === r.steps[i - 1].to, `${label} steps ${i - 1}/${i} not consecutive`);
  for (const s of r.steps) {
    assert(typeof s.text === 'string' && s.text.length > 0 && s.text[0] === s.text[0].toUpperCase(), `${label} bad text "${s.text}"`);
    assert(s.level === r.points[s.from][2] && s.toLevel === r.points[s.to][2], `${label} step levels do not match points`);
    assert(['walk', 'stairs', 'escalator', 'ramp', 'elevator', 'arrive'].includes(s.kind), `${label} bad kind ${s.kind}`);
    if (s.kind !== 'arrive') assert(s.to > s.from, `${label} empty step`);
  }
  for (let i = 0; i + 1 < r.steps.length; i++) {
    const s = r.steps[i];
    const lc = Math.round(s.level) !== Math.round(s.toLevel);
    // (a walk changes level only where the model has pavements that follow the slope of the street)
    if (lc && !slopingStreets(model)) assert(s.kind !== 'walk', `${label} a walk step changes level`);
  }
  const sumLen = r.steps.reduce((a, s) => a + s.len, 0), sumSec = r.steps.reduce((a, s) => a + s.seconds, 0);
  near(sumLen, r.length, r.steps.length, `${label} step lengths vs route length`);
  near(sumSec, r.seconds, r.steps.length, `${label} step seconds vs route seconds`);
  assert(r.dists.length === r.points.length && r.edges.length === r.points.length - 1, `${label} dists / edges length`);
  for (const n of r.nodes) assert(n >= 0 && n < model.graph.nodes.length, `${label} bad node ${n}`);
}

// Small graphs for single behaviours: nodes [[x, y, level]], links [a, b, kind, extra]
type TestLink = [a: number, b: number, kind?: StationEdgeKind, extra?: Partial<StationEdge>];
// (the router does not read what mk() leaves out)
type TestModel = Omit<StationModel, 'built' | 'attribution'>;
function mk(nodes: XYL[], links: TestLink[], more: Partial<StationModel> = {}) {
  const edges = links.map(([a, b, kind, extra]) => Object.assign({
    a, b, kind: kind || 'walk',
    len: kind === 'elevator' ? 0 : Math.round(Math.hypot(nodes[a][0] - nodes[b][0], nodes[a][1] - nodes[b][1]) * 100) / 100,
  }, extra || {}));
  return Object.assign<TestModel, Partial<StationModel>>({
    key: 'test', name: 'Test', origin: [7.44, 46.95], bbox: [-100, -100, 100, 100], uics: ['1'],
    levels: [{ id: -2, z: -9.6, name: 'Lower hall' }, { id: -1, z: -4.8, name: 'Underpass' }, { id: 0, z: 0, name: 'Platforms' }, { id: 1, z: 6, name: 'Overpass' }],
    areas: [], tracks: [], connectors: [], shell: [], stops: [], sectors: [], entrances: [], pois: [],
    graph: { nodes, edges },
  }, more) as StationModel;
}

// ======================================================================
console.log('\nFixture (stations3d/_fixture.js)');
const F = loadModel('_fixture.js', '_fixture');
const P1 = { stop: { uic: '0000001', ref: '1' } }, P3 = { stop: { uic: '0000001', ref: '3' } };
const ENT = { entrance: 'Station square' };

test('entrance → platform 1: down to the underpass, through it, up the stairs', () => {
  const r = SR.route(F, ENT, P1);
  checkShape(F, r);
  eq(kinds(r), ['stairs', 'walk', 'stairs', 'arrive']);
  eq(dirs(r), ['down', null, 'up', null]);
  eq(r.nodes, [0, 2, 3, 4, 5, 6, 10]);
  eq(r.steps[0].text, 'Take the stairs down to the underpass');
  eq(r.steps[1].text, 'Walk 40 m through the underpass');
  assert(/take the stairs up to platform 1$/i.test(r.steps[2].text), r.steps[2].text);
  eq(r.steps[3].text, 'Platform 1');
  assert(!r.relaxed, 'nothing relaxed');
});

test('platform 3 → platform 1 and back: same way, mirrored turns', () => {
  const a = SR.route(F, P3, P1), b = SR.route(F, P1, P3);
  checkShape(F, a); checkShape(F, b);
  eq(a.nodes, [7, 4, 5, 6, 10]);
  eq(b.nodes, [10, 6, 5, 4, 7]);
  eq(kinds(a), ['stairs', 'walk', 'stairs', 'arrive']);
  eq(a.steps[1].turn, 'right'); eq(b.steps[1].turn, 'left');
  eq(a.length, b.length);
});

test('ref matching is forgiving: "Gleis 1", "1A-C", "1 ", bus "Kante A" / "a"', () => {
  for (const ref of ['Gleis 1', '1A-C', '1 ', 1]) {
    const r = SR.route(F, ENT, { stop: { uic: '0000001', ref } });
    assert(r && r.nodes[r.nodes.length - 1] === 10, `ref ${ref}`);
  }
  for (const ref of ['Kante A', 'a', 'A']) {
    const r = SR.route(F, P3, { stop: { uic: '0000002', ref } });
    assert(r && r.nodes[r.nodes.length - 1] === 1, `ref ${ref}`);
    eq(r.steps[r.steps.length - 1].text, 'Bay A');
  }
  eq(SR.platformKey('7A-D'), '7'); eq(SR.platformKey('Kante H'), 'H'); eq(SR.platformKey('K1'), 'K1');
});

test('unknown endpoints → null; node / entrance endpoints work', () => {
  eq(SR.route(F, ENT, { stop: { uic: '0000001', ref: '99' } }), null);
  eq(SR.route(F, { entrance: 'Nowhere' }, P1), null);
  eq(SR.route(F, { node: 999 }, P1), null);
  const r = SR.route(F, { node: 0 }, { node: 1 });
  checkShape(F, r);
  eq(kinds(r), ['walk', 'arrive']);
  eq(r.steps[1].text, 'Bay A'); // node 1 is the bus stop
  const same = SR.route(F, { node: 5 }, { node: 5 });
  checkShape(F, same);
  eq(kinds(same), ['arrive']); eq(same.length, 0);
});

test('one-way escalator: taken up, never down (lift instead)', () => {
  const up = SR.route(F, { node: 14 }, { node: 18 });
  checkShape(F, up);
  eq(kinds(up), ['escalator', 'walk', 'arrive']);
  eq(up.steps[0].text, 'Take the escalator up to the overpass');
  const down = SR.route(F, { node: 18 }, { node: 14 });
  checkShape(F, down);
  assert(!usesKind(down, 'escalator'), dump(down));
  eq(down.nodes, [18, 17, 20, 19, 14]);
  eq(down.steps[1].text, 'Take the lift down to platform 1/2');
});

test('noEscalators: lift instead of the escalator, nothing relaxed', () => {
  const r = SR.route(F, { node: 14 }, { node: 18 }, { noEscalators: true });
  checkShape(F, r);
  assert(!usesKind(r, 'escalator') && usesKind(r, 'elevator'), dump(r));
  assert(!r.relaxed);
});

test('stepFree: platform 3 → 1 by lift and ramp, no stairs', () => {
  const r = SR.route(F, P3, P1, { stepFree: true });
  checkShape(F, r);
  // (the router starts and ends anywhere along a platform since 21.11.2026: no walk to the lift first)
  eq(kinds(r).filter((x) => x !== 'walk'), ['elevator', 'ramp', 'arrive']);
  assert(!usesKind(r, 'stairs'), dump(r));
  eq(r.steps.find((x) => x.kind === 'elevator')!.text, 'Take the lift down to the underpass');
  assert(/ramp up to platform 1$/.test(r.steps.find((x) => x.kind === 'ramp')!.text), dump(r));
  assert(!r.relaxed, 'step-free is possible here');
  assert(r.seconds > SR.route(F, P3, P1)!.seconds, 'the step-free way is slower');
});

test('wheelchair: also avoids steep ramps; when none is left, relaxed says so', () => {
  // The fixture ramp climbs 5 m over 30 m (17 %): the only step-free way to platform 1, so it is used and reported.
  const r = SR.route(F, P3, P1, { wheelchair: true });
  checkShape(F, r);
  assert(usesKind(r, 'ramp') && !usesKind(r, 'stairs'), dump(r));
  eq(r.relaxed, ['wheelchair']);
  assert(/wheelchair/.test(r.notice!) && /steep/.test(r.notice!), r.notice);
  assert(r.steps.find((s) => s.kind === 'ramp')!.warn === true, 'ramp step flagged');
});

test('relaxation: stepFree from the entrance needs one staircase, then the lift', () => {
  const r = SR.route(F, ENT, P3, { stepFree: true });
  checkShape(F, r);
  eq(r.relaxed, ['stepFree']);
  eq(r.steps.filter((s) => s.kind === 'stairs').length, 1);
  assert(usesKind(r, 'elevator'), 'uses the lift for the second level change: ' + dump(r));
  eq(r.notice, 'No step-free way here: this route has stairs.');
  const w = SR.route(F, ENT, P1, { wheelchair: true })!;
  eq(w.relaxed, ['wheelchair', 'stepFree']);
});

test('fewerStairs: lift when it is a small detour, stairs when nothing else, never relaxed', () => {
  const plain = SR.route(F, { node: 7 }, { node: 5 })!;
  assert(usesKind(plain, 'stairs') && !usesKind(plain, 'elevator'), dump(plain));
  const fewer = SR.route(F, { node: 7 }, { node: 5 }, { fewerStairs: true })!;
  assert(usesKind(fewer, 'elevator') && !usesKind(fewer, 'stairs'), dump(fewer));
  const only = SR.route(F, ENT, { node: 5 }, { fewerStairs: true })!;
  assert(usesKind(only, 'stairs') && !only.relaxed, dump(only));
  // stairs beside a lift that is 300 m away: the stairs win even with fewerStairs
  const M = mk([[0, 0, 0], [10, 0, -1], [300, 0, 0], [300, 0, -1], [310, 0, -1], [0, 0, -1]],
    [[0, 1, 'stairs'], [0, 2], [2, 3, 'elevator'], [3, 4], [4, 1]]);
  const far = SR.route(M, { node: 0 }, { node: 1 }, { fewerStairs: true })!;
  assert(usesKind(far, 'stairs'), dump(far));
  // ... and a lift 25 m away wins
  const M2 = mk([[0, 0, 0], [10, 0, -1], [25, 0, 0], [25, 0, -1]], [[0, 1, 'stairs'], [0, 2], [2, 3, 'elevator'], [3, 1]]);
  assert(usesKind(SR.route(M2, { node: 0 }, { node: 1 }, { fewerStairs: true })!, 'elevator'));
  assert(usesKind(SR.route(M2, { node: 0 }, { node: 1 })!, 'stairs'));
});

test('wheelchair: never wheelchair: false edges when there is another way; steep incline avoided', () => {
  const nodes: XYL[] = [[0, 0, 0], [20, 0, 0], [10, 8, 0], [10, -30, 0]];
  const M = mk(nodes, [[0, 1, 'walk', { wheelchair: false }], [0, 2], [2, 1], [0, 3], [3, 1]]);
  const plain = SR.route(M, { node: 0 }, { node: 1 })!;
  eq(plain.nodes, [0, 1]);
  const w = SR.route(M, { node: 0 }, { node: 1 }, { wheelchair: true })!;
  eq(w.nodes, [0, 2, 1]); assert(!w.relaxed);
  // the short detour is steep now (12 %): take the long flat one. (Models are cached: build a new one.)
  const M2 = mk(nodes, [[0, 1, 'walk', { wheelchair: false }], [0, 2, 'walk', { incline: 0.12 }], [2, 1], [0, 3], [3, 1]]);
  const w2 = SR.route(M2, { node: 0 }, { node: 1 }, { wheelchair: true })!;
  eq(w2.nodes, [0, 3, 1]); assert(!w2.relaxed);
  eq(SR.route(M2, { node: 0 }, { node: 1 }, { stepFree: true })!.nodes, [0, 1], 'only wheelchair users avoid them');
});

test('disconnected → null; one-way only → null the wrong way', () => {
  const M = mk([[0, 0, 0], [10, 0, 0], [50, 0, 0], [60, 0, 0]], [[0, 1], [2, 3]]);
  eq(SR.route(M, { node: 0 }, { node: 3 }), null);
  const M2 = mk([[0, 0, 0], [10, 0, 1]], [[0, 1, 'escalator', { oneway: true }]]);
  assert(SR.route(M2, { node: 0 }, { node: 1 }));
  eq(SR.route(M2, { node: 1 }, { node: 0 }), null);
  eq(SR.route(M2, { node: 1 }, { node: 0 }, { stepFree: true }), null);
});

test('free positions snap onto an edge, on the right floor', () => {
  const a = SR.resolve(F, { xy: [0, 7], level: -1 })[0];
  assert(a.edge != null, 'on an edge, not a node');
  eq(a.point.map((v) => Math.round(v * 100) / 100), [0, 7, -1]);
  // Above the underpass, on level 0: not through the floor into the underpass, which is 0 m away in plan
  const b = SR.resolve(F, { xy: [0, -20], level: 0 })[0];
  eq(b.point[2], 0);
  // No level: level 0 / outdoor first
  const c = SR.resolve(F, { xy: [-2, -14] })[0];
  eq(c.point[2], 0);
  const d = SR.resolve(F, { xy: [-2, -14], level: -1 })[0];
  eq(d.point[2], -1);
  // Stays on its floor although another floor is nearer in plan (underpass 25 m away, platform edge 14 m) ...
  eq(SR.resolve(F, { xy: [25, 0], level: -1 })[0].point[2], -1);
  // ... but not when nothing on that floor is anywhere near (underpass 60 m away)
  assert(SR.resolve(F, { xy: [60, 0], level: -1 })[0].point[2] !== -1, 'falls back to another floor when this one is far');
  eq(SR.resolve(F, { xy: [44, 0], level: 1 })[0].point, [44, 0, 1]);
  // ll endpoints
  const ll = SR.toLngLat(F, [0, 7]);
  const g = SR.resolve(F, { ll, level: -1 })[0];
  near(g.point[1], 7, 0.01);
});

test('route between two free positions on one edge, and from a free position', () => {
  const r = SR.route(F, { xy: [0.5, -10], level: -1 }, { xy: [-0.5, 5], level: -1 });
  checkShape(F, r);
  eq(kinds(r), ['walk', 'arrive']); near(r.length, 15, 0.5);
  eq(r.nodes, [5]);
  const r2 = SR.route(F, { xy: [0, 7], level: -1 }, { xy: [0, -10], level: -1 })!;
  near(r2.length, 17, 0.5);
  const r3 = SR.route(F, { xy: [20, -13], level: 0 }, P1);
  checkShape(F, r3);
  eq(r3.points[0], [20, -14, 0]);
  eq(r3.steps[r3.steps.length - 1].text, 'Platform 1');
});

test('tiny fragments merge: landing between flights, short walk to the stairs', () => {
  const M = mk([[0, 0, 0], [6, 0, -0.5], [6, 3, -0.5], [0, 3, -1], [-40, 3, -1], [-2, 0, 0], [-40, 0, 0]],
    [[6, 5], [5, 0], [0, 1, 'stairs'], [1, 2, 'walk'], [2, 3, 'stairs'], [3, 4]]);
  const r = SR.route(M, { node: 6 }, { node: 4 });
  checkShape(M, r);
  eq(kinds(r), ['walk', 'stairs', 'walk', 'arrive'], dump(r));
  eq(r.steps[1].text, 'Take the stairs down to the underpass');
  // starting 2 m before the stairs: no "walk 2 m" step
  const r2 = SR.route(M, { node: 5 }, { node: 4 })!;
  eq(kinds(r2), ['stairs', 'walk', 'arrive']);
});

test('turn hints from the geometry; long walks split at a clear bend', () => {
  const M = mk([[0, 0, 0], [40, 0, 0], [40, 40, 0], [15, 60, 0]], [[0, 1], [1, 2], [2, 3]]);
  const r = SR.route(M, { node: 0 }, { node: 3 });
  checkShape(M, r);
  eq(kinds(r), ['walk', 'walk', 'walk', 'arrive']);
  eq(r.steps.map((s) => s.turn || null), [null, 'left', 'bear-left', null]);
  eq(r.steps[0].text, 'Walk 40 m'); eq(r.steps[1].text, 'Turn left and walk 40 m');
  const back = SR.route(M, { node: 3 }, { node: 0 })!;
  eq(back.steps.map((s) => s.turn || null), [null, 'bear-right', 'right', null]);
  // gentle curve: one step
  const C = mk([[0, 0, 0], [20, 2, 0], [40, 6, 0], [60, 12, 0]], [[0, 1], [1, 2], [2, 3]]);
  eq(kinds(SR.route(C, { node: 0 }, { node: 3 })!), ['walk', 'arrive']);
});

test('no zig-zag: a grid gives the path with the fewest turns', () => {
  const nodes: XYL[] = [], links: TestLink[] = [], id = (i: number, j: number) => i * 5 + j;
  for (let i = 0; i < 5; i++) for (let j = 0; j < 5; j++) nodes.push([i * 10, j * 10, 0]);
  for (let i = 0; i < 5; i++) for (let j = 0; j < 5; j++) { if (i < 4) links.push([id(i, j), id(i + 1, j)]); if (j < 4) links.push([id(i, j), id(i, j + 1)]); }
  const r = SR.route(mk(nodes, links), { node: id(0, 0) }, { node: id(4, 4) })!;
  let turns = 0;
  for (let k = 2; k < r.points.length; k++) {
    const a = r.points[k - 2], b = r.points[k - 1], c = r.points[k];
    if (Math.sign(b[0] - a[0]) !== Math.sign(c[0] - b[0]) || Math.sign(b[1] - a[1]) !== Math.sign(c[1] - b[1])) turns++;
  }
  eq(turns, 1, 'turns');
  near(r.length, 80, 0.01);
});

test('no pointless level change: stay on the level for a few metres more', () => {
  // flat way 104 m, or 100 m through an underpass (down and up again)
  const M = mk([[0, 0, 0], [100, 0, 0], [0, 26, 0], [100, 26, 0], [5, 0, -1], [95, 0, -1]],
    [[0, 2], [2, 3], [3, 1], [0, 4, 'stairs', { len: 5 }], [4, 5], [5, 1, 'stairs', { len: 5 }]]);
  M.graph.edges[0].len = 2; M.graph.edges[2].len = 2; M.graph.edges[1].len = 100; // 104 m
  const r = SR.route(M, { node: 0 }, { node: 1 })!;
  assert(!usesKind(r, 'stairs'), dump(r));
});

test('lift: one wait per ride, also over several floors', () => {
  const M = mk([[0, 0, -2], [0, 0, -1], [0, 0, 0], [10, 0, 0], [-10, 0, -2]],
    [[0, 1, 'elevator'], [1, 2, 'elevator'], [2, 3], [4, 0]]);
  const r = SR.route(M, { node: 4 }, { node: 3 });
  checkShape(M, r);
  eq(kinds(r), ['walk', 'elevator', 'walk', 'arrive']);
  eq(r.steps[1].text, 'Take the lift up to the platforms');
  const T = SR.TIME, lift = r.steps[1].seconds;
  near(lift, T.liftWait + 2 * T.liftPerEdge + 9.6 / T.liftSpeed, 1, 'lift seconds');
  // past the lift (its ends at one x, y): on the floor it arrives at
  eq(SR.pointAt(r, 10)![2], 0);
});

test('time model: walking speed, stairs slower up than down', () => {
  const M = mk([[0, 0, 0], [100, 0, 0]], [[0, 1]]);
  near(SR.route(M, { node: 0 }, { node: 1 })!.seconds, 100 / (4.7 / 3.6), 1);
  near(SR.route(M, { node: 0 }, { node: 1 }, { walkKmh: 3 })!.seconds, 120, 1);
  const S = mk([[0, 0, 0], [8, 0, -1]], [[0, 1, 'stairs']]);
  const down = SR.route(S, { node: 0 }, { node: 1 })!.seconds, up = SR.route(S, { node: 1 }, { node: 0 })!.seconds;
  assert(up > down && up >= 12 && up <= 20 && down >= 8 && down <= 15, `up ${up} down ${down}`);
});

test('coordinates and heights', () => {
  const ll = SR.toLngLat(F, [123.4, -56.7]);
  const xy = SR.toLocal(F, ll);
  near(xy[0], 123.4, 1e-6); near(xy[1], -56.7, 1e-6);
  eq(SR.toLocal(F, F.origin), [0, 0]);
  near(SR.toLngLat(F, [0, 110.54])[1], F.origin[1] + 0.001, 1e-9);
  eq(SR.z(F, 0), 0); eq(SR.z(F, -1), -5); eq(SR.z(F, -0.5), -2.5); eq(SR.z(F, 1), 6); eq(SR.z(F, 0.5), 3);
  eq(SR.levelName(F, -1), 'the underpass');
});

test('pointAt and snap agree; snap gives index, t, step, remaining', () => {
  const r = SR.route(F, ENT, P1)!;
  eq(SR.pointAt(r, 0), r.points[0]);
  eq(SR.pointAt(r, 1e9), r.points[r.points.length - 1]);
  const total = r.dists[r.dists.length - 1];
  for (let m = 0; m <= total; m += total / 37) {
    const p = SR.pointAt(r, m)!, s = SR.snap(F, r, p, p[2])!;
    near(s.along, m, 0.05, `along at ${m}`);
    near(s.along + s.remaining, total, 0.01);
    assert(s.step >= 0 && s.step < r.steps.length - 1, 'step index');
    assert(s.index >= r.steps[s.step].from && s.index < r.steps[s.step].to, 'step contains the piece');
  }
  const s = SR.snap(F, r, { ll: SR.toLngLat(F, [3, 0]) }, -1)!;
  near(s.dist, 3, 0.01); eq(s.point[2], -1);
});

test('snap is monotonic along a route, also where floors overlap in plan', () => {
  // corridor east on level 0, stairs down, back west right under it on level -1
  const M = mk([[0, 0, 0], [60, 0, 0], [70, 0, -1], [70, -1, -1], [0, -1, -1]],
    [[0, 1], [1, 2, 'stairs'], [2, 3], [3, 4]]);
  const r = SR.route(M, { node: 0 }, { node: 4 });
  checkShape(M, r);
  let rng = 7;
  const rand = () => ((rng = (rng * 16807) % 2147483647) / 2147483647 - 0.5);
  const total = r.dists[r.dists.length - 1];
  let prev: StationRouteSnap | null = null, worst = 0, wrongFloor = 0;
  for (let m = 0; m <= total; m += 1.5) {
    const p = SR.pointAt(r, m)!;
    const fix: XY = [p[0] + 3 * rand(), p[1] + 3 * rand()]; // GPS noise (±1.5 m), no level
    const s: StationRouteSnap = SR.snap(M, r, fix, prev)!;
    if (prev) worst = Math.min(worst, s.along - prev.along);
    if (Math.abs(s.point[2] - p[2]) > 0.5) wrongFloor++;
    prev = s;
  }
  assert(worst > -4, `went back ${-worst} m`); // a few metres back is the GPS noise itself; a jump to the other floor would be ~70 m
  eq(wrongFloor, 0, 'fixes snapped to the other floor');
  near(prev!.along, total, 4, 'reaches the end');
  // without any hint the overlap is ambiguous; a level hint decides
  near(SR.snap(M, r, [30, -0.5], -1)!.along, r.dists[2] + 1 + 40, 1);
  near(SR.snap(M, r, [30, -0.5], 0)!.along, 30, 1);
  // fixture route too, with noise and the previous result
  const fr = SR.route(F, P3, P1, { stepFree: true })!;
  prev = null; worst = 0;
  const ft = fr.dists[fr.dists.length - 1];
  for (let m = 0; m <= ft; m += 1) {
    const p = SR.pointAt(fr, m)!, s: StationRouteSnap = SR.snap(F, fr, [p[0] + 2 * rand(), p[1] + 2 * rand()], prev)!;
    if (prev) worst = Math.min(worst, s.along - prev.along);
    prev = s;
  }
  assert(worst > -4, `fixture: went back ${-worst} m`);
});

// ======================================================================
test('Zürich HB: the SZU island has three ShopVille accesses and two west lifts', () => {
  const m = loadModel('zurich.js', 'zurich');
  vm.runInThisContext(fs.readFileSync(path.join(ROOT, 'stations3d', 'index.js'), 'utf8'));
  vm.runInThisContext(fs.readFileSync(path.join(ROOT, 'stations3d', 'zurich.solid.js'), 'utf8'));
  eq(window.STATION3D_INDEX['8503088'], 'zurich');
  const solid = window.STATION3D_SOLID!.zurich;
  const { nodes, edges } = m.graph;
  const szu = m.stops.filter(s => s.uic === '8503088');
  eq(szu.map(s => s.ref).sort(), ['21', '22']);
  const floor = szu[0].level;
  assert(szu.every(s => s.level === floor && !s.closed));
  const shop = m.levels.find(l => l.name === 'ShopVille')!.id;
  const z = SR.z(m, floor);
  assert(z < SR.z(m, shop) && z > SR.z(m, m.stops.find(s => s.ref === '43')!.level));
  const depth = solid.trackBedDepths![floor];
  near(depth - 0.15, 0.55, 0.001);
  for (const s of szu) {
    assert(solid.labels.some(l => l.kind === 'platform' && l.text === s.ref && l.z === z));
    const track = m.tracks.find(t => t.level === floor && t.ref === s.ref)!;
    assert(solid.tracks.some(t => Math.abs(t.z - (z - depth)) < 0.001 && JSON.stringify(t.line) === JSON.stringify(track.line)));
  }
  const accesses = edges.filter(e => (nodes[e.a][2] === floor && nodes[e.b][2] === shop) ||
    (nodes[e.a][2] === shop && nodes[e.b][2] === floor));
  eq(accesses.filter(e => e.kind === 'elevator').length, 2);
  for (const name of ['Sihl', 'Mitte', 'Limmat']) {
    const bank = accesses.filter(e => e.name === 'Aufgang ' + name);
    for (const level of [floor, shop]) assert(solid.labels.some(l => l.text === 'Aufgang ' + name && l.z === SR.z(m, level)));
    const stairs = bank.filter(e => e.kind === 'stairs');
    eq(stairs.length, 1, name);
    const escalators = bank.filter(e => e.kind === 'escalator');
    assert(escalators.every(e => e.oneway && !e.closed));
    eq(escalators.map(e => nodes[e.a][2]).sort(), (name === 'Mitte' ? [floor] : [floor, shop]).sort(), name);
    for (const e of bank) for (const end of [e.a, e.b]) {
      assert(edges.some(w => w.kind === 'walk' && (w.a === end || w.b === end)), name + ' has a disconnected landing');
    }
    const { a, b } = stairs[0];
    const climb = (date: string) => SR.route(m, { node: a }, { node: b }, { noEscalators: true, date })!;
    if (name === 'Sihl' && m.built < '2026-12-23') assert(!climb('2026-12-22').edges.includes(edges.indexOf(stairs[0])));
    assert(climb('2026-12-23').edges.includes(edges.indexOf(stairs[0])), name);
  }
});

test('Zürich HB: both SZU tracks connect to every SBB track in both directions', () => {
  const m = loadModel('zurich.js', 'zurich');
  const sbb = m.stops.filter(s => s.uic === '8503000' && s.mode === 'train');
  assert(sbb.length > 0);
  for (const ref of ['21', '22']) for (const stop of sbb) {
    const from = { stop: { uic: '8503088', ref } }, to = { stop: { uic: stop.uic, ref: stop.ref } };
    for (const [a, b] of [[from, to], [to, from]]) for (const stepFree of [false, true]) {
      const r = SR.route(m, a, b, { stepFree, date: '2026-12-13' });
      checkShape(m, r, a.stop.ref + ' → ' + b.stop.ref);
      assert(!r.relaxed && !r.incomplete);
      if (stepFree) assert(usesKind(r, 'elevator') && !usesKind(r, 'stairs') && !usesKind(r, 'escalator'));
    }
  }
});

// Real models: the same checks for each, and sample routes printed in full. A sample endpoint is
// ['stop', mode or null, ref, name pattern or null] or ['entrance', name pattern].
type SampleEnd = [kind: 'stop', mode: string | null, ref: string, name?: RegExp] | [kind: 'entrance', name: RegExp];
type Sample = [title: string, from: SampleEnd, to: SampleEnd];
const MODELS: [key: string, samples: Sample[]][] = [
  ['bern', [
    ['Platform 7 → tram edge B', ['stop', 'train', '7'], ['stop', 'tram', 'B']],
    ['Platform 3 → RBS platform 22', ['stop', 'train', '3', /^(?!.*RBS)/], ['stop', null, '22']],
    ['PostAuto bay T → platform 12', ['stop', 'bus', 'T'], ['stop', 'train', '12']],
    ['Main entrance → platform 13', ['entrance', /haupt|main|bahnhofplatz/i], ['stop', 'train', '13']],
    ['Platform 1 → platform 9', ['stop', 'train', '1'], ['stop', 'train', '9']],
  ]],
  ['europaplatz', [
    ['BLS platform 1 → SBB platform 3', ['stop', 'train', '1'], ['stop', 'train', '3']],
    ['Tram edge A → platform 4', ['stop', 'tram', 'A'], ['stop', 'train', '4']],
    ['SBB platform 4 → BLS platform 2', ['stop', 'train', '4'], ['stop', 'train', '2']],
    ['Entrance Europaplatz → platform 2', ['entrance', /^Europaplatz$/], ['stop', 'train', '2']],
    ['Platform 3 → bus edge C', ['stop', 'train', '3'], ['stop', null, 'C']],
  ]],
  ['wankdorf', [
    ['Platform 1 → platform 7', ['stop', 'train', '1'], ['stop', 'train', '7']],
    ['Tram edge A → platform 5', ['stop', 'tram', 'A'], ['stop', 'train', '5']],
    ['Platform 3 → bus edge E (Bahnhof Nord)', ['stop', 'train', '3'], ['stop', 'bus', 'E']],
    ['Entrance Rosalia-Wenger-Platz → platform 2', ['entrance', /Rosalia/], ['stop', 'train', '2']],
    ['Platform 6 → entrance Stauffacherstrasse', ['stop', 'train', '6'], ['entrance', /Stauffacher/]],
  ]],
  ['bruennen', [
    ['Tram terminus → platform 2', ['stop', 'tram', '', /\(tram\)/], ['stop', 'train', '2']],
    ['Platform 1 → platform 2', ['stop', 'train', '1'], ['stop', 'train', '2']],
    ['Bus stop → platform 1', ['stop', 'bus', '', /\(bus\)/], ['stop', 'train', '1']],
    ['Bus stop → platform 2', ['stop', 'bus', '', /\(bus\)/], ['stop', 'train', '2']],
    ['Platform 2 → tram terminus', ['stop', 'train', '2'], ['stop', 'tram', '', /\(tram\)/]],
    ['Entrance Westside centre → platform 1', ['entrance', /Westside/], ['stop', 'train', '1']],
    ['Platform 2 → entrance Winterholzstrasse', ['stop', 'train', '2'], ['entrance', /Winterholz/]],
    ['Entrance Winterholzstrasse → platform 1', ['entrance', /Winterholz/], ['stop', 'train', '1']],
  ]],
  ['buempliz-nord', [
    ['Bus stop (far side of Mühledorfstrasse) → platform 4', ['stop', 'bus', '', /across the road/], ['stop', 'train', '4']],
    ['Bus stop (station side) → platform 5', ['stop', 'bus', '', /station side/], ['stop', 'train', '5']],
    ['Entrance Mühledorfstrasse → platform 4', ['entrance', /^Mühledorfstrasse$/], ['stop', 'train', '4']],
    ['Entrance Mühledorfstrasse → platform 2', ['entrance', /^Mühledorfstrasse$/], ['stop', 'train', '2']],
    ['Platform 2 → platform 5', ['stop', 'train', '2'], ['stop', 'train', '5']],
    ['North exit of the underpass → platform 5', ['entrance', /^Fellerstrasse/], ['stop', 'train', '5']],
    ['Platform 4 → south exit of the underpass', ['stop', 'train', '4'], ['entrance', /^Fellergut/]],
  ]],
  ['winterthur', [
    ['Platform 1 → platform 8', ['stop', 'train', '1'], ['stop', 'train', '8']],
    ['Bus edge D (Bushof) → platform 5', ['stop', 'bus', 'D'], ['stop', 'train', '5']],
    ['Platform 9 → bus edge M (Museumstrasse)', ['stop', 'train', '9'], ['stop', 'bus', 'M']],
    ['Entrance Bahnhofplatz → platform 3', ['entrance', /Bahnhofplatz/], ['stop', 'train', '3']],
    ['Entrance Rudolfstrasse (north underpass) → platform 2', ['entrance', /north underpass/], ['stop', 'train', '2']],
  ]],
  ['oerlikon', [
    ['Platform 1 → platform 8', ['stop', 'train', '1'], ['stop', 'train', '8']],
    ['Platform 4 → bus (Bahnhof Nord)', ['stop', 'train', '4'], ['stop', 'bus', '']],
    ['Tram (Bahnhof) → platform 6', ['stop', 'tram', ''], ['stop', 'train', '6']],
    ['Entrance station building → platform 3', ['entrance', /Station building/], ['stop', 'train', '3']],
    ['Entrance Schaffhauserstrasse → platform 2', ['entrance', /Schaffhauser/], ['stop', 'train', '2']],
  ]],
  ['olten', [
    ['Platform 1 → platform 12', ['stop', 'train', '1'], ['stop', 'train', '12']],
    ['Bus edge A → platform 8', ['stop', 'bus', 'A'], ['stop', 'train', '8']],
    ['Platform 10 → bus edge E', ['stop', 'train', '10'], ['stop', 'bus', 'E']],
    ['Entrance Tannwaldstrasse → platform 2', ['entrance', /east side/], ['stop', 'train', '2']],
  ]],
  ['aarau', [
    ['Platform 1 → platform 6', ['stop', 'train', '1'], ['stop', 'train', '6']],
    ['Bus edge A (Bahnhofplatz) → platform 4', ['stop', 'bus', 'A'], ['stop', 'train', '4']],
    ['Platform 2 → WSB platform 12', ['stop', 'train', '2'], ['stop', 'train', '12']],
    ['Entrance main hall → platform 5', ['entrance', /main hall/], ['stop', 'train', '5']],
    ['Entrance Einstein-Passage → platform 3', ['entrance', /Einstein/], ['stop', 'train', '3']],
  ]],
  ['chur', [
    ['Platform 1 → platform 14', ['stop', 'train', '1'], ['stop', 'train', '14']],
    ['Platform 9 → Postautostation stand K', ['stop', 'train', '9'], ['stop', 'bus', 'K']],
    ['Postautostation stand X → platform 4', ['stop', 'bus', 'X'], ['stop', 'train', '4']],
    ['Bus edge A (Bahnhofplatz) → platform 11', ['stop', 'bus', 'A'], ['stop', 'train', '11']],
    ['Entrance station building → platform 7', ['entrance', /station building/], ['stop', 'train', '7']],
    ['Entrance Ottostrasse → platform 2', ['entrance', /Ottostrasse/], ['stop', 'train', '2']],
  ]],
  ['zollikofen', [
    ['Platform 1 → platform 3', ['stop', 'train', '1'], ['stop', 'train', '3']],
    ['RBS platform 22 → platform 2', ['stop', 'train', '22'], ['stop', 'train', '2']],
    ['Bus edge D → platform 21', ['stop', 'bus', 'D'], ['stop', 'train', '21']],
    ['Entrance west side → platform 1', ['entrance', /West side/], ['stop', 'train', '1']],
  ]],
  ['stadelhofen', [
    ['Platform 1 → platform 3', ['stop', 'train', '1'], ['stop', 'train', '3']],
    ['Tram edge A → platform 2', ['stop', 'tram', 'A'], ['stop', 'train', '2']],
    ['Platform 3 → tram edge D', ['stop', 'train', '3'], ['stop', 'tram', 'D']],
    ['Entrance Stadelhoferplatz → platform 3', ['entrance', /Stadelhoferplatz/], ['stop', 'train', '3']],
    ['Entrance Schanzengasse (Promenade) → platform 1', ['entrance', /Promenade/], ['stop', 'train', '1']],
  ]],
  ['hardbruecke', [
    ['Platform 1 → platform 4', ['stop', 'train', '1'], ['stop', 'train', '4']],
    ['Platform 2 → platform 4', ['stop', 'train', '2'], ['stop', 'train', '4']],
    ['Tram (towards north-east) → platform 3', ['stop', 'tram', '', /north-east/], ['stop', 'train', '3']],
    ['Platform 1 → tram (towards south-west)', ['stop', 'train', '1'], ['stop', 'tram', '', /south-west/]],
    ['Entrance Gleisbogen (north side) → platform 2', ['entrance', /north side/], ['stop', 'train', '2']],
    ['Entrance Gleisbogen (west underpass) → platform 4', ['entrance', /west underpass/], ['stop', 'train', '4']],
  ]],
  ['enge', [
    ['Platform 1 → platform 2', ['stop', 'train', '1'], ['stop', 'train', '2']],
    ['Tram (Bahnhof, Tessinerplatz) → platform 2', ['stop', 'tram', '', /Bahnhof$/], ['stop', 'train', '2']],
    ['Platform 1 → tram (Bahnhof/Bederstrasse, towards north-east)', ['stop', 'train', '1'], ['stop', 'tram', '', /north-east/]],
    ['Entrance Tessinerplatz → platform 2', ['entrance', /Tessinerplatz/], ['stop', 'train', '2']],
    ['Entrance Grütlistrasse → platform 1', ['entrance', /Grütlistrasse/], ['stop', 'train', '1']],
  ]],
  ['wiedikon', [
    ['Platform 1 → platform 3', ['stop', 'train', '1'], ['stop', 'train', '3']],
    ['Tram (Bahnhof) → platform 2', ['stop', 'tram', ''], ['stop', 'train', '2']],
    ['Entrance station building → platform 1', ['entrance', /Station building/], ['stop', 'train', '1']],
    ['Platform 2 → entrance north-west stairs', ['stop', 'train', '2'], ['entrance', /North-west/]],
  ]],
  ['wipkingen', [
    ['Platform 1 → platform 2', ['stop', 'train', '1'], ['stop', 'train', '2']],
    ['Bus (Bahnhof) → platform 1', ['stop', 'bus', ''], ['stop', 'train', '1']],
    ['Entrance Dammstrasse (underpass) → platform 2', ['entrance', /Dammstrasse/], ['stop', 'train', '2']],
    ['Platform 2 → entrance Nordbrücke', ['stop', 'train', '2'], ['entrance', /Nordbrücke/]],
  ]],
  ['tiefenbrunnen', [
    ['Platform 1 → platform 3', ['stop', 'train', '1'], ['stop', 'train', '3']],
    ['Tram (Bahnhof) → platform 2', ['stop', 'tram', ''], ['stop', 'train', '2']],
    ['Entrance lake side → platform 3', ['entrance', /Lake side/], ['stop', 'train', '3']],
    ['Platform 2 → entrance Seefeldstrasse', ['stop', 'train', '2'], ['entrance', /Seefeldstrasse/]],
  ]],
  ['stettbach', [
    ['Tram (Bahnhof) → platform 1', ['stop', 'tram', ''], ['stop', 'train', '1']],
    ['Bus edge A → platform 2', ['stop', 'bus', 'A'], ['stop', 'train', '2']],
    ['Entrance Stettbach Süd → platform 1', ['entrance', /Süd/], ['stop', 'train', '1']],
    ['Platform 2 → entrance north footbridge', ['stop', 'train', '2'], ['entrance', /north footbridge/]],
  ]],
  ['altstetten', [
    ['Platform 3 → platform 7', ['stop', 'train', '3'], ['stop', 'train', '7']],
    ['Platform 2 → platform 6', ['stop', 'train', '2'], ['stop', 'train', '6']],
    ['Bus edge A → platform 4', ['stop', 'bus', 'A'], ['stop', 'train', '4']],
    ['Entrance station building → platform 6', ['entrance', /Station building/], ['stop', 'train', '6']],
    ['Platform 7 → entrance Altstetten Nord', ['stop', 'train', '7'], ['entrance', /Altstetten Nord/]],
  ]],
  ['wollishofen', [
    ['Platform 3 → bus Bhf/Werft', ['stop', 'train', '3'], ['stop', 'bus', '', /Werft \(towards south\)/]],
    ['Tram Bhf/Staubstrasse → platform 4', ['stop', 'tram', '', /Staubst \(towards north\)/], ['stop', 'train', '4']],
    ['Entrance Seestrasse side → platform 3', ['entrance', /Seestrasse/], ['stop', 'train', '3']],
    ['Platform 4 → entrance Mythenquai', ['stop', 'train', '4'], ['entrance', /Mythenquai/]],
  ]],
  ['selnau', [
    ['Tram on Selnaustrasse → platform 1', ['stop', 'tram', '', /north-west/], ['stop', 'train', '1']],
    ['Platform 2 → tram on Kasernenstrasse', ['stop', 'train', '2'], ['stop', 'tram', '', /towards north\)/]],
    ['Entrance Selnaustrasse → platform 2', ['entrance', /Selnaustrasse/], ['stop', 'train', '2']],
    ['Platform 1 → entrance Sihl bridge', ['stop', 'train', '1'], ['entrance', /Sihl bridge/]],
  ]],
  ['affoltern', [
    ['Platform 1 → platform 2', ['stop', 'train', '1'], ['stop', 'train', '2']],
    ['Bus stop → platform 1', ['stop', 'bus', '', /Affoltern, Bahnhof/], ['stop', 'train', '1']],
    ['Entrance Riedenhaldenstrasse → platform 2', ['entrance', /Riedenhalden/], ['stop', 'train', '2']],
    ['Platform 2 → entrance Zehntenhausstrasse', ['stop', 'train', '2'], ['entrance', /Zehntenhaus/]],
  ]],
  ['seebach', [
    ['Entrance Felsenrainweg → platform 2', ['entrance', /Felsenrainweg/], ['stop', 'train', '2']],
    ['Platform 3 → entrance Bahnhaldenstrasse', ['stop', 'train', '3'], ['entrance', /Bahnhalden/]],
  ]],
  ['leimbach', [
    ['Platform 1 → platform 2', ['stop', 'train', '1'], ['stop', 'train', '2']],
    ['Bus stop → platform 2', ['stop', 'bus', '', /south-west/], ['stop', 'train', '2']],
    ['Entrance Leimbachsteg → platform 1', ['entrance', /Leimbachsteg/], ['stop', 'train', '1']],
    ['Platform 2 → entrance Leimbachstrasse', ['stop', 'train', '2'], ['entrance', /Leimbachstrasse/]],
  ]],
  ['saalsporthalle', [
    ['Platform 1 → platform 2', ['stop', 'train', '1'], ['stop', 'train', '2']],
    ['Tram stop (towards south) → platform 1', ['stop', 'tram', '', /towards south\)/], ['stop', 'train', '1']],
    ['Entrance Sihlcity → platform 2', ['entrance', /Sihlcity/], ['stop', 'train', '2']],
    ['Platform 2 → entrance Allmendstrasse', ['stop', 'train', '2'], ['entrance', /Allmendstrasse/]],
  ]],
  ['brunau', [
    ['Platform 1 → platform 2', ['stop', 'train', '1'], ['stop', 'train', '2']],
    ['Bus stop → platform 2', ['stop', 'bus', '', /Bahnhof/], ['stop', 'train', '2']],
    ['Entrance Muggenbühlstrasse → platform 1', ['entrance', /Muggenbühl/], ['stop', 'train', '1']],
    ['Platform 2 → entrance Allmendstrasse', ['stop', 'train', '2'], ['entrance', /Allmendstrasse/]],
  ]],
  ['wetzikon', [
    ['Platform 1 → platform 4', ['stop', 'train', '1'], ['stop', 'train', '4']],
    ['Platform 2 → platform 5', ['stop', 'train', '2'], ['stop', 'train', '5']],
    ['Bus (Bahnhof) → platform 3', ['stop', 'bus', ''], ['stop', 'train', '3']],
    ['Entrance Guyer-Zeller-Strasse → platform 1', ['entrance', /Guyer-Zeller/], ['stop', 'train', '1']],
    ['Platform 5 → entrance station building', ['stop', 'train', '5'], ['entrance', /Station building/]],
  ]],
  ['uster', [
    ['Platform 1 → platform 3', ['stop', 'train', '1'], ['stop', 'train', '3']],
    ['Bus (Bahnhof) → platform 2', ['stop', 'bus', ''], ['stop', 'train', '2']],
    ['Entrance Industriestrasse → platform 1', ['entrance', /Industriestrasse/], ['stop', 'train', '1']],
    ['Platform 3 → entrance south-east underpass', ['stop', 'train', '3'], ['entrance', /South-east/]],
  ]],
  ['dietikon', [
    ['Platform 1 → platform 6', ['stop', 'train', '1'], ['stop', 'train', '6']],
    ['Platform 12 → platform 4', ['stop', 'train', '12'], ['stop', 'train', '4']],
    ['Tram edge K → platform 5', ['stop', 'tram', 'K'], ['stop', 'train', '5']],
    ['Entrance Zentralstrasse → platform 3', ['entrance', /Zentralstrasse/], ['stop', 'train', '3']],
    ['Platform 6 → entrance Bahnhofplatz', ['stop', 'train', '6'], ['entrance', /Bahnhofplatz/]],
  ]],
  ['waedenswil', [
    ['Platform 1 → platform 3', ['stop', 'train', '1'], ['stop', 'train', '3']],
    ['Platform 9 → platform 2', ['stop', 'train', '9'], ['stop', 'train', '2']],
    ['Bus edge C → platform 3', ['stop', 'bus', 'C'], ['stop', 'train', '3']],
    ['Entrance Seeplatz → platform 1', ['entrance', /Seeplatz/], ['stop', 'train', '1']],
    ['Platform 2 → entrance Gerbestrasse', ['stop', 'train', '2'], ['entrance', /Gerbestrasse/]],
  ]],
  ['thalwil', [
    ['Platform 3 → platform 6', ['stop', 'train', '3'], ['stop', 'train', '6']],
    ['Platform 4 → platform 5', ['stop', 'train', '4'], ['stop', 'train', '5']],
    ['Entrance station building → platform 5', ['entrance', /Station building/], ['stop', 'train', '5']],
    ['Platform 6 → entrance south footbridge', ['stop', 'train', '6'], ['entrance', /South footbridge/]],
  ]],
  ['effretikon', [
    ['Platform 1 → platform 6', ['stop', 'train', '1'], ['stop', 'train', '6']],
    ['Platform 3 → platform 5', ['stop', 'train', '3'], ['stop', 'train', '5']],
    ['Bus edge C → platform 2', ['stop', 'bus', 'C'], ['stop', 'train', '2']],
    ['Platform 5 → entrance east side', ['stop', 'train', '5'], ['entrance', /East side/]],
  ]],
  ['buelach', [
    ['Platform 1 → platform 6', ['stop', 'train', '1'], ['stop', 'train', '6']],
    ['Platform 2 → platform 4', ['stop', 'train', '2'], ['stop', 'train', '4']],
    ['Bus edge C → platform 3', ['stop', 'bus', 'C'], ['stop', 'train', '3']],
    ['Platform 5 → entrance Schaffhauserstrasse', ['stop', 'train', '5'], ['entrance', /Schaffhauserstrasse \(underpass\)/]],
    ['Entrance upper Schaffhauserstrasse → platform 1', ['entrance', /upper/], ['stop', 'train', '1']],
  ]],
  ['wallisellen', [
    ['Platform 3 → platform 6', ['stop', 'train', '3'], ['stop', 'train', '6']],
    ['Platform 5 → entrance Bahnhofplatz (east)', ['stop', 'train', '5'], ['entrance', /east underpass/]],
    ['Entrance Richtistrasse → platform 4', ['entrance', /Richtistrasse/], ['stop', 'train', '4']],
    ['Platform 6 → entrance Richtiring', ['stop', 'train', '6'], ['entrance', /Richtiring/]],
  ]],
  ['rueti', [
    ['Platform 1 → platform 3', ['stop', 'train', '1'], ['stop', 'train', '3']],
    ['Entrance Haltbergstrasse → platform 2', ['entrance', /Haltbergstrasse/], ['stop', 'train', '2']],
    ['Platform 3 → entrance south side', ['stop', 'train', '3'], ['entrance', /South side/]],
    ['Entrance north-east side → platform 1', ['entrance', /North-east side/], ['stop', 'train', '1']],
  ]],
  ['schwerzenbach', [
    ['Platform 1 → platform 3', ['stop', 'train', '1'], ['stop', 'train', '3']],
    ['Entrance Kornstrasse → platform 1', ['entrance', /Kornstrasse/], ['stop', 'train', '1']],
    ['Platform 2 → entrance Widumstrasse', ['stop', 'train', '2'], ['entrance', /Widumstrasse/]],
    ['Bus edge A → platform 2', ['stop', 'bus', 'A'], ['stop', 'train', '2']],
  ]],
  ['horgen', [
    ['Bus edge B → platform 3', ['stop', 'bus', 'B'], ['stop', 'train', '3']],
    ['Entrance lake side (underpass) → platform 4', ['entrance', /Lake side \(underpass/], ['stop', 'train', '4']],
    ['Platform 3 → entrance Piazza', ['stop', 'train', '3'], ['entrance', /Piazza/]],
    ['Entrance Seegartenstrasse → bus edge E', ['entrance', /Seegartenstrasse/], ['stop', 'bus', 'E']],
    ['Entrance Bahnhofstrasse (footbridge lift) → platform 4', ['entrance', /footbridge lift/], ['stop', 'train', '4']],
  ]],
  ['oberglatt', [
    ['Platform 1 → platform 3', ['stop', 'train', '1'], ['stop', 'train', '3']],
    ['Bus (Bahnhof, east) → platform 2', ['stop', 'bus', '', /south-east/], ['stop', 'train', '2']],
    ['Entrance Kaiserstuhlstrasse → platform 1', ['entrance', /Kaiserstuhlstrasse/], ['stop', 'train', '1']],
    ['Platform 3 → entrance west side', ['stop', 'train', '3'], ['entrance', /West side/]],
    ['Entrance Allmendstrasse → platform 2', ['entrance', /Allmendstrasse/], ['stop', 'train', '2']],
  ]],
  ['affoltern-albis', [
    ['Platform 1 → platform 3', ['stop', 'train', '1'], ['stop', 'train', '3']],
    ['Bus edge A → platform 2', ['stop', 'bus', 'A'], ['stop', 'train', '2']],
    ['Entrance Alte Obfelderstrasse → platform 1', ['entrance', /Obfelderstrasse/], ['stop', 'train', '1']],
    ['Platform 3 → bus edge D', ['stop', 'train', '3'], ['stop', 'bus', 'D']],
  ]],
  ['bassersdorf', [
    ['Platform 1 → platform 3', ['stop', 'train', '1'], ['stop', 'train', '3']],
    ['Bus (Bahnhof Süd) → platform 2', ['stop', 'bus', '', /Süd/], ['stop', 'train', '2']],
    ['Entrance south side → platform 1', ['entrance', /South side/], ['stop', 'train', '1']],
    ['Platform 3 → bus (Bahnhof)', ['stop', 'train', '3'], ['stop', 'bus', '', /Bahnhof$/]],
  ]],
  ['pfaeffikon', [
    ['Bus (Bahnhof) → platform 2', ['stop', 'bus', ''], ['stop', 'train', '2']],
    ['Platform 1 → platform 2', ['stop', 'train', '1'], ['stop', 'train', '2']],
    ['Entrance Zelglistrasse (underpass) → platform 1', ['entrance', /Zelglistrasse \(underpass/], ['stop', 'train', '1']],
    ['Platform 2 → entrance station building', ['stop', 'train', '2'], ['entrance', /Station building/]],
    ['Entrance Bahnhofstrasse (underpass) → platform 2', ['entrance', /Bahnhofstrasse \(underpass/], ['stop', 'train', '2']],
  ]],
  ['dietlikon', [
    ['Platform 1 → platform 3', ['stop', 'train', '1'], ['stop', 'train', '3']],
    ['Bus (Bahnhof West) → platform 2', ['stop', 'bus', ''], ['stop', 'train', '2']],
    ['Entrance Claridenstrasse → platform 1', ['entrance', /Claridenstrasse \(underpass/], ['stop', 'train', '1']],
    ['Platform 3 → entrance Bahnbrüggli, Dornenstrasse', ['stop', 'train', '3'], ['entrance', /Dornenstrasse/]],
    ['Entrance north underpass → platform 2', ['entrance', /North underpass/], ['stop', 'train', '2']],
  ]],
  ['duebendorf', [
    ['Bus (Bahnhof) → platform 3', ['stop', 'bus', '', /Bahnhof$/], ['stop', 'train', '3']],
    ['Platform 4 → bus (Bahnhof Nord)', ['stop', 'train', '4'], ['stop', 'bus', '', /Nord/]],
    ['Entrance north side (lift and stairs) → platform 3', ['entrance', /North side/], ['stop', 'train', '3']],
    ['Platform 4 → entrance path under the railway (west end)', ['stop', 'train', '4'], ['entrance', /west end/]],
    ['Entrance south-west (underpass) → bus (Bahnhof Nord)', ['entrance', /South-west/], ['stop', 'bus', '', /Nord/]],
  ]],
  ['meilen', [
    ['Bus (Bahnhof) → platform 2', ['stop', 'bus', ''], ['stop', 'train', '2']],
    ['Platform 3 → entrance north side', ['stop', 'train', '3'], ['entrance', /North side/]],
    ['Entrance Dorfstrasse (underpass) → platform 2', ['entrance', /Dorfstrasse \(underpass/], ['stop', 'train', '2']],
    ['Platform 2 → entrance Kirchgasse (west underpass)', ['stop', 'train', '2'], ['entrance', /^Kirchgasse/]],
  ]],
  ['staefa', [
    ['Bus (Bahnhof) → platform 3', ['stop', 'bus', ''], ['stop', 'train', '3']],
    ['Platform 4 → entrance foot and cycle tunnel (north)', ['stop', 'train', '4'], ['entrance', /tunnel \(north/]],
    ['Entrance Bahnweg (east underpass) → platform 3', ['entrance', /Bahnweg/], ['stop', 'train', '3']],
    ['Platform 4 → entrance foot and cycle tunnel (south)', ['stop', 'train', '4'], ['entrance', /tunnel \(south/]],
  ]],
  ['kloten', [
    ['Bus (Bahnhof) → platform 3', ['stop', 'bus', '', /Kloten, Bahnhof/], ['stop', 'train', '3']],
    ['Platform 4 → entrance south-east side (east underpass)', ['stop', 'train', '4'], ['entrance', /South-east side/]],
    ['Entrance north-west side (west underpass) → platform 3', ['entrance', /North-west side/], ['stop', 'train', '3']],
    ['Platform 4 → bus (Breitistrasse/Bahnhof)', ['stop', 'train', '4'], ['stop', 'bus', '', /Breitistrasse/]],
  ]],
  ['richterswil', [
    ['Bus (Bahnhof, A) → platform 2', ['stop', 'bus', 'A'], ['stop', 'train', '2']],
    ['Platform 1 → platform 2', ['stop', 'train', '1'], ['stop', 'train', '2']],
    ['Entrance Chrüzweg (forecourt) → platform 2', ['entrance', /Chrüzweg/], ['stop', 'train', '2']],
    ['Platform 2 → entrance Strandweg north-west', ['stop', 'train', '2'], ['entrance', /north-west/]],
  ]],
  ['maennedorf', [
    ['Bus (Bahnhof) → platform 1', ['stop', 'bus', '', /Männedorf, Bahnhof/], ['stop', 'train', '1']],
    ['Platform 1 → entrance Brunngasse south-west', ['stop', 'train', '1'], ['entrance', /Brunngasse \(south-west/]],
    ['Entrance Brunngasse north-east → platform 1', ['entrance', /Brunngasse \(north-east/], ['stop', 'train', '1']],
    ['Platform 1 → entrance Bahnhofstrasse', ['stop', 'train', '1'], ['entrance', /Bahnhofstrasse/]],
  ]],
  ['naenikon', [
    ['Bus (Bahnhof) → platform 2', ['stop', 'bus', ''], ['stop', 'train', '2']],
    ['Platform 1 → platform 2', ['stop', 'train', '1'], ['stop', 'train', '2']],
    ['Entrance Greifenseestrasse → platform 1', ['entrance', /^Greifenseestrasse/], ['stop', 'train', '1']],
    ['Platform 2 → entrance Stationsstrasse (north-east)', ['stop', 'train', '2'], ['entrance', /north-east\)$/]],
  ]],
  ['ruemlang', [
    ['Bus (Bahnhof) → platform 3', ['stop', 'bus', ''], ['stop', 'train', '3']],
    ['Entrance Bahnhofplatz → platform 4', ['entrance', /^Bahnhofplatz/], ['stop', 'train', '4']],
    ['Entrance Klotenerstrasse → platform 3', ['entrance', /^Klotenerstrasse/], ['stop', 'train', '3']],
    ['Platform 4 → entrance station building', ['stop', 'train', '4'], ['entrance', /^Bahnhofplatz/]],
  ]],
  ['uetikon', [
    ['Bus (Bahnhof) → platform 2', ['stop', 'bus', ''], ['stop', 'train', '2']],
    ['Platform 1 → platform 3', ['stop', 'train', '1'], ['stop', 'train', '3']],
    ['Entrance Weihernweg (lake side) → platform 1', ['entrance', /lake side/], ['stop', 'train', '1']],
    ['Platform 3 → entrance Weihernweg (north)', ['stop', 'train', '3'], ['entrance', /^Weihernweg \(north/]],
  ]],
  ['birmensdorf', [
    ['Bus (Bahnhof Süd) → platform 2', ['stop', 'bus', '', /Bahnhof Süd/], ['stop', 'train', '2']],
    ['Platform 1 → platform 2', ['stop', 'train', '1'], ['stop', 'train', '2']],
    ['Entrance bus station → platform 1', ['entrance', /^Bus station/], ['stop', 'train', '1']],
    ['Platform 2 → bus C (Bahnhof)', ['stop', 'train', '2'], ['stop', 'bus', 'C']],
  ]],
  ['kilchberg', [
    ['Bus (Bahnhof) → platform 2', ['stop', 'bus', ''], ['stop', 'train', '2']],
    ['Platform 1 → platform 2', ['stop', 'train', '1'], ['stop', 'train', '2']],
    ['Entrance Weinbergstrasse (footbridge) → platform 1', ['entrance', /footbridge/], ['stop', 'train', '1']],
    ['Platform 2 → entrance south underpass', ['stop', 'train', '2'], ['entrance', /^South underpass/]],
  ]],
  ['herrliberg', [
    ['Bus (Bahnhof) → platform 3', ['stop', 'bus', '', /Bahnhof$/], ['stop', 'train', '3']],
    ['Bus (Bahnhof West) → platform 2', ['stop', 'bus', '', /Bhf West/], ['stop', 'train', '2']],
    ['Entrance footbridge → platform 2', ['entrance', /^Footbridge/], ['stop', 'train', '2']],
    ['Platform 3 → bus (Bahnhof Ost)', ['stop', 'train', '3'], ['stop', 'bus', '', /Bhf Ost/]],
  ]],
  ['erlenbach', [
    ['Bus (Bahnhof, north-west) → platform 2', ['stop', 'bus', '', /north-west/], ['stop', 'train', '2']],
    ['Platform 3 → entrance Bahnhofstrasse (south, ramp)', ['stop', 'train', '3'], ['entrance', /^Bahnhofstrasse \(south/]],
    ['Entrance Drusbergstrasse → platform 2', ['entrance', /^Drusbergstrasse/], ['stop', 'train', '2']],
    ['Platform 2 → bus (Bahnhof, towards east)', ['stop', 'train', '2'], ['stop', 'bus', '', /towards east/]],
  ]],
  ['oberwinterthur', [
    ['Bus A (Bahnhof) → platform 3', ['stop', 'bus', 'A'], ['stop', 'train', '3']],
    ['Platform 4 → bus C (Bahnhof)', ['stop', 'train', '4'], ['stop', 'bus', 'C']],
    ['Entrance forecourt → platform 4', ['entrance', /^Forecourt/], ['stop', 'train', '4']],
    ['Platform 3 → entrance south underpass (east)', ['stop', 'train', '3'], ['entrance', /^South underpass \(east/]],
  ]],
  ['bonstetten', [
    ['Bus A (Bahnhof) → platform 2', ['stop', 'bus', 'A'], ['stop', 'train', '2']],
    ['Platform 3 → bus C (Bahnhof)', ['stop', 'train', '3'], ['stop', 'bus', 'C']],
    ['Entrance Stationsstrasse (north) → platform 3', ['entrance', /^Stationsstrasse/], ['stop', 'train', '3']],
    ['Platform 2 → entrance station building', ['stop', 'train', '2'], ['entrance', /^Station building/]],
  ]],
  ['dielsdorf', [
    ['Bus (Bahnhof) → platform 2', ['stop', 'bus', ''], ['stop', 'train', '2']],
    ['Platform 3 → entrance Niederhaslistrasse', ['stop', 'train', '3'], ['entrance', /^Niederhaslistrasse/]],
    ['Entrance station building → platform 2', ['entrance', /^Station building/], ['stop', 'train', '2']],
  ]],
  ['fehraltorf', [
    ['Bus (Bahnhof) → platform 2', ['stop', 'bus', ''], ['stop', 'train', '2']],
    ['Platform 1 → platform 2', ['stop', 'train', '1'], ['stop', 'train', '2']],
    ['Entrance south-west (Am Talbach) → platform 1', ['entrance', /^Forecourt/], ['stop', 'train', '1']],
    ['Platform 2 → entrance Bahnhofstrasse (east)', ['stop', 'train', '2'], ['entrance', /^Bahnhofstrasse/]],
  ]],
  ['rueschlikon', [
    ['Platform 1 → platform 2', ['stop', 'train', '1'], ['stop', 'train', '2']],
    ['Bus (Bahnhof) → platform 1', ['stop', 'bus', ''], ['stop', 'train', '1']],
    ['Entrance Pilgerweg → platform 2', ['entrance', /^Pilgerweg/], ['stop', 'train', '2']],
    ['Platform 2 → entrance Bahnhofstrasse (station building)', ['stop', 'train', '2'], ['entrance', /^Bahnhofstrasse \(station/]],
  ]],
  ['andelfingen', [
    ['Platform 1 → platform 2', ['stop', 'train', '1'], ['stop', 'train', '2']],
    ['Bus (Bahnhof) → platform 2', ['stop', 'bus', ''], ['stop', 'train', '2']],
    ['Entrance Ob der Gass → platform 1', ['entrance', /^Ob der Gass/], ['stop', 'train', '1']],
    ['Platform 2 → entrance east underpass (north side)', ['stop', 'train', '2'], ['entrance', /^East underpass/]],
  ]],
  ['buchs-daellikon', [
    ['Bus (Bahnhof) → entrance path from the north', ['stop', 'bus', ''], ['entrance', /^Path from the north/]],
    ['Entrance south side → platform 1', ['entrance', /^South side/], ['stop', 'train', '1']],
    ['Entrance path from the south → platform 1', ['entrance', /^Path from the south/], ['stop', 'train', '1']],
  ]],
  ['winterthur-seen', [
    ['Platform 1 → platform 2 (through the underpass)', ['stop', 'train', '1'], ['stop', 'train', '2']],
    ['Bus (Winterthur, Seen) → platform 2', ['stop', 'bus', ''], ['stop', 'train', '2']],
    ['Entrance east side (stairs) → platform 1', ['entrance', /^East side \(stairs/], ['stop', 'train', '1']],
    ['Entrance east side (ramp) → platform 1', ['entrance', /^East side \(ramp/], ['stop', 'train', '1']],
  ]],
  ['horgen-oberdorf', [
    ['Station building → platform 3 (underpass)', ['entrance', /^Station building/], ['stop', 'train', '3']],
    ['Bus (Bahnhof) → platform 4', ['stop', 'bus', ''], ['stop', 'train', '4']],
    ['Fabrikgasse → platform 3 (footbridge)', ['entrance', /^Fabrikgasse/], ['stop', 'train', '3']],
    ['Platform 2 → platform 3', ['stop', 'train', '2'], ['stop', 'train', '3']],
  ]],
  ['hedingen', [
    ['Entrance Bahnhofplatz → platform 2', ['entrance', /^Bahnhofplatz/], ['stop', 'train', '2']],
    ['Platform 1 → platform 2', ['stop', 'train', '1'], ['stop', 'train', '2']],
    ['Entrance Unterdorfstrasse (west) → platform 1', ['entrance', /^Unterdorfstrasse/], ['stop', 'train', '1']],
    ['Platform 2 → entrance Zwillikerstrasse (south-east)', ['stop', 'train', '2'], ['entrance', /^Zwillikerstrasse/]],
  ]],
  ['urdorf', [
    ['Entrance Stationsstrasse → platform 2', ['entrance', /^Stationsstrasse/], ['stop', 'train', '2']],
    ['Platform 1 → platform 2', ['stop', 'train', '1'], ['stop', 'train', '2']],
    ['Entrance Bahnhofstrasse (west) → platform 1', ['entrance', /^Bahnhofstrasse/], ['stop', 'train', '1']],
    ['Platform 1 → entrance east path (platform 2)', ['stop', 'train', '1'], ['entrance', /^East path/]],
  ]],
  ['illnau', [
    ['Bus (Illnau, Bahnhof, towards south-east) → platform 2', ['stop', 'bus', '', /south-east/], ['stop', 'train', '2']],
    ['Platform 1 → bus (Illnau, Bahnhof, towards north-west)', ['stop', 'train', '1'], ['stop', 'bus', '', /north-west/]],
    ['Platform 1 → platform 2', ['stop', 'train', '1'], ['stop', 'train', '2']],
    ['Entrance Stationsstrasse (south, underpass ramp) → platform 2', ['entrance', /^Stationsstrasse \(south, underpass/], ['stop', 'train', '2']],
  ]],
  ['opfikon', [
    ['Bus (Giebeleichstrasse, towards south-east) → platform 1', ['stop', 'bus', '', /Giebeleichstrasse, towards south-east/], ['stop', 'train', '1']],
    ['Platform 2 → bus (Giebeleichstrasse, towards north-west)', ['stop', 'train', '2'], ['stop', 'bus', '', /Giebeleichstrasse, towards north-west/]],
    ['Entrance Schaffhauserstrasse (north stairs) → platform 2', ['entrance', /^Schaffhauserstrasse \(north stairs/], ['stop', 'train', '2']],
    ['Platform 1 → bus (Schaffhauserstrasse, north-west side)', ['stop', 'train', '1'], ['stop', 'bus', '', /Schaffhauserstrasse, north-west/]],
  ]],
  ['eglisau', [
    ['Bus (Eglisau, Bahnhof) → platform 2', ['stop', 'bus', ''], ['stop', 'train', '2']],
    ['Platform 1 → platform 3', ['stop', 'train', '1'], ['stop', 'train', '3']],
    ['Entrance Station building (forecourt) → platform 2', ['entrance', /^Station building/], ['stop', 'train', '2']],
    ['Platform 3 → bus (Eglisau, Bahnhof)', ['stop', 'train', '3'], ['stop', 'bus', '']],
  ]],
  ['niederhasli', [
    ['Bus (Niederhasli, Bahnhof, towards east) → platform 1', ['stop', 'bus', '', /towards east/], ['stop', 'train', '1']],
    ['Entrance Seebruggstrasse (south underpass) → platform 1', ['entrance', /^Seebruggstrasse/], ['stop', 'train', '1']],
    ['Entrance Seestrasse (west footbridge) → platform 1', ['entrance', /^Seestrasse/], ['stop', 'train', '1']],
    ['Platform 1 → entrance Seebruggstrasse (south underpass)', ['stop', 'train', '1'], ['entrance', /^Seebruggstrasse/]],
  ]],
  ['uerikon', [
    ['Bus (Uerikon, Bahnhof, towards east) → platform 2', ['stop', 'bus', '', /towards east/], ['stop', 'train', '2']],
    ['Platform 3 → bus (Uerikon, Bahnhof, towards west)', ['stop', 'train', '3'], ['stop', 'bus', '', /towards west/]],
    ['Entrance Schoorensteig (south underpass) → platform 2', ['entrance', /^Schoorensteig/], ['stop', 'train', '2']],
    ['Platform 3 → entrance Rietlirain (south-west)', ['stop', 'train', '3'], ['entrance', /^Rietlirain/]],
  ]],
  ['urdorf-weihermatt', [
    ['Bus (Urdorf Weihermatt, Bahnhof) → platform 1', ['stop', 'bus', ''], ['stop', 'train', '1']],
    ['Bus (Urdorf Weihermatt, Bahnhof) → platform 2', ['stop', 'bus', ''], ['stop', 'train', '2']],
    ['Platform 1 → platform 2', ['stop', 'train', '1'], ['stop', 'train', '2']],
    ['Entrance Uetlibergweg (east ramp) → platform 2', ['entrance', /^Uetlibergweg/], ['stop', 'train', '2']],
  ]],
  ['elgg', [
    ['Bus (Elgg, Bahnhof, west bay) → platform 2', ['stop', 'bus', '', /west bay/], ['stop', 'train', '2']],
    ['Platform 3 → bus (Elgg, Bahnhof, east bay)', ['stop', 'train', '3'], ['stop', 'bus', '', /east bay/]],
    ['Platform 1 → platform 3', ['stop', 'train', '1'], ['stop', 'train', '3']],
    ['Entrance Stutzstrasse (north) → platform 2', ['entrance', /^Stutzstrasse/], ['stop', 'train', '2']],
  ]],
  ['marthalen', [
    ['Bus A → platform 1', ['stop', 'bus', 'A'], ['stop', 'train', '1']],
    ['Bus B → platform 2', ['stop', 'bus', 'B'], ['stop', 'train', '2']],
    ['Platform 1 → platform 2', ['stop', 'train', '1'], ['stop', 'train', '2']],
    ['Platform 2 → bus C', ['stop', 'train', '2'], ['stop', 'bus', 'C']],
  ]],
  ['rafz', [
    ['Bus (Rafz, Bahnhof, west bay) → platform 3', ['stop', 'bus', '', /west bay/], ['stop', 'train', '3']],
    ['Platform 4 → bus (Rafz, Bahnhof, east bay)', ['stop', 'train', '4'], ['stop', 'bus', '', /east bay/]],
    ['Entrance Station building (forecourt) → platform 3', ['entrance', /^Station building/], ['stop', 'train', '3']],
    ['Entrance Bahnhofstrasse (west) → platform 4', ['entrance', /^Bahnhofstrasse/], ['stop', 'train', '4']],
  ]],
  ['zollikon', [
    ['Bus (Zollikon, Bahnhof, towards north-west) → platform 2', ['stop', 'bus', '', /towards north-west/], ['stop', 'train', '2']],
    ['Platform 3 → bus (Zollikon, Bahnhof, south bay)', ['stop', 'train', '3'], ['stop', 'bus', '', /south bay/]],
    ['Bus (Zollikon, Bahnhof, north bay) → platform 2', ['stop', 'bus', '', /north bay/], ['stop', 'train', '2']],
    ['Entrance Annastrasse (lake side) → platform 3', ['entrance', /^Annastrasse/], ['stop', 'train', '3']],
  ]],
  ['huentwangen-wil', [
    ['Bus A → platform 3', ['stop', 'bus', 'A'], ['stop', 'train', '3']],
    ['Platform 4 → bus B', ['stop', 'train', '4'], ['stop', 'bus', 'B']],
    ['Bus C → platform 3', ['stop', 'bus', 'C'], ['stop', 'train', '3']],
    ['Entrance Bahnhofstrasse (west stairs) → platform 4', ['entrance', /^Bahnhofstrasse \(west stairs/], ['stop', 'train', '4']],
  ]],
  ['kuesnacht-goldbach', [
    ['Platform 1 → platform 2', ['stop', 'train', '1'], ['stop', 'train', '2']],
    ['Entrance Zürichstrasse → platform 2', ['entrance', /^Zürichstrasse/], ['stop', 'train', '2']],
    ['Entrance Kusenstrasse → platform 1', ['entrance', /^Kusenstrasse/], ['stop', 'train', '1']],
    ['Entrance Goldbacherstrasse → platform 2', ['entrance', /^Goldbacherstrasse/], ['stop', 'train', '2']],
    ['Entrance Boglerenstrasse → platform 1', ['entrance', /^Boglerenstrasse/], ['stop', 'train', '1']],
  ]],
  ['henggart', [
    ['Platform 1 → platform 2', ['stop', 'train', '1'], ['stop', 'train', '2']],
    ['Bus (towards north) → platform 2', ['stop', 'bus', '', /towards north/], ['stop', 'train', '2']],
    ['Platform 1 → bus (towards south)', ['stop', 'train', '1'], ['stop', 'bus', '', /towards south/]],
    ['Bus (towards west) → platform 1', ['stop', 'bus', '', /towards west/], ['stop', 'train', '1']],
  ]],
  ['niederglatt', [
    ['Bus (Niederglatt ZH, Bahnhof) → platform 5', ['stop', 'bus', ''], ['stop', 'train', '5']],
    ['Platform 6 → bus (Niederglatt ZH, Bahnhof)', ['stop', 'train', '6'], ['stop', 'bus', '']],
    ['Entrance Südstrasse → platform 6', ['entrance', /^Südstrasse/], ['stop', 'train', '6']],
    ['Entrance Bahnhofstrasse (north) → platform 5', ['entrance', /north underpass/], ['stop', 'train', '5']],
  ]],
  ['otelfingen', [
    ['Bus (Otelfingen, Bahnhof) → platform 1', ['stop', 'bus', ''], ['stop', 'train', '1']],
    ['Bus (Otelfingen, Bahnhof) → platform 2', ['stop', 'bus', ''], ['stop', 'train', '2']],
    ['Platform 1 → platform 2', ['stop', 'train', '1'], ['stop', 'train', '2']],
    ['Entrance Neue Riedstrasse → platform 1', ['entrance', /^Neue Riedstrasse/], ['stop', 'train', '1']],
  ]],
  ['seuzach', [
    ['Bus bay → platform 1', ['stop', 'bus', '', /bus bay/], ['stop', 'train', '1']],
    ['Bus bay → platform 2', ['stop', 'bus', '', /bus bay/], ['stop', 'train', '2']],
    ['Platform 2 → bus (Stationsstrasse)', ['stop', 'train', '2'], ['stop', 'bus', '', /Stationsstrasse/]],
    ['Entrance Bahnstrasse (38 steps) → platform 1', ['entrance', /^Bahnstrasse/], ['stop', 'train', '1']],
  ]],
  ['knonau', [
    ['Bus (towards north) → platform 1', ['stop', 'bus', '', /towards north/], ['stop', 'train', '1']],
    ['Bus (towards south) → platform 2', ['stop', 'bus', '', /towards south/], ['stop', 'train', '2']],
    ['Platform 1 → platform 2', ['stop', 'train', '1'], ['stop', 'train', '2']],
    ['Entrance Zürichstrasse → platform 1', ['entrance', /^Zürichstrasse/], ['stop', 'train', '1']],
  ]],
  ['steinmaur', [
    ['Bus (towards north) → platform 1', ['stop', 'bus', '', /towards north/], ['stop', 'train', '1']],
    ['Platform 1 → bus (towards south)', ['stop', 'train', '1'], ['stop', 'bus', '', /towards south/]],
    ['Bus (towards west) → platform 1', ['stop', 'bus', '', /towards west/], ['stop', 'train', '1']],
    ['Entrance Burgweg (north underpass) → platform 1', ['entrance', /^Burgweg/], ['stop', 'train', '1']],
  ]],
  ['winkel-am-zuerichsee', [
    ['Platform 1 → platform 2', ['stop', 'train', '1'], ['stop', 'train', '2']],
    ['Bus (towards north) → platform 2', ['stop', 'bus', '', /towards north/], ['stop', 'train', '2']],
    ['Platform 1 → bus (towards south)', ['stop', 'train', '1'], ['stop', 'bus', '', /towards south/]],
    ['Bus (towards north) → bus (towards south)', ['stop', 'bus', '', /towards north/], ['stop', 'bus', '', /towards south/]],
  ]],
  ['winterthur-wallrueti', [
    ['Entrance Stofflerenweg / Arvenweg (east underpass) → platform 1', ['entrance', /^Stofflerenweg/], ['stop', 'train', '1']],
    ['Entrance Eibenweg / Arvenweg (east) → platform 1', ['entrance', /^Eibenweg/], ['stop', 'train', '1']],
    ['Entrance Guggenbühlstrasse / Stofflerenweg (west) → platform 1', ['entrance', /^Guggenbühlstrasse \/ Stofflerenweg/], ['stop', 'train', '1']],
    ['Platform 1 → entrance Guggenbühlstrasse (north-west)', ['stop', 'train', '1'], ['entrance', /^Guggenbühlstrasse \(north-west/]],
  ]],
  ['glattfelden', [
    ['Bus (Glattfelden, Bahnhof) → platform 1', ['stop', 'bus', ''], ['stop', 'train', '1']],
    ['Platform 2 → bus (Glattfelden, Bahnhof)', ['stop', 'train', '2'], ['stop', 'bus', '']],
    ['Entrance Stationsweg (west) → platform 1', ['entrance', /^Stationsweg/], ['stop', 'train', '1']],
    ['Entrance Stationsstrasse (east stairs) → platform 2', ['entrance', /east stairs/], ['stop', 'train', '2']],
  ]],
  ['winterthur-hegi', [
    ['Bus (westbound) → platform 1', ['stop', 'bus', '', /westbound/], ['stop', 'train', '1']],
    ['Bus (eastbound) → platform 2', ['stop', 'bus', '', /eastbound/], ['stop', 'train', '2']],
    ['Platform 1 → platform 2', ['stop', 'train', '1'], ['stop', 'train', '2']],
    ['Entrance Ohrbühlstrasse (north) → platform 1', ['entrance', /north underpass/], ['stop', 'train', '1']],
  ]],
  ['samstagern', [
    ['Bus (eastbound) → platform 1', ['stop', 'bus', '', /eastbound/], ['stop', 'train', '1']],
    ['Bus (westbound) → platform 2', ['stop', 'bus', '', /westbound/], ['stop', 'train', '2']],
    ['Bus (south-east bay) → platform 3', ['stop', 'bus', '', /south-east bay/], ['stop', 'train', '3']],
    ['Platform 1 → platform 2', ['stop', 'train', '1'], ['stop', 'train', '2']],
  ]],
  ['feldbach', [
    ['Bus (bus bay) → platform 2', ['stop', 'bus', '', /bus bay/], ['stop', 'train', '2']],
    ['Bus (Bahnhofstrasse north-east) → platform 3', ['stop', 'bus', '', /north-east/], ['stop', 'train', '3']],
    ['Platform 2 → platform 3', ['stop', 'train', '2'], ['stop', 'train', '3']],
    ['Entrance Rütigass bridge → platform 2', ['entrance', /^Rütigass/], ['stop', 'train', '2']],
  ]],
  ['au-zh', [
    ['Bus (northbound) → platform 3', ['stop', 'bus', '', /northbound/], ['stop', 'train', '3']],
    ['Bus (southbound) → platform 4', ['stop', 'bus', '', /southbound/], ['stop', 'train', '4']],
    ['Entrance Seeweg → platform 4', ['entrance', /^Seeweg/], ['stop', 'train', '4']],
    ['Entrance Riedhofstrasse → platform 3', ['entrance', /^Riedhofstrasse/], ['stop', 'train', '3']],
  ]],
  ['sennhof-kyburg', [
    ['Platform 1 → platform 2', ['stop', 'train', '1'], ['stop', 'train', '2']],
    ['Bus (towards north) → platform 2', ['stop', 'bus', '', /towards north/], ['stop', 'train', '2']],
    ['Bus (towards south) → platform 1', ['stop', 'bus', '', /towards south/], ['stop', 'train', '1']],
    ['Platform 2 → bus (towards south)', ['stop', 'train', '2'], ['stop', 'bus', '', /towards south/]],
  ]],
  ['wiesendangen', [
    ['Bus (towards north-east) → platform 2', ['stop', 'bus', '', /towards north-east/], ['stop', 'train', '2']],
    ['Platform 3 → bus (towards south-west)', ['stop', 'train', '3'], ['stop', 'bus', '', /towards south-west/]],
    ['Entrance South-east underpass → platform 3', ['entrance', /^South-east underpass/], ['stop', 'train', '3']],
    ['Entrance P+R car park (north-west) → platform 2', ['entrance', /^P\+R car park/], ['stop', 'train', '2']],
  ]],
  ['niederweningen-dorf', [
    ['Entrance Alte Dorfstrasse (south underpass) → platform 1', ['entrance', /^Alte Dorfstrasse/], ['stop', 'train', '1']],
    ['Entrance Alte Stationsstrasse (north) → platform 1', ['entrance', /^Alte Stationsstrasse \(north/], ['stop', 'train', '1']],
    ['Entrance Surbsteig (east) → platform 1', ['entrance', /^Surbsteig/], ['stop', 'train', '1']],
    ['Platform 1 → entrance Alte Dorfstrasse (south underpass)', ['stop', 'train', '1'], ['entrance', /^Alte Dorfstrasse/]],
  ]],
  ['rikon', [
    ['Platform 1 → platform 2', ['stop', 'train', '1'], ['stop', 'train', '2']],
    ['Bus (towards south-east) → platform 1', ['stop', 'bus', '', /towards south-east/], ['stop', 'train', '1']],
    ['Bus (towards west) → platform 2', ['stop', 'bus', '', /towards west/], ['stop', 'train', '2']],
    ['Entrance South side (along tracks) → platform 1', ['entrance', /^South side/], ['stop', 'train', '1']],
  ]],
  ['dachsen', [
    ['Platform 1 → platform 2', ['stop', 'train', '1'], ['stop', 'train', '2']],
    ['Bus (towards north) → platform 2', ['stop', 'bus', '', /towards north\)/], ['stop', 'train', '2']],
    ['Bus (towards north-west, Dorfstrasse) → platform 1', ['stop', 'bus', '', /towards north-west/], ['stop', 'train', '1']],
    ['Entrance Hindergartenstrasse (west underpass) → platform 1', ['entrance', /^Hindergartenstrasse \(west/], ['stop', 'train', '1']],
  ]],
  ['burghalden', [
    ['Platform 1 → platform 2', ['stop', 'train', '1'], ['stop', 'train', '2']],
    ['Entrance Burghaldenstrasse (lift & stairs) → platform 2', ['entrance', /^Burghaldenstrasse/], ['stop', 'train', '2']],
    ['Entrance Haberächerliweg (south-east underpass) → platform 1', ['entrance', /^Haberächerliweg/], ['stop', 'train', '1']],
    ['Entrance Feldstrasse (north-west stairs) → platform 1', ['entrance', /^Feldstrasse/], ['stop', 'train', '1']],
  ]],
  ['kemptthal', [
    ['Bus (east bay) → platform 2', ['stop', 'bus', '', /east bay/], ['stop', 'train', '2']],
    ['Bus (west bay) → platform 3', ['stop', 'bus', '', /west bay/], ['stop', 'train', '3']],
    ['Entrance Chämtweg (east) → platform 3', ['entrance', /^Chämtweg/], ['stop', 'train', '3']],
    ['Entrance Winterthurerstrasse (west) → platform 2', ['entrance', /Winterthurerstrasse \(west/], ['stop', 'train', '2']],
  ]],
  ['aathal', [
    ['Entrance station forecourt → platform 1', ['entrance', /^Station forecourt/], ['stop', 'train', '1']],
    ['Entrance Gstalderstrasse (station access) → platform 2', ['entrance', /station access/], ['stop', 'train', '2']],
    ['Entrance Gstalderstrasse bridge (south-east) → platform 1', ['entrance', /Gstalderstrasse bridge/], ['stop', 'train', '1']],
    ['Platform 2 → entrance Gstalderstrasse bridge (south-east)', ['stop', 'train', '2'], ['entrance', /Gstalderstrasse bridge/]],
  ]],
  ['otelfingen-golfpark', [
    ['Entrance Golfpark parking (north) → platform 1', ['entrance', /parking \(north/], ['stop', 'train', '1']],
    ['Entrance Golfpark (south underpass) → platform 1', ['entrance', /south underpass/], ['stop', 'train', '1']],
    ['Platform 1 → entrance Golfpark (south underpass)', ['stop', 'train', '1'], ['entrance', /south underpass/]],
    ['Entrance Golfpark (south underpass) → entrance Golfpark parking (north)', ['entrance', /south underpass/], ['entrance', /parking \(north/]],
  ]],
  ['winterthur-toess', [
    ['Bus (Stationsstrasse north) → platform 2', ['stop', 'bus', '', /Stationsstrasse north/], ['stop', 'train', '2']],
    ['Platform 2 → platform 4', ['stop', 'train', '2'], ['stop', 'train', '4']],
    ['Bus (Freiestrasse south) → platform 3', ['stop', 'bus', '', /Freiestrasse south/], ['stop', 'train', '3']],
    ['Bus (Freiestrasse east) → platform 4', ['stop', 'bus', '', /Freiestrasse east/], ['stop', 'train', '4']],
  ]],
  ['raeterschen', [
    ['Platform 1 → platform 2', ['stop', 'train', '1'], ['stop', 'train', '2']],
    ['Bus (towards west, St. Gallerstrasse) → platform 2', ['stop', 'bus', '', /towards west/], ['stop', 'train', '2']],
    ['Bus (towards east, St. Gallerstrasse) → platform 1', ['stop', 'bus', '', /towards east/], ['stop', 'train', '1']],
    ['Entrance Stationsstrasse (north stairs) → platform 1', ['entrance', /^Stationsstrasse/], ['stop', 'train', '1']],
    ['Entrance Im Heidenloch (north ramp) → platform 1', ['entrance', /^Im Heidenloch/], ['stop', 'train', '1']],
  ]],
  ['raemismuehle-zell', [
    ['Bus (Bahnhofplatz) → platform 1', ['stop', 'bus', ''], ['stop', 'train', '1']],
    ['Entrance Tösstalstrasse (north-east stairs) → platform 1', ['entrance', /^Tösstalstrasse \(north-east stairs/], ['stop', 'train', '1']],
    ['Entrance Tösstalstrasse (north-east ramp) → platform 1', ['entrance', /^Tösstalstrasse \(north-east ramp/], ['stop', 'train', '1']],
    ['Entrance Tösstalstrasse (north-east stairs) → bus', ['entrance', /^Tösstalstrasse \(north-east stairs/], ['stop', 'bus', '']],
  ]],
  ['stammheim', [
    ['Platform 1 → platform 2', ['stop', 'train', '1'], ['stop', 'train', '2']],
    ['Bus (Stammheim, Bahnhof) → platform 1', ['stop', 'bus', ''], ['stop', 'train', '1']],
    ['Bus (Stammheim, Bahnhof) → platform 2', ['stop', 'bus', ''], ['stop', 'train', '2']],
    ['Entrance Bahnhofstrasse / Bus stop (north) → platform 2', ['entrance', /^Bahnhofstrasse \/ Bus stop/], ['stop', 'train', '2']],
  ]],
  ['schottikon', [
    ['Platform 1 → platform 2', ['stop', 'train', '1'], ['stop', 'train', '2']],
    ['Bus (Schottikon, Bahnhof) → platform 1', ['stop', 'bus', ''], ['stop', 'train', '1']],
    ['Bus (Schottikon, Bahnhof) → platform 2', ['stop', 'bus', ''], ['stop', 'train', '2']],
    ['Entrance Stegackerstrasse (north) → platform 1', ['entrance', /^Stegackerstrasse \(north\)/], ['stop', 'train', '1']],
    ['Entrance Schottikerstrasse (platform 2) → platform 1', ['entrance', /^Schottikerstrasse/], ['stop', 'train', '1']],
  ]],
  ['tann-duernten', [
    ['Platform 1 → platform 2', ['stop', 'train', '1'], ['stop', 'train', '2']],
    ['Entrance Hauptstrasse (north) → platform 1', ['entrance', /^Hauptstrasse \(north\)/], ['stop', 'train', '1']],
    ['Entrance Hauptstrasse (north) → platform 2', ['entrance', /^Hauptstrasse \(north\)/], ['stop', 'train', '2']],
    ['Entrance Alte Tannerstrasse (north-west) → platform 2', ['entrance', /^Alte Tannerstrasse \(north-west\)/], ['stop', 'train', '2']],
    ['Entrance Alte Tannerstrasse (south-west) → platform 1', ['entrance', /^Alte Tannerstrasse \(south-west\)/], ['stop', 'train', '1']],
  ]],
  ['reutlingen', [
    ['Entrance Randbühlstrasse (south-west) → platform 1', ['entrance', /^Randbühlstrasse \(south-west\)/], ['stop', 'train', '1']],
    ['Entrance Randbühlstrasse (north-west) → platform 1', ['entrance', /^Randbühlstrasse \(north-west\)/], ['stop', 'train', '1']],
    ['Entrance Randbühlstrasse (north-east) → platform 1', ['entrance', /^Randbühlstrasse \(north-east\)/], ['stop', 'train', '1']],
    ['Entrance Reutlingerstrasse (west stairs) → platform 1', ['entrance', /^Reutlingerstrasse/], ['stop', 'train', '1']],
  ]],
  ['langwiesen', [
    ['Bus (towards east) → platform 1', ['stop', 'bus', '', /towards east/], ['stop', 'train', '1']],
    ['Bus (east stop) → platform 1', ['stop', 'bus', '', /east stop/], ['stop', 'train', '1']],
    ['Entrance Bahnstrasse (south underpass) → platform 1', ['entrance', /^Bahnstrasse \(south/], ['stop', 'train', '1']],
    ['Entrance Hauptstrasse (north crossing) → platform 1', ['entrance', /^Hauptstrasse \(north/], ['stop', 'train', '1']],
    ['Entrance Bahnstrasse (south underpass) → bus (east stop)', ['entrance', /^Bahnstrasse \(south/], ['stop', 'bus', '', /east stop/]],
  ]],
  ['saland', [
    ['Platform 1 → platform 2', ['stop', 'train', '1'], ['stop', 'train', '2']],
    ['Bus (towards north) → platform 2', ['stop', 'bus', '', /towards north/], ['stop', 'train', '2']],
    ['Bus (towards south) → platform 1', ['stop', 'bus', '', /towards south/], ['stop', 'train', '1']],
    ['Platform 2 → bus (towards south)', ['stop', 'train', '2'], ['stop', 'bus', '', /towards south/]],
    ['Entrance Tösstalstrasse (south crossing) → platform 1', ['entrance', /south crossing/], ['stop', 'train', '1']],
  ]],
  ['grueenfeld', [
    ['Entrance Frohbergstrasse / Eselweidweg → platform 1', ['entrance', /^Frohbergstrasse \/ Eselweidweg/], ['stop', 'train', '1']],
    ['Entrance Reesstrasse / Reesweg (south-east stairs) → platform 1', ['entrance', /^Reesstrasse/], ['stop', 'train', '1']],
    ['Platform 1 → entrance Reesstrasse / Reesweg (south-east stairs)', ['stop', 'train', '1'], ['entrance', /^Reesstrasse/]],
    ['Entrance Eselweidweg (north) → entrance Reesstrasse / Reesweg (south-east stairs)', ['entrance', /^Eselweidweg/], ['entrance', /^Reesstrasse/]],
  ]],
  ['adliswil', [
    ['Bus A (Adliswil, Bahnhof) → platform 2', ['stop', 'bus', 'A'], ['stop', 'train', '2']],
    ['Bus C (Adliswil, Bahnhof) → platform 3', ['stop', 'bus', 'C'], ['stop', 'train', '3']],
    ['Entrance Bahnhofplatz (east) → platform 2', ['entrance', /^Bahnhofplatz/], ['stop', 'train', '2']],
    ['Entrance Zipfelweg (west stairs) → platform 3', ['entrance', /^Zipfelweg/], ['stop', 'train', '3']],
    ['Entrance Sonnenbergfussweg (west ramp) → bus B', ['entrance', /^Sonnenbergfussweg/], ['stop', 'bus', 'B']],
  ]],
  ['langnau-gattikon', [
    ['Platform 1 → platform 2', ['stop', 'train', '1'], ['stop', 'train', '2']],
    ['Bus (Langnau-Gattikon, Bahnhof) → platform 3', ['stop', 'bus', ''], ['stop', 'train', '3']],
    ['Entrance South-east ramp (east side) → platform 1', ['entrance', /^South-east ramp/], ['stop', 'train', '1']],
    ['Entrance North-east ramp (east side) → platform 2', ['entrance', /^North-east ramp/], ['stop', 'train', '2']],
    ['Entrance Langnau village (west ramp) → platform 2', ['entrance', /west ramp/], ['stop', 'train', '2']],
  ]],
  ['sood-oberleimbach', [
    ['Entrance Soodstrasse (east forecourt) → platform 1', ['entrance', /east forecourt/], ['stop', 'train', '1']],
    ['Entrance Bürgliweg (west footbridge) → platform 1', ['entrance', /^Bürgliweg/], ['stop', 'train', '1']],
    ['Entrance West forecourt (footbridge tower) → platform 1', ['entrance', /^West forecourt/], ['stop', 'train', '1']],
    ['Bus (Adliswil, Sood) → platform 1', ['stop', 'bus', ''], ['stop', 'train', '1']],
  ]],
  ['wildpark-hoefli', [
    ['Entrance Zelgweg (west ramp) → platform 1', ['entrance', /^Zelgweg/], ['stop', 'train', '1']],
    ['Entrance Sihltalstrasse (west stairs) → platform 1', ['entrance', /^Sihltalstrasse/], ['stop', 'train', '1']],
    ['Entrance Sihluferweg / Stirnemannsteg → platform 1', ['entrance', /^Sihluferweg/], ['stop', 'train', '1']],
  ]],
  ['sihlau', [
    ['Entrance Sihlaustrasse (south-west) → platform 1', ['entrance', /south-west/], ['stop', 'train', '1']],
    ['Bus (Adliswil, Sihlau) → platform 1', ['stop', 'bus', ''], ['stop', 'train', '1']],
    ['Entrance Sihl riverbank (north-east underpass) → bus', ['entrance', /^Sihl riverbank/], ['stop', 'bus', '']],
    ['Entrance Sihlstrasse / Bus stop (north-east) → platform 1', ['entrance', /^Sihlstrasse/], ['stop', 'train', '1']],
  ]],
  ['biel', [
    ['Platform 1 → platform 9', ['stop', 'train', '1'], ['stop', 'train', '9']],
    ['Platform 4 → platform 11 (ASm)', ['stop', 'train', '4'], ['stop', 'train', '11']],
    ['Bus A (Bahnhof/Gare) → platform 6', ['stop', 'bus', 'A'], ['stop', 'train', '6']],
    ['Platform 2 → bus S (Carterminal)', ['stop', 'train', '2'], ['stop', 'bus', 'S']],
    ['Entrance Bahnhof-Passage (west underpass) → platform 7', ['entrance', /west underpass/], ['stop', 'train', '7']],
  ]],
  ['renens', [
    ['Platform 1 → platform 7', ['stop', 'train', '1'], ['stop', 'train', '7']],
    ['Platform 3 → Renens-Gare (m1)', ['stop', 'train', '3'], ['stop', 'train', '', /m1/]],
    ['Bus A (Place de la Gare) → platform 4', ['stop', 'bus', 'A'], ['stop', 'train', '4']],
    ['Bus K (Rue de Crissier) → platform 2', ['stop', 'bus', 'K'], ['stop', 'train', '2']],
    ['Bus D (gare/Epenex) → platform 5', ['stop', 'bus', 'D'], ['stop', 'train', '5']],
  ]],
  ['st-gallen', [
    ['Platform 1 → platform 6', ['stop', 'train', '1'], ['stop', 'train', '6']],
    ['Platform 4 → platform 11 (AB)', ['stop', 'train', '4'], ['stop', 'train', '11']],
    ['Bus B (Bahnhofplatz) → platform 5', ['stop', 'bus', 'B'], ['stop', 'train', '5']],
    ['Bus K (Kornhausstrasse) → platform 2', ['stop', 'bus', 'K'], ['stop', 'train', '2']],
    ['Entrance Lagerstrasse (West underpass ramp) → platform 3', ['entrance', /Lagerstrasse/], ['stop', 'train', '3']],
  ]],
  ['zug', [
    ['Platform 2 → platform 6', ['stop', 'train', '2'], ['stop', 'train', '6']],
    ['Platform 4 → platform 7', ['stop', 'train', '4'], ['stop', 'train', '7']],
    ['Bus (Metalli/Bahnhof A) → platform 3', ['stop', 'bus', 'A'], ['stop', 'train', '3']],
    ['Bus (Metalli/Bahnhof C) → platform 1', ['stop', 'bus', 'C'], ['stop', 'train', '1']],
    ['Bus (Bahnhofplatz, towards north) → platform 5', ['stop', 'bus', '', /Bahnhofplatz.*north/], ['stop', 'train', '5']],
    ['Bus (Landis & Gyr/Bahnhof, towards east) → platform 4', ['stop', 'bus', '', /Landis.*east/], ['stop', 'train', '4']],
    ['Entrance Bahnhofplatz (main hall) → platform 7', ['entrance', /^Bahnhofplatz/], ['stop', 'train', '7']],
  ]],
  ['baden', [
    ['Platform 1 → platform 5', ['stop', 'train', '1'], ['stop', 'train', '5']],
    ['Platform 2 → platform 4', ['stop', 'train', '2'], ['stop', 'train', '4']],
    ['Entrance Bahnhofplatz (Metro Shop) → platform 3', ['entrance', /^Bahnhofplatz/], ['stop', 'train', '3']],
    ['Bus (Postautostation D) → platform 4', ['stop', 'bus', 'D'], ['stop', 'train', '4']],
    ['Bus (Bahnhof Ost K) → platform 2', ['stop', 'bus', 'K'], ['stop', 'train', '2']],
    ['Bus (Bahnhof West U) → platform 1', ['stop', 'bus', 'U'], ['stop', 'train', '1']],
    ['Entrance Unterführung Sterk (west) → platform 2', ['entrance', /^Unterführung Sterk \(west\)/], ['stop', 'train', '2']],
  ]],
  ['rapperswil', [
    ['Platform 1 → platform 6', ['stop', 'train', '1'], ['stop', 'train', '6']],
    ['Platform 2 → platform 5', ['stop', 'train', '2'], ['stop', 'train', '5']],
    ['Bus (Rapperswil SG, Bahnhof) → platform 4', ['stop', 'bus', '', /Rapperswil SG, Bahnhof\b/], ['stop', 'train', '4']],
    ['Bus (Bahnhof Süd, towards west) → platform 3', ['stop', 'bus', '', /Bahnhof Süd.*west/], ['stop', 'train', '3']],
    ['Bus (Bahnhof Süd, towards east) → platform 7', ['stop', 'bus', '', /Bahnhof Süd.*east/], ['stop', 'train', '7']],
    ['Entrance Bahnhofplatz (north ramp) → platform 6', ['entrance', /^Bahnhofplatz \(north ramp\)/], ['stop', 'train', '6']],
    ['Entrance Fischmarktplatz (west underpass) → platform 2', ['entrance', /^Fischmarktplatz/], ['stop', 'train', '2']],
  ]],
  ['lugano', [
    ['Platform 1 → platform 4', ['stop', 'train', '1'], ['stop', 'train', '4']],
    ['Platform 2 → platform 11 (Lugano FLP)', ['stop', 'train', '2'], ['stop', 'train', '11']],
    ['Bus A (Piazzale della Stazione) → platform 3', ['stop', 'bus', 'A'], ['stop', 'train', '3']],
    ['Bus C (Stazione Nord) → platform 2', ['stop', 'bus', 'C'], ['stop', 'train', '2']],
    ['Entrance Via Paolo Regazzoni (Besso tunnel east) → platform 3', ['entrance', /Via Paolo Regazzoni/], ['stop', 'train', '3']],
  ]],
  ['thun', [
    ['Platform 1 → platform 5', ['stop', 'train', '1'], ['stop', 'train', '5']],
    ['Platform 2 → platform 16', ['stop', 'train', '2'], ['stop', 'train', '16']],
    ['Bus A (Bahnhofplatz) → platform 4', ['stop', 'bus', 'A'], ['stop', 'train', '4']],
    ['Platform 3 → bus X (Seefeldstrasse)', ['stop', 'train', '3'], ['stop', 'bus', 'X']],
    ['Platform 2 → Thun (See) (boat quay)', ['stop', 'train', '2'], ['stop', 'boat', '']],
  ]],
  ['fribourg', [
    ['Platform 1 → platform 5', ['stop', 'train', '1'], ['stop', 'train', '5']],
    ['Bus K (Gare routière) → platform 3', ['stop', 'bus', 'K'], ['stop', 'train', '3']],
    ['Bus A (Place de la Gare) → platform 4', ['stop', 'bus', 'A'], ['stop', 'train', '4']],
    ['Bus (Richemond/gare, towards east) → platform 2', ['stop', 'bus', '', /Richemond\/gare \(towards east\)/], ['stop', 'train', '2']],
    ['Entrance Esplanade de l\'Ancienne-Gare (south-east) → platform 4', ['entrance', /Esplanade/], ['stop', 'train', '4']],
  ]],
  ['neuchatel', [
    ['Platform 1 → platform 6', ['stop', 'train', '1'], ['stop', 'train', '6']],
    ['Platform 3 → Neuchâtel-gare (FUNI)', ['stop', 'train', '3'], ['stop', 'train', '', /FUNI/]],
    ['Bus A (gare sud) → platform 4', ['stop', 'bus', 'A', /gare sud/], ['stop', 'train', '4']],
    ['Bus B (gare nord) → platform 2', ['stop', 'bus', 'B', /gare nord/], ['stop', 'train', '2']],
    ['Entrance Rue de la Côte (east footbridge) → platform 1', ['entrance', /^Rue de la Côte \(east/], ['stop', 'train', '1']],
  ]],
  ['lenzburg', [
    ['Platform 1 → platform 7', ['stop', 'train', '1'], ['stop', 'train', '7']],
    ['Platform 2 → platform 6', ['stop', 'train', '2'], ['stop', 'train', '6']],
    ['Bus A (Bahnhof) → platform 4', ['stop', 'bus', 'A'], ['stop', 'train', '4']],
    ['Bus E (Bahnhof) → platform 1', ['stop', 'bus', 'E'], ['stop', 'train', '1']],
    ['Entrance Breitfeldstrasse (east underpass north) → bus F', ['entrance', /east underpass north/], ['stop', 'bus', 'F']],
  ]],
  ['vevey', [
    ['Platform 1 → platform 4', ['stop', 'train', '1'], ['stop', 'train', '4']],
    ['Platform 2 → platform 7 (MVR)', ['stop', 'train', '2'], ['stop', 'train', '7']],
    ['Bus C (Vevey, gare) → platform 1', ['stop', 'bus', 'C'], ['stop', 'train', '1']],
    ['Bus M (P+R/gare) → platform 5 (MVR)', ['stop', 'bus', 'M'], ['stop', 'train', '5']],
    ['Entrance Place de la Gare (main underpass) → platform 2', ['entrance', /main underpass/], ['stop', 'train', '2']],
  ]],
  ['schaffhausen', [
    ['Platform 1 → platform 6', ['stop', 'train', '1'], ['stop', 'train', '6']],
    ['Bus A (Bahnhof) → platform 4', ['stop', 'bus', 'A'], ['stop', 'train', '4']],
    ['Bus (Bahnhof Nord) → platform 2', ['stop', 'bus', '', /Bahnhof Nord.*west/], ['stop', 'train', '2']],
    ['Bus (Spitalstrasse) → platform 1', ['stop', 'bus', '', /Spitalstrasse/], ['stop', 'train', '1']],
    ['Entrance Löwengässchen → platform 5', ['entrance', /Löwengässchen/], ['stop', 'train', '5']],
  ]],
  ['brugg', [
    ['Platform 1 → platform 5', ['stop', 'train', '1'], ['stop', 'train', '5']],
    ['Bus A (Bahnhof/Zentrum) → platform 3', ['stop', 'bus', 'A'], ['stop', 'train', '3']],
    ['Bus B (Bahnhof/Zentrum) → platform 4', ['stop', 'bus', 'B'], ['stop', 'train', '4']],
    ['Bus I (Bahnhof/Campus) → platform 2', ['stop', 'bus', 'I'], ['stop', 'train', '2']],
    ['Entrance Neumarkt (escalator) → platform 5', ['entrance', /Neumarkt/], ['stop', 'train', '5']],
  ]],
  ['visp', [
    ['Platform 1 (MGB) → platform 6 (SBB)', ['stop', 'train', '1'], ['stop', 'train', '6']],
    ['Platform 2 (MGB) → platform 5 (SBB)', ['stop', 'train', '2'], ['stop', 'train', '5']],
    ['Bus A (Bahnhof Süd) → platform 4', ['stop', 'bus', 'A'], ['stop', 'train', '4']],
    ['Bus O (Bahnhof Süd) → platform 7', ['stop', 'bus', 'O'], ['stop', 'train', '7']],
    ['Bus (Bahnhof Nord) → platform 3 (MGB)', ['stop', 'bus', '', /Bahnhof Nord.*north-west/], ['stop', 'train', '3']],
  ]],
  ['brig', [
    ['Platform 1 (SBB) → platform 8 (SBB)', ['stop', 'train', '1'], ['stop', 'train', '8']],
    ['Platform 11 (MGB) → platform 4 (SBB)', ['stop', 'train', '11'], ['stop', 'train', '4']],
    ['Platform 14 (MGB) → platform 7 (SBB)', ['stop', 'train', '14'], ['stop', 'train', '7']],
    ['Bus A (Bahnhof) → platform 6 (SBB)', ['stop', 'bus', 'A'], ['stop', 'train', '6']],
    ['Entrance Nordausgang → bus J (Bahnhof)', ['entrance', /Nordausgang/], ['stop', 'bus', 'J']],
  ]],
  ['pfaeffikon-sz', [
    ['Platform 2 → platform 6', ['stop', 'train', '2'], ['stop', 'train', '6']],
    ['Platform 3 → platform 7', ['stop', 'train', '3'], ['stop', 'train', '7']],
    ['Bus A (Bahnhof) → platform 5', ['stop', 'bus', 'A'], ['stop', 'train', '5']],
    ['Bus H (Bahnhof) → platform 7', ['stop', 'bus', 'H'], ['stop', 'train', '7']],
    ['Entrance Kanalweg (north stairs) → bus D (Bahnhof)', ['entrance', /Kanalweg \(north stairs/], ['stop', 'bus', 'D']],
  ]],
  ['ziegelbruecke', [
    ['Platform 5 → platform 10', ['stop', 'train', '5'], ['stop', 'train', '10']],
    ['Platform 6 → platform 8', ['stop', 'train', '6'], ['stop', 'train', '8']],
    ['Bus A (Bahnhof Süd) → platform 9', ['stop', 'bus', 'A'], ['stop', 'train', '9']],
    ['Bus D (Bahnhof Süd) → platform 7', ['stop', 'bus', 'D'], ['stop', 'train', '7']],
    ['Bus (Bahnhof Nord) → platform 5', ['stop', 'bus', '', /Bahnhof Nord/], ['stop', 'train', '5']],
  ]],
  ['nyon', [
    ['Platform 1 → platform 3', ['stop', 'train', '1'], ['stop', 'train', '3']],
    ['Platform 2 → NStCM platform 21', ['stop', 'train', '2'], ['stop', 'train', '21']],
    ['Bus B (Nyon, gare) → NStCM platform 22', ['stop', 'bus', 'B'], ['stop', 'train', '22']],
    ['Bus A (Nyon, gare) → platform 2', ['stop', 'bus', 'A'], ['stop', 'train', '2']],
    ['Entrance Place de la Gare (south underpass) → Bus D', ['entrance', /south underpass/], ['stop', 'bus', 'D']],
  ]],
  ['bellinzona', [
    ['Platform 1 → platform 4', ['stop', 'train', '1'], ['stop', 'train', '4']],
    ['Platform 2 → platform 6', ['stop', 'train', '2'], ['stop', 'train', '6']],
    ['Bus A (Bellinzona, Stazione) → platform 3', ['stop', 'bus', 'A'], ['stop', 'train', '3']],
    ['Bus D (Bellinzona, Stazione) → platform 1', ['stop', 'bus', 'D'], ['stop', 'train', '1']],
    ['Entrance Via Henri Guisan (North footbridge) → Bus C', ['entrance', /North footbridge/], ['stop', 'bus', 'C']],
  ]],
  ['yverdon', [
    ['Platform 1 → platform 3', ['stop', 'train', '1'], ['stop', 'train', '3']],
    ['Platform 2 → TRAVYS platform 13', ['stop', 'train', '2'], ['stop', 'train', '13']],
    ['Bus A (Yverdon-les-Bains, gare) → platform 2', ['stop', 'bus', 'A'], ['stop', 'train', '2']],
    ['Bus E (Yverdon-les-Bains, gare) → TRAVYS platform 14', ['stop', 'bus', 'E'], ['stop', 'train', '14']],
    ['Entrance Avenue de Grandson (west underpass) → Bus R', ['entrance', /West underpass/], ['stop', 'bus', 'R']],
  ]],
  ['solothurn', [
    ['Platform 1 → platform 9 (RBS)', ['stop', 'train', '1'], ['stop', 'train', '9']],
    ['Platform 5 → platform 21 (ASm)', ['stop', 'train', '5'], ['stop', 'train', '21']],
    ['Bus C (Hauptbahnhof) → platform 2', ['stop', 'bus', 'C'], ['stop', 'train', '2']],
    ['Bus Z (Zuchwilerstr./Bhf) → platform 6', ['stop', 'bus', 'Z'], ['stop', 'train', '6']],
    ['Entrance Dornacherplatz Nord (north ramp) → platform 10 (RBS)', ['entrance', /Dornacherplatz Nord/], ['stop', 'train', '10']],
  ]],
  ['montreux', [
    ['Platform 1 (SBB) → platform 5 (MOB)', ['stop', 'train', '1'], ['stop', 'train', '5']],
    ['Platform 3 (SBB) → platform 8 (MVR)', ['stop', 'train', '3'], ['stop', 'train', '8']],
    ['Bus A (Montreux, gare) → platform 4', ['stop', 'bus', 'A'], ['stop', 'train', '4']],
    ['Bus C (Escaliers de la Gare, Grand-Rue) → platform 1', ['stop', 'bus', 'C'], ['stop', 'train', '1']],
    ['Bus F (rue de la Gare) → platform 6 (MOB)', ['stop', 'bus', 'F'], ['stop', 'train', '6']],
  ]],
  ['morges', [
    ['Platform 1 (SBB) → platform 5 (MBC/BAM)', ['stop', 'train', '1'], ['stop', 'train', '5']],
    ['Platform 2 (SBB) → platform 6 (MBC/BAM)', ['stop', 'train', '2'], ['stop', 'train', '6']],
    ['Bus A (Morges, gare) → platform 3', ['stop', 'bus', 'A'], ['stop', 'train', '3']],
    ['Bus F (Morges, gare) → platform 4', ['stop', 'bus', 'F'], ['stop', 'train', '4']],
    ['Bus Z (Place de la Gare) → platform 1', ['stop', 'bus', 'Z'], ['stop', 'train', '1']],
  ]],
  ['frauenfeld', [
    ['Platform 1 (SBB) → platform 3 (SBB)', ['stop', 'train', '1'], ['stop', 'train', '3']],
    ['Platform 11 (FWB) → platform 2 (SBB)', ['stop', 'train', '11'], ['stop', 'train', '2']],
    ['Platform 12 (FWB) → platform 3 (SBB)', ['stop', 'train', '12'], ['stop', 'train', '3']],
    ['Bus A (Bahnhof) → platform 2 (SBB)', ['stop', 'bus', 'A'], ['stop', 'train', '2']],
    ['Entrance Kurzdorf / Murg → bus E (Bahnhof)', ['entrance', /Kurzdorf/], ['stop', 'bus', 'E']],
  ]],
  ['wil-sg', [
    ['Platform 1 (SBB) → platform 6 (SBB)', ['stop', 'train', '1'], ['stop', 'train', '6']],
    ['Platform 11 (FWB) → platform 3 (SBB)', ['stop', 'train', '11'], ['stop', 'train', '3']],
    ['Platform 12 (FWB) → platform 5 (SBB)', ['stop', 'train', '12'], ['stop', 'train', '5']],
    ['Bus A (Bahnhof) → platform 4 (SBB)', ['stop', 'bus', 'A'], ['stop', 'train', '4']],
    ['Bus A (Bahnhof Süd) → bus N (Bahnhof)', ['stop', 'bus', 'A', /Bahnhof Süd/], ['stop', 'bus', 'N']],
  ]],
  ['weinfelden', [
    ['Platform 1 → platform 5', ['stop', 'train', '1'], ['stop', 'train', '5']],
    ['Platform 3 → platform 5', ['stop', 'train', '3'], ['stop', 'train', '5']],
    ['Bus A (Bahnhof) → platform 4', ['stop', 'bus', 'A'], ['stop', 'train', '4']],
    ['Bus E (Bahnhof) → platform 3', ['stop', 'bus', 'E'], ['stop', 'train', '3']],
    ['Bus BBZ (Schützenstrasse) → platform 1', ['stop', 'bus', 'BBZ'], ['stop', 'train', '1']],
  ]],
  ['spiez', [
    ['Platform 1 → platform 5', ['stop', 'train', '1'], ['stop', 'train', '5']],
    ['Platform 2 → platform 4', ['stop', 'train', '2'], ['stop', 'train', '4']],
    ['Bus A (Spiez, Bahnhof) → platform 3', ['stop', 'bus', 'A'], ['stop', 'train', '3']],
    ['Bus E (Bahnhofplatz) → platform 5', ['stop', 'bus', 'E'], ['stop', 'train', '5']],
    ['Entrance Obere Bahnhofstrasse (west underpass) → Bus C', ['entrance', /west underpass/], ['stop', 'bus', 'C']],
  ]],
  ['burgdorf', [
    ['Platform 1 → platform 5', ['stop', 'train', '1'], ['stop', 'train', '5']],
    ['Platform 11 → platform 3', ['stop', 'train', '11'], ['stop', 'train', '3']],
    ['Bus A (Burgdorf, Bahnhof) → platform 4', ['stop', 'bus', 'A'], ['stop', 'train', '4']],
    ['Bus C (Burgdorf, Bahnhof) → platform 2', ['stop', 'bus', 'C'], ['stop', 'train', '2']],
    ['Bus (Burgdorf, Poststrasse, towards east) → platform 5', ['stop', 'bus', '', /Poststrasse \(towards east\)/], ['stop', 'train', '5']],
  ]],
  ['interlaken-ost', [
    ['Platform 1 (BOB) → platform 8 (SBB/BLS)', ['stop', 'train', '1'], ['stop', 'train', '8']],
    ['Platform 4 (ZB) → platform 10 (BOB)', ['stop', 'train', '4'], ['stop', 'train', '10']],
    ['Bus A (Interlaken Ost, Bahnhof) → platform 7', ['stop', 'bus', 'A'], ['stop', 'train', '7']],
    ['Bus C (Untere Bönigstrasse) → platform 3 (ZB)', ['stop', 'bus', 'C'], ['stop', 'train', '3']],
    ['Platform 7 (SBB/BLS) → Interlaken Ost (See) (ferry pier)', ['stop', 'train', '7'], ['stop', 'boat', '']],
  ]],
  ['sion', [
    ['Platform 1 → platform 3', ['stop', 'train', '1'], ['stop', 'train', '3']],
    ['Bus A (Sion, poste/gare) → platform 2', ['stop', 'bus', 'A'], ['stop', 'train', '2']],
    ['Bus L (Gare Bus Sédunois) → platform 3', ['stop', 'bus', 'L'], ['stop', 'train', '3']],
    ['Bus (Sion, gare sud) → platform 1', ['stop', 'bus', '', /gare sud/], ['stop', 'train', '1']],
    ['Entrance Gare Sud → Bus J (Sion, poste/gare)', ['entrance', /Gare Sud/], ['stop', 'bus', 'J']],
  ]],
  ['sargans', [
    ['Platform 2 → platform 6', ['stop', 'train', '2'], ['stop', 'train', '6']],
    ['Platform 4 → platform 7', ['stop', 'train', '4'], ['stop', 'train', '7']],
    ['Bus A (Sargans, Bahnhof) → platform 3', ['stop', 'bus', 'A', /Bahnhof$/], ['stop', 'train', '3']],
    ['Bus A (Sargans, Bahnhof Süd) → platform 5', ['stop', 'bus', 'A', /Bahnhof Süd/], ['stop', 'train', '5']],
    ['Entrance East exit (P+Rail) → Bus F (Sargans, Bahnhof)', ['entrance', /East exit/], ['stop', 'bus', 'F']],
  ]],
  ['arth-goldau', [
    ['Platform 2 → platform 8', ['stop', 'train', '2'], ['stop', 'train', '8']],
    ['Platform 4 → Rigibahn platform 11', ['stop', 'train', '4'], ['stop', 'train', '11']],
    ['Bus A (Arth-Goldau, Bahnhof) → Rigibahn platform 12', ['stop', 'bus', 'A'], ['stop', 'train', '12']],
    ['Bus D (Arth-Goldau, Bahnhof) → platform 6', ['stop', 'bus', 'D'], ['stop', 'train', '6']],
    ['Entrance North exit (Centralstrasse) → Bus B (Arth-Goldau, Bahnhof)', ['entrance', /North exit/], ['stop', 'bus', 'B']],
  ]],
  ['liestal', [
    ['Platform 1 (SBB) → platform 5 (WB line 19)', ['stop', 'train', '1'], ['stop', 'tram', '5']],
    ['Platform 40 (SBB) → platform 3 (SBB)', ['stop', 'train', '40'], ['stop', 'train', '3']],
    ['Bus A (Bahnhof) → platform 4 (SBB)', ['stop', 'bus', 'A'], ['stop', 'train', '4']],
    ['Bus M (Bahnhof) → platform 2 (SBB)', ['stop', 'bus', 'M'], ['stop', 'train', '2']],
    ['Bus Bahnhof Süd → platform 1 (SBB)', ['stop', 'bus', '', /Bahnhof Süd/], ['stop', 'train', '1']],
  ]],
  ['muttenz', [
    ['Platform 1 → platform 4', ['stop', 'train', '1'], ['stop', 'train', '4']],
    ['Platform 2 → platform 4', ['stop', 'train', '2'], ['stop', 'train', '4']],
    ['Bus A (Bahnhof) → platform 3', ['stop', 'bus', 'A'], ['stop', 'train', '3']],
    ['Bus D (Bahnhof) → platform 4', ['stop', 'bus', 'D'], ['stop', 'train', '4']],
    ['Entrance Bahnhofplatz East → bus B (Bahnhof)', ['entrance', /Bahnhofplatz East/], ['stop', 'bus', 'B']],
  ]],
  ['pratteln', [
    ['Platform 1 → platform 7', ['stop', 'train', '1'], ['stop', 'train', '7']],
    ['Platform 2 → platform 5', ['stop', 'train', '2'], ['stop', 'train', '5']],
    ['Bus A (Bahnhof Nord) → platform 4', ['stop', 'bus', 'A'], ['stop', 'train', '4']],
    ['Bus C (Bahnhof Süd) → platform 5', ['stop', 'bus', 'C'], ['stop', 'train', '5']],
    ['Tram 14 E (Bahnhofstrasse) → platform 2', ['stop', 'tram', 'E'], ['stop', 'train', '2']],
  ]],
  ['rotkreuz', [
    ['Platform 1 → platform 6', ['stop', 'train', '1'], ['stop', 'train', '6']],
    ['Platform 2 → platform 5', ['stop', 'train', '2'], ['stop', 'train', '5']],
    ['Bus A (Bahnhof Nord) → platform 3', ['stop', 'bus', 'A'], ['stop', 'train', '3']],
    ['Bus C (Bahnhof Süd) → platform 6', ['stop', 'bus', 'C'], ['stop', 'train', '6']],
    ['Entrance Suurstoffi (East Passerelle north) → Bus D (Bahnhof Süd)', ['entrance', /Suurstoffi/], ['stop', 'bus', 'D']],
  ]],
  ['baar', [
    ['Platform 1 → platform 3', ['stop', 'train', '1'], ['stop', 'train', '3']],
    ['Platform 2 → platform 1', ['stop', 'train', '2'], ['stop', 'train', '1']],
    ['Bus A (Baar, Bahnhof) → platform 2', ['stop', 'bus', 'A'], ['stop', 'train', '2']],
    ['Bus E (Baar, Bahnhof) → platform 3', ['stop', 'bus', 'E'], ['stop', 'train', '3']],
    ['Entrance Bahnhof-Park (underpass north-west) → Bus C', ['entrance', /Bahnhof-Park/], ['stop', 'bus', 'C']],
  ]],
  ['sursee', [
    ['Platform 1 → platform 3', ['stop', 'train', '1'], ['stop', 'train', '3']],
    ['Platform 2 → platform 1', ['stop', 'train', '2'], ['stop', 'train', '1']],
    ['Bus A (Sursee, Bahnhof) → platform 2', ['stop', 'bus', 'A'], ['stop', 'train', '2']],
    ['Bus C (Sursee, Bahnhof) → platform 3', ['stop', 'bus', 'C'], ['stop', 'train', '3']],
    ['Entrance Pilatusstrasse North (NW underpass) → Bus F', ['entrance', /Pilatusstrasse North/], ['stop', 'bus', 'F']],
  ]],
  ['romanshorn', [
    ['Platform 1 → platform 5', ['stop', 'train', '1'], ['stop', 'train', '5']],
    ['Platform 3 → platform 4', ['stop', 'train', '3'], ['stop', 'train', '4']],
    ['Bus A (Romanshorn, Bahnhof) → platform 5', ['stop', 'bus', 'A'], ['stop', 'train', '5']],
    ['Platform 2 → Romanshorn (See)', ['stop', 'train', '2'], ['stop', 'boat', '', /\(See\)/]],
    ['Platform 4 → Romanshorn Autoquai', ['stop', 'train', '4'], ['stop', 'boat', '', /Autoquai/]],
  ]],
  ['kreuzlingen', [
    ['Platform 1 → platform 3', ['stop', 'train', '1'], ['stop', 'train', '3']],
    ['Bus A (Kreuzlingen, Bahnhof) → platform 2', ['stop', 'bus', 'A'], ['stop', 'train', '2']],
    ['Bus D (Kreuzlingen, Bahnhof) → platform 3', ['stop', 'bus', 'D'], ['stop', 'train', '3']],
    ['Bus Bahnhofstrasse (Kreuzlingen, Bahnhof) → platform 2', ['stop', 'bus', '', /Kreuzlingen, Bahnhof/], ['stop', 'train', '2']],
    ['Entrance Schoderbach / North → Bus B (Kreuzlingen, Bahnhof)', ['entrance', /Schoderbach/], ['stop', 'bus', 'B']],
  ]],
  ['rorschach', [
    ['Platform 1 (RHB/SBB) → platform 5', ['stop', 'train', '1'], ['stop', 'train', '5']],
    ['Platform 2 → platform 4', ['stop', 'train', '2'], ['stop', 'train', '4']],
    ['Bus Bahnhofplatz → platform 3', ['stop', 'bus', '', /Bahnhofplatz/], ['stop', 'train', '3']],
    ['Platform 4 → Bus A (Hauptbahnhof Süd)', ['stop', 'train', '4'], ['stop', 'bus', 'A']],
    ['Bus B (Hauptbahnhof Süd) → platform 1 (RHB/SBB)', ['stop', 'bus', 'B'], ['stop', 'train', '1']],
  ]],
  ['zofingen', [
    ['Platform 1 → platform 3', ['stop', 'train', '1'], ['stop', 'train', '3']],
    ['Platform 40 → platform 2', ['stop', 'train', '40'], ['stop', 'train', '2']],
    ['Bus A (Bahnhof) → platform 2', ['stop', 'bus', 'A'], ['stop', 'train', '2']],
    ['Bus (Bahnhofplatz) → platform 3', ['stop', 'bus', '', /Bahnhofplatz/], ['stop', 'train', '3']],
    ['Bus (Bahnhofunterführung) → platform 1', ['stop', 'bus', '', /Bahnhofunterführung/], ['stop', 'train', '1']],
  ]],
  ['langenthal', [
    ['Platform 1 → platform 3', ['stop', 'train', '1'], ['stop', 'train', '3']],
    ['Platform 2 → ASm platform 5', ['stop', 'train', '2'], ['stop', 'train', '5']],
    ['Platform 14 → ASm platform 4', ['stop', 'train', '14'], ['stop', 'train', '4']],
    ['Bus A (Bahnhof) → platform 2', ['stop', 'bus', 'A'], ['stop', 'train', '2']],
    ['Entrance North plaza → platform 13', ['entrance', /North plaza/], ['stop', 'train', '13']],
  ]],
  ['wettingen', [
    ['Platform 1 → platform 3', ['stop', 'train', '1'], ['stop', 'train', '3']],
    ['Platform 4 → platform 5', ['stop', 'train', '4'], ['stop', 'train', '5']],
    ['Bus A (Bahnhofplatz) → platform 4', ['stop', 'bus', 'A'], ['stop', 'train', '4']],
    ['Bus C (Bahnhofplatz) → platform 5', ['stop', 'bus', 'C'], ['stop', 'train', '5']],
    ['Bus (Wettingen Bahnhof) → platform 3', ['stop', 'bus', '', /Wettingen, Bahnhof \(towards north-west\)/], ['stop', 'train', '3']],
  ]],
  ['locarno', [
    ['Platform 1 (SBB) → platform 11 (Locarno FART)', ['stop', 'train', '1'], ['stop', 'train', '11']],
    ['Platform 3 (SBB) → platform 21 (Locarno FART)', ['stop', 'train', '3'], ['stop', 'train', '21']],
    ['Bus A (Locarno, Stazione) → platform 11 (Locarno FART)', ['stop', 'bus', 'A'], ['stop', 'train', '11']],
    ['Bus C (Locarno, Piazza Stazione) → platform 2 (SBB)', ['stop', 'bus', 'C'], ['stop', 'train', '2']],
    ['Entrance Via San Gottardo (NE lift & stairs) → Bus S', ['entrance', /Via San Gottardo/], ['stop', 'bus', 'S']],
  ]],
  ['mendrisio', [
    ['Platform 1 → platform 5', ['stop', 'train', '1'], ['stop', 'train', '5']],
    ['Platform 2 → platform 4', ['stop', 'train', '2'], ['stop', 'train', '4']],
    ['Bus A (Mendrisio, Stazione) → platform 3', ['stop', 'bus', 'A'], ['stop', 'train', '3']],
    ['Bus B (Mendrisio, Stazione) → platform 5', ['stop', 'bus', 'B'], ['stop', 'train', '5']],
    ['Entrance USI Campus plaza (north underpass west) → Bus A', ['entrance', /USI Campus plaza/], ['stop', 'bus', 'A']],
  ]],
  ['chiasso', [
    ['Platform 1 → platform 4', ['stop', 'train', '1'], ['stop', 'train', '4']],
    ['Platform 11 → platform 6', ['stop', 'train', '11'], ['stop', 'train', '6']],
    ['Bus A (Chiasso, Stazione) → platform 5', ['stop', 'bus', 'A'], ['stop', 'train', '5']],
    ['Bus D (Chiasso, Stazione) → platform 4', ['stop', 'bus', 'D'], ['stop', 'train', '4']],
    ['Entrance Via Giuseppe Motta East → Bus C', ['entrance', /Via Giuseppe Motta East/], ['stop', 'bus', 'C']],
  ]],
  ['martigny', [
    ['Platform 1 → platform 3', ['stop', 'train', '1'], ['stop', 'train', '3']],
    ['Platform 40 (TMR MC) → platform 2', ['stop', 'train', '40'], ['stop', 'train', '2']],
    ['Platform 41 (TMR MC) → platform 50 (TMR MO)', ['stop', 'train', '41'], ['stop', 'train', '50']],
    ['Bus (Martigny, gare) → platform 2', ['stop', 'bus', '', /Martigny, gare/], ['stop', 'train', '2']],
    ['Entrance North underpass → platform 50 (TMR MO)', ['entrance', /North underpass/], ['stop', 'train', '50']],
  ]],
  ['sierre', [
    ['Platform 1 → platform 3', ['stop', 'train', '1'], ['stop', 'train', '3']],
    ['Platform 2 → Bus B (Sierre/Siders, gare routière)', ['stop', 'train', '2'], ['stop', 'bus', 'B']],
    ['Bus H (Sierre/Siders, gare routière) → platform 1', ['stop', 'bus', 'H'], ['stop', 'train', '1']],
    ['Bus A (Place de la gare) → Bus A (Hôtel de Ville/gare)', ['stop', 'bus', 'A', /Place de la gare/], ['stop', 'bus', 'A', /Hôtel de Ville/]],
    ['Entrance Rue de la Monderèche → platform 3', ['entrance', /Monderèche/], ['stop', 'train', '3']],
  ]],
  ['aigle', [
    ['Platform 1 → platform 3', ['stop', 'train', '1'], ['stop', 'train', '3']],
    ['Platform 2 → platform 13 (TPC)', ['stop', 'train', '2'], ['stop', 'train', '13']],
    ['Platform 11 (TPC) → platform 16 (TPC)', ['stop', 'train', '11'], ['stop', 'train', '16']],
    ['Bus A (Aigle, gare) → platform 2', ['stop', 'bus', 'A'], ['stop', 'train', '2']],
    ['Entrance Chemin de Novassalles (west underpass) → Bus F (Aigle, gare)', ['entrance', /Novassalles \(west underpass/], ['stop', 'bus', 'F']],
  ]],
  ['landquart', [
    ['Platform 2 (SBB) → platform 6 (RhB)', ['stop', 'train', '2'], ['stop', 'train', '6']],
    ['Platform 4 (SBB) → platform 8 (RhB)', ['stop', 'train', '4'], ['stop', 'train', '8']],
    ['Bus A (Landquart, Bahnhof) → platform 3', ['stop', 'bus', 'A'], ['stop', 'train', '3']],
    ['Bus D (Landquart, Bahnhof) → platform 5 (RhB)', ['stop', 'bus', 'D'], ['stop', 'train', '5']],
    ['Platform 2 (SBB) → Bus (Landquart, Outlet Nord)', ['stop', 'train', '2'], ['stop', 'bus', '', /Outlet Nord/]],
  ]],
  ['buchs-sg', [
    ['Platform 1 → platform 4', ['stop', 'train', '1'], ['stop', 'train', '4']],
    ['Platform 2 → platform 3', ['stop', 'train', '2'], ['stop', 'train', '3']],
    ['Bus A (Buchs SG, Bahnhof) → platform 4', ['stop', 'bus', 'A'], ['stop', 'train', '4']],
    ['Bus H (Buchs SG, Bahnhof) → platform 2', ['stop', 'bus', 'H'], ['stop', 'train', '2']],
    ['Bus (Buchs SG, Bahnhof Nord) → platform 3', ['stop', 'bus', '', /Bahnhof Nord/], ['stop', 'train', '3']],
  ]],
  ['gossau-sg', [
    ['Platform 1 (SBB) → platform 4 (SBB)', ['stop', 'train', '1'], ['stop', 'train', '4']],
    ['Platform 3 (SBB) → AB platform 11', ['stop', 'train', '3'], ['stop', 'train', '11']],
    ['Platform 1 (SBB) → AB platform 12', ['stop', 'train', '1'], ['stop', 'train', '12']],
    ['Bus E (Gossau SG, Bahnhof) → platform 3', ['stop', 'bus', 'E'], ['stop', 'train', '3']],
    ['Bus (Gossau SG, Bahnhof) → AB platform 11', ['stop', 'bus', '', /Gossau SG, Bahnhof/], ['stop', 'train', '11']],
  ]],
  ['la-chaux-de-fonds', [
    ['Platform 1 (CJ) → platform 6 (SBB)', ['stop', 'train', '1'], ['stop', 'train', '6']],
    ['Platform 2 (TRN) → platform 4 (SBB)', ['stop', 'train', '2'], ['stop', 'train', '4']],
    ['Bus A (La Chaux-de-Fonds, gare) → platform 5', ['stop', 'bus', 'A'], ['stop', 'train', '5']],
    ['Bus J (Av. L-Robert) → platform 3', ['stop', 'bus', 'J'], ['stop', 'train', '3']],
    ['Entrance Rue du Commerce (south lift) → Bus E', ['entrance', /Rue du Commerce/], ['stop', 'bus', 'E']],
  ]],
  ['delemont', [
    ['Platform 1 → platform 5', ['stop', 'train', '1'], ['stop', 'train', '5']],
    ['Platform 2 → platform 4', ['stop', 'train', '2'], ['stop', 'train', '4']],
    ['Bus A (Delémont, gare) → platform 3', ['stop', 'bus', 'A'], ['stop', 'train', '3']],
    ['Bus Z (Delémont, gare) → Bus (Delémont, gare CFF sud)', ['stop', 'bus', 'Z'], ['stop', 'bus', '', /gare CFF sud/]],
    ['Bus (Delémont, gare CFF sud) → platform 2', ['stop', 'bus', '', /gare CFF sud/], ['stop', 'train', '2']],
  ]],
  ['emmenbruecke', [
    ['Platform 1 → platform 3', ['stop', 'train', '1'], ['stop', 'train', '3']],
    ['Platform 2 → Bus G (Emmenbrücke, Bahnhof)', ['stop', 'train', '2'], ['stop', 'bus', 'G']],
    ['Bus H (Emmenbrücke, Bahnhof) → Bus J (Bahnhof Ost)', ['stop', 'bus', 'H'], ['stop', 'bus', 'J']],
    ['Bus A (Bahnhof Süd) → platform 2', ['stop', 'bus', 'A'], ['stop', 'train', '2']],
    ['Bus D (Bahnhof Süd) → Bus J (Bahnhof Ost)', ['stop', 'bus', 'D'], ['stop', 'bus', 'J']],
  ]],
  ['basel-bad', [
    ['Platform 2 → platform 11', ['stop', 'train', '2'], ['stop', 'train', '11']],
    ['Platform 5 → Tram C (Badischer Bahnhof)', ['stop', 'train', '5'], ['stop', 'tram', 'C']],
    ['Tram G (Rosentalstrasse) → platform 7', ['stop', 'tram', 'G'], ['stop', 'train', '7']],
    ['Bus A (Schwarzwaldallee) → platform 9', ['stop', 'bus', 'A'], ['stop', 'train', '9']],
    ['Entrance Bahnhofplatz (main hall) → Bus F', ['entrance', /main hall/], ['stop', 'bus', 'F']],
  ]],
  ['rheinfelden', [
    ['Platform 3 → platform 4', ['stop', 'train', '3'], ['stop', 'train', '4']],
    ['Bus (south side) → platform 3', ['stop', 'bus', '', /south side/], ['stop', 'train', '3']],
    ['Bus (towards north-east) → platform 4', ['stop', 'bus', '', /towards north-east/], ['stop', 'train', '4']],
    ['Bus (towards south-west) → platform 3', ['stop', 'bus', '', /towards south-west/], ['stop', 'train', '3']],
    ['Entrance Feldschlösschenstrasse → platform 4', ['entrance', /Feldschlösschenstrasse/], ['stop', 'train', '4']],
  ]],
  ['dornach-arlesheim', [
    ['Platform 2 → platform 3', ['stop', 'train', '2'], ['stop', 'train', '3']],
    ['Platform 2 → Tram G (BLT Tram 10)', ['stop', 'train', '2'], ['stop', 'tram', 'G']],
    ['Tram H (BLT Tram 10) → platform 3', ['stop', 'tram', 'H'], ['stop', 'train', '3']],
    ['Bus A (Dornach, Bahnhof) → platform 3', ['stop', 'bus', 'A'], ['stop', 'train', '3']],
    ['Bus F (Dornach, Bahnhof) → Tram K (BLT Tram 10)', ['stop', 'bus', 'F'], ['stop', 'tram', 'K']],
  ]],
  ['lancy-pont-rouge', [
    ['Platform 1 → platform 2', ['stop', 'train', '1'], ['stop', 'train', '2']],
    ['Platform 1 → Tram 17 A (Lancy-Pont-Rouge, gare)', ['stop', 'train', '1'], ['stop', 'tram', 'A']],
    ['Bus C (Lancy-Pont-Rouge, gare) → platform 2', ['stop', 'bus', 'C'], ['stop', 'train', '2']],
    ['Tram 15/17 F (gare/Etoile) → platform 1', ['stop', 'tram', 'F'], ['stop', 'train', '1']],
    ['Bus H (gare/Etoile) → Tram 17 B (Lancy-Pont-Rouge, gare)', ['stop', 'bus', 'H'], ['stop', 'tram', 'B']],
  ]],
  ['grenchen-sued', [
    ['Platform 1 → platform 3', ['stop', 'train', '1'], ['stop', 'train', '3']],
    ['Platform 2 → Bus A (Grenchen Süd, Bahnhof)', ['stop', 'train', '2'], ['stop', 'bus', 'A']],
    ['Bus B (Grenchen Süd, Bahnhof) → platform 3', ['stop', 'bus', 'B'], ['stop', 'train', '3']],
    ['Bus C (Grenchen Süd, Bahnhof) → Bus D (Grenchen Süd, Bahnhof)', ['stop', 'bus', 'C'], ['stop', 'bus', 'D']],
    ['Entrance Riedernstrasse (south underpass) → Bus A', ['entrance', /Riedernstrasse/], ['stop', 'bus', 'A']],
  ]],
  ['grenchen-nord', [
    ['Platform 1 → platform 3', ['stop', 'train', '1'], ['stop', 'train', '3']],
    ['Platform 2 → Bus (Grenchen Nord, Bahnhof south side)', ['stop', 'train', '2'], ['stop', 'bus', '', /south side/]],
    ['Bus (Grenchen Nord, Bahnhof north side) → platform 3', ['stop', 'bus', '', /north side/], ['stop', 'train', '3']],
    ['Entrance Simplonstrasse (west underpass ramp) → Bus (south side)', ['entrance', /Simplonstrasse \(west underpass ramp\)/], ['stop', 'bus', '', /south side/]],
    ['Entrance Simplonstrasse North → platform 1', ['entrance', /Simplonstrasse North/], ['stop', 'train', '1']],
  ]],
  ['lyss', [
    ['Platform 1 → platform 5', ['stop', 'train', '1'], ['stop', 'train', '5']],
    ['Platform 2 → Bus A (Lyss, Bahnhof)', ['stop', 'train', '2'], ['stop', 'bus', 'A']],
    ['Bus D (Lyss, Bahnhof) → platform 4', ['stop', 'bus', 'D'], ['stop', 'train', '4']],
    ['Platform 3 → Bus (Lyss, Bahnhof Ost towards south-west)', ['stop', 'train', '3'], ['stop', 'bus', '', /Bahnhof Ost \(towards south-west\)/]],
    ['Bus (Lyss, Bahnhof station front) → Bus (Lyss, Bahnhof Ost towards north-east)', ['stop', 'bus', '', /^Lyss, Bahnhof$/], ['stop', 'bus', '', /Bahnhof Ost \(towards north-east\)/]],
  ]],
  ['interlaken-west', [
    ['Platform 1 → platform 2', ['stop', 'train', '1'], ['stop', 'train', '2']],
    ['Platform 2 → Interlaken West (See) (ferry pier)', ['stop', 'train', '2'], ['stop', 'boat', '', /Interlaken West \(See\)/]],
    ['Bus A (Interlaken West, Bahnhof) → platform 2', ['stop', 'bus', 'A'], ['stop', 'train', '2']],
    ['Bus H (Interlaken West, Bahnhof) → Interlaken West (See)', ['stop', 'bus', 'H'], ['stop', 'boat', '', /Interlaken West \(See\)/]],
    ['Bus K (Interlaken, Rugenparkstrasse) → platform 1', ['stop', 'bus', 'K'], ['stop', 'train', '1']],
  ]],
  ['lauterbrunnen', [
    ['Platform 1 → platform 4', ['stop', 'train', '1'], ['stop', 'train', '4']],
    ['Platform 2 → BLM Seilbahn 1 (Grütschalp)', ['stop', 'train', '2'], ['stop', 'cable', '1']],
    ['Platform 4 → Bus (Lauterbrunnen, Bahnhof, towards south)', ['stop', 'train', '4'], ['stop', 'bus', '', /towards south/]],
    ['Platform 1 → Coach terminal CAR', ['stop', 'train', '1'], ['stop', 'bus', 'CAR']],
    ['BLM Seilbahn 1 → Bus (Lauterbrunnen, Bahnhof, towards north)', ['stop', 'cable', '1'], ['stop', 'bus', '', /towards north/]],
  ]],
  ['ostermundigen', [
    ['Platform 1 → platform 2', ['stop', 'train', '1'], ['stop', 'train', '2']],
    ['Platform 1 → Bus B (Bernstrasse West)', ['stop', 'train', '1'], ['stop', 'bus', 'B']],
    ['Bus A (Ostermundigen, Bahnhof) → platform 2', ['stop', 'bus', 'A'], ['stop', 'train', '2']],
    ['Bus D (Ostermundigen, Bahnhof) → platform 3', ['stop', 'bus', 'D'], ['stop', 'train', '3']],
    ['Bus (Ostermundigen, Bahnhof) → platform 1', ['stop', 'bus', '', /Ostermundigen, Bahnhof/], ['stop', 'train', '1']],
  ]],
  ['wohlen-ag', [
    ['Platform 2 (SBB) → platform 11 (AVA)', ['stop', 'train', '2'], ['stop', 'train', '11']],
    ['Platform 3 (SBB) → platform 12 (AVA)', ['stop', 'train', '3'], ['stop', 'train', '12']],
    ['Platform 2 (SBB) → Bus A (Wohlen AG, Bahnhof)', ['stop', 'train', '2'], ['stop', 'bus', 'A']],
    ['Platform 3 (SBB) → Bus L (Wohlen AG, Bahnhof)', ['stop', 'train', '3'], ['stop', 'bus', 'L']],
    ['Bus (Bahnhofplatz, unnumbered) → platform 3', ['stop', 'bus', '', /Wohlen AG, Bahnhof/], ['stop', 'train', '3']],
  ]],
  ['turgi', [
    ['Platform 1 → platform 4', ['stop', 'train', '1'], ['stop', 'train', '4']],
    ['Platform 2 → platform 4', ['stop', 'train', '2'], ['stop', 'train', '4']],
    ['Bus (Turgi, Bahnhof) → platform 3', ['stop', 'bus', '', /Turgi, Bahnhof/], ['stop', 'train', '3']],
    ['Bus (Turgi, Bahnhof) → platform 4', ['stop', 'bus', '', /Turgi, Bahnhof/], ['stop', 'train', '4']],
    ['Entrance Weichlenstrasse (south ramp) → platform 1', ['entrance', /Weichlenstrasse/], ['stop', 'train', '1']],
  ]],
  ['basel-dreispitz', [
    ['Platform 1 → platform 2', ['stop', 'train', '1'], ['stop', 'train', '2']],
    ['Platform 1 → Tram 10/11 (towards Basel SBB)', ['stop', 'train', '1'], ['stop', 'tram', '', /towards Basel SBB/]],
    ['Platform 2 → Tram 10/11 (towards Dornach / Aesch)', ['stop', 'train', '2'], ['stop', 'tram', '', /Dornach/]],
    ['Bus 36/37/47 (towards St. Jakob) → platform 1', ['stop', 'bus', '', /St\. Jakob/], ['stop', 'train', '1']],
    ['Bus 36/37/47 (towards Leimgrubenweg) → platform 2', ['stop', 'bus', '', /Leimgrubenweg/], ['stop', 'train', '2']],
  ]],
  ['altdorf-ur', [
    ['Platform 1 → platform 4', ['stop', 'train', '1'], ['stop', 'train', '4']],
    ['Platform 1 → platform 5', ['stop', 'train', '1'], ['stop', 'train', '5']],
    ['Platform 4 → Bus A (Altdorf UR, Bahnhof Ost)', ['stop', 'train', '4'], ['stop', 'bus', 'A']],
    ['Platform 5 → Bus F (Altdorf UR, Bahnhof Ost)', ['stop', 'train', '5'], ['stop', 'bus', 'F']],
    ['Bus C (Bahnhof Ost) → Bus X (Bahnhof West)', ['stop', 'bus', 'C'], ['stop', 'bus', 'X']],
  ]],
  ['schwyz', [
    ['Platform 1 → platform 2', ['stop', 'train', '1'], ['stop', 'train', '2']],
    ['Platform 1 → platform 3', ['stop', 'train', '1'], ['stop', 'train', '3']],
    ['Platform 2 → Bus A/B (Schwyz, Bahnhof)', ['stop', 'train', '2'], ['stop', 'bus', 'A/B']],
    ['Platform 3 → Bus E (Schwyz, Bahnhof)', ['stop', 'train', '3'], ['stop', 'bus', 'E']],
    ['Entrance Milchstrasse (north underpass west) → platform 2', ['entrance', /Milchstrasse/], ['stop', 'train', '2']],
  ]],
  ['cham', [
    ['Platform 1 → platform 2', ['stop', 'train', '1'], ['stop', 'train', '2']],
    ['Platform 3 → Bus A (Cham, Bahnhof)', ['stop', 'train', '3'], ['stop', 'bus', 'A']],
    ['Bus B (Cham, Bahnhof) → platform 2', ['stop', 'bus', 'B'], ['stop', 'train', '2']],
    ['Bus D (Cham, Bahnhof) → platform 3', ['stop', 'bus', 'D'], ['stop', 'train', '3']],
    ['Entrance Villette Park (south underpass) → Bus C (Cham, Bahnhof)', ['entrance', /Villette Park/], ['stop', 'bus', 'C']],
  ]],
  ['glarus', [
    ['Platform 1 → platform 2', ['stop', 'train', '1'], ['stop', 'train', '2']],
    ['Platform 1 → Bus (Glarus, Bahnhof north bay)', ['stop', 'train', '1'], ['stop', 'bus', '', /north bay/]],
    ['Platform 2 → Bus (Glarus, Bahnhof middle bay)', ['stop', 'train', '2'], ['stop', 'bus', '', /middle bay/]],
    ['Bus (Glarus, Bahnhof south bay) → platform 2', ['stop', 'bus', '', /south bay/], ['stop', 'train', '2']],
    ['Entrance Zaun / Linth (east underpass) → Bus (Glarus, Bahnhof north bay)', ['entrance', /Zaun \/ Linth/], ['stop', 'bus', '', /north bay/]],
  ]],
  ['lachen-sz', [
    ['Platform 2 → Bus A (Lachen SZ, Bahnhof)', ['stop', 'train', '2'], ['stop', 'bus', 'A']],
    ['Platform 3 → Bus B (Lachen SZ, Bahnhof)', ['stop', 'train', '3'], ['stop', 'bus', 'B']],
    ['Bus A (Lachen SZ, Bahnhof) → Bus B (Lachen SZ, Bahnhof)', ['stop', 'bus', 'A'], ['stop', 'bus', 'B']],
    ['Entrance Bahnweg (south underpass) → platform 2', ['entrance', /Bahnweg/], ['stop', 'train', '2']],
    ['Entrance Auhofstrasse South (west underpass) → Bus A', ['entrance', /Auhofstrasse South/], ['stop', 'bus', 'A']],
  ]],
  ['sissach', [
    ['Platform 1 → platform 3', ['stop', 'train', '1'], ['stop', 'train', '3']],
    ['Platform 1 → platform 4', ['stop', 'train', '1'], ['stop', 'train', '4']],
    ['Bus A (Sissach, Bahnhof) → platform 3', ['stop', 'bus', 'A'], ['stop', 'train', '3']],
    ['Bus F (Sissach, Bahnhof) → platform 4', ['stop', 'bus', 'F'], ['stop', 'train', '4']],
    ['Bus H (Felsenstrasse) → platform 1', ['stop', 'bus', 'H'], ['stop', 'train', '1']],
  ]],
  ['laufen', [
    ['Platform 2 → platform 3', ['stop', 'train', '2'], ['stop', 'train', '3']],
    ['Platform 1 → platform 4', ['stop', 'train', '1'], ['stop', 'train', '4']],
    ['Bus A (Laufen, Bahnhof) → platform 3', ['stop', 'bus', 'A'], ['stop', 'train', '3']],
    ['Bus G (Laufen, Bahnhof) → platform 4', ['stop', 'bus', 'G'], ['stop', 'train', '4']],
    ['Entrance Breitenbachstrasse (east ramp) → platform 2', ['entrance', /Breitenbachstrasse/], ['stop', 'train', '2']],
  ]],
  ['moehlin', [
    ['Platform 1 → platform 2', ['stop', 'train', '1'], ['stop', 'train', '2']],
    ['Platform 1 → platform 3', ['stop', 'train', '1'], ['stop', 'train', '3']],
    ['Bus A (Möhlin, Bahnhof) → platform 2', ['stop', 'bus', 'A'], ['stop', 'train', '2']],
    ['Bus C (Möhlin, Bahnhof) → platform 3', ['stop', 'bus', 'C'], ['stop', 'train', '3']],
    ['Entrance Dammstrasse (east underpass) → platform 2', ['entrance', /Dammstrasse \(East/], ['stop', 'train', '2']],
  ]],
  ['muensingen', [
    ['Platform 1 → platform 2', ['stop', 'train', '1'], ['stop', 'train', '2']],
    ['Platform 1 → platform 3', ['stop', 'train', '1'], ['stop', 'train', '3']],
    ['Platform 2 → Bus A (Münsingen, Bahnhof)', ['stop', 'train', '2'], ['stop', 'bus', 'A']],
    ['Platform 3 → Bus F (Münsingen, Bahnhof)', ['stop', 'train', '3'], ['stop', 'bus', 'F']],
    ['Platform 2 → Bus (Münsingen, Dorfmatt)', ['stop', 'train', '2'], ['stop', 'bus', '', /Dorfmatt/]],
  ]],
  ['herzogenbuchsee', [
    ['Platform 1 → platform 2', ['stop', 'train', '1'], ['stop', 'train', '2']],
    ['Platform 1 → platform 3', ['stop', 'train', '1'], ['stop', 'train', '3']],
    ['Platform 2 → Bus A (Herzogenbuchsee, Bahnhof)', ['stop', 'train', '2'], ['stop', 'bus', 'A']],
    ['Platform 3 → Bus E (Herzogenbuchsee, Bahnhof)', ['stop', 'train', '3'], ['stop', 'bus', 'E']],
    ['Platform 2 → Bus F (Herzogenbuchsee, Bahnhof)', ['stop', 'train', '2'], ['stop', 'bus', 'F']],
    ['Entrance Güterstrasse (west) → platform 2', ['entrance', /Güterstrasse/], ['stop', 'train', '2']],
  ]],
  ['aarburg-oftringen', [
    ['Platform 1 → platform 2', ['stop', 'train', '1'], ['stop', 'train', '2']],
    ['Platform 1 → platform 3', ['stop', 'train', '1'], ['stop', 'train', '3']],
    ['Platform 1 → Bus (Aarburg-Oftringen, Bahnhof)', ['stop', 'train', '1'], ['stop', 'bus', '', /Aarburg-Oftringen, Bahnhof/]],
    ['Platform 2 → Bus (Aarburg-Oftringen, Bahnhof)', ['stop', 'train', '2'], ['stop', 'bus', '', /Aarburg-Oftringen, Bahnhof/]],
    ['Entrance Steinbillenstrasse (east) → platform 2', ['entrance', /Steinbillenstrasse/], ['stop', 'train', '2']],
  ]],
  ['erstfeld', [
    ['Platform 1 → platform 2', ['stop', 'train', '1'], ['stop', 'train', '2']],
    ['Platform 1 → platform 4', ['stop', 'train', '1'], ['stop', 'train', '4']],
    ['Platform 2 → Bus A (Erstfeld, Bahnhof)', ['stop', 'train', '2'], ['stop', 'bus', 'A']],
    ['Platform 4 → Bus B (Erstfeld, Bahnhof)', ['stop', 'train', '4'], ['stop', 'bus', 'B']],
    ['Entrance Gotthardstrasse / Station breezeway → platform 2', ['entrance', /Station breezeway/], ['stop', 'train', '2']],
  ]],
  ['goeschenen', [
    ['Platform 1 (SBB) → platform 2 (SBB)', ['stop', 'train', '1'], ['stop', 'train', '2']],
    ['Platform 3 (SBB) → platform 11 (MGB)', ['stop', 'train', '3'], ['stop', 'train', '11']],
    ['Platform 1 (SBB) → platform 12 (MGB)', ['stop', 'train', '1'], ['stop', 'train', '12']],
    ['Platform 11 (MGB) → Bus A (Göschenen, Bahnhof)', ['stop', 'train', '11'], ['stop', 'bus', 'A']],
    ['Platform 2 (SBB) → Bus B (Göschenen, Bahnhof)', ['stop', 'train', '2'], ['stop', 'bus', 'B']],
  ]],
  ['andermatt', [
    ['Platform 4 (MGB) → platform 6 (MGB)', ['stop', 'train', '4'], ['stop', 'train', '6']],
    ['Platform 5 (MGB) → Gondelbahn Gütsch (8531050)', ['stop', 'train', '5'], ['stop', 'cable', '', /Gondelbahn Gütsch/]],
    ['Platform 6 (MGB) → Bus A (Andermatt, Bahnhofplatz)', ['stop', 'train', '6'], ['stop', 'bus', 'A']],
    ['Platform 4 (MGB) → Bus (Andermatt, Bahnhof)', ['stop', 'train', '4'], ['stop', 'bus', '', /^Andermatt, Bahnhof$/]],
    ['Gondelbahn Gütsch → Bus (Andermatt, Tourist Info)', ['stop', 'cable', '', /Gondelbahn Gütsch/], ['stop', 'bus', '', /Tourist Info/]],
  ]],
  ['giubiasco', [
    ['Platform 1 → platform 2', ['stop', 'train', '1'], ['stop', 'train', '2']],
    ['Platform 2 → platform 5', ['stop', 'train', '2'], ['stop', 'train', '5']],
    ['Bus (south-west bay) → platform 3', ['stop', 'bus', '', /south-west bay/], ['stop', 'train', '3']],
    ['Bus (Viale Stazione) → platform 4', ['stop', 'bus', '', /Viale Stazione/], ['stop', 'train', '4']],
    ['Bus (Via Linoleum) → platform 1', ['stop', 'bus', '', /Via Linoleum/], ['stop', 'train', '1']],
    ['Entrance Via Moderna → Bus (Viale Stazione)', ['entrance', /Via Moderna/], ['stop', 'bus', '', /Viale Stazione/]],
  ]],
  ['biasca', [
    ['Platform 1 → platform 2', ['stop', 'train', '1'], ['stop', 'train', '2']],
    ['Platform 1 → platform 3', ['stop', 'train', '1'], ['stop', 'train', '3']],
    ['Bus A (Biasca, Stazione) → platform 2', ['stop', 'bus', 'A'], ['stop', 'train', '2']],
    ['Bus B (Biasca, Stazione) → platform 3', ['stop', 'bus', 'B'], ['stop', 'train', '3']],
    ['Bus A (Biasca, Stazione) → Bus B (Biasca, Stazione)', ['stop', 'bus', 'A'], ['stop', 'bus', 'B']],
    ['Entrance Via Dragone → platform 2', ['entrance', /Via Dragone/], ['stop', 'train', '2']],
  ]],
  ['appenzell', [
    ['Platform 2 → platform 3', ['stop', 'train', '2'], ['stop', 'train', '3']],
    ['Platform 2 → platform 4', ['stop', 'train', '2'], ['stop', 'train', '4']],
    ['Platform 3 → Bus (Appenzell, Bahnhof)', ['stop', 'train', '3'], ['stop', 'bus', '', /Appenzell, Bahnhof/]],
    ['Entrance Bahnhofgebäude → platform 4', ['entrance', /Bahnhofgebäude/], ['stop', 'train', '4']],
    ['Entrance Bahnhofstrasse Süd → platform 2', ['entrance', /Bahnhofstrasse Süd/], ['stop', 'train', '2']],
  ]],
  ['wildegg', [
    ['Platform 1 → platform 2', ['stop', 'train', '1'], ['stop', 'train', '2']],
    ['Platform 1 → platform 3', ['stop', 'train', '1'], ['stop', 'train', '3']],
    ['Platform 2 → Bus A (Wildegg, Bahnhofplatz)', ['stop', 'train', '2'], ['stop', 'bus', 'A', /Bahnhofplatz/]],
    ['Platform 1 → Bus A (Wildegg, Bahnhof/Talstrasse)', ['stop', 'train', '1'], ['stop', 'bus', 'A', /Talstrasse/]],
    ['Entrance Talstrasse (NW underpass) → platform 1', ['entrance', /NW underpass/], ['stop', 'train', '1']],
  ]],
  ['konolfingen', [
    ['Platform 2 → platform 3', ['stop', 'train', '2'], ['stop', 'train', '3']],
    ['Platform 2 → platform 6', ['stop', 'train', '2'], ['stop', 'train', '6']],
    ['Platform 4 → platform 5', ['stop', 'train', '4'], ['stop', 'train', '5']],
    ['Platform 5 → Bus (Konolfingen, Bahnhof)', ['stop', 'train', '5'], ['stop', 'bus', '', /Konolfingen, Bahnhof/]],
    ['Entrance Emmentalstrasse (south underpass) → platform 2', ['entrance', /Emmentalstrasse/], ['stop', 'train', '2']],
  ]],
  ['amriswil', [
    ['Platform 1 → platform 2', ['stop', 'train', '1'], ['stop', 'train', '2']],
    ['Bus A (Amriswil, Bahnhof) → platform 2', ['stop', 'bus', 'A'], ['stop', 'train', '2']],
    ['Bus C (Amriswil, Bahnhof) → platform 1', ['stop', 'bus', 'C'], ['stop', 'train', '1']],
    ['Bus F (Amriswil, Bahnhof) → platform 2', ['stop', 'bus', 'F'], ['stop', 'train', '2']],
    ['Entrance Nordstrasse (North underpass) → platform 1', ['entrance', /Nordstrasse/], ['stop', 'train', '1']],
    ['Entrance Bahnhofplatz → Bus D (Amriswil, Bahnhof)', ['entrance', /Bahnhofplatz/], ['stop', 'bus', 'D']],
  ]],
  ['arbon', [
    ['Platform 1 → platform 2', ['stop', 'train', '1'], ['stop', 'train', '2']],
    ['Platform 1 → Bus A (Arbon, Bahnhof)', ['stop', 'train', '1'], ['stop', 'bus', 'A']],
    ['Bus F (Arbon, Bahnhof) → platform 2', ['stop', 'bus', 'F'], ['stop', 'train', '2']],
    ['Platform 1 → Bus (Arbon, Bahnhof Ost towards south)', ['stop', 'train', '1'], ['stop', 'bus', '', /towards south/]],
    ['Platform 2 → Bus (Arbon, Bahnhof Ost north side)', ['stop', 'train', '2'], ['stop', 'bus', '', /north side/]],
    ['Bus C (Arbon, Bahnhof) → Bus (Arbon, Bahnhof Ost north side)', ['stop', 'bus', 'C'], ['stop', 'bus', '', /north side/]],
  ]],
  ['gelterkinden', [
    ['Platform 2 → platform 3', ['stop', 'train', '2'], ['stop', 'train', '3']],
    ['Platform 2 → platform 4', ['stop', 'train', '2'], ['stop', 'train', '4']],
    ['Bus A (Gelterkinden, Bahnhof) → platform 3', ['stop', 'bus', 'A'], ['stop', 'train', '3']],
    ['Bus F (Gelterkinden, Bahnhof) → platform 4', ['stop', 'bus', 'F'], ['stop', 'train', '4']],
    ['Bus (unnumbered bay) → platform 2', ['stop', 'bus', '', /^Gelterkinden, Bahnhof$/], ['stop', 'train', '2']],
    ['Entrance Eiweg (North underpass) → Bus C (Gelterkinden, Bahnhof)', ['entrance', /Eiweg/], ['stop', 'bus', 'C']],
  ]],
  ['frutigen', [
    ['Platform 1 → platform 2', ['stop', 'train', '1'], ['stop', 'train', '2']],
    ['Platform 1 → platform 3', ['stop', 'train', '1'], ['stop', 'train', '3']],
    ['Platform 2 → Bus A (Frutigen, Bahnhof)', ['stop', 'train', '2'], ['stop', 'bus', 'A']],
    ['Platform 3 → Bus B (Frutigen, Bahnhof)', ['stop', 'train', '3'], ['stop', 'bus', 'B']],
    ['Bus D (Frutigen, Bahnhof) → platform 2', ['stop', 'bus', 'D'], ['stop', 'train', '2']],
    ['Entrance Parallelstrasse (east) → Bus C (Frutigen, Bahnhof)', ['entrance', /Parallelstrasse/], ['stop', 'bus', 'C']],
  ]],
  ['zweisimmen', [
    ['Platform 3 (MOB) → platform 12 (BLS)', ['stop', 'train', '3'], ['stop', 'train', '12']],
    ['Platform 5 (MOB) → platform 7 (GoldenPass)', ['stop', 'train', '5'], ['stop', 'train', '7']],
    ['Platform 6 (GoldenPass) → platform 8 (MOB)', ['stop', 'train', '6'], ['stop', 'train', '8']],
    ['Platform 12 (BLS) → Bus (Zweisimmen, Bahnhof Ost)', ['stop', 'train', '12'], ['stop', 'bus', '', /Bahnhof Ost/]],
    ['Platform 4 (MOB) → Bus (Zweisimmen, Bahnhof)', ['stop', 'train', '4'], ['stop', 'bus', '', /^Zweisimmen, Bahnhof$/]],
    ['Bus (Zweisimmen, Bahnhof) → Bus (Zweisimmen, Bahnhof Ost)', ['stop', 'bus', '', /^Zweisimmen, Bahnhof$/], ['stop', 'bus', '', /Bahnhof Ost/]],
  ]],
  ['belp', [
    ['Platform 1 → platform 2', ['stop', 'train', '1'], ['stop', 'train', '2']],
    ['Platform 1 → platform 3', ['stop', 'train', '1'], ['stop', 'train', '3']],
    ['Platform 2 → Bus A (Belp, Bahnhof)', ['stop', 'train', '2'], ['stop', 'bus', 'A']],
    ['Platform 3 → Bus E (Belp, Bahnhof)', ['stop', 'train', '3'], ['stop', 'bus', 'E']],
    ['Platform 2 → Bus F (Belp, Bahnhof)', ['stop', 'train', '2'], ['stop', 'bus', 'F']],
    ['Entrance Eichenweg (west main underpass) → Bus A', ['entrance', /Eichenweg/], ['stop', 'bus', 'A']],
  ]],
  ['payerne', [
    ['Platform 1 → platform 2', ['stop', 'train', '1'], ['stop', 'train', '2']],
    ['Platform 1 → platform 4', ['stop', 'train', '1'], ['stop', 'train', '4']],
    ['Platform 2 → platform 5', ['stop', 'train', '2'], ['stop', 'train', '5']],
    ['Platform 4 → Bus NE (Payerne, gare)', ['stop', 'train', '4'], ['stop', 'bus', '', /towards north-east/]],
    ['Platform 2 → Bus SW (Payerne, gare)', ['stop', 'train', '2'], ['stop', 'bus', '', /towards south-west/]],
    ['Entrance Rue du Favez (underpass SE) → platform 1', ['entrance', /Rue du Favez/], ['stop', 'train', '1']],
  ]],
  ['palezieux', [
    ['Platform 1 → platform 2', ['stop', 'train', '1'], ['stop', 'train', '2']],
    ['Platform 1 → platform 3', ['stop', 'train', '1'], ['stop', 'train', '3']],
    ['Platform 2 → platform 11 (TPF)', ['stop', 'train', '2'], ['stop', 'train', '11']],
    ['Platform 3 → platform 12 (TPF)', ['stop', 'train', '3'], ['stop', 'train', '12']],
    ['Platform 2 → Bus (east bay)', ['stop', 'train', '2'], ['stop', 'bus', '', /east bay/]],
    ['Platform 3 → Bus (west bay)', ['stop', 'train', '3'], ['stop', 'bus', '', /west bay/]],
    ['Platform 2 → Bus (Rue de la Gare)', ['stop', 'train', '2'], ['stop', 'bus', '', /Rue de la Gare/]],
    ['Entrance Gare TPF → platform 3', ['entrance', /Gare TPF/], ['stop', 'train', '3']],
  ]],
  ['wattwil', [
    ['Platform 1 → platform 2', ['stop', 'train', '1'], ['stop', 'train', '2']],
    ['Platform 1 → platform 4', ['stop', 'train', '1'], ['stop', 'train', '4']],
    ['Platform 3 → platform 5', ['stop', 'train', '3'], ['stop', 'train', '5']],
    ['Platform 2 → Bus A (Wattwil, Bahnhof)', ['stop', 'train', '2'], ['stop', 'bus', 'A']],
    ['Platform 4 → Bus B (Wattwil, Bahnhof)', ['stop', 'train', '4'], ['stop', 'bus', 'B']],
    ['Platform 5 → Bus (Wattwil, Bahnhof West)', ['stop', 'train', '5'], ['stop', 'bus', '', /Bahnhof West/]],
  ]],
  ['uznach', [
    ['Platform 1 → platform 2', ['stop', 'train', '1'], ['stop', 'train', '2']],
    ['Platform 1 → platform 4', ['stop', 'train', '1'], ['stop', 'train', '4']],
    ['Platform 3 → platform 4', ['stop', 'train', '3'], ['stop', 'train', '4']],
    ['Platform 2 → Bus A (Uznach, Bahnhof)', ['stop', 'train', '2'], ['stop', 'bus', 'A']],
    ['Platform 4 → Bus C (Uznach, Bahnhof)', ['stop', 'train', '4'], ['stop', 'bus', 'C']],
    ['Platform 3 → Bus (Uznach, Bahnhof unnumbered)', ['stop', 'train', '3'], ['stop', 'bus', '', /^Uznach, Bahnhof$/]],
  ]],
  ['st-margrethen', [
    ['Platform 1 → platform 2', ['stop', 'train', '1'], ['stop', 'train', '2']],
    ['Platform 1 → platform 3', ['stop', 'train', '1'], ['stop', 'train', '3']],
    ['Platform 2 → Bus A (St. Margrethen SG, Bahnhof)', ['stop', 'train', '2'], ['stop', 'bus', 'A']],
    ['Platform 3 → Bus B (St. Margrethen SG, Bahnhof)', ['stop', 'train', '3'], ['stop', 'bus', 'B']],
    ['Entrance Altfeld / Stadler (Passerelle North stairs) → platform 2', ['entrance', /Stadler/], ['stop', 'train', '2']],
    ['Entrance Altfeld / Grenzstrasse (Passerelle North ramp) → Bus A', ['entrance', /Grenzstrasse/], ['stop', 'bus', 'A']],
  ]],
  ['davos-platz', [
    ['Platform 1 → platform 2', ['stop', 'train', '1'], ['stop', 'train', '2']],
    ['Platform 1 → platform 3', ['stop', 'train', '1'], ['stop', 'train', '3']],
    ['Platform 2 → Bus (Davos Platz, Bahnhof west side)', ['stop', 'train', '2'], ['stop', 'bus', '', /west side/]],
    ['Platform 1 → Bus (Davos Platz, Bahnhof east side)', ['stop', 'train', '1'], ['stop', 'bus', '', /east side/]],
    ['Platform 1 → Davos Platz (Jakobshorn) cable car', ['stop', 'train', '1'], ['stop', 'cable', '', /Jakobshorn/]],
    ['Platform 3 → Davos Platz (Jakobshorn) cable car', ['stop', 'train', '3'], ['stop', 'cable', '', /Jakobshorn/]],
  ]],
  ['st-gallen-st-fiden', [
    ['Platform 1 → platform 3', ['stop', 'train', '1'], ['stop', 'train', '3']],
    ['Platform 1 → platform 4', ['stop', 'train', '1'], ['stop', 'train', '4']],
    ['Platform 1 → Bus (Bhf. Süd towards north-east)', ['stop', 'train', '1'], ['stop', 'bus', '', /towards north-east/]],
    ['Platform 3 → Bus (Bhf. Süd south side)', ['stop', 'train', '3'], ['stop', 'bus', '', /south side/]],
    ['Platform 3 → Bus A (St. Gallen, Bachstrasse)', ['stop', 'train', '3'], ['stop', 'bus', 'A']],
    ['Platform 1 → Bus C (St. Gallen, Bachstrasse)', ['stop', 'train', '1'], ['stop', 'bus', 'C']],
  ]],
  ['st-moritz', [
    ['Platform 1 → platform 6', ['stop', 'train', '1'], ['stop', 'train', '6']],
    ['Platform 2 → platform 7', ['stop', 'train', '2'], ['stop', 'train', '7']],
    ['Platform 1 → Bus A (St. Moritz, Bahnhof)', ['stop', 'train', '1'], ['stop', 'bus', 'A']],
    ['Platform 3 → Bus F (St. Moritz, Bahnhof)', ['stop', 'train', '3'], ['stop', 'bus', 'F']],
    ['Via Grevas / Lake St. Moritz → platform 1', ['entrance', /Via Grevas/], ['stop', 'train', '1']],
    ['Via Grevas / Lake St. Moritz → Bus C', ['entrance', /Via Grevas/], ['stop', 'bus', 'C']],
  ]],
  ['stein-am-rhein', [
    ['Platform 1 → platform 3', ['stop', 'train', '1'], ['stop', 'train', '3']],
    ['Platform 2 → platform 3', ['stop', 'train', '2'], ['stop', 'train', '3']],
    ['Platform 3 → Bus (Stein am Rhein, Bahnhof east side)', ['stop', 'train', '3'], ['stop', 'bus', '', /east side/]],
    ['Platform 2 → Bus (Stein am Rhein, Bahnhof west side)', ['stop', 'train', '2'], ['stop', 'bus', '', /west side/]],
    ['Entrance Bahnhofstrasse (station building) → platform 3', ['entrance', /station building/], ['stop', 'train', '3']],
    ['Entrance Flurweg (SW underpass) → Bus (west side)', ['entrance', /Flurweg/], ['stop', 'bus', '', /west side/]],
  ]],
  ['frick', [
    ['Platform 1 → platform 2', ['stop', 'train', '1'], ['stop', 'train', '2']],
    ['Platform 1 → platform 3', ['stop', 'train', '1'], ['stop', 'train', '3']],
    ['Platform 2 → Bus A (Frick, Bahnhof)', ['stop', 'train', '2'], ['stop', 'bus', 'A']],
    ['Platform 3 → Bus F (Frick, Bahnhof)', ['stop', 'train', '3'], ['stop', 'bus', 'F']],
    ['Platform 1 → Bus D (Frick, Bahnhof)', ['stop', 'train', '1'], ['stop', 'bus', 'D']],
    ['Entrance Bahnhofplatz (main entrance) → platform 2', ['entrance', /main entrance/], ['stop', 'train', '2']],
  ]],
  ['muri-ag', [
    ['Platform 1 → platform 3', ['stop', 'train', '1'], ['stop', 'train', '3']],
    ['Platform 1 → platform 4', ['stop', 'train', '1'], ['stop', 'train', '4']],
    ['Platform 3 → Bus (Muri AG, Bahnhof north side)', ['stop', 'train', '3'], ['stop', 'bus', '', /north side/]],
    ['Platform 4 → Bus (Muri AG, Bahnhof towards south-east)', ['stop', 'train', '4'], ['stop', 'bus', '', /south-east/]],
    ['Platform 1 → Bus (towards south-east)', ['stop', 'train', '1'], ['stop', 'bus', '', /south-east/]],
    ['Entrance Eggstrasse (east underpass) → platform 1', ['entrance', /Eggstrasse/], ['stop', 'train', '1']],
  ]],
  ['oensingen', [
    ['Platform 1 → platform 3', ['stop', 'train', '1'], ['stop', 'train', '3']],
    ['Platform 4 → platform 5 (OeBB)', ['stop', 'train', '4'], ['stop', 'train', '5']],
    ['Platform 3 → platform 7 (ASm)', ['stop', 'train', '3'], ['stop', 'train', '7']],
    ['Platform 8 (ASm) → platform 5 (OeBB)', ['stop', 'train', '8'], ['stop', 'train', '5']],
    ['Platform 4 → Bus (Oensingen, Bahnhof)', ['stop', 'train', '4'], ['stop', 'bus', '', /^Oensingen, Bahnhof$/]],
    ['Platform 3 → Bus (Oensingen, Bahnhof Süd)', ['stop', 'train', '3'], ['stop', 'bus', '', /Bahnhof Süd/]],
  ]],
  ['worblaufen', [
    ['Platform 1 → platform 6', ['stop', 'train', '1'], ['stop', 'train', '6']],
    ['Platform 2 → platform 5', ['stop', 'train', '2'], ['stop', 'train', '5']],
    ['Platform 3 → Bus A (Worblaufen, Bahnhof)', ['stop', 'train', '3'], ['stop', 'bus', 'A']],
    ['Platform 4 → Bus B (Worblaufen, Bahnhof)', ['stop', 'train', '4'], ['stop', 'bus', 'B']],
    ['Platform 5 → Bus C (Worblaufen, Bahnhofplatz)', ['stop', 'train', '5'], ['stop', 'bus', 'C']],
    ['Platform 6 → Bus D (Worblaufen, Bahnhofplatz)', ['stop', 'train', '6'], ['stop', 'bus', 'D']],
  ]],
  ['niederbipp', [
    ['Platform 3 → platform 4', ['stop', 'train', '3'], ['stop', 'train', '4']],
    ['Platform 3 → platform 11 (ASm)', ['stop', 'train', '3'], ['stop', 'train', '11']],
    ['Platform 4 → platform 12 (ASm)', ['stop', 'train', '4'], ['stop', 'train', '12']],
    ['Platform 11 (ASm) → Bus (Niederbipp, Bahnhof)', ['stop', 'train', '11'], ['stop', 'bus', '', /^Niederbipp, Bahnhof$/]],
    ['Platform 3 → Bus (Niederbipp, Bahnhof)', ['stop', 'train', '3'], ['stop', 'bus', '', /^Niederbipp, Bahnhof$/]],
    ['Entrance Schlüsselmattweg (SE underpass) → platform 12 (ASm)', ['entrance', /Schlüsselmattweg/], ['stop', 'train', '12']],
  ]],
  ['romont', [
    ['Platform 1 → platform 2', ['stop', 'train', '1'], ['stop', 'train', '2']],
    ['Platform 1 → platform 6', ['stop', 'train', '1'], ['stop', 'train', '6']],
    ['Platform 3 → platform 4', ['stop', 'train', '3'], ['stop', 'train', '4']],
    ['Platform 2 → Bus A (Romont FR, gare)', ['stop', 'train', '2'], ['stop', 'bus', 'A']],
    ['Platform 6 → Bus B (Romont FR, gare)', ['stop', 'train', '6'], ['stop', 'bus', 'B']],
    ['Entrance Chemin Sous-Gare (NW underpass) → platform 1', ['entrance', /Chemin Sous-Gare/], ['stop', 'train', '1']],
  ]],
  ['stein-saeckingen', [
    ['Platform 1 → platform 2', ['stop', 'train', '1'], ['stop', 'train', '2']],
    ['Platform 2 → platform 5', ['stop', 'train', '2'], ['stop', 'train', '5']],
    ['Platform 3 → Bus A (Stein-Säckingen, Bahnhof)', ['stop', 'train', '3'], ['stop', 'bus', 'A']],
    ['Platform 4 → Bus C (Stein-Säckingen, Bahnhof)', ['stop', 'train', '4'], ['stop', 'bus', 'C']],
    ['Entrance Südausgang (underpass south) → platform 1', ['entrance', /Südausgang/], ['stop', 'train', '1']],
    ['Entrance Bahnhofweg (north tunnel) → platform 3', ['entrance', /Bahnhofweg/], ['stop', 'train', '3']],
  ]],
  ['st-maurice', [
    ['Platform 1 → platform 2', ['stop', 'train', '1'], ['stop', 'train', '2']],
    ['Platform 1 → platform 6', ['stop', 'train', '1'], ['stop', 'train', '6']],
    ['Platform 3 → platform 4', ['stop', 'train', '3'], ['stop', 'train', '4']],
    ['Platform 1 → Bus (St-Maurice VS, gare)', ['stop', 'train', '1'], ['stop', 'bus', '', /St-Maurice VS, gare/]],
    ['Platform 4 → Bus (St-Maurice VS, gare)', ['stop', 'train', '4'], ['stop', 'bus', '', /St-Maurice VS, gare/]],
    ['Entrance Avenue de la Gare (east underpass) → platform 1', ['entrance', /Avenue de la Gare/], ['stop', 'train', '1']],
  ]],
  ['ins', [
    ['Platform 2 → platform 4', ['stop', 'train', '2'], ['stop', 'train', '4']],
    ['Platform 3 → platform 11 (ASm)', ['stop', 'train', '3'], ['stop', 'train', '11']],
    ['Platform 4 → platform 11 (ASm)', ['stop', 'train', '4'], ['stop', 'train', '11']],
    ['Platform 11 (ASm) → Bus (Ins, Bahnhof towards east)', ['stop', 'train', '11'], ['stop', 'bus', '', /towards east/]],
    ['Platform 2 → Bus (Ins, Bahnhof west side)', ['stop', 'train', '2'], ['stop', 'bus', '', /west side/]],
    ['Entrance Bahnhofgebäude → platform 4', ['entrance', /main entrance/], ['stop', 'train', '4']],
  ]],
  ['kerzers', [
    ['Platform 1 → platform 3', ['stop', 'train', '1'], ['stop', 'train', '3']],
    ['Platform 1 → platform 4 (BLS)', ['stop', 'train', '1'], ['stop', 'train', '4']],
    ['Platform 3 → platform 6 (BLS)', ['stop', 'train', '3'], ['stop', 'train', '6']],
    ['Platform 4 (BLS) → Bus (Kerzers, Bahnhof north side)', ['stop', 'train', '4'], ['stop', 'bus', '', /north side/]],
    ['Platform 6 (BLS) → Bus (Kerzers, Bahnhof south side)', ['stop', 'train', '6'], ['stop', 'bus', '', /south side/]],
    ['Entrance Unterwerk → platform 1', ['entrance', /Unterwerk/], ['stop', 'train', '1']],
  ]],
  ['murten', [
    ['Platform 1 → platform 2', ['stop', 'train', '1'], ['stop', 'train', '2']],
    ['Platform 1 → platform 4', ['stop', 'train', '1'], ['stop', 'train', '4']],
    ['Platform 2 → platform 4', ['stop', 'train', '2'], ['stop', 'train', '4']],
    ['Platform 2 → Bus A (Murten/Morat, Bahnhof)', ['stop', 'train', '2'], ['stop', 'bus', 'A']],
    ['Platform 3 → Bus B (Murten/Morat, Bahnhof)', ['stop', 'train', '3'], ['stop', 'bus', 'B']],
    ['Platform 4 → Bus C (Murten/Morat, Bahnhof)', ['stop', 'train', '4'], ['stop', 'bus', 'C']],
    ['Entrance Bahnhofgebäude → platform 4', ['entrance', /main entrance/], ['stop', 'train', '4']],
  ]],
];
for (const [key, samples] of MODELS) {
  if (!fs.existsSync(path.join(ROOT, 'stations3d', `${key}.js`))) {
    console.log(`\nstations3d/${key}.js is not there: its tests are skipped`);
    continue;
  }
  let M: StationModel | undefined;
  console.log(`\nModel ${key} (stations3d/${key}.js)`);
  test(`${key}: loads`, () => {
    M = loadModel(`${key}.js`, key);
    assert(M && M.graph && M.graph.nodes.length > 0, 'no graph');
    assert(M.key === key, 'key');
  });
  if (M) modelTests(M, samples);
}

function modelTests(B: StationModel, sampleDefs: Sample[]) {
  const g = B.graph;
  const kindCount: Partial<Record<StationEdgeKind, number>> = {};
  for (const e of g.edges) kindCount[e.kind] = (kindCount[e.kind] || 0) + 1;
  console.log(`  ${g.nodes.length} nodes, ${g.edges.length} edges ${JSON.stringify(kindCount)}, ${B.stops.length} stops, ${(B.entrances || []).length} entrances, levels ${B.levels.map((l) => `${l.id} ${l.name}`).join(' / ')}`);

  const T = (name: string, fn: () => void) => test(`${B.key}: ${name}`, fn);
  T('data: stops, entrances and lifts are tied to the graph on the right level', () => {
    const bad: string[] = [];
    const levels = new Set(B.levels.map((l) => l.id));
    for (const s of B.stops) {
      const n = g.nodes[s.node];
      if (!n) { bad.push(`stop ${s.uic} ${s.ref}: no node`); continue; }
      if (n[2] !== s.level) bad.push(`stop ${s.uic} ${s.ref}: level ${s.level}, node on ${n[2]}`);
      if (Math.hypot(n[0] - s.xy[0], n[1] - s.xy[1]) > 0.05) bad.push(`stop ${s.uic} ${s.ref}: xy is not its node`);
      if (Number.isInteger(s.level) && !levels.has(s.level)) bad.push(`stop ${s.uic} ${s.ref}: level ${s.level} is not in levels`);
      // a train stop stands on a platform area that carries its number
      if (s.mode === 'train' && s.ref) {
        const key = SR.platformKey(s.ref);
        const on = B.areas.some((a) => a.kind === 'platform' && a.level === s.level && (a.refs || []).some((r) => SR.platformKey(r) === key) && inRing(s.xy, a.ring, 1.5));
        if (!on) bad.push(`train stop ${s.ref}: not on a platform area with that number on level ${s.level}`);
      }
    }
    for (const en of B.entrances || []) {
      const n = g.nodes[en.node];
      if (!n || n[2] !== en.level) bad.push(`entrance ${en.name}: node / level`);
    }
    for (const c of B.connectors) {
      if (c.kind !== 'elevator') continue;
      // a node on every level at the lift, each joined to the next by an elevator edge
      const at = c.levels.map((l) => g.nodes.map((n, i) => (n[2] === l && Math.hypot(n[0] - c.xy[0], n[1] - c.xy[1]) < 0.05 ? i : -1)).filter((i) => i >= 0));
      if (at.some((list) => !list.length)) { bad.push(`lift at ${c.xy}: no node on one of its levels ${c.levels}`); continue; }
      for (let i = 0; i + 1 < at.length; i++) {
        if (!g.edges.some((e) => e.kind === 'elevator' && ((at[i].includes(e.a) && at[i + 1].includes(e.b)) || (at[i].includes(e.b) && at[i + 1].includes(e.a))))) bad.push(`lift at ${c.xy}: levels ${c.levels[i]} and ${c.levels[i + 1]} are not joined`);
      }
    }
    assert(!bad.length, bad.join('\n'));
  });

  T('data: edges are valid (from the routing side)', () => {
    const bad: string[] = [];
    g.edges.forEach((e, i) => {
      const a = g.nodes[e.a], b = g.nodes[e.b];
      if (!a || !b) return bad.push(`edge ${i}: missing node`);
      const geo = Math.hypot(a[0] - b[0], a[1] - b[1]);
      // an outdoor path may follow the slope of the street; nothing else changes level as a "walk"
      if (e.kind === 'walk' && a[2] !== b[2] && (!e.outdoor || (Number.isInteger(a[2]) && Number.isInteger(b[2])))) bad.push(`edge ${i}: walk between levels ${a[2]} and ${b[2]}`);
      // a ramp or a sloping path is never as steep as stairs
      const rise = Math.abs(SR.z(B, a[2]) - SR.z(B, b[2]));
      if ((e.kind === 'ramp' || e.kind === 'walk') && rise > 0.5 && rise / Math.max(geo, 0.3) > 0.35) {
        bad.push(`edge ${i}: ${e.kind} with a slope of ${Math.round(100 * rise / Math.max(geo, 0.3))} % at (${a[0].toFixed(0)}, ${a[1].toFixed(0)}), levels ${a[2]} to ${b[2]} (walk between levels)`);
      }
      if (e.kind !== 'elevator' && Math.abs((e.len || 0) - geo) > Math.max(1, geo * 0.05)) bad.push(`edge ${i}: len ${e.len} but ${geo.toFixed(1)} m between nodes`);
      if (e.kind === 'elevator' && geo > 2) bad.push(`edge ${i}: lift nodes ${geo.toFixed(1)} m apart`);
      if (['stairs', 'escalator'].includes(e.kind) && a[2] === b[2] && e.len > 15) bad.push(`edge ${i}: ${e.kind} ${e.len} m long on one level ${a[2]}`);
    });
    if (bad.length) console.log(`        ${bad.length} odd edges, e.g.\n        ` + bad.slice(0, 12).join('\n        '));
    assert(!bad.some((s) => /missing|walk between/.test(s)), 'broken edges (see above)');
  });

  T('data: step-free reachability of every stop from the first entrance', () => {
    const from = (B.entrances || [])[0];
    if (!from) return;
    const out: string[] = [];
    for (const s of B.stops) {
      const r = SR.route(B, { entrance: from.name }, { stop: { uic: s.uic, ref: s.ref } }, { stepFree: true });
      assert(r, `no route to ${s.uic} ${s.ref}`);
      if (r.relaxed) out.push(`${s.mode} ${s.ref || s.name}`);
    }
    console.log(`        step-free from "${from.name}": ${B.stops.length - out.length} of ${B.stops.length} stops${out.length ? '; not step-free: ' + out.join(', ') : ''}`);
  });

  // a sample of stops: every train platform, plus a spread of the others, one per node
  const seen = new Set<number>();
  const stops = B.stops.filter((s) => { const k = s.node; if (seen.has(k)) return false; seen.add(k); return true; });
  const trains = stops.filter((s) => s.mode === 'train'), others = stops.filter((s) => s.mode !== 'train');
  const sample = trains.concat(others.filter((s, i) => i % Math.max(1, Math.ceil(others.length / 25)) === 0)).slice(0, 50);
  const label = (s: StationStop) => `${s.mode} ${s.ref || '?'} (${s.uic}${s.name ? ' ' + s.name : ''})`;

  interface Outlier {
    a: StationStop; b: StationStop; prefs: StationRoutePrefs; r: StationRouteResult;
    ratio: number; changes: number; minChanges: number; straight: number;
  }
  T(`every pair of ${sample.length} stops is routable, with and without step-free, nothing absurd`, () => {
    const out: Outlier[] = [], fails: string[] = [];
    let n = 0, relaxed = 0, ms = 0, maxMs = 0;
    for (const prefs of [{}, { stepFree: true }]) {
      for (const a of sample) for (const b of sample) {
        if (a === b) continue;
        const t0 = performance.now();
        const r = SR.route(B, { stop: { uic: a.uic, ref: a.ref } }, { stop: { uic: b.uic, ref: b.ref } }, prefs);
        const dt = performance.now() - t0;
        ms += dt; maxMs = Math.max(maxMs, dt); n++;
        if (!r) { fails.push(`${label(a)} → ${label(b)} ${JSON.stringify(prefs)}`); continue; }
        try { checkShape(B, r, `${label(a)} → ${label(b)}`); } catch (e) { fails.push((e as Error).message); continue; }
        if (r.relaxed) relaxed++;
        const p = r.points[0], q = r.points[r.points.length - 1];
        const straight = Math.hypot(p[0] - q[0], p[1] - q[1]);
        const ratio = r.length / Math.max(straight, 30);
        const changes = r.steps.filter((s) => ['stairs', 'escalator', 'elevator', 'ramp'].includes(s.kind) && Math.round(s.level) !== Math.round(s.toLevel)).length;
        const minChanges = Math.abs(Math.round(p[2]) - Math.round(q[2]));
        if (ratio > 2.5 || changes > minChanges + 2) out.push({ a, b, prefs, ratio, changes, minChanges, r, straight });
      }
    }
    console.log(`        ${n} routes, ${(ms / n).toFixed(1)} ms each on average, slowest ${maxMs.toFixed(0)} ms; step-free relaxed in ${relaxed}`);
    // Outliers, grouped by the stop pair (both directions, one line each) so a human can judge them
    const show = (list: Outlier[], title: string, max: number) => {
      if (!list.length) return;
      list.sort((x, y) => y.ratio - x.ratio);
      const shown = new Set<string>(), lines: Outlier[] = [];
      for (const o of list) {
        const k = [o.a.node, o.b.node].sort().join('-') + JSON.stringify(o.prefs);
        if (shown.has(k)) continue;
        shown.add(k);
        lines.push(o);
      }
      console.log(`        ${list.length} ${title} (length > 2.5 × straight line, or 2+ extra level changes); worst ${Math.min(max, lines.length)} of ${lines.length} pairs:`);
      for (const o of lines.slice(0, max)) {
        console.log(`        ${label(o.a)} → ${label(o.b)}${o.prefs.stepFree ? ' step-free' : ''}: ${o.r.length} m vs ${o.straight.toFixed(0)} m straight, ${o.changes} level changes (min ${o.minChanges})${o.r.relaxed ? ', relaxed ' + o.r.relaxed : ''}`);
        console.log(`          ${dump(o.r)}`);
      }
    };
    show(out.filter((o) => !o.r.relaxed), 'outliers with all preferences met', 12);
    show(out.filter((o) => o.r.relaxed), 'outliers where step-free had to be relaxed', 4);
    const unreach = new Map<string, number>();
    for (const o of out) if (o.r.relaxed) unreach.set(label(o.a), (unreach.get(label(o.a)) || 0) + 1);
    if (fails.length) throw new Error(`${fails.length} failed:\n` + fails.slice(0, 15).join('\n'));
  });

  T('free positions snap and route (each entrance; random points on each level)', () => {
    let rng = 11;
    const rand = () => ((rng = (rng * 16807) % 2147483647) / 2147483647);
    const target = trains[0] || stops[0];
    for (const en of B.entrances || []) assert(SR.route(B, { entrance: en.name }, { stop: { uic: target.uic, ref: target.ref } }), `entrance ${en.name}`);
    const [x0, y0, x1, y1] = B.bbox;
    for (const l of B.levels) for (let k = 0; k < 5; k++) {
      const xy: XY = [x0 + rand() * (x1 - x0), y0 + rand() * (y1 - y0)];
      const c = SR.resolve(B, { xy, level: l.id })[0];
      assert(c, 'snapped');
      const r = SR.route(B, { xy, level: l.id }, { stop: { uic: target.uic, ref: target.ref } });
      assert(r, `route from ${xy.map((v) => v.toFixed(0))} on ${l.id}`);
    }
  });

  T('the timetable point of a stop without a number is that stop, whatever level comes with it', () => {
    const bad = [];
    let n = 0;
    for (const s of B.stops) {
      if (s.ref) continue;
      if (!s.at) { bad.push(`${s.name}: no "at"`); continue; }
      n++;
      for (const level of [null, s.level + 1, s.level - 1]) {
        const c = SR.resolve(B, level == null ? { xy: s.at } : { xy: s.at, level });
        if (!c.length || c.some((x) => x.stop !== s)) bad.push(`${s.name} with level ${level}`);
      }
    }
    console.log(`        ${n} stops without a number`);
    assert(!bad.length, bad.join('\n'));
  });

  T('snap is monotonic along real routes', () => {
    let rng = 5;
    const rand = () => ((rng = (rng * 16807) % 2147483647) / 2147483647 - 0.5);
    let worstAll = 0, fixes = 0, wrongFloor = 0, routes = 0;
    for (let k = 0; k < sample.length; k++) {
      const a = sample[k], b = sample[(k * 7 + 3) % sample.length];
      if (a === b) continue;
      const r = SR.route(B, { stop: { uic: a.uic, ref: a.ref } }, { stop: { uic: b.uic, ref: b.ref } });
      if (!r || r.points.length < 2) continue;
      routes++;
      const total = r.dists[r.dists.length - 1];
      let prev: StationRouteSnap | null = null, worst = 0;
      for (let m = 0; m <= total; m += 2) {
        const p = SR.pointAt(r, m)!;
        // ±1.5 m GPS noise, no level; the first fix knows its level, later ones carry the previous result
        const s: StationRouteSnap = SR.snap(B, r, [p[0] + 3 * rand(), p[1] + 3 * rand()], prev || p[2])!;
        if (prev) worst = Math.min(worst, s.along - prev.along);
        if (Math.abs(s.point[2] - p[2]) > 0.5) wrongFloor++;
        fixes++;
        prev = s;
      }
      worstAll = Math.min(worstAll, worst);
    }
    console.log(`        ${routes} routes, ${fixes} fixes: worst step back ${(-worstAll).toFixed(1)} m, ${wrongFloor} on another floor than the truth (at lifts, where both floors are in the same spot)`);
    assert(worstAll > -5, `went back ${-worstAll} m`);
    // under 1 %, and one is always allowed: a small station's few short routes (Wipkingen: 81 fixes) can start
    // right at a lift, where a fix 2 m on is still in the shaft's spot
    assert(wrongFloor < Math.max(2, fixes * 0.01), 'too many fixes on the wrong floor');
  });

  // ---- Sample routes, printed in full ----
  const find = (mode: string | null, ref: string, nameRe?: RegExp) => {
    const key = SR.platformKey(ref);
    const c = B.stops.filter((s) => (!mode || s.mode === mode) && SR.platformKey(s.ref) === key && (!nameRe || nameRe.test(s.name || '')));
    return c[0] || null;
  };
  const ep = (d: SampleEnd) => {
    if (d[0] === 'entrance') {
      const en = (B.entrances || []).find((e) => d[1].test(e.name || '')) || (d[1].test('main') ? (B.entrances || [])[0] : null);
      return en ? { entrance: en.name } : null;
    }
    const s = find(d[1], d[2], d[3]);
    // (a stop without a number goes by its node: { stop: { uic, ref: '' } } means any of the stop's edges without one)
    return s ? (s.ref ? { stop: { uic: s.uic, ref: s.ref } } : { node: s.node }) : null;
  };
  type SampleRoute = [title: string, from: StationRouteEndpoint | null, to: StationRouteEndpoint | null];
  const samples = sampleDefs.map(([title, a, b]): SampleRoute => [title, ep(a), ep(b)]);
  console.log(`\n  Sample routes in ${B.key} (for review):`);
  for (const [title, a, b] of samples) {
    if (!a || !b) { console.log(`\n  ${title}: endpoint not in the model (${JSON.stringify(a)} → ${JSON.stringify(b)})`); continue; }
    for (const prefs of [{}, { stepFree: true }]) {
      const r = SR.route(B, a, b, prefs);
      console.log(`\n  ${title}${prefs.stepFree ? ' (step-free)' : ''}: ${r ? `${r.length} m, ${Math.round(r.seconds / 6) / 10} min${r.relaxed ? ', relaxed ' + r.relaxed.join(', ') + ' — ' + r.notice : ''}` : 'NO ROUTE'}`);
      if (r) for (const s of r.steps) console.log(`    ${String(s.kind).padEnd(9)} ${String(s.len).padStart(4)} m ${String(s.seconds).padStart(4)} s  L${s.level}→${s.toLevel}  ${s.text}`);
    }
  }
}

console.log(`\n${passed} passed, ${failed} failed${failed ? ': ' + failures.join('; ') : ''}`);
process.exitCode = failed ? 1 : 0;
