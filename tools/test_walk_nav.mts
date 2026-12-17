// GPS walk navigation tests: off-route rerouting, coarse GPS, missed-bus gating, replan,
// guessed walk ends (approxStart/approxEnd), arrival hysteresis, loop lines, tunnels, and forecasts.
//
//   node --experimental-test-module-mocks tools/test_walk_nav.mts
import fs from 'node:fs';
import { clone, create, fromJson, type JsonValue, type MessageInitShape } from '@bufbuild/protobuf';
import {
  DoorKind, LiveState, Mode, ObservedKind, QuayNoun, QuayPrecision, WalkKind, WalkStepKind,
  coord, ll, pathOf, type Coord, type Journey, type JourneySchema, type Leg, type LiveInfo,
  type Quay, type StopCall, type Walk, type WalkPointSchema, type WalkRequestSchema,
} from '../src/kante-api.ts';
import { LegSchema, PlanResponseSchema, QuaySchema, RideLegSchema, WalkSchema } from '../src/gen/kante/v1/engine_pb.js';
import { assert, eq, fakeModule, fakePkg, finish, group, loadMod, nothing, test, testAsync } from './test-util.mts';

type WalkReq = MessageInitShape<typeof WalkRequestSchema>;
type PointInit = MessageInitShape<typeof WalkPointSchema>;
type JourneyInit = MessageInitShape<typeof JourneySchema>;
type WalkX = {
  approxStart?: number;
  approxEnd?: number;
  approximate?: boolean;
  door?: { pos: Coord; kind: DoorKind };
  steps?: MessageInitShape<typeof WalkSchema>['steps'];
};
interface WalkFeature {
  geometry: { coordinates: LngLat[] };
  properties: { kind: string; step: number; done?: boolean };
}

const O: LngLat = [7.4405, 46.9485];
const KX = 111195 * Math.cos((O[1] * Math.PI) / 180), KY = 111195;
const at = (e: number, n: number): LngLat => [O[0] + e / KX, O[1] + n / KY];
const en = (p: LngLat): [number, number] => [(p[0] - O[0]) * KX, (p[1] - O[1]) * KY];

// ---- Shared app stubs ----
const marker = { remove: nothing, setLngLat: nothing, _map: null };
const dest = { _map: {} as object | null, at: O, getLngLat: () => ({ toArray: () => dest.at }), remove: nothing };
let follow = nothing, busTrip: { liveInfo: Partial<LiveInfo> } | null = null, course: number | null = null;
let useRunOrWait = true, planned: object | null = null;
let walkAnswer: (req: WalkReq) => Promise<Walk> = () => new Promise(nothing);
const asked: { req: WalkReq; at: number }[] = [], replans: unknown[] = [];

fakeModule('map.ts', {
  map: { flyTo: nothing, jumpTo: nothing, getZoom: () => 16, isZooming: () => false, on: nothing },
  dropPadding: nothing, CH_BOUNDS: [[5.9, 45.8], [10.5, 47.9]], LAST_LOCATION_KEY: { set: nothing },
});
fakeModule('overlays.ts', { refreshOverlays: nothing });
fakeModule('search.ts', { destMarker: dest, startMarker: marker, inputs: { from: {} } });
fakeModule('search-pins.ts', { clearPlacePins: nothing, render: nothing });
fakeModule('trip-ends.ts', { blurSearch: nothing, setField: nothing, setFollowing: nothing, setPlanOpen: nothing });
fakeModule('pins.ts', { armPin: nothing, pinMenu: marker });
fakeModule('journey-map.ts', { jBody: null, jFoot: null, jHead: null, setRoute: nothing });
fakeModule('platforms.ts', { platformKey: () => '' });
fakeModule('sprites.ts', { INK: '#000' });
fakeModule('live-engine.ts', {
  rideTrip: (_s: unknown, _n: number, anyState?: boolean) => (
    busTrip && (anyState || busTrip.liveInfo.state !== LiveState.TIMETABLE) ? busTrip : null
  ),
});
fakeModule('sheet.ts', {
  MODE_NAME: {}, cancelSheetDrag: nothing, sheetOverSearch: nothing,
  h: (_t: string, _c: string, ...kids: unknown[]) => kids.join(''),
  kBadge: (j: { name: string }) => j.name, kDelay: (m: number) => `+${m}`, quayOf: () => null,
});
fakeModule('live-vehicles.ts', {
  vehShowsTrip: () => false, levelShort: String, platformOf: () => '–',
  platformWord: () => 'Platform', splitPlatform: () => ({}), vehUpdate: nothing,
});
fakeModule('sheet-content.ts', {
  connStart: (c: { t0: number }) => c.t0, connEnd: (c: { t1: number }) => c.t1,
  queueSheet: nothing, refreshList: nothing, renderHead: nothing,
});
fakeModule('station-walk.ts', { s3Plan: () => null, s3Prefs: () => ({}) });
fakeModule('pill.ts', {
  goToStep: nothing, updateProgress: () => follow(), updatePillTimes: nothing,
  startJourney: () => replans.push(S.searchState.tripStart),
});
fakeModule('time-picker.ts', { closeTimeSheet: nothing, updateWhenChip: nothing });
fakeModule('journey-nav.ts', { planClosed: nothing });
fakeModule('heading.ts', { noteFix: nothing, startHeading: nothing, walkCourse: () => course });
fakeModule('../toast.ts', { showToast: nothing, appSettingsAction: () => null });
fakeModule('../walk-pace.ts', { WALK_PACE: { fix: nothing, attach: nothing } });
fakeModule('../live.ts', {
  KANTE_LIVE: {
    runOrWait: (leftS: number, walkS: number) => (
      useRunOrWait
        ? { text: `${Math.round(leftS - walkS)} s spare`, level: leftS < walkS ? 'late' : 'ok' }
        : { text: '', level: null }
    ),
    liveInfoOf: (x: { liveInfo?: LiveInfo } | null) => (x && x.liveInfo) || (useRunOrWait ? null : {}),
    advance: () => null, rideKm: () => null,
    depMeasured: (info: LiveInfo | null, seq: number) => (
      !!info && info.observedSeq === seq
      && (info.observedKind === ObservedKind.DEP || info.observedKind === ObservedKind.ARR_AND_DEP)
    ),
  },
});
const prefs = { walkKmh: 4.68, stepFree: false, fewerStairs: false, noEscalators: false, wheelchair: false, extraChangeMin: 0, maxWalkMin: 20 };
fakeModule('../settings.ts', { SETTINGS: { prefs: () => prefs, transportations: () => [], journey: () => ({}) } });
fakeModule('../engine.ts', {
  KANTE: {
    available: () => true, uicOf: () => null, failure: (e: { reason?: string } | null) => (e && e.reason) || null,
    plan: async () => planned,
    walk: (req: WalkReq) => {
      asked.push({ req, at: Date.now() });
      return walkAnswer(req);
    },
  },
});
fakeModule('../station3d.ts', {
  Station3D: { loadData: () => Promise.resolve({}), preload: nothing, setUser: nothing },
  indoor: { nav: null },
  stationRouter: () => ({ route: () => null, toLngLat: nothing }),
});

