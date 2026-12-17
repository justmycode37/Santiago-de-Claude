// GPS walk navigation tests: off-route rerouting, coarse GPS, missed-bus gating, replan, guessed walk
// ends (approxStart/approxEnd) with golden parity, arrival hysteresis, loops, tunnels, and forecasts.
//
//   node --experimental-test-module-mocks tools/test_walk_nav.mts   (GOLDEN=1 to print golden JSON)
import fs from 'node:fs';
import { clone, create, fromJson, type JsonValue, type MessageInitShape } from '@bufbuild/protobuf';
import { DrawnLines, railPortals, rideTunnelParts } from '../src/live-lines.ts';
import {
  CoverKind, DoorKind, LiveState, Mode, ObservedKind, QuayNoun, QuayPrecision, WalkKind, WalkStepKind,
  coord, ll, lls, pathOf, type Coord, type Journey, type JourneySchema, type Leg, type LiveInfo,
  type Quay, type StopCall, type Walk, type WalkPointSchema, type WalkRequestSchema, type WalkStepSchema,
} from '../src/kante-api.ts';
import { LegSchema, PlanResponseSchema, QuaySchema, RideLegSchema, WalkSchema } from '../src/gen/kante/v1/engine_pb.js';
import {
  assert, deepEq, defer, eq, fakeModule, fakePkg, finish, group, loadMod, near, nothing, settle, stubExports, test, testAsync,
} from './test-util.mts';

type WalkReq = MessageInitShape<typeof WalkRequestSchema>;
type PointInit = MessageInitShape<typeof WalkPointSchema>;
type JourneyInit = MessageInitShape<typeof JourneySchema>;
type StepInit = MessageInitShape<typeof WalkStepSchema>;
type WalkX = {
  approxStart?: number, approxEnd?: number, approximate?: boolean, durationS?: number, lifts?: number, levels?: number[],
  door?: { pos: Coord, kind: DoorKind }, steps?: MessageInitShape<typeof WalkSchema>['steps'], covered?: { kind: CoverKind, from: number, to: number }[],
};
type Feat = {
  geometry: { type: string, coordinates: LngLat[] | LngLat },
  properties: { kind: string, step?: number, done?: boolean, approx?: boolean, under?: boolean, band?: number, img?: string },
};
type Dir = { kind: string, text: string, coords: LngLat[] };
type StepWalk = { coords: LngLat[], dirs?: Dir[], approxTo?: number | null, approxFrom?: number | null, approx?: boolean, net?: boolean };
type GuessStep = {
  type: 'walk', final: boolean, lines: LngLat[][], walks?: StepWalk[], kanteWalk?: boolean,
  t0: number | null, t1: number | null, min: number, walkS?: number, from: null, floors?: unknown[],
};
type Track = { i: number, kmIn: number, walkedKmIn?: number, km: number, d: number, off: boolean, arrived?: boolean };

const O: LngLat = [7.4405, 46.9485], KX = 111195 * Math.cos((O[1] * Math.PI) / 180), KY = 111195;
const at = (e: number, n: number): LngLat => [O[0] + e / KX, O[1] + n / KY];
const en = (p: LngLat): [number, number] => [(p[0] - O[0]) * KX, (p[1] - O[1]) * KY];
const off = (b: LngLat, e: number, n: number): LngLat =>
  [b[0] + e / (111195 * Math.cos((b[1] * Math.PI) / 180)), b[1] + n / 111195].map((v) => Math.round(v * 1e7) / 1e7) as LngLat;
const o = (e: number, n = 0) => off(O, e, n);

// ---- Shared app stubs ----
const dest = { _map: {} as object | null, at: O, getLngLat: () => ({ toArray: () => dest.at }), remove: nothing };
let follow = nothing, busTrip: { liveInfo: Partial<LiveInfo> } | null = null, course: number | null = null;
let useRunOrWait = true, planned: object | null = null, s3PlanVal: { key: string } | null = null;
let walkAnswer: (req: WalkReq) => Promise<Walk> = () => new Promise(nothing);
const asked: { req: WalkReq, at: number }[] = [], replans: unknown[] = [];
const prefs = { walkKmh: 4.68, stepFree: false, fewerStairs: false, noEscalators: false, wheelchair: false, extraChangeMin: 0, maxWalkMin: 20 };

const stubs: [string, string[], Record<string, unknown>?][] = [
  ['overlays.ts', ['refreshOverlays']], ['search-pins.ts', ['clearPlacePins', 'render']], ['pins.ts', ['armPin', 'pinMenu']],
  ['trip-ends.ts', ['blurSearch', 'setField', 'setFollowing', 'setPlanOpen']], ['time-picker.ts', ['closeTimeSheet', 'updateWhenChip']],
  ['journey-nav.ts', ['planClosed']], ['../walk-pace.ts', ['WALK_PACE']], ['platforms.ts', [], { platformKey: () => '' }],
  ['sprites.ts', [], { INK: '#000' }], ['search.ts', ['startMarker'], { destMarker: dest, inputs: { from: {} } }],
  ['journey-map.ts', ['setRoute'], { jBody: null, jFoot: null, jHead: null }], ['station-walk.ts', [], { s3Plan: () => s3PlanVal, s3Prefs: () => ({}) }],
  ['heading.ts', ['noteFix', 'startHeading'], { walkCourse: () => course }], ['../toast.ts', ['showToast'], { appSettingsAction: () => null }],
  ['map.ts', ['dropPadding', 'LAST_LOCATION_KEY'], {
    map: { flyTo: nothing, jumpTo: nothing, getZoom: () => 16, isZooming: () => false, on: nothing }, CH_BOUNDS: [[5.9, 45.8], [10.5, 47.9]],
  }],
  ['live-engine.ts', [], {
    rideTrip: (_s: unknown, _n: number, any?: boolean) => (busTrip && (any || busTrip.liveInfo.state !== LiveState.TIMETABLE) ? busTrip : null),
  }],
  ['sheet.ts', ['cancelSheetDrag', 'sheetOverSearch'], {
    MODE_NAME: {}, h: (_t: string, _c: string, ...kids: unknown[]) => kids.join(''),
    kBadge: (j: { name: string }) => j.name, kDelay: (m: number) => `+${m}`, quayOf: () => null,
  }],
  ['live-vehicles.ts', ['vehUpdate'], {
    vehShowsTrip: () => false, levelShort: String, platformOf: () => '–', platformWord: () => 'Platform', splitPlatform: () => ({}),
  }],
  ['sheet-content.ts', ['queueSheet', 'refreshList', 'renderHead'], { connStart: (c: { t0: number }) => c.t0, connEnd: (c: { t1: number }) => c.t1 }],
  ['pill.ts', ['goToStep', 'updatePillTimes'], { updateProgress: () => follow(), startJourney: () => replans.push(S.searchState.tripStart) }],
  ['../settings.ts', [], { SETTINGS: { prefs: () => prefs, transportations: () => [], journey: () => ({}) } }],
  ['../station3d.ts', [], {
    Station3D: { loadData: () => Promise.resolve({}), preload: nothing, setUser: nothing },
    indoor: { nav: null }, stationRouter: () => ({ route: () => null, toLngLat: nothing }),
  }],
  ['../live.ts', [], {
    KANTE_LIVE: {
      runOrWait: (l: number, w: number) => (useRunOrWait ? { text: `${Math.round(l - w)} s spare`, level: l < w ? 'late' : 'ok' } : { text: '', level: null }),
      liveInfoOf: (x: { liveInfo?: LiveInfo } | null) => (x && x.liveInfo) || (useRunOrWait ? null : {}), advance: () => null, rideKm: () => null,
      depMeasured: (i: LiveInfo | null, seq: number) =>
        !!i && i.observedSeq === seq && (i.observedKind === ObservedKind.DEP || i.observedKind === ObservedKind.ARR_AND_DEP),
    },
  }],
  ['../engine.ts', [], {
    KANTE: {
      available: () => true, uicOf: () => null, failure: (e: { reason?: string } | null) => (e && e.reason) || null, plan: async () => planned,
      walk: (req: WalkReq) => {
        asked.push({ req, at: Date.now() });
        return walkAnswer(req);
      },
    },
  }],
];
for (const [m, n, e] of stubs) fakeModule(m, stubExports(n, e));

