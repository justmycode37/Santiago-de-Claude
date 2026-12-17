// Tests for how a journey's walks are drawn, refined, and rerouted while open (src/app/routing.ts,
// src/engine-journey.ts, src/app/journey-steps.ts, src/app/live-engine.ts). Offline; 33 scenarios.
//
//   node --experimental-test-module-mocks tools/test_walkrefine.mts
import { create, type MessageInitShape } from '@bufbuild/protobuf';
import type { KanteFloorChange } from '../src/engine.ts';
import {
  QuayPrecision, Stairs, coord, ll, type Coord, type Leg, type PlanResponse, type Quay,
  type StopCall, type Trip, type WalkPointSchema, type WalkRequestSchema,
} from '../src/kante-api.ts';
import { PlanResponseSchema, TripSchema } from '../src/gen/kante/v1/engine_pb.js';
import {
  assert, callAt, defer, east, eq, fakeModule, finish, group, loadMod, nothing, pbWalk,
  quayAt, rideLeg, settle, test, testAsync, walkLeg, type Deferred, type FakeEngineWalk, type FakeWalkStep,
} from './test-util.mts';

type WalkInit = MessageInitShape<typeof WalkRequestSchema>;
type WalkReq = WalkInit & { from: NonNullable<WalkInit['from']>; to: NonNullable<WalkInit['to']> };
type PointInit = MessageInitShape<typeof WalkPointSchema>;
interface FakeEnd { gps?: boolean; platform?: boolean; level?: number | null; ref?: string | null; quay?: string; exact?: boolean }
interface FakeStop { quay?: { label: string; id?: string } | FakeQuay; dep?: number; arr?: number }
interface FakeQuay { id?: string; pos: { lat: number; lon: number }; precision: QuayPrecision; label: string; level: number }
interface FakePlatformAt { ll: LngLat; edge: { ref: string; bearing: null; level: number; ll: LngLat; side: string }; travel: null }
interface FakeRouted {
  levels?: (number | null)[];
  coords: LngLat[];
  dist: number | null;
  approx?: boolean;
  net?: boolean;
  walkS?: number;
  door?: { ll: LngLat; type: string; addr: string } | null;
  dirs?: { text: string }[];
  covered?: { kind: string; coords: LngLat[] }[];
  approxTo?: number | null;
  approxFrom?: number | null;
  floors?: KanteFloorChange[];
}
interface FakeStep {
  type: string;
  lines?: LngLat[][];
  points?: LngLat[];
  ends?: [FakeEnd, FakeEnd][];
  walks?: FakeRouted[];
  prev?: { to: FakeStop };
  next?: { from: FakeStop };
  from?: { to: FakeStop } | null;
  kanteWalk?: boolean;
  final?: boolean;
  toLL?: LngLat;
  t0?: number;
  t1?: number;
  min?: number;
  walkMin?: number;
  walkS?: number;
  s?: { stops: { quay: FakeQuay }[]; from?: { quay: FakeQuay }; to?: { quay: FakeQuay }; legs: object[] };
  depLL?: LngLat;
  arrLL?: LngLat;
  depAt?: FakePlatformAt;
  arrAt?: FakePlatformAt;
  stops?: LngLat[];
  path?: LngLat[];
  time?: number;
}
interface FakeModelStep { kind: string; from: number; to: number; level: number; toLevel: number; text: string }
interface FakeModel {
  origin: LngLat;
  route: { points: (LngLat | XYL)[]; steps: FakeModelStep[]; fromStop: boolean; toStop: boolean; length: number; seconds: number };
}
interface AppPage {
  asked: { body: WalkReq; d: Deferred<FakeEngineWalk> }[];
  station: Deferred<FakeModel>[];
  plan: { key: string } | null;
  features?: string[];
  planned: PlanResponse | null;
  trips: Record<string, Trip>;
  fetched: string[];
  foot: ((a: LngLat, b: LngLat) => object | null) | null;
  listDrawn: number;
}
interface StepFeature {
  properties: { step: number; kind: string; approx?: boolean; under?: boolean; img?: string };
  geometry: { type: string; coordinates: LngLat };
}

let page: AppPage;
const marker = { remove: nothing };
const prefs = { walkKmh: 4.68, stepFree: false, fewerStairs: false, noEscalators: false, wheelchair: false, extraChangeMin: 0, maxWalkMin: 20 };

fakeModule('map.ts', { map: { flyTo: nothing }, dropPadding: nothing });
fakeModule('overlays.ts', { refreshOverlays: nothing });
fakeModule('location.ts', { userLngLat: null });
fakeModule('search.ts', { destMarker: marker, startMarker: marker });
fakeModule('search-pins.ts', { clearPlacePins: nothing, render: nothing });
fakeModule('trip-ends.ts', { blurSearch: nothing, setField: nothing, setFollowing: nothing, setPlanOpen: nothing });
fakeModule('pins.ts', { armPin: nothing, pinMenu: marker });
fakeModule('journey-map.ts', { jBody: null, jFoot: null, jHead: null, setRoute: nothing });
fakeModule('platforms.ts', { platformKey: (p: string | null | undefined) => String(p || '').toUpperCase() });
fakeModule('sprites.ts', { INK: '#000' });
fakeModule('tracking.ts', {
  nowMarker: marker, placeUserDot: nothing, vehMarker: marker,
  journeyProgress: () => null, stopKms: () => null, tripLive: () => true,
});
fakeModule('live-vehicles.ts', {
  vehShowsTrip: () => false, platformOf: (s: FakeStop) => (s.quay && s.quay.label) || '–', vehUpdate: nothing,
  levelShort: (l: number) => (l < 0 ? '−' + -l : String(l)), platformWord: () => 'Platform',
  splitPlatform: (p: string) => ({ num: p || '', sectors: '' }),
});
fakeModule('sheet-content.ts', {
  queueSheet: nothing, renderHead: nothing, renderSheet: nothing, refreshList: () => { page.listDrawn++; },
});
fakeModule('sheet.ts', { cancelSheetDrag: nothing, sheetOverSearch: nothing });
fakeModule('station-walk.ts', { s3Plan: () => page.plan, s3Prefs: () => ({}) });
fakeModule('pill.ts', { updateProgress: nothing, updatePillTimes: nothing });
fakeModule('time-picker.ts', { closeTimeSheet: nothing, updateWhenChip: nothing });
fakeModule('journey-nav.ts', { planClosed: nothing });
fakeModule('walk-reroute.ts', { rerouteTimes: nothing, rerouteAsk: () => ({ time: 0, limitS: null }), noteFix: () => false });
fakeModule('../settings.ts', { SETTINGS: { prefs: () => prefs, transportations: () => [] } });
fakeModule('../station3d.ts', {
  Station3D: {
    loadData: () => {
      const d = defer<FakeModel>();
      page.station.push(d);
      return d.p;
    },
    preload: nothing,
  },
  stationRouter: () => ({ z: (_m: FakeModel, l: number) => l * 4.5, route: (m: FakeModel) => m.route, toLngLat: (_m: FakeModel, p: LngLat) => p }),
});
fakeModule('../engine.ts', {
  KANTE: {
    available: () => true, base: 'https://engine.test', uicOf: (id: string) => id, failure: () => 'down',
    has: (f: string) => !!page.features?.includes(f),
    walk: (body: WalkReq) => {
      const d = defer<FakeEngineWalk>();
      page.asked.push({ body, d });
      return d.p.then((w) => pbWalk(w));
    },
    plan: async () => page.planned,
    trip: async (tripId: string) => page.trips[tripId] || null,
  },
});
fakeModule('../live.ts', { KANTE_LIVE: { isLive: () => true, liveInfoOf: () => ({}) } });

