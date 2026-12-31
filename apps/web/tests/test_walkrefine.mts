// Tests for how a journey's walks are drawn, refined, and rerouted while open (apps/web/src/app/routing.ts,
// apps/web/src/engine-journey.ts, apps/web/src/app/journey-steps.ts, apps/web/src/app/live-engine.ts). Offline; 39 scenarios.
//
//   node --experimental-test-module-mocks apps/web/tests/test_walkrefine.mts
import { resolveSettings } from '../src/settings-store.ts';
import { loadRules } from '../src/rules.ts';
import { foregroundPlan } from '../src/plan-flow.ts';
import { create, type MessageInitShape } from '@bufbuild/protobuf';
import type { KanteFloorChange } from '../src/engine.ts';
import {
  LiveState,
  QuayPrecision,
  Stairs,
  coord,
  ll,
  type Coord,
  type Leg,
  type PlanResponse,
  type Quay,
  type StopCall,
  type Trip,
  type WalkPointSchema,
  type WalkRequestSchema,
} from '../src/kante-api.ts';
import {
  JourneySaidSchema,
  PlanResponseSchema,
  RefreshResponseSchema,
  StopCallSchema,
  TripSchema,
  type HeldJourneySchema,
  type RefreshResponse,
} from '../src/gen/kante/v1/engine_pb.js';
import {
  chosen,
  assert,
  callAt,
  defer,
  east,
  eq,
  fakeModule,
  finish,
  group,
  loadMod,
  noOwnVehicle,
  nothing,
  pbWalk,
  quayAt,
  rideLeg,
  settle,
  stubExports,
  deepEq,
  test,
  testAsync,
  walkLeg,
  withGlobals,
  type Deferred,
  type FakeEngineWalk,
  type FakeWalkStep,
  sayer,
  withRules,
} from './test-util.mts';
withRules();
await loadRules();

type WalkInit = MessageInitShape<typeof WalkRequestSchema>;
type WalkReq = WalkInit & { from: NonNullable<WalkInit['from']>; to: NonNullable<WalkInit['to']> };
type Held = MessageInitShape<typeof HeldJourneySchema>;
type PointInit = MessageInitShape<typeof WalkPointSchema>;
type FakeEnd = {
  gps?: boolean;
  platform?: boolean;
  level?: number | null;
  ref?: string | null;
  quay?: string;
  exact?: boolean;
};
type FakeQuay = { id?: string; pos: Coord; precision: QuayPrecision; label: string; level: number };
type FakeStop = { quay?: { label: string; id?: string } | FakeQuay };
type FakeRouted = {
  levels?: (number | null)[];
  coords: LngLat[];
  dist: number | null;
  approx?: boolean;
  net?: boolean;
  walkS?: number;
  noPath?: boolean;
  door?: { ll: LngLat; type: string; addr: string } | null;
  dirs?: { text: string }[];
  covered?: { kind: string; coords: LngLat[] }[];
  approxTo?: number | null;
  approxFrom?: number | null;
  floors?: KanteFloorChange[];
};
type FakeStep = {
  type: string;
  lines?: LngLat[][];
  ends?: [FakeEnd, FakeEnd][];
  walks?: FakeRouted[];
  prev?: { to: FakeStop };
  next?: { from: FakeStop };
  from?: null;
  kanteWalk?: boolean;
  final?: boolean;
  via?: string;
  toName?: string;
  prevRide?: object;
  nextRide?: object;
  t0?: number;
  t1?: number;
  min?: number;
  walkMin?: number;
  walkS?: number;
  walkEst?: boolean;
  newWay?: boolean;
  s?: { stops: object[]; legs: object[] };
};
type FakeModel = {
  origin: LngLat;
  route: {
    points: (LngLat | XYL)[];
    steps: object[];
    fromStop: boolean;
    toStop: boolean;
    blocked?: boolean;
    relaxed?: string[];
    length: number;
    seconds: number;
    laid?: boolean;
  };
  /** The way over the floors, where it is known. */
  laid?: XYL[];
};
type AppPage = {
  asked: { body: WalkReq; d: Deferred<FakeEngineWalk>; publicWalk: boolean }[];
  station: Deferred<FakeModel>[];
  solids: { key: string; d: Deferred<object> }[];
  plan: { key: string } | null;
  planned: PlanResponse | null;
  trips: Record<string, Trip>;
  held: Held[][];
  refresh: () => Promise<RefreshResponse>;
  listDrawn: number;
};
/** One line of the way, as it goes to the map. */
type RouteLeg = {
  step: number;
  kind: string;
  path: LngLat[];
  done?: boolean;
  approx?: boolean;
  approxStart?: number | null;
  approxEnd?: number | null;
  levels?: number[] | null;
  changes?: { at: LngLat; from: number; to: number; way: string }[];
  covered?: [number, number, boolean][];
  door?: LngLat;
  rail?: { under: boolean; portal: boolean }[];
};

let page: AppPage;
const prefs = {
  walkKmh: 4.68,
  stepFree: false,
  fewerStairs: false,
  noEscalators: false,
  wheelchair: false,
  extraChangeMin: 0,
  maxWalkMin: 20,
};
const pushD = <T,>(fn: (d: Deferred<T>) => void) => {
  const d = defer<T>();
  fn(d);
  return d.p;
};
const stubs: [string, string[], Record<string, unknown>?][] = [
  ['map.ts', ['map', 'dropPadding']],
  ['overlays.ts', ['refreshOverlays'], { INK: '#000' }],
  ['search.ts', ['destMarker', 'startMarker']],
  ['search-pins.ts', ['clearPlacePins', 'render']],
  [
    'trip-ends.ts',
    ['blurSearch', 'closeTimeSheet', 'setField', 'setFollowing', 'setPlanOpen', 'setVia', 'updateWhenChip'],
  ],
  ['pins.ts', ['armPin', 'pinMenu']],
  ['sheet.ts', ['cancelSheetDrag', 'dismissSheet', 'sheetOverSearch', 'kBtn', 'kIcon', 'kSaid', 'kSeen']],
  ['pill.ts', ['askWithMap', 'updateProgress', 'updatePillTimes', 'goToStep']],
  ['journey-nav.ts', ['planClosed']],
  ['location.ts', [], { userLngLat: null }],
  ['painted.ts', [], { painted: nothing }],
  ['journey-map.ts', ['setRoute'], { jBody: null, jFoot: null, jHead: null }],
  ['platforms.ts', ['PLATFORMS'], { platformKey: (p: string | null | undefined) => String(p || '').toUpperCase() }],
  ['../extensions/host.ts', ['switchRow']],
  [
    'tracking.ts',
    ['nowMarker', 'placeUserDot', 'vehMarker'],
    {
      journeyProgress: () => null,
      stepKm: () => 0,
      stopKms: () => null,
      tripLive: () => true,
      gpsPlace: () => ({ t: null, p: null, here: null }),
    },
  ],
  [
    'sheet-content.ts',
    ['queueSheet', 'renderHead', 'renderSheet'],
    {
      refreshList: () => {
        page.listDrawn++;
      },
    },
  ],
  ['station-walk.ts', [], { s3Plan: () => page.plan, s3Prefs: () => ({}) }],
  [
    'walk-reroute.ts',
    ['rerouteTimes'],
    { rerouteAsk: () => ({ time: 0, limitS: null }), walkInput: () => ({}), applyWalk: () => {} },
  ],
  [
    'live-vehicles.ts',
    ['vehUpdate'],
    {
      vehShowsTrip: () => false,
      platformOf: (s: FakeStop) => (s.quay && s.quay.label) || '–',
      platformWord: () => 'Platform',
      levelShort: (l: number) => (l < 0 ? '−' + -l : String(l)),
      splitPlatform: (p: string) => ({ num: p || '', sectors: '' }),
    },
  ],
  ['../settings.ts', [], { SETTINGS: { prefs: () => prefs, routing: () => resolveSettings(prefs).options } }],
  ['../live.ts', [], { KANTE_LIVE: { isLive: () => true, liveInfoOf: () => ({}) } }],
  [
    '../station3d.ts',
    ['indoor'],
    {
      Station3D: {
        loadData: () => pushD<FakeModel>((d) => page.station.push(d)),
        loadSolid: (key: string) => pushD<object>((d) => page.solids.push({ key, d })),
        preload: nothing,
        on: () => nothing,
      },
      stationRouter: () => ({
        shape: async (m: FakeModel) => !!m.laid && !!(m.route = { ...m.route, points: m.laid, laid: true }),
        z: (_m: FakeModel, l: number) => l * 4.5,
        route: (m: FakeModel) => m.route,
        toLngLat: (_m: FakeModel, p: LngLat) => p,
      }),
    },
  ],
  [
    '../engine.ts',
    [],
    {
      KANTE: {
        available: () => true,
        base: 'https://engine.test',
        uicOf: (id: string) => id,
        failure: () => 'down',
        plan: async () => chosen(page.planned),
        liveTrip: async (id: string) => page.trips[id] || null,
        refresh: (journeys: Held[]) => (page.held.push(journeys), page.refresh()),
        walk: (body: WalkReq, publicWalk = false) =>
          pushD<FakeEngineWalk>((d) => page.asked.push({ body, d, publicWalk })).then((w) => pbWalk(w)),
      },
    },
  ],
];
for (const [m, n, e] of stubs) fakeModule(m, stubExports(n, e));
noOwnVehicle();
Object.assign(globalThis, {
  requestAnimationFrame: (f: () => void) => f(),
  document: { hidden: false, body: { classList: { contains: () => false } } },
});

const R = await loadMod('routing.ts'),
  S = await loadMod('state.ts'),
  JS = await loadMod('journey-steps.ts'),
  LE = await loadMod('live-engine.ts');