class Marker {
  _map: object | null = null;
  at: LngLat | null = null;
  setLngLat(p: LngLat) {
    this.at = p;
    return this;
  }
  addTo() {
    this._map = {};
    return this;
  }
  remove() {
    return this;
  }
}
Object.assign(globalThis, {
  requestAnimationFrame: (f: () => void) => f(),
  document: {
    createElement: () => ({
      className: '', title: '', style: {}, setAttribute: nothing, addEventListener: nothing, appendChild: nothing,
    }),
  },
});
fakePkg('maplibre-gl', { Marker });

const J = (await loadMod('../engine-journey.ts')).KanteJourney;
const JS = await loadMod('journey-steps.ts');
const LOC = await loadMod('location.ts');
const TR = await loadMod('tracking.ts');
const LL = await loadMod('live-line.ts');
const R = await loadMod('routing.ts');
const G = await loadMod('../geo.ts');
const S = await loadMod('state.ts');
follow = () => TR.trackJourney();

let clock = Math.floor(Date.now() / 60000) * 60000;
Date.now = () => clock;
const tick = () => new Promise((r) => setImmediate(r));

const quay = (id: string, p: LngLat, name: string): Quay => create(QuaySchema, {
  id, sloid: id, stationId: `st:${id}`, stationName: name, label: '',
  noun: QuayNoun.STOP, pos: coord(p), precision: QuayPrecision.STATION, level: 0, modes: [Mode.BUS],
});
const point = (p: LngLat, q?: Quay): PointInit => ({ name: q ? q.stationName : 'Kunsthaus', pos: coord(p), quay: q });
const walkOf = (
  kind: WalkKind, g: LngLat[], from: PointInit, to: PointInit, dep: number, durationS: number, more?: WalkX,
): Walk => create(WalkSchema, {
  kind, from, to, dep, arr: dep + durationS, durationS, distanceM: Math.round(G.lengthKm(g) * 1000),
  stairsUp: 0, stairsDown: 0, lifts: 0, escalators: 0, stepFree: true, approximate: false,
  geometry: pathOf(g), levels: g.map(() => ({ level: 0 })),
  steps: [{ kind: WalkStepKind.DEPART, text: 'Head east', distM: 50, durS: 40, from: 0, to: g.length - 1 }], ...more,
});
const walkLeg = (...a: Parameters<typeof walkOf>): Leg => create(LegSchema, { kind: { case: 'walk', value: walkOf(...a) } });
const ride = (id: string, a: Quay, dep: number, b: Quay, arr: number): Leg => create(LegSchema, {
  kind: {
    case: 'ride',
    value: create(RideLegSchema, {
      tripId: id, serviceDate: '2026-11-24', line: { name: id, category: 'B', mode: Mode.BUS, operator: 'BERNMOBIL' }, headsign: 'x',
      from: { seq: 1, quay: a, dep, aimedDep: dep, live: true }, intermediate: [],
      to: { seq: 2, quay: b, arr, aimedArr: arr, live: true }, geometry: '', live: LiveState.PREDICTED,
    }),
  },
});

async function showPlan(
  plan: { journeys: (Journey | JourneyInit)[]; walkOnly?: Journey | JourneyInit }, pin: LngLat, title: string,
) {
  planned = create(PlanResponseSchema, plan);
  const o = await J.plans(O, { lngLat: pin });
  Object.assign(S.journey, { conn: o!.best, steps: JS.buildSteps(o!.best, title), list: false });
  Object.assign(S.tracking, { track: null, autoStep: -1, userPickedAt: 0 });
  S.tracking.geoVersion++;
  S.searchState.tripStart = null;
  dest._map = {};
  dest.at = pin;
}
function showWalkOnly(dep: number, durationS: number, g: LngLat[], pin: LngLat, title: string, extra?: WalkX) {
  const leg = walkLeg(WalkKind.DIRECT, g, point(g[0]), { name: title, pos: coord(pin) }, dep, durationS, extra);
  const walkM = (leg.kind.value as Walk).distanceM;
  const walkOnly = { id: 'w', dep, arr: dep + durationS, durationS, transfers: 0, walkS: durationS, walkM, legs: [leg] };
  return showPlan({ journeys: [], walkOnly }, pin, title);
}