Object.assign(globalThis, {
  requestAnimationFrame: (f: () => void) => f(),
  document: { hidden: false, body: { classList: { contains: () => false } } },
  fetch: async (url: string) => {
    page.fetched.push(url);
    const m = /routed-foot\/route\/v1\/foot\/([-\d.]+),([-\d.]+);([-\d.]+),([-\d.]+)\?/.exec(url);
    const ans = m && page.foot ? page.foot([+m[1], +m[2]], [+m[3], +m[4]]) : null;
    return ans ? { ok: true, json: async () => ans } : { ok: false };
  },
});

const R = await loadMod('routing.ts');
const S = await loadMod('state.ts');
const KJ = (await loadMod('../engine-journey.ts')).KanteJourney;
const J = { ...KJ, routed: (leg: FakeEngineWalk): FakeRouted | null => KJ.routed(pbWalk(leg)) };
const JS = await loadMod('journey-steps.ts');
const LE = await loadMod('live-engine.ts');

function app(planKey?: string): AppPage {
  page = { asked: [], station: [], plan: planKey ? { key: planKey } : null, planned: null, trips: {}, fetched: [], foot: null, listDrawn: 0 };
  Object.assign(S.journey, { steps: [], req: 1, routeKey: '', conn: null, dest: null, platKey: '' });
  S.tracking.geoVersion = 0;
  R.forgetStationWalks();
  return page;
}

const A: LngLat = [7.43, 46.94], B: LngLat = [7.44, 46.95], C: LngLat = [7.45, 46.96];
const NOW = Math.floor(Date.now() / 60000) * 60, T = (min: number) => NOW + min * 60;
const stop = (platform: string): FakeStop => ({ quay: { label: platform } });
const aRide = (): FakeStep => ({ type: 'ride', s: { stops: [], legs: [] } });
const step = (kind: string, from: number, to: number, text = kind): FakeWalkStep => ({ kind, text, distM: 10, durS: 8, from, to });
const walk = (cs: LngLat[], more: Partial<FakeEngineWalk> = {}): FakeEngineWalk => ({
  kind: 'direct', durationS: 80, distanceM: 100, approximate: false,
  geometry: cs, levels: cs.map(() => null), steps: [step('walk', 0, cs.length - 1)], ...more,
});
const model = (line: LngLat[], toStop = true, seconds = 80): FakeModel => ({
  origin: line[0], route: { points: line, steps: [], fromStop: true, toStop, length: 100, seconds },
});
const at = (b: WalkReq['to']) => (b.pos ? ll(b.pos as Coord) : null);
const same = (p: LngLat | null, q: LngLat) => !!p && p[0] === q[0] && p[1] === q[1];
const point = (p: LngLat, quay?: Quay): PointInit => ({ name: quay ? quay.stationName : 'Kunsthaus', pos: coord(p), quay });
const res = async <T,>(d: Deferred<T>, v: T) => {
  d.res(v);
  await settle();
};
const rej = async <T,>(d: Deferred<T>, msg = 'down') => {
  d.rej(new Error(msg));
  await settle();
};

async function show(legs: Leg[], dest: LngLat): Promise<FakeStep[]> {
  const first = legs[0].kind, last = legs.at(-1)!.kind;
  const dep = first.case === 'ride' ? first.value.from!.dep! : first.value!.dep;
  const arr = last.case === 'ride' ? last.value.to!.arr! : last.value!.arr;
  page.planned = create(PlanResponseSchema, {
    journeys: [{
      id: 'j1', dep, arr, durationS: arr - dep,
      transfers: legs.filter((l) => l.kind.case === 'ride').length - 1, walkS: 0, walkM: 0, legs,
    }],
  });
  const o = await J.plans(A, { lngLat: dest });
  S.journey.conn = o!.best;
  S.journey.dest = { lngLat: dest, title: 'Kunsthaus' };
  S.journey.steps = JS.buildSteps(o!.best, 'Kunsthaus');
  S.journey.platKey = LE.platSig();
  R.refineWalks(1);
  return S.journey.steps;
}
async function live(tripId: string, calls: StopCall[]) {
  page.trips[tripId] = create(TripSchema, { tripId, serviceDate: '2026-11-23', calls });
  await LE.livePoll();
  await settle();
}
const answer = (k: number, durationS: number, more: Partial<FakeEngineWalk> = {}) => {
  const x = page.asked[k];
  if (!x) return settle();
  return res(x.d, walk([at(x.body.from)!, at(x.body.to)!], { durationS, distanceM: Math.round(durationS * 1.3), ...more }));
};
const stepFeatures = (ss: FakeStep[]) => JS.stepFeatures(ss) as StepFeature[];
const walkLines = (i: number) => stepFeatures(S.journey.steps).filter((f) => f.properties.step === i && f.properties.kind === 'walk');

const PLACE = east(B, 300), DOOR = east(B, 296), P9 = east(B, 150), P12 = east(B, 400);
const Q1 = () => quayAt('q1', A, '1', 0, 'st:8503000');
const Q2 = () => quayAt('q2', A, '2', 0, 'st:8503000');
const Q7 = () => quayAt('q7', B, '7');
const arriving = (q: Quay): [StopCall, StopCall] => [callAt(0, Q1(), undefined, T(5)), callAt(1, q, T(30))];
const toDoor = (): Leg[] => [
  rideLeg('t1', ...arriving(Q7())),
  walkLeg('egress', point(B, Q7()), point(PLACE), T(30), 240, {
    geometry: [B, east(B, 150), DOOR], levels: [null, null, null],
    steps: [step('walk', 0, 2)], door: { lat: DOOR[1], lon: DOOR[0], kind: 'main' },
  }),
];
const inT1 = (arr: number): [StopCall, StopCall] => [callAt(0, Q1(), undefined, T(5)), callAt(1, Q7(), T(arr))];
const outT2 = (dep: number, q: Quay = quayAt('q9', P9, '9')): [StopCall, StopCall] => [callAt(3, q, undefined, T(dep)), callAt(4, Q2(), T(50))];
const hillChange = (secs: number, climb: number, more: Partial<FakeEngineWalk> = {}): Leg[] => [
  rideLeg('t1', ...inT1(20)),
  walkLeg('transfer', point(B, Q7()), point(P9, quayAt('q9', P9, '9')), T(20), secs, { ...(climb ? { climbM: climb } : {}), ...more }),
  rideLeg('t2', ...outT2(23)),
];