const KJ = (await loadMod('../engine-journey.ts')).KanteJourney;
const J = { ...KJ, routed: (leg: FakeEngineWalk): FakeRouted | null => KJ.routed(pbWalk(leg)) };

function app(planKey?: string): AppPage {
  foregroundPlan.restore({}, true);
  page = {
    asked: [],
    solids: [],
    station: [],
    plan: planKey ? { key: planKey } : null,
    planned: null,
    trips: {},
    held: [],
    refresh: async () => create(RefreshResponseSchema, { trips: Object.values(page.trips), realtime: true }),
    listDrawn: 0,
  };
  Object.assign(S.journey, {
    steps: [],
    req: 1,
    routeKey: '',
    conn: null,
    dest: null,
    options: { request: { publicTrip: true } },
  });
  S.tracking.geoVersion = 0;
  R.forgetStationWalks();
  return page;
}

const A: LngLat = [7.43, 46.94],
  B: LngLat = [7.44, 46.95],
  C: LngLat = [7.45, 46.96],
  ENT = 'In at the entrance, Bundesgasse 3';
const PLACE = east(B, 300),
  DOOR = east(B, 296),
  P9 = east(B, 150),
  P12 = east(B, 400);
const NOW = Math.floor(Date.now() / 60000) * 60,
  T = (min: number) => NOW + min * 60,
  Tms = (min: number) => T(min) * 1000;
const stop = (label: string): FakeStop => ({ quay: { label } }),
  aRide = (): FakeStep => ({ type: 'ride', s: { stops: [], legs: [] } });
const chStep = (lines: LngLat[][], more?: Partial<FakeStep>): FakeStep => ({
  type: 'change',
  lines,
  prev: { to: stop('1') },
  next: { from: stop('2') },
  ...more,
});
const wStep = (lines: LngLat[][], ends: [FakeEnd, FakeEnd][], p: string, more?: Partial<FakeStep>): FakeStep => ({
  type: 'walk',
  lines,
  ends,
  from: null,
  next: { from: stop(p) },
  kanteWalk: true,
  ...more,
});
const step = (kind: string, from: number, to: number, text = kind): FakeWalkStep => ({
  kind,
  text,
  distM: 10,
  durS: 8,
  from,
  to,
});
const doorAt = (p: LngLat) => ({ lat: p[1], lon: p[0], kind: 'addr', addr: 'Bundesgasse 3' });
const walk = (cs: LngLat[], more?: Partial<FakeEngineWalk>): FakeEngineWalk => ({
  kind: 'direct',
  durationS: 80,
  distanceM: 100,
  approximate: false,
  geometry: cs,
  levels: cs.map(() => null),
  steps: [step('walk', 0, cs.length - 1)],
  ...more,
});
const approx = (a: LngLat, b: LngLat, durationS: number, distanceM: number, more?: Partial<FakeEngineWalk>) =>
  walk([a, b], { durationS, distanceM, approximate: true, steps: [], ...more });
const model = (line: LngLat[], toStop = true, seconds = 80, steps: object[] = []): FakeModel => ({
  origin: line[0],
  route: { points: line, steps, fromStop: true, toStop, length: 100, seconds },
});
const at = (b: WalkReq['to']) => (b.pos ? ll(b.pos as Coord) : null);
const same = (p: LngLat | null, q: LngLat) => !!p && p[0] === q[0] && p[1] === q[1];
const point = (p: LngLat, quay?: Quay): PointInit => ({
  name: quay ? quay.stationName : 'Kunsthaus',
  pos: coord(p),
  quay,
});
async function done<T>(d: Deferred<T>, v: T | string, fail = false) {
  if (fail) d.rej(new Error(String(v)));
  else d.res(v as T);
  await settle();
}
const ansS = (k: number, line: LngLat[] | null, toStop = true, sec = 80) =>
  done(page.station[k], line ? model(line, toStop, sec) : (null as unknown as FakeModel));
const rejS = (k: number) => done(page.station[k], '404', true);
const resA = (k: number, w: FakeEngineWalk) => done(page.asked[k].d, w),
  rejA = (k: number) => done(page.asked[k].d, 'down', true);
const nAsk = () => page.asked.length,
  nSt = () => page.station.length,
  body = (k = 0) => page.asked[k].body;
const mkPlan = (legs: Leg[]): PlanResponse => {
  const f = legs[0].kind,
    l = legs.at(-1)!.kind;
  const dep = f.case === 'ride' ? f.value.from!.dep! : f.value!.dep,
    arr = l.case === 'ride' ? l.value.to!.arr! : l.value!.arr;
  const transfers = legs.filter((x) => x.kind.case === 'ride').length - 1;
  return create(PlanResponseSchema, {
    journeys: [{ id: 'j1', dep, arr, durationS: arr - dep, transfers, walkS: 0, walkM: 0, legs }],
  });
};
async function show(legs: Leg[], dest: LngLat, planKey?: string | false): Promise<FakeStep[]> {
  if (planKey !== false) app(planKey);
  page.planned = mkPlan(legs);
  const o = await J.plans(A, { lngLat: dest });
  Object.assign(S.journey, {
    conn: o!.best,
    dest: { lngLat: dest, title: 'Kunsthaus' },
    steps: JS.buildSteps(o!.best, 'Kunsthaus'),
  });
  R.refineWalks(1);
  return S.journey.steps;
}
async function live(tripId: string, calls: StopCall[]) {
  page.trips[tripId] = create(TripSchema, { tripId, serviceDate: '2026-11-23', calls });
  await LE.livePoll();
  await settle();
}
async function askWalk(from: LngLat, to: LngLat, ans: FakeEngineWalk | Error, ends?: [FakeEnd, FakeEnd]) {
  const p = R.routeWalk(from, to, ends);
  await settle();
  const q = page.asked.at(-1)!;
  if (ans instanceof Error) q.d.rej(ans);
  else q.d.res(ans);
  return { body: q.body, r: (await p) as FakeRouted };
}
const answer = (k: number, durationS: number, more: Partial<FakeEngineWalk> = {}) => {
  const x = page.asked[k];
  return x
    ? done(
        x.d,
        walk([at(x.body.from)!, at(x.body.to)!], { durationS, distanceM: Math.round(durationS * 1.3), ...more }),
      )
    : settle();
};
const legs = (ss: FakeStep[]) => JS.routeLegs(ss) as RouteLeg[];
const walkLines = (i: number) => legs(S.journey.steps).filter((l) => l.step === i && l.kind === 'walk');
const isApprox = (i: number) => !!(walkLines(i)[0].approx || walkLines(i)[0].approxStart);
const hasDir = (s: FakeStep, txt: string) => s.walks!.at(-1)!.dirs!.some((d) => d.text === txt);
const sp = (s: FakeStep) => JS.spareOf(s);
const idxOf = (ss: FakeStep[], type: string) => ss.findIndex((x) => x.type === type && (type !== 'walk' || x.final));
const fin = (ss: FakeStep[]) => ss[idxOf(ss, 'walk')],
  chg = (ss: FakeStep[]) => ss[idxOf(ss, 'change')];
function initStep(steps: FakeStep[], key?: string): FakeStep {
  app(key);
  S.journey.steps.push(...steps);
  R.refineWalks(1);
  return steps[0];
}
function refExpect(o: object | null, patch: object, n?: number, kind: 'ask' | 'st' = 'ask') {
  if (o) Object.assign(o, patch);
  R.refineWalks(1, true);
  if (n !== undefined) eq(kind === 'ask' ? nAsk() : nSt(), n);
}
async function expectAsk(act: () => Promise<unknown>, n: number, limitS?: number, quay?: string) {
  await act();
  eq(nAsk(), n);
  if (limitS !== undefined) eq(body(n - 1).limitS, limitS);
  if (quay !== undefined) eq(body(n - 1).to.quay, quay);
}
async function ansSpare(k: number, dur: number, ch: FakeStep, s: number, notEq = false) {
  await answer(k, dur);
  assert(notEq ? sp(ch).s !== s : sp(ch).s === s, `spare ${notEq ? '!=' : '='} ${s}`);
}
const qEdge = (p: LngLat, label: string, withId = true): FakeQuay => ({
  ...(withId ? { id: `q${label}` } : {}),
  pos: coord(p),
  precision: QuayPrecision.EDGE,
  label,
  level: 0,
});
const mkRide = (dep: string, arr: string, d: LngLat, a: LngLat, withId = true) => {
  const stops = [{ quay: qEdge(d, dep, withId) }, { quay: qEdge(a, arr, withId) }];
  const s = withId ? { stops, from: stops[0], to: stops[1], legs: [{}] } : { stops, legs: [{}] };
  return {
    type: 'ride',
    s,
    depLL: d,
    arrLL: a,
    depAt: J.at(s, 0),
    arrAt: J.at(s, 1),
    stops: [d, a],
    path: [d, a],
  };
};
const qSt = (id: string, p: LngLat, label: string, lvl = 0) => quayAt(id, p, label, lvl, 'st:8503000');
const Q1 = qSt('q1', A, '1'),
  Q2 = qSt('q2', A, '2'),
  Q7 = quayAt('q7', B, '7'),
  Q8 = quayAt('q8', B, '8');
const Q9 = quayAt('q9', P9, '9'),
  Q12 = quayAt('q12', P12, '12');