class Marker {
  _map: object | null = null;
  at: LngLat | null = null;
  setLngLat(p: LngLat) { return Object.assign(this, { at: p }); }
  addTo() { return Object.assign(this, { _map: {} }); }
  remove() { return this; }
}
Object.assign(globalThis, {
  requestAnimationFrame: (f: () => void) => f(),
  document: { createElement: () => ({ className: '', title: '', style: {}, setAttribute: nothing, addEventListener: nothing, appendChild: nothing }) },
});
fakePkg('maplibre-gl', { Marker });

const J = (await loadMod('../engine-journey.ts')).KanteJourney, G = await loadMod('../geo.ts');
const JS = await loadMod('journey-steps.ts'), LOC = await loadMod('location.ts'), TR = await loadMod('tracking.ts');
const LL = await loadMod('live-line.ts'), R = await loadMod('routing.ts'), S = await loadMod('state.ts');

let clock = Math.floor(Date.now() / 60000) * 60000;
Date.now = () => clock;
const imm = () => new Promise((r) => setImmediate(r));
const gpsAt = (p: LngLat, whenS: number, accuracy = 10) => {
  clock = whenS * 1000;
  LOC.onPosition({ coords: { longitude: p[0], latitude: p[1], accuracy }, timestamp: clock });
};

const quay = (id: string, p: LngLat, name: string): Quay => create(QuaySchema, {
  id, sloid: id, stationId: `st:${id}`, stationName: name, label: '', noun: QuayNoun.STOP,
  pos: coord(p), precision: QuayPrecision.STATION, level: 0, modes: [Mode.BUS],
});
const point = (p: LngLat, q?: Quay): PointInit => ({ name: q ? q.stationName : 'Kunsthaus', pos: coord(p), quay: q });
const walkOf = (kind: WalkKind, g: LngLat[], from: PointInit, to: PointInit, dep: number, durationS: number, more?: WalkX): Walk => create(WalkSchema, {
  kind, from, to, dep, arr: dep + durationS, durationS, distanceM: Math.round(G.lengthKm(g) * 1000), stairsUp: 0, stairsDown: 0, lifts: 0, escalators: 0,
  stepFree: true, approximate: false, geometry: pathOf(g),
  steps: [{ kind: WalkStepKind.DEPART, text: 'Head east', distM: 50, durS: 40, from: 0, to: g.length - 1 }],
  ...more, levels: (more?.levels || g.map(() => 0)).map((level) => ({ level })),
});
const walkLeg = (...a: Parameters<typeof walkOf>): Leg => create(LegSchema, { kind: { case: 'walk', value: walkOf(...a) } });
const ride = (id: string, a: Quay, dep: number, b: Quay, arr: number, live = LiveState.PREDICTED, mid?: StopCall[], extra?: object): Leg => create(LegSchema, {
  kind: {
    case: 'ride', value: create(RideLegSchema, {
      tripId: id, serviceDate: '2026-11-24', line: { name: id, category: 'B', mode: Mode.BUS, operator: 'BERNMOBIL' }, headsign: 'x',
      from: { seq: 1, quay: a, dep, aimedDep: dep, live: live !== LiveState.TIMETABLE }, intermediate: mid || [],
      to: { seq: mid ? mid.length + 2 : 2, quay: b, arr, aimedArr: arr, live: live !== LiveState.TIMETABLE }, geometry: '', live, ...extra,
    }),
  },
});
async function showPlan(plan: { journeys: (Journey | JourneyInit)[], walkOnly?: Journey | JourneyInit }, pin: LngLat, title: string) {
  planned = create(PlanResponseSchema, plan);
  const o = await J.plans(O, { lngLat: pin });
  Object.assign(S.journey, { conn: o!.best, steps: JS.buildSteps(o!.best, title), list: false });
  Object.assign(S.tracking, { track: null, autoStep: -1, userPickedAt: 0 });
  S.tracking.geoVersion++;
  S.searchState.tripStart = null;
  Object.assign(dest, { _map: {}, at: pin });
}
function showJ(legs: Leg[], pin: LngLat, title: string, walkS = 0, walkM = 0, id = 'j1') {
  const f = legs[0].kind, l = legs.at(-1)!.kind;
  const dep = f.case === 'ride' ? f.value.from!.dep! : f.value!.dep, arr = l.case === 'ride' ? l.value.to!.arr! : l.value!.arr;
  const transfers = Math.max(0, legs.filter((x) => x.kind.case === 'ride').length - 1);
  return showPlan({ journeys: [{ id, dep, arr, durationS: arr - dep, transfers, walkS, walkM, legs }] }, pin, title);
}
function showWalkOnly(dep: number, durationS: number, g: LngLat[], pin: LngLat, title: string, extra?: WalkX) {
  const leg = walkLeg(WalkKind.DIRECT, g, point(g[0]), { name: title, pos: coord(pin) }, dep, durationS, extra);
  const walkM = (leg.kind.value as Walk).distanceM;
  const walkOnly = { id: 'w', dep, arr: dep + durationS, durationS, transfers: 0, walkS: durationS, walkM, legs: [leg] };
  return showPlan({ journeys: [], walkOnly }, pin, title);
}
const doneLen = (stepIdx: number) => Math.round(
  (JS.stepFeatures(S.journey.steps) as Feat[])
    .filter((f) => f.properties.kind === 'walk' && f.properties.step === stepIdx && f.properties.done)
    .reduce((m, f) => m + G.lengthKm(f.geometry.coordinates as LngLat[]) * 1000, 0),
);