group('Walk refinement, requay & station models (1-10)');
await testAsync('1-3: cancelled walk, moved station walk & same-point platform change', async () => {
  // 1
  const c1 = app(), st1: FakeStep = { type: 'change', lines: [[A, B]], prev: { to: stop('1') }, next: { from: stop('2') } };
  S.journey.steps.push(st1);
  R.refineWalks(1);
  eq(c1.asked.length, 0);
  st1.lines = [[A, C]];
  R.refineWalks(1, true);
  eq(c1.asked.length, 1);
  st1.lines = [];
  R.refineWalks(1, true);
  await res(c1.asked[0].d, walk([A, [7.435, 46.945], C]));
  eq(st1.lines.length, 0);

  // 2
  const c2 = app('bern'), st2: FakeStep = { type: 'change', lines: [[A, B]], prev: { to: stop('1') }, next: { from: stop('2') } };
  S.journey.steps.push(st2);
  R.refineWalks(1);
  st2.lines = [[A, C]];
  R.refineWalks(1, true);
  eq(c2.station.length, 2);
  await res(c2.station[1], model([A, [7.44, 46.955], C]));
  await res(c2.station[0], model([A, [7.435, 46.945], B]));
  assert(st2.lines[0][2] === C, 'drops older model');
  R.refineWalks(1, true);
  eq(c2.station.length, 2);

  // 3
  const c3 = app('bern'), st3: FakeStep = { type: 'walk', lines: [[A, B]], next: { from: stop('1') }, from: null };
  S.journey.steps.push(st3);
  R.refineWalks(1);
  st3.next!.from.quay = { label: '2' };
  R.refineWalks(1, true);
  eq(c3.station.length, 2);
  await res(c3.station[1], model([A, [7.44, 46.951], B]));
  await res(c3.station[0], model([A, [7.44, 46.949], B]));
  eq(st3.lines![0][1][1], 46.951);
  R.refineWalks(1, true);
  eq(c3.station.length, 2);
  st3.next!.from.quay = { label: '3' };
  R.refineWalks(1, true);
  eq(c3.station.length, 3);

  const q = (label: string, p = B) => ({ pos: coord(p), precision: QuayPrecision.EDGE, label, level: 0 });
  const edge = (ref: string, p: LngLat) => ({ ll: p, edge: { ref, bearing: null, level: 0, ll: p, side: '' }, travel: null });
  const dep = { quay: q('1') }, arr = { quay: q('5', C) }, w = { type: 'walk', lines: [[A, B]] };
  const ride = {
    type: 'ride', s: { stops: [dep, arr], legs: [{}] },
    depLL: B, arrLL: C, depAt: edge('1', B), arrAt: edge('5', C), stops: [B, C], path: [B, C],
  };
  let ch = 0;
  J.requay([w, ride, { type: 'arrive' }], () => ch++);
  eq(ch, 0);
  dep.quay = q('2');
  J.requay([w, ride, { type: 'arrive' }], () => ch++);
  assert(ch === 1 && ride.depAt.edge.ref === '2' && w.lines[0][1] === B, 'requay same-point ref');
});

test('4, 7 & 30: KanteJourney.routed() details, requay() cleanup & officialMinS', () => {
  const geom: LngLat[] = [A, [7.432, 46.942], [7.435, 46.945], [7.438, 46.948], B];
  const leg: FakeEngineWalk = {
    kind: 'egress', durationS: 300, distanceM: 400, approximate: false, geometry: geom, levels: [null, null, null, null, null],
    steps: [
      step('depart', 0, 0), step('walk', 0, 2, 'Walk 200 m under the arcades along Marktgasse'),
      { ...step('stairs-down', 2, 3), level: 0, toLevel: -1 }, step('walk', 3, 4), step('arrive', 4, 4),
    ],
    door: { lat: B[1], lon: B[0], kind: 'addr', addr: 'Bundesgasse 3' },
    covered: [{ kind: 'arcade', from: 1, to: 2 }], approxStart: 1, approxEnd: 3,
  };
  const r = J.routed(leg)!;
  assert(
    r.net === true && JSON.stringify(r.coords) === JSON.stringify(geom) && r.dist === 400
      && r.door?.addr === 'Bundesgasse 3' && r.door.type === 'address'
      && r.dirs!.at(-1)!.text === 'In at the entrance, Bundesgasse 3'
      && r.covered!.length === 1 && same(r.covered![0].coords[1], geom[2])
      && r.approxTo === 1 && r.approxFrom === 3 && r.floors!.length === 1 && r.floors![0].from === 0 && r.floors![0].to === -1,
    'routed full',
  );
  const old = J.routed({
    kind: 'direct', durationS: 60, distanceM: 80, approximate: false, geometry: [A, B], levels: [null, null], steps: [step('walk', 0, 1)],
  })!;
  assert(old.door === null && old.covered!.length === 0 && old.approxTo === null && old.approxFrom === null, 'routed legacy');
  const none = J.routed({ durationS: 200, distanceM: 80, approximate: true, geometry: [A, B], levels: [null, null], steps: [] })!;
  const empty = J.routed({ durationS: 60, distanceM: 0, approximate: true, geometry: [A], levels: [null], steps: [] });
  assert(none.approx === true && none.coords.length === 2 && none.walkS === 200 && none.dist === 80 && empty === null, 'routed approx & empty');
  const sf = J.routed({ ...leg, door: undefined, noStepFreeDoor: true })!;
  assert(
    sf.dirs!.some((d: { text: string }) => d.text === 'No step-free entrance is mapped for this building') && sf.door === null,
    'noStepFreeDoor',
  );

  // 7: requay
  const c = app();
  const q = (p: LngLat, label: string) => ({ id: `q${label}`, pos: coord(p), precision: QuayPrecision.EDGE, label, level: 0 });
  const edge = (ref: string, p: LngLat) => ({ ll: p, edge: { ref, bearing: null, level: 0, ll: p, side: '' }, travel: null });
  const mkRide = (dep: string, arr: string, d: LngLat, a: LngLat) => {
    const stops = [{ quay: q(d, dep) }, { quay: q(a, arr) }];
    return {
      type: 'ride', s: { stops, from: stops[0], to: stops[1], legs: [{}] },
      depLL: d, arrLL: a, depAt: edge(dep, d), arrAt: edge(arr, a), stops: [d, a], path: [d, a],
    };
  };
  const r1 = mkRide('1', '5', A, B), r2 = mkRide('6', '7', C, [7.47, 46.97]);
  const ch1 = { type: 'change', lines: [[B, C]], points: [B, C], walkMin: 5, walkS: 300, prev: r1.s, next: r2.s };
  r2.s.stops[0].quay = q(B, '6');
  J.requay([r1, ch1, r2, { type: 'arrive' }], nothing);
  assert(ch1.lines.length === 0 && ch1.walkMin === 0 && ch1.walkS === 0, 'zeroed change');
  const r3 = mkRide('1', '5', A, B), r4 = mkRide('6', '7', C, [7.47, 46.97]), D: LngLat = [7.46, 46.965];
  const ch2 = { type: 'change', lines: [[B, C]], points: [B, C], walkMin: 5, walkS: 300, prev: r3.s, next: r4.s };
  r4.s.stops[0].quay = q(D, '8');
  let nCh = 0;
  J.requay([r3, ch2, r4, { type: 'arrive' }], () => nCh++);
  assert(nCh === 1 && same(ch2.lines[0][1], D) && c.asked.length === 0, 'straight redraw without request');
  const r5 = mkRide('1', '5', A, B), arrive = { type: 'arrive', from: r5.s, end: B };
  r5.s.stops[1].quay = q(C, '6');
  J.requay([r5, arrive], nothing);
  assert(same(arrive.end, C), 'arrive follows last ride');

  // 30: officialMinS hides contradictory metres
  const w30 = walk([B, P9], { durationS: 120, distanceM: 600, steps: [{ ...step('walk', 0, 1), durS: 420 }] });
  assert(J.routed({ ...w30, officialMinS: 180 })!.dist === null && J.routed(w30)!.dist === 600, 'officialMinS metres');
});