const inT1 = (arr: number, q: Quay = Q7, t = T(arr)): [StopCall, StopCall] => [
  callAt(0, Q1, undefined, T(5)),
  callAt(1, q, t),
];
const depFrom = (q: Quay, dep = 10): [StopCall, StopCall] => [callAt(0, q, undefined, T(dep)), callAt(1, Q7, T(30))];
const outT2 = (dep: number, q: Quay = Q9, end: Quay = Q2): [StopCall, StopCall] => [
  callAt(3, q, undefined, T(dep)),
  callAt(4, end, T(50)),
];
const t1 = (m: number) => live('t1', inT1(m)),
  t2 = (dep: number, q: Quay = Q12, end?: Quay) => live('t2', outT2(dep, q, end));
const egress = (dest: LngLat, secs: number, more: Partial<FakeEngineWalk> = {}, t = T(30), q: Quay = Q7): Leg[] => [
  rideLeg('t1', ...inT1(30, q, t)),
  walkLeg('egress', point(B, q), point(dest), t, secs, more),
];
const access = (q: Quay, walkDep = 8, secs = 120): Leg[] => [
  walkLeg('access', point(A), point(ll(q.pos!), q), T(walkDep), secs),
  rideLeg('t2', ...depFrom(q)),
];
const toDoor = (): Leg[] =>
  egress(PLACE, 240, {
    geometry: [B, east(B, 150), DOOR],
    levels: [null, null, null],
    steps: [step('walk', 0, 2)],
    door: { lat: DOOR[1], lon: DOOR[0], kind: 'main' },
  });
const xfer = (dep: number, secs: number, on: Quay = Q9, more?: Partial<FakeEngineWalk>): Leg[] => [
  rideLeg('t1', ...inT1(20)),
  walkLeg('transfer', point(B, Q7), point(ll(on.pos!), on), T(20), secs, more),
  rideLeg('t2', ...outT2(dep, on)),
];
const startHill = async (climb = 0, key?: string) =>
  chg(await show(xfer(23, 120, Q9, climb ? { climbM: climb } : {}), A, key));

group('Walk refinement, requay & station models (1-10)');
test('a sector change on the same platform refreshes the walk once', () => {
  const ride = mkRide('1', '5', B, C);
  const stop = ride.s.stops[0];
  stop.quay = Object.assign(qEdge(B, '1'), { sectors: 'A' });
  const steps = [{ ...ride, depAt: J.at(ride.s, 0), arrAt: J.at(ride.s, 1) }, { type: 'arrive' }];
  let updates = 0;
  stop.quay = Object.assign(qEdge(B, '1'), { sectors: 'D' });
  J.requay(steps, () => updates++);
  J.requay(steps, () => updates++);
  eq(updates, 1);
});
test('a changed platform is said only where one name took the place of another', () => {
  const near: LngLat = [B[0] + 0.00004, B[1]],
    said = (before: string, after: string, to = C) => {
      const a = mkRide('1', '5', P9, A),
        b = mkRide(before, '7', B, C);
      const ch = Object.assign(
        { type: 'change', lines: [[A, B]], points: [A, B], walkS: 300, prev: a.s, next: b.s },
        {} as Pick<FakeStep, 'newWay' | 'walkEst'>,
      );
      b.s.stops[0].quay = qEdge(to, after);
      J.requay([a, ch, b, { type: 'arrive' }], nothing);
      return [!!ch.newWay, !!ch.walkEst];
    };
  deepEq(said('6', '8'), [true, true]);
  deepEq(said('6', '8', B), [true, true], 'old directions at identical station coordinates expire too');
  deepEq(said('6', '6', near), [false, true], 'moved a little');
  deepEq(said('6A', '6 CD'), [false, true], 'another sector');
  deepEq(said('', '6'), [false, true], 'named for the first time');
  deepEq(said('6', ''), [false, true], 'not known any more');
  deepEq(said('6A', '8A'), [true, true]);
});
await testAsync('to a changed platform a guessed way stays estimated until there is a real one', async () => {
  const st = initStep([chStep([[A, B]])]);
  refExpect(st, { lines: [[A, C]], newWay: true, walkEst: true }, 1);
  await resA(0, approx(A, C, 120, 100));
  deepEq([st.walkS, st.walkEst, st.newWay], [120, true, true]);
  refExpect(st, { lines: [[A, P9]] }, 2);
  await resA(1, walk([A, B, P9], { durationS: 200 }));
  deepEq([st.walkS, st.walkEst, st.newWay], [200, false, false]);
});
await testAsync('1-3: cancelled walk, moved station walk & same-point platform change', async () => {
  const st1 = initStep([chStep([[A, B]])]); // 1
  eq(nAsk(), 0);
  refExpect(st1, { lines: [[A, C]] }, 1);
  refExpect(st1, { lines: [] });
  await resA(0, walk([A, [7.435, 46.945], C]));
  eq(st1.lines!.length, 0);
  const st2 = initStep([chStep([[A, B]])], 'bern'); // 2
  refExpect(st2, { lines: [[A, C]] }, 2, 'st');
  await ansS(1, [A, [7.44, 46.955], C]);
  await ansS(0, [A, [7.435, 46.945], B]);
  assert(st2.lines![0][2] === C, 'drops older model');
  refExpect(null, {}, 2, 'st');
  const st3 = initStep([{ type: 'walk', lines: [[A, B]], next: { from: stop('1') }, from: null }], 'bern'); // 3
  refExpect(st3.next!.from, { quay: { label: '2' } }, 2, 'st');
  await ansS(1, [A, [7.44, 46.951], B]);
  await ansS(0, [A, [7.44, 46.949], B]);
  eq(st3.lines![0][1][1], 46.951);
  refExpect(null, {}, 2, 'st');
  refExpect(st3.next!.from, { quay: { label: '3' } }, 3, 'st');
  const w = { type: 'walk', lines: [[A, B]] },
    ride = mkRide('1', '5', B, C, false);
  let ch = 0;
  J.requay([w, ride, { type: 'arrive' }], () => ch++);
  eq(ch, 0);
  const line = (ride.path = ride.stops); // (straight from stop to stop)
  ride.s.stops[0].quay = qEdge(B, '2', false);
  J.requay([w, ride, { type: 'arrive' }], () => ch++);
  assert(ch === 1 && ride.depAt.edge.ref === '2' && w.lines[0][1] === B, 'requay same-point ref');
  assert(ride.path === line, 'requay same point: the same line');
  ride.s.stops[0].quay = qEdge(A, '2', false);
  J.requay([w, ride, { type: 'arrive' }], nothing);
  assert(
    ride.path === ride.stops && ride.path !== line && ride.path[0][0] === A[0] && ride.path.length === 2,
    'requay: a new line, still straight',
  );
});

test('4, 7 & 30: KanteJourney.routed() details, requay() cleanup & officialMinS', () => {
  const geom: LngLat[] = [A, [7.432, 46.942], [7.435, 46.945], [7.438, 46.948], B];
  const leg = walk(geom, {
    kind: 'egress',
    durationS: 300,
    distanceM: 400,
    door: doorAt(B),
    covered: [{ kind: 'arcade', from: 1, to: 2 }],
    approxStart: 1,
    approxEnd: 3,
    steps: [
      step('depart', 0, 0),
      step('walk', 0, 2, 'Walk 200 m under the arcades along Marktgasse'),
      { ...step('stairs-down', 2, 3), level: 0, toLevel: -1 },
      step('walk', 3, 4),
      step('arrive', 4, 4),
    ],
  });
  const r = J.routed(leg)!,
    old = J.routed(walk([A, B], { durationS: 60, distanceM: 80 }))!;
  const none = J.routed(approx(A, B, 200, 80))!,
    empty = J.routed({ durationS: 60, distanceM: 0, approximate: true, geometry: [A], levels: [null], steps: [] });
  const sf = J.routed({ ...leg, door: undefined, noStepFreeDoor: true })!;
  assert(
    r.net &&
      JSON.stringify(r.coords) === JSON.stringify(geom) &&
      r.dist === 400 &&
      r.door?.addr === 'Bundesgasse 3' &&
      r.door.type === 'address' &&
      r.dirs!.at(-1)!.text === ENT &&
      r.covered!.length === 1 &&
      same(r.covered![0].coords[1], geom[2]) &&
      r.approxTo === 1 &&
      r.approxFrom === 3 &&
      r.floors!.length === 1 &&
      r.floors![0].from === 0 &&
      r.floors![0].to === -1,
    'routed full',
  );
  assert(
    old.door === null && !old.covered!.length && old.approxTo === null && old.approxFrom === null,
    'routed legacy',
  );
  assert(
    none.approx && none.coords.length === 2 && none.walkS === 200 && none.dist === 80 && empty === null,
    'routed approx & empty',
  );
  assert(
    sf.dirs!.some((d: { text: string }) => d.text === 'No step-free entrance is mapped for this building') &&
      sf.door === null,
    'noStepFreeDoor',
  );
  app(); // 7: requay
  const D: LngLat = [7.46, 46.965],
    mkPair = () => {
      const a = mkRide('1', '5', A, B),
        b = mkRide('6', '7', C, [7.47, 46.97]);
      return {
        a,
        b,
        ch: { type: 'change', lines: [[B, C]], points: [B, C], walkMin: 5, walkS: 300, prev: a.s, next: b.s },
      };
    };
  const p1 = mkPair(),
    p2 = mkPair(),
    r5 = mkRide('1', '5', A, B),
    arrive = { type: 'arrive', from: r5.s, end: B };
  p1.b.s.stops[0].quay = qEdge(B, '6');
  J.requay([p1.a, p1.ch, p1.b, { type: 'arrive' }], nothing);
  assert(!p1.ch.lines.length && p1.ch.walkMin === 0 && p1.ch.walkS === 0, 'zeroed change');
  p2.b.s.stops[0].quay = qEdge(D, '8');
  let nCh = 0;
  J.requay([p2.a, p2.ch, p2.b, { type: 'arrive' }], () => nCh++);
  assert(nCh === 1 && same(p2.ch.lines[0][1], D) && !nAsk(), 'straight redraw without request');
  r5.s.stops[1].quay = qEdge(C, '6');
  J.requay([r5, arrive], nothing);
  assert(same(arrive.end, C), 'arrive follows last ride');
  const w30 = walk([B, P9], { durationS: 120, distanceM: 600, steps: [{ ...step('walk', 0, 1), durS: 420 }] }); // 30
  assert(J.routed({ ...w30, officialMinS: 180 })!.dist === null && J.routed(w30)!.dist === 600, 'officialMinS metres');
});