// --- Part C: Guessed walk ends, golden parity & tunnel portals (11 scenarios) ---
{
  gpsAt(O, clock / 1000);
  const GG: LngLat[] = [[7.4390, 46.9480], [7.4394, 46.9481], [7.4400, 46.9483], [7.4407, 46.9483], [7.4412, 46.9486], [7.4417, 46.9490]];
  const gLeg = (g: LngLat[], extra?: WalkX, dirs?: StepInit[]): Walk => walkOf(
    WalkKind.EGRESS, g, { name: 'Bern, Zytglogge', pos: coord(g[0]) }, { name: 'Kornhausplatz', pos: coord(g.at(-1)!) }, 1795000000, 300, {
      ...extra,
      steps: [
        ...(dirs || [{ kind: WalkStepKind.DEPART, text: 'Head east', distM: 100, durS: 80, from: 0, to: g.length - 1 }]),
        { kind: WalkStepKind.ARRIVE, text: 'Arrive at Kornhausplatz', distM: 0, durS: 0, from: g.length - 1, to: g.length - 1 },
      ],
    },
  );
  const gLeg230 = (g: LngLat[], extra?: WalkX, dirs?: StepInit[]) => Object.assign(gLeg(g, extra, dirs), { distanceM: 230 });
  const legG = (extra?: WalkX) => gLeg230(GG, extra, [
    { kind: WalkStepKind.DEPART, text: 'Head north, then 60 m along Kramgasse', distM: 60, durS: 50, from: 0, to: 2 },
    { kind: WalkStepKind.WALK, text: 'Turn left onto Kornhausplatz, then 110 m', distM: 110, durS: 90, from: 2, to: 5 },
  ]);
  function gWalk(l: Walk, t0?: number, secs = 300): GuessStep {
    const geom = lls(l.geometry), t1 = t0 != null ? t0 + secs * 1000 : null;
    const st: GuessStep = { type: 'walk', final: true, lines: [[geom[0], geom.at(-1)!]], t0: t0 ?? null, t1, min: 5, from: null };
    J.setWalk(st, l);
    const conn = st.t0 != null
      ? { t0: st.t0, t1: st.t1!, parts: [{ type: 'walk', durationS: secs, dep: st.t0 / 1000, arr: st.t1! / 1000 }], walkM: l.distanceM } : null;
    Object.assign(S.journey, { steps: [st], req: 1, conn, options: null, query: {} });
    Object.assign(S.tracking, { track: null, autoStep: -1, userPickedAt: 0 });
    S.tracking.geoVersion++;
    S.searchState.tripStart = null;
    asked.length = 0;
    walkAnswer = () => new Promise(nothing);
    s3PlanVal = null;
    LOC.userMarker.at = null;
    dest._map = null;
    return st;
  }
  const texts = (w: { dirs?: Dir[] } | null) => ((w && w.dirs) || []).map((d) => d.text);
  const r6 = (x: number) => Math.round(x * 1e6) / 1e6;
  const walkedOf = (s: Track) => (s.walkedKmIn != null ? { walked: r6(s.walkedKmIn) } : {});
  const snap = (p: LngLat, ref = 0) => {
    const s = TR.snapToTrip(p, ref, Date.now()) as Track;
    return { i: s.i, kmIn: r6(s.kmIn), d: r6(s.d), ...walkedOf(s) };
  };
  const tracked = () => {
    const t = S.tracking.track as Track | null;
    return t && { i: t.i, kmIn: r6(t.kmIn), d: r6(t.d), off: t.off, arrived: !!t.arrived, ...walkedOf(t) };
  };
  const walkOut = (st: GuessStep) => ({ lines: st.lines, walk: st.walks?.[0] || null, kanteWalk: !!st.kanteWalk });
  const GNOW = Date.now(), GUESS = /^(Walk|Then) about \d+ m where no way is mapped$/;
  const gLines = (list: Feat[]) => list
    .filter((f) => f.properties.kind === 'walk')
    .map((f) => [f.properties.approx ? 'dashed' : 'solid', (f.geometry.coordinates as LngLat[]).length]);
  const scenarios = {
    async basic(x?: WalkX) {
      const st = gWalk(legG(x)), features = JS.stepFeatures([st]);
      const snaps = ([[7.4392, 46.94804], [7.4403, 46.94832], [7.4414, 46.94872], GG[4]] as LngLat[]).map((p) => snap(p));
      s3PlanVal = { key: 'bern' };
      R.refineWalks(1);
      await settle();
      return { ...walkOut(st), features, snaps, asked: asked.length };
    },
    async rerouted(x?: WalkX) {
      const st = gWalk(legG(), GNOW + 600000, 300);
      R.refineWalks(1);
      await settle(1);
      const ans = legG({ durationS: 240, ...x });
      walkAnswer = () => Promise.resolve(ans);
      R.refineWalks(1);
      await settle();
      return { ...walkOut(st), walkS: st.walkS, min: st.min, features: JS.stepFeatures([st]), snap: snap([7.4392, 46.94804]), asked: asked.length };
    },
    offRoute(x?: WalkX) {
      const a = o(-110), b = off(a, 200, 0);
      gWalk(gLeg230([a, b, off(b, 0, 200)], x), GNOW - 150000, 300);
      TR.trackJourney();
      const first = tracked();
      TR.trackJourney();
      return { first, second: tracked(), dot: LOC.userMarker.at };
    },
    door(x?: WalkX) {
      gWalk(gLeg230([o(-110), o(-40), O], x), GNOW - 60000, 120);
      Object.assign(dest, { _map: {}, at: o(0, 76) });
      const before = snap(o(-30), 0.07);
      TR.trackJourney();
      return { before, atDoor: tracked() };
    },
    meet(x?: WalkX) {
      const st = gWalk(gLeg230([O, o(100), o(200)], x));
      return { ...walkOut(st), features: JS.stepFeatures([st]), snap: snap(o(140)) };
    },
    repeated(x?: WalkX) {
      const st = gWalk(gLeg230([O, o(50), o(50), o(100)], x));
      return { ...walkOut(st), features: JS.stepFeatures([st]) };
    },
    two(x?: WalkX) {
      gWalk(gLeg230([O, o(100)], x));
      return { aside: snap(o(110, 60)), atEnd: snap(o(100, 10)) };
    },
    parts(x?: WalkX) {
      const a = o(-150), b = o(-50), st = gWalk(gLeg230([a, b]));
      const w = [J.routed(gLeg230([a, b]))!, J.routed(gLeg230([b, o(50), o(150)], x))!];
      Object.assign(st, { lines: w.map((r) => r.coords), walks: w });
      S.tracking.geoVersion++;
      return { features: JS.stepFeatures([st]), texts: w.map(texts), snap: snap(O) };
    },
  };
  type Name = keyof typeof scenarios;
  const NO: Record<Name, WalkX> = { basic: {}, rerouted: {}, offRoute: {}, door: {}, meet: {}, repeated: {}, two: {}, parts: {} };
  async function all(fields: Record<Name, WalkX>) {
    const out: Record<string, unknown> = {};
    for (const k of Object.keys(scenarios) as Name[]) out[k] = await scenarios[k](fields[k]);
    // eslint-disable-next-line @typescript-eslint/no-explicit-any
    return JSON.parse(JSON.stringify(out, (k, v) => (k === 'facts' ? undefined : v))) as Record<Name, any>;
  }
  if (process.env.GOLDEN) {
    console.log(`{\n${Object.entries(await all(NO)).map(([k, v]) => ` ${JSON.stringify(k)}: ${JSON.stringify(v)}`).join(',\n')}\n}`);
    process.exit(0);
  }
  const BEFORE = JSON.parse(fs.readFileSync(new URL('test_walkguess_plain.json', import.meta.url), 'utf8'));
  const distKmFlat = (a: LngLat, b: LngLat) => Math.hypot((a[0] - b[0]) * 111.195 * Math.cos((a[1] * Math.PI) / 180), (a[1] - b[1]) * 111.195);

  group('Guessed walk ends, golden parity & tunnel portals');
  await testAsync('1-7: golden baseline, approxStart/End dashing, snapping, dot, doors, edge cases & zero-guess parity', async () => {
    const plain = await all(NO);
    for (const k of Object.keys(scenarios) as Name[]) {
      deepEq(JSON.parse(JSON.stringify(plain[k], (key, v) => (key === 'levels' ? undefined : v))), BEFORE[k], `golden ${k}`);
    }
    assert(plain.basic.kanteWalk && !plain.basic.asked && !plain.offRoute.second.off && !plain.offRoute.second.d && plain.door.atDoor.arrived, 'base');
    deepEq(gLines(plain.basic.features), [['solid', 6]]);
    const o2 = await scenarios.basic({ approxStart: 1, approxEnd: 4 }), p2 = plain.basic, t2 = texts(o2.walk), d2 = o2.walk!.dirs as Dir[];
    deepEq(gLines(o2.features), [['dashed', 2], ['solid', 4], ['dashed', 2]]);
    deepEq(o2.features.filter((f: Feat) => f.properties.approx).map((f: Feat) => f.geometry.coordinates), [GG.slice(0, 2), GG.slice(4)]);
    assert(t2.length === 4 && GUESS.test(t2[0]) && GUESS.test(t2[3]) && d2[1].text === 'Head north, then 60 m along Kramgasse', 'guess texts');
    deepEq([t2.slice(1, 3), d2[0].coords, d2[3].coords, d2[1].coords[0], d2[2].coords.at(-1)], [texts(p2.walk), GG.slice(0, 2), GG.slice(4), GG[1], GG[4]]);
    assert(o2.snaps[0].walked === 0 && o2.snaps[0].kmIn === p2.snaps[0].kmIn && o2.snaps[0].d === p2.snaps[0].d && p2.snaps[0].kmIn > 0, 'snap start');
    deepEq([o2.snaps[1], o2.snaps[3]], [p2.snaps[1], p2.snaps[3]]);
    const s2 = o2.snaps[2], ps2 = p2.snaps[2];
    assert(s2.d === ps2.d && s2.kmIn === ps2.kmIn && s2.walked === o2.snaps[3].kmIn && s2.walked! < ps2.kmIn, 'snap end');
    assert(o2.kanteWalk && !o2.asked && o2.walk!.net && o2.walk!.approxTo === 1 && o2.walk!.approxFrom === 4 && !o2.walk!.approx, 'approx flags');
    const p3 = plain.rerouted, o3 = await scenarios.rerouted({ approxStart: 1, approxEnd: 4 }), t3 = texts(o3.walk);
    assert(p3.asked === 1 && p3.walkS === 240 && o3.asked === 1 && o3.walkS === 240 && o3.min === p3.min && o3.kanteWalk, 'rerouted time');
    deepEq([gLines(p3.features), gLines(o3.features)], [[['solid', 6]], [['dashed', 2], ['solid', 4], ['dashed', 2]]]);
    assert(t3.length === 4 && GUESS.test(t3[0]) && GUESS.test(t3[3]) && o3.snap.walked === 0 && o3.snap.kmIn === p3.snap.kmIn, 'rerouted guesses');
    const o4 = scenarios.offRoute({ approxStart: 1 }), o5 = scenarios.door({ approxEnd: 1 });
    assert(!o4.second!.off && !o4.second!.d && !o4.first!.d && !o4.second!.walked && near(o4.second!.kmIn, 0.11, 0.001) === undefined, 'on dashed start');
    deepEq(o4.dot, O);
    assert(distKmFlat(plain.offRoute.dot as LngLat, O) < 0.001 && plain.offRoute.second.kmIn > 0.1, 'plain dot');
    near(o5.before.walked!, 0.07, 0.001);
    assert(o5.atDoor!.arrived && o5.before.kmIn === plain.door.before.kmIn && o5.before.d === plain.door.before.d, 'door');
    const m6 = scenarios.meet({ approxStart: 1, approxEnd: 1 }), t6 = scenarios.two({ approxStart: 1 }), o7 = scenarios.parts({ approxStart: 1 });
    deepEq(gLines(m6.features), [['dashed', 3]]);
    assert(m6.walk!.approx && texts(m6.walk).length === 1 && GUESS.test(texts(m6.walk)[0]) && !m6.snap.walked && m6.snap.kmIn === plain.meet.snap.kmIn, 'meet');
    deepEq(gLines(scenarios.repeated({ approxStart: 1, approxEnd: 2 }).features), [['dashed', 4]]);
    assert(t6.aside.walked === 0 && t6.atEnd.walked === t6.atEnd.kmIn, 'two');
    const { walked: _w, ...atEnd6 } = t6.atEnd;
    deepEq([{ ...t6.aside, walked: undefined }, atEnd6], [{ ...plain.two.aside, walked: undefined }, plain.two.atEnd]);
    deepEq(gLines(o7.features), [['solid', 2], ['dashed', 2], ['solid', 2]]);
    near(o7.snap.walked!, 0.1, 0.001);
    assert(GUESS.test(o7.texts[1][0]) && !o7.texts[0].some((x) => GUESS.test(x)), 'parts texts');
    assert(o7.snap.kmIn === plain.parts.snap.kmIn && plain.parts.snap.kmIn > 0.14, 'parts snap');
    const z = (last: number) => ({ approxStart: 0, approxEnd: last });
    deepEq(await all({ basic: z(5), rerouted: z(5), offRoute: z(2), door: z(2), meet: z(2), repeated: z(3), two: z(1), parts: z(2) }), plain);
  });

  test('8-11: lift between guesses, mezzanine/underpass/arcade, rail portals & bounded snap reach', () => {
    const B = o(40), g8 = [O, B, [B[0], B[1]] as LngLat, off(B, 0, 40)];
    const lvl = (fs: Feat[]) => fs.filter((f) => f.properties.kind === 'lvl').map((f) => f.geometry.coordinates);
    const mkLift = (x: WalkX) => gLeg230(g8, { levels: [0, 0, 2, 2], lifts: 1, ...x }, [
      { kind: WalkStepKind.DEPART, text: 'Head east', distM: 40, durS: 30, from: 0, to: 1 },
      { kind: WalkStepKind.LIFT, text: 'Take the lift up to level 2', distM: 0, durS: 60, from: 1, to: 2, level: 0, toLevel: 2 },
      { kind: WalkStepKind.WALK, text: 'Head north', distM: 40, durS: 30, from: 2, to: 3, level: 2 },
    ]);
    const stP = gWalk(mkLift({})), stO = gWalk(mkLift({ approxStart: 1, approxEnd: 2 })), tO = texts(stO.walks![0]), fsO = JS.stepFeatures([stO]) as Feat[];
    deepEq([texts(stP.walks![0]), lvl(JS.stepFeatures([stP]))], [['Head east', 'Take the lift up to level 2', 'Head north'], [B]]);
    assert(tO.length === 3 && GUESS.test(tO[0]) && tO[1] === 'Take the lift up to level 2' && GUESS.test(tO[2]) && !stO.walks![0].approx, 'lift');
    assert(stO.kanteWalk, 'lift kanteWalk');
    deepEq([stO.floors, lvl(fsO)], [[{ at: B, from: 0, to: 2, connector: 'lift' }], [B]]);
    deepEq(gLines(fsO).filter(([k]) => k === 'dashed'), [['dashed', 2], ['dashed', 2]]);
    const flat = gWalk(gLeg230(g8, { approxStart: 1, approxEnd: 2 }));
    assert(!!flat.walks![0].approx && texts(flat.walks![0]).length === 1, 'flat same-point guess');
    const g9 = Array.from({ length: 9 }, (_, i) => o(10 * i));
    const st9: StepInit = { kind: WalkStepKind.ESCALATOR_DOWN, text: 'Down', from: 1, to: 3, level: 0, toLevel: -0.5, distM: 20, durS: 20 };
    const mezLeg = gLeg230(g9, { levels: [0, 0, 0, -0.5, -0.5, -0.5, -0.5, 0, 0], covered: [{ kind: CoverKind.ARCADE, from: 0, to: 1 }] }, [
      st9, { ...st9, kind: WalkStepKind.RAMP_UP, text: 'Up', from: 5, to: 7, level: -0.5, toLevel: 0 },
    ]);
    const fs9 = JS.stepFeatures([gWalk(mezLeg)]) as Feat[], of9 = (k: string) => fs9.filter((f) => f.properties.kind === k);
    const coordsOf = (xs: Feat[]) => xs.map((f) => f.geometry.coordinates);
    deepEq(
      [coordsOf(of9('wcov')), coordsOf(of9('walk').filter((f) => f.properties.under)), coordsOf(of9('portal'))],
      [[g9.slice(0, 2)], [g9.slice(1, 8)], [g9[1], g9[7]]],
    );
    const bands = of9('depth').map((f) => f.properties.band!);
    assert(bands.length > 2 && bands[0] < Math.max(...bands) && bands.at(-1)! < Math.max(...bands), 'depth shading');
    deepEq(of9('lvl').map((f) => f.properties.img), ['lv|d|-0.5|escalator', 'lv|u|0|ramp']);
    const up = JS.stepFeatures([gWalk(gLeg230(g9, { covered: [{ kind: CoverKind.UNDERPASS, from: 1, to: 4 }] }))]) as Feat[];
    assert(up.some((f) => f.properties.under) && !up.some((f) => f.properties.band), 'underpass without floor');
    const g10 = Array.from({ length: 5 }, (_, i) => o(100 * i)), rails = new DrawnLines();
    const tracks = [
      { cls: 'rail', tunnel: false, bridge: false, oneway: false, pts: [g10[0], off(g10[1], 0.15, 0)] },
      { cls: 'rail', tunnel: true, bridge: false, oneway: false, pts: g10.slice(1, 3) },
      { cls: 'rail', tunnel: false, bridge: false, oneway: false, pts: g10.slice(3) },
    ];
    rails.add('tile', tracks);
    const portals = railPortals(tracks), parts = rideTunnelParts(g10, rails, [7, 46, 8, 48], portals);
    deepEq([portals, parts.map((p) => p.under), parts.map((p) => p.portal)], [[g10[1]], [false, true, false], [false, true, false]]);
    assert(parts.every((p, i) => !i || JSON.stringify(parts[i - 1].coords.at(-1)) === JSON.stringify(p.coords[0])), 'joined boundaries');
    const st11 = gWalk(legG({ approxStart: 1 }));
    S.journey.steps = [{ type: 'ride', path: [off(GG[0], -1000, 0), off(GG[0], -1000, 100)], t0: null }, st11];
    S.tracking.geoVersion++;
    const s11 = TR.snapToTrip(off(GG[0], 20, 2), 0, Date.now(), { lo: 0, hi: TR.tripLayout().km0[1] }) as Track;
    assert(s11.i === 1 && s11.kmIn === 0 && s11.walkedKmIn === 0, 'bounded snap on guessed start');
  });
}