await testAsync('5, 6, 8, 9 & 10: routeWalk(), doors, double platform change & model 404 fallback', async () => {
  // 5
  const c5 = app(), st5 = (await show(toDoor(), PLACE)).find((x) => x.type === 'walk' && x.final)!;
  assert(same(st5.lines![0][2], DOOR) && c5.asked.length === 0, 'planned to door');
  await live('t1', arriving(quayAt('q3', C, '3')));
  assert(c5.asked.length === 1 && same(at(c5.asked[0].body.to), PLACE), 'rerouted to place');
  await answer(0, 300);
  await live('t1', arriving(quayAt('q4', east(C, 50), '4')));
  assert(c5.asked.length === 2 && same(at(c5.asked[1].body.to), PLACE), 'rerouted to place again');

  // 6
  const c6 = app();
  const p1 = R.routeWalk(A, B, [{ platform: true, level: -1, ref: '7', quay: 'ch:1:sloid:7000:4:7' }, { exact: true }]);
  const q1 = c6.asked[0].body;
  c6.asked[0].d.res(walk([A, [7.435, 46.945], B], { distanceM: 90 }));
  const r1 = await p1;
  assert(
    q1.from.quay === 'ch:1:sloid:7000:4:7' && same(at(q1.from), A) && q1.to.exact === true && q1.to.quay === undefined
      && same(at(q1.to), B) && q1.options?.walkSpeed === 1.3 && q1.options?.stairs === Stairs.OK
      && r1.coords.length === 3 && r1.dist === 90 && !r1.approx,
    'routeWalk options',
  );
  const p2 = R.routeWalk(A, B);
  c6.asked[1].d.res(walk([A, B]));
  await p2;
  assert(c6.asked[1].body.from.quay === undefined && c6.asked[1].body.to.exact === undefined, 'plain place');
  const p3 = R.routeWalk(A, B);
  c6.asked[2].d.res({ durationS: 60, distanceM: 85, approximate: true, geometry: [A, B], levels: [null, null], steps: [] });
  const r3 = await p3;
  assert(r3.approx && r3.coords.length === 2 && r3.walkS === 60, 'approx');
  const p4 = R.routeWalk(A, B);
  c6.asked[3].d.rej(new Error('down'));
  const r4 = await p4;
  assert(r4.approx && r4.coords[1] === B && r4.dist === null && r4.walkS === undefined, 'down');

  // 8
  const c8 = app();
  const st8: FakeStep = { type: 'change', lines: [[A, B]], prev: { to: stop('1') }, next: { from: stop('2') }, walkMin: 1, walkS: 45 };
  S.journey.steps.push(st8);
  R.refineWalks(1);
  st8.lines = [[A, C]];
  st8.next!.from.quay = { label: '3' };
  R.refineWalks(1, true);
  R.refineWalks(1, true);
  eq(c8.asked.length, 1);
  st8.next!.from.quay = { label: '4' };
  R.refineWalks(1, true);
  eq(c8.asked.length, 2);
  await res(c8.asked[1].d, walk([A, [7.441, 46.951], C], { distanceM: 200, durationS: 160 }));
  await res(c8.asked[0].d, walk([A, [7.442, 46.952], C], { distanceM: 60, durationS: 45 }));
  assert(st8.walkS === 160 && st8.walkMin === 3 && st8.lines![0][1][0] === 7.441, 'latest platform wins');
  R.refineWalks(1, true);
  eq(c8.asked.length, 2);

  // 9
  const c9 = app('bern'), st9 = (await show(toDoor(), PLACE)).find((x) => x.type === 'walk' && x.final)!;
  await res(c9.station[0], model([B, [7.441, 46.951]], false));
  assert(c9.asked.length === 1 && same(at(c9.asked[0].body.to), PLACE) && c9.asked[0].body.from.exact === true, 'model then place');
  await answer(0, 200);
  assert(st9.lines!.length === 2 && same(st9.lines![1][1], PLACE), '2 lines');

  // 10
  const c10 = app('bern');
  const st10: FakeStep = {
    type: 'walk', lines: [[A, B], [B, C]],
    ends: [[{}, { exact: true }], [{ exact: true }, { platform: true, quay: 'q7' }]],
    from: null, next: { from: stop('7') }, kanteWalk: true,
  };
  S.journey.steps.push(st10, aRide());
  R.refineWalks(1);
  await rej(c10.station[0], '404');
  eq(c10.asked.length, 0);
  st10.lines = [[A, B], [B, east(C, 30)]];
  st10.kanteWalk = false;
  R.refineWalks(1, true);
  await rej(c10.station[1], '404');
  assert(
    c10.asked.length === 2 && new Set(c10.asked.map((x) => JSON.stringify(x.body))).size === 2 && c10.asked[1].body.to.quay === 'q7',
    'one ask per line',
  );
  c10.asked.forEach((x, k) => x.d.res(walk([at(x.body.from)!, at(x.body.to)!], { durationS: 100 + k })));
  await settle();
  assert(c10.asked.length === 2 && st10.lines!.length === 2 && st10.walks!.length === 2, 'routed along streets');

  const c10b = app('bern'), t1 = Date.parse('2026-11-21T12:05:00Z');
  const one: FakeStep = {
    type: 'walk', lines: [[A, B]], ends: [[{}, { platform: true, quay: 'q1' }]],
    from: null, next: { from: stop('1') }, kanteWalk: true, t1, t0: t1 - 120000, min: 2,
  };
  S.journey.steps.push(one, aRide());
  R.refineWalks(1);
  await rej(c10b.station[0], '404');
  one.next!.from.quay = { label: '2' };
  one.ends = [[{}, { platform: true, quay: 'q2' }]];
  R.refineWalks(1, true);
  await rej(c10b.station[1], '404');
  assert(c10b.asked.length === 1 && c10b.asked[0].body.to.quay === 'q2', 'new platform asked');
  await res(c10b.asked[0].d, walk([A, [7.436, 46.946], B], { durationS: 290 }));
  assert(
    c10b.asked.length === 1 && one.lines![0][1][0] === 7.436
      && one.walkS === 290 && one.min === 5 && one.t0 === t1 - 290000 && one.kanteWalk === true,
    'time & path applied',
  );
});