await testAsync('Station preloads require a public journey both at planning and when the timer fires', async () => {
  app('bern');
  const { activate } = await loadMod('../extensions/station-3d/index.ts'),
    { Station3D } = await loadMod('../station3d.ts'),
    timers: (() => void)[] = [],
    loaded: string[] = [];
  let planned!: (event: object) => void;
  activate({
    contribute: (slot: string, handler: typeof planned) => {
      if (slot === 'journey.planned') planned = handler;
    },
    signal: new AbortController().signal,
    onDispose: nothing,
  });
  const event = { req: 1, steps: [chStep([[A, B]])] };
  Station3D.preload = (key: string) => loaded.push(key);
  withGlobals({ setTimeout: (fn: () => void) => timers.push(fn) }, () => {
    S.journey.options = null;
    planned(event);
    eq(timers.length, 0);
    S.journey.options = { request: { publicTrip: true } };
    planned(event);
    S.journey.options = { request: { publicTrip: false } };
    timers.shift()!();
    eq(loaded, []);
    S.journey.options = { request: { publicTrip: true } };
    planned(event);
    timers.shift()!();
    eq(loaded, ['bern']);
  });
});

await testAsync('Private platform transfers stay local, including a late station fallback', async () => {
  app();
  const st = chStep([[A, B]], { ends: [[{ quay: 'q1' }, { quay: 'q2' }]] }),
    plan = { key: 'bern' };
  await withGlobals({ window: {} }, async () => {
    S.journey.options = { request: { publicTrip: false } };
    const local = R.stationWalk(st, plan);
    eq([nSt(), nAsk(), page.asked[0]?.publicWalk], [0, 1, false]);
    await answer(0, 90);
    await local;
    S.journey.options = { request: { publicTrip: true } };
    const remote = R.stationWalk(st, plan);
    eq(nSt(), 1);
    await ansS(0, null);
    eq(page.asked[1].publicWalk, true);
    await answer(1, 90);
    await remote;
  });
  app();
  await withGlobals({ window: { STATION3D: { bern: model([A, B]) } } }, async () => {
    S.journey.options = null;
    const local = await R.stationWalk(st, plan);
    eq([nSt(), nAsk(), local.walks[0].walkS], [0, 0, 80]);
    R.forgetStationWalks();
    const late = R.stationWalk(st, plan);
    S.journey.options = { request: { publicTrip: true } };
    eq(await late, null);
    eq([nSt(), nAsk()], [0, 0]);
  });
});

await testAsync('Station links use the current ride and retain the engine walk for an unreported barrier', async () => {
  app();
  const st = chStep([[A, C]], { ends: [[{}, { quay: 'old' }]] }),
    plan = { key: 'bern', from: { ll: A }, to: { ll: B } };
  const transfer = R.stationWalk(st, plan);
  await ansS(0, [A, P9], false);
  eq(nAsk(), 1);
  eq([at(body().to), body().to.exact, body().to.quay, page.asked[0].publicWalk], [B, true, undefined, false]);
  await answer(0, 60);
  eq((await transfer).walks.length, 2);

  app();
  const unavailable = R.stationWalk(st, plan),
    stairs = model([A, B]);
  stairs.route.relaxed = ['stepFree'];
  await done(page.station[0], stairs);
  eq(await unavailable, null);
  eq(nAsk(), 0);
});

await testAsync('the way over the floors: what it is fetched for, and what is still open when it comes', async () => {
  const D: LngLat = [7.44, 46.955];
  type Asked = FakeStep & { _askFor?: object; _netFor?: object };
  const begin = async (options: object, more: object = {}, net?: object) => {
    const st = initStep([chStep([[A, B]])], 'bern') as Asked,
      m = Object.assign(model([A, C], false), { laid: [A, D, C].map(([x, y]): XYL => [x, y, 0]) });
    S.journey.options = { request: options };
    R.forgetStationWalks();
    Object.defineProperty(navigator, 'connection', { configurable: true, value: net });
    const went = async (street: () => Promise<unknown>) => {
      R.refineWalks(1);
      if (page.station.length) await done(page.station.at(-1)!, m); // (the first is from initStep)
      for (let k = 0; k < 20 && !nAsk(); k++) await settle();
      await street();
      await settle();
    };
    return { st, went, globals: { window: { STATION3D: { bern: m }, ...more } } };
  };
  const fetched = async (options: object, more?: object, net?: object) => {
    const { went, globals } = await begin(options, more, net);
    await withGlobals(globals, () => went(() => answer(0, 90)));
    return page.solids.length;
  };
  deepEq(
    [
      await fetched({ publicTrip: true }),
      await fetched({ publicTrip: false }),
      await fetched({ publicTrip: false }, { STATION3D_SOLID: { bern: {} } }),
      await fetched({ publicTrip: true }, {}, { saveData: true }),
      await fetched({ publicTrip: true }, {}, { effectiveType: '3g' }),
      await fetched({ publicTrip: true }, {}, { effectiveType: '4g' }),
    ],
    [1, 0, 1, 0, 0, 1],
  );
  for (const isAnswered of [true, false]) {
    const { st, went, globals } = await begin({ publicTrip: true });
    await withGlobals(globals, async () => {
      await went(() => (isAnswered ? answer(0, 90) : rejA(0)));
      eq(st.lines![0].length, 2);
      await done(page.solids[0].d, {});
      await settle();
    });
    eq(st.lines![0].length, 3, 'laid over the floors');
    eq(st._netFor === st.lines, isAnswered);
    eq(st._askFor === undefined, !isAnswered, 'the street part is asked for again');
  }
  const { st, went, globals } = await begin({ publicTrip: true });
  await withGlobals(globals, async () => {
    await went(() => answer(0, 90));
    R.newWalkRev(st);
    await done(page.solids[0].d, {});
    await settle();
  });
  eq(st.lines![0].length, 2, 'too late: the walk is being asked for anew');
});

await testAsync('5, 6, 8, 9 & 10: routeWalk(), doors, double platform change & model 404 fallback', async () => {
  const st5 = fin(await show(toDoor(), PLACE)); // 5
  assert(same(st5.lines![0][2], DOOR) && !nAsk(), 'planned to door');
  await expectAsk(() => live('t1', inT1(30, quayAt('q3', C, '3'))), 1);
  assert(same(at(body().to), PLACE), 'rerouted to place');
  await answer(0, 300);
  await expectAsk(() => live('t1', inT1(30, quayAt('q4', east(C, 50), '4'))), 2);
  assert(same(at(body(1).to), PLACE), 'rerouted to place again');
  assert(
    page.asked.every((q) => !q.publicWalk),
    'door reroutes stay local',
  );
  app(); // 6
  const e6: [FakeEnd, FakeEnd] = [
    { platform: true, level: -1, ref: '7', quay: 'ch:1:sloid:7000:4:7' },
    { exact: true },
  ];
  const w1 = await askWalk(A, B, walk([A, [7.435, 46.945], B], { distanceM: 90 }), e6),
    w2 = await askWalk(A, B, walk([A, B]));
  const w3 = await askWalk(A, B, approx(A, B, 60, 85)),
    w4 = await askWalk(A, B, new Error('down'));
  assert(
    w1.body.from.quay === 'ch:1:sloid:7000:4:7' &&
      same(at(w1.body.from), A) &&
      w1.body.to.exact &&
      w1.body.to.quay === undefined &&
      same(at(w1.body.to), B) &&
      w1.body.options?.walkSpeed === 1.306 &&
      w1.body.options?.stairs === Stairs.OK &&
      w1.r.coords.length === 3 &&
      w1.r.dist === 90 &&
      !w1.r.approx,
    'routeWalk options',
  );
  assert(
    w2.body.from.quay === undefined &&
      w2.body.to.exact === undefined &&
      w3.r.approx &&
      w3.r.coords.length === 2 &&
      w3.r.walkS === 60,
    'plain & approx',
  );
  assert(w4.r.approx && w4.r.coords[1] === B && w4.r.dist === null && w4.r.walkS === undefined, 'down');
  const quays: [FakeEnd, FakeEnd] = [{ quay: 'q1' }, { quay: 'q2' }];
  for (const [transfer, gps, expected] of [
    [false, false, false],
    [true, true, false],
    [true, false, true],
  ]) {
    const p = R.routeWalk(A, B, [{ ...quays[0], gps }, quays[1]], null, undefined, transfer);
    await settle();
    const q = page.asked.at(-1)!;
    eq(q.publicWalk, expected);
    q.d.res(walk([A, B]));
    await p;
  }
  const st8 = initStep([chStep([[A, B]], { walkMin: 1, walkS: 45 })]); // 8
  refExpect(st8, { lines: [[A, C]], next: { from: stop('3') } });
  refExpect(null, {}, 1);
  refExpect(st8.next!.from, { quay: { label: '4' } }, 2);
  await resA(1, walk([A, [7.441, 46.951], C], { distanceM: 200, durationS: 160 }));
  await resA(0, walk([A, [7.442, 46.952], C], { distanceM: 60, durationS: 45 }));
  assert(st8.walkS === 160 && st8.walkMin === 3 && st8.lines![0][1][0] === 7.441, 'latest platform wins');
  refExpect(null, {}, 2);
  const st9 = fin(await show(toDoor(), PLACE, 'bern')); // 9
  await ansS(0, [B, [7.441, 46.951]], false);
  assert(nAsk() === 1 && same(at(body().to), PLACE) && body().from.exact === true, 'model then place');
  await answer(0, 200);
  assert(st9.lines!.length === 2 && same(st9.lines![1][1], PLACE), '2 lines');
  const st10 = initStep(
    [
      wStep(
        [
          [A, B],
          [B, C],
        ],
        [
          [{}, { exact: true }],
          [{ exact: true }, { platform: true, quay: 'q7' }],
        ],
        '7',
      ),
      aRide(),
    ],
    'bern',
  ); // 10
  await expectAsk(() => rejS(0), 0);
  refExpect(st10, {
    lines: [
      [A, B],
      [B, east(C, 30)],
    ],
    kanteWalk: false,
  });
  await expectAsk(() => rejS(1), 2, undefined, 'q7');
  eq(new Set(page.asked.map((x) => JSON.stringify(x.body))).size, 2);
  page.asked.forEach((x, k) => x.d.res(walk([at(x.body.from)!, at(x.body.to)!], { durationS: 100 + k })));
  await settle();
  assert(nAsk() === 2 && st10.lines!.length === 2 && st10.walks!.length === 2, 'routed along streets');
  const t10 = Date.parse('2026-11-21T12:05:00Z');
  const one = initStep(
    [wStep([[A, B]], [[{}, { platform: true, quay: 'q1' }]], '1', { t1: t10, t0: t10 - 120000, min: 2 }), aRide()],
    'bern',
  ); // 10b
  await rejS(0);
  refExpect(one, { next: { from: stop('2') }, ends: [[{}, { platform: true, quay: 'q2' }]] });
  await expectAsk(() => rejS(1), 1, undefined, 'q2');
  await resA(0, walk([A, [7.436, 46.946], B], { durationS: 290 }));
  assert(
    nAsk() === 1 &&
      one.lines![0][1][0] === 7.436 &&
      one.walkS === 290 &&
      one.min === 5 &&
      one.t0 === t10 - 290000 &&
      one.kanteWalk,
    '10b applied',
  );
});