// --- Part A: Walk rerouting (16 scenarios) ---
group('Walk rerouting (src/app/walk-reroute.ts)');
await testAsync('1-16: noise, parallel street, approxStart, down/cooldown, stale, change, coarse GPS, missed & replan', async () => {
  useRunOrWait = true;
  const Q = at(300, 0), R0 = at(300, -500), PIN = at(300, -520);
  const qQ = quay('q', Q, 'Bern, Zytglogge'), qR = quay('r', R0, 'Bern, Kornhausplatz');
  let NOW = Math.floor(clock / 1000) + 3600, DEP = 0;
  const show = async () => {
    NOW = Math.max(NOW, Math.floor(clock / 1000)) + 3600;
    DEP = NOW + 600;
    await showPlan({
      journeys: [{
        id: 'j1', dep: NOW, arr: DEP + 320, durationS: DEP + 320 - NOW, transfers: 0, walkS: 250, walkM: 320,
        legs: [
          walkLeg(WalkKind.ACCESS, [at(0, 0), at(100, 0), at(200, 0), Q], point(at(0, 0)), point(Q, qQ), NOW, 230),
          ride('10', qQ, DEP, qR, DEP + 300),
          walkLeg(WalkKind.EGRESS, [R0, PIN], point(R0, qR), point(PIN), DEP + 300, 20),
        ],
      }],
    }, PIN, 'Kunsthaus');
    asked.length = 0;
  };
  const engineWalk = (req: WalkReq, more?: WalkX): Walk => {
    const from = ll(req.from!.pos as Coord), to = ll(req.to!.pos as Coord);
    const [fe] = en(from), [te, tn] = en(to), g: LngLat[] = [from, at(Math.max(fe, 60), 60), at(te, 60), to];
    if (tn === 60) g.pop();
    return walkOf(WalkKind.DIRECT, g, point(from), point(to), Math.floor(Date.now() / 1000), Math.round((G.lengthKm(g) * 1000) / 1.3), more);
  };
  const fix = async (e: number, n: number, when: number, accuracy = 10) => {
    clock = when * 1000;
    LOC.onPosition({ coords: { longitude: at(e, n)[0], latitude: at(e, n)[1], accuracy }, timestamp: clock });
    await tick();
    const t = S.tracking.track!, line = LL.liveParts(Date.now());
    const done = (JS.stepFeatures(S.journey.steps) as WalkFeature[])
      .filter((f) => f.properties.kind === 'walk' && f.properties.step === 0 && f.properties.done)
      .reduce((m, f) => m + G.lengthKm(f.geometry.coordinates) * 1000, 0);
    return { i: t.i, off: t.off, live: line ? line.parts.join('') : '', done: Math.round(done) };
  };
  type Shown = Awaited<ReturnType<typeof fix>>;
  const walkOff = async (t0: number, upTo: number) => {
    const out: Shown[] = [];
    for (let e = 0; e <= 60; e += 6.5) out.push(await fix(Math.min(e, 60), 0, t0 + e / 1.3));
    let t = t0 + 60 / 1.3;
    for (let n = 1.3; n <= upTo + 0.01; n += 1.3) out.push(await fix(60, n, ++t));
    return { out, t };
  };
  const step0 = () => S.journey.steps[0];

  // 1: GPS noise
  await show();
  walkAnswer = async (req) => engineWalk(req);
  const sh1: Shown[] = [];
  for (let e = 0; e <= 100; e += 6.5) sh1.push(await fix(e, 0, NOW + e / 1.3));
  let t = NOW + 100 / 1.3;
  sh1.push(await fix(105, 40, ++t), await fix(106, 1, ++t), await fix(110, 50, ++t), await fix(111, 52, ++t));
  for (let e = 112; e <= 140; e += 1.3) sh1.push(await fix(e, 0, ++t));
  assert(asked.length === 0 && sh1.every((f) => !f.off && !f.live.startsWith('Off the route')), '1 noise');

  // 2: parallel street reroute
  await show();
  walkAnswer = async (req) => engineWalk(req);
  course = 3;
  const w2 = await walkOff(NOW, 50);
  course = null;
  const req2 = asked[0]?.req, [fe2, fn2] = en(ll(req2.from!.pos as Coord));
  assert(
    asked.length === 1 && req2.from!.heading === 3 && Math.abs(fe2 - 60) < 1 && fn2 > 32 && fn2 < 46
      && req2.to!.quay === 'q' && req2.time === Math.floor(asked[0].at / 1000) && req2.limitS! > 0
      && w2.out.every((f) => !f.off && !f.live.startsWith('Off the route')),
    '2 request',
  );
  assert(
    !!step0().walked && step0().lines.length === 1
      && Math.abs(en(step0().lines[0][0])[1] - fn2) < 0.5 && Math.abs(w2.out.at(-1)!.done - 110) <= 3,
    '2 walked',
  );
  const along = [await fix(60, 60, w2.t + 8), await fix(150, 60, w2.t + 80), await fix(250, 60, w2.t + 156)];
  assert(
    along.every((f) => !f.off && f.i === 0) && along[1].live.startsWith('210 m to') && along[2].live.startsWith('110 m to')
      && asked.length === 1 && along[2].done >= 297 && step0().t1 === step0().reroute.eta
      && Math.abs(step0().reroute.eta - (clock + (110 / 1.3) * 1000)) < 1500,
    '2 along',
  );

  // 3: guessed start rejected
  await show();
  walkAnswer = async (req) => engineWalk(req, { approxStart: 1 });
  const bef3 = step0().lines, w3 = await walkOff(NOW, 56);
  assert(
    asked.length === 1 && step0().lines === bef3 && !step0().walked && asked[0].req.from!.heading == null
      && w3.out.at(-1)!.off && w3.out.at(-1)!.live.startsWith('Off the route'),
    '3 approxStart',
  );

  // 4: engine down retry after 30s
  await show();
  walkAnswer = () => Promise.reject(Object.assign(new Error('down'), { reason: 'down' }));
  const bef4 = step0().lines, w4 = await walkOff(NOW, 56);
  assert(asked.length === 1 && step0().lines === bef4 && w4.out.at(-1)!.live.startsWith('Off the route'), '4 down');
  let t4 = w4.t;
  for (let k = 0; k < 40; k++) await fix(60 + k * 1.3, 58, ++t4);
  assert(asked.length === 2 && asked[1].at - asked[0].at >= 30000 && asked[1].at - asked[0].at <= 32000, '4 retry 30s');

  // 5: 10s cooldown after reroute
  await show();
  walkAnswer = async (req) => engineWalk(req);
  const w5 = await walkOff(NOW, 50);
  let t5 = w5.t;
  for (let k = 1; k <= 25; k++) await fix(60 - k * 2, 50, ++t5);
  assert(asked.length >= 2 && asked[1].at - asked[0].at >= 10000, '5 cooldown');

  // 6: stale answers dropped (walkRev changed / boarded bus)
  await show();
  let res6: (w: Walk) => void = nothing;
  walkAnswer = () => new Promise((r) => { res6 = r; });
  const bef6 = step0().lines, w6 = await walkOff(NOW, 50), req6 = asked[0].req;
  step0().walkRev = (step0().walkRev || 0) + 1;
  res6(engineWalk(req6));
  await tick();
  assert(step0().lines === bef6 && !step0().walked, '6a walkRev');
  walkAnswer = async (r) => engineWalk(r);
  const lat6: Shown[] = [];
  for (let k = 1; k <= 6; k++) lat6.push(await fix(60, 50 + 1.3 * k, w6.t + k));
  assert(asked.length === 2 && !!step0().walked && lat6.every((f) => !f.live.startsWith('Off the route')), '6a re-asked');

  await show();
  let res6b: (w: Walk) => void = nothing;
  walkAnswer = () => new Promise((r) => { res6b = r; });
  for (let e = 0; e <= 260; e += 13) await fix(e, 0, NOW + e / 1.3);
  let t6b = NOW + 200;
  for (let n = 1.3; n <= 50; n += 1.3) await fix(260, n, ++t6b);
  const req6b = asked[0]?.req, bef6b = step0().lines;
  clock = DEP * 1000;
  for (let k = 0; k < 4; k++) await fix(300, -20 - k * 40, DEP + 10 + 3 * k);
  if (req6b) res6b(engineWalk(req6b));
  await tick();
  assert(!!req6b && S.tracking.track!.i === 1 && step0().lines === bef6b, '6b boarded');

  // 7: change rerouted, delay & platform move
  NOW = Math.max(NOW, Math.floor(clock / 1000)) + 3600;
  const I = at(0, 0), Jp = at(300, 0), qI = quay('i', I, 'Bern, Rathaus'), qJ = quay('j', Jp, 'Bern, Theaterplatz');
  const arr7 = NOW + 300, dep7 = arr7 + 600;
  await showPlan({
    journeys: [{
      id: 'j3', dep: NOW, arr: dep7 + 300, durationS: dep7 + 300 - NOW, transfers: 1, walkS: 230, walkM: 300,
      legs: [
        ride('a', qQ, NOW, qI, arr7),
        walkLeg(WalkKind.TRANSFER, [I, at(100, 0), at(200, 0), Jp], point(I, qI), point(Jp, qJ), arr7, 230),
        ride('b', qJ, dep7, qR, dep7 + 300),
      ],
    }],
  }, R0, 'Kornhausplatz');
  asked.length = 0;
  walkAnswer = async (req) => engineWalk(req);
  const ch = S.journey.steps[1];
  eq(ch.type, 'change');
  await fix(0, 0, arr7 + 5);
  let t7 = arr7 + 5;
  for (let e = 6.5; e <= 60; e += 6.5) await fix(e, 0, t7 += 5);
  for (let n = 1.3; n <= 50; n += 1.3) await fix(60, n, ++t7);
  const sp7 = JS.spareOf(ch).s, exp7 = dep7 - clock / 1000 - engineWalk(asked[0].req).durationS;
  assert(asked.length === 1 && !!ch.walked && Math.abs(sp7 - exp7) < 15, '7 rerouted');
  const walkedBef = JSON.stringify(ch.walked), start7 = ch.lines[0][0], nextCall = S.journey.steps[2].s.from as StopCall;
  nextCall.dep = (nextCall.aimedDep ?? nextCall.dep!) + 120;
  R.refineWalks(S.journey.req, true);
  await tick();
  assert(asked.length === 1 && Math.abs(JS.spareOf(ch).s - (sp7 + 120)) < 2, '7 delay keeps walk');
  const J2 = at(300, 40);
  nextCall.quay = Object.assign(clone(QuaySchema, nextCall.quay!), { id: 'j2', sloid: 'j2', pos: coord(J2) });
  J.requay(S.journey.steps, () => {
    JS.syncEnds(S.journey.steps);
    R.refineWalks(S.journey.req, true);
  });
  await tick();
  const ag7 = asked.at(-1)!, depNow = (dep7 + 120) * 1000;
  assert(
    asked.length === 2 && Math.abs(ll(ag7.req.from!.pos as Coord)[0] - start7[0]) < 1e-7 && ag7.req.to!.quay === 'j2'
      && ag7.req.time === Math.floor(clock / 1000) && Math.abs(ag7.req.limitS! - (depNow - clock) / 1000) <= 1
      && JSON.stringify(ch.walked) === walkedBef && G.lengthKm([ch.lines.at(-1)!.at(-1)!, J2]) < 0.001,
    '7 platform move',
  );
  for (const [e, n] of [[150, 60], [300, 60], [300, 40]]) await fix(e, n, t7 += 60);
  const eta7 = ch.reroute.eta;
  clock = depNow + 20000;
  await fix(300, 10, depNow / 1000 + 20);
  await fix(300, -40, depNow / 1000 + 30);
  nextCall.dep = nextCall.aimedDep! + 180;
  R.refineWalks(S.journey.req, true);
  await tick();
  assert(S.tracking.track!.i === 2 && ch.reroute.eta === eta7, '7 boarded preserves eta');

  // 8-11: sparse off-route, persistent off-route, return before answer, sub-threshold first fix, walk-only
  await show();
  walkAnswer = async (req) => engineWalk(req);
  for (let e = 0; e <= 60; e += 6.5) await fix(e, 0, NOW + e / 1.3);
  let t8 = NOW + 60 / 1.3;
  const sp8: Shown[] = [];
  for (let k = 0; k < 4; k++) sp8.push(await fix(60 + 15 * k, 60, t8 += 12));
  assert(asked.length === 0 && sp8.slice(2).every((f) => f.live.startsWith('Off the route')), '8a sparse');
  await show();
  walkAnswer = async (req) => engineWalk(req, { approxStart: 1 });
  const w8b = await walkOff(NOW, 56);
  let t8b = w8b.t;
  const lat8: Shown[] = [];
  for (let k = 0; k < 45; k++) lat8.push(await fix(60 + k * 1.3, 58, ++t8b));
  assert(asked.length >= 2 && lat8.every((f) => f.live.startsWith('Off the route')), '8b stays off');

  await show();
  let res9: (w: Walk) => void = nothing;
  walkAnswer = () => new Promise((r) => { res9 = r; });
  const bef9 = step0().lines, w9 = await walkOff(NOW, 46), req9 = asked[0]?.req;
  await fix(60, 20, w9.t + 15);
  await fix(64, 5, w9.t + 26);
  if (req9) res9(engineWalk(req9));
  await tick();
  assert(!!req9 && step0().lines === bef9 && !step0().walked, '9 back on way');

  await show();
  walkAnswer = async (req) => engineWalk(req);
  for (let e = 0; e <= 60; e += 6.5) await fix(e, 0, NOW + e / 1.3);
  const t10 = NOW + 60 / 1.3;
  const sh10 = [await fix(60, 38, t10 + 10), await fix(60, 46, t10 + 11), await fix(60, 46.5, t10 + 12), await fix(60, 47, t10 + 13)];
  assert(asked.length === 1 && sh10.every((f) => !f.live.startsWith('Off the route')), '10 threshold');

  NOW = Math.max(NOW, Math.floor(clock / 1000)) + 3600;
  const END = at(300, 0);
  await showWalkOnly(NOW, 230, [at(0, 0), at(100, 0), at(200, 0), END], END, 'Kunsthaus');
  asked.length = 0;
  walkAnswer = async (req) => engineWalk(req);
  const w11 = await walkOff(NOW, 50), arr11 = S.journey.steps.at(-1)!;
  const left11 = G.lengthKm(step0().lines[0]) * 1000 - (50 - en(step0().lines[0][0])[1]);
  assert(
    asked.length === 1 && !!step0().walked && arr11.type === 'arrive'
      && arr11.time === step0().reroute.eta && Math.abs(step0().reroute.eta - (clock + (left11 / 1.3) * 1000)) < 2000,
    '11 walkOnly',
  );
  const on11 = await fix(150, 60, w11.t + 100);
  assert(on11.live.startsWith('210 m to Kunsthaus') && Math.abs(arr11.time - (clock + (210 / 1.3) * 1000)) < 2000, '11 along');

  // 12-14: coarse GPS (45m & 80m)
  let seed = 3;
  const wob = () => {
    seed = (seed * 16807) % 2147483647;
    return (seed / 2147483647 - 0.5) * 30;
  };
  const coarse = (e: number, n: number, when: number, acc: number) => fix(e + wob(), n + wob(), when, acc);
  await show();
  walkAnswer = async (req) => engineWalk(req);
  const sh12: Shown[] = [];
  let t12 = NOW;
  for (let e = 0; e <= 60; e += 1.3) sh12.push(await coarse(e, 0, ++t12, 45));
  for (let n = 0; n <= 60; n += 1.3) sh12.push(await coarse(60, n, ++t12, 45));
  for (let e = 60; e <= 140; e += 1.3) sh12.push(await coarse(e, 60, ++t12, 45));
  assert(
    asked.length === 1 && en(ll(asked[0].req.from!.pos as Coord))[1] > 35 && sh12.every((f) => !f.live.startsWith('Off the route')),
    '12 coarse 45m',
  );

  await show();
  const sh13: Shown[] = [];
  let t13 = NOW;
  for (let e = 0; e <= 200; e += 1.3) {
    const k = e / 1.3;
    sh13.push(await coarse(e, k > 50 && k < 75 ? 50 * Math.sin(((k - 50) / 25) * Math.PI) : 0, ++t13, 45));
  }
  assert(asked.length === 0 && sh13.every((f) => !f.live.startsWith('Off the route')), '13 canyon drift');

  await show();
  const sh14: Shown[] = [];
  let t14 = NOW;
  for (let e = 0; e <= 60; e += 1.3) sh14.push(await coarse(e, 0, ++t14, 80));
  for (let n = 0; n <= 60; n += 1.3) sh14.push(await coarse(60, n, ++t14, 80));
  for (let e = 60; e <= 140; e += 1.3) sh14.push(await coarse(e, 60, ++t14, 80));
  assert(asked.length === 0 && sh14.every((f) => !f.live.startsWith('Off the route')), '14 coarse 80m');

  // 15: missed bus rules
  await show();
  busTrip = null;
  const wait15 = await fix(300, 3, DEP + 270);
  assert(!wait15.live.startsWith('Missed') && wait15.live.includes('no departure reported yet'), '15a waiting');
  busTrip = { liveInfo: { state: LiveState.PREDICTED } };
  const fc15 = await fix(300, 2, DEP + 360);
  busTrip = null;
  const tt15 = await fix(300, 3, DEP + 900);
  assert(
    !fc15.live.startsWith('Missed') && !tt15.live.startsWith('Missed') && tt15.live.includes('no departure reported yet'),
    '15b late waiting',
  );
  await show();
  busTrip = { liveInfo: { state: LiveState.OBSERVED, observedSeq: 1, observedKind: ObservedKind.DEP } };
  const gone15 = await fix(300, 3, DEP + 100);
  assert(gone15.live.startsWith('Missed') && gone15.live.includes('It left at'), '15c observed');
  await show();
  busTrip = { liveInfo: { state: LiveState.PREDICTED } };
  assert(!(await fix(150, 0, DEP + 120)).live.startsWith('Missed') && (await fix(152, 0, DEP + 250)).live.startsWith('Missed'), '15d predicted');
  await show();
  busTrip = null;
  assert(!(await fix(150, 0, DEP + 420)).live.startsWith('Missed') && (await fix(152, 0, DEP + 485)).live.startsWith('Missed'), '15e timetable');

  // 16: replan with picked start
  await show();
  const BERN = { title: 'Bern', lngLat: at(-2000, 0) };
  S.journey.dest = { title: 'Kunsthaus', lngLat: PIN };
  S.searchState.tripStart = BERN;
  replans.length = 0;
  clock = NOW * 1000;
  LOC.onPosition({ coords: { longitude: at(0, 900)[0], latitude: at(0, 900)[1], accuracy: 10 }, timestamp: clock });
  await tick();
  LL.replan();
  assert(S.tracking.track === null && replans[0] === BERN && S.searchState.tripStart === BERN, '16a picked start');
  await fix(100, 0, NOW + 100 / 1.3);
  LL.replan();
  assert(replans[1] === null && S.searchState.tripStart === null, '16b followed GPS');
});