group('Live changes, doors, OSRM fallback & spare-time (11-25)');
await testAsync('11-19: spare time, station models, doors, estimates, endpoints, floors & short walks', async () => {
  // 11
  const c11 = app(), aft11 = (q: Quay): [StopCall, StopCall] => [callAt(3, q, undefined, T(30)), callAt(4, Q2(), T(50))];
  const s11 = await show([
    rideLeg('t1', ...inT1(20)),
    walkLeg('transfer', point(B, Q7()), point(P9, quayAt('q9', P9, '9')), T(20), 120),
    rideLeg('t2', ...aft11(quayAt('q9', P9, '9'))),
  ], A);
  const i11 = s11.findIndex((x) => x.type === 'change'), ch11 = s11[i11];
  await live('t2', aft11(quayAt('q12', P12, '12')));
  await res(c11.asked[0].d, {
    kind: 'transfer', durationS: 400, distanceM: 520, approximate: true, geometry: [B, P12], levels: [null, null], steps: [],
  });
  assert(
    ch11.walkS === 400 && ch11.walkMin === 7 && JS.spareOf(ch11).text === '3 min to spare'
      && walkLines(i11)[0].properties.approx && !ch11.kanteWalk,
    '11',
  );

  // 12
  const c12 = app('bern'), D12 = east(C, 60), off12 = Q7(), on12 = quayAt('q9', C, '9');
  const s12 = await show([
    rideLeg('t1', callAt(0, Q1(), undefined, T(5)), callAt(1, off12, T(20))),
    walkLeg('transfer', point(B, off12), point(C, on12), T(20), 90),
    rideLeg('t2', callAt(3, on12, undefined, T(26)), callAt(4, Q2(), T(50))),
  ], A);
  const ch12 = s12.find((x) => x.type === 'change')!;
  eq(JS.spareOf(ch12).text, '4 min to spare');
  await res(c12.station[0], model([B, [7.445, 46.955], C], true, 150));
  assert(c12.asked.length === 0 && ch12.walkS === 150 && ch12.walkMin === 3 && JS.spareOf(ch12).text === '3 min to spare', '12 model');
  await live('t2', [callAt(3, quayAt('q12', D12, '12'), undefined, T(26)), callAt(4, Q2(), T(50))]);
  eq(c12.station.length, 2);
  await res(c12.station[1], model([B, [7.446, 46.956], D12], true, 300));
  assert(
    c12.asked.length === 0 && same(ch12.lines![0][2], D12) && ch12.walkS === 300 && ch12.walkMin === 5
      && JS.spareOf(ch12).text === '1 min to spare' && JS.spareOf(ch12).level === 'tight',
    '12 moved',
  );

  // 13
  for (const m of [20, 1]) {
    const c = app('bern'), end: LngLat = [7.441, 46.951], pl = east(end, m), off = Q7(), door = east(end, m + 4);
    const ss = await show([rideLeg('t1', ...arriving(off)), walkLeg('egress', point(B, off), point(pl), T(30), 120)], pl);
    const st = ss.find((x) => x.type === 'walk' && x.final)!;
    await res(c.station[0], model([B, end], false));
    assert(c.asked.length === 1 && same(at(c.asked[0].body.to), pl) && c.asked[0].body.from.exact === true, `13 asked ${m}m`);
    await answer(0, 20, { distanceM: m + 4, door: { lat: door[1], lon: door[0], kind: 'addr', addr: 'Bundesgasse 3' } });
    assert(
      st.lines!.length === 2 && stepFeatures(ss).some((f) => f.properties.kind === 'door' && same(f.geometry.coordinates, door))
        && st.walks!.at(-1)!.dirs!.some((d) => d.text === 'In at the entrance, Bundesgasse 3'),
      `13 door ${m}m`,
    );
  }

  // 14
  const c14 = app('bern'), P14 = east(B, 470), exit14 = east(B, 40), arr14 = Q7();
  const s14 = await show([rideLeg('t1', ...arriving(arr14)), walkLeg('egress', point(B, arr14), point(P14), T(30), 120)], P14);
  const st14 = s14.find((x) => x.type === 'walk' && x.final)!;
  eq(st14.min, 2);
  await res(c14.station[0], model([B, exit14], false, 60));
  assert(c14.asked.length === 1 && same(at(c14.asked[0].body.to), P14), '14 asked');
  await answer(0, 363, { distanceM: 465 });
  assert(st14.lines!.length === 2 && same(st14.lines![1][1], P14) && st14.walkS === 423 && st14.min === 7, '14 sum');

  // 15
  const c15 = app(), off15 = Q7(), on15 = quayAt('q9', P9, '9');
  const s15 = await show([
    rideLeg('t1', ...inT1(20)),
    walkLeg('transfer', point(B, off15), point(P9, on15), T(20), 120),
    rideLeg('t2', ...aft11(on15)),
  ], A);
  const i15 = s15.findIndex((x) => x.type === 'change'), ch15 = s15[i15];
  eq(JS.spareOf(ch15).text, '8 min to spare');
  await live('t2', aft11(quayAt('q12', P12, '12')));
  await rej(c15.asked[0].d);
  assert(JS.spareOf(ch15).text === 'About 3 min to spare' && walkLines(i15)[0].properties.approx, '15 est');
  await live('t2', aft11(quayAt('q12', P12, '12')));
  eq(c15.asked.length, 2);
  await answer(1, 300);
  assert(JS.spareOf(ch15).text === '5 min to spare' && !walkLines(i15)[0].properties.approx, '15 answered');
  await live('t2', aft11(quayAt('q12', P12, '12')));
  eq(c15.asked.length, 2);

  // 16
  app();
  const P16 = east(B, 150), Q16 = east(B, -300);
  const s16 = await show([rideLeg('t1', ...arriving(Q7())), walkLeg('egress', point(B, Q7()), point(P16), T(30), 120)], P16);
  const st16 = s16.find((x) => x.type === 'walk' && x.final)!;
  eq(JS.journeyEnd(), T(32) * 1000);
  await live('t1', arriving(quayAt('q3', Q16, '3')));
  await answer(0, 420);
  assert(st16.min === 7 && st16.t1 === T(37) * 1000 && JS.journeyEnd() === T(37) * 1000, '16 egress');

  const c16b = app(), S1 = east(A, 100), S4 = east(A, 450);
  const dep16 = (q: Quay): [StopCall, StopCall] => [callAt(0, q, undefined, T(10)), callAt(1, Q7(), T(30))];
  const q1S1 = quayAt('q1', S1, '1', 0, 'st:8503000');
  const s16b = await show([walkLeg('access', point(A), point(S1, q1S1), T(8), 120), rideLeg('t2', ...dep16(q1S1))], B);
  eq(JS.journeyStart(), T(8) * 1000);
  await live('t2', dep16(quayAt('q4', S4, '4', 0, 'st:8503000')));
  eq(c16b.asked[0].body.to.quay, 'q4');
  await answer(0, 420);
  assert(s16b[0].t0 === T(3) * 1000 && JS.journeyStart() === T(3) * 1000, '16 access');

  // 17a: another floor at same point
  const c17 = app(), aft17 = (q: Quay): [StopCall, StopCall] => [callAt(3, q, undefined, T(26)), callAt(4, Q2(), T(50))];
  const s17 = await show([rideLeg('t1', ...inT1(20)), rideLeg('t2', ...aft17(quayAt('q8', B, '8')))], A);
  const i17 = s17.findIndex((x) => x.type === 'change'), ch17 = s17[i17];
  assert(ch17.lines!.length === 0 && JS.spareOf(ch17).text === '6 min to spare', '17a init');
  await live('t2', aft17(quayAt('q18', B, '18', -1)));
  assert(
    walkLines(i17).length === 1 && c17.asked.length === 1
      && c17.asked[0].body.to.quay === 'q18' && c17.asked[0].body.from.quay === 'q7',
    '17a floor change',
  );
  await res(c17.asked[0].d, walk([B, east(B, 20), B], {
    durationS: 150, distanceM: 60, levels: [0, null, -1], steps: [step('stairs-down', 0, 2)],
  }));
  const f17 = stepFeatures(s17).filter((f) => f.properties.step === i17);
  assert(
    f17.some((f) => f.properties.kind === 'walk' && f.properties.under)
      && f17.some((f) => f.properties.kind === 'lvl' && f.properties.img?.startsWith('lv|d|'))
      && f17.every((f) => f.geometry.type !== 'Polygon')
      && ch17.walkMin === 3 && JS.spareOf(ch17).text === '3 min to spare',
    '17a underground',
  );

  // 17b: split by station model then platform changes & model 404s
  const c17b = app('bern'), S1b = east(A, 300), joint = east(A, 200), q1b = quayAt('q1', S1b, '1', 0, 'st:8503000');
  const s17b = await show([walkLeg('access', point(A), point(S1b, q1b), T(6), 240), rideLeg('t2', ...dep16(q1b))], B);
  await res(c17b.station[0], {
    origin: joint, route: { points: [joint, S1b], steps: [], fromStop: false, toStop: true, length: 100, seconds: 80 },
  });
  await answer(0, 150);
  eq(s17b[0].lines!.length, 2);
  const arrChg = dep16(q1b);
  arrChg[1] = callAt(1, quayAt('q17', east(B, 80), '17'), T(30));
  await live('t2', arrChg);
  assert(c17b.station.length === 1 && c17b.asked.length === 1, '17b unrelated end ignored');
  await live('t2', dep16(quayAt('q4', S1b, '4', 0, 'st:8503000')));
  eq(c17b.station.length, 2);
  await rej(c17b.station[1], '404');
  const asks17 = c17b.asked.slice(1).map((x) => x.body);
  assert(
    asks17.length === 2 && asks17[1].to.quay === 'q4' && asks17.every((b) => b.to.quay !== 'q1' && b.from.quay !== 'q1'),
    '17b new quay',
  );

  // 18 & 19
  const c18 = app(), P18 = east(B, 290), off18 = Q7();
  const s18 = await show([
    rideLeg('t1', ...arriving(off18)),
    walkLeg('egress', point(B, off18), point(P18), T(30), 300, {
      approximate: true, distanceM: 390, steps: [step('walk', 0, 1, 'Walk about 390 m to Kunsthaus')],
    }),
  ], P18);
  const i18 = s18.findIndex((x) => x.type === 'walk' && x.final), w18 = s18[i18].walks![0];
  assert(
    s18[i18].min === 5 && c18.asked.length === 0 && w18.dist === 390
      && w18.dirs![0].text === 'Walk about 390 m to Kunsthaus' && walkLines(i18)[0].properties.approx,
    '18',
  );
  const r18 = J.routed({
    kind: 'egress', durationS: 300, distanceM: 390, approximate: true,
    geometry: [B, P18], levels: [null, null], steps: [step('walk', 0, 1, 'Walk about 390 m to Kunsthaus')],
  })!;
  assert(r18.approx && r18.dist === 390 && r18.dirs![0].text === 'Walk about 390 m to Kunsthaus', '18 routed');

  const c19 = app(), P19 = east(B, 6), door19 = east(B, 5);
  const s19 = await show([
    rideLeg('t1', ...arriving(off18)),
    walkLeg('egress', point(B, off18), point(P19), T(30), 5, {
      distanceM: 6, geometry: [B, door19], door: { lat: door19[1], lon: door19[0], kind: 'addr', addr: 'Bundesgasse 3' },
    }),
  ], P19);
  const i19 = s19.findIndex((x) => x.type === 'walk' && x.final);
  assert(
    i19 >= 0 && c19.asked.length === 0
      && stepFeatures(s19).some((f) => f.properties.kind === 'door' && f.properties.step === i19)
      && s19[i19].walks![0].dirs!.some((d) => d.text === 'In at the entrance, Bundesgasse 3') && JS.journeyEnd() === T(30) * 1000,
    '19',
  );
});