group('Live changes, doors & spare-time (11-25)');
await testAsync('11-19: spare time, station models, doors, estimates, endpoints, floors & short walks', async () => {
  const s11 = await show(xfer(30, 120), A),
    i11 = idxOf(s11, 'change'),
    ch11 = s11[i11]; // 11
  await t2(30);
  await resA(0, approx(B, P12, 400, 520, { kind: 'transfer' }));
  assert(
    ch11.walkS === 400 &&
      ch11.walkMin === 7 &&
      sp(ch11).text === 'About 3 min to spare' &&
      isApprox(i11) &&
      !ch11.kanteWalk,
    '11',
  );
  const D12 = east(C, 60),
    ch12 = chg(await show(xfer(26, 90, quayAt('q9', C, '9')), A, 'bern')); // 12
  eq(sp(ch12).text, '4 min to spare');
  await ansS(0, [B, [7.445, 46.955], C], true, 150);
  assert(!nAsk() && ch12.walkS === 150 && ch12.walkMin === 3 && sp(ch12).text === '3 min to spare', '12 model');
  await t2(26, quayAt('q12', D12, '12'));
  eq(nSt(), 2);
  await ansS(1, [B, [7.446, 46.956], D12], true, 300);
  assert(
    !nAsk() &&
      same(ch12.lines![0][2], D12) &&
      ch12.walkS === 300 &&
      ch12.walkMin === 5 &&
      sp(ch12).text === '1 min to spare',
    '12 moved',
  );
  eq(sp(ch12).level, 'tight');
  for (const m of [20, 1]) {
    // 13
    const end: LngLat = [7.441, 46.951],
      pl = east(end, m),
      door = east(end, m + 4),
      ss = await show(egress(pl, 120), pl, 'bern'),
      st = fin(ss);
    await expectAsk(() => ansS(0, [B, end], false), 1);
    assert(same(at(body().to), pl) && body().from.exact === true, `13 asked ${m}m`);
    await answer(0, 20, { distanceM: m + 4, door: doorAt(door) });
    assert(st.lines!.length === 2 && legs(ss).some((l) => l.door && same(l.door, door)) && hasDir(st, ENT), `13 ${m}m`);
  }
  const P14 = east(B, 470),
    st14 = fin(await show(egress(P14, 120), P14, 'bern')); // 14
  eq(st14.min, 2);
  await expectAsk(() => ansS(0, [B, east(B, 40)], false, 60), 1);
  assert(same(at(body().to), P14), '14 asked');
  await answer(0, 363, { distanceM: 465 });
  assert(st14.lines!.length === 2 && same(st14.lines![1][1], P14) && st14.walkS === 423 && st14.min === 7, '14 sum');
  const s15 = await show(xfer(30, 120), A),
    i15 = idxOf(s15, 'change'),
    ch15 = s15[i15]; // 15
  eq(sp(ch15).text, '8 min to spare');
  await t2(30);
  await rejA(0);
  assert(sp(ch15).text === 'About 3 min to spare' && isApprox(i15), '15 est');
  await expectAsk(() => t2(30), 2);
  await answer(1, 300);
  assert(sp(ch15).text === '5 min to spare' && !isApprox(i15), '15 answered');
  await expectAsk(() => t2(30), 2);
  const P16 = east(B, 150),
    st16 = fin(await show(egress(P16, 120), P16)); // 16
  eq(JS.journeyEnd(), Tms(32));
  await live('t1', inT1(30, quayAt('q3', east(B, -300), '3')));
  await answer(0, 420);
  assert(st16.min === 7 && st16.t1 === Tms(37) && JS.journeyEnd() === Tms(37), '16 egress');
  const s16b = await show(access(qSt('q1', east(A, 100), '1')), B);
  eq(JS.journeyStart(), Tms(8));
  await expectAsk(() => live('t2', depFrom(qSt('q4', east(A, 450), '4'))), 1, undefined, 'q4');
  await answer(0, 420);
  assert(s16b[0].t0 === Tms(3) && JS.journeyStart() === Tms(3), '16 access');
  const s17 = await show([rideLeg('t1', ...inT1(20)), rideLeg('t2', ...outT2(26, Q8))], A),
    i17 = idxOf(s17, 'change'),
    ch17 = s17[i17]; // 17a
  assert(!ch17.lines!.length && sp(ch17).text === '6 min to spare', '17a init');
  await expectAsk(() => t2(26, quayAt('q18', B, '18', -1)), 1, undefined, 'q18');
  assert(walkLines(i17).length === 1 && body().from.quay === 'q7', '17a floor');
  await resA(
    0,
    walk([B, east(B, 20), B], {
      durationS: 150,
      distanceM: 60,
      levels: [0, null, -1],
      steps: [step('stairs-down', 0, 2)],
    }),
  );
  const f17 = legs(s17).filter((l) => l.step === i17);
  assert(
    f17.some((l) => l.levels?.some((v) => v < 0)) &&
      f17.some((l) => l.changes?.some((c) => c.to < 0)) &&
      ch17.walkMin === 3 &&
      sp(ch17).text === '3 min to spare',
    '17a underground',
  );
  const S1b = east(A, 300),
    joint = east(A, 200),
    q1b = qSt('q1', S1b, '1'),
    s17b = await show(access(q1b, 6, 240), B, 'bern'); // 17b
  await done(page.station[0], {
    origin: joint,
    route: { points: [joint, S1b], steps: [], fromStop: false, toStop: true, length: 100, seconds: 80 },
  });
  await answer(0, 150);
  eq(s17b[0].lines!.length, 2);
  await live('t2', [callAt(0, q1b, undefined, T(10)), callAt(1, quayAt('q17', east(B, 80), '17'), T(30))]);
  assert(nSt() === 1 && nAsk() === 1, '17b unrelated end ignored');
  await live('t2', depFrom(qSt('q4', S1b, '4')));
  eq(nSt(), 2);
  await rejS(1);
  const asks17 = page.asked.slice(1).map((x) => x.body);
  assert(
    asks17.length === 2 &&
      asks17[1].to.quay === 'q4' &&
      asks17.every((b) => b.to.quay !== 'q1' && b.from.quay !== 'q1'),
    '17b new quay',
  );
  const P18 = east(B, 290),
    d18 = 'Walk about 390 m to Kunsthaus'; // 18 & 19
  const s18 = await show(
    egress(P18, 300, { approximate: true, distanceM: 390, steps: [step('walk', 0, 1, d18)] }),
    P18,
  );
  const i18 = idxOf(s18, 'walk'),
    w18 = s18[i18].walks![0],
    r18 = J.routed(approx(B, P18, 300, 390, { kind: 'egress', steps: [step('walk', 0, 1, d18)] }))!;
  assert(s18[i18].min === 5 && !nAsk() && w18.dist === 390 && w18.dirs![0].text === d18 && isApprox(i18), '18');
  assert(r18.approx && r18.dist === 390 && r18.dirs![0].text === d18, '18 routed');
  const P19 = east(B, 6),
    door19 = east(B, 5),
    s19 = await show(egress(P19, 5, { distanceM: 6, geometry: [B, door19], door: doorAt(door19) }), P19);
  const i19 = idxOf(s19, 'walk');
  assert(i19 >= 0 && !nAsk() && legs(s19).some((l) => l.door && l.step === i19) && hasDir(s19[i19], ENT), '19');
  eq(JS.journeyEnd(), Tms(30));
});

