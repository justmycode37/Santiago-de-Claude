// GPS walk navigation tests: off-route rerouting, coarse GPS, missed-bus gating, replan, guessed walk
// ends (approxStart/approxEnd) with golden parity, arrival hysteresis, loops, tunnels, forecasts & walk-start.
//   node --experimental-test-module-mocks apps/web/tests/test_walk_nav.mts   (GOLDEN=1 to print golden JSON)
import { resolveSettings } from '../src/settings-store.ts';
import { loadRules } from '../src/rules.ts';
import fs from 'node:fs';
import { clone, create, fromJson, type JsonValue, type MessageInitShape } from '@bufbuild/protobuf';
import {
  ChangeLevel,
  CoverKind,
  DoorKind,
  LiveState,
  Mode,
  ObservedKind,
  QuayNoun,
  QuayPrecision,
  WalkKind,
  WalkStepKind,
  coord,
  ll,
  lls,
  pathOf,
  type Coord,
  type Journey,
  type JourneySchema,
  type Leg,
  type LiveInfo,
  type Quay,
  type StopCall,
  type Walk,
  type WalkPointSchema,
  type WalkRequestSchema,
  type WalkStepSchema,
} from '../src/kante-api.ts';
import {
  LegSchema,
  PlanResponseSchema,
  QuaySchema,
  RideLegSchema,
  TripSchema,
  WalkSchema,
} from '../src/gen/kante/v1/engine_pb.js';
import {
  chosen,
  assert,
  deepEq,
  defer,
  eq,
  fakeClassList,
  fakeModule,
  fakePkg,
  finish,
  group,
  loadMod,
  near,
  nothing,
  settle,
  stubExports,
  test,
  testAsync,
  sayer,
  withRules,
} from './test-util.mts';
withRules();
await loadRules();
import { localFrame, offset } from '../src/geo.ts';
import { busExit, continuingStraight, hillStart } from '../src/walk-start.ts';

type WalkReq = MessageInitShape<typeof WalkRequestSchema>;
type PointInit = MessageInitShape<typeof WalkPointSchema>;
type JourneyInit = MessageInitShape<typeof JourneySchema>;
type StepInit = MessageInitShape<typeof WalkStepSchema>;
type WalkX = {
  stairsUp?: number;
  stairsDown?: number;
  approxStart?: number;
  approxEnd?: number;
  approximate?: boolean;
  durationS?: number;
  lifts?: number;
  levels?: number[];
  door?: { pos: Coord; kind: DoorKind };
  steps?: MessageInitShape<typeof WalkSchema>['steps'];
  covered?: { kind: CoverKind; from: number; to: number }[];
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
  ride?: { legs: { line: object }[]; stops: { quay: { stationName: string; label?: string; pos: object } }[] };
};
type Dir = { kind: string; text: string; coords: LngLat[] };
type StepWalk = {
  coords: LngLat[];
  dirs?: Dir[];
  approxTo?: number | null;
  approxFrom?: number | null;
  approx?: boolean;
  net?: boolean;
};
type GuessStep = {
  type: 'walk';
  final: boolean;
  lines: LngLat[][];
  walks?: StepWalk[];
  kanteWalk?: boolean;
  t0: number | null;
  t1: number | null;
  min: number;
  walkS?: number;
  from: null;
  floors?: unknown[];
};
type Track = { i: number; kmIn: number; walkedKmIn?: number; km: number; d: number; off: boolean; arrived?: boolean };

const O: LngLat = [7.4405, 46.9485],
  KX = 111195 * Math.cos((O[1] * Math.PI) / 180),
  KY = 111195;
const at = (e: number, n: number): LngLat => [O[0] + e / KX, O[1] + n / KY];
const en = (p: LngLat): [number, number] => [(p[0] - O[0]) * KX, (p[1] - O[1]) * KY];
const off = (b: LngLat, e: number, n: number): LngLat =>
  [b[0] + e / (111195 * Math.cos((b[1] * Math.PI) / 180)), b[1] + n / 111195].map(
    (v) => Math.round(v * 1e7) / 1e7,
  ) as LngLat;
const o = (e: number, n = 0) => off(O, e, n);

const dest = { at: O as LngLat | null, show: nothing };
let follow = nothing,
  busTrip: { liveInfo?: Partial<LiveInfo>; tripId?: string; serviceDate?: string } | null = null,
  course: number | null = null;
let useRunOrWait = true,
  planned: object | null = null,
  s3PlanVal: { key: string } | null = null;
let walkAnswer: (req: WalkReq) => Promise<Walk> = () => new Promise(nothing);
type ToastAct = { label: string; run: () => void };
const asked: { req: WalkReq; at: number }[] = [],
  replans: unknown[] = [],
  vias: unknown[] = [],
  platforms = new Map<string, object>();
const toasts: { text: unknown; acts: ToastAct[]; gone?: () => void }[] = [];
const prefs = {
  walkKmh: 4.68,
  stepFree: false,
  fewerStairs: false,
  noEscalators: false,
  wheelchair: false,
  extraChangeMin: 0,
  maxWalkMin: 20,
};

const stubs: [string, string[], Record<string, unknown>?][] = [
  ['overlays.ts', ['refreshOverlays'], { INK: '#000' }],
  ['search-pins.ts', ['clearPlacePins', 'render']],
  ['pins.ts', ['armPin', 'pinMenu']],
  [
    'trip-ends.ts',
    ['blurSearch', 'closeTimeSheet', 'setField', 'setFollowing', 'setPlanOpen', 'updateWhenChip'],
    {
      setVia: (v: unknown) => {
        vias.push(v);
        S.journey.via = v;
      },
      dropVia: () => {
        vias.push(null);
        S.journey.via = null;
      },
    },
  ],
  ['journey-nav.ts', ['planClosed']],
  ['../walk-pace.ts', ['WALK_PACE']],
  ['platforms.ts', [], { PLATFORMS: platforms, platformKey: () => '' }],
  ['search.ts', ['startMarker'], { destMarker: dest, inputs: { from: {} } }],
  ['journey-map.ts', ['setRoute', 'startPin'], { jBody: null, jFoot: null, jHead: null }],
  ['station-walk.ts', [], { s3Plan: () => s3PlanVal, s3Prefs: () => ({}) }],
  [
    '../compass.ts',
    ['angDiff', 'askSensor', 'onCompass', 'sensorNeedsAsking', 'setCompassPlace'],
    {
      compassNow: () => null,
      courseOf: () => (course == null ? null : { deg: course, spread: 10, at: Date.now() }),
    },
  ],
  [
    '../toast.ts',
    ['hideToast'],
    {
      showToast: (text: unknown, _ms: number, a?: ToastAct | ToastAct[] | null, gone?: () => void) =>
        toasts.push({ text, acts: !a ? [] : Array.isArray(a) ? a : [a], gone }),
    },
  ],
  [
    'map.ts',
    ['dropPadding', 'LAST_LOCATION_KEY'],
    {
      map: {
        flyTo: nothing,
        jumpTo: nothing,
        getZoom: () => 16,
        getBearing: () => 0,
        getPitch: () => 0,
        isZooming: () => false,
        on: nothing,
      },
      CH_BOUNDS: [
        [5.9, 45.8],
        [10.5, 47.9],
      ],
    },
  ],
  [
    'live-engine.ts',
    [],
    {
      rideTrip: (_s: unknown, _n: number, any?: boolean) =>
        busTrip && (any || !busTrip.liveInfo || busTrip.liveInfo.state !== LiveState.TIMETABLE) ? busTrip : null,
    },
  ],
  [
    'sheet.ts',
    ['cancelSheetDrag', 'dismissSheet', 'sheetOverSearch'],
    {
      MODE_NAME: {},
      h: (_t: string, _c: string, ...kids: unknown[]) => ({ toString: () => kids.flat().join('') }),
      kBadge: (j: { name: string }) => j.name,
      kDelay: (m: number) => `+${m}`,
      quayOf: () => null,
    },
  ],
  [
    'live-vehicles.ts',
    ['vehUpdate'],
    {
      vehShowsTrip: () => false,
      levelShort: String,
      platformOf: () => '–',
      platformWord: () => 'Platform',
      splitPlatform: () => ({}),
    },
  ],
  [
    'sheet-content.ts',
    ['queueSheet', 'refreshList', 'renderHead'],
    { connStart: (c: { t0: number }) => c.t0, connEnd: (c: { t1: number }) => c.t1 },
  ],
  [
    'pill.ts',
    ['goToStep', 'updatePillTimes', 'keepShown'],
    {
      updateProgress: () => follow(),
      leaveFromHere: () => {
        if (S.tracking.track) S.searchState.tripStart = null;
      },
      startJourney: () => replans.push(S.searchState.tripStart),
    },
  ],
  [
    '../settings.ts',
    [],
    { SETTINGS: { prefs: () => prefs, routing: () => resolveSettings(prefs).options, journey: () => ({}) } },
  ],
  [
    '../station3d.ts',
    [],
    {
      Station3D: { loadData: () => Promise.resolve({}), preload: nothing, setUser: nothing },
      indoor: { nav: null },
      stationRouter: () => ({ route: () => null, toLngLat: nothing }),
    },
  ],
  [
    '../live.ts',
    ['lengthOf', 'makeOf'],
    {
      forecastOf: () => null,
      tramMark: () => null,
      KANTE_LIVE: {
        runOrWait: (l: number, w: number) =>
          useRunOrWait
            ? { text: `${Math.round(l - w)} s spare`, level: l < w ? 'late' : 'ok' }
            : { text: '', level: null },
        liveInfoOf: (x: { liveInfo?: LiveInfo } | null) => (x && x.liveInfo) || (useRunOrWait ? null : {}),
        advance: () => null,
        depMeasured: (i: LiveInfo | null, seq: number) =>
          !!i &&
          i.observedSeq === seq &&
          (i.observedKind === ObservedKind.DEP || i.observedKind === ObservedKind.ARR_AND_DEP),
      },
    },
  ],
  [
    '../engine.ts',
    [],
    {
      KANTE: {
        available: () => true,
        uicOf: () => null,
        failure: (e: { reason?: string } | null) => (e && e.reason) || null,
        plan: async () => chosen(planned),
        walk: (req: WalkReq) => (asked.push({ req, at: Date.now() }), walkAnswer(req)),
      },
    },
  ],
];
for (const [m, n, e] of stubs) fakeModule(m, stubExports(n, e));

class Marker {
  _map: object | null = null;
  at: LngLat | null = null;
  setLngLat(p: LngLat) {
    return Object.assign(this, { at: p });
  }
  addTo() {
    return Object.assign(this, { _map: {} });
  }
  remove() {
    return this;
  }
}
Object.assign(globalThis, {
  window: {},
  requestAnimationFrame: (f: () => void) => f(),
  document: {
    body: { classList: fakeClassList() },
    createElement: () => ({
      className: '',
      title: '',
      style: { setProperty: nothing },
      classList: fakeClassList(),
      setAttribute: nothing,
      addEventListener: nothing,
      appendChild: nothing,
    }),
  },
});
fakePkg('maplibre-gl', { Marker });

withRules();
await (await loadMod('../rules.ts')).loadRules();
const J = (await loadMod('../engine-journey.ts')).KanteJourney,
  G = await loadMod('../geo.ts');
const JS = await loadMod('journey-steps.ts'),
  LOC = await loadMod('location.ts'),
  TR = await loadMod('tracking.ts');
const LL = await loadMod('live-line.ts'),
  R = await loadMod('routing.ts'),
  S = await loadMod('state.ts');
LOC.startHeading({ append: nothing, isConnected: false }, () => null);

let clock = Math.floor(Date.now() / 60000) * 60000;
Date.now = () => clock;
const imm = () => new Promise((r) => setImmediate(r));
const gpsAt = (p: LngLat, whenS: number, accuracy = 10, speed: number | null = null) => {
  clock = whenS * 1000;
  LOC.onPosition({ coords: { longitude: p[0], latitude: p[1], accuracy, speed }, timestamp: clock });
};
const resetTrack = () => {
  Object.assign(S.tracking, { track: null, autoStep: -1, userPickedAt: 0 });
  S.tracking.geoVersion++;
  S.searchState.tripStart = null;
};
const quay = (id: string, p: LngLat, name: string): Quay =>
  create(QuaySchema, {
    id,
    sloid: id,
    stationId: `st:${id}`,
    stationName: name,
    label: '',
    noun: QuayNoun.STOP,
    pos: coord(p),
    precision: QuayPrecision.STATION,
    level: 0,
    modes: [Mode.BUS],
  });
const point = (p: LngLat, q?: Quay): PointInit => ({ name: q ? q.stationName : 'Kunsthaus', pos: coord(p), quay: q });
const walkOf = (
  kind: WalkKind,
  g: LngLat[],
  from: PointInit,
  to: PointInit,
  dep: number,
  durationS: number,
  more?: WalkX,
): Walk =>
  create(WalkSchema, {
    kind,
    from,
    to,
    dep,
    arr: dep + durationS,
    durationS,
    distanceM: Math.round(G.lengthKm(g) * 1000),
    stairsUp: 0,
    stairsDown: 0,
    lifts: 0,
    escalators: 0,
    stepFree: true,
    approximate: false,
    geometry: pathOf(g),
    steps: [{ kind: WalkStepKind.DEPART, text: 'Head east', distM: 50, durS: 40, from: 0, to: g.length - 1 }],
    ...more,
    levels: (more?.levels || g.map(() => 0)).map((level) => ({ level })),
  });
const walkLeg = (...a: Parameters<typeof walkOf>): Leg =>
  create(LegSchema, { kind: { case: 'walk', value: walkOf(...a) } });
const ride = (
  id: string,
  a: Quay,
  dep: number,
  b: Quay,
  arr: number,
  live = LiveState.PREDICTED,
  mid?: StopCall[],
  extra?: object,
): Leg =>
  create(LegSchema, {
    kind: {
      case: 'ride',
      value: create(RideLegSchema, {
        tripId: id,
        serviceDate: '2026-11-24',
        line: { name: id, category: 'B', mode: Mode.BUS, operator: 'BERNMOBIL' },
        headsign: 'x',
        from: { seq: 1, quay: a, dep, aimedDep: dep, live: live !== LiveState.TIMETABLE },
        intermediate: mid || [],
        to: { seq: mid ? mid.length + 2 : 2, quay: b, arr, aimedArr: arr, live: live !== LiveState.TIMETABLE },
        geometry: '',
        live,
        ...extra,
      }),
    },
  });
async function showPlan(
  plan: { journeys: (Journey | JourneyInit)[]; walkOnly?: Journey | JourneyInit },
  pin: LngLat,
  title: string,
) {
  planned = create(PlanResponseSchema, plan);
  const o = await J.plans(O, { lngLat: pin });
  Object.assign(S.journey, { conn: o!.best, steps: JS.buildSteps(o!.best, title), list: false });
  resetTrack();
  dest.at = pin;
}
function showJ(legs: Leg[], pin: LngLat, title: string, walkS = 0, walkM = 0, id = 'j1') {
  const f = legs[0].kind,
    l = legs.at(-1)!.kind;
  const dep = f.case === 'ride' ? f.value.from!.dep! : f.value!.dep,
    arr = l.case === 'ride' ? l.value.to!.arr! : l.value!.arr;
  return showPlan(
    {
      journeys: [
        {
          id,
          dep,
          arr,
          durationS: arr - dep,
          transfers: Math.max(0, legs.filter((x) => x.kind.case === 'ride').length - 1),
          walkS,
          walkM,
          legs,
        },
      ],
    },
    pin,
    title,
  );
}
function showWalkOnly(dep: number, durationS: number, g: LngLat[], pin: LngLat, title: string, extra?: WalkX) {
  const leg = walkLeg(WalkKind.DIRECT, g, point(g[0]), { name: title, pos: coord(pin) }, dep, durationS, extra);
  return showPlan(
    {
      journeys: [],
      walkOnly: {
        id: 'w',
        dep,
        arr: dep + durationS,
        durationS,
        transfers: 0,
        walkS: durationS,
        walkM: (leg.kind.value as Walk).distanceM,
        legs: [leg],
      },
    },
    pin,
    title,
  );
}
/** How far the map marks the way as walked, in metres. */
const doneLen = (stepIdx: number) => {
  const p = S.tracking.hooks.journeyProgress?.();
  let at = 0,
    walked = 0;
  for (const l of JS.routeLegs(S.journey.steps) as RouteLeg[]) {
    if (l.kind !== 'walk' || l.step !== stepIdx) continue;
    const len = G.lengthKm(l.path),
      far = l.done || (p && p.i > stepIdx) ? len : p?.i === stepIdx ? (p.walkedKmIn ?? p.kmIn) - at : 0;
    walked += Math.min(len, Math.max(0, far));
    at += len;
  }
  return Math.round(walked * 1000);
};