// --- Part B: Walk tracking with guessed ends, arrival, loops & tunnels ---
group('Walk tracking (src/app/tracking.ts & live-line.ts)');
await testAsync('guessed tails, arrival hysteresis, Zytglogge tram, loops, coarse GPS, tunnels & extra journeys', async () => {
  useRunOrWait = false;
  busTrip = null;
  course = null;
  walkAnswer = () => new Promise(nothing);
  let NOW = Math.ceil(clock / 1000) + 3600, DEP = 0, ARR = 0;
  const Q = at(220, 0), I = at(210, 2), R0 = at(-180, 2), D = at(-180, 102), PIN = at(-180, 132);
  const qQ = quay('q', Q, 'Bern, Zytglogge'), qI = quay('i', I, 'Bern, Rathaus'), qR = quay('r', R0, 'Bern, Kornhausplatz');
  const access = (x: WalkX) => walkLeg(WalkKind.ACCESS, [at(0, 0), at(35, 0), at(70, 0), Q], point(at(0, 0)), point(Q, qQ), NOW, 240, x);
  const egress = (x: WalkX) => walkLeg(WalkKind.EGRESS, [R0, at(-180, 60), D], point(R0, qR), point(PIN), ARR, 120, {
    ...x, door: { pos: coord(D), kind: DoorKind.MAIN },
  });
  const bus = (): Leg => create(LegSchema, {
    kind: {
      case: 'ride',
      value: create(RideLegSchema, {
        tripId: 't1', serviceDate: '2026-11-24', line: { name: '10', category: 'B', mode: Mode.BUS, operator: 'BERNMOBIL' },
        headsign: 'Kornhausplatz', from: { seq: 1, quay: qQ, dep: DEP },
        intermediate: [{ seq: 2, quay: qI, arr: DEP + 20, dep: DEP + 20 }],
        to: { seq: 3, quay: qR, arr: ARR }, live: LiveState.TIMETABLE,
      }),
    },
  });
  const show = async (guessed: boolean, accessX?: WalkX) => {
    NOW += 3600;
    DEP = NOW + 270;
    ARR = DEP + 300;
    await showPlan({
      journeys: [{
        id: 'j1', dep: NOW, arr: ARR + 120, durationS: ARR + 120 - NOW, transfers: 0, walkS: 360, walkM: 320,
        legs: [access(accessX || (guessed ? { approxEnd: 2 } : {})), bus(), egress(guessed ? { approxEnd: 1 } : {})],
      }],
    }, PIN, 'Kunsthaus');
  };
  const fixAt = (p: LngLat, when: number, accuracy = 10) => {
    clock = when * 1000;
    LOC.onPosition({ coords: { longitude: p[0], latitude: p[1], accuracy }, timestamp: clock });
    const t = S.tracking.track!, line = LL.liveParts(Date.now());
    const walked = (JS.stepFeatures(S.journey.steps) as WalkFeature[])
      .filter((f) => f.properties.kind === 'walk' && f.properties.step === t.i && f.properties.done)
      .reduce((m, f) => m + G.lengthKm(f.geometry.coordinates) * 1000, 0);
    return {
      i: t.i, km: t.km, arrived: !!t.arrived, off: t.off, live: line ? line.parts.join('') : '',
      bar: (TR.progressTime().t - NOW * 1000) / 1000, walked: Math.round(walked),
    };
  };
  const fix = (e: number, n: number, when: number) => fixAt(at(e, n), when);
  const steps = () => S.journey.steps.map((s: { type: string }) => s.type).join(' ');
  const walkToStop = (wait = true) => [20, 50, 100, 150, 180, ...(wait ? [220] : [])]
    .map((x) => fix(x, 0, NOW + (x / 220) * 240 + (x === 220 ? 20 : 0)));

  await show(true);
  eq(steps(), 'walk ride walk arrive');

  // 1 & 6: boarding from guessed tail & walked clamping
  const boarding = async (guessed: boolean) => {
    await show(guessed);
    const walking = walkToStop(false);
    const riding = [62, 87, 112, 137, 162].map((m, k) => fix(220 - m, 2, DEP + 15 + 5 * k));
    return { walking, riding };
  };
  const pB = await boarding(false), gB = await boarding(true);
  assert(
    pB.riding[0].i === 1 && gB.riding[0].i === 1
      && gB.riding.every((f, k) => f.live === pB.riding[k].live && f.i === pB.riding[k].i)
      && Math.abs(gB.walking[4].km - 0.18) < 0.002,
    'boarding from guessed tail',
  );
  const tail = gB.walking.slice(2, 5), pTail = pB.walking.slice(2, 5);
  assert(
    tail.every((f, k) => f.live === pTail[k].live && f.bar === pTail[k].bar)
      && tail[0].live.startsWith('120 m to') && tail[1].live.startsWith('70 m to') && tail[2].live.startsWith('40 m to')
      && tail[0].bar < tail[1].bar && tail[1].bar < tail[2].bar && tail.every((f) => f.walked === 70) && pTail[2].walked >= 180,
    'guessed tail progress',
  );

  // 5: arriving at door & passing dest on bus
  const arriving = async (guessed: boolean) => {
    await show(guessed);
    walkToStop();
    [62, 200, 390].forEach((m, k) => fix(220 - m, 2, DEP + [15, 60, 290][k]));
    return {
      walk: [[-180, 30], [-180, 60], [-180, 72]].map(([e, n], k) => fix(e, n, ARR + 30 * (k + 1))),
      door: fix(-180, 102, ARR + 120),
      inside: [[-185, 72], [-110, 132], [-110, 132]].map(([e, n], k) => fix(e, n, ARR + 130 + 10 * k)),
    };
  };
  const pA = await arriving(false), gA = await arriving(true);
  assert(
    gA.door.arrived && gA.door.live === 'You have arrived'
      && gA.inside.every((f) => f.arrived && f.live === 'You have arrived' && !f.off)
      && pA.inside.every((f) => f.arrived && f.live === 'You have arrived')
      && gA.walk.every((f) => !f.arrived) && gA.walk[2].live === '30 m to Kunsthaus',
    'arrived inside',
  );
  await show(true);
  walkToStop();
  fix(158, 2, DEP + 15);
  dest.at = at(0, 12);
  const passing = fix(0, 2, DEP + 60);
  assert(!passing.arrived && passing.i === 1 && /get off/i.test(passing.live), 'passing on bus');

  // 7-10: stray arrival fix, gap retention, approximate walks & blue dot, live header spare seconds
  let day = 0;
  const nineAm = () => {
    const d = new Date(clock + ++day * 864e5);
    d.setHours(9, 0, 0, 0);
    return Math.floor(d.getTime() / 1000);
  };
  const W0: LngLat = [7.4382, 46.9485], RATHAUS: LngLat = [7.4520, 46.9481], BEND: LngLat = [7.4450, 46.9481];
  const before = (a: LngLat, b: LngLat, m: number): LngLat => {
    const f = m / (G.lengthKm([a, b]) * 1000);
    return [b[0] + (a[0] - b[0]) * f, b[1] + (a[1] - b[1]) * f];
  };
  const walkToRathaus = async (guessed: boolean) => {
    const t0 = nineAm(), g: LngLat[] = guessed ? [W0, before(BEND, W0, 20), BEND, RATHAUS] : [W0, BEND, RATHAUS];
    await showWalkOnly(t0, 810, g, RATHAUS, 'Bern Rathaus', guessed ? { approxStart: 1 } : {});
    return t0;
  };
  for (const guessed of [true, false]) {
    const t0 = await walkToRathaus(guessed), at908 = t0 + 480;
    const a = fixAt([7.450753, 46.9480774], at908, 8);
    fixAt([7.4519996, 46.9493026], at908 + 5, 8);
    const c = fixAt([7.450753, 46.9480774], at908 + 10, 8);
    assert(a.live === '90 m to Bern Rathaus' && c.live === '90 m to Bern Rathaus' && !c.arrived, 'stray near end');
  }
  const tB = await walkToRathaus(false);
  const beyond: LngLat = [RATHAUS[0] + 129 / (111195 * Math.cos((RATHAUS[1] * Math.PI) / 180)), RATHAUS[1]];
  fixAt(before(BEND, RATHAUS, 82), tB + 700);
  const bB = fixAt(beyond, tB + 705, 120), cB = fixAt(before(BEND, RATHAUS, 82), tB + 710);
  assert(!bB.off && cB.live === '80 m to Bern Rathaus', 'beyond end coarse');

  NOW = nineAm();
  DEP = NOW + 60;
  ARR = DEP + 300;
  const P12 = at(-180, 14);
  await showPlan({
    journeys: [{
      id: 'j2', dep: DEP, arr: ARR + 20, durationS: ARR + 20 - DEP, transfers: 0, walkS: 20, walkM: 12,
      legs: [bus(), walkLeg(WalkKind.EGRESS, [R0, P12], point(R0, qR), point(P12), ARR, 20, {})],
    }],
  }, P12, 'Kunsthaus');
  const onBus12 = fix(-170, 2, ARR - 5), there12 = fix(-180, 14, ARR + 25);
  assert(
    steps() === 'ride walk arrive' && onBus12.i === 0 && !onBus12.arrived
      && /get off/i.test(onBus12.live) && there12.arrived && there12.live === 'You have arrived',
    'short egress',
  );

  const tG = await walkToRathaus(true), endG = fixAt(RATHAUS, tG + 800);
  clock += 100000;
  TR.trackJourney();
  const backG = fixAt(before(BEND, RATHAUS, 54), tG + 920);
  assert(endG.arrived && backG.arrived && backG.live === 'You have arrived', 'arrived persists across gap');
  const tG2 = await walkToRathaus(true), agG = fixAt(before(BEND, RATHAUS, 54), tG2 + 700);
  assert(!agG.arrived && agG.live === '50 m to Bern Rathaus', 'new trip not arrived');

  const tAp = nineAm(), B300 = at(300, 0);
  await showWalkOnly(tAp, 300, [O, B300], B300, 'Kunsthaus', {
    approximate: true,
    steps: [{ kind: WalkStepKind.WALK, text: 'Walk about 390 m to Kunsthaus', distM: 50, durS: 40, from: 0, to: 1 }],
  });
  const fAp = fix(130, 2, tAp + 130);
  assert(fAp.walked === 0 && fAp.live === '170 m to Kunsthaus', 'all-approx not walked');

  NOW = nineAm() - 3600;
  await show(false);
  const stSp = S.journey.steps[0], l1: LngLat[] = [at(0, 0), at(35, 0), at(70, 0)], l2: LngLat[] = [at(70, 0), Q];
  stSp.lines = [l1, l2];
  stSp.walks = [{ ...stSp.walks[0], coords: l1 }, { coords: l2, steps: null, dist: null, approx: true }];
  S.tracking.geoVersion++;
  fix(20, 0, NOW + 20);
  const fSp = fix(150, 3, NOW + 160);
  assert(G.lengthKm([LOC.userMarker.at!, at(150, 3)]) < 0.0005 && fSp.walked === 70, 'dot off approx part');

  NOW = nineAm() - 3600;
  await show(true);
  [20, 50, 100, 150].forEach((x) => fix(x, 0, NOW + (x / 220) * 240));
  const fTail = fix(200, 3, NOW + 200);
  assert(G.lengthKm([LOC.userMarker.at!, at(200, 3)]) < 0.0005 && fTail.walked === 200, 'dot off guessed tail');

  NOW = nineAm() - 3600;
  await show(false, { approxStart: 1 });
  fix(-3, 0, NOW + 1);
  assert(G.lengthKm([LOC.userMarker.at!, at(-3, 0)]) < 0.0005, 'dot off guessed start');

  NOW = nineAm();
  const qJ = quay('j', at(210, 150), 'Bern, Theaterplatz'), arr10 = NOW + 600, dep10 = arr10 + 165;
  await showPlan({
    journeys: [{
      id: 'j3', dep: NOW, arr: dep10 + 300, durationS: dep10 + 300 - NOW, transfers: 1, walkS: 155, walkM: 150,
      legs: [
        ride('10', qQ, NOW, qI, arr10),
        walkLeg(WalkKind.TRANSFER, [I, at(210, 75), at(210, 150)], point(I, qI), point(at(210, 150), qJ), arr10, 155, {}),
        ride('12', qJ, dep10, qR, dep10 + 300),
      ],
    }],
  }, R0, 'Kornhausplatz');
  clock = (NOW + 60) * 1000;
  const head10 = LL.liveParts(Date.now())?.parts.join('') ?? '';
  const ch10 = S.journey.steps.find((x: { type: string }) => x.type === 'change')!;
  assert(JS.spareOf(ch10).text === '10 s to spare' && !head10.startsWith('Not enough time'), 'header matches card');

  // 11: recorded Zytglogge tram journey
  const recorded = JSON.parse(fs.readFileSync(new URL('test_walktrack_zytglogge.json', import.meta.url), 'utf8')) as JsonValue;
  const ADDR: LngLat = [7.44718246, 46.94711594], NINE = 1795507200;
  const mkZ = () => {
    const shift = nineAm() - NINE;
    const moved = (o: unknown): unknown => (
      Array.isArray(o) ? o.map(moved)
        : o && typeof o === 'object'
          ? Object.fromEntries(Object.entries(o).map(([k, v]) => [k, (k === 'dep' || k === 'arr') && typeof v === 'number' ? v + shift : moved(v)]))
          : o
    );
    return { journeys: fromJson(PlanResponseSchema, moved(recorded) as JsonValue).journeys, shift };
  };
  const hm = (p: { shift: number }, h: number, m: number, s = 0) => NINE + p.shift + (h - 9) * 3600 + m * 60 + s;
  let pz = mkZ();
  await showPlan(pz, ADDR, 'Kramgasse');
  eq(steps(), 'walk ride walk arrive');
  const onT = fixAt([7.44590209, 46.94747353], hm(pz, 9, 25, 30), 8);
  const thZ = [fixAt(ADDR, hm(pz, 9, 27, 25), 8), fixAt(ADDR, hm(pz, 9, 27, 40), 8)];
  assert(/^T 7.*get off/i.test(onT.live) && thZ.every((f) => f.arrived && f.live === 'You have arrived'), 'Zytglogge arrived');
  pz = mkZ();
  await showPlan(pz, ADDR, 'Kramgasse');
  fixAt([7.44590209, 46.94747353], hm(pz, 9, 24, 0), 8);
  const passZ = fixAt(ADDR, hm(pz, 9, 24, 50), 8);
  assert(!passZ.arrived && /^T 7.*get off/i.test(passZ.live), 'Zytglogge passing');
  pz = mkZ();
  await showPlan(pz, ADDR, 'Kramgasse');
  fixAt([7.44590209, 46.94747353], hm(pz, 9, 25, 0), 8);
  const earlyZ = fixAt(ADDR, hm(pz, 9, 25, 45), 8);
  assert(earlyZ.arrived && earlyZ.live === 'You have arrived', 'Zytglogge early');

  // Loop line, coarse 60m GPS, tunnel bar, filtered-fix arrival, 500m GPS & extra journey forecast
  const A = at(0, -400), B = at(600, -370), C = at(0, -340);
  const qA = quay('a', A, 'Loop, A'), qB = quay('b', B, 'Loop, B'), qC = quay('c', C, 'Loop, C');
  const planLoop = (d: number) => ({
    journeys: [{
      id: 'loop', dep: d, arr: d + 240, durationS: 240, transfers: 0, walkS: 0, walkM: 0,
      legs: [create(LegSchema, {
        kind: {
          case: 'ride',
          value: create(RideLegSchema, {
            tripId: 'loop', serviceDate: '2026-11-24', line: { name: '31', category: 'B', mode: Mode.BUS, operator: 'BERNMOBIL' },
            headsign: 'Loop, C', from: { seq: 1, quay: qA, dep: d },
            intermediate: [{ seq: 2, quay: qB, arr: d + 120, dep: d + 120 }], to: { seq: 3, quay: qC, arr: d + 240 },
            geometry: pathOf([A, B, C]), path: pathOf([A, at(600, -400), B, at(600, -340), C]), pathAt: [0, 2, 4], live: LiveState.TIMETABLE,
          }),
        },
      })],
    }],
  });
  NOW = Math.max(NOW, clock / 1000) + 3600;
  let depL = NOW + 60;
  await showPlan(planLoop(depL), C, 'Loop, C');
  eq(S.journey.steps.find((s: { type: string }) => s.type === 'ride').path.length, 7);
  const km = (e: number, n: number, w: number) => fixAt(at(e, n), w).km;
  assert(
    [km(0, -400, depL), km(100, -400, depL + 10), km(200, -400, depL + 20)].every((k, n) => Math.abs(k - n * 0.1) < 0.01)
      && km(300, -345, depL + 30) < 0.4 && Math.abs(km(400, -400, depL + 40) - 0.4) < 0.01,
    'loop stray ignored',
  );
  assert([km(600, -360, depL + 120), km(450, -340, depL + 140), km(300, -345, depL + 160)].every((k, n) => k > 0.6 + n * 0.1), 'loop return');
  depL += 3600;
  await showPlan(planLoop(depL), C, 'Loop, C');
  km(100, -400, depL + 10);
  const farL = km(590, -390, depL + 12), agL = fixAt(at(590, -390), depL + 12);
  assert(farL < 0.3 && agL.km <= farL + 0.001 && !agL.off, 'loop straight stray');
  depL += 3600;
  await showPlan(planLoop(depL), C, 'Loop, C');
  assert(
    km(300, -345, depL + 60) > 0.9 && [km(350, -400, depL + 65), km(400, -400, depL + 70), km(450, -400, depL + 75)][2] < 0.5,
    'loop regain',
  );
  depL += 3600;
  await showPlan(planLoop(depL), C, 'Loop, C');
  km(100, -400, depL + 10);
  const lostL = [km(500, -340, depL + 15), km(450, -340, depL + 17), km(400, -340, depL + 19)];
  assert(lostL[0] < 0.6 && lostL[1] < 0.6 && lostL[2] > 0.8, 'loop 3-fix switch');

  NOW = Math.max(NOW, Math.ceil(clock / 1000));
  await show(false);
  for (const x of [0, 20, 40]) fixAt(at(x, 0), NOW + x, 60);
  const off60 = Array.from({ length: 12 }, (_, k) => fixAt(at(40, 250), NOW + 42 + 2 * k, 60));
  const fOff = off60.findIndex((f) => f.off);
  assert(
    fOff >= 3 && off60[fOff].live.startsWith('Off the route')
      && fixAt(at(45, 0), NOW + 66, 60).off && fixAt(at(50, 0), NOW + 68, 60).off && !fixAt(at(55, 0), NOW + 70, 60).off,
    'coarse 60m hysteresis',
  );

  NOW = Math.max(NOW, Math.ceil(clock / 1000));
  await show(false);
  walkToStop();
  const kmAt = (tau: number) => (tau <= 20 ? (0.01 * tau) / 20 : 0.01 + (0.39 * (tau - 20)) / 280);
  let lastTun!: ReturnType<typeof fixAt>;
  for (const tau of [40, 80, 120, 160, 200, 235]) lastTun = fixAt(at(220 - kmAt(tau) * 1000, 2), DEP + tau);
  clock = (DEP + 265) * 1000;
  const barTun = (TR.progressTime().t - NOW * 1000) / 1000;
  const outTun = fixAt(at(220 - kmAt(270) * 1000, 2), DEP + 270);
  assert(lastTun.i === 1 && barTun > lastTun.bar + 20 && outTun.i === 1 && Math.abs(outTun.km - (0.22 + kmAt(270))) < 0.01, 'tunnel bar');

  NOW = Math.max(NOW, Math.ceil(clock / 1000)) + 3600;
  const END2 = at(300, 0);
  await showWalkOnly(NOW, 230, [at(0, 0), at(100, 0), at(200, 0), END2], END2, 'Kunsthaus', {});
  for (const x of [0, 100, 200]) fixAt(at(x, 0), NOW + x / 1.3);
  for (const dt of [218, 222, 226, 230]) fixAt(at(300, 60), NOW + dt);
  fixAt(at(300, -60), NOW + 243, 40);
  assert(S.tracking.arrivedAt !== S.journey.steps && !fixAt(at(150, 0), NOW + 300).arrived, 'no midpoint arrival');

  NOW = Math.max(NOW, Math.ceil(clock / 1000));
  await show(false);
  fixAt(at(20, 0), NOW + 20);
  for (let k = 1; k <= 30; k++) {
    clock = (NOW + 20 + 2 * k) * 1000;
    LOC.onPosition({ coords: { longitude: at(20, 250)[0], latitude: at(20, 250)[1], accuracy: 500 }, timestamp: clock });
    assert(!S.tracking.track?.off, '500m fix never off-route');
  }
});

test('hasForecast & lateMin for extra journeys without aimedDep', () => {
  const t = 1796000000;
  assert(
    JS.hasForecast({ seq: 1, dep: t + 180, aimedDep: t, live: true }, 'dep')
      && JS.lateMin({ seq: 1, dep: t + 180, aimedDep: t, live: true }, 'dep') === 3,
    'late forecast',
  );
  assert(
    !JS.hasForecast({ seq: 1, dep: t + 180, live: true }, 'dep')
      && JS.lateMin({ seq: 1, dep: t + 180, live: true }, 'dep') === 0
      && !JS.hasForecast({ seq: 1, dep: t, aimedDep: t, live: false }, 'dep'),
    'extra & timetable',
  );
});

finish('walk_nav');