await testAsync('20-25: OSRM foot fallback, walks-abroad, late answer drop, lift change, rounding & Neon 3/4', async () => {
  // 20a: OSRM foot draws abroad walks, preserves engine times
  const c20 = app();
  const W1: LngLat = [7.5891, 47.6318], S1: LngLat = [7.5925, 47.6312], S2: LngLat = [7.6010, 47.6305], W2: LngLat = [7.6051, 47.6300];
  const s1 = quayAt('qw1', S1, 'A', 0, 'st:8014000'), s2 = quayAt('qw2', S2, 'B', 0, 'st:8014001');
  c20.foot = (a, b) => {
    const mid: LngLat = [(a[0] + b[0]) / 2, a[1]], m = same(a, W1) ? 300 : 420;
    return {
      code: 'Ok',
      routes: [{
        geometry: { coordinates: [a, mid, b] }, distance: m,
        legs: [{
          steps: [
            { distance: m - 120, name: 'Hauptstrasse', maneuver: { type: 'depart' }, geometry: { coordinates: [a, mid] } },
            { distance: 120, name: 'Schulstrasse', maneuver: { type: 'turn', modifier: 'left' }, geometry: { coordinates: [mid, b] } },
            { distance: 0, name: '', maneuver: { type: 'arrive' } },
          ],
        }],
      }],
    };
  };
  const steps = await show([
    walkLeg('access', point(W1), point(S1, s1), T(4), 240, {
      approximate: true, distanceM: 300, steps: [step('walk', 0, 1, 'Walk about 300 m to Weil')],
    }),
    rideLeg('t1', callAt(0, s1, undefined, T(8)), callAt(1, s2, T(14))),
    walkLeg('egress', point(S2, s2), point(W2), T(14), 300, {
      approximate: true, distanceM: 360, steps: [step('walk', 0, 1, 'Walk about 360 m to Kunsthaus')],
    }),
  ], W2);
  const conn = S.journey.conn as { t0: number; t1: number };
  eq([conn.t0, conn.t1, JS.journeyStart(), JS.journeyEnd()], [T(4) * 1000, T(19) * 1000, T(4) * 1000, T(19) * 1000]);
  await settle();
  await settle();
  eq([conn.t0, conn.t1, JS.journeyStart(), JS.journeyEnd()], [T(4) * 1000, T(19) * 1000, T(4) * 1000, T(19) * 1000]);
  const iLast = steps.findIndex((x) => x.type === 'walk' && x.final), last = steps[iLast];
  assert(
    c20.fetched.filter((u) => u.includes('routed-foot')).length === 2 && c20.asked.length === 0
      && last.lines![0].length === 5 && same(last.lines![0][0], S2) && same(last.lines![0][4], W2)
      && last.walks![0].dist === 420 && !walkLines(iLast)[0].properties.approx
      && last.walks![0].dirs!.map((d) => d.text).join(' | ')
        === 'Walk 300 m along Hauptstrasse | Turn left and walk 120 m along Schulstrasse'
      && last.min === 5 && last.walkS === 300 && steps[0].walkS === 240 && steps[0].min === 4 && steps[0].t0 === T(4) * 1000,
    '20 OSRM',
  );

  const rwP = R.routeWalk(east(W1, 50), east(W2, -50));
  await settle();
  c20.asked[0].d.res({
    kind: 'direct', durationS: 600, distanceM: 600, approximate: true,
    geometry: [east(W1, 50), east(W2, -50)], levels: [null, null], steps: [],
  });
  const rw = await rwP;
  assert(rw.dist === 420 && rw.coords.length === 5 && rw.dirs!.length === 2 && rw.walkS === 600, '20 routeWalk OSRM');
  c20.foot = () => null;
  const rwP2 = R.routeWalk(east(W1, 80), east(W2, -80));
  await settle();
  c20.asked[1].d.res({
    kind: 'direct', durationS: 600, distanceM: 600, approximate: true,
    geometry: [east(W1, 80), east(W2, -80)], levels: [null, null], steps: [step('walk', 0, 1, 'Walk about 600 m')],
  });
  const rw2 = await rwP2;
  assert(rw2.approx && rw2.dist === 600 && rw2.walkS === 600, '20 OSRM miss');

  // 20b: walks-abroad & routed walks never call OSRM
  const c20b = app();
  c20b.features = ['walks-abroad'];
  c20b.foot = () => { throw new Error('no OSRM'); };
  const pAbr = R.routeWalk(A, C);
  await settle();
  c20b.asked[0].d.res({ kind: 'direct', durationS: 600, distanceM: 600, approximate: true, geometry: [A, C], levels: [null, null], steps: [] });
  const rAbr = await pAbr;
  assert((rAbr as { noPath?: boolean }).noPath && rAbr.walkS === 600 && c20b.fetched.every((u) => !u.includes('routed-foot')), '20 walks-abroad');
  const c20c = app();
  c20c.foot = () => { throw new Error('no OSRM'); };
  const pRt = R.routeWalk(A, B);
  await settle();
  c20c.asked[0].d.res(walk([A, [7.435, 46.945], B], { approxStart: 1 }));
  assert((await pRt).net && (await show(toDoor(), PLACE)).length > 0 && c20c.fetched.every((u) => !u.includes('routed-foot')), '20 routed no OSRM');

  // 21: late answer dropped after returning to original platform
  const c21 = app(), S1c = east(A, 100);
  const p1 = quayAt('q1', S1c, '1', 0, 'st:8503000'), p2 = quayAt('q2', S1c, '2', -1, 'st:8503000');
  const dep21 = (q: Quay): [StopCall, StopCall] => [callAt(0, q, undefined, T(10)), callAt(1, Q7(), T(30))];
  const s21 = await show([walkLeg('access', point(A), point(S1c, p1), T(8), 120), rideLeg('t2', ...dep21(p1))], B);
  await live('t2', dep21(p2));
  eq(c21.asked[0].body.to.quay, 'q2');
  await live('t2', dep21(p1));
  await answer(0, 420);
  assert(s21[0].walkS === 120 && JS.journeyStart() === T(8) * 1000, '21 dropped');
  await live('t2', dep21(p2));
  await answer(1, 420);
  assert(c21.asked.length === 2 && s21[0].walkS === 420 && JS.journeyStart() === T(3) * 1000, '21 re-asked');

  // 22: lift-only change & zero-time same quay
  app();
  const p7 = quayAt('q7', B, '7', 0), p8 = quayAt('q8', B, '8', 2);
  const lift: FakeWalkStep = { ...step('lift', 0, 1, 'Take the lift up to level 2'), durS: 150, distM: 0, level: 0, toLevel: 2 };
  const l1 = rideLeg('t1', callAt(0, Q1(), undefined, T(5)), callAt(1, p7, T(20)));
  const s22 = await show([
    l1,
    walkLeg('transfer', point(B, p7), point(B, p8), T(20), 150, { distanceM: 0, lifts: 1, geometry: [B, B], levels: [0, 2], steps: [lift] }),
    rideLeg('t2', callAt(3, p8, undefined, T(22)), callAt(4, Q2(), T(50))),
  ], A);
  const ch22 = s22.find((x) => x.type === 'change')!;
  assert(
    ch22.walkS === 150 && ch22.walkMin === 3 && ch22.walks![0].dirs!.some((d) => d.text === 'Take the lift up to level 2')
      && JS.spareOf(ch22).level === 'missed' && JS.spareOf(ch22).s === -30,
    '22 lift',
  );
  app();
  const s22b = await show([
    l1,
    walkLeg('transfer', point(B, p7), point(B, p7), T(20), 0, { distanceM: 0, geometry: [B, B], levels: [0, 0], steps: [] }),
    rideLeg('t2', callAt(3, p7, undefined, T(22)), callAt(4, Q2(), T(50))),
  ], A);
  const ch22b = s22b.find((x) => x.type === 'change')!;
  assert(ch22b.lines!.length === 0 && ch22b.walkMin === 0 && JS.spareOf(ch22b).text === '2 min to spare', '22 zero');

  // 23: arrival rounding
  app();
  const P23 = east(B, 150), Q23 = east(B, -200);
  const arr23 = (q: Quay): [StopCall, StopCall] => [callAt(0, Q1(), undefined, T(5)), callAt(1, q, T(30) + 40)];
  const s23 = await show([rideLeg('t1', ...arr23(Q7())), walkLeg('egress', point(B, Q7()), point(P23), T(30) + 40, 120)], P23);
  await live('t1', arr23(quayAt('q3', Q23, '3')));
  await answer(0, 143);
  assert(JS.journeyEnd() === T(33) * 1000 && s23.find((x) => x.type === 'walk' && x.final)!.t1 === T(33) * 1000, '23');

  // 24 & 25
  const c24 = app(), aft24 = (q: Quay, end: Quay): [StopCall, StopCall] => [callAt(3, q, undefined, T(26)), callAt(4, end, T(50))];
  const s24 = await show([l1, rideLeg('t2', ...aft24(quayAt('q8', B, '8'), Q2()))], A);
  const i24 = s24.findIndex((x) => x.type === 'change');
  eq(s24[i24].lines!.length, 0);
  await live('t2', aft24(quayAt('q18', B, '18', -1), quayAt('q3', C, '3', 0, 'st:8503000')));
  assert(walkLines(i24).length === 1 && c24.asked.length === 1 && c24.asked[0].body.to.quay === 'q18', '24');

  const c25 = app(), aft25 = (q: Quay): [StopCall, StopCall] => [callAt(3, q, undefined, T(26)), callAt(4, Q2(), T(50))];
  const ch25 = (await show([l1, rideLeg('t2', ...aft25(quayAt('q8', B, '8')))], A)).find((x) => x.type === 'change')!;
  await live('t2', aft25(quayAt('q12', P12, '12')));
  await rej(c25.asked[0].d);
  assert(JS.spareOf(ch25).est, '25 est');
  await live('t2', aft25(quayAt('q7b', B, '7')));
  assert(ch25.lines!.length === 0 && !JS.spareOf(ch25).est && JS.spareOf(ch25).text === '6 min to spare', '25 cleared');
});