// --- Part C: Guessed walk ends, golden parity & ride records (11 scenarios) ---
{
  gpsAt(O, clock / 1000);
  const GG: LngLat[] = [
    [7.439, 46.948],
    [7.4394, 46.9481],
    [7.44, 46.9483],
    [7.4407, 46.9483],
    [7.4412, 46.9486],
    [7.4417, 46.949],
  ];
  const gLeg230 = (g: LngLat[], extra?: WalkX, dirs?: StepInit[]): Walk =>
    Object.assign(
      walkOf(
        WalkKind.EGRESS,
        g,
        { name: 'Bern, Zytglogge', pos: coord(g[0]) },
        { name: 'Kornhausplatz', pos: coord(g.at(-1)!) },
        1795000000,
        300,
        {
          ...extra,
          steps: [
            ...(dirs || [
              { kind: WalkStepKind.DEPART, text: 'Head east', distM: 100, durS: 80, from: 0, to: g.length - 1 },
            ]),
            {
              kind: WalkStepKind.ARRIVE,
              text: 'Arrive at Kornhausplatz',
              distM: 0,
              durS: 0,
              from: g.length - 1,
              to: g.length - 1,
            },
          ],
        },
      ),
      { distanceM: 230 },
    );
  const legG = (extra?: WalkX) =>
    gLeg230(GG, extra, [
      { kind: WalkStepKind.DEPART, text: 'Head north, then 60 m along Kramgasse', distM: 60, durS: 50, from: 0, to: 2 },
      {
        kind: WalkStepKind.WALK,
        text: 'Turn left onto Kornhausplatz, then 110 m',
        distM: 110,
        durS: 90,
        from: 2,
        to: 5,
      },
    ]);
  function gWalk(l: Walk, t0?: number, secs = 300): GuessStep {
    const geom = lls(l.geometry),
      t1 = t0 != null ? t0 + secs * 1000 : null;
    const st: GuessStep = {
      type: 'walk',
      final: true,
      lines: [[geom[0], geom.at(-1)!]],
      t0: t0 ?? null,
      t1,
      min: 5,
      from: null,
    };
    J.setWalk(st, l);
    const conn =
      st.t0 != null
        ? {
            t0: st.t0,
            t1: st.t1!,
            parts: [{ type: 'walk', durationS: secs, dep: st.t0 / 1000, arr: st.t1! / 1000 }],
            walkM: l.distanceM,
          }
        : null;
    Object.assign(S.journey, { steps: [st], req: 1, conn, options: null, query: {} });
    resetTrack();
    asked.length = 0;
    walkAnswer = () => new Promise(nothing);
    s3PlanVal = LOC.userMarker.at = dest.at = null;
    return st;
  }
  const texts = (w: { dirs?: Dir[] } | null) => ((w && w.dirs) || []).map((d) => d.text),
    r6 = (x: number) => Math.round(x * 1e6) / 1e6;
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
  const GNOW = Date.now(),
    GUESS = /^(Walk|Then) about \d+ m where no way is mapped$/;
  /** The stretches of a walk as the map draws them: a guess is dashed. */
  const gLines = (list: RouteLeg[]) =>
    list
      .filter((l) => l.kind === 'walk')
      .flatMap((l) => {
        const last = l.path.length - 1,
          [a, b] = l.approx ? [last, last] : [Number(l.approxStart ?? 0), Number(l.approxEnd ?? last)];
        return (
          [
            ['dashed', a],
            ['solid', b - a],
            ['dashed', last - b],
          ] as [string, number][]
        ).flatMap(([k, n]) => (n > 0 ? [[k, n + 1]] : []));
      });
  const scenarios = {
    async basic(x?: WalkX) {
      const st = gWalk(legG(x)),
        features = JS.routeLegs([st]);
      const snaps = ([[7.4392, 46.94804], [7.4403, 46.94832], [7.4414, 46.94872], GG[4]] as LngLat[]).map((p) =>
        snap(p),
      );
      s3PlanVal = { key: 'bern' };
      R.refineWalks(1);
      await settle();
      return { ...walkOut(st), features, snaps, asked: asked.length };
    },
    async rerouted(x?: WalkX) {
      const st = gWalk(legG(), GNOW + 600000, 300);
      R.refineWalks(1);
      await settle(1);
      walkAnswer = () => Promise.resolve(legG({ durationS: 240, ...x }));
      R.refineWalks(1);
      await settle();
      return {
        ...walkOut(st),
        walkS: st.walkS,
        min: st.min,
        features: JS.routeLegs([st]),
        snap: snap([7.4392, 46.94804]),
        asked: asked.length,
      };
    },
    offRoute(x?: WalkX) {
      const a = o(-110),
        b = off(a, 200, 0);
      gWalk(gLeg230([a, b, off(b, 0, 200)], x), GNOW - 150000, 300);
      TR.trackJourney();
      const first = tracked();
      TR.trackJourney();
      return { first, second: tracked(), dot: LOC.userMarker.at };
    },
    door(x?: WalkX) {
      gWalk(gLeg230([o(-110), o(-40), O], x), GNOW - 60000, 120);
      dest.at = o(0, 76);
      const before = snap(o(-30), 0.07);
      TR.trackJourney();
      return { before, atDoor: tracked() };
    },
    meet: (x?: WalkX) => {
      const st = gWalk(gLeg230([O, o(100), o(200)], x));
      return { ...walkOut(st), features: JS.routeLegs([st]), snap: snap(o(140)) };
    },
    repeated: (x?: WalkX) => {
      const st = gWalk(gLeg230([O, o(50), o(50), o(100)], x));
      return { ...walkOut(st), features: JS.routeLegs([st]) };
    },
    two: (x?: WalkX) => (gWalk(gLeg230([O, o(100)], x)), { aside: snap(o(110, 60)), atEnd: snap(o(100, 10)) }),
    parts(x?: WalkX) {
      const a = o(-150),
        b = o(-50),
        st = gWalk(gLeg230([a, b]));
      const w = [J.routed(gLeg230([a, b]))!, J.routed(gLeg230([b, o(50), o(150)], x))!];
      Object.assign(st, { lines: w.map((r) => r.coords), walks: w });
      S.tracking.geoVersion++;
      return { features: JS.routeLegs([st]), texts: w.map(texts), snap: snap(O) };
    },
  };
  type Name = keyof typeof scenarios;
  const NO: Record<Name, WalkX> = {
    basic: {},
    rerouted: {},
    offRoute: {},
    door: {},
    meet: {},
    repeated: {},
    two: {},
    parts: {},
  };
  async function all(fields: Record<Name, WalkX>) {
    const out: Record<string, unknown> = {};
    for (const k of Object.keys(scenarios) as Name[]) out[k] = await scenarios[k](fields[k]);
    // eslint-disable-next-line @typescript-eslint/no-explicit-any
    return JSON.parse(JSON.stringify(out, (k, v) => (k === 'facts' ? undefined : v))) as Record<Name, any>;
  }
  if (process.env.GOLDEN) {
    console.log(
      `{\n${Object.entries(await all(NO))
        .map(([k, v]) => ` ${JSON.stringify(k)}: ${JSON.stringify(v)}`)
        .join(',\n')}\n}`,
    );
    process.exit(0);
  }
  const BEFORE = JSON.parse(fs.readFileSync(new URL('test_walkguess_plain.json', import.meta.url), 'utf8'));
  const distKmFlat = (a: LngLat, b: LngLat) =>
    Math.hypot((a[0] - b[0]) * 111.195 * Math.cos((a[1] * Math.PI) / 180), (a[1] - b[1]) * 111.195);

  group('Guessed walk ends, golden parity & ride records');
  await testAsync(
    '1-7: golden baseline, approxStart/End dashing, snapping, dot, doors, edge cases & zero-guess parity',
    async () => {
      const plain = await all(NO);
      for (const k of Object.keys(scenarios) as Name[])
        deepEq(
          JSON.parse(JSON.stringify(plain[k], (key, v) => (key === 'levels' ? undefined : v))),
          BEFORE[k],
          `golden ${k}`,
        );
      assert(
        plain.basic.kanteWalk &&
          !plain.basic.asked &&
          !plain.offRoute.second.off &&
          !plain.offRoute.second.d &&
          plain.door.atDoor.arrived,
        'base',
      );
      deepEq(gLines(plain.basic.features), [['solid', 6]]);
      const o2 = await scenarios.basic({ approxStart: 1, approxEnd: 4 }),
        p2 = plain.basic,
        t2 = texts(o2.walk),
        d2 = o2.walk!.dirs as Dir[];
      deepEq(gLines(o2.features), [
        ['dashed', 2],
        ['solid', 4],
        ['dashed', 2],
      ]);
      assert(
        t2.length === 4 &&
          GUESS.test(t2[0]) &&
          GUESS.test(t2[3]) &&
          d2[1].text === 'Head north, then 60 m along Kramgasse',
        'guess texts',
      );
      deepEq(
        [t2.slice(1, 3), d2[0].coords, d2[3].coords, d2[1].coords[0], d2[2].coords.at(-1)],
        [texts(p2.walk), GG.slice(0, 2), GG.slice(4), GG[1], GG[4]],
      );
      assert(
        o2.snaps[0].walked === 0 &&
          o2.snaps[0].kmIn === p2.snaps[0].kmIn &&
          o2.snaps[0].d === p2.snaps[0].d &&
          p2.snaps[0].kmIn > 0,
        'snap start',
      );
      deepEq([o2.snaps[1], o2.snaps[3]], [p2.snaps[1], p2.snaps[3]]);
      const s2 = o2.snaps[2],
        ps2 = p2.snaps[2];
      assert(
        s2.d === ps2.d && s2.kmIn === ps2.kmIn && s2.walked === o2.snaps[3].kmIn && s2.walked! < ps2.kmIn,
        'snap end',
      );
      assert(
        o2.kanteWalk &&
          !o2.asked &&
          o2.walk!.net &&
          o2.walk!.approxTo === 1 &&
          o2.walk!.approxFrom === 4 &&
          !o2.walk!.approx,
        'approx flags',
      );
      const p3 = plain.rerouted,
        o3 = await scenarios.rerouted({ approxStart: 1, approxEnd: 4 }),
        t3 = texts(o3.walk);
      assert(
        p3.asked === 1 && p3.walkS === 240 && o3.asked === 1 && o3.walkS === 240 && o3.min === p3.min && o3.kanteWalk,
        'rerouted time',
      );
      deepEq(
        [gLines(p3.features), gLines(o3.features)],
        [
          [['solid', 6]],
          [
            ['dashed', 2],
            ['solid', 4],
            ['dashed', 2],
          ],
        ],
      );
      assert(
        t3.length === 4 &&
          GUESS.test(t3[0]) &&
          GUESS.test(t3[3]) &&
          o3.snap.walked === 0 &&
          o3.snap.kmIn === p3.snap.kmIn,
        'rerouted guesses',
      );
      const o4 = scenarios.offRoute({ approxStart: 1 }),
        o5 = scenarios.door({ approxEnd: 1 });
      assert(
        !o4.second!.off &&
          !o4.second!.d &&
          !o4.first!.d &&
          !o4.second!.walked &&
          near(o4.second!.kmIn, 0.11, 0.001) === undefined,
        'on dashed start',
      );
      deepEq(o4.dot, O);
      assert(distKmFlat(plain.offRoute.dot as LngLat, O) < 0.001 && plain.offRoute.second.kmIn > 0.1, 'plain dot');
      near(o5.before.walked!, 0.07, 0.001);
      assert(
        o5.atDoor!.arrived && o5.before.kmIn === plain.door.before.kmIn && o5.before.d === plain.door.before.d,
        'door',
      );
      const m6 = scenarios.meet({ approxStart: 1, approxEnd: 1 }),
        t6 = scenarios.two({ approxStart: 1 }),
        o7 = scenarios.parts({ approxStart: 1 });
      deepEq(gLines(m6.features), [['dashed', 3]]);
      assert(
        m6.walk!.approx &&
          texts(m6.walk).length === 1 &&
          GUESS.test(texts(m6.walk)[0]) &&
          !m6.snap.walked &&
          m6.snap.kmIn === plain.meet.snap.kmIn,
        'meet',
      );
      deepEq(gLines(scenarios.repeated({ approxStart: 1, approxEnd: 2 }).features), [['dashed', 4]]);
      assert(t6.aside.walked === 0 && t6.atEnd.walked === t6.atEnd.kmIn, 'two');
      const { walked: _w, ...atEnd6 } = t6.atEnd;
      deepEq(
        [{ ...t6.aside, walked: undefined }, atEnd6],
        [{ ...plain.two.aside, walked: undefined }, plain.two.atEnd],
      );
      deepEq(gLines(o7.features), [
        ['solid', 2],
        ['dashed', 2],
        ['solid', 2],
      ]);
      near(o7.snap.walked!, 0.1, 0.001);
      assert(
        GUESS.test(o7.texts[1][0]) &&
          !o7.texts[0].some((x) => GUESS.test(x)) &&
          o7.snap.kmIn === plain.parts.snap.kmIn &&
          plain.parts.snap.kmIn > 0.14,
        'parts',
      );
      const z = (last: number) => ({ approxStart: 0, approxEnd: last });
      deepEq(
        await all({
          basic: z(5),
          rerouted: z(5),
          offRoute: z(2),
          door: z(2),
          meet: z(2),
          repeated: z(3),
          two: z(1),
          parts: z(2),
        }),
        plain,
      );
    },
  );

  test('8-11: lift between guesses, mezzanine/underpass/arcade, rail portals & bounded snap reach', () => {
    const B = o(40),
      g8 = [O, B, [B[0], B[1]] as LngLat, off(B, 0, 40)],
      lvl = (legs: RouteLeg[]) => legs.flatMap((l) => (l.changes ?? []).map((c) => c.at));
    const mkLift = (x: WalkX) =>
      gLeg230(g8, { levels: [0, 0, 2, 2], lifts: 1, ...x }, [
        { kind: WalkStepKind.DEPART, text: 'Head east', distM: 40, durS: 30, from: 0, to: 1 },
        {
          kind: WalkStepKind.LIFT,
          text: 'Take the lift up to level 2',
          distM: 0,
          durS: 60,
          from: 1,
          to: 2,
          level: 0,
          toLevel: 2,
        },
        { kind: WalkStepKind.WALK, text: 'Head north', distM: 40, durS: 30, from: 2, to: 3, level: 2 },
      ]);
    const stP = gWalk(mkLift({})),
      stO = gWalk(mkLift({ approxStart: 1, approxEnd: 2 })),
      tO = texts(stO.walks![0]),
      fsO = JS.routeLegs([stO]) as RouteLeg[];
    deepEq(
      [texts(stP.walks![0]), lvl(JS.routeLegs([stP]))],
      [['Head east', 'Take the lift up to level 2', 'Head north'], [B]],
    );
    assert(
      tO.length === 3 &&
        GUESS.test(tO[0]) &&
        tO[1] === 'Take the lift up to level 2' &&
        GUESS.test(tO[2]) &&
        !stO.walks![0].approx &&
        stO.kanteWalk,
      'lift',
    );
    deepEq(
      [stO.floors, lvl(fsO), gLines(fsO).filter(([k]) => k === 'dashed')],
      [
        [{ at: B, from: 0, to: 2, connector: 'lift' }],
        [B],
        [
          ['dashed', 2],
          ['dashed', 2],
        ],
      ],
    );
    const flat = gWalk(gLeg230(g8, { approxStart: 1, approxEnd: 2 }));
    assert(!!flat.walks![0].approx && texts(flat.walks![0]).length === 1, 'flat same-point guess');
    const g9 = Array.from({ length: 9 }, (_, i) => o(10 * i));
    const st9: StepInit = {
      kind: WalkStepKind.ESCALATOR_DOWN,
      text: 'Down',
      from: 1,
      to: 3,
      level: 0,
      toLevel: -0.5,
      distM: 20,
      durS: 20,
    };
    const mezLeg = gLeg230(
      g9,
      { levels: [0, 0, 0, -0.5, -0.5, -0.5, -0.5, 0, 0], covered: [{ kind: CoverKind.ARCADE, from: 0, to: 1 }] },
      [st9, { ...st9, kind: WalkStepKind.RAMP_UP, text: 'Up', from: 5, to: 7, level: -0.5, toLevel: 0 }],
    );
    const [leg9] = JS.routeLegs([gWalk(mezLeg)]) as RouteLeg[];
    deepEq(
      [leg9.covered, leg9.changes, leg9.levels!.map((l) => Math.sign(l))],
      [
        [[0, 1, false]],
        [
          { at: g9[1], from: 0, to: -0.5, way: 'escalator' },
          { at: g9[5], from: -0.5, to: 0, way: 'ramp' },
        ],
        [0, 0, -1, -1, -1, -1, -1, 0, 0],
      ],
    );
    const [up] = JS.routeLegs([
      gWalk(gLeg230(g9, { covered: [{ kind: CoverKind.UNDERPASS, from: 1, to: 4 }] })),
    ]) as RouteLeg[];
    deepEq(up.covered, [[1, 4, true]], 'underpass without floor');
    // A ride is told as records: the engine finds its colour, its platforms and its tunnels.
    const g10 = Array.from({ length: 5 }, (_, i) => o(100 * i)),
      call = (stationName: string, label = '') => ({ quay: { stationId: stationName, stationName, label } }),
      line = { name: 'S1', category: 'S', mode: 1, operator: 'BLS' },
      ridden = {
        type: 'ride',
        path: g10,
        stops: [g10[0], g10[4]],
        stopIdx: [0, 2],
        depAt: { edge: { ref: '7' } },
        s: { line, stops: [call('A'), call('Skipped'), call('B', '3')], legs: [{ line, headsign: 'Thun' }] },
      };
    const [told] = JS.routeLegs([ridden]) as RouteLeg[];
    eq(told.path, g10);
    const place = ([lon, lat]: LngLat) => ({ lonE7: Math.round(lon * 1e7), latE7: Math.round(lat * 1e7) });
    deepEq(JSON.parse(JSON.stringify(told.ride)), {
      legs: [{ line, headsign: 'Thun' }],
      stops: [
        { quay: { stationId: 'A', stationName: 'A', label: '7', pos: place(g10[0]) } },
        { quay: { stationId: 'B', stationName: 'B', label: '3', pos: place(g10[4]) } },
      ],
    });
    // (straight through its stops: the engine is not told that this is the way)
    eq((JS.routeLegs([{ ...ridden, path: ridden.stops }]) as RouteLeg[])[0].path, undefined);
    const words = JS.mapWords();
    deepEq([words.platform, words.bay, words.pier, words.lift], ['Platform', 'Bay', 'Pier', 'Lift']);
    deepEq([words.up, words.down], ['{way}, up to level {level}', '{way}, down to level {level}']);
    const st11 = gWalk(legG({ approxStart: 1 }));
    S.journey.steps = [
      { type: 'ride', s: { line: { category: 'S' } }, path: [off(GG[0], -1000, 0), off(GG[0], -1000, 100)], t0: null },
      st11,
    ];
    S.tracking.geoVersion++;
    const s11 = TR.snapToTrip(off(GG[0], 20, 2), 0, Date.now(), { lo: 0, hi: TR.tripLayout().km0[1] }) as Track;
    assert(s11.i === 1 && s11.kmIn === 0 && s11.walkedKmIn === 0, 'bounded snap on guessed start');
  });
}

const say = await sayer();
s3PlanVal = null;
follow = () => TR.trackJourney();
clock += 3600 * 1000;