await testAsync('20-25: a walk without a path, late answer drop, lift change, rounding & Neon 3/4', async () => {
  app();
  const far = (await askWalk(A, C, approx(A, C, 600, 600))).r;
  assert(far.noPath && far.walkS === 600, '20 no path: the engine’s time as the crow flies');
  const routed = (await askWalk(A, B, walk([A, [7.435, 46.945], B], { approxStart: 1 }))).r;
  assert(routed.net && (await show(toDoor(), PLACE, false)).length > 0, '20 routed');
  const S1c = east(A, 100),
    p1 = qSt('q1', S1c, '1'),
    p2 = qSt('q2', S1c, '2', -1),
    s21 = await show(access(p1), B); // 21
  await expectAsk(() => live('t2', depFrom(p2)), 1, undefined, 'q2');
  await live('t2', depFrom(p1));
  await answer(0, 420);
  assert(s21[0].walkS === 120 && JS.journeyStart() === Tms(8), '21 dropped');
  await live('t2', depFrom(p2));
  await answer(1, 420);
  assert(nAsk() === 2 && s21[0].walkS === 420 && JS.journeyStart() === Tms(3), '21 re-asked');
  const lift: FakeWalkStep = {
    ...step('lift', 0, 1, 'Take the lift up to level 2'),
    durS: 150,
    distM: 0,
    level: 0,
    toLevel: 2,
  }; // 22
  const ch22 = chg(
    await show(
      xfer(21.5, 150, quayAt('q8', B, '8', 2), {
        distanceM: 0,
        lifts: 1,
        geometry: [B, B],
        levels: [0, 2],
        steps: [lift],
      }),
      A,
    ),
  );
  assert(
    ch22.walkS === 150 &&
      ch22.walkMin === 3 &&
      hasDir(ch22, 'Take the lift up to level 2') &&
      sp(ch22).s < 0 &&
      sp(ch22).level === 'tight', // (nothing said of it)
    '22 lift',
  );
  eq(sp(ch22).s, -60);
  const ch22b = chg(await show(xfer(22, 0, Q7, { distanceM: 0, geometry: [B, B], levels: [0, 0], steps: [] }), A));
  assert(!ch22b.lines!.length && ch22b.walkMin === 0 && sp(ch22b).text === '2 min to spare', '22 zero');
  const P23 = east(B, 150),
    s23 = await show(egress(P23, 120, {}, T(30) + 40), P23); // 23: arrival rounding
  await live('t1', inT1(30, quayAt('q3', east(B, -200), '3'), T(30) + 40));
  await answer(0, 143);
  assert(JS.journeyEnd() === Tms(33) && fin(s23).t1 === Tms(33), '23');
  const s23b = await show([rideLeg('t1', ...inT1(20)), walkLeg('egress', point(B, Q7), point(P23), T(30), 180)], P23); // 23b: via stay in arrival
  assert(
    (S.journey.conn as { t1: number }).t1 === Tms(33) && fin(s23b).t0 === Tms(30) && JS.journeyEnd() === Tms(33),
    '23b',
  );
  const V: LngLat = east(B, 400),
    r23 = rideLeg('t1', ...inT1(20)),
    toV = walkLeg('to_via', point(B, Q7), point(V), T(20), 300); // 23c: TO_VIA / FROM_VIA
  app();
  S.journey.via = { title: 'Skihang', lngLat: V, stayS: 1800 };
  const s23c = await show(
    [
      r23,
      toV,
      walkLeg('from_via', point(V), point(P9, Q9), T(55), 300),
      rideLeg('t2', callAt(3, Q9, undefined, T(65)), callAt(4, qSt('q2', C, '2'), T(90))),
    ],
    C,
    false,
  );
  const sig = (ss: FakeStep[]) => ss.map((x) => x.type + (x.via ? ':' + x.via : '')).join();
  eq(sig(s23c), 'ride,walk:to,walk:from,ride,arrive');
  const [, to, on] = s23c;
  assert(
    to.toName === 'Skihang' &&
      to.t0 === Tms(20) &&
      to.t1 === Tms(25) &&
      !to.nextRide &&
      !!to.prevRide &&
      on.t0 === Tms(55) &&
      !on.prevRide &&
      !!on.nextRide &&
      !to.ends![0][1].platform &&
      !on.ends![0][0].platform &&
      JSON.stringify(JS.viaStep(s23c)) === '{"i":1,"walk":"to"}',
    '23c middle via',
  );
  const tail = await show([r23, toV, walkLeg('from_via', point(V), point(PLACE), T(55), 300)], PLACE);
  const finV = fin(tail);
  assert(
    sig(tail) === 'ride,walk:to,walk:from,arrive' &&
      finV.via === 'from' &&
      finV.from === null &&
      (S.journey.conn as { t1: number }).t1 === Tms(60) &&
      JS.journeyEnd() === Tms(60) &&
      finV.t0 === Tms(55),
    '23c tail via',
  );
  const head = await show(
    [
      walkLeg('to_via', point(A), point(V), T(0), 300),
      walkLeg('from_via', point(V), point(B, Q7), T(40), 300),
      rideLeg('t2', callAt(3, Q7, undefined, T(50)), callAt(4, qSt('q2', C, '2'), T(80))),
    ],
    C,
  );
  assert(sig(head) === 'walk:to,walk:from,ride,arrive' && JS.journeyStart() === Tms(0), '23c head via');
  S.journey.via = null;
  const l1 = rideLeg('t1', ...inT1(20)),
    s24 = await show([l1, rideLeg('t2', ...outT2(26, Q8))], A),
    i24 = idxOf(s24, 'change'); // 24 & 25
  eq(s24[i24].lines!.length, 0);
  await expectAsk(() => t2(26, quayAt('q18', B, '18', -1), qSt('q3', C, '3')), 1, undefined, 'q18');
  eq(walkLines(i24).length, 1);
  const ch25 = chg(await show([l1, rideLeg('t2', ...outT2(26, Q8))], A));
  await t2(26);
  await rejA(0);
  assert(sp(ch25).est, '25 est');
  await t2(26, quayAt('q7b', B, '7'));
  assert(!ch25.lines!.length && !sp(ch25).est && sp(ch25).text === '6 min to spare', '25 cleared');
});

group('Transfer time limits, mezzanine floors & list row timing (26-33)');
await testAsync('26-29, 31-33: WalkRequest.limitS, stale drop, model fallback, mezzanine & rowSteps', async () => {
  const ch26 = await startHill(); // 26
  eq(sp(ch26).s, 60);
  await expectAsk(() => t1(20), 0);
  await expectAsk(() => t1(20.5), 1, 150, 'q9');
  await answer(0, 120);
  await expectAsk(() => t1(21.5), 2, 90);
  await ansSpare(1, 85, ch26, 5);
  await expectAsk(() => t1(21.5), 2);
  const ch27 = await startHill(); // 27
  await expectAsk(() => t1(21.5), 1, 90);
  await expectAsk(() => t1(21.55), 2, 87);
  await ansSpare(0, 89, ch27, -2, true);
  await ansSpare(1, 86, ch27, 1);
  const ch28 = await startHill(); // 28
  await expectAsk(() => t2(23), 1, 180, 'q12');
  await expectAsk(() => t1(21.5), 2, 90);
  await ansSpare(0, 170, ch28, -80, true);
  await ansSpare(1, 88, ch28, 2);
  assert(!sp(ch28).est, '28 taken');
  const ch29 = await startHill(20),
    lines29 = ch29.lines; // 29
  await t1(20.5);
  await rejA(0);
  assert(ch29.lines === lines29 && !sp(ch29).est && sp(ch29).s === 30, '29 kept');
  await expectAsk(() => t1(20.5), 2);
  await startHill(20, 'bern'); // 31
  await ansS(0, [B, P9]);
  await t1(20.5);
  await expectAsk(() => t1(21), 0);
  eq(nSt(), 1);
  const ch32 = await startHill(20, 'bern'); // 32
  await ansS(0, [B, P9]);
  await t2(23);
  eq(nSt(), 2);
  await expectAsk(() => ansS(1, null), 1, 180);
  await t1(21.5);
  await ansSpare(0, 170, ch32, -80, true);
  assert(nSt() === 3 || nAsk() === 2, '32');
  app();
  const partial = R.stationWalk({ type: 'walk', lines: [[A, B]] }, { key: 'bern' });
  const closed = model([A, B]);
  closed.route.blocked = true;
  page.station[0].res(closed);
  eq(await partial, null, 'a walk ending at a closure cannot replace the engine walk');
  app(); // mezzanine vertex levels & connectors
  const pend = R.stationWalk({ type: 'walk', lines: [[A, B]] }, { key: 'bern' }),
    mMz = model([A, B], true, 80, [
      { kind: 'elevator', from: 0, to: 1, level: 0, toLevel: -0.5, text: 'Lift down' },
      { kind: 'escalator', from: 1, to: 2, level: -0.5, toLevel: -1, text: 'Escalator down' },
    ]);
  mMz.route.points = [
    [...A, 0],
    [...A, -0.5],
    [...B, -1],
  ];
  page.station[0].res(mMz);
  const rMz = await pend;
  assert(
    JSON.stringify(rMz?.walks[0].levels) === '[0,-0.5,-1]' &&
      rMz?.floors?.map((f: KanteFloorChange) => f.connector).join(',') === 'lift,escalator',
    'mz',
  );
  const c33 = Object.assign(app('zh'), { planned: mkPlan(access(qSt('q1', east(A, 100), '1'))) }),
    S1 = east(A, 100); // 33: list row timed with station model
  const o33 = await J.plans(A, { lngLat: B }, null, undefined, undefined, true),
    conn33 = o33!.best;
  Object.assign(S.journey, { conn: null, steps: [], options: o33, dest: { lngLat: B, title: 'Kunsthaus' } });
  const row = R.rowSteps(conn33, 'Kunsthaus');
  assert(JS.startOf(row, conn33) === Tms(8) && nSt() === 1, '33 initial');
  await ansS(0, [S1, S1], true, 600);
  assert(
    JS.startOf(row, conn33) === Tms(0) && c33.listDrawn > 0 && R.rowSteps(conn33, 'Kunsthaus') === row,
    '33 model updated row',
  );
  Object.assign(S.journey, { conn: conn33, steps: JS.buildSteps(conn33, 'Kunsthaus') });
  R.rowTimesInto(conn33, S.journey.steps);
  eq(JS.journeyStart(), Tms(0));
  R.refineWalks(1);
  await settle();
  assert(
    nSt() === 1 &&
      JS.journeyStart() === Tms(0) &&
      S.journey.steps[0].walkS === 600 &&
      R.rowSteps(conn33, 'Kunsthaus') === S.journey.steps,
    '33 reuse',
  );
});