group('Transfer time limits, mezzanine floors & list row timing (26-33)');
await testAsync('26-29, 31-33: WalkRequest.limitS, stale drop, model fallback, mezzanine & rowSteps', async () => {
  // 26
  const c26 = app(), ch26 = (await show(hillChange(120, 0), A)).find((x) => x.type === 'change')!;
  eq(JS.spareOf(ch26).s, 60);
  await live('t1', inT1(20));
  eq(c26.asked.length, 0);
  await live('t1', inT1(20.5));
  assert(c26.asked.length === 1 && c26.asked[0].body.limitS === 150 && c26.asked[0].body.to.quay === 'q9', '26 150s');
  await answer(0, 120);
  await live('t1', inT1(21.5));
  assert(c26.asked.length === 2 && c26.asked[1].body.limitS === 90, '26 90s');
  await answer(1, 85);
  eq(JS.spareOf(ch26).s, 5);
  await live('t1', inT1(21.5));
  eq(c26.asked.length, 2);

  // 27
  const c27 = app(), ch27 = (await show(hillChange(120, 0), A)).find((x) => x.type === 'change')!;
  await live('t1', inT1(21.5));
  eq(c27.asked[0].body.limitS, 90);
  await live('t1', inT1(21.55));
  assert(c27.asked.length === 2 && c27.asked[1].body.limitS === 87, '27 87s');
  await answer(0, 89);
  assert(JS.spareOf(ch27).s !== -2, '27 stale dropped');
  await answer(1, 86);
  eq(JS.spareOf(ch27).s, 1);

  // 28
  const c28 = app(), ch28 = (await show(hillChange(120, 0), A)).find((x) => x.type === 'change')!;
  await live('t2', outT2(23, quayAt('q12', P12, '12')));
  assert(c28.asked[0].body.to.quay === 'q12' && c28.asked[0].body.limitS === 180, '28 180s');
  await live('t1', inT1(21.5));
  assert(c28.asked.length === 2 && c28.asked[1].body.limitS === 90, '28 90s');
  await answer(0, 170);
  assert(JS.spareOf(ch28).s !== -80, '28 stale dropped');
  await answer(1, 88);
  assert(JS.spareOf(ch28).s === 2 && !JS.spareOf(ch28).est, '28 taken');

  // 29
  const c29 = app(), ch29 = (await show(hillChange(120, 20), A)).find((x) => x.type === 'change')!, lines29 = ch29.lines;
  await live('t1', inT1(20.5));
  await rej(c29.asked[0].d);
  assert(ch29.lines === lines29 && !JS.spareOf(ch29).est && JS.spareOf(ch29).s === 30, '29 kept');
  await live('t1', inT1(20.5));
  eq(c29.asked.length, 2);

  // 31
  const c31 = app('bern');
  await show(hillChange(120, 20), A);
  await res(c31.station[0], model([B, P9]));
  await live('t1', inT1(20.5));
  await live('t1', inT1(21));
  assert(c31.station.length === 1 && c31.asked.length === 0, '31 model not re-asked');

  // 32
  const c32 = app('bern'), ch32 = (await show(hillChange(120, 20), A)).find((x) => x.type === 'change')!;
  await res(c32.station[0], model([B, P9]));
  await live('t2', outT2(23, quayAt('q12', P12, '12')));
  eq(c32.station.length, 2);
  await res(c32.station[1], null as unknown as FakeModel);
  eq(c32.asked[0].body.limitS, 180);
  await live('t1', inT1(21.5));
  await answer(0, 170);
  assert(JS.spareOf(ch32).s !== -80 && (c32.station.length === 3 || c32.asked.length === 2), '32');

  // mezzanine vertex levels & connectors
  const cMz = app(), pend = R.stationWalk({ type: 'walk', lines: [[A, B]] }, { key: 'bern' });
  const mMz = model([A, B]);
  mMz.route.points = [[...A, 0], [...A, -0.5], [...B, -1]];
  mMz.route.steps = [
    { kind: 'elevator', from: 0, to: 1, level: 0, toLevel: -0.5, text: 'Lift down' },
    { kind: 'escalator', from: 1, to: 2, level: -0.5, toLevel: -1, text: 'Escalator down' },
  ];
  cMz.station[0].res(mMz);
  const rMz = await pend;
  assert(
    JSON.stringify(rMz?.walks[0].levels) === '[0,-0.5,-1]'
      && rMz?.floors?.map((f: KanteFloorChange) => f.connector).join(',') === 'lift,escalator',
    'mezzanine',
  );

  // 33: list row timed with station model
  const c33 = app('zh'), S1 = east(A, 100), q1S1 = quayAt('q1', S1, '1', 0, 'st:8503000');
  const legs33: Leg[] = [
    walkLeg('access', point(A), point(S1, q1S1), T(8), 120),
    rideLeg('t2', callAt(0, q1S1, undefined, T(10)), callAt(1, Q7(), T(30))),
  ];
  c33.planned = create(PlanResponseSchema, {
    journeys: [{ id: 'j1', dep: T(8), arr: T(30), durationS: T(30) - T(8), transfers: 0, walkS: 0, walkM: 0, legs: legs33 }],
  });
  const o33 = await J.plans(A, { lngLat: B }), conn33 = o33!.best;
  Object.assign(S.journey, { conn: null, steps: [], options: o33, dest: { lngLat: B, title: 'Kunsthaus' } });
  const row = R.rowSteps(conn33, 'Kunsthaus');
  assert(JS.startOf(row, conn33) === T(8) * 1000 && c33.station.length === 1, '33 initial');
  await res(c33.station[0], model([S1, S1], true, 600));
  assert(JS.startOf(row, conn33) === T(0) * 1000 && c33.listDrawn > 0 && R.rowSteps(conn33, 'Kunsthaus') === row, '33 model updated row');
  S.journey.conn = conn33;
  S.journey.steps = JS.buildSteps(conn33, 'Kunsthaus');
  R.rowTimesInto(conn33, S.journey.steps);
  eq(JS.journeyStart(), T(0) * 1000);
  R.refineWalks(1);
  await settle();
  assert(
    c33.station.length === 1 && JS.journeyStart() === T(0) * 1000
      && S.journey.steps[0].walkS === 600 && R.rowSteps(conn33, 'Kunsthaus') === S.journey.steps,
    '33 sheet reuses row',
  );
});

finish('walkrefine');