s3PlanVal = null;
follow = () => TR.trackJourney();
clock += 3600 * 1000;

// --- Part A: Walk rerouting (16 scenarios) ---
group('Walk rerouting (src/app/walk-reroute.ts)');
await testAsync('1-16: noise, parallel street, approxStart, down/cooldown, stale, change, coarse GPS, missed & replan', async () => {
  useRunOrWait = true;
  const Q = at(300, 0), R0 = at(300, -500), PIN = at(300, -520), qQ = quay('q', Q, 'Bern, Zytglogge'), qR = quay('r', R0, 'Bern, Kornhausplatz');
  let NOW = Math.floor(clock / 1000) + 3600, DEP = 0;
  const engineWalk = (req: WalkReq, more?: WalkX): Walk => {
    const from = ll(req.from!.pos as Coord), to = ll(req.to!.pos as Coord), [fe] = en(from), [te, tn] = en(to);
    const g: LngLat[] = [from, at(Math.max(fe, 60), 60), at(te, 60), to];
    if (tn === 60) g.pop();
    return walkOf(WalkKind.DIRECT, g, point(from), point(to), Math.floor(Date.now() / 1000), Math.round((G.lengthKm(g) * 1000) / 1.3), more);
  };
  const show = async (ans: (req: WalkReq) => Promise<Walk> = async (req) => engineWalk(req)) => {
    NOW = Math.max(NOW, Math.floor(clock / 1000)) + 3600;
    DEP = NOW + 600;
    await showJ([
      walkLeg(WalkKind.ACCESS, [at(0, 0), at(100, 0), at(200, 0), Q], point(at(0, 0)), point(Q, qQ), NOW, 230),
      ride('10', qQ, DEP, qR, DEP + 300), walkLeg(WalkKind.EGRESS, [R0, PIN], point(R0, qR), point(PIN), DEP + 300, 20),
    ], PIN, 'Kunsthaus', 250, 320);
    asked.length = 0;
    walkAnswer = ans;
  };
  const pendWalk = async () => {
    const d = defer<Walk>();
    await show(() => d.p);
    return d;
  };
  const fix = async (e: number, n: number, when: number, accuracy = 10) => {
    gpsAt(at(e, n), when, accuracy);
    await imm();
    const t = S.tracking.track!, line = LL.liveParts(Date.now());
    return { i: t.i, off: t.off, live: line ? line.parts.join('') : '', done: doneLen(0) };
  };
  type Shown = Awaited<ReturnType<typeof fix>>;
  const runN = async (n: number, fn: (k: number) => Promise<Shown>) => {
    const out: Shown[] = [];
    for (let k = 0; k < n; k++) out.push(await fn(k));
    return out;
  };
  const noOff = (xs: Shown[]) => xs.every((f) => !f.live.startsWith('Off the route')), isOff = (f: Shown) => f.live.startsWith('Off the route');
  const walkOff = async (t0: number, upTo: number) => {
    const out = await runN(10, (k) => fix(Math.min(k * 6.5, 60), 0, t0 + (k * 6.5) / 1.3));
    const stepsN = Math.floor((upTo + 0.01) / 1.3), tBase = t0 + 60 / 1.3;
    out.push(...await runN(stepsN, (k) => fix(60, 1.3 * (k + 1), tBase + k + 1)));
    return { out, t: tBase + stepsN };
  };
  const step0 = () => S.journey.steps[0];

  await show(); // 1: GPS noise
  const sh1 = await runN(16, (k) => fix(k * 6.5, 0, NOW + (k * 6.5) / 1.3));
  let t = NOW + 100 / 1.3;
  sh1.push(await fix(105, 40, ++t), await fix(106, 1, ++t), await fix(110, 50, ++t), await fix(111, 52, ++t));
  sh1.push(...await runN(22, (k) => fix(112 + k * 1.3, 0, ++t)));
  assert(!asked.length && sh1.every((f) => !f.off) && noOff(sh1), '1 noise');

  await show(); // 2: parallel street reroute
  course = 3;
  const w2 = await walkOff(NOW, 50);
  course = null;
  const req2 = asked[0]?.req, [fe2, fn2] = en(ll(req2.from!.pos as Coord));
  assert(
    asked.length === 1 && req2.from!.heading === 3 && Math.abs(fe2 - 60) < 1 && fn2 > 32 && fn2 < 46
      && req2.to!.quay === 'q' && req2.time === Math.floor(asked[0].at / 1000) && req2.limitS! > 0 && w2.out.every((f) => !f.off) && noOff(w2.out),
    '2 request',
  );
  near(en(step0().lines[0][0])[1], fn2, 0.5);
  near(w2.out.at(-1)!.done, 110, 3);
  assert(!!step0().walked && step0().lines.length === 1, '2 walked');
  const along = [await fix(60, 60, w2.t + 8), await fix(150, 60, w2.t + 80), await fix(250, 60, w2.t + 156)];
  near(step0().reroute.eta, clock + (110 / 1.3) * 1000, 1500);
  assert(
    along.every((f) => !f.off && !f.i) && along[1].live.startsWith('210 m to') && along[2].live.startsWith('110 m to')
      && asked.length === 1 && along[2].done >= 297 && step0().t1 === step0().reroute.eta,
    '2 along',
  );

  await show(async (req) => engineWalk(req, { approxStart: 1 })); // 3: guessed start rejected
  const bef3 = step0().lines, w3 = await walkOff(NOW, 56), last3 = w3.out.at(-1)!;
  assert(asked.length === 1 && step0().lines === bef3 && !step0().walked && asked[0].req.from!.heading == null && last3.off && isOff(last3), '3');

  await show(() => Promise.reject(Object.assign(new Error('down'), { reason: 'down' }))); // 4: engine down retry after 30s
  const bef4 = step0().lines, w4 = await walkOff(NOW, 56);
  assert(asked.length === 1 && step0().lines === bef4 && isOff(w4.out.at(-1)!), '4 down');
  await runN(40, (k) => fix(60 + k * 1.3, 58, w4.t + k + 1));
  assert(asked.length === 2 && asked[1].at - asked[0].at >= 30000 && asked[1].at - asked[0].at <= 32000, '4 retry 30s');

  await show(); // 5: 10s cooldown after reroute
  const w5 = await walkOff(NOW, 50);
  await runN(25, (k) => fix(60 - (k + 1) * 2, 50, w5.t + k + 1));
  assert(asked.length >= 2 && asked[1].at - asked[0].at >= 10000, '5 cooldown');

  const d6 = await pendWalk(), bef6 = step0().lines, w6 = await walkOff(NOW, 50); // 6: stale answers dropped (walkRev / boarded)
  step0().walkRev = (step0().walkRev || 0) + 1;
  d6.res(engineWalk(asked[0].req));
  await imm();
  assert(step0().lines === bef6 && !step0().walked, '6a walkRev');
  walkAnswer = async (r) => engineWalk(r);
  const lat6 = await runN(6, (k) => fix(60, 50 + 1.3 * (k + 1), w6.t + k + 1));
  assert(asked.length === 2 && !!step0().walked && noOff(lat6), '6a re-asked');
  const d6b = await pendWalk();
  await runN(21, (k) => fix(k * 13, 0, NOW + (k * 13) / 1.3));
  await runN(38, (k) => fix(260, 1.3 * (k + 1), NOW + 201 + k));
  const req6b = asked[0]?.req, bef6b = step0().lines;
  clock = DEP * 1000;
  await runN(4, (k) => fix(300, -20 - k * 40, DEP + 10 + 3 * k));
  if (req6b) d6b.res(engineWalk(req6b));
  await imm();
  assert(!!req6b && S.tracking.track!.i === 1 && step0().lines === bef6b, '6b boarded');

  NOW = Math.max(NOW, Math.floor(clock / 1000)) + 3600; // 7: change rerouted, delay & platform move
  const I = at(0, 0), Jp = at(300, 0), qI = quay('i', I, 'Bern, Rathaus'), qJ = quay('j', Jp, 'Bern, Theaterplatz'), arr7 = NOW + 300, dep7 = arr7 + 600;
  await showJ([
    ride('a', qQ, NOW, qI, arr7), walkLeg(WalkKind.TRANSFER, [I, at(100, 0), at(200, 0), Jp], point(I, qI), point(Jp, qJ), arr7, 230),
    ride('b', qJ, dep7, qR, dep7 + 300),
  ], R0, 'Kornhausplatz', 230, 300, 'j3');
  asked.length = 0;
  walkAnswer = async (req) => engineWalk(req);
  const ch = S.journey.steps[1];
  eq(ch.type, 'change');
  await fix(0, 0, arr7 + 5);
  let t7 = arr7 + 5;
  await runN(9, (k) => fix((k + 1) * 6.5, 0, t7 += 5));
  await runN(38, (k) => fix(60, 1.3 * (k + 1), ++t7));
  const sp7 = JS.spareOf(ch).s, exp7 = dep7 - clock / 1000 - engineWalk(asked[0].req).durationS;
  assert(asked.length === 1 && !!ch.walked && Math.abs(sp7 - exp7) < 15, '7 rerouted');
  const walkedBef = JSON.stringify(ch.walked), start7 = ch.lines[0][0], nextCall = S.journey.steps[2].s.from as StopCall;
  nextCall.dep = (nextCall.aimedDep ?? nextCall.dep!) + 120;
  R.refineWalks(S.journey.req, true);
  await imm();
  assert(asked.length === 1 && Math.abs(JS.spareOf(ch).s - (sp7 + 120)) < 2, '7 delay keeps walk');
  const J2 = at(300, 40);
  nextCall.quay = Object.assign(clone(QuaySchema, nextCall.quay!), { id: 'j2', sloid: 'j2', pos: coord(J2) });
  J.requay(S.journey.steps, () => {
    JS.syncEnds(S.journey.steps);
    R.refineWalks(S.journey.req, true);
  });
  await imm();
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
  await imm();
  assert(S.tracking.track!.i === 2 && ch.reroute.eta === eta7, '7 boarded preserves eta');

  await show(); // 8-11: sparse off-route, persistent off-route, return before answer, sub-threshold, walk-only
  await runN(10, (k) => fix(k * 6.5, 0, NOW + (k * 6.5) / 1.3));
  const sp8 = await runN(4, (k) => fix(60 + 15 * k, 60, NOW + 60 / 1.3 + 12 * (k + 1)));
  assert(!asked.length && sp8.slice(2).every(isOff), '8a sparse');
  await show(async (req) => engineWalk(req, { approxStart: 1 }));
  const w8b = await walkOff(NOW, 56), lat8 = await runN(45, (k) => fix(60 + k * 1.3, 58, w8b.t + k + 1));
  assert(asked.length >= 2 && lat8.every(isOff), '8b stays off');
  const d9 = await pendWalk(), bef9 = step0().lines, w9 = await walkOff(NOW, 46), req9 = asked[0]?.req;
  await fix(60, 20, w9.t + 15);
  await fix(64, 5, w9.t + 26);
  if (req9) d9.res(engineWalk(req9));
  await imm();
  assert(!!req9 && step0().lines === bef9 && !step0().walked, '9 back on way');
  await show();
  await runN(10, (k) => fix(k * 6.5, 0, NOW + (k * 6.5) / 1.3));
  const t10 = NOW + 60 / 1.3;
  const sh10 = [await fix(60, 38, t10 + 10), await fix(60, 46, t10 + 11), await fix(60, 46.5, t10 + 12), await fix(60, 47, t10 + 13)];
  assert(asked.length === 1 && noOff(sh10), '10 threshold');
  NOW = Math.max(NOW, Math.floor(clock / 1000)) + 3600;
  const END = at(300, 0);
  await showWalkOnly(NOW, 230, [at(0, 0), at(100, 0), at(200, 0), END], END, 'Kunsthaus');
  asked.length = 0;
  walkAnswer = async (req) => engineWalk(req);
  const w11 = await walkOff(NOW, 50), arr11 = S.journey.steps.at(-1)!;
  const left11 = G.lengthKm(step0().lines[0]) * 1000 - (50 - en(step0().lines[0][0])[1]);
  near(step0().reroute.eta, clock + (left11 / 1.3) * 1000, 2000);
  assert(asked.length === 1 && !!step0().walked && arr11.type === 'arrive' && arr11.time === step0().reroute.eta, '11 walkOnly');
  const on11 = await fix(150, 60, w11.t + 100);
  assert(on11.live.startsWith('210 m to Kunsthaus') && Math.abs(arr11.time - (clock + (210 / 1.3) * 1000)) < 2000, '11 along');

  let seed = 3; // 12-14: coarse GPS (45m & 80m)
  const wob = () => ((seed = (seed * 16807) % 2147483647) / 2147483647 - 0.5) * 30;
  const coarse = (e: number, n: number, when: number, acc: number) => fix(e + wob(), n + wob(), when, acc);
  const coarseBox = async (acc: number) => {
    await show();
    let tc = NOW;
    return [
      ...await runN(47, (k) => coarse(k * 1.3, 0, ++tc, acc)),
      ...await runN(47, (k) => coarse(60, k * 1.3, ++tc, acc)),
      ...await runN(62, (k) => coarse(60 + k * 1.3, 60, ++tc, acc)),
    ];
  };
  const sh12 = await coarseBox(45);
  assert(asked.length === 1 && en(ll(asked[0].req.from!.pos as Coord))[1] > 35 && noOff(sh12), '12 coarse 45m');
  await show();
  const sh13 = await runN(154, (k) => coarse(k * 1.3, k > 50 && k < 75 ? 50 * Math.sin(((k - 50) / 25) * Math.PI) : 0, NOW + k + 1, 45));
  assert(!asked.length && noOff(sh13), '13 canyon drift');
  assert(!asked.length && noOff(await coarseBox(80)), '14 coarse 80m');

  await show(); // 15: missed bus rules
  busTrip = null;
  const wait15 = await fix(300, 3, DEP + 270);
  assert(!wait15.live.startsWith('Missed') && wait15.live.includes('no departure reported yet'), '15a waiting');
  busTrip = { liveInfo: { state: LiveState.PREDICTED } };
  const fc15 = await fix(300, 2, DEP + 360);
  busTrip = null;
  const tt15 = await fix(300, 3, DEP + 900);
  assert(!fc15.live.startsWith('Missed') && !tt15.live.startsWith('Missed') && tt15.live.includes('no departure reported yet'), '15b late waiting');
  await show();
  busTrip = { liveInfo: { state: LiveState.OBSERVED, observedSeq: 1, observedKind: ObservedKind.DEP } };
  const gone15 = await fix(300, 3, DEP + 100);
  assert(gone15.live.startsWith('Missed') && gone15.live.includes('It left at'), '15c observed');
  for (const [trip, okDt, missDt, tag] of [[{ liveInfo: { state: LiveState.PREDICTED } }, 120, 250, '15d'], [null, 420, 485, '15e']] as const) {
    await show();
    busTrip = trip;
    assert(!(await fix(150, 0, DEP + okDt)).live.startsWith('Missed') && (await fix(152, 0, DEP + missDt)).live.startsWith('Missed'), tag);
  }

  await show(); // 16: replan with picked start
  const BERN = { title: 'Bern', lngLat: at(-2000, 0) };
  S.journey.dest = { title: 'Kunsthaus', lngLat: PIN };
  S.searchState.tripStart = BERN;
  replans.length = 0;
  gpsAt(at(0, 900), NOW);
  await imm();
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
  let NOW = Math.ceil(clock / 1000) + 3600, DEP = 0, ARR = 0, day = 0;
  const bumpNow = (add = 0) => (NOW = Math.max(NOW, Math.ceil(clock / 1000)) + add);
  const Q = at(220, 0), I = at(210, 2), R0 = at(-180, 2), D = at(-180, 102), PIN = at(-180, 132);
  const qQ = quay('q', Q, 'Bern, Zytglogge'), qI = quay('i', I, 'Bern, Rathaus'), qR = quay('r', R0, 'Bern, Kornhausplatz');
  const access = (x: WalkX) => walkLeg(WalkKind.ACCESS, [at(0, 0), at(35, 0), at(70, 0), Q], point(at(0, 0)), point(Q, qQ), NOW, 240, x);
  const egress = (x: WalkX) =>
    walkLeg(WalkKind.EGRESS, [R0, at(-180, 60), D], point(R0, qR), point(PIN), ARR, 120, { ...x, door: { pos: coord(D), kind: DoorKind.MAIN } });
  const bus = () => ride('10', qQ, DEP, qR, ARR, LiveState.TIMETABLE, [{ seq: 2, quay: qI, arr: DEP + 20, dep: DEP + 20 } as StopCall]);
  const show = async (guessed: boolean, accessX?: WalkX) => {
    NOW += 3600;
    DEP = NOW + 270;
    ARR = DEP + 300;
    await showJ([access(accessX || (guessed ? { approxEnd: 2 } : {})), bus(), egress(guessed ? { approxEnd: 1 } : {})], PIN, 'Kunsthaus', 360, 320);
  };
  const fixAt = (p: LngLat, when: number, accuracy = 10) => {
    gpsAt(p, when, accuracy);
    const t = S.tracking.track!, line = LL.liveParts(Date.now());
    return {
      i: t.i, km: t.km, arrived: !!t.arrived, off: t.off, live: line ? line.parts.join('') : '',
      bar: (TR.progressTime().t - NOW * 1000) / 1000, walked: doneLen(t.i),
    };
  };
  const fix = (e: number, n: number, when: number) => fixAt(at(e, n), when);
  const steps = () => S.journey.steps.map((s: { type: string }) => s.type).join(' ');
  const walkToStop = (wait = true) => [20, 50, 100, 150, 180, ...(wait ? [220] : [])].map((x) => fix(x, 0, NOW + (x / 220) * 240 + (x === 220 ? 20 : 0)));

  await show(true);
  eq(steps(), 'walk ride walk arrive');
  const boarding = async (guessed: boolean) => { // 1 & 6: boarding from guessed tail & walked clamping
    await show(guessed);
    return { walking: walkToStop(false), riding: [62, 87, 112, 137, 162].map((m, k) => fix(220 - m, 2, DEP + 15 + 5 * k)) };
  };
  const pB = await boarding(false), gB = await boarding(true), tail = gB.walking.slice(2, 5), pTail = pB.walking.slice(2, 5);
  near(gB.walking[4].km, 0.18, 0.002);
  assert(pB.riding[0].i === 1 && gB.riding[0].i === 1 && gB.riding.every((f, k) => f.live === pB.riding[k].live && f.i === pB.riding[k].i), 'boarding');
  assert(
    tail.every((f, k) => f.live === pTail[k].live && f.bar === pTail[k].bar) && tail[0].live.startsWith('120 m to') && tail[1].live.startsWith('70 m to')
      && tail[2].live.startsWith('40 m to') && tail[0].bar < tail[1].bar && tail[1].bar < tail[2].bar,
    'guessed tail live',
  );
  assert(tail.every((f) => f.walked === 70) && pTail[2].walked >= 180, 'guessed tail walked');
  const arriving = async (guessed: boolean) => { // 5: arriving at door & passing dest on bus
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
    gA.door.arrived && gA.door.live === 'You have arrived' && gA.inside.every((f) => f.arrived && f.live === 'You have arrived' && !f.off)
      && pA.inside.every((f) => f.arrived && f.live === 'You have arrived') && gA.walk.every((f) => !f.arrived) && gA.walk[2].live === '30 m to Kunsthaus',
    'arrived inside',
  );
  await show(true);
  walkToStop();
  fix(158, 2, DEP + 15);
  dest.at = at(0, 12);
  const passing = fix(0, 2, DEP + 60);
  assert(!passing.arrived && passing.i === 1 && /get off/i.test(passing.live), 'passing on bus');

  const nineAm = () => { // 7-10: stray arrival fix, gap retention, approx walks & blue dot, live header spare seconds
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
    const t0 = await walkToRathaus(guessed), at908 = t0 + 480, a = fixAt([7.450753, 46.9480774], at908, 8);
    fixAt([7.4519996, 46.9493026], at908 + 5, 8);
    const c = fixAt([7.450753, 46.9480774], at908 + 10, 8);
    assert(a.live === '90 m to Bern Rathaus' && c.live === '90 m to Bern Rathaus' && !c.arrived, 'stray near end');
  }
  const tB = await walkToRathaus(false), beyond: LngLat = [RATHAUS[0] + 129 / (111195 * Math.cos((RATHAUS[1] * Math.PI) / 180)), RATHAUS[1]];
  fixAt(before(BEND, RATHAUS, 82), tB + 700);
  const bB = fixAt(beyond, tB + 705, 120), cB = fixAt(before(BEND, RATHAUS, 82), tB + 710);
  assert(!bB.off && cB.live === '80 m to Bern Rathaus', 'beyond end coarse');
  NOW = nineAm();
  DEP = NOW + 60;
  ARR = DEP + 300;
  const P12 = at(-180, 14);
  await showJ([bus(), walkLeg(WalkKind.EGRESS, [R0, P12], point(R0, qR), point(P12), ARR, 20, {})], P12, 'Kunsthaus', 20, 12, 'j2');
  const onBus12 = fix(-170, 2, ARR - 5), there12 = fix(-180, 14, ARR + 25);
  assert(steps() === 'ride walk arrive' && !onBus12.i && !onBus12.arrived && /get off/i.test(onBus12.live), 'short egress bus');
  assert(there12.arrived && there12.live === 'You have arrived', 'short egress arrive');
  const tG = await walkToRathaus(true), endG = fixAt(RATHAUS, tG + 800);
  clock += 100000;
  TR.trackJourney();
  const backG = fixAt(before(BEND, RATHAUS, 54), tG + 920);
  assert(endG.arrived && backG.arrived && backG.live === 'You have arrived', 'arrived persists across gap');
  const tG2 = await walkToRathaus(true), agG = fixAt(before(BEND, RATHAUS, 54), tG2 + 700);
  assert(!agG.arrived && agG.live === '50 m to Bern Rathaus', 'new trip not arrived');
  const tAp = nineAm(), B300 = at(300, 0);
  await showWalkOnly(tAp, 300, [O, B300], B300, 'Kunsthaus', {
    approximate: true, steps: [{ kind: WalkStepKind.WALK, text: 'Walk about 390 m to Kunsthaus', distM: 50, durS: 40, from: 0, to: 1 }],
  });
  const fAp = fix(130, 2, tAp + 130);
  assert(!fAp.walked && fAp.live === '170 m to Kunsthaus', 'all-approx not walked');
  const dotNear = (e: number, n: number) => G.lengthKm([LOC.userMarker.at!, at(e, n)]) < 0.0005;
  NOW = nineAm() - 3600;
  await show(false);
  const stSp = S.journey.steps[0], l1: LngLat[] = [at(0, 0), at(35, 0), at(70, 0)], l2: LngLat[] = [at(70, 0), Q];
  Object.assign(stSp, { lines: [l1, l2], walks: [{ ...stSp.walks[0], coords: l1 }, { coords: l2, steps: null, dist: null, approx: true }] });
  S.tracking.geoVersion++;
  fix(20, 0, NOW + 20);
  assert(fix(150, 3, NOW + 160).walked === 70 && dotNear(150, 3), 'dot off approx part');
  NOW = nineAm() - 3600;
  await show(true);
  [20, 50, 100, 150].forEach((x) => fix(x, 0, NOW + (x / 220) * 240));
  assert(fix(200, 3, NOW + 200).walked === 200 && dotNear(200, 3), 'dot off guessed tail');
  NOW = nineAm() - 3600;
  await show(false, { approxStart: 1 });
  fix(-3, 0, NOW + 1);
  assert(dotNear(-3, 0), 'dot off guessed start');
  NOW = nineAm();
  const qJ = quay('j', at(210, 150), 'Bern, Theaterplatz'), arr10 = NOW + 600, dep10 = arr10 + 165;
  await showJ([
    ride('10', qQ, NOW, qI, arr10), walkLeg(WalkKind.TRANSFER, [I, at(210, 75), at(210, 150)], point(I, qI), point(at(210, 150), qJ), arr10, 155, {}),
    ride('12', qJ, dep10, qR, dep10 + 300),
  ], R0, 'Kornhausplatz', 155, 150, 'j3');
  clock = (NOW + 60) * 1000;
  const head10 = LL.liveParts(Date.now())?.parts.join('') ?? '', ch10 = S.journey.steps.find((x: { type: string }) => x.type === 'change')!;
  assert(JS.spareOf(ch10).text === '10 s to spare' && !head10.startsWith('Not enough time'), 'header matches card');

  const recorded = JSON.parse(fs.readFileSync(new URL('test_walktrack_zytglogge.json', import.meta.url), 'utf8')) as JsonValue; // 11: Zytglogge tram
  const ADDR: LngLat = [7.44718246, 46.94711594], NINE = 1795507200, TRAM: LngLat = [7.44590209, 46.94747353];
  const runZ = async () => {
    const shift = nineAm() - NINE;
    const moved = (v: unknown): unknown => (Array.isArray(v) ? v.map(moved) : v && typeof v === 'object'
      ? Object.fromEntries(Object.entries(v).map(([k, x]) => [k, (k === 'dep' || k === 'arr') && typeof x === 'number' ? x + shift : moved(x)])) : v);
    await showPlan({ journeys: fromJson(PlanResponseSchema, moved(recorded) as JsonValue).journeys }, ADDR, 'Kramgasse');
    return (h: number, m: number, s = 0) => NINE + shift + (h - 9) * 3600 + m * 60 + s;
  };
  let hm = await runZ();
  eq(steps(), 'walk ride walk arrive');
  const onT = fixAt(TRAM, hm(9, 25, 30), 8), thZ = [fixAt(ADDR, hm(9, 27, 25), 8), fixAt(ADDR, hm(9, 27, 40), 8)];
  assert(/^T 7.*get off/i.test(onT.live) && thZ.every((f) => f.arrived && f.live === 'You have arrived'), 'Zytglogge arrived');
  hm = await runZ();
  fixAt(TRAM, hm(9, 24, 0), 8);
  const passZ = fixAt(ADDR, hm(9, 24, 50), 8);
  assert(!passZ.arrived && /^T 7.*get off/i.test(passZ.live), 'Zytglogge passing');
  hm = await runZ();
  fixAt(TRAM, hm(9, 25, 0), 8);
  const earlyZ = fixAt(ADDR, hm(9, 25, 45), 8);
  assert(earlyZ.arrived && earlyZ.live === 'You have arrived', 'Zytglogge early');

  const A = at(0, -400), B = at(600, -370), C = at(0, -340); // Loop line, coarse 60m, tunnel bar, filtered-fix arrival, 500m GPS
  const qA = quay('a', A, 'Loop, A'), qB = quay('b', B, 'Loop, B'), qC = quay('c', C, 'Loop, C');
  let depL = bumpNow(3600) + 60;
  const startLoop = async () => {
    depL += 3600;
    await showJ([ride('31', qA, depL, qC, depL + 240, LiveState.TIMETABLE, [{ seq: 2, quay: qB, arr: depL + 120, dep: depL + 120 } as StopCall], {
      geometry: pathOf([A, B, C]), path: pathOf([A, at(600, -400), B, at(600, -340), C]), pathAt: [0, 2, 4],
    })], C, 'Loop, C', 0, 0, 'loop');
  };
  const km = (e: number, n: number, w: number) => fixAt(at(e, n), w).km;
  await startLoop();
  eq(S.journey.steps.find((s: { type: string }) => s.type === 'ride').path.length, 7);
  const seg1 = [km(0, -400, depL), km(100, -400, depL + 10), km(200, -400, depL + 20)];
  assert(seg1.every((k, n) => Math.abs(k - n * 0.1) < 0.01) && km(300, -345, depL + 30) < 0.4, 'loop stray');
  near(km(400, -400, depL + 40), 0.4, 0.01);
  assert([km(600, -360, depL + 120), km(450, -340, depL + 140), km(300, -345, depL + 160)].every((k, n) => k > 0.6 + n * 0.1), 'loop return');
  await startLoop();
  km(100, -400, depL + 10);
  const farL = km(590, -390, depL + 12), agL = fixAt(at(590, -390), depL + 12);
  assert(farL < 0.3 && agL.km <= farL + 0.001 && !agL.off, 'loop straight stray');
  await startLoop();
  assert(km(300, -345, depL + 60) > 0.9 && [km(350, -400, depL + 65), km(400, -400, depL + 70), km(450, -400, depL + 75)][2] < 0.5, 'loop regain');
  await startLoop();
  km(100, -400, depL + 10);
  const lostL = [km(500, -340, depL + 15), km(450, -340, depL + 17), km(400, -340, depL + 19)];
  assert(lostL[0] < 0.6 && lostL[1] < 0.6 && lostL[2] > 0.8, 'loop 3-fix switch');
  bumpNow();
  await show(false);
  for (const x of [0, 20, 40]) fixAt(at(x, 0), NOW + x, 60);
  const off60 = Array.from({ length: 12 }, (_, k) => fixAt(at(40, 250), NOW + 42 + 2 * k, 60)), fOff = off60.findIndex((f) => f.off);
  assert(fOff >= 3 && off60[fOff].live.startsWith('Off the route'), 'coarse 60m off');
  assert(fixAt(at(45, 0), NOW + 66, 60).off && fixAt(at(50, 0), NOW + 68, 60).off && !fixAt(at(55, 0), NOW + 70, 60).off, 'coarse 60m back');
  bumpNow();
  await show(false);
  walkToStop();
  const kmAt = (tau: number) => (tau <= 20 ? (0.01 * tau) / 20 : 0.01 + (0.39 * (tau - 20)) / 280);
  let lastTun!: ReturnType<typeof fixAt>;
  for (const tau of [40, 80, 120, 160, 200, 235]) lastTun = fixAt(at(220 - kmAt(tau) * 1000, 2), DEP + tau);
  clock = (DEP + 265) * 1000;
  const barTun = (TR.progressTime().t - NOW * 1000) / 1000, outTun = fixAt(at(220 - kmAt(270) * 1000, 2), DEP + 270);
  assert(lastTun.i === 1 && barTun > lastTun.bar + 20 && outTun.i === 1 && Math.abs(outTun.km - (0.22 + kmAt(270))) < 0.01, 'tunnel bar');
  bumpNow(3600);
  const END2 = at(300, 0);
  await showWalkOnly(NOW, 230, [at(0, 0), at(100, 0), at(200, 0), END2], END2, 'Kunsthaus', {});
  for (const x of [0, 100, 200]) fixAt(at(x, 0), NOW + x / 1.3);
  for (const dt of [218, 222, 226, 230]) fixAt(at(300, 60), NOW + dt);
  fixAt(at(300, -60), NOW + 243, 40);
  assert(S.tracking.arrivedAt !== S.journey.steps && !fixAt(at(150, 0), NOW + 300).arrived, 'no midpoint arrival');
  bumpNow();
  await show(false);
  fixAt(at(20, 0), NOW + 20);
  for (let k = 1; k <= 30; k++) {
    gpsAt(at(20, 250), NOW + 20 + 2 * k, 500);
    assert(!S.tracking.track?.off, '500m fix never off-route');
  }
});

test('hasForecast & lateMin for extra journeys without aimedDep', () => {
  const t = 1796000000, c1 = { seq: 1, dep: t + 180, aimedDep: t, live: true };
  assert(JS.hasForecast(c1, 'dep') && JS.lateMin(c1, 'dep') === 3, 'late');
  assert(!JS.hasForecast({ seq: 1, dep: t + 180, live: true }, 'dep') && !JS.lateMin({ seq: 1, dep: t + 180, live: true }, 'dep'), 'extra');
  assert(!JS.hasForecast({ seq: 1, dep: t, aimedDep: t, live: false }, 'dep'), 'timetable');
});

finish('walk_nav');