await testAsync(
  '35: the walk to the first ride follows its live departure (early, late, cancelled, rerouted)',
  async () => {
    const S1 = east(A, 100),
      q1 = qSt('q1', S1, '1');
    const planned = (dep: number, q = q1): [StopCall, StopCall] => [
      create(StopCallSchema, { seq: 0, quay: q, dep: T(dep), aimedDep: T(10), live: dep !== 10 }),
      callAt(1, Q7, T(30)),
    ];
    /** The train leaves at `dep` now, and the engine says that one leaves at `leave`. */
    const poll = async (dep: number, leave: number, q = q1) => {
      page.trips.t2 = create(TripSchema, { tripId: 't2', serviceDate: '2026-11-23', calls: planned(dep, q) });
      page.refresh = async () =>
        create(RefreshResponseSchema, {
          trips: [page.trips.t2],
          said: [{ leave: T(leave), rides: [{}] }],
          realtime: true,
        });
      await LE.livePoll();
      await settle();
    };
    const leaving = (walkDep: number, rideDep: number, secs = 120) => [
      walkLeg('access', point(A), point(S1, q1), T(walkDep), secs),
      rideLeg('t2', ...planned(rideDep)),
    ];
    const is = (w: FakeStep, t0: number, t1: number, msg: string) =>
      eq([w.t0, w.t1, JS.journeyStart()], [Tms(t0), Tms(t1), Tms(t0)], msg);
    const first = (await show(leaving(8, 10), B))[0];
    is(first, 8, 10, 'as planned');
    for (const [dep, t0, msg] of [
      [18, 16, '8 min late'],
      [18, 16, 'the same forecast again'],
      [13, 11, 'the delay shrinks'],
      [9, 7, 'a minute early'],
      [18, 8, 'cancelled, late: no time gained'],
      [18, 16, 'late again'],
    ] as const) {
      await poll(dep, t0);
      is(first, t0, t0 + 2, msg);
    }
    const q4 = qSt('q4', east(A, 450), '4');
    await poll(18, 16, q4);
    eq(nAsk(), 1, 'the walk to platform 4 asked');
    await answer(0, 420);
    is(first, 11, 18, 'seven minutes to the late train');
    await poll(18, 16, q4);
    is(first, 11, 18, 'the next poll');

    const late = (await show(leaving(16, 18), B))[0]; // planned while late: not added twice
    for (const [dep, t0] of [
      [18, 16],
      [25, 23],
      [10, 8],
    ]) {
      await poll(dep, t0);
      is(late, t0, t0 + 2, `planned 8 min late, now at ${dep}`);
    }
    const gps = (await show(leaving(8, 10), B))[0]; // rerouted from where GPS puts you: no longer moved
    await poll(18, 16);
    Object.assign(gps, { reroute: { eta: Tms(17.5), sPerM: 1 } });
    for (const dep of [25, 12]) {
      await poll(dep, dep - 2);
      is(gps, 16, 17.5, `rerouted, now at ${dep}`);
    }
    const tight = (await show(leaving(8.5, 10, 60), B))[0];
    await poll(9, 7.5);
    is(tight, 7.5, 8.5, 'still there 30 s before an early train');
  },
);

await testAsync('36: a journey opened from its row takes the time of its walk, not the older start', async () => {
  const S1 = east(A, 100);
  Object.assign(app('zh'), { planned: mkPlan(access(qSt('q1', S1, '1'))) });
  const o = await J.plans(A, { lngLat: B }, null, undefined, undefined, true),
    conn = o!.best,
    say = await sayer(),
    later = (min: number) => say(conn, { leave: conn.t0 / 1000 + min * 60 });
  Object.assign(S.journey, { conn: null, steps: [], options: o, dest: { lngLat: B, title: 'Kunsthaus' } });
  const row = R.rowSteps(conn, 'Kunsthaus');
  await ansS(0, [S1, S1], true, 600);
  later(8);
  R.rowSteps(conn, 'Kunsthaus');
  eq([row[0].t0, row[0].t1], [Tms(8), Tms(18)], 'the row: ten minutes, eight later');
  later(12); // later still by the time it is opened
  Object.assign(S.journey, { conn, steps: JS.buildSteps(conn, 'Kunsthaus') });
  R.rowTimesInto(conn, S.journey.steps);
  eq([S.journey.steps[0].t0, S.journey.steps[0].t1], [Tms(12), Tms(22)], 'opened');
  S.journey.options = null;
});

await testAsync(
  '37: endJourney() forgets the time picked; endJourney(true), another destination to come, keeps it',
  async () => {
    const at9 = { mode: 'arr', date: '2026-12-27', time: '09:00' };
    for (const [keep, want] of [
      [true, at9],
      [undefined, { mode: 'dep', date: '', time: '' }],
    ] as const) {
      app();
      Object.assign(S.journey, { dest: { lngLat: B, title: 'Kunsthaus' }, query: { ...at9 } });
      await withGlobals({ window: { innerHeight: 800 } }, async () => R.endJourney(keep));
      eq([S.journey.dest, S.journey.query], [null, want], String(keep));
    }
  },
);

await testAsync(
  '38: a delay that built up while the phone was locked is asked for, and a ride known to be over no more',
  async () => {
    const S1 = east(A, 100),
      q1 = qSt('q1', S1, '1'),
      real = Date.now,
      online = Object.getOwnPropertyDescriptor(globalThis, 'navigator')!;
    const calls = (late: number): [StopCall, StopCall] => [
      create(StopCallSchema, { seq: 0, quay: q1, dep: T(-30), aimedDep: T(-30), live: true }),
      create(StopCallSchema, { seq: 1, quay: Q7, arr: T(-10 + late), aimedArr: T(-10), live: true }),
    ];
    let asked = 0,
      late = 0,
      down = false;
    const poll = async (min: number) => {
      Date.now = () => Tms(min);
      asked = 0;
      await LE.livePoll();
      await settle();
      return asked;
    };
    try {
      Date.now = () => Tms(-20);
      await show([rideLeg('t2', ...calls(0))], B);
      page.refresh = async () => {
        asked++;
        if (down) throw new Error('down');
        const liveInfo = { state: LiveState.PREDICTED },
          trips = [{ tripId: 't2', serviceDate: '2026-11-23', calls: calls(late), liveInfo }];
        return create(RefreshResponseSchema, { trips, realtime: true });
      };
      eq([await poll(-20), LE.liveStale(Tms(-20))], [1, null], 'riding, on time');
      [late, down] = [15, true];
      eq(
        [await poll(-5), LE.liveStale(Tms(-5))],
        [1, 'Live times unavailable'],
        'unlocked 5 min after the planned arrival, no answer: said',
      );
      Object.defineProperty(globalThis, 'navigator', { configurable: true, value: { onLine: false } });
      eq(LE.liveStale(Tms(-5)), 'Offline · check times at the stop', 'offline: said');
      Object.defineProperty(globalThis, 'navigator', online);
      down = false;
      eq([await poll(-5), JS.journeyEnd(), LE.liveStale(Tms(-5))], [1, Tms(5), null], 'an answer: 15 min late');
      eq(
        [await poll(6), await poll(7.5), await poll(8)],
        [1, 1, 0],
        'there: asked once more after two minutes, then no more',
      );
      await show([rideLeg('t2', ...calls(0))], B, false);
      late = 0;
      eq([await poll(-5), await poll(-5), LE.liveStale(Tms(-5))], [1, 0, null], 'really over: asked once');
    } finally {
      Date.now = real;
      Object.defineProperty(globalThis, 'navigator', online);
    }
  },
);