// --- Part A: Walk rerouting (16 scenarios) ---
group('Walk rerouting (apps/web/src/app/walk-reroute.ts)');
await testAsync(
  '1-16: noise, parallel street, approxStart, down/cooldown, stale, change, coarse GPS, missed & replan',
  async () => {
    useRunOrWait = true;
    const Q = at(300, 0),
      R0 = at(300, -500),
      PIN = at(300, -520),
      qQ = quay('q', Q, 'Bern, Zytglogge'),
      qR = quay('r', R0, 'Bern, Kornhausplatz');
    let NOW = Math.floor(clock / 1000) + 3600,
      DEP = 0;
    const engineWalk = (req: WalkReq, more?: WalkX): Walk => {
      const from = ll(req.from!.pos as Coord),
        to = ll(req.to!.pos as Coord),
        [fe] = en(from),
        [te, tn] = en(to);
      const g: LngLat[] = [from, at(Math.max(fe, 60), 60), at(te, 60), to];
      if (tn === 60) g.pop();
      return walkOf(
        WalkKind.DIRECT,
        g,
        point(from),
        point(to),
        Math.floor(Date.now() / 1000),
        Math.round((G.lengthKm(g) * 1000) / 1.3),
        more,
      );
    };
    const show = async (ans: (req: WalkReq) => Promise<Walk> = async (req) => engineWalk(req)) => {
      NOW = Math.max(NOW, Math.floor(clock / 1000)) + 3600;
      DEP = NOW + 600;
      await showJ(
        [
          walkLeg(WalkKind.ACCESS, [at(0, 0), at(100, 0), at(200, 0), Q], point(at(0, 0)), point(Q, qQ), NOW, 230),
          ride('10', qQ, DEP, qR, DEP + 300),
          walkLeg(WalkKind.EGRESS, [R0, PIN], point(R0, qR), point(PIN), DEP + 300, 20),
        ],
        PIN,
        'Kunsthaus',
        250,
        320,
      );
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
      const t = S.tracking.track!,
        line = LL.liveParts(Date.now());
      return { i: t.i, off: t.off, live: line ? line.parts.join('') : '', done: doneLen(0) };
    };
    type Shown = Awaited<ReturnType<typeof fix>>;
    const runN = async (n: number, fn: (k: number) => Promise<Shown>) => {
      const out: Shown[] = [];
      for (let k = 0; k < n; k++) out.push(await fn(k));
      return out;
    };
    const noOff = (xs: Shown[]) => xs.every((f) => !f.live.startsWith('Off the route')),
      isOff = (f: Shown) => f.live.startsWith('Off the route');
    const walkOff = async (t0: number, upTo: number) => {
      const out = await runN(10, (k) => fix(Math.min(k * 6.5, 60), 0, t0 + (k * 6.5) / 1.3));
      const stepsN = Math.floor((upTo + 0.01) / 1.3),
        tBase = t0 + 60 / 1.3;
      out.push(...(await runN(stepsN, (k) => fix(60, 1.3 * (k + 1), tBase + k + 1))));
      return { out, t: tBase + stepsN };
    };
    const step0 = () => S.journey.steps[0];

    await show(); // 1-5: noise, parallel street, approxStart/lastOn, engine down retry, cooldown
    const sh1 = await runN(16, (k) => fix(k * 6.5, 0, NOW + (k * 6.5) / 1.3));
    assert(sh1.at(-1)!.done > 50, '1 walked');
    let t = NOW + 100 / 1.3;
    for (const [e, n] of [
      [105, 40],
      [106, 1],
      [110, 50],
      [111, 52],
    ])
      sh1.push(await fix(e, n, ++t));
    sh1.push(...(await runN(22, (k) => fix(112 + k * 1.3, 0, ++t))));
    assert(!asked.length && sh1.every((f) => !f.off) && noOff(sh1), '1 noise');

    await show();
    step0().walks[0].levels = [-1, -1, 0, 0];
    for (let k = 0; k < 10; k++) await fix(k * 6, 0, NOW + k * 5);
    for (let k = 0; k < 50; k++) await fix(60, k * 1.3, NOW + 50 + k, 20);
    assert(!asked.length, 'a poor fix in the underpass cannot start a walk on the street');
    for (let k = 0; k < 8; k++) await fix(60, 65, NOW + 100 + k, 10);
    assert(asked.length === 1, 'accurate fixes can confirm another exit');

    await show();
    course = 3;
    const w2 = await walkOff(NOW, 50);
    course = null;
    const req2 = asked[0]?.req,
      [fe2, fn2] = en(ll(req2.from!.pos as Coord));
    assert(
      asked.length === 1 &&
        req2.from!.heading === 3 &&
        Math.abs(fe2 - 60) < 1 &&
        fn2 > 32 &&
        fn2 < 46 &&
        req2.to!.quay === 'q' &&
        req2.time === Math.floor(asked[0].at / 1000) &&
        req2.limitS! > 0 &&
        w2.out.every((f) => !f.off) &&
        noOff(w2.out),
      '2 request',
    );
    near(en(step0().lines[0][0])[1], fn2, 0.5);
    near(w2.out.at(-1)!.done, 110, 3);
    assert(!!step0().walked && step0().lines.length === 1, '2 walked');
    const along = [await fix(60, 60, w2.t + 8), await fix(150, 60, w2.t + 80), await fix(250, 60, w2.t + 156)];
    near(step0().reroute.eta, clock + (110 / 1.3) * 1000, 1500);
    assert(
      along.every((f) => !f.off && !f.i) &&
        along[1].live.startsWith('210 m to') &&
        along[2].live.startsWith('110 m to') &&
        asked.length === 1 &&
        along[2].done >= 297 &&
        step0().t1 === step0().reroute.eta,
      '2 along',
    );

    await show(async (req) => engineWalk(req, { approxStart: 1 }));
    const bef3 = step0().lines,
      w3 = await walkOff(NOW, 56),
      last3 = w3.out.at(-1)!,
      lo3 = S.tracking.track.lastOn;
    assert(
      asked.length === 1 &&
        step0().lines === bef3 &&
        !step0().walked &&
        asked[0].req.from!.heading == null &&
        last3.off &&
        isOff(last3) &&
        lo3?.i === 0 &&
        Math.abs(lo3.kmIn * 1000 - 60) < 25,
      '3',
    );
    await show(() => new Promise(nothing));
    for (let e = 0; e <= 100; e += 6.5) await fix(e, 0, NOW + e / 1.3);
    let t3b = NOW + 100 / 1.3;
    for (const n of [180, 182]) await fix(250, n, ++t3b);
    assert(S.tracking.track.lastOn?.i === 0 && Math.abs(S.tracking.track.lastOn.kmIn * 1000 - 100) < 10, '3b lastOn');

    await show(() => Promise.reject(Object.assign(new Error('down'), { reason: 'down' })));
    const bef4 = step0().lines,
      w4 = await walkOff(NOW, 56);
    assert(asked.length === 1 && step0().lines === bef4 && isOff(w4.out.at(-1)!), '4 down');
    await runN(40, (k) => fix(60 + k * 1.3, 58, w4.t + k + 1));
    assert(
      asked.length === 2 && asked[1].at - asked[0].at >= 30000 && asked[1].at - asked[0].at <= 32000,
      '4 retry 30s',
    );

    const lost = await pendWalk(),
      { t: lastAccurate } = await walkOff(NOW, 50);
    gpsAt(at(60, 50), lastAccurate + 1, 500);
    assert(LOC.gpsOn(), 'one low-quality fix does not evict a precise one');
    const lostAt = lastAccurate + 90;
    gpsAt(at(60, 50), lostAt + 1, 500);
    TR.trackJourney();
    assert(!S.tracking.track && asked.length === 1, 'GPS lost during the request');
    lost.rej(new Error('down'));
    await imm();
    walkAnswer = async (req) => engineWalk(req);
    await fix(60, 40, lostAt + 2);
    await fix(60, 50, lostAt + 3);
    await fix(60, 52, lostAt + 5);
    assert(asked.length === 1, 'losing GPS does not erase a failed request');
    await fix(60, 54, lostAt + 30);
    await fix(60, 56, lostAt + 32);
    assert(asked.length === 2, 'retried once GPS and the engine have had time to recover');

    await show();
    const w5 = await walkOff(NOW, 50);
    await runN(25, (k) => fix(60 - (k + 1) * 2, 50, w5.t + k + 1));
    assert(asked.length >= 2 && asked[1].at - asked[0].at >= 10000, '5 cooldown');

    const d6 = await pendWalk(),
      bef6 = step0().lines,
      w6 = await walkOff(NOW, 50); // 6: stale answers dropped (walkRev / boarded)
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
    const req6b = asked[0]?.req,
      bef6b = step0().lines;
    clock = DEP * 1000;
    await runN(4, (k) => fix(300, -20 - k * 40, DEP + 10 + 3 * k));
    if (req6b) d6b.res(engineWalk(req6b));
    await imm();
    assert(!!req6b && S.tracking.track!.i === 1 && step0().lines === bef6b, '6b boarded');

    NOW = Math.max(NOW, Math.floor(clock / 1000)) + 3600; // 7: change rerouted, delay & platform move
    const I = at(0, 0),
      Jp = at(300, 0),
      qI = quay('i', I, 'Bern, Rathaus'),
      qJ = quay('j', Jp, 'Bern, Theaterplatz'),
      arr7 = NOW + 300,
      dep7 = arr7 + 600;
    await showJ(
      [
        ride('a', qQ, NOW, qI, arr7),
        walkLeg(WalkKind.TRANSFER, [I, at(100, 0), at(200, 0), Jp], point(I, qI), point(Jp, qJ), arr7, 230),
        ride('b', qJ, dep7, qR, dep7 + 300),
      ],
      R0,
      'Kornhausplatz',
      230,
      300,
      'j3',
    );
    asked.length = 0;
    walkAnswer = async (req) => engineWalk(req);
    const ch = S.journey.steps[1];
    eq(ch.type, 'change');
    await fix(0, 0, arr7 + 5);
    let t7 = arr7 + 5;
    await runN(9, (k) => fix((k + 1) * 6.5, 0, (t7 += 5)));
    await runN(38, (k) => fix(60, 1.3 * (k + 1), ++t7));
    const sp7 = JS.spareOf(ch).s,
      exp7 = dep7 - clock / 1000 - engineWalk(asked[0].req).durationS;
    assert(asked.length === 1 && !!ch.walked && Math.abs(sp7 - exp7) < 15, '7 rerouted');
    const walkedBef = JSON.stringify(ch.walked),
      start7 = ch.lines[0][0],
      nextCall = S.journey.steps[2].s.from as StopCall;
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
    const ag7 = asked.at(-1)!,
      depNow = (dep7 + 120) * 1000;
    assert(
      asked.length === 2 &&
        Math.abs(ll(ag7.req.from!.pos as Coord)[0] - start7[0]) < 1e-7 &&
        ag7.req.to!.quay === 'j2' &&
        ag7.req.time === Math.floor(clock / 1000) &&
        Math.abs(ag7.req.limitS! - (depNow - clock) / 1000) <= 1 &&
        JSON.stringify(ch.walked) === walkedBef &&
        G.lengthKm([ch.lines.at(-1)!.at(-1)!, J2]) < 0.001,
      '7 platform move',
    );
    for (const [e, n] of [
      [150, 60],
      [300, 60],
      [300, 40],
    ])
      await fix(e, n, (t7 += 60));
    const thereAt = ch.got?.at;
    S.journey.via = { title: 'J', lngLat: J2, kanteId: 'st:j', stayS: 900 };
    await fix(300, 41, (t7 += 240));
    const stayed = JS.spareOf(ch).s;
    assert(
      thereAt != null &&
        thereAt >= (t7 - 300) * 1000 &&
        thereAt < (t7 - 240) * 1000 &&
        ch.got?.at === thereAt &&
        Math.round(stayed) === Math.round((depNow - thereAt - 900000) / 1000),
      '7 via stay from arrival',
    );
    await fix(270, 60, (t7 += 5));
    assert(!TR.viaDone() && !TR.viaDone(true), '7 via jump back');
    for (const [e, n] of [
      [280, 75],
      [300, 200],
      [300, 41],
    ])
      await fix(e, n, (t7 += 5));
    assert(ch.got?.at === thereAt && Math.round(JS.spareOf(ch).s) === Math.round(stayed), '7 via jump off & back');
    for (const n of [200, 205, 210, 215]) await fix(300, n, (t7 += 10));
    assert(ch.got?.at === thereAt, '7 via 160m off 30s');
    for (const [e, n] of [
      [340, 40],
      [300, 41],
    ])
      await fix(e, n, (t7 += 30));
    assert(ch.got?.at === thereAt && Math.round(JS.spareOf(ch).s) === Math.round(stayed), '7 via 40m beside');
    clock += 120000;
    assert(!TR.viaDone(), '7 via GPS gone');
    const toJ = ch.lines,
      wasGot = ch.got;
    ch.lines = [[toJ[0][0], at(300, 240)]];
    assert(!TR.viaDone(), '7 via moved 200m');
    ch.got = { at: clock, ll: at(300, 240) };
    assert(
      !TR.viaDone() && Math.round(JS.spareOf(ch).s) === Math.round((depNow - clock - 900000) / 1000),
      '7 via at new end',
    );
    Object.assign(ch, { got: wasGot, lines: toJ });
    S.journey.via = null;
    const eta7 = ch.reroute.eta;
    clock = depNow + 20000;
    for (const [n, dt] of [
      [10, 20],
      [-40, 30],
    ])
      await fix(300, n, depNow / 1000 + dt);
    nextCall.dep = nextCall.aimedDep! + 180;
    R.refineWalks(S.journey.req, true);
    await imm();
    assert(S.tracking.track!.i === 2 && ch.reroute.eta === eta7, '7 boarded preserves eta');

    await show(); // 8-11: sparse off-route, persistent off-route, return before answer, sub-threshold, walk-only
    await runN(10, (k) => fix(k * 6.5, 0, NOW + (k * 6.5) / 1.3));
    const sp8 = await runN(4, (k) => fix(60 + 15 * k, 60, NOW + 60 / 1.3 + 12 * (k + 1)));
    assert(!asked.length && sp8.slice(2).every(isOff), '8a sparse');
    await show(async (req) => engineWalk(req, { approxStart: 1 }));
    const w8b = await walkOff(NOW, 56),
      lat8 = await runN(45, (k) => fix(60 + k * 1.3, 58, w8b.t + k + 1));
    assert(asked.length >= 2 && lat8.every(isOff), '8b stays off');
    const d9 = await pendWalk(),
      bef9 = step0().lines,
      w9 = await walkOff(NOW, 46),
      req9 = asked[0]?.req;
    await fix(60, 20, w9.t + 15);
    await fix(64, 5, w9.t + 26);
    if (req9) d9.res(engineWalk(req9));
    await imm();
    assert(!!req9 && step0().lines === bef9 && !step0().walked, '9 back on way');
    await show();
    await runN(10, (k) => fix(k * 6.5, 0, NOW + (k * 6.5) / 1.3));
    const t10 = NOW + 60 / 1.3;
    const sh10 = [
      await fix(60, 38, t10 + 10),
      await fix(60, 46, t10 + 11),
      await fix(60, 46.5, t10 + 12),
      await fix(60, 47, t10 + 13),
    ];
    assert(asked.length === 1 && noOff(sh10), '10 threshold');
    NOW = Math.max(NOW, Math.floor(clock / 1000)) + 3600;
    const END = at(300, 0);
    await showWalkOnly(NOW, 230, [at(0, 0), at(100, 0), at(200, 0), END], END, 'Kunsthaus');
    asked.length = 0;
    walkAnswer = async (req) => engineWalk(req);
    const w11 = await walkOff(NOW, 50),
      arr11 = S.journey.steps.at(-1)!;
    const left11 = G.lengthKm(step0().lines[0]) * 1000 - (50 - en(step0().lines[0][0])[1]);
    near(step0().reroute.eta, clock + (left11 / 1.3) * 1000, 2000);
    assert(
      asked.length === 1 && !!step0().walked && arr11.type === 'arrive' && arr11.time === step0().reroute.eta,
      '11 walkOnly',
    );
    const on11 = await fix(150, 60, w11.t + 100);
    assert(
      on11.live.startsWith('210 m to Kunsthaus') && Math.abs(arr11.time - (clock + (210 / 1.3) * 1000)) < 2000,
      '11 along',
    );

    let seed = 3; // 12-14: coarse GPS (45m & 80m)
    const wob = () => ((seed = (seed * 16807) % 2147483647) / 2147483647 - 0.5) * 30;
    const coarse = (e: number, n: number, when: number, acc: number) => fix(e + wob(), n + wob(), when, acc);
    const coarseBox = async (acc: number) => {
      await show();
      let tc = NOW;
      return [
        ...(await runN(47, (k) => coarse(k * 1.3, 0, ++tc, acc))),
        ...(await runN(47, (k) => coarse(60, k * 1.3, ++tc, acc))),
        ...(await runN(62, (k) => coarse(60 + k * 1.3, 60, ++tc, acc))),
      ];
    };
    const sh12 = await coarseBox(45);
    assert(asked.length === 1 && en(ll(asked[0].req.from!.pos as Coord))[1] > 35 && noOff(sh12), '12 coarse 45m');
    await show();
    const sh13 = await runN(154, (k) =>
      coarse(k * 1.3, k > 50 && k < 75 ? 50 * Math.sin(((k - 50) / 25) * Math.PI) : 0, NOW + k + 1, 45),
    );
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
    assert(
      !fc15.live.startsWith('Missed') &&
        !tt15.live.startsWith('Missed') &&
        tt15.live.includes('no departure reported yet'),
      '15b late waiting',
    );
    await show();
    busTrip = { liveInfo: { state: LiveState.OBSERVED, observedSeq: 1, observedKind: ObservedKind.DEP } };
    const gone15 = await fix(300, 3, DEP + 100);
    assert(gone15.live.startsWith('Missed') && gone15.live.includes('It left at'), '15c observed');
    for (const [trip, okDt, missDt, tag] of [
      [{ liveInfo: { state: LiveState.PREDICTED } }, 120, 250, '15d'],
      [null, 420, 485, '15e'],
    ] as const) {
      await show();
      busTrip = trip;
      assert(
        !(await fix(150, 0, DEP + okDt)).live.startsWith('Missed') &&
          (await fix(152, 0, DEP + missDt)).live.startsWith('Missed'),
        tag,
      );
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

    // Via station/place navigation, spare time, live-line warnings & askViaDone (17-24)
    const press = (label: string) =>
      toasts
        .at(-1)
        ?.acts.find((a) => a.label === label)
        ?.run();
    const how = (v: unknown) =>
      S.journey.via !== v || vias.length
        ? 'changed'
        : replans.length
          ? 'planned'
          : toasts
                .at(-1)
                ?.acts.map((a) => a.label)
                .join() === 'Yes,No'
            ? 'asked'
            : 'none';
    const call = (id: string) => ({ quay: { stationId: id } }),
      clearV = () => {
        vias.length = toasts.length = replans.length = 0;
      };
    const liveS = (
      depS: number,
      arrS: number,
      name: string,
      q?: { stationId: string; stationName: string },
      extra?: object,
    ) => ({
      from: { ...(q ? { quay: q } : {}), dep: depS, aimedDep: depS, live: true, ...extra },
      to: { ...(q ? { quay: q } : {}), arr: arrS, aimedArr: arrS, live: true },
      line: { name },
      legs: [] as object[],
      live: [],
      stops: [] as object[],
    });
    const LEGS = {
      legs: [{}],
      live: [],
      seqIdx: [
        new Map([
          [0, 0],
          [1, 1],
          [2, 2],
        ]),
      ],
    };
    const vs = [
      { type: 'walk' },
      { type: 'ride', s: { line: {}, ...LEGS, stops: [call('st:a'), call('st:v'), call('st:b')] } },
      { type: 'change', prev: { to: call('st:b') }, next: { from: call('st:b') } },
      { type: 'ride', s: { line: {}, ...LEGS, stops: [call('st:b'), call('st:c')] } },
      { type: 'walk', final: true },
      { type: 'arrive' },
    ];
    deepEq(
      [
        JS.viaStep(vs, 'st:v'),
        JS.viaStep(vs, 'st:b'),
        JS.viaStep(vs, 'st:a'),
        JS.viaStep(vs, 'st:c'),
        JS.viaStep(vs, 'st:x'),
      ],
      [{ i: 1, k: 1 }, { i: 2 }, { i: 1, k: 0 }, { i: 3, k: 1 }, null],
    );
    deepEq(
      JS.viaStep(
        [
          { type: 'ride', s: { stops: [call('st:a'), call('st:b')] } },
          {
            type: 'change',
            prev: { to: call('st:b') },
            next: { from: call('st:d') },
            engineWalks: [{ to: call('st:w') }, { to: call('st:d') }],
          },
          { type: 'ride', s: { stops: [call('st:d'), call('st:e')] } },
          { type: 'arrive' },
        ],
        'st:w',
      ),
      { i: 1 },
    );
    eq(
      JS.viaStep(
        [
          { type: 'ride', s: { stops: [call('st:a'), { ...call('st:v'), skipped: true }, call('st:b')] } },
          { type: 'arrive' },
        ],
        'st:v',
      ),
      null,
    );
    const mark = (station: string) => {
      S.journey.via = { kanteId: station, stayS: 0 };
      const m = JS.viaMark(vs);
      S.journey.via = null;
      return m;
    };
    deepEq(
      [mark('st:v'), mark('st:a'), mark('st:c'), mark('st:b'), mark('st:x')],
      [
        { i: 1, seated: true, after: true },
        { i: 1, seated: false, after: false },
        { i: 3, seated: false, after: true },
        { i: 2, seated: false, after: false },
        null,
      ],
    );
    const lineV: LngLat[] = [
      [0, 0],
      [0.01, 0],
      [0.02, 0],
    ];
    Object.assign(vs[1], { path: lineV, stops: lineV, stopIdx: [0, 1, 2], pathIdx: [0, 1, 2] });
    Object.assign(vs[3], { path: [lineV[0], lineV[1]], stops: [lineV[0], lineV[1]], stopIdx: [0, 1], pathIdx: [0, 1] });
    const past = (st: string, i: number, kmIn = 0) => JS.viaNow(vs, st, 0, { i, kmIn }).behind;
    assert(
      !past('st:v', 0) &&
        !past('st:v', 1, 1.0) &&
        past('st:v', 1, 1.1) &&
        past('st:v', 3) &&
        !past('st:b', 2, 0.1) &&
        !past('st:b', 3, 0.1) &&
        past('st:b', 3, 0.15) &&
        past('st:b', 4) &&
        !past('st:a', 1, 0.08) &&
        past('st:a', 1, 0.15) &&
        !past('st:c', 3, 99) &&
        !past('st:c', 4),
      'viaNow behind',
    );
    Object.assign(vs[3], { t1: 1, got: { at: 1, ll: lineV[1] } });
    assert(past('st:c', 4) && !past('st:x', 4) && !JS.viaNow(vs, 'st:b', 0, null).behind, 'viaNow left');
    delete (vs[3] as { got?: object }).got;

    const T = 1_800_000_000_000,
      MIN = 60000;
    Object.assign(vs[0], {
      t0: T - 10 * MIN,
      t1: T,
      lines: [
        [
          [0, -0.01],
          [0, 0],
        ],
      ],
    });
    Object.assign(vs[1], { t0: T + 30 * MIN, t1: T + 60 * MIN });
    Object.assign(vs[2], { t0: T + 60 * MIN, t1: T + 65 * MIN, walkMin: 5 });
    Object.assign(vs[3], { t0: T + 95 * MIN, t1: T + 120 * MIN });
    const vAt = (st: string, i: number | null, now: number) =>
      JS.viaNow(vs, st, 1800, i == null ? null : { i, kmIn: 0 }, now).at;
    eq([vAt('st:a', 0, T + 20 * MIN), vAt('st:a', 1, T + 20 * MIN)], [null, T]);
    (vs[0] as { seen?: number }).seen = T + 15 * MIN;
    eq([vAt('st:a', 1, T + 20 * MIN), vAt('st:a', null, T + 20 * MIN)], [T + 15 * MIN, T + 15 * MIN]);
    delete (vs[0] as { seen?: number }).seen;
    Object.assign(vs[0], { got: { at: T, ll: [0, 0] } });
    eq([vAt('st:a', 0, T - 5 * MIN), vAt('st:a', 1, T + 20 * MIN), vAt('st:a', null, T + 20 * MIN)], [null, T, T]);
    Object.assign(vs[0], {
      lines: [
        [
          [0, -0.01],
          [0, 0.002],
        ],
      ],
    });
    eq(vAt('st:a', 1, T + 20 * MIN), T);
    eq([vAt('st:b', 1, T + 80.5 * MIN), vAt('st:b', 2, T + 80.5 * MIN)], [null, T + 60 * MIN]);
    (vs[1] as { seen?: number }).seen = T + 70 * MIN;
    eq(vAt('st:b', 2, T + 80.5 * MIN), T + 70 * MIN);
    delete (vs[1] as { seen?: number }).seen;
    Object.assign(vs[1], { got: { at: T + 60 * MIN, ll: lineV[2] } });
    eq(
      [vAt('st:b', 2, T + 80.5 * MIN), vAt('st:b', 1, T + 59 * MIN), vAt('st:b', null, T + 80.5 * MIN)],
      [T + 60 * MIN, null, T + 60 * MIN],
    );
    eq([vAt('st:c', 3, T + 125 * MIN), vAt('st:c', 4, T + 125 * MIN)], [null, T + 120 * MIN]);
    Object.assign(vs[3], { got: { at: T + 120 * MIN, ll: lineV[1] } });
    Object.assign(vs[4], { t0: T + 150 * MIN, engineWalks: [{ waitS: 1800 }] });
    const atC = { i: 4, kmIn: 0.04 };
    assert(
      !JS.viaNow(vs, 'st:c', 1800, atC, T + 130 * MIN).behind &&
        JS.viaNow(vs, 'st:c', 1800, atC, T + 150 * MIN).behind &&
        !JS.viaNow(vs, 'st:c', 1800, { i: 4, kmIn: 0.3 }, T + 130 * MIN, [0.0101, 0]).behind &&
        JS.viaNow(vs, 'st:c', 1800, { i: 4, kmIn: 0.1 }, T + 130 * MIN, [0.0131, 0]).behind,
      'viaNow st:c stay & dist',
    );
    (vs[3] as unknown as { got: { at: number } }).got.at = T + 130 * MIN;
    assert(
      JS.viaNow(vs, 'st:c', 1800, atC, T + 135 * MIN).at === T + 130 * MIN &&
        !JS.viaNow(vs, 'st:c', 1800, atC, T + 155 * MIN).behind,
      'st:c late',
    );
    const fromVia = [
      {
        type: 'ride',
        s: { line: {}, legs: [], stops: [call('st:a'), call('st:b')] },
        t0: T + 30 * MIN,
        t1: T + 60 * MIN,
        path: lineV,
        stops: lineV,
        stopIdx: [0, 1],
        pathIdx: [0, 2],
      },
      { type: 'arrive' },
    ];
    assert(
      !JS.viaNow(fromVia, 'st:a', 1200, { i: 0, kmIn: 0 }).behind &&
        JS.viaNow(fromVia, 'st:a', 1200, { i: 0, kmIn: 0 }, T + 15 * MIN).at === T + 10 * MIN,
      'fromVia',
    );

    const chgV = {
      type: 'change',
      prev: { to: { ...call('st:b'), arr: T / 1000 } },
      next: { from: { ...call('st:b'), dep: T / 1000 + 1800 } },
      walkS: 120,
      walkMin: 2,
    };
    eq(JS.spareOf(chgV).s, 1680);
    S.journey.via = { kanteId: 'st:b', stayS: 1200 };
    eq(JS.spareOf(chgV).s, 480);
    S.journey.via = null;
    const rTail = { from: { dep: T / 1000 }, to: { arr: T / 1000 + 600 } };
    const tailV = [
      { type: 'ride', s: rTail },
      { type: 'walk', final: true, from: rTail, walkS: 300, min: 5, engineWalks: [{ waitS: 1800 }] },
      { type: 'arrive' },
    ];
    JS.applyLiveTimes(tailV);
    eq([(tailV[1] as { t0?: number }).t0, (tailV[2] as { time?: number }).time], [T + 40 * MIN, T + 45 * MIN]);

    // Via place (TO_VIA / FROM_VIA), viaSpareOf, liveParts & replan
    const pv = [
      {
        type: 'ride',
        s: { line: {}, legs: [], stops: [call('st:a'), call('st:b')] },
        t0: T,
        t1: T + 20 * MIN,
        path: [at(0, -1000), at(0, 0)],
        stops: [at(0, -1000), at(0, 0)],
        stopIdx: [0, 1],
        pathIdx: [0, 1],
      },
      {
        type: 'walk',
        via: 'to',
        t0: T + 20 * MIN,
        t1: T + 25 * MIN,
        lines: [
          [
            [0, -0.002],
            [0, 0],
          ],
        ],
      },
      { type: 'walk', via: 'from', t0: T + 55 * MIN, t1: T + 60 * MIN },
      {
        type: 'ride',
        s: { line: {}, legs: [], stops: [call('st:c'), call('st:d')] },
        t0: T + 65 * MIN,
        t1: T + 90 * MIN,
        path: [
          [0, 0],
          [0, 0.01],
        ],
        stops: [
          [0, 0],
          [0, 0.01],
        ],
        stopIdx: [0, 1],
        pathIdx: [0, 1],
      },
      { type: 'arrive' },
    ];
    deepEq(
      [JS.viaStep(pv), JS.viaStep(pv, 'st:b'), JS.viaStep([pv[0], pv[2], pv[3]]), JS.viaStep([pv[0], pv[3]])],
      [{ i: 1, walk: 'to' }, { i: 1, walk: 'to' }, { i: 1, walk: 'from' }, null],
    );
    const pvAt = (i: number, kmIn: number, m: number, here: LngLat | null = null) =>
      JS.viaNow(pv, undefined, 1800, { i, kmIn }, T + m * MIN, here);
    (pv[1] as { seen?: number }).seen = T + 38 * MIN;
    assert(
      !pvAt(2, 0, 38).behind &&
        pvAt(2, 0, 40).at === T + 38 * MIN &&
        !pvAt(2, 0.2, 57).behind &&
        pvAt(3, 0, 60).behind &&
        pvAt(2, 0, 68).behind,
      'pv seen',
    );
    delete (pv[1] as { seen?: number }).seen;
    assert(pvAt(3, 0.15, 60).behind, 'pv rode');
    Object.assign(pv[1], { got: { at: T + 25 * MIN, ll: [0, 0] } });
    assert(
      !pvAt(1, 0.4, 40).behind &&
        !pvAt(2, 0, 40).behind &&
        pvAt(2, 0, 55).behind &&
        pvAt(2, 0.1, 40, [0, 0.002]).behind &&
        !pvAt(2, 0.15, 40, [0, 0.0002]).behind &&
        pvAt(2, 0, 35).at === T + 25 * MIN &&
        JS.viaNow(pv, undefined, 1800, null, T + 35 * MIN).at === T + 25 * MIN,
      'pv got',
    );
    delete (pv[1] as { got?: object }).got;
    const fromOnly = [{ type: 'walk', via: 'from', t0: T + 30 * MIN, t1: T + 35 * MIN }, { type: 'arrive' }];
    assert(
      JS.viaNow([pv[0], pv[2], pv[3]], undefined, 1800, { i: 0, kmIn: 0.1 }, T + 30 * MIN).at === null &&
        JS.viaNow([pv[0], pv[2], pv[3]], undefined, 1800, { i: 1, kmIn: 0 }, T + 30 * MIN).at === T + 20 * MIN &&
        !JS.viaNow([pv[0], pv[2], pv[3]], undefined, 1800, { i: 1, kmIn: 0.153 }, T + 30 * MIN, [0, 0.002]).behind &&
        JS.viaNow(fromOnly, undefined, 1200, { i: 0, kmIn: 0 }, T + 15 * MIN).at === T + 10 * MIN,
      'pv ride/pa',
    );

    const PIN_VIA = { title: 'Pin', lngLat: [7.5, 46.9], stayS: 1800 };
    S.journey.via = PIN_VIA;
    const lateR = { from: { dep: T / 1000 }, to: { arr: T / 1000 + 1500 } };
    const tv = [
      { type: 'ride', s: lateR },
      { type: 'walk', via: 'to', from: lateR, walkS: 300, min: 5, engineWalks: [{}] },
      { type: 'walk', via: 'from', final: true, from: null, t0: T + 55 * MIN, t1: T + 60 * MIN, min: 5 },
      { type: 'arrive' },
    ] as Record<string, unknown>[];
    JS.applyLiveTimes(tv);
    eq([tv[1].t0, tv[1].t1, tv[2].t0, tv[3].time], [T + 25 * MIN, T + 30 * MIN, T + 60 * MIN, T + 65 * MIN]);
    Object.assign(tv[1], {
      reroute: { eta: T + 40 * MIN, sPerM: 1 },
      lines: [[at(0, -100), at(0, 0)]],
      got: { at: T + 25 * MIN, ll: at(0, 0) },
    });
    JS.applyLiveTimes(tv);
    eq([tv[2].t0, tv[2].t1, tv[3].time], [T + 55 * MIN, T + 60 * MIN, T + 60 * MIN]);

    const r1 = { from: { dep: T / 1000 }, to: { arr: T / 1000 + 1200 }, line: { name: 'S2' }, legs: [], stops: [] };
    const r2 = {
      from: { dep: T / 1000 + 62 * 60, quay: { stationName: 'Zytglogge' } },
      to: { arr: T / 1000 + 90 * 60 },
      line: { name: 'B9' },
      legs: [],
      stops: [],
    };
    const undrawn = { path: [], stops: [], stopIdx: [], pathIdx: [] };
    const on = [
      { type: 'ride', s: r1, ...undrawn },
      { type: 'walk', via: 'to', from: r1, walkS: 300, min: 5 },
      {
        type: 'walk',
        via: 'from',
        walkS: 300,
        min: 5,
        t0: T + 55 * MIN,
        t1: T + 60 * MIN,
        engineWalks: [{ arr: T / 1000 + 3600 }],
      },
      { type: 'ride', s: r2, ...undrawn },
      { type: 'arrive' },
    ] as Record<string, unknown>[];
    on[2].nextRide = on[3];
    JS.applyLiveTimes(on);
    eq(
      [on[2].t0, on[2].t1, JS.viaSpareOf(on, 2)?.s, JS.viaSpareOf(on, 2)?.level],
      [T + 55 * MIN, T + 60 * MIN, 120, 'ok'],
    );
    Object.assign(on[1], {
      reroute: { eta: T + 64 * MIN, sPerM: 1 },
      lines: [[at(0, -100), at(0, 0)]],
      got: { at: T + 30 * MIN, ll: at(0, 0) },
    });
    JS.applyLiveTimes(on);
    S.journey.steps = on;
    S.tracking.geoVersion++;
    S.tracking.track = null;
    const durLp = LL.liveParts(T + 40 * MIN),
      aftLp = LL.liveParts(T + 63 * MIN);
    const noTime = (lp: ReturnType<typeof LL.liveParts>, stop = 'Zytglogge') =>
      !!lp?.parts.join('').startsWith(`Not enough time to change at ${stop}`);
    assert(
      JS.viaSpareOf(on, 2)?.level === 'missed' &&
        durLp?.kind === 'off' &&
        noTime(durLp) &&
        !(aftLp?.kind === 'off' && noTime(aftLp)),
      'viaSpare missed window',
    );
    Object.assign(on[1], { reroute: undefined, got: undefined });
    assert(JS.viaSpareOf(on, 3) === null && JS.viaSpareOf(on, 1) === null, 'only via walk');
    r1.to.arr += 300;
    JS.applyLiveTimes(on);
    eq([on[2].t0, on[2].t1, JS.viaSpareOf(on, 2)?.s], [T + 60 * MIN, T + 65 * MIN, -180]);
    const was0 = clock;
    const setGps = (p: LngLat, ms: number, tr: object | null) => {
      clock = ms;
      follow = nothing;
      // These independent journey snapshots deliberately jump backwards in time.
      LOC.onPosition({ coords: { longitude: p[0], latitude: p[1], accuracy: 10 }, timestamp: clock, simulated: true });
      follow = () => TR.trackJourney();
      S.tracking.track = tr;
    };
    const trAt = (i: number, kmIn = 0, off = false, lastOn?: { i: number; kmIn: number }) => ({
      i,
      kmIn,
      km: kmIn,
      d: 0,
      off,
      ...(lastOn ? { lastOn } : {}),
    });
    on[2].lines = [[at(0, 0), at(0, 300)]];
    S.tracking.geoVersion++;
    setGps(O, T + 35 * MIN, trAt(2, 0.005));
    assert(noTime(LL.liveParts(clock)), 'noSign missed');
    on[1].got = { at: T + 30 * MIN, ll: at(0, 0) };
    JS.applyLiveTimes(on);
    assert(noTime(LL.liveParts(clock)), 'justPast missed');
    r1.to.arr -= 300;
    on[1].got = { at: T + 25 * MIN, ll: at(0, 0) };
    JS.applyLiveTimes(on);
    eq(LL.liveParts(clock)?.rest, `${Math.round(27 * 60 - 1200 - 295 / (4.68 / 3.6))} s spare`);
    Object.assign(on[1], { got: undefined, seen: T + 34 * MIN });
    JS.applyLiveTimes(on);
    assert(noTime(LL.liveParts(clock)), 'unsure missed');
    on[1].seen = undefined;
    r1.to.arr += 300;
    JS.applyLiveTimes(on);
    [S.tracking.track, clock] = [null, was0];

    // Boarded right at via place (ride, walk:to, ride) & missedRide
    S.journey.via = { ...PIN_VIA, stayS: 300 };
    const a1 = { from: { dep: T / 1000 }, to: { arr: T / 1000 + 600 }, line: { name: 'S2' }, legs: [], stops: [] };
    const a2 = {
      from: { dep: T / 1000 + 1200, quay: { stationName: 'Bahnhof' } },
      to: { arr: T / 1000 + 2400 },
      line: { name: 'S1' },
      legs: [] as object[],
      stops: [],
      live: [],
    };
    const direct = [
      { type: 'ride', s: a1, ...undrawn },
      { type: 'walk', via: 'to', from: a1, walkS: 120, min: 2 },
      { type: 'ride', s: a2, ...undrawn },
      { type: 'arrive' },
    ] as Record<string, unknown>[];
    JS.applyLiveTimes(direct);
    eq(JS.viaSpareOf(direct, 1)?.s, 180);
    Object.assign(direct[1], {
      reroute: { eta: T + 16 * MIN, sPerM: 1 },
      lines: [[at(0, -100), at(0, 0)]],
      got: { at: T + 13 * MIN, ll: at(0, 0) },
    });
    JS.applyLiveTimes(direct);
    eq(JS.viaSpareOf(direct, 1)?.s, 120);
    Object.assign(direct[1], { reroute: undefined, got: undefined });
    a1.to.arr += 300;
    JS.applyLiveTimes(direct);
    eq(JS.viaSpareOf(direct, 1)?.s, -120);
    S.journey.steps = direct;
    assert(noTime(LL.liveParts(T + 5 * MIN), 'Bahnhof'), 'direct head2');
    setGps(O, T + 16 * MIN, trAt(1));
    assert(noTime(LL.liveParts(clock), 'Bahnhof'), 'direct on walk');
    S.tracking.track = null;
    a1.to.arr += 240;
    JS.applyLiveTimes(direct);
    assert(
      LL.liveParts(T + 20 * MIN + 30000)?.kind === 'off' && LL.liveParts(T + 24 * MIN)?.kind === 'off',
      'direct during stay',
    );
    a2.legs = [{ from: { seq: 1 } }];
    busTrip = { liveInfo: { observedSeq: 2, state: LiveState.PREDICTED } };
    setGps(O, T + 21 * MIN + 40000, null);
    assert(
      TR.missedRide({ i: 1, kmIn: 0 }, clock) === direct[2] &&
        TR.missedRide({ i: 1, kmIn: 0 }, T + 20 * MIN + 60000) === null,
      'direct missedRide',
    );
    [busTrip, clock, S.journey.steps, S.journey.via] = [null, was0, on, PIN_VIA];
    r1.to.arr += 3000;
    JS.applyLiveTimes(on);
    assert(
      !JS.viaNow(on, undefined, 1800, { i: 0, kmIn: 0 }, T + 70 * MIN).behind &&
        (on[2].t0 as number) > (on[0].t1 as number),
      'far later',
    );

    // Replan & onBoard with via + lost GPS + broken via change
    Object.assign(S.journey, {
      dest: { title: 'Kunsthaus', lngLat: PIN },
      steps: pv.map((st) =>
        st.type === 'ride' ? { ...st, ...undrawn } : st.via === 'to' ? { ...st, lines: [[at(0, -250), at(0, 0)]] } : st,
      ),
    });
    S.searchState.tripStart = S.tracking.track = null;
    const replanAt = (v: object, m: number, tr: object | null = trAt(2), fixAt: LngLat = O) => {
      S.journey.via = v;
      clearV();
      setGps(fixAt, T + m * MIN, tr);
      LL.replan();
      return how(v);
    };
    const stV = { ...PIN_VIA, kanteId: 'st:b' },
      hereV = { ...PIN_VIA, lngLat: at(0, 0) };
    assert(
      replanAt(PIN_VIA, 22, trAt(1)) === 'planned' && replanAt(PIN_VIA, 35, trAt(1)) === 'planned',
      'replan walking there',
    );
    (S.journey.steps[1] as { seen?: number }).seen = T + 34 * MIN;
    assert(
      replanAt(PIN_VIA, 35, trAt(2), at(0, 60)) === 'planned' && replanAt(stV, 35, trAt(2), at(0, 60)) === 'planned',
      'replan seen',
    );
    delete (S.journey.steps[1] as { seen?: number }).seen;
    assert(
      replanAt(hereV, 35, trAt(2), at(0, 5)) === 'planned' && replanAt(hereV, 37, trAt(2), at(0, 20)) === 'planned',
      'replan close',
    );
    S.searchState.tripStart = { title: 'Start', lngLat: at(0, 0) };
    assert(replanAt(PIN_VIA, 35, null) === 'planned' && replanAt(stV, 35, null) === 'planned', 'replan picked start');
    S.searchState.tripStart = null;
    assert(
      replanAt(stV, 35, trAt(1, 0, true, { i: 1, kmIn: 0.24 })) === 'planned' &&
        replanAt(PIN_VIA, 35, trAt(1, 0, true, { i: 0, kmIn: 0 })) === 'planned' &&
        replanAt(PIN_VIA, 35, trAt(1, 0, true)) === 'planned',
      'replan off route',
    );
    (S.journey.steps[1] as { got?: object }).got = { at: T + 25 * MIN, ll: at(0, 0) };
    assert(
      replanAt(PIN_VIA, 35) === 'planned' &&
        replanAt(stV, 35) === 'planned' &&
        replanAt(PIN_VIA, 35, trAt(1, 0, true, { i: 2, kmIn: 0 })) === 'planned',
      'replan got',
    );
    const onBoard = (v: object, m: number, tr: object | null, p: LngLat = O) => {
      S.journey.via = v;
      setGps(p, T + m * MIN, tr);
      return TR.viaDone(true) ? null : v;
    };
    assert(
      onBoard(PIN_VIA, 35, trAt(2)) === null && onBoard(stV, 35, trAt(2)) === stV && onBoard(stV, 60, trAt(2)) === null,
      'onBoard got',
    );
    delete (S.journey.steps[1] as { got?: object }).got;
    assert(
      onBoard(PIN_VIA, 60, trAt(0, 0, true, { i: 0, kmIn: 0 })) === PIN_VIA &&
        onBoard(PIN_VIA, 22, trAt(2)) === PIN_VIA &&
        onBoard(PIN_VIA, 60, trAt(1, 0, true), PIN_VIA.lngLat as LngLat) === PIN_VIA,
      'onBoard not got',
    );
    [S.tracking.track, clock, S.journey.via] = [null, was0, null];

    // Live line short of walk end, GPS lost on board before seated via, broken change at via station, 17-24
    const T2 = T + 100 * MIN;
    const rA = {
      type: 'ride',
      t0: T2 + 45 * MIN,
      t1: T2 + 60 * MIN,
      path: [],
      s: {
        stops: [call('st:a'), call('st:b')],
        from: { quay: { stationId: 'st:a' }, dep: (T2 + 45 * MIN) / 1000 },
        to: call('st:b'),
        line: { name: 'S1' },
        legs: [],
      },
    };
    const wA = { type: 'walk', lines: [[at(0, -100), at(0, 0)]], t0: T2, t1: T2 + 10 * MIN, nextRide: rA };
    Object.assign(S.journey, {
      steps: [wA, rA, { type: 'arrive' }],
      via: { title: 'A', lngLat: at(0, 20), kanteId: 'st:a', stayS: 1800 },
    });
    S.tracking.geoVersion++;
    setGps(at(0, 0), T2 + 20 * MIN, trAt(0, 0.06));
    assert(LL.liveParts(clock)?.kind === 'gps' && !LL.liveParts(clock)?.rest, 'live short of walk end');
    (wA as { got?: object }).got = { at: T2 + 10 * MIN, ll: at(0, 0) };
    eq(LL.liveParts(clock)?.rest, `${Math.round(25 * 60 - 1200 - 40 / (4.68 / 3.6))} s spare`);

    const T3 = T + 300 * MIN,
      path3 = [at(0, 0), at(0, 1500), at(0, 3000)];
    S.journey.steps = [
      {
        type: 'ride',
        stops: path3,
        stopIdx: [0, 1, 2],
        pathIdx: [0, 1, 2],
        t0: T3,
        t1: T3 + 10 * MIN,
        path: path3,
        s: {
          stops: [call('st:a'), call('st:v'), call('st:b')],
          from: call('st:a'),
          to: call('st:b'),
          line: { name: 'S1' },
          ...LEGS,
        },
      },
      { type: 'arrive' },
    ];
    S.tracking.geoVersion++;
    const v3 = { title: 'V', lngLat: at(0, 1500), kanteId: 'st:v', stayS: 0 };
    for (const sLost of [14, 16]) {
      S.journey.via = v3;
      clearV();
      setGps([path3[0][0], path3[0][1] + 1000 / KY], T3 + 12 * MIN, trAt(0, 1));
      clock += sLost * 1000;
      assert(!TR.viaDone(true), `lost ${sLost}s onBoard`);
      LL.replan();
      eq(how(v3), 'planned');
    }

    const T4 = T + 500 * MIN,
      s4 = T4 / 1000,
      qb = { stationId: 'st:b', stationName: 'Bahnhof' };
    const s41 = {
      from: { dep: s4 - 1200 },
      to: { quay: qb, arr: s4 + 1200, aimedArr: s4, live: true },
      line: { name: 'S1' },
      legs: [],
    };
    const s42 = liveS(s4 + 1800, s4 + 3000, 'S2', qb);
    s42.stops = [s42.from, s42.to];
    S.journey.steps = [
      { type: 'ride', s: s41, t0: T4 - 20 * MIN, t1: T4 + 20 * MIN, path: [] },
      { type: 'change', prev: s41, next: s42, walkS: 120, walkMin: 2, t0: T4 + 20 * MIN, t1: T4 + 22 * MIN },
      { type: 'ride', s: s42, t0: T4 + 30 * MIN, t1: T4 + 50 * MIN, path: [] },
      { type: 'arrive' },
    ];
    S.journey.via = { title: 'Bahnhof', lngLat: at(0, 0), kanteId: 'st:b', stayS: 900 };
    S.tracking.track = null;
    const saidB = (m: number) => {
      const lp = LL.liveParts(T4 + m * MIN);
      return lp?.kind === 'off' && lp.replan === true && noTime(lp, 'Bahnhof');
    };
    assert(!saidB(25), 'too short for the stay, but the engine has not said so yet');
    /** The engine says that there is too little time for the stay. */
    const tooShort = (rides: object[], spareS: number) =>
      say(
        { parts: rides.map((s) => Object.assign(s, { type: 'ride' })) },
        {},
        [],
        [{ level: ChangeLevel.MISSED, spareS, missedOverS: spareS, stayS: 900 }],
      );
    tooShort([s41, s42], -420);
    assert(saidB(25) && saidB(30) && saidB(34) && !saidB(36), 'broken via change window');
    const lateR4 = liveS(s4 - 1200, s4, 'S1', qb),
      outR4 = liveS(s4 + 600, s4 + 1800, 'S2', qb);
    outR4.stops = [outR4.from, outR4.to];
    tooShort([lateR4, outR4], -300);
    const r4L = {
      type: 'ride',
      s: lateR4,
      t0: T4 - 20 * MIN,
      t1: T4,
      path: [],
      got: { at: T4 + 5 * MIN, ll: at(0, 0) },
    };
    S.journey.steps = [
      r4L,
      { type: 'change', prev: lateR4, next: outR4, walkS: 0, walkMin: 0, t0: T4, t1: T4, prevRide: r4L },
      { type: 'ride', s: outR4, t0: T4 + 10 * MIN, t1: T4 + 30 * MIN, path: [] },
      { type: 'arrive' },
    ];
    assert(
      saidB(12) &&
        saidB(17) &&
        !saidB(21) &&
        JS.viaNow(S.journey.steps, 'st:b', 900, null, T4 + 17 * MIN).at === T4 + 5 * MIN,
      'broken via change late got',
    );
    S.journey.via = null;

    // 18 & 20 & 21 & 22 & 23 & 24
    await show();
    let firstNear = 0;
    for (let e = 0; e <= 300; e += 6.5) {
      const s = await fix(e, 0, NOW + e / 1.3);
      if (e === 260) assert(s.i === 0 && !step0().got, '18 40m short');
      if (!firstNear && 300 - e < 30) firstNear = clock;
    }
    assert(step0().got?.at === firstNear && G.lengthKm([step0().got.ll, Q]) < 0.001, '18 walk got');
    await fix(260, 0, NOW + 300 / 1.3 + 5);
    eq(step0().got?.at, firstNear);
    const bus18 = S.journey.steps[1];
    for (let k = 0; k <= 8; k++) await fix(300, -50 * k, DEP + 30 * k);
    assert(S.tracking.track.i === 1 && !bus18.got, '18 on bus');
    await fix(300, -460, DEP + 290);
    assert(bus18.got?.at === (DEP + 290) * 1000 && G.lengthKm([bus18.got.ll, R0]) < 0.01, '18 bus got');

    clock = Math.max(clock, LOC.fixTime()) + 60000;
    const T19 = Math.floor(clock / 60000) * 60000 - 12 * MIN,
      s19 = T19 / 1000,
      qv19 = { stationId: 'st:v', stationName: 'Bahnhof' };
    const s19a = liveS(s19 - 1200, s19, 'S1', qv19),
      s19b = liveS(s19 + 600, s19 + 1800, 'S2', qv19, { seq: 1 });
    Object.assign(s19b, {
      legs: [{ from: { seq: 1 } }],
      live: [],
      seqIdx: [
        new Map([
          [1, 0],
          [2, 1],
        ]),
      ],
    });
    s19b.stops = [s19b.from, s19b.to];
    const r19a = { type: 'ride', s: s19a, t0: T19 - 20 * MIN, t1: T19, path: [], got: { at: T19, ll: at(0, 0) } };
    const r19b = {
      type: 'ride',
      s: s19b,
      t0: T19 + 10 * MIN,
      t1: T19 + 30 * MIN,
      path: [at(0, 0), at(0, 1000)],
      stops: [at(0, 0), at(0, 1000)],
      stopIdx: [0, 1],
      pathIdx: [0, 1],
    };
    const v19 = { title: 'Bahnhof', lngLat: at(0, 0), kanteId: 'st:v', stayS: 900 };
    Object.assign(S.journey, {
      steps: [
        r19a,
        {
          type: 'change',
          prev: s19a,
          next: s19b,
          walkS: 0,
          walkMin: 0,
          t0: T19,
          t1: T19,
          prevRide: r19a,
          nextRide: r19b,
        },
        r19b,
        { type: 'arrive' },
      ],
      via: v19,
    });
    S.tracking.geoVersion++;
    busTrip = { liveInfo: { observedSeq: 2, state: LiveState.PREDICTED } };
    setGps(at(0, 60), clock, trAt(2, 0.06));
    assert(TR.missedRide(S.tracking.track, clock) === r19b && !TR.viaDone(), '19 missed on platform');
    S.tracking.track = trAt(2, 0.15);
    assert(TR.missedRide(S.tracking.track, clock) === null && TR.viaDone(), '19 on board');
    [busTrip, S.tracking.track] = [null, trAt(2, 0.12)];
    clearV();
    LL.replan();
    assert(TR.viaDone() && !vias.length && !replans.length, '24 asked');
    press('No');
    assert(S.journey.via === v19 && v19.stayS === 900 && replans.length === 1, '24 No keeps via');
    S.tracking.track = S.journey.via = null;

    await show();
    S.journey.via = { title: 'Zytglogge', lngLat: Q, kanteId: 'st:q', stayS: 600 };
    for (let e = 0; e <= 200; e += 6.5) await fix(e, 0, NOW + e / 1.3);
    const t20 = step0().t1;
    await fix(300, 0, t20 / 1000 + 300);
    assert(step0().got?.at === t20 && !TR.viaDone(), '20 gap');
    for (let k = 1; k <= 4; k++) await fix(300, 100, t20 / 1000 + 300 + 10 * k);
    await fix(300, 2, t20 / 1000 + 350);
    assert(step0().got?.at === t20 && !TR.viaDone(), '20 wander');
    await fix(300, 300, t20 / 1000 + 420);
    await fix(305, 300, t20 / 1000 + 425);
    const off20 = TR.viaDone();
    await fix(310, 300, t20 / 1000 + 610);
    assert(S.tracking.track.off && !off20 && TR.viaDone(), '20 off & stay over');
    for (const train of [true, false]) {
      await show();
      const r = S.journey.steps[1];
      r.s.line.category = train ? 'S' : 'B';
      S.journey.via = { title: 'Kornhausplatz', lngLat: R0, kanteId: 'st:r', stayS: 600 };
      for (let k = 0; k <= 6; k++) await fix(300, -60 * k, DEP + 30 * k);
      await fix(300, -420, DEP + 300);
      await fix(301, -420, DEP + 360);
      assert(train ? r.got?.at === r.t1 && !TR.viaDone() : !r.got && !TR.viaDone(), `20 ${train ? 'train' : 'bus'}`);
    }
    S.journey.via = null;

    const showVia = async (toG: LngLat[], fromG: LngLat[]) => {
      NOW = Math.max(NOW, Math.floor(clock / 1000)) + 3600;
      const Vp = toG.at(-1)!,
        Qx = fromG.at(-1)!,
        Rx = at(en(Qx)[0], en(Qx)[1] - 500),
        qQx = quay('q', Qx, 'Bern, Zytglogge');
      const toS = Math.round((G.lengthKm(toG) * 1000) / 1.3),
        fromS = Math.round((G.lengthKm(fromG) * 1000) / 1.3),
        fromDep = NOW + toS + 900;
      DEP = fromDep + fromS + 120;
      const v = { title: 'Pin', lngLat: Vp, stayS: 900 };
      S.journey.via = v;
      await showJ(
        [
          walkLeg(WalkKind.TO_VIA, toG, point(toG[0]), point(Vp), NOW, toS),
          walkLeg(WalkKind.FROM_VIA, fromG, point(Vp), point(Qx, qQx), fromDep, fromS),
          ride('10', qQx, DEP, quay('r', Rx, 'Bern, Kornhausplatz'), DEP + 300),
        ],
        Rx,
        'Kornhausplatz',
        250,
        320,
      );
      S.journey.via = v;
      walkAnswer = () => Promise.reject(new Error('down'));
      return S.journey.steps;
    };
    const V21 = at(200, 0),
      toV21 = [at(0, 0), at(100, 0), V21],
      north21 = [V21, at(200, 100), at(200, 200)];
    let st21 = await showVia(toV21, north21),
      t21 = NOW;
    for (let e = 0; e <= 168; e += 6.5) await fix(e, 0, (t21 = NOW + e / 1.3));
    const sh21 = t21;
    await fix(200, 4, (t21 += 25));
    for (let n = 10; n <= 200; n += 10) await fix(200, n, (t21 += 7.7));
    assert(
      !!st21[0].got && st21[0].got.at >= sh21 * 1000 && st21[0].got.at <= (sh21 + 25) * 1000 && TR.viaDone(),
      '21 past without fix at it',
    );

    const askV = () => (clearV(), LL.replan(), toasts.at(-1));
    const askedV = (q: (typeof toasts)[number] | undefined) =>
      !!q &&
      JSON.stringify(q.text) === JSON.stringify(['Have you been to', { asIs: 'Pin?' }]) &&
      q.acts.map((a) => a.label).join() === 'Yes,No' &&
      !vias.length &&
      !replans.length;
    st21 = await showVia(toV21, north21);
    const pin0 = { ...S.journey.via, stayS: 0 };
    S.journey.via = pin0;
    await fix(0, 0, (t21 = NOW));
    clock = st21[0].t1 + 120000;
    assert(!askedV(askV()) && !TR.viaDone() && how(pin0) === 'planned', '22 GPS lost not asked');
    st21 = await showVia(toV21, north21);
    S.journey.via = pin0;
    for (let e = 0; e <= 200; e += 6.5) await fix(Math.min(e, 199), 0, (t21 = NOW + e / 1.3));
    for (let n = 10; n <= 120; n += 10) await fix(200, n, (t21 += 7.7));
    assert(askedV(askV()) && TR.viaDone(), '22 asked');
    press('No');
    assert(S.journey.via === pin0 && replans.length === 1, '22 No');
    askV();
    press('Yes');
    assert(S.journey.via === null && vias.at(-1) === null && replans.length === 1, '22 Yes');
    const ag0 = { ...pin0 };
    S.journey.via = ag0;
    const qU = askV();
    assert(askedV(qU), '22 unanswered asked');
    qU?.gone?.();
    assert(S.journey.via === ag0 && replans.length === 1, '22 unanswered kept');
    const qS = askV();
    S.journey.req++;
    press('No');
    assert(askedV(qS) && replans.length === 0, '22 superseded');
    S.journey.via = null;

    const T23 = Math.floor(clock / 60000) * 60000,
      s23 = T23 / 1000;
    const r23 = liveS(s23 - 600, s23, 'S1', { stationId: 'st:z', stationName: '' });
    const lr23 = [
      { type: 'ride', s: r23, path: [], seen: T23 + 290000 },
      { type: 'walk', final: true, from: r23, walkS: 120, min: 2, engineWalks: [{ waitS: 600 }] },
      { type: 'arrive' },
    ];
    JS.applyLiveTimes(lr23);
    eq((lr23[1] as { t0?: number }).t0, T23 + 290000 + 600000);
  },
);

// --- Part B: Walk tracking with guessed ends, arrival, loops & tunnels ---
group('Walk tracking (apps/web/src/app/tracking.ts & live-line.ts)');
await testAsync(
  'guessed tails, arrival hysteresis, Zytglogge tram, loops, coarse GPS, tunnels & extra journeys',
  async () => {
    useRunOrWait = false;
    busTrip = null;
    course = null;
    walkAnswer = () => new Promise(nothing);
    let NOW = Math.ceil(clock / 1000) + 3600,
      DEP = 0,
      ARR = 0,
      day = 0;
    const bumpNow = (add = 0) => (NOW = Math.max(NOW, Math.ceil(clock / 1000)) + add);
    const Q = at(220, 0),
      I = at(210, 2),
      R0 = at(-180, 2),
      D = at(-180, 102),
      PIN = at(-180, 132);
    const qQ = quay('q', Q, 'Bern, Zytglogge'),
      qI = quay('i', I, 'Bern, Rathaus'),
      qR = quay('r', R0, 'Bern, Kornhausplatz');
    const access = (x: WalkX) =>
      walkLeg(WalkKind.ACCESS, [at(0, 0), at(35, 0), at(70, 0), Q], point(at(0, 0)), point(Q, qQ), NOW, 240, x);
    const egress = (x: WalkX) =>
      walkLeg(WalkKind.EGRESS, [R0, at(-180, 60), D], point(R0, qR), point(PIN), ARR, 120, {
        ...x,
        door: { pos: coord(D), kind: DoorKind.MAIN },
      });
    const bus = () =>
      ride('10', qQ, DEP, qR, ARR, LiveState.TIMETABLE, [
        { seq: 2, quay: qI, arr: DEP + 20, dep: DEP + 20 } as StopCall,
      ]);
    const show = async (guessed: boolean, accessX?: WalkX) => {
      NOW += 3600;
      DEP = NOW + 270;
      ARR = DEP + 300;
      await showJ(
        [access(accessX || (guessed ? { approxEnd: 2 } : {})), bus(), egress(guessed ? { approxEnd: 1 } : {})],
        PIN,
        'Kunsthaus',
        360,
        320,
      );
    };
    const fixAt = (p: LngLat, when: number, accuracy = 10) => {
      gpsAt(p, when, accuracy);
      const t = S.tracking.track!,
        line = LL.liveParts(Date.now());
      return {
        i: t.i,
        km: t.km,
        arrived: !!t.arrived,
        off: t.off,
        live: line ? line.parts.join('') : '',
        bar: (TR.progressTime().t - NOW * 1000) / 1000,
        walked: doneLen(t.i),
      };
    };
    const fix = (e: number, n: number, when: number) => fixAt(at(e, n), when);
    const steps = () => S.journey.steps.map((s: { type: string }) => s.type).join(' ');
    const walkToStop = (wait = true) =>
      [20, 50, 100, 150, 180, ...(wait ? [220] : [])].map((x) =>
        fix(x, 0, NOW + (x / 220) * 240 + (x === 220 ? 20 : 0)),
      );

    await show(true);
    eq(steps(), 'walk ride walk arrive');
    const boarding = async (guessed: boolean) => {
      // 1 & 6: boarding from guessed tail & walked clamping
      await show(guessed);
      return {
        walking: walkToStop(false),
        riding: [62, 87, 112, 137, 162].map((m, k) => fix(220 - m, 2, DEP + 15 + 5 * k)),
      };
    };
    const pB = await boarding(false),
      gB = await boarding(true),
      tail = gB.walking.slice(2, 5),
      pTail = pB.walking.slice(2, 5);
    near(gB.walking[4].km, 0.18, 0.002);
    assert(
      pB.riding[0].i === 1 &&
        gB.riding[0].i === 1 &&
        gB.riding.every((f, k) => f.live === pB.riding[k].live && f.i === pB.riding[k].i),
      'boarding',
    );
    assert(
      tail.every((f, k) => f.live === pTail[k].live && f.bar === pTail[k].bar) &&
        tail[0].live.startsWith('120 m to') &&
        tail[1].live.startsWith('70 m to') &&
        tail[2].live.startsWith('40 m to') &&
        tail[0].bar < tail[1].bar &&
        tail[1].bar < tail[2].bar,
      'guessed tail live',
    );
    assert(tail.every((f) => f.walked === 70) && pTail[2].walked >= 180, 'guessed tail walked');
    const arriving = async (guessed: boolean) => {
      // 5: arriving at door & passing dest on bus
      await show(guessed);
      walkToStop();
      [62, 200, 390].forEach((m, k) => fix(220 - m, 2, DEP + [15, 60, 290][k]));
      return {
        walk: [
          [-180, 30],
          [-180, 60],
          [-180, 72],
        ].map(([e, n], k) => fix(e, n, ARR + 30 * (k + 1))),
        door: fix(-180, 102, ARR + 120),
        inside: [
          [-185, 72],
          [-110, 132],
          [-110, 132],
        ].map(([e, n], k) => fix(e, n, ARR + 130 + 10 * k)),
      };
    };
    const pA = await arriving(false),
      gA = await arriving(true);
    assert(
      gA.door.arrived &&
        gA.door.live === 'You have arrived' &&
        gA.inside.every((f) => f.arrived && f.live === 'You have arrived' && !f.off) &&
        pA.inside.every((f) => f.arrived && f.live === 'You have arrived') &&
        gA.walk.every((f) => !f.arrived) &&
        gA.walk[2].live === '30 m to Kunsthaus',
      'arrived inside',
    );
    await show(true);
    walkToStop();
    fix(158, 2, DEP + 15);
    dest.at = at(0, 12);
    const passing = fix(0, 2, DEP + 60);
    assert(!passing.arrived && passing.i === 1 && /get off/i.test(passing.live), 'passing on bus');

    const nineAm = () => {
      // 7-10: stray arrival fix, gap retention, approx walks & blue dot, live header spare seconds
      const d = new Date(clock + ++day * 864e5);
      d.setHours(9, 0, 0, 0);
      return Math.floor(d.getTime() / 1000);
    };
    const W0: LngLat = [7.4382, 46.9485],
      RATHAUS: LngLat = [7.452, 46.9481],
      BEND: LngLat = [7.445, 46.9481];
    const before = (a: LngLat, b: LngLat, m: number): LngLat => {
      const f = m / (G.lengthKm([a, b]) * 1000);
      return [b[0] + (a[0] - b[0]) * f, b[1] + (a[1] - b[1]) * f];
    };
    const walkToRathaus = async (guessed: boolean) => {
      const t0 = nineAm(),
        g: LngLat[] = guessed ? [W0, before(BEND, W0, 20), BEND, RATHAUS] : [W0, BEND, RATHAUS];
      await showWalkOnly(t0, 810, g, RATHAUS, 'Bern Rathaus', guessed ? { approxStart: 1 } : {});
      return t0;
    };
    for (const guessed of [true, false]) {
      const t0 = await walkToRathaus(guessed),
        at908 = t0 + 480,
        a = fixAt([7.450753, 46.9480774], at908, 8);
      fixAt([7.4519996, 46.9493026], at908 + 5, 8);
      const c = fixAt([7.450753, 46.9480774], at908 + 10, 8);
      assert(a.live === '90 m to Bern Rathaus' && c.live === '90 m to Bern Rathaus' && !c.arrived, 'stray near end');
    }
    const tB = await walkToRathaus(false),
      beyond: LngLat = [RATHAUS[0] + 129 / (111195 * Math.cos((RATHAUS[1] * Math.PI) / 180)), RATHAUS[1]];
    fixAt(before(BEND, RATHAUS, 82), tB + 700);
    const bB = fixAt(beyond, tB + 705, 120),
      cB = fixAt(before(BEND, RATHAUS, 82), tB + 710);
    assert(!bB.off && cB.live === '80 m to Bern Rathaus', 'beyond end coarse');
    NOW = nineAm();
    DEP = NOW + 60;
    ARR = DEP + 300;
    const P12 = at(-180, 14);
    await showJ(
      [bus(), walkLeg(WalkKind.EGRESS, [R0, P12], point(R0, qR), point(P12), ARR, 20, {})],
      P12,
      'Kunsthaus',
      20,
      12,
      'j2',
    );
    const onBus12 = fix(-170, 2, ARR - 5),
      there12 = fix(-180, 14, ARR + 25);
    assert(
      steps() === 'ride walk arrive' && !onBus12.i && !onBus12.arrived && /get off/i.test(onBus12.live),
      'short egress bus',
    );
    assert(there12.arrived && there12.live === 'You have arrived', 'short egress arrive');
    const tG = await walkToRathaus(true),
      endG = fixAt(RATHAUS, tG + 800);
    clock += 100000;
    TR.trackJourney();
    const backG = fixAt(before(BEND, RATHAUS, 54), tG + 920);
    assert(endG.arrived && backG.arrived && backG.live === 'You have arrived', 'arrived persists across gap');
    const tG2 = await walkToRathaus(true),
      agG = fixAt(before(BEND, RATHAUS, 54), tG2 + 700);
    assert(!agG.arrived && agG.live === '50 m to Bern Rathaus', 'new trip not arrived');
    const tAp = nineAm(),
      B300 = at(300, 0);
    await showWalkOnly(tAp, 300, [O, B300], B300, 'Kunsthaus', {
      approximate: true,
      steps: [{ kind: WalkStepKind.WALK, text: 'Walk about 390 m to Kunsthaus', distM: 50, durS: 40, from: 0, to: 1 }],
    });
    const fAp = fix(130, 2, tAp + 130);
    assert(!fAp.walked && fAp.live === '170 m to Kunsthaus', 'all-approx not walked');
    const dotNear = (e: number, n: number) => G.lengthKm([LOC.userMarker.at!, at(e, n)]) < 0.0005;
    NOW = nineAm() - 3600;
    await show(false);
    const stSp = S.journey.steps[0],
      l1: LngLat[] = [at(0, 0), at(35, 0), at(70, 0)],
      l2: LngLat[] = [at(70, 0), Q];
    Object.assign(stSp, {
      lines: [l1, l2],
      walks: [
        { ...stSp.walks[0], coords: l1 },
        { coords: l2, steps: null, dist: null, approx: true },
      ],
    });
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
    const qJ = quay('j', at(210, 150), 'Bern, Theaterplatz'),
      arr10 = NOW + 600,
      dep10 = arr10 + 165;
    await showJ(
      [
        ride('10', qQ, NOW, qI, arr10),
        walkLeg(
          WalkKind.TRANSFER,
          [I, at(210, 75), at(210, 150)],
          point(I, qI),
          point(at(210, 150), qJ),
          arr10,
          155,
          {},
        ),
        ride('12', qJ, dep10, qR, dep10 + 300),
      ],
      R0,
      'Kornhausplatz',
      155,
      150,
      'j3',
    );
    clock = (NOW + 60) * 1000;
    const head10 = LL.liveParts(Date.now())?.parts.join('') ?? '',
      ch10 = S.journey.steps.find((x: { type: string }) => x.type === 'change')!;
    assert(JS.spareOf(ch10).text === '10 s to spare' && !head10.startsWith('Not enough time'), 'header matches card');

    const recorded = JSON.parse(
      fs.readFileSync(new URL('test_walktrack_zytglogge.json', import.meta.url), 'utf8'),
    ) as JsonValue; // 11: Zytglogge tram
    const ADDR: LngLat = [7.44718246, 46.94711594],
      NINE = 1795507200,
      TRAM: LngLat = [7.44590209, 46.94747353];
    const runZ = async () => {
      const shift = nineAm() - NINE;
      const moved = (v: unknown): unknown =>
        Array.isArray(v)
          ? v.map(moved)
          : v && typeof v === 'object'
            ? Object.fromEntries(
                Object.entries(v).map(([k, x]) => [
                  k,
                  (k === 'dep' || k === 'arr') && typeof x === 'number' ? x + shift : moved(x),
                ]),
              )
            : v;
      await showPlan(
        { journeys: fromJson(PlanResponseSchema, moved(recorded) as JsonValue).journeys },
        ADDR,
        'Kramgasse',
      );
      return (h: number, m: number, s = 0) => NINE + shift + (h - 9) * 3600 + m * 60 + s;
    };
    let hm = await runZ();
    eq(steps(), 'walk ride walk arrive');
    const onT = fixAt(TRAM, hm(9, 25, 30), 8),
      thZ = [fixAt(ADDR, hm(9, 27, 25), 8), fixAt(ADDR, hm(9, 27, 40), 8)];
    assert(
      /^T 7.*get off/i.test(onT.live) && thZ.every((f) => f.arrived && f.live === 'You have arrived'),
      'Zytglogge arrived',
    );
    hm = await runZ();
    fixAt(TRAM, hm(9, 24, 0), 8);
    const passZ = fixAt(ADDR, hm(9, 24, 50), 8);
    assert(!passZ.arrived && /^T 7.*get off/i.test(passZ.live), 'Zytglogge passing');
    hm = await runZ();
    fixAt(TRAM, hm(9, 25, 0), 8);
    const earlyZ = fixAt(ADDR, hm(9, 25, 45), 8);
    assert(earlyZ.arrived && earlyZ.live === 'You have arrived', 'Zytglogge early');

    const A = at(0, -400),
      B = at(600, -370),
      C = at(0, -340); // Loop line, coarse 60m, tunnel bar, filtered-fix arrival, 500m GPS
    const qA = quay('a', A, 'Loop, A'),
      qB = quay('b', B, 'Loop, B'),
      qC = quay('c', C, 'Loop, C');
    let depL = bumpNow(3600) + 60;
    const startLoop = async () => {
      depL += 3600;
      await showJ(
        [
          ride(
            '31',
            qA,
            depL,
            qC,
            depL + 240,
            LiveState.TIMETABLE,
            [{ seq: 2, quay: qB, arr: depL + 120, dep: depL + 120 } as StopCall],
            {
              geometry: pathOf([A, B, C]),
              path: pathOf([A, at(600, -400), B, at(600, -340), C]),
              pathAt: [0, 2, 4],
            },
          ),
        ],
        C,
        'Loop, C',
        0,
        0,
        'loop',
      );
    };
    const km = (e: number, n: number, w: number) => fixAt(at(e, n), w).km;
    await startLoop();
    eq(S.journey.steps.find((s: { type: string }) => s.type === 'ride').path.length, 7);
    const seg1 = [km(0, -400, depL), km(100, -400, depL + 10), km(200, -400, depL + 20)];
    assert(seg1.every((k, n) => Math.abs(k - n * 0.1) < 0.01) && km(300, -345, depL + 30) < 0.4, 'loop stray');
    near(km(400, -400, depL + 40), 0.4, 0.01);
    assert(
      [km(600, -360, depL + 120), km(450, -340, depL + 140), km(300, -345, depL + 160)].every(
        (k, n) => k > 0.6 + n * 0.1,
      ),
      'loop return',
    );
    await startLoop();
    km(100, -400, depL + 10);
    const farL = km(590, -390, depL + 12),
      agL = fixAt(at(590, -390), depL + 12);
    assert(farL < 0.3 && agL.km <= farL + 0.001 && !agL.off, 'loop straight stray');
    await startLoop();
    assert(
      km(300, -345, depL + 60) > 0.9 &&
        [km(350, -400, depL + 65), km(400, -400, depL + 70), km(450, -400, depL + 75)][2] < 0.5,
      'loop regain',
    );
    await startLoop();
    km(100, -400, depL + 10);
    const lostL = [km(500, -340, depL + 15), km(450, -340, depL + 17), km(400, -340, depL + 19)];
    assert(lostL[0] < 0.6 && lostL[1] < 0.6 && lostL[2] > 0.8, 'loop 3-fix switch');
    bumpNow();
    await show(false);
    for (const x of [0, 20, 40]) fixAt(at(x, 0), NOW + x, 60);
    const off60 = Array.from({ length: 12 }, (_, k) => fixAt(at(40, 250), NOW + 42 + 2 * k, 60)),
      fOff = off60.findIndex((f) => f.off);
    assert(fOff >= 3 && off60[fOff].live.startsWith('Off the route'), 'coarse 60m off');
    assert(
      fixAt(at(45, 0), NOW + 66, 60).off && fixAt(at(50, 0), NOW + 68, 60).off && !fixAt(at(55, 0), NOW + 70, 60).off,
      'coarse 60m back',
    );
    bumpNow();
    await show(false);
    walkToStop();
    const kmAt = (tau: number) => (tau <= 20 ? (0.01 * tau) / 20 : 0.01 + (0.39 * (tau - 20)) / 280);
    let lastTun!: ReturnType<typeof fixAt>;
    for (const tau of [40, 80, 120, 160, 200, 235]) lastTun = fixAt(at(220 - kmAt(tau) * 1000, 2), DEP + tau);
    clock = (DEP + 265) * 1000;
    const barTun = (TR.progressTime().t - NOW * 1000) / 1000,
      outTun = fixAt(at(220 - kmAt(270) * 1000, 2), DEP + 270);
    assert(
      lastTun.i === 1 && barTun > lastTun.bar + 20 && outTun.i === 1 && Math.abs(outTun.km - (0.22 + kmAt(270))) < 0.01,
      'tunnel bar',
    );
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
    bumpNow(); // a first ride an hour late: the walk to it moves on, the live times stay on
    await show(false);
    const [toStop, late] = S.journey.steps,
      soon = (NOW - 20 * 60) * 1000;
    for (const by of [3600, 0]) {
      late.s.from.dep = DEP + by;
      say(S.journey.conn, { leave: NOW + by });
      JS.applyLiveTimes(S.journey.steps);
      eq(
        [toStop.t0, TR.tripLive(soon), TR.tripLive(soon - 20 * 60000)],
        [(NOW + by) * 1000, true, false],
        `${by} s late`,
      );
    }
  },
);

test('hasForecast & lateMin for extra journeys without aimedDep', () => {
  const t = 1796000000,
    c1 = { seq: 1, dep: t + 180, aimedDep: t, live: true };
  assert(JS.hasForecast(c1, 'dep') && JS.lateMin(c1, 'dep') === 3, 'late');
  assert(
    !JS.hasForecast({ seq: 1, dep: t + 180, live: true }, 'dep') &&
      !JS.lateMin({ seq: 1, dep: t + 180, live: true }, 'dep'),
    'extra',
  );
  assert(!JS.hasForecast({ seq: 1, dep: t, aimedDep: t, live: false }, 'dep'), 'timetable');
});

await testAsync('the position counts no more: the journey goes by its times, and off a ride is off it', async () => {
  let { shows } = await showPlatform(Mode.RAIL, 'S');
  for (let k = 0; k <= 25; k++) shows(20 + 10 * k, k);
  const steps = S.journey.steps,
    i = steps.findIndex((st: { type: string }) => st.type === 'ride'),
    s = steps[i].s,
    exits = () => TR.trackingView(clock)!.exits.find((x: { i: number }) => x.i === i)!;
  assert(S.tracking.track && TR.wasOnRide(steps[i]), 'on it');
  LOC.onPositionError({ code: 1 });
  TR.forgetTrack(false);
  eq([S.tracking.track, LOC.userLngLat], [null, null]);
  TR.trackJourney();
  eq(
    [S.tracking.track, exits().isAhead, TR.wasOnRide(steps[i]), TR.passedAt()],
    [null, true, true, -1],
    'by its times; they have been on it',
  );
  // (off it, and then nothing is known of where)
  S.tracking.gotOff = s;
  steps[i].got = { at: clock, ll: steps[i].arrLL };
  TR.trackJourney();
  eq(TR.passedAt(), i);
  [S.tracking.gotOff, steps[i].got] = [null, undefined];
  TR.forgetTrack(false);
  TR.trackJourney();
  eq([TR.passedAt(), exits().isAhead], [i, false], 'nobody is told to get off it again');
  TR.forgetTrack(true);
  TR.trackJourney();
  eq([TR.passedAt(), TR.wasOnRide(steps[i]), S.tracking.arrivedAt], [-1, false, null], 'a simulated ride was none');
  ({ shows } = await showPlatform(Mode.RAIL, 'S'));
  shows(20, 0);
  assert(S.tracking.track, 'the next fix counts again');
});

await testAsync('first steps off a through bus (live-line busExit & continuingStraight)', async () => {
  const Q = at(220, 0),
    I = at(210, 2),
    R0 = at(-180, 2);
  const qQ = quay('q', Q, 'Bern, Zytglogge'),
    qI = quay('i', I, 'Bern, Rathaus'),
    qR = quay('r', R0, 'Bern, Kornhausplatz');
  const NOW = Math.ceil(clock / 1000) + 3600,
    DEP = NOW + 30,
    ARR = DEP + 300;
  const r = ride('10', qQ, DEP, qR, ARR, LiveState.TIMETABLE, [
    { seq: 2, quay: qI, arr: DEP + 20, dep: DEP + 20 } as StopCall,
  ]);
  const leg = r.kind.value as unknown as {
    tripId: string;
    serviceDate: string;
    line: typeof r.kind.value extends { line?: infer L } ? L : never;
    from: StopCall;
    intermediate: StopCall[];
    to: StopCall;
  };
  leg.to.quay!.precision = QuayPrecision.EDGE;
  const next = { seq: 4, quay: quay('z', at(-480, 2), 'Bern, Next') };
  const trip = create(TripSchema, {
    tripId: leg.tripId,
    serviceDate: leg.serviceDate,
    line: leg.line,
    calls: [leg.from, ...leg.intermediate, leg.to, next],
  });
  const end = at(-60, 2);
  await showJ([r, walkLeg(WalkKind.EGRESS, [R0, end], point(R0, leg.to.quay), point(end), ARR, 90, {})], end, 'Park');
  platforms.set('st:r', { edges: [{ ll: R0, bearing: 270, recordedBearing: true }] });
  const guide = () => LL.liveParts(clock, true)?.parts.join('') || '';
  gpsAt(Q, DEP);
  gpsAt(at(140, 2), DEP + 40, 4);
  assert(!guide().includes('of the bus'), 'no trip');
  busTrip = trip as unknown as typeof busTrip;
  assert(
    guide().includes('When you get off, head toward the back of the bus') &&
      !LL.liveParts(clock)?.parts.join('').includes('of the bus'),
    'aboard cue',
  );
  gpsAt(R0, ARR, 4);
  gpsAt(at(-175, 2), ARR + 4, 4);
  assert(guide().includes('Head toward the back of the bus'), 'stepped off cue');
  gpsAt(at(-169, 2), ARR + 8, 4);
  gpsAt(at(-162, 2), ARR + 13, 4);
  assert(guide().includes('Continue straight') && !guide().includes('of the bus'), 'continue straight');
  gpsAt(at(-134, 2), ARR + 34, 4);
  assert(!guide().includes('Continue straight'), 'cleared once established');
  busTrip = null;
});

// A bus along a straight kilometre, a stop every 200 m, a minute from one to the next (from `dep`)
async function showLine() {
  const dep = Math.ceil(clock / 1000) + 3600,
    stops = [0, 1, 2, 3, 4, 5].map((k) => quay(`l${k}`, at(200 * k, 0), `Halt ${k}`));
  const mid = stops
    .slice(1, 5)
    .map((q, k) => ({ seq: k + 2, quay: q, arr: dep + 60 * (k + 1), dep: dep + 60 * (k + 1) }) as StopCall);
  await showJ([ride('10', stops[0], dep, stops[5], dep + 300, LiveState.PREDICTED, mid)], at(1000, 0), 'Halt 5');
  busTrip = null;
  const s = S.journey.steps.find((st: { type: string }) => st.type === 'ride').s;
  return { dep, s, live: () => LL.liveParts(clock)?.parts.join('') as string, kind: () => LL.liveParts(clock)?.kind };
}
// A train (or tram) along 2 km from A, reached by a walk of 200 m: the platform goes on past A, the way it leaves
async function showPlatform(mode: Mode, category: string) {
  const start = Math.ceil(clock / 1000) + 3600,
    dep = start + 600,
    A = at(200, 0),
    B = at(1200, 0),
    C = at(2200, 0),
    pin = at(2200, 12);
  const [qa, qb, qc] = [quay('pa', A, 'Bern'), quay('pb', B, 'Wankdorf'), quay('pc', C, 'Ostring')];
  await showJ(
    [
      walkLeg(WalkKind.ACCESS, [at(200, -200), A], point(at(200, -200)), point(A, qa), start, 180),
      ride(
        '7',
        qa,
        dep,
        qc,
        dep + 240,
        LiveState.TIMETABLE,
        [{ seq: 2, quay: qb, arr: dep + 120, dep: dep + 120 } as StopCall],
        { line: { name: '7', category, mode, operator: 'SBB' } },
      ),
      walkLeg(WalkKind.EGRESS, [C, pin], point(C, qc), point(pin), dep + 240, 20),
    ],
    pin,
    'Home',
  );
  busTrip = null;
  const shows = (m: number, when: number, acc = 10, speed: number | null = null) => (
    gpsAt(at(200 + m, 1), dep + when, acc, speed), LL.liveParts(clock)?.parts.join('') as string
  );
  [-200, -150, -100, -50, 0].forEach((n, k) => gpsAt(at(200, n), start + 40 * k));
  return { dep, shows };
}
await testAsync('waiting further along the platform is neither off the route, nor on board, nor missed', async () => {
  for (const [mode, category, m] of [
    [Mode.RAIL, 'S', 60],
    [Mode.RAIL, 'S', 200],
    [Mode.TRAM, 'T', 60],
  ] as const) {
    const { shows } = await showPlatform(mode, category);
    for (const when of [-300, -298, -296, -290, -90, -50, 0, 30, 120, 300, 500, 900]) {
      const got = shows(m + (when % 3), when);
      assert(
        /At Bern|^At /.test(got) && !/Off the route|Get off|Missed/.test(got),
        `${category}, ${m} m along at ${when} s: ${got}`,
      );
    }
    busTrip = { liveInfo: { state: LiveState.OBSERVED, observedSeq: 1, observedKind: ObservedKind.DEP } };
    assert(
      shows(m, 901).startsWith('Missed') === true,
      `${category}, ${m} m along, seen to have left without you: ${LL.liveParts(clock)?.parts.join('')}`,
    );
  }
});
await testAsync(
  'a train you are on is noticed as it leaves, still beside the platform; a jump of GPS or a run is not it',
  async () => {
    let { shows } = await showPlatform(Mode.RAIL, 'S');
    const s = S.journey.steps.find((st: { type: string }) => st.type === 'ride').s;
    shows(20, 0);
    let at0 = '',
      noticed = -1;
    for (let k = 1; k <= 25 && noticed < 0; k++)
      if ((at0 = shows(20 + 0.4 * k * k, k)).includes('Get off at Ostring')) noticed = k; // 0.8 m/s²
    assert(noticed > 0 && noticed <= 18 && 0.4 * noticed ** 2 < 150, `noticed after ${noticed} s (${at0})`);
    assert(shows(200, 60).includes('Get off at Ostring'), 'held at a signal beside the platform: still on board');
    say(S.journey.conn, {}, [{ board: { leftOut: true } }]);
    assert(!LL.liveParts(clock)?.parts.join('').includes('no longer stops'), 'the stop to get on no longer matters');

    ({ shows } = await showPlatform(Mode.RAIL, 'S'));
    for (let k = 0; k <= 30; k++) assert(!shows(k < 12 ? 20 : 120, k).includes('Get off'), `a jump at ${k} s`);
    ({ shows } = await showPlatform(Mode.RAIL, 'S'));
    for (let k = 0; k <= 40; k++) assert(!shows(4.5 * k, k).includes('Get off'), `running at ${k} s`);
    // 10 m/s over 25 s, as a position drifts under a roof, and as a train goes
    for (const [acc, speed, on] of [
      [45, null, false],
      [45, 0, false],
      [15, 0.2, false],
      [45, 10, true],
      [25, null, true],
    ] as const) {
      ({ shows } = await showPlatform(Mode.RAIL, 'S'));
      let seen = false;
      for (let k = 0; k <= 25; k++) seen ||= shows(20 + 10 * k, k, acc, speed).includes('Get off');
      eq(seen, on, `${acc} m, ${speed} m/s measured`);
    }
    ({ shows } = await showPlatform(Mode.RAIL, 'S'));
    shows(20, 0);
    assert(shows(400, 40).includes('Get off at Ostring'), 'past the platform');
  },
);

await testAsync('a stop of yours left out by the live data (rideTrouble)', async () => {
  let { dep, live, kind } = await showLine();
  const says = (what: Parameters<typeof say>[2]) => say(S.journey.conn, {}, what);
  gpsAt(at(0, 0), dep - 120);
  says([{ board: { leftOut: true } }]);
  eq([live(), kind()], ['B 10 no longer stops at Halt 0', 'off'], 'waiting where it does not stop');
  gpsAt(at(3, 0), dep + 30);
  eq(live(), 'B 10 no longer stops at Halt 0', 'its time come: still so');
  gpsAt(at(150, 0), dep + 40);
  assert(live().includes('Get off at Halt 5'), `on board: of no matter (${live()})`);
  clock += 100000;
  S.tracking.track = null;
  assert(live().includes('Get off at Halt 5'), `GPS lost since: still on board (${live()})`);
  says([{ alight: { leftOut: true } }]);
  eq(live(), 'B 10 no longer stops at Halt 5');
  gpsAt(at(900, 0), dep + 320);
  eq(
    [live(), LL.liveParts(clock)?.alight],
    ['B 10 no longer stops at Halt 5', undefined],
    'past its time, still on it',
  );

  ({ dep, live, kind } = await showLine()); // without GPS: not known to be on it
  says([{ board: { leftOut: true } }]);
  clock = (dep - 600) * 1000;
  eq(live(), 'B 10 no longer stops at Halt 0');
  clock = (dep + 30) * 1000;
  eq([live(), kind()], ['B 10 no longer stops at Halt 0', 'off'], 'its time come: still so');
});

await testAsync('a cancellation stays until a newer answer, however old the last one is', async () => {
  const { dep, s, live, kind } = await showLine();
  clock = (dep - 600) * 1000;
  busTrip = null; // (none of the last 100 s)
  s.live[0] = { trip: { cancelled: true }, at: clock - 101000, fails: 3 };
  say(S.journey.conn, {}, [{ cancelled: true }]);
  eq([live(), kind()], ['B 10 is cancelled', 'off'], 'no signal for 101 s');
  s.live[0].at = clock - 3600000;
  eq(live(), 'B 10 is cancelled', 'nor for an hour');
  say(S.journey.conn);
  assert(!live().includes('cancelled'), `a newer answer: it runs (${live()})`);
});

await testAsync('"Next stop, get off" counts neither a stop left out nor one passed since GPS was lost', async () => {
  let { dep, s, live } = await showLine();
  gpsAt(at(0, 0), dep);
  gpsAt(at(650, 0), dep + 195);
  assert(live().includes('2 stops') && !LL.liveParts(clock)?.alight, live());
  s.stops[4].skipped = true;
  assert(/Next stop: .*get off/.test(live()) && LL.liveParts(clock)?.alight, `Halt 4 left out (${live()})`);
  assert(LL.liveParts(clock, true)?.parts.join('').includes('Next stop'), 'following');

  ({ dep, s, live } = await showLine());
  gpsAt(at(0, 0), dep);
  gpsAt(at(450, 0), dep + 135);
  assert(live().includes('3 stops'), live());
  clock = (dep + 200) * 1000;
  assert(live().includes('2 stops'), `a tunnel: past Halt 3 by its times (${live()})`);
  s.stops[4].skipped = true;
  assert(LL.liveParts(clock)?.alight, 'and Halt 4 left out');

  ({ dep, s, live } = await showLine()); // without GPS
  clock = (dep + 200) * 1000;
  assert(live().includes('2 stops'), live());
  s.stops[4].skipped = true;
  assert(LL.liveParts(clock)?.alight, 'by the timetable');
  assert(LL.liveParts(clock, true)?.parts.join('').includes('Next stop'), 'by the timetable, following');
});

await testAsync(
  'a train without a stop between: "get off" (the buzz) not at its departure, but five minutes before',
  async () => {
    for (const byGps of [true, false]) {
      const dep = Math.ceil(clock / 1000) + 3600,
        [A, B] = [quay('na', at(0, 0), 'Bern'), quay('nb', at(40000, 0), 'Zürich HB')];
      await showJ([ride('1', A, dep, B, dep + 3360, LiveState.PREDICTED)], at(40000, 0), 'Zürich HB');
      busTrip = null;
      const s = S.journey.steps.find((st: { type: string }) => st.type === 'ride').s;
      const line = (t: number, following: boolean) => {
        if (byGps) gpsAt(at((40000 * t) / 3360, 0), dep + t);
        else clock = (dep + t) * 1000;
        return LL.liveParts(clock, following)!;
      };
      const how = byGps ? 'GPS' : 'timetable';
      if (byGps) for (let t = 0; t < 60; t += 5) line(t, true);
      for (const t of [60, 600, 1200, 1800, 2400, 3000, 3055])
        for (const following of [true, false]) {
          const l = line(t, following),
            text = l.parts.join('');
          assert(
            !l.alight && text.includes('Zürich HB') && text.includes('Next stop') && !text.includes('get off'),
            `${how}, ${t} s after it left: ${text}`,
          );
        }
      assert(
        line(3061, true).alight && line(3065, false).parts.join('').includes('get off'),
        `${how}: in under five minutes`,
      );
      s.to.arr += 600;
      assert(!line(3070, true).alight, `${how}: ten minutes late since`);
    }
  },
);

await testAsync(
  'on an earlier bus or train than the planned one, "get off" comes by the way still to go, not by the planned times',
  async () => {
    const { dep, live } = await showLine(); // (a stop a minute)
    const bus = (m: number) => (gpsAt(at(m, 0), dep - 400 + m * 0.3), LL.liveParts(clock)!);
    for (let m = 0; m < 600; m += 50) bus(m);
    assert(live().includes('3 stops') && !bus(600).alight, `the bus before, 400 s ahead: ${live()}`);
    for (const m of [850, 950])
      assert(bus(m).alight && live().includes('get off'), `after the last stop before theirs, at ${m} m: ${live()}`);
    for (const early of [600, 1800]) {
      const start = Math.ceil(clock / 1000) + 3600,
        [A, B] = [quay('na', at(0, 0), 'Bern'), quay('nb', at(40000, 0), 'Zürich HB')];
      await showJ([ride('1', A, start, B, start + 3360, LiveState.PREDICTED)], at(40000, 0), 'Zürich HB');
      busTrip = null;
      const train = (t: number) => (
        gpsAt(at((40000 * t) / 3360, 0), start - early + t), LL.liveParts(clock, true)!.alight
      );
      for (let t = 0; t < 60; t += 5) train(t);
      for (const t of [600, 1800, 3000, 3050]) assert(!train(t), `${early} s ahead, ${3360 - t} s to go`);
      for (const t of [3065, 3300]) assert(train(t), `${early} s ahead, ${3360 - t} s to go`);
    }
  },
);

// Off the IC 1 in Zürich HB: its line ends in the middle of platform 33, the way through the station starts there and goes down to platform 43/44 (metres from it)
const HB = {
  track: [
    [-2000, 800],
    [-691, 282],
    [-555, 229],
    [-411, 164],
    [-1, -2],
  ],
  down: [
    [-5, 9],
    [-20, 14],
    [-17, 20],
    [-11, 36],
    [-5, 53],
    [8, 84],
    [17, 103],
    [20, 111],
    [39, 103],
  ],
};
/** `m` metres along the platform from where the line ends, `side` metres to its left. */
const along = (m: number, side = 0): LngLat =>
  ((l) => at(-1 + (m * 410 + side * 166) / l, -2 + (-m * 166 + side * 410) / l))(Math.hypot(410, 166));
/** `same`: the next train leaves from the same platform, along it or (`away`) not; `stairs`: from the next one, 20 m aside, by an underpass; `door`: the trip ends 20 m from the train. */
async function showArrival({
  bus = false,
  change = true,
  same = false,
  away = false,
  stairs = false,
  door = false,
} = {}) {
  const arr = Math.ceil(clock / 1000) + 3600,
    line = (name: string, category: string, mode = Mode.RAIL) => ({ line: { name, category, mode, operator: 'SBB' } });
  const [bern, hb, on, end] = [
    quay('b6', at(-2000, 800), 'Bern'),
    quay('z33', at(-1, -2), 'Zürich HB'),
    quay('z43', at(161, 58), 'Zürich HB'),
    quay('w5', at(14000, 13500), 'Winterthur'),
  ];
  const across = along(0, stairs ? 20 : 10),
    near = same || stairs,
    pin = at(-1, 18);
  if (near) on.pos = coord(across);
  const g = near ? [at(-1, -2), across] : HB.down.map(([e, n]) => at(e, n)),
    ic = ride('1', bern, arr - 120, hb, arr, LiveState.TIMETABLE, undefined, {
      ...(bus ? line('1', 'B', Mode.BUS) : line('1', 'IC')),
      path: pathOf(HB.track.map(([e, n]) => at(e, n))),
      pathAt: [0, 4],
    });
  const out = near
    ? { path: pathOf([across, away ? along(0, 300) : along(-300, 10), at(14000, 13500)]), pathAt: [0, 2] }
    : {};
  await showJ(
    door
      ? [ic, walkLeg(WalkKind.EGRESS, [at(-1, -2), pin], point(at(-1, -2), hb), point(pin), arr, 20)]
      : change
        ? [
            ic,
            walkLeg(
              WalkKind.TRANSFER,
              g,
              point(g[0], hb),
              point(g.at(-1)!, on),
              arr,
              141,
              stairs ? { stairsDown: 20, stairsUp: 20 } : {},
            ),
            ride('11', on, arr + 600, end, arr + 1800, LiveState.TIMETABLE, undefined, { ...line('11', 'S'), ...out }),
          ]
        : [ic],
    door ? pin : change ? at(14000, 13500) : at(-1, -2),
    change ? 'Winterthur' : 'Zürich HB',
  );
  busTrip = null;
  asked.length = 0;
  const t = () => S.tracking.track!,
    isOff = () => t().off || LL.liveParts(clock)!.parts.join('').includes('Off the route');
  /** A fix so long after the arrival: whether it says "Off the route". */
  const fix = (p: LngLat, s: number) => (gpsAt(p, arr + s), isOff()) as boolean;
  /** With the train, in a coach that stops `m` metres past the end of its line. */
  const arrive = (m: number) => {
    for (let s = -30; s <= 0; s += 2) assert(!fix(along(m + s * 12), s), `${m} m past the line's end, ${s} s`);
  };
  return { fix, t, arrive, left: () => (TR.tripLayout().lens[t().i] - t().kmIn) * 1000 + (t().aside ?? 0) };
}
await testAsync('off a long train, further along its platform than its line ends, is on the way', async () => {
  const wait = () => new Promise<Walk>(nothing);
  walkAnswer = wait;
  for (const m of [75, 50, 120, 190]) {
    const { fix, t, arrive, left } = await showArrival();
    arrive(m);
    for (let k = 1; k <= 60; k++) assert(!fix(along(m), 2 * k), `${m} m along, ${2 * k} s after`);
    eq(t().i, 1, `${m} m along: on the walk`);
    const metres = 147 + G.distM(along(m), at(-5, 9));
    assert(
      Math.abs(left() - metres) < 14 && LL.liveParts(clock)!.parts.join('').includes(' m to '),
      `${m} m along: along the platform, and the walk (${left()} m, not ${metres})`,
    );
    assert(G.distM(LOC.userMarker.at!, along(m)) < 1, 'the dot stays where you are');
  }

  // the engine is asked for the way from where you stand; nothing is added to that one
  const ways = [along(75), at(87, -34), at(150, 60), at(161, 58)];
  walkAnswer = async (r) => walkOf(WalkKind.DIRECT, ways, point(ways[0]), point(ways[3]), r.time!, 178);
  let a = await showArrival();
  a.arrive(75);
  for (let k = 1; k <= 10; k++) {
    assert(!a.fix(along(75), 2 * k), `asking, ${2 * k} s after`);
    await imm();
  }
  eq(asked.length, 1);
  assert(Math.abs(a.left() - G.lengthKm(ways) * 1000) < 3, `its metres (${a.left()})`);
  walkAnswer = wait;

  a = await showArrival(); // along the platform and down the stairs
  a.arrive(120);
  const said: number[] = [];
  let when = 0;
  for (let m = 120; m >= 0; m -= 4) {
    assert(!a.fix(along(m), (when += 3)), `back along it, at ${m} m`);
    said.push(a.left());
  }
  assert(
    said[0] > 250 && Math.abs(said.at(-1)! - 147) < 20 && said.every((x, k) => !k || x < said[k - 1] + 1),
    `ever less to go: ${said.map(Math.round)}`,
  );
  for (const [e, n] of HB.down.slice(2)) assert(!a.fix(at(e, n), (when += 12)), 'down the stairs');
  when += 60;
  eq(
    [1, 2, 3, 4].map((k) => a.fix(along(120), when + 3 * k)).at(-1),
    true,
    'on your way already: back up at the far end it is said',
  );

  a = await showArrival(); // across the tracks, the other way from the stairs
  a.arrive(75);
  let out: boolean[] = [];
  for (let side = 0; side >= -100; side -= 2) out.push(a.fix(along(75, side), 2 - side));
  assert(
    !out.slice(0, 16).includes(true) && !out.slice(35).includes(false),
    `away from the platform: as before (${out.indexOf(true)})`,
  );
  a = await showArrival(); // on and on past its end
  a.arrive(150);
  out = [];
  for (let m = 150; m <= 300; m += 3) out.push(a.fix(along(m), 2 + (m - 150) / 1.5));
  assert(!out.slice(0, 17).includes(true) && out.at(-1), `past its end (${out.indexOf(true)})`);

  a = await showArrival();
  a.arrive(75);
  out = Array.from({ length: 40 }, (_, k) => a.fix(along(75), 10 * (k + 1)));
  assert(!out.slice(0, 29).includes(true) && out.at(-1), `for the first minutes only (${out.indexOf(true)})`);
  a = await showArrival({ bus: true });
  for (let s = -30; s <= 0; s += 2) a.fix(along(75 + s * 12), s);
  eq([1, 2, 3, 4, 5].map((k) => a.fix(along(75), 3 * k)).at(-1), true, 'not off a bus');

  a = await showArrival(); // ahead of time: still on the train
  a.fix(at(-411, 164), -100);
  for (let k = 0; k < 10; k++) assert(!a.fix(along(75), -80 + 3 * k), 'there early');
  assert(
    LL.liveParts(clock)!.parts.join('').includes('Get off at Zürich HB'),
    `still "get off" (${LL.liveParts(clock)!.parts.join('')})`,
  );
  a = await showArrival({ change: false }); // the trip ends with the train
  a.arrive(120);
  for (let k = 1; k <= 5; k++) assert(!a.fix(along(120), 3 * k), 'at the end of the trip');
  eq(a.t().arrived, true);
  a = await showArrival({ door: true }); // and with a short walk from it
  a.arrive(180);
  for (let k = 1; k <= 5; k++) assert(!a.fix(along(180), 3 * k), 'on the way to the door');
  assert(
    !a.t().arrived && LL.liveParts(clock)!.parts.join('').includes(' m to '),
    `not there yet, 180 m from it (${LL.liveParts(clock)!.parts.join('')})`,
  );
  for (let m = 180; m >= 0; m -= 6) a.fix(along(m), 20 + (180 - m) / 1.5);
  eq(a.t().arrived, true, 'there');
});
await testAsync('a change at the same platform: at the next train already, however far along it', async () => {
  walkAnswer = () => new Promise<Walk>(nothing);
  const said = () => LL.liveParts(clock)!.parts.join('');
  for (const away of [false, true])
    for (const m of [50, 150]) {
      const a = await showArrival({ same: true, away });
      asked.length = 0;
      a.arrive(m);
      for (let k = 1; k <= 20; k++)
        assert(
          !a.fix(along(m), 2 * k) && said().startsWith('At Zürich HB'),
          `${m} m along, away ${away}, ${2 * k} s after: ${said()}`,
        );
      eq(asked.length, 0, 'no other way asked for');
    }
  const a = await showArrival({ stairs: true });
  a.arrive(100);
  for (let k = 1; k <= 5; k++) a.fix(along(100), 2 * k);
  assert(/^1\d\d m to Zürich HB/.test(said()), `the next platform, by the stairs: back to them (${said()})`);
});

group('Walk start cues (apps/web/src/walk-start.ts)');
test('busExit, continuingStraight', () => {
  const origin: LngLat = [7.43223, 46.9376],
    north = (m: number) => offset(origin, 0, m);
  const edge = { ll: origin, level: null, ref: 'B', key: 'B', bearing: 359, recordedBearing: true };
  const trip = create(TripSchema, {
    line: { mode: Mode.BUS },
    calls: [-200, 0, 300].map((m, seq) => ({
      seq,
      quay: { id: String(seq), pos: coord(north(m)), precision: QuayPrecision.EDGE, label: 'B' },
    })),
  });
  const stop = trip.calls[1],
    path = { coords: [origin, north(3), north(60)], net: true };
  const exit = (c: Partial<Parameters<typeof busExit>[3]> = {}) => busExit(trip, stop, [edge], { ...path, ...c });
  eq([exit(), exit({ coords: [origin, north(-90)] })], ['front', 'back']);
  for (const bad of [
    { coords: [origin, offset(origin, 25, 0)] },
    { coords: [origin, offset(origin, 6, 2), north(30)] },
    { coords: [origin, north(12)] },
    { coords: [north(15), north(45)] },
    { coords: [north(-7.5), north(45)] },
    { levels: [0, 1, 1] },
    { net: false },
    { approxTo: 1 },
    { approxFrom: 1 },
    { noPath: true },
  ])
    eq(exit(bad), null);
  eq(
    [
      busExit(trip, stop, [edge, edge], path),
      busExit(trip, stop, [{ ...edge, recordedBearing: false }], path),
      busExit(trip, stop, [{ ...edge, bearing: 180 }], path),
      busExit(trip, { ...stop, plannedLabel: 'A' }, [edge], path),
      busExit(trip, { ...stop, quay: { ...stop.quay!, precision: QuayPrecision.STATION } }, [edge], path),
      busExit({ ...trip, line: { ...trip.line!, mode: Mode.TRAM } }, stop, [edge], path),
      busExit({ ...trip, calls: trip.calls.slice(0, 2) }, stop, [edge], path),
    ],
    [null, null, null, null, null, null, null],
  );
  trip.calls[2].skipped = true;
  eq(exit(), null);
  trip.calls[2].skipped = false;
  trip.calls[2].quay!.pos = coord(north(-100));
  eq(exit(), null);

  const fixes = [0, 8, 16].map((m) => ({ ll: north(m), acc: 4, t: m * 700 })),
    now = fixes[2].t;
  assert(
    continuingStraight(path, 16, fixes, now) &&
      !continuingStraight(path, 16, fixes.slice(1), now) &&
      !continuingStraight(path, 16, fixes, now + 9000) &&
      !continuingStraight(
        path,
        16,
        fixes.map((f) => ({ ...f, acc: 10 })),
        now,
      ) &&
      !continuingStraight(
        path,
        16,
        fixes.map((f) => ({ ...f, speed: 0 })),
        now,
      ) &&
      !continuingStraight(
        path,
        16,
        fixes.map((f) => ({ ...f, speed: 9 })),
        now,
      ) &&
      !continuingStraight(
        path,
        16,
        fixes.map((f) => ({ ...f, course: 180 })),
        now,
      ) &&
      !continuingStraight(
        path,
        16,
        fixes.map((f) => ({ ...f, ll: offset(f.ll, 10, 0) })),
        now,
      ) &&
      !continuingStraight({ ...path, coords: [origin, north(21), offset(origin, 25, 21)] }, 16, fixes, now),
    'continuingStraight',
  );
});
test('hillStart samples the local map and only asks for streets on a hill', () => {
  const origin: LngLat = [7.43223, 46.9376],
    north = (m: number) => offset(origin, 0, m);
  const street = { a: north(-25), b: north(100), separated: false },
    hill: Parameters<typeof hillStart>[0] = {
      net: true,
      coords: [origin, north(22), north(100)],
      facts: { stairsUp: 0, stairsDown: 0, lifts: 0, escalators: 0, approximate: false },
    };
  const { toXY } = localFrame(origin),
    rise = (p: LngLat) => toXY(p)[1] * 0.1;
  eq(
    [
      hillStart(hill, rise, () => [street]),
      hillStart(
        hill,
        (p) => -rise(p),
        () => [street],
      ),
    ],
    ['Walk uphill', 'Walk downhill'],
  );
  eq(
    hillStart(hill, rise, () => [{ ...street, separated: true }]),
    null,
  );
  const unexpected = (): never => {
    throw new Error('unexpected map read');
  };
  eq(
    hillStart(hill, () => NaN, unexpected),
    null,
  );
  eq(hillStart({ ...hill, approxTo: 1 }, unexpected, unexpected), null);

  const map = stubs.find(([file]) => file === 'map.ts')![2]!.map as { style?: unknown };
  const tile = (z: number, data: object) => {
    const canonical = { z, x: Math.floor(G.mercX(origin[0]) * 2 ** z), y: Math.floor(G.mercY(origin[1]) * 2 ** z) };
    return { getRenderableIds: () => [0], getTileByID: () => ({ tileID: { canonical, overscaledZ: 16 }, ...data }) };
  };
  const grade = (metres: number, at: number) => TR.walkingGrade(hill, { ll: origin, acc: 4, t: 0 }, at, metres);
  eq(grade(0, 0), null);
  map.style = {
    projection: {},
    tileManagers: {
      'terrain-dem': tile(13, { dem: { dim: 512, sampleBilinear: (_x: number, y: number) => 600 - y } }),
      'base_v1.0.0': tile(14, {
        querySourceFeatures: (out: object[]) =>
          out.push({
            properties: { class: 'minor' },
            geometry: { type: 'LineString', coordinates: [street.a, street.b] },
          }),
      }),
    },
  };
  try {
    eq([grade(0, 0), grade(12, 0), grade(0, 21000)], ['Walk uphill', null, null]);
  } finally {
    delete map.style;
  }
});

finish('walk_nav');