await testAsync(
  '39: an open trip is brought up to date with one question, and shows what the engine says of it',
  async () => {
    const SAID = await loadMod('../said.ts'),
      S1 = east(A, 100),
      q1 = qSt('q1', S1, '1'),
      call = (seq: number, quay: Quay, more: object) => create(StopCallSchema, { seq, quay, live: true, ...more }),
      calls = (late: number) => [
        call(0, q1, { dep: T(10 + late), aimedDep: T(10) }),
        call(1, Q7, { arr: T(30 + late), aimedArr: T(30) }),
      ],
      said = (leave: number, lateMin?: number) =>
        create(JourneySaidSchema, {
          ...{ leave: T(leave), beThere: T(leave + 2), arrive: T(leave + 25), freeAt: T(leave + 23), lateMin },
          rides: [{ firstLeg: 1, lastLeg: 1, board: { lateMin }, alight: { lateMin } }],
        }),
      news = (late: number, what = said(8 + late, late)) =>
        create(RefreshResponseSchema, {
          trips: [{ tripId: 't2', serviceDate: '2026-11-23', calls: calls(late) }],
          said: [what],
          realtime: true,
        }),
      open = async () => {
        app();
        const [a, b] = calls(0);
        const legs = [walkLeg('access', point(A), point(S1, q1), T(8), 120), rideLeg('t2', a, b)];
        await show([...legs, walkLeg('egress', point(B, Q7), point(PLACE), T(30), 120)], PLACE, false);
        SAID.hear(S.journey.conn, said(8));
        return S.journey.conn.parts.find((p: { type: string }) => p.type === 'ride');
      },
      poll = async (answer: () => Promise<RefreshResponse>) => {
        page.refresh = answer;
        await LE.livePoll();
        await settle();
        const walks = S.journey.steps.filter((x: FakeStep) => x.type === 'walk');
        return walks.map((w: FakeStep) => (w.t0! - Tms(0)) / 60000);
      };

    let ride = await open();
    // (3 min off the times of its trains: so it can only be the engine's word)
    eq(await poll(async () => news(5, said(16, 8))), [16, 39], 'the walks begin when the engine says');
    eq([page.held.length, SAID.saidLate(ride)], [1, 8], 'one question for all');
    const legsAsked = () => page.held.at(-1)![0].legs!.map((l) => l.kind!.value as Record<string, unknown>);
    eq(
      legsAsked().map((l) => [l.dep, l.arr, l.lastDep, l.durationS]),
      [
        [T(8), undefined, undefined, 120],
        [T(10), T(30), undefined, undefined],
        [T(30), undefined, undefined, 120],
      ],
      'asked with the times it came with',
    );
    assert(!JSON.stringify(page.held).includes('pos'), 'and with no place');
    eq(await poll(async () => news(5, said(18, 8))), [18, 41], 'something else said with the same times: shown too');
    eq(await poll(async () => news(5, said(16, 8))), [16, 39], 'and back');
    eq(await poll(async () => Promise.reject(new Error('down'))), [16, 39], 'no answer: what was said stands');
    eq(ride.live[0].fails, 1, 'and it is known that none came');
    eq([legsAsked()[1].dep, legsAsked()[1].lastDep], [T(10), T(15)], 'then with what is known last too');

    // On another vehicle while the question is out: the answer is not for that one, and nor is what was said before.
    const answer = defer<RefreshResponse>(),
      polled = poll(() => answer.p);
    ride.live[0] = { at: Tms(0), fails: 0 };
    SAID.unsay(ride);
    answer.res(news(5));
    await polled;
    eq([SAID.saidOf(ride), SAID.saidLate(ride)], [undefined, 0], 'nothing is said of the other vehicle');
    await poll(async () => Promise.reject(new Error('down')));
    eq([SAID.saidOf(ride), page.held.at(-1)![0].said!.rides!.length], [undefined, 0], 'nor without an answer');
    JS.applyLiveTimes(S.journey.steps);
    eq((S.journey.steps[0].t0 - Tms(0)) / 60000, 8, 'and one sets out as planned');
    await poll(async () => news(5));
    eq(SAID.saidLate(ride), 5, 'until the engine has been asked');

    // A train the engine has nothing more of: over, once one is there; before that its times are not known any more.
    const real = Date.now,
      none = async (realtime = true) => create(RefreshResponseSchema, { said: [said(13, 5)], realtime });
    try {
      Date.now = () => Tms(34);
      await poll(none);
      eq([ride.live[0].fails, SAID.saidLate(ride)], [1, 5], 'on the way');
      Date.now = () => Tms(38);
      await poll(() => none(false));
      eq(ride.live[0].fails, 2, 'there by its times, but there is no live data at all');
      const at = ride.live[0].at;
      await poll(async () => Object.assign(news(5), { realtime: false }));
      eq([ride.live[0].at, ride.live[0].fails], [at, 0], 'nor is it over by the timetable');
      await poll(none);
      eq([ride.live[0].fails, ride.live[0].at, LE.liveStale(Tms(40))], [0, Tms(38), null], 'there');
      const asked = page.held.length;
      await poll(none);
      eq(page.held.length, asked, 'and asked for no more');
    } finally {
      Date.now = real;
    }

    // On another vehicle, and asked for again before the first answer is there: only the newest answer counts, and only as a whole.
    ride = await open();
    const [first, second] = [defer<RefreshResponse>(), defer<RefreshResponse>()],
      count = page.held.length;
    const one = poll(() => first.p),
      again = poll(() => first.p);
    await settle();
    eq(page.held.length - count, 1, 'not asked twice for the same');
    ride.live[0] = { at: Tms(0), fails: 0 };
    SAID.unsay(ride);
    const two = poll(() => second.p);
    second.res(news(5));
    await two;
    first.res(news(9));
    await Promise.all([one, again]);
    eq([page.held.length - count, SAID.saidLate(ride), ride.live[0].trip.calls[0].dep], [2, 5, T(15)], 'the newest');
    await poll(async () => news(6));
    eq(SAID.saidLate(ride), 6, 'and it goes on being asked for');

    // Out of the train later than its times say, as the phone has seen it: the walk begins then.
    await poll(async () => news(0, said(8)));
    const last = S.journey.steps.at(-2),
      out = S.journey.steps.find((x: FakeStep) => x.type === 'ride');
    out.seen = Tms(37);
    JS.applyLiveTimes(S.journey.steps);
    eq((last.t0 - Tms(0)) / 60000, 37, 'seen getting out at :37');

    // Opened when it is over already: asked for once.
    try {
      Date.now = () => Tms(33);
      ride = await open();
      await poll(none);
      eq([page.held.length, ride.live[0].at], [1, Tms(33)], 'and the engine has nothing more of it');
      await poll(none);
      eq(page.held.length, 1, 'over');
      eq(
        [SAID.held(S.journey.conn).legs[1].kind.value.lastArr],
        [T(30)],
        'which the engine is told with the next question',
      );
    } finally {
      Date.now = real;
    }
  },
);

await testAsync('40: two trains: what is said of one stands while the other changes', async () => {
  const SAID = await loadMod('../said.ts'),
    RT = await loadMod('ride-trouble.ts'),
    S1 = east(A, 100),
    q1 = qSt('q1', S1, '1'),
    call = (seq: number, quay: Quay, more: object) => create(StopCallSchema, { seq, quay, live: true, ...more }),
    a = call(0, q1, { dep: T(10), aimedDep: T(10) }),
    b = call(1, Q7, { arr: T(30), aimedArr: T(30) }),
    c = call(0, Q7, { dep: T(40), aimedDep: T(40) }),
    d = call(1, Q9, { arr: T(60), aimedArr: T(60) }),
    trip = (tripId: string, calls: StopCall[], more = {}) => ({ tripId, serviceDate: '2026-11-23', calls, ...more }),
    said = (leftOut: boolean, more = {}) =>
      create(JourneySaidSchema, {
        ...{ leave: T(10), arrive: T(60) },
        rides: [
          { firstLeg: 0, lastLeg: 0 },
          { firstLeg: 1, lastLeg: 1, alight: { leftOut } },
        ],
        changes: [{ spareS: 600 }],
        ...more,
      }),
    both = [trip('t2', [a, b]), trip('t3', [c, d])],
    answer = (more: object) => async () => create(RefreshResponseSchema, { realtime: true, ...more }),
    down = async () => Promise.reject(new Error('down')),
    poll = async (refresh: () => Promise<RefreshResponse>) => {
      page.refresh = refresh;
      await LE.livePoll();
      await settle();
    },
    open = async () => {
      app();
      await show([rideLeg('t2', a, b), rideLeg('t3', c, d)], B, false);
      SAID.hear(S.journey.conn, said(false));
      return S.journey.conn.parts.filter((p: { type: string }) => p.type === 'ride');
    };

  const [one, two] = await open();
  const start = () => (JS.startOf(S.journey.steps, S.journey.conn) - Tms(0)) / 60000;
  await poll(answer({ trips: both, said: [said(true)] }));
  eq([RT.skippedStop(two), start()], ['to', 10], 'the second no longer stops there');
  const late = defer<RefreshResponse>(),
    first = poll(() => late.p);
  await settle();
  page.refresh = down;
  LE.rideOn(one, create(TripSchema, trip('t9', [a, b], { line: one.legs[0].line })), Tms(0));
  await settle();
  late.res(await answer({ trips: both, said: [said(false)] })());
  await first;
  await poll(down);
  eq(RT.skippedStop(two), 'to', 'still, after a change to another first train and without an answer');
  eq(one.legs[0].tripId, 't9', 'they are on the other one');
  eq(page.held.at(-1)![0].said!.rides!.length, 1, 'and that is what the engine is told');
  await poll(answer({ trips: both, said: [said(false, { leave: T(15) })] }));
  eq([RT.skippedStop(two), start()], [null, 15], 'until it says otherwise; without a walk one sets out with the train');

  // Two trains one sits through: the first is over where the second begins.
  await open();
  const through = rideLeg('t3', c, d);
  if (through.kind.case === 'ride') through.kind.value.stayOnBoard = true;
  await show([rideLeg('t2', a, b), through], B, false);
  const [ride] = S.journey.conn.parts,
    real = Date.now;
  SAID.hear(S.journey.conn, said(false, { rides: [{ firstLeg: 0, lastLeg: 1 }], changes: [] }));
  try {
    Date.now = () => Tms(29);
    await poll(answer({ trips: both, said: [S.journey.conn.said] }));
    Date.now = () => Tms(34);
    await poll(answer({ trips: [both[1]], said: [S.journey.conn.said] }));
    eq([ride.live.map((k: { fails: number }) => k.fails), LE.liveStale(Tms(35))], [[0, 0], null], 'and not missed');
  } finally {
    Date.now = real;
  }
});

finish('walkrefine');
