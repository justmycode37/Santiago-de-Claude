// Tests for via handling across replanning, history reload, GPS tracking & engine refusals (20 scenarios).
//   node --experimental-test-module-mocks apps/web/tests/test_via_plan.mts
import { resolveSettings } from '../src/settings-store.ts';
import planSteps from '../../../shared/plan-flow.json' with { type: 'json' };
import SERVER from '../../../shared/server.json' with { type: 'json' };
import fs from 'node:fs';
import { create, type MessageInitShape } from '@bufbuild/protobuf';
import {
  LiveState,
  Mode,
  QuayNoun,
  QuayPrecision,
  WalkKind,
  WalkStepKind,
  coord,
  pathOf,
  type Leg,
  type Quay,
  type RideLeg,
} from '../src/kante-api.ts';
import {
  LegSchema,
  PlanResponseSchema,
  QuaySchema,
  RideLegSchema,
  StopCallSchema,
  TripSchema,
  WalkSchema,
} from '../src/gen/kante/v1/engine_pb.js';
import {
  chosen,
  APP_URL,
  SRC_URL,
  check,
  deepEq,
  eq,
  fakeClassList,
  fakeModule,
  finish,
  group,
  loadMod,
  nothing,
  sayer,
  withRules,
} from './test-util.mts';

type LngLat = [number, number];
const O: LngLat = [7.4405, 46.9485],
  KX = 111195 * Math.cos((O[1] * Math.PI) / 180),
  KY = 111195;
const at = (e: number, n: number): LngLat => [O[0] + e / KX, O[1] + n / KY];

class FEl {
  id = '';
  className = '';
  textContent = '';
  innerHTML = '';
  title = '';
  type = '';
  value = '';
  placeholder = '';
  hidden = false;
  translate = true;
  offsetHeight = 0;
  selectedIndex = 0;
  parent: FEl | null = null;
  children: FEl[] = [];
  options: FEl[] = [];
  style: Record<string, unknown> = { setProperty: nothing, removeProperty: nothing };
  dataset: Record<string, string> = {};
  classList = fakeClassList();
  private on = new Map<string, ((e?: unknown) => void)[]>();
  attrs: Record<string, string> = {};
  setAttribute = (k: string, v: string) => {
    this.attrs[k] = v;
  };
  removeAttribute = nothing;
  remove = () => void (this.at && (this.at.rows = this.at.rows.filter((k) => k !== this)));
  at: FEl | null = null;
  focus = nothing;
  blur = nothing;
  add = nothing;
  getAttribute = () => null;
  querySelector = () => new FEl();
  querySelectorAll = () => [];
  closest = () => (this.row ??= new FEl());
  row: FEl | null = null;
  rows: FEl[] = [];
  before = (...k: FEl[]) => {
    this.rows.push(...k);
    k.forEach((x) => (x.at = this));
  };
  cloneNode = () => new FEl();
  getBoundingClientRect = () => ({ top: 0, left: 0, width: 0, height: 0, bottom: 0, right: 0 });
  addEventListener = (k: string, f: (e?: unknown) => void) => this.on.set(k, [...(this.on.get(k) || []), f]);
  fire = (k: string) => (this.on.get(k) || []).forEach((f) => f({}));
  append = (...k: (FEl | string)[]) =>
    k.forEach((c) => typeof c !== 'string' && this.children.push(Object.assign(c, { parent: this })));
  appendChild = (c: FEl) => (this.append(c), c);
  replaceChildren = (...k: (FEl | string)[]) => this.append(...((this.children = []), k));
  contains = (c: unknown): boolean => c === this || this.children.some((x) => x.contains(c));
  buttons = () => this.children.filter((c) => c.className === 'toast-act');
}
const byId = new Map<string, FEl>(),
  listeners = new Map<string, ((e: unknown) => void)[]>();
const page = {
  body: new FEl(),
  documentElement: new FEl(),
  hidden: false,
  activeElement: null as FEl | null,
  addEventListener: nothing,
  querySelectorAll: () => [],
  getElementById: (id: string) => byId.get(id) || byId.set(id, Object.assign(new FEl(), { id })).get(id)!,
  createElement: () => new FEl(),
  createElementNS: () => new FEl(),
  createTextNode: (t: string) => Object.assign(new FEl(), { textContent: t }),
};
const hist = {
  entries: [{ state: null as unknown, url: '/' }],
  i: 0,
  go: nothing as (n: number) => void,
  get state() {
    return structuredClone(this.entries[this.i].state);
  },
  pushState(s: unknown, _t: string, url: string) {
    this.entries.splice(++this.i, Infinity, { state: structuredClone(s), url });
  },
  replaceState(s: unknown, _t: string, url: string) {
    this.entries[this.i] = { state: structuredClone(s), url };
  },
};
let inFrame = false;
Object.assign(globalThis, {
  document: page,
  window: globalThis,
  history: hist,
  location: { pathname: '/', search: '', href: 'https://app.test/' },
  addEventListener: (k: string, f: (e: unknown) => void) => listeners.set(k, [...(listeners.get(k) || []), f]),
  requestAnimationFrame: (f: () => void) => {
    if (!inFrame) {
      inFrame = true;
      try {
        f();
      } finally {
        inFrame = false;
      }
    }
    return 0;
  },
  MutationObserver: class {
    observe = nothing;
  },
  HTMLElement: FEl,
  Element: FEl,
  Node: FEl,
  innerWidth: 400,
  innerHeight: 800,
});

const any: unknown = new Proxy(function () {}, {
  get: (_t, k) => (k === Symbol.toPrimitive ? () => '' : k === 'then' ? undefined : any),
  apply: () => undefined,
  construct: () => any as object,
  set: () => true,
});
const REAL = new Set(
  [
    'app/pill.ts',
    'app/map-cover.ts',
    'app/follow.ts',
    'app/tracking.ts',
    'app/journey-steps.ts',
    'follow-wire.ts',
    'own.ts',
    'app/live-line.ts',
    'app/journey-nav.ts',
    'app/trip-ends.ts',
    'app/location.ts',
    'app/geo-core.ts',
    'app/geo-watch.ts',
    'map-style.ts',
    'app/state.ts',
    'layers.ts',
    'application.ts',
    'plan-flow.ts',
    'plan-wire.ts',
    'station-identity.ts',
    'startup-policy.ts',
    'engine-journey.ts',
    'ride-name.ts',
    'shared-journey.ts',
    'kante-api.ts',
    'geo.ts',
    'swiss-time.ts',
    'gps-filter.ts',
    'toast.ts',
    'announce.ts',
    'line-colors.ts',
    'dom.ts',
    'app/journey-actions.ts',
    'app/ride-detect.ts',
    'app/ride-facts.ts',
    'live-position.ts',
    'app/ride-trouble.ts',
    'app/journey-notes.ts',
    'said.ts',
    'app/via-host.ts',
    'search-history.ts',
    'search-intent.ts',
    'app/line-ui.ts',
    'store.ts',
    'rules.ts',
    'rules-door.ts',
  ].map((f) => new URL(f, SRC_URL).href),
);

let clock = Math.floor(Date.now() / 60000) * 60000,
  renders = 0,
  metaKnown = true;
Date.now = () => clock;
let answer: object | ((b: never) => object) | null = null;
let reverseFails = 'refused';
let refuseVia: boolean | ((b: { options?: { walkSpeed?: number; maxWalkMin?: number } }) => boolean) = false;
const STATIONS = new Map<string, [number, number]>(),
  bodies: PlanBody[] = [];
type End = { id?: string; pos?: { latE7: number; lonE7: number } };
type PlanBody = {
  start?: { case: string; value: End };
  to?: End;
  via?: { place?: object; stayS: number }[];
  time?: number;
  arriveBy?: boolean;
  page?: string;
  choose?: { wanted?: { rides: string } };
};
function atEnd(b: { via?: { place?: End }[]; to?: End; start?: { case?: string; value?: End } }) {
  const v = b.via?.[0];
  if (!v) return false;
  const ll = (p: End): [number, number] | null =>
    (p.id && STATIONS.get(p.id)) || (p.pos ? [p.pos.lonE7 / 1e7, p.pos.latE7 / 1e7] : null);
  const st = (p: End) => (p.id?.startsWith('st:') ? p.id : undefined),
    vs = v.place ? st(v.place) : undefined,
    vll = v.place ? ll(v.place) : null;
  const ends = [b.to, b.start?.case === 'from' ? b.start.value : undefined].filter((e): e is End => !!e);
  return ends.some((e) =>
    vs ? st(e) === vs : !!vll && !!ll(e) && Math.hypot((vll[0] - ll(e)![0]) * KX, (vll[1] - ll(e)![1]) * KY) < 10,
  );
}
const prefs = {
  walkKmh: 4.68,
  stepFree: false,
  fewerStairs: false,
  noEscalators: false,
  wheelchair: false,
  extraChangeMin: 0,
  maxWalkMin: 20,
  lessOutside: false,
};
const endPin = () => ({
  at: null as LngLat | null,
  show(at?: LngLat | null) {
    this.at = at ?? null;
  },
});
const viaPins = [endPin(), endPin(), endPin()],
  pinsOn = () => viaPins.map((p) => !!p.at);
let joined: object | null = null,
  vehiclesAsked = 0,
  tripsAsked = 0,
  around: { vehicles: object[] } | null = null,
  onboard = 'idle',
  cardsEnded = 0,
  trip: object | null = null,
  gone = false; // (`gone`: every ride was measured leaving)
let refreshes = 0;
let clockOff = 0;
const clockSaid: (() => void)[] = [],
  settingsSaid: (() => void)[] = [],
  shownSaid: (() => void)[] = [];
const given: Record<string, Record<string, unknown>> = {
  '../engine.ts': {
    KANTE: {
      onMeta: nothing,
      base: 'https://engine.test',
      ok: () => metaKnown,
      ready: async () => null,
      plan: async (b: PlanBody) => {
        bodies.push(structuredClone(b));
        if (
          (b.via?.length && (typeof refuseVia === 'function' ? refuseVia(b as never) : refuseVia)) ||
          atEnd(b as never)
        )
          throw Object.assign(new Error('engine: a via station or place is an end of the journey'), {
            reason: 'refused',
            code: 3,
          });
        return chosen(await (typeof answer === 'function' ? answer(b as never) : answer), b as never);
      },
      failure: (e: { reason?: string } | null) => e?.reason ?? null,
      isSoon: (e: { isSoon?: boolean } | null) => !!e?.isSoon,
      available: () => true,
      vehicles: async () => (vehiclesAsked++, around),
      trip: async () => (tripsAsked++, trip),
      liveTrip: async () => (tripsAsked++, trip),
      refresh: async () => (refreshes++, null),
      reverse: async (id: string) => {
        const stop = [qQ, qR, quay('v', V, 'Via')].find((q) => q.stationId === id);
        if (stop) return { name: stop.stationName, pos: stop.pos };
        throw Object.assign(new Error('engine: unknown station'), { reason: reverseFails });
      },
      uicOf: () => null,
      walk: () => Promise.reject(new Error('down')),
    },
  },
  '../outside.ts': { outside: () => null },
  '../places.ts': { PlaceSearch: { reverse: async () => null } },
  '../settings.ts': {
    SETTINGS: {
      prefs: () => prefs,
      routing: () => resolveSettings(prefs).options,
      journey: () => ({}),
      onChange: (f: () => void) => settingsSaid.push(f),
    },
  },
  '../live.ts': {
    KANTE_LIVE: {
      glide: () => null,
      liveInfoOf: () => (gone ? { observedSeq: 9 } : null),
      advance: () => null,
      runOrWait: () => ({ text: '', level: 'ok' }),
      bboxOf: nothing,
      journeyLike: () => ({ name: '' }),
      isLive: () => false,
      liveDep: (c: { dep?: number }) => c.dep ?? null,
      liveText: () => ({ text: '' }),
      depMeasured: () => false,
    },
  },
  'map.ts': {
    map: {
      getCenter: () => ({ toArray: () => O }),
      getZoom: () => 15,
      center: O,
      show: nothing,
      flyTo: nothing,
      jumpTo: nothing,
      on: nothing,
      isZooming: () => false,
      easeTo: nothing,
      fitBounds: nothing,
      getBounds: () => ({ contains: () => true }),
    },
    openedOnFallback: false,
    CH_BOUNDS: [
      [5.9, 45.8],
      [10.5, 47.9],
    ],
    LAST_LOCATION_KEY: { set: nothing },
    dropPadding: nothing,
  },
  'sheet.ts': {
    kBadge: (l: { name: string }) => Object.assign(new FEl(), { textContent: l.name }),
    sheetDetent: 'mid',
    MODE_NAME: {},
    openDirs: new Set(),
    openStops: new Set(),
    openWays: new Set(),
    overSearch: () => false,
    nameSpan: (t: string) => Object.assign(new FEl(), { textContent: t }),
    h: (_t: string, _c: string | null, ...k: FEl[]) => Object.assign(new FEl(), { children: k }),
  },
  'sheet-content.ts': {
    endOnboard: () => {
      cardsEnded++;
    },
    renderSheet: () => {
      renders++;
    },
    optionCount: () => S.journey.options?.list?.length ?? 1,
    onboardState: () => ({ kind: onboard }),
    connStart: (c: { t0: number }) => c.t0,
    connEnd: (c: { t1: number }) => c.t1,
  },
  // (as the real one: test_walkrefine.mts holds it to that)
  'routing.ts': {
    endJourney: (keep?: boolean) => {
      S.journey.dest = undefined;
      if (!keep)
        Object.assign(S.journey, { via: null, query: { mode: 'dep', date: '', time: '' } }) &&
          (S.searchState.tripStart = null);
    },
  },
  'live-engine.ts': { rideTrip: () => (gone ? {} : null), rideOn: (...a: unknown[]) => LIVE.rideOn(...a) },
  'journey-map.ts': { friendPaths: () => [] },
  'live-vehicles.ts': {
    vehShowsTrip: () => false,
    levelShort: String,
    platformOf: () => '–',
    platformWord: () => 'Platform',
    splitPlatform: () => ({}),
  },
  'vehicle-follow.ts': { followsRide: () => false, vehicleFollowing: () => false },
  'platforms.ts': { engineFailure: () => null, platformKey: () => '' },
  'search.ts': {
    inputs: { from: new FEl(), to: new FEl(), via: new FEl() },
    toks: { via: new FEl(), from: new FEl(), to: new FEl() },
    clears: { via: new FEl(), from: new FEl(), to: new FEl() },
    destMarker: endPin(),
    startMarker: endPin(),
    viaMarkers: viaPins,
    FIELDS: [],
    list: new FEl(),
    wrap: new FEl(),
    form: new FEl(),
  },
  '../join-trip.ts': { joinPlans: async () => joined, meetingOf: () => null },
  '../extensions/slots.ts': { SLOTS: { render: nothing, forget: nothing, on: nothing } },
  '../now.ts': {
    CLOCK: { offset: () => clockOff, onChange: (f: () => void) => clockSaid.push(f) },
    nowMs: () => Date.now() + clockOff,
    toNow: (t: number) => t + clockOff,
    engineNow: () => Date.now() / 1000,
  },
};
const wanted = new Map<string, Set<string>>();
for (const href of [...REAL, new URL('live-engine.ts', APP_URL).href])
  for (const m of fs
    .readFileSync(new URL(href), 'utf8')
    .matchAll(/^import\s+(type\s+)?\{([^}]*)\}\s+from\s+'(\.[^']+\.ts)'/gm)) {
    const to = !m[1] ? new URL(m[3], href).href : '';
    if (!to || REAL.has(to)) continue;
    const names = m[2]
      .split(',')
      .map((n) => n.trim())
      .filter((n) => n && !n.startsWith('type '))
      .map((n) => n.split(/\s+as\s+/)[0]);
    wanted.set(to, new Set([...(wanted.get(to) || []), ...names]));
  }
for (const [href, names] of wanted) {
  if (/\/marks\.ts$/.test(href)) continue; // (come with map.ts)
  const own = Object.entries(given).find(([f]) => new URL(f, APP_URL).href === href)?.[1] || {};
  fakeModule(
    href,
    href === new URL('map.ts', APP_URL).href
      ? own
      : Object.fromEntries([...names].map((n) => [n, n in own ? own[n] : any])),
    SRC_URL,
  );
}
class Marker {
  _map: object | null = null;
  setLngLat = () => this;
  addTo = () => ((this._map = {}), this);
  remove = () => ((this._map = null), this);
  getElement = () => new FEl();
  setRotation = () => this;
  setOpacity = () => this;
}
type Via = { title: string; lngLat: LngLat; stayS: number; kanteId?: string };
withRules();
await (await loadMod('rules.ts', SRC_URL)).loadRules();
const say = await sayer();
const S = (await loadMod('app/state.ts', SRC_URL)) as {
  journey: {
    dest?: { title: string; lngLat: LngLat };
    via: Via | null;
    steps: {
      type: string;
      got?: { at: number; ll: LngLat };
      t0?: number | null;
      t1?: number | null;
      kanteWalk?: boolean;
    }[];
    step: number;
    overview: boolean;
    conn: object | null;
    list: boolean;
    req: number;
    query: { mode: string; date: string; time: string; at?: number };
    origin: { ll: LngLat; label: string } | null;
    options: { earlier: boolean; list?: object[] } | null;
    shared: object | null;
    join: object | null;
    from: string;
  };
  sheet: { msg: string };
  tracking: {
    track: { off: boolean; missed?: object | null } | null;
    geoVersion: number;
    autoStep: number;
    userPickedAt: number;
    viaAsk: number;
  };
  searchState: { tripStart: { title: string; lngLat: LngLat; kanteId?: string } | null };
};
const [{ LAYERS }, PILL, LL, NAV, TE, LOC, EJ, SJ, JA, STEPS, TRACK, FOLLOW] = await Promise.all(
  [
    'layers.ts',
    'app/pill.ts',
    'app/live-line.ts',
    'app/journey-nav.ts',
    'app/trip-ends.ts',
    'app/location.ts',
    'engine-journey.ts',
    'shared-journey.ts',
    'app/journey-actions.ts',
    'app/journey-steps.ts',
    'app/tracking.ts',
    'app/follow.ts',
  ].map((m) => loadMod(m, SRC_URL)),
);
const LIVE = await import(new URL('live-engine.ts?own', APP_URL).href); // (itself: the others have `given`'s)
FOLLOW.hosts.hear = LIVE.askLive;
interface Sent {
  to: { id?: string };
  from: { id?: string; lat?: number; lon?: number };
  via: object[];
  rides: string;
  at: number;
}
const rules = (await loadMod('rules.ts', SRC_URL)).rulesNow(),
  inLink = (link: string) => rules('share', { read: { link, now: nowSec() } }) as Sent | null;
const J = EJ.KanteJourney,
  RIDES = EJ.ridesOf,
  LEFT_OUT = EJ.viaLeftOut;
const LEFT = 'Pin is too close to the start or destination to route through it. Planned without it this time.';
const settle = async (n = 1) => {
  for (let i = 0; i < n; i++) await new Promise((r) => setImmediate(r));
};
LAYERS.start();
await settle();

const said: string[] = [],
  toast = page.getElementById('toast'),
  putToast = toast.replaceChildren.bind(toast);
toast.replaceChildren = (...k: (FEl | string)[]) => {
  said.push(k.map((x) => (typeof x === 'string' ? x : x.textContent)).join(''));
  putToast(...k);
};
const shown = () => toast.classList.contains('show'),
  button = (label: string) => toast.buttons().find((b) => b.textContent === label);
const resetLogs = (clearSaid = false) => {
  bodies.length = 0;
  if (clearSaid) said.length = 0;
};
const nowSec = () => Math.floor(clock / 1000);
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
const lengthM = (g: LngLat[]) =>
  g.slice(1).reduce((m, p, k) => m + Math.hypot((p[0] - g[k][0]) * KX, (p[1] - g[k][1]) * KY), 0);
const walkLeg = (kind: WalkKind, g: LngLat[], dep: number, durationS: number, q?: Quay): Leg =>
  create(LegSchema, {
    kind: {
      case: 'walk',
      value: create(WalkSchema, {
        kind,
        from: { name: 'A', pos: coord(g[0]) },
        to: { name: q ? q.stationName : 'B', pos: coord(g.at(-1)!), quay: q },
        dep,
        arr: dep + durationS,
        durationS,
        distanceM: Math.round(lengthM(g)),
        stairsUp: 0,
        stairsDown: 0,
        lifts: 0,
        escalators: 0,
        stepFree: true,
        approximate: false,
        geometry: pathOf(g),
        levels: g.map(() => ({ level: 0 })),
        steps: [{ kind: WalkStepKind.DEPART, text: 'Head east', distM: 50, durS: 40, from: 0, to: g.length - 1 }],
      }),
    },
  });
const ride = (id: string, a: Quay, dep: number, b: Quay, arr: number): Leg =>
  create(LegSchema, {
    kind: {
      case: 'ride',
      value: create(RideLegSchema, {
        tripId: id,
        serviceDate: '2026-11-24',
        line: { name: id, category: 'B', mode: Mode.BUS, operator: 'BERNMOBIL' },
        headsign: 'x',
        from: { seq: 1, quay: a, dep, aimedDep: dep, live: true },
        intermediate: [],
        to: { seq: 2, quay: b, arr, aimedArr: arr, live: true },
        geometry: '',
        live: LiveState.PREDICTED,
      }),
    },
  });
const V = at(200, 0),
  Q = at(400, -100),
  R = at(400, -600),
  DEST = { title: 'Kornhausplatz', lngLat: at(400, -620) };
const qQ = quay('q', Q, 'Bern, Zytglogge'),
  qR = quay('r', R, 'Bern, Kornhausplatz'),
  STRAIGHT = [O, at(100, 0), V];
const via = (): Via => ({ title: 'Pin', lngLat: V, stayS: 900 });
const plan = (deps: number[], from = false, toG = STRAIGHT, more: { earlier?: string } = {}) =>
  create(PlanResponseSchema, {
    ...more,
    journeys: deps.map((d, k) => {
      const toS = Math.round(lengthM(toG) / 1.3),
        onS = 154,
        onDep = d + (from ? 0 : toS + 900),
        busDep = onDep + onS + 60;
      const legs = [
        ...(from ? [] : [walkLeg(WalkKind.TO_VIA, toG, d, toS)]),
        walkLeg(WalkKind.FROM_VIA, [V, at(400, 0), Q], onDep, onS, qQ),
        ride(`10-${k}`, qQ, busDep, qR, busDep + 300),
      ];
      return {
        id: `j${d}`,
        dep: d,
        arr: busDep + 300,
        durationS: busDep + 300 - d,
        transfers: 0,
        walkS: 300,
        walkM: 400,
        legs,
      };
    }),
  } as MessageInitShape<typeof PlanResponseSchema>);
const fromHere = (from: LngLat, deps: number[], on: Leg[] = []) => {
  const g = [from, at(400, 0), Q],
    gS = Math.round(lengthM(g) / 1.3);
  return create(PlanResponseSchema, {
    journeys: deps.map((d) => ({
      id: `p${d}`,
      dep: d,
      arr: d + gS + 360,
      durationS: gS + 360,
      transfers: 0,
      walkS: gS,
      walkM: 300,
      legs: [walkLeg(WalkKind.ACCESS, g, d, gS, qQ), ride('11-0', qQ, d + gS + 60, qR, d + gS + 360), ...on],
    })),
  } as MessageInitShape<typeof PlanResponseSchema>);
};
// The phone answers with where it last was, unless `phone.lost`; `asked`: how often it was asked
const phone = { at: O, lost: false, asked: 0 };
const geolocation = {
  getCurrentPosition: (ok: (p: object) => void, no: (e: object) => void) => {
    phone.asked++;
    queueMicrotask(() =>
      phone.lost
        ? no({ code: 3 })
        : ok({ coords: { longitude: phone.at[0], latitude: phone.at[1], accuracy: 300 }, timestamp: clock }),
    );
  },
};
Object.defineProperty(navigator, 'geolocation', { configurable: true, value: geolocation });
const fix = async (e: number, n: number, atMs?: number, accuracy = 10) => {
  phone.at = at(e, n);
  if (atMs != null) clock = atMs;
  LOC.onPosition({ coords: { longitude: at(e, n)[0], latitude: at(e, n)[1], accuracy }, timestamp: clock });
  await settle();
};
async function planFrom(
  from: LngLat,
  deps: number[],
  opts: {
    keepQuery?: boolean;
    fromVia?: boolean;
    toG?: LngLat[];
    earlier?: string;
    without?: boolean;
    on?: Leg[];
  } = {},
) {
  S.journey.origin = { ll: from, label: 'Map centre' };
  answer = opts.without
    ? fromHere(from, deps, opts.on)
    : plan(deps, opts.fromVia, opts.toG, opts.earlier ? { earlier: opts.earlier } : {});
  resetLogs();
  await PILL.startJourney(S.journey.dest!, opts.keepQuery ?? true, S.journey.origin);
  await settle();
  return bodies.at(-1);
}
const histLayers = () =>
  (hist.state as { layers?: { layers: { k: string; d?: { via?: Via; shared?: { via?: Via } } }[] } } | null)?.layers
    ?.layers || [];
const entryVia = (k = 'plan') => histLayers().find((e) => e.k === k)?.d?.via;
async function walkThere(t0: number, e0 = 0, on = 0) {
  let t = t0;
  for (let e = e0; e <= 200; e += 6.5) await fix(Math.min(e, 200), 0, (t = t0 + (e - e0) / 1.3) * 1000);
  for (let k = 4; k <= on; k += 6.5) await fix(200 + k, 0, (t += 5) * 1000);
  return t;
}
const pop = () => (listeners.get('popstate') || []).forEach((f) => f({ state: hist.state }));
async function stepHist(delta: number, n = 3) {
  hist.i += delta;
  pop();
  await settle(n);
}
async function backAndForth() {
  resetLogs();
  await stepHist(-1, 1);
  await stepHist(1, 3);
}
function fresh(v: Via | null = via()) {
  clock = (Math.floor(clock / 1000 / 3600) + 2) * 3600000;
  // (a destination of its own each time: what is known of a ride is not of the one before)
  Object.assign(S.journey, { dest: { ...DEST }, via: v, query: { mode: 'dep', date: '', time: '' } });
  S.tracking.track = S.searchState.tripStart = null;
  return nowSec();
}
const stays = (b: PlanBody | undefined) => JSON.stringify(b?.via?.map((x) => x.stayS) ?? null);
const replan = async (ans?: object | null) => {
  if (ans !== undefined) answer = ans;
  resetLogs();
  LL.replan();
  await settle(2);
};
const clickBtn = async (label: string, n = 2) => {
  button(label)!.fire('click');
  await settle(n);
};
const choose = async (from: object, to: object, sh: object, saved = false, n = 3) => {
  resetLogs(true);
  TE.chooseTrip(from, to, sh, saved);
  await settle(n);
};
const showDest = async (to: object, n = 2, earlier?: string) => {
  answer = plan([nowSec()], false, STRAIGHT, earlier ? { earlier } : {});
  resetLogs(true);
  TE.showDestinationJourney(to);
  await settle(n);
};
const NOW0 = nowSec() + 3600;

group('A delayed plan, overlapping pages and a retry');
{
  const { PlanFlow } = await loadMod('plan-flow.ts', SRC_URL);
  const { rulesNow } = await loadMod('rules.ts', SRC_URL);
  {
    const flow = new PlanFlow();
    const old = flow.begin(false);
    const current = flow.begin(true);
    check(old.signal.aborted && !current.signal.aborted, 'superseding a local plan aborts only its own work');
    check(!flow.complete(old, {}), 'late results cannot complete the replacement');
    flow.cancel();
    check(current.signal.aborted && !flow.current(current), 'closing the trip stops the active request');
  }
  {
    let interrupted = false;
    const flow = new PlanFlow(() =>
      interrupted
        ? () => {
            throw new Error('interrupted bridge');
          }
        : rulesNow(),
    );
    const first = flow.begin(false);
    interrupted = true;
    flow.cancel();
    interrupted = false;
    const next = flow.begin(false);
    check(first.id === next.id && !flow.finish(first, {}), 'a late answer cannot settle a reused Rust ID');
    check(flow.finish(next, {}), 'the new request still completes');
  }
  {
    let down = false;
    const flow = new PlanFlow(() => (down ? undefined : rulesNow()));
    const ticket = flow.begin(false);
    down = true;
    check(!flow.finish(ticket, { later: 'l' }), 'a lost bridge cannot publish results');
    check(!flow.page('later'), 'there is no page of what was lost');
    down = false;
    check(!!flow.begin(true), 'a retry starts over');
  }
  {
    const flow = new PlanFlow();
    const loading = flow.reserve();
    flow.cancel();
    check(!loading(), 'a closed trip cannot dispatch after loading the rules');
    const plan = { earlier: 'earlier', later: 'later' };
    const tickets = new Map<string, ReturnType<typeof flow.begin>>();
    for (const [i, { event, ticket, expect }] of planSteps.entries()) {
      let outcome: string;
      switch (event) {
        case 'start':
        case 'retry':
        case 'earlier':
        case 'later': {
          const next = event === 'start' || event === 'retry' ? flow.begin(event === 'retry') : flow.page(event);
          if (next && ticket) tickets.set(ticket, next);
          outcome = next ? 'accepted' : 'rejected';
          break;
        }
        case 'success':
        case 'failure': {
          const prior = ticket && tickets.get(ticket);
          if (!prior) throw new Error('Missing ticket ' + ticket);
          outcome = flow.finish(prior, event === 'success' ? plan : undefined) ? 'accepted' : 'rejected';
          if (outcome === 'accepted') check(!flow.finish(prior, plan), 'duplicate completion rejected');
          break;
        }
        case 'restore':
          flow.restore(plan);
          outcome = 'accepted';
          break;
        case 'cancel':
          flow.cancel();
          outcome = 'accepted';
          break;
        default:
          throw new Error(event);
      }
      check(outcome === expect, 'step ' + i + ' ' + event + ' expected ' + expect + ' got ' + outcome);
    }
  }
}

group('1-4: GPS short of via, reload/Earlier, 3 m start refusal & new destination');
{
  clock = NOW0 * 1000;
  Object.assign(S.journey, { dest: DEST, via: via(), query: { mode: 'dep', date: '', time: '' } });
  const ROUND = [O, at(180, 30), at(180, 120), at(300, 120), at(300, 0), V];
  await planFrom(O, [NOW0], { toG: ROUND });
  check(S.journey.steps.length > 0 && !!S.journey.conn, '1. planned through via');
  (S.journey.steps[0] as unknown as { lines: LngLat[][] }).lines = [ROUND];
  S.tracking.geoVersion++;
  await fix(180, 20, (NOW0 + Math.round(lengthM(ROUND) / 1.3) + 60) * 1000);
  await fix(181, 20);
  check(!S.journey.steps[0].got, '1. GPS short of walk end not there');
  clock += 120000;
  await replan();
  check(!!bodies.at(-1)?.via?.length && bodies.at(-1)!.via![0].stayS === 900, '1. replan asks full 900 s');

  const t2 = fresh();
  await planFrom(O, [t2], { earlier: 'e1' });
  check(
    entryVia()?.title === 'Pin' &&
      entryVia()?.stayS === 900 &&
      Object.keys(entryVia()!).sort().join() === 'lngLat,stayS,title',
    '2. clean history entry',
  );
  const t2e = await walkThere(t2, 0, 30);
  check(Object.keys(S.journey.via!).sort().join() === 'lngLat,stayS,title', '2. via object unchanged by GPS');
  clock = (t2e + 300) * 1000;
  answer = plan([nowSec()], false, STRAIGHT, { earlier: 'e2' });
  await backAndForth();
  check(stays(bodies.at(-1)) === '[900]', '2. reload keeps full 900 s');
  resetLogs();
  const more = await J.more(S.journey.options!, 'earlier');
  check(
    more && bodies.length === 1 && bodies[0].page === 'e2' && stays(bodies[0]) === '[900]',
    '2. Earlier keeps full 900 s',
  );

  const t3 = fresh();
  said.length = 0;
  const b3 = await planFrom(at(203, 0), [t3, t3 + 600], { without: true });
  check(
    bodies.length === 2 &&
      stays(bodies[0]) === '[900]' &&
      !!b3 &&
      !b3.via &&
      said.includes(LEFT) &&
      S.journey.via?.stayS === 900 &&
      entryVia()?.stayS === 900,
    '3. 3 m start refused then retried',
  );
  check(b3?.time === undefined || b3.time <= t3, '3. keeps asked time');
  await fix(203, 0, clock + 300000);
  said.length = 0;
  await replan(fromHere(at(203, 0), [nowSec()]));
  check(
    !toast.buttons().length &&
      bodies.length === 2 &&
      stays(bodies[0]) === '[900]' &&
      !bodies[1].via &&
      said.includes(LEFT) &&
      S.journey.via?.stayS === 900,
    '3. replan 3 m not asked',
  );
  for (let e = 206; e <= 223; e += 3) await fix(e, 0, clock + 3000);
  await replan(plan([nowSec()]));
  check(!toast.buttons().length && bodies.length === 1 && stays(bodies[0]) === '[900]', '3. replan 20 m through via');

  const t4 = fresh();
  await planFrom(O, [t4]);
  await walkThere(t4, 0, 30);
  await showDest({ title: 'Elsewhere', lngLat: at(-500, -800) });
  check(stays(bodies.at(-1)) === '[900]', '4. new destination asks full 900 s');
}

group('5: "Have you been to …?" toast confirmation');
{
  type Timer = { at: number; f: () => void; dead: boolean };
  let timers: Timer[] = [],
    tnow = 0;
  const real = { set: globalThis.setTimeout, clear: globalThis.clearTimeout };
  Object.assign(globalThis, {
    setTimeout: (f: () => void, ms = 0) => (timers.push({ at: tnow + ms, f, dead: false }), timers.at(-1)!),
    clearTimeout: (t?: Timer) => {
      if (t) t.dead = true;
    },
  });
  const advance = async (ms: number, n = 1) => {
    tnow += ms;
    for (const t of timers.filter((x) => !x.dead && x.at <= tnow)) {
      t.dead = true;
      t.f();
    }
    await settle(n);
  };
  const ask = async () => {
    LL.replan();
    await settle();
  };
  const ready = async (askNow = true) => {
    const t0 = fresh();
    await planFrom(O, [t0]);
    clock = t0 * 1000;
    await walkThere(t0 + 900, 0, 0);
    await walkThere(nowSec() + 900, 200, 120);
    answer = plan([nowSec()]);
    resetLogs();
    timers = [];
    if (askNow) await ask();
  };
  await ready();
  check(shown() && toast.buttons().length === 2 && !bodies.length, '5a. asks before replanning');
  button('Yes')!.fire('focus');
  await advance(12000);
  check(shown() && !bodies.length, '5b. stays while focused');
  await clickBtn('Yes');
  check(S.journey.via === null && bodies.length === 1 && !bodies[0].via, '5c. Yes drops via');
  await ready();
  await clickBtn('No');
  check(S.journey.via?.title === 'Pin' && bodies.length === 1 && stays(bodies[0]) === '[900]', '5d. No keeps via');
  await ready();
  await advance(5000, 0);
  await ask();
  await advance(6000);
  check(shown() && !bodies.length, '5e. re-ask resets timeout');
  await clickBtn('Yes');
  check(S.journey.via === null && bodies.length === 1, '5f. Yes on second drops via');
  await ready();
  toast.fire('pointerenter');
  await advance(12000);
  check(shown() && !bodies.length, '5g. pointer hover holds toast');
  toast.fire('pointerleave');
  await advance(3100, 2);
  check(
    !shown() && S.journey.via?.title === 'Pin' && bodies.length === 1 && stays(bodies[0]) === '[900]',
    '5h. leave expires & keeps via',
  );
  await ready(false);
  for (let k = 0; k < 15; k++) await fix(325, 0, clock + 60000);
  resetLogs();
  await ask();
  check(shown(), '5i. asks when stay over');
  await advance(10100, 2);
  check(!shown() && bodies.length === 1 && stays(bodies[0]) === '[900]', '5j. timeout keeps full 900 s');
  await ready();
  S.journey.list = true;
  await clickBtn('No');
  check(!bodies.length, '5k. list ignores stale answer');
  S.journey.list = false;
  await ready();
  S.journey.list = true;
  S.tracking.viaAsk++;
  S.journey.list = false;
  await clickBtn('Yes');
  check(!bodies.length && S.journey.via?.title === 'Pin', '5l. viaAsk invalidates prior toast');
  await ready();
  toast.fire('pointerenter');
  button('Yes')!.fire('focus');
  button('Yes')!.fire('blur');
  await advance(5000);
  check(shown() && !bodies.length, '5m. blur while hovered stays');
  toast.fire('pointerleave');
  await advance(3100, 2);
  check(!shown(), '5n. leaves after hover ends');
  Object.assign(globalThis, { setTimeout: real.set, clearTimeout: real.clear });
}

group('6-12: Shared/saved links, via left out, nearby ends & setVia');
{
  const t6 = fresh(null),
    dep = t6 + 600;
  const shared = { from: { title: 'Start', lngLat: V }, to: DEST, mode: 'dep', at: dep, rides: '', via: via() };
  answer = fromHere(V, [dep]);
  await choose(shared.from, DEST, shared);
  const b6 = bodies.at(-1);
  check(
    S.journey.via?.stayS === 900 && !!b6 && !b6.via && b6.time === dep && said.includes(LEFT),
    '6a. link starting at via',
  );
  await backAndForth();
  check(
    S.journey.via?.title === 'Pin' && !!bodies.at(-1) && !bodies.at(-1)!.via && bodies.at(-1)!.time === dep,
    '6b. reload keeps link time',
  );
  answer = fromHere(V, [t6 + 1200]);
  TE.setVia({ ...S.journey.via!, stayS: 1200 });
  await settle(2);
  check(S.journey.via?.stayS === 1200, '6c. new stay kept');
  for (const saved of [false, true]) {
    const sh = {
      from: { title: 'Start', lngLat: at(220, 0) },
      to: DEST,
      mode: 'dep',
      at: fresh(null) + 600,
      rides: '',
      via: via(),
    };
    answer = plan([sh.at]);
    await choose(sh.from, DEST, SJ.valid(sh)!, saved);
    check(
      S.journey.via?.title === 'Pin' && stays(bodies.at(-1)) === '[900]',
      `6d. ${saved ? 'saved' : 'link'} 20 m off via`,
    );
    await backAndForth();
    check(S.journey.via?.title === 'Pin' && stays(bodies.at(-1)) === '[900]', `6e. ${saved ? 'saved' : 'link'} reload`);
  }
  S.searchState.tripStart = null;

  const t7 = fresh();
  await planFrom(at(203, 0), [t7 + 900], { without: true });
  let t = t7 + 900;
  for (let e = 203; e <= 400; e += 6.5) await fix(e, 0, (t += 5) * 1000);
  for (let n = 0; n >= -60; n -= 6.5) await fix(400, n, (t += 5) * 1000);
  await replan(plan([nowSec()]));
  check(
    !button('Yes') && stays(bodies.at(-1)) === '[900]' && S.journey.via?.stayS === 900,
    '7a. gone from left-out via not asked',
  );
  fresh({ title: 'Pin', lngLat: DEST.lngLat, stayS: 900 });
  said.length = 0;
  const here = at(400, -60);
  await planFrom(here, [nowSec()], { without: true });
  check(said.includes(LEFT) && !stays(bodies.at(-1)).includes('900'), '7b. via at dest left out');
  await replan(fromHere(here, [nowSec()]));
  check(!button('Yes') && bodies.length > 0, '7c. GPS at start not asked');
  answer = plan([fresh()], true);
  TE.setStart({ title: 'There', lngLat: at(215, 0) });
  await settle(2);
  check(S.journey.via?.title === 'Pin', '7d. start 15 m from via keeps via');
  S.searchState.tripStart = null;

  const t8 = fresh();
  await planFrom(O, [t8]);
  for (let e = 0, tt = t8; e <= 380; e += 6.5) await fix(e, e < 150 ? 0 : 40, (tt += 5) * 1000);
  await replan(plan([nowSec()]));
  const asked8 = shown() && bodies.length === 0;
  check(asked8, '8a. walked past 40 m off asks');
  if (asked8) await clickBtn('No');
  check(stays(bodies.at(-1)) === '[900]', '8b. No keeps full stay');

  await planFrom(O, [fresh()]);
  S.journey.dest = undefined;
  await showDest({ title: 'Restaurant', lngLat: at(300, -300) });
  check(S.journey.via?.title === 'Pin' && stays(bodies.at(-1)) === '[900]', '9. new dest after card keeps via');

  const t10 = fresh({ title: 'Bern, Zytglogge', lngLat: Q, stayS: 900, kanteId: 'st:q' });
  S.journey.origin = { ll: Q, label: 'Map centre' };
  const rideAt = (d: number) => ({
    id: `s${d}`,
    dep: d,
    arr: d + 300,
    durationS: 300,
    transfers: 0,
    walkS: 0,
    walkM: 0,
    legs: [ride(`12-${d}`, qQ, d, qR, d + 300)],
  });
  answer = create(PlanResponseSchema, {
    journeys: [rideAt(t10 + 180), rideAt(t10 + 1080)],
    earlier: 'e1',
  } as MessageInitShape<typeof PlanResponseSchema>);
  resetLogs();
  await PILL.startJourney(S.journey.dest!, true, S.journey.origin);
  await settle();
  const o10 = S.journey.options as unknown as { list: { dep: number }[]; earlier: boolean } | null,
    v10 = bodies.at(-1)?.via?.[0];
  const st10 = (v10?.place as { id?: string } | undefined)?.id === 'st:q';
  check(
    !!o10 && o10.list.length === 2 && o10.earlier && v10?.stayS === 900 && st10,
    '10. at via station offers all rides',
  );

  fresh();
  await showDest({ title: 'Kiosk', lngLat: at(215, 0) });
  check(S.journey.via?.title === 'Pin' && !!bodies.at(-1)?.via?.length, '11. dest 15 m from via kept');

  const pick = async (v: Via) => {
    resetLogs(true);
    answer = plan([nowSec()]);
    TE.setVia(v);
    await settle(2);
  };
  for (const [what, set] of [
    [
      'start',
      () => {
        S.searchState.tripStart = { title: 'Start', lngLat: at(205, 0) };
      },
    ],
    [
      'dest',
      () => {
        S.journey.dest = { title: 'Kiosk', lngLat: at(205, 0) };
      },
    ],
  ] as const) {
    fresh(null);
    set();
    await pick(via());
    check(
      S.journey.via?.title === 'Pin' &&
        bodies.length === 2 &&
        stays(bodies[0]) === '[900]' &&
        !bodies[1].via &&
        said.includes(LEFT),
      `12. via 5 m from ${what}`,
    );
    await pick({ ...via(), lngLat: at(216, 0) });
    check(
      S.journey.via?.lngLat.join() === at(216, 0).join() && bodies.length === 1 && stays(bodies[0]) === '[900]',
      `12. via 11 m from ${what}`,
    );
  }
  S.searchState.tripStart = null;
  fresh();
  S.journey.dest = { title: 'Kiosk', lngLat: at(205, 0) };
  await pick({ ...via(), title: 'Pin', lngLat: at(207, 0) });
  check(S.journey.via?.lngLat.join() === at(207, 0).join() && said.includes(LEFT), '12. replace via near dest');
  fresh(null);
  S.journey.dest = { title: 'Bern, Zytglogge', lngLat: at(400, -90), kanteId: 'st:q' } as never;
  await pick({ title: 'Pin', lngLat: Q, stayS: 600, kanteId: 'st:q' });
  check(
    S.journey.via?.kanteId === 'st:q' && bodies.length === 2 && !bodies[1].via && said.includes(LEFT),
    '12. via same station as dest',
  );
}

group('13-18: refusals, Earlier too, station point, valley/top, dropVia & no answer to GetMeta yet');
{
  const t13 = fresh();
  answer = fromHere(at(203, 0), [t13]);
  resetLogs();
  const lo = await J.plans(at(203, 0), DEST, null, undefined, via());
  check(
    bodies.map((b) => !!b.via?.length).join() === 'true,false' && LEFT_OUT(lo),
    '13a. a via too close: planned without it',
  );

  await planFrom(O, [fresh()], { earlier: 'e1' });
  const o13 = S.journey.options as unknown as { request: { body: { via?: object[] }; earlier?: string } };
  refuseVia = true;
  resetLogs();
  answer = plan([nowSec() - 600], false, STRAIGHT, { earlier: 'e2' });
  await J.more(o13, 'earlier');
  await J.more(o13, 'earlier');
  refuseVia = false;
  await J.more(o13, 'earlier');
  const sig13c = bodies.map((b) => `${b.page}:${stays(b)}`).join(' ');
  check(
    sig13c === 'e1:[900] e1:null e2:[900] e2:null e2:[900]' && LEFT_OUT(o13) && !!o13.request.body.via?.length,
    '13c. Earlier per-page refusal',
  );

  fresh();
  STATIONS.set('st:z', at(203, 0));
  await showDest({ title: 'Bern, Zytglogge', lngLat: at(240, 0), kanteId: 'st:z' }, 3, 'e9');
  const ok14a = bodies.length === 2 && stays(bodies[0]) === '[900]' && !bodies[1].via && !!S.journey.conn;
  check(ok14a && S.journey.via?.title === 'Pin' && said.includes(LEFT), '14a. engine station point refusal');
  const o14 = S.journey.options as unknown as { request: { earlier?: string } };
  resetLogs();
  answer = plan([nowSec() - 600]);
  await J.more(o14, 'earlier');
  check(bodies.length === 2 && stays(bodies[0]) === '[900]' && !bodies[1].via, '14b. Earlier refuses again');

  const X = at(600, 600),
    tal = { title: 'Hammetschwand Talstation', lngLat: X, kanteId: 'st:tal', stayS: 600 };
  const berg = { title: 'Hammetschwand Bergstation', lngLat: X, kanteId: 'st:berg' };
  const sh15 = {
    from: { title: 'Start', lngLat: O },
    to: berg,
    mode: 'dep',
    at: fresh(null) + 600,
    rides: '',
    via: tal,
  };
  answer = plan([sh15.at]);
  await choose(sh15.from, berg, sh15);
  check(
    S.journey.via?.kanteId === 'st:tal' && stays(bodies.at(-1)) === '[600]',
    '15a. valley/top same coords kept by id',
  );
  answer = plan([nowSec()]);
  TE.setStart({ title: berg.title, lngLat: X, kanteId: 'st:berg' });
  await settle(2);
  check(S.journey.via?.kanteId === 'st:tal', '15b. start at berg keeps tal via');
  S.searchState.tripStart = null;

  const viaLeft = () => {
    const hash = hist.entries[hist.i].url.split('#')[1];
    const tags = [
      S.journey.via && 'trip',
      ...histLayers()
        .filter((e) => e.d?.via || e.d?.shared?.via)
        .map((e) => e.k),
    ];
    if (hash && inLink(hash)?.via.length) tags.push('address');
    return tags.filter(Boolean).join(' ');
  };
  const t16 = fresh();
  await planFrom(O, [t16]);
  NAV.followOpened();
  await settle();
  // (it is on the walk to the first stop: the address begins there)
  check(viaLeft() === 'trip plan follow', `16a. via in trip & layers (${viaLeft()})`);
  clock = t16 * 1000;
  await walkThere(t16 + 900, 0, 0);
  await walkThere(nowSec() + 900, 200, 120);
  await replan(null);
  await clickBtn('Yes', 3);
  check(bodies.length > 0 && !bodies.some((b) => b.via) && viaLeft() === '', '16b. dropVia clears all on failure');
  answer = plan([nowSec()]);
  resetLogs();
  await stepHist(-1);
  check(!bodies.some((b) => b.via) && viaLeft() === '', '16c. Back stays without via');
  await planFrom(O, [fresh()], { earlier: 'e1' });
  renders = 0;
  TE.dropVia(false);
  check(renders > 0, '16d. dropVia redraws sheet');
  await settle();
  resetLogs();
  await J.more(S.journey.options!, 'earlier');
  check(bodies.length === 1 && !bodies[0].via && viaLeft() === '', '16e. Earlier drops via');
  const dep16 = fresh(null) + 600,
    rides16 = RIDES((plan([dep16]) as unknown as { journeys: object[] }).journeys[0]);
  const sh16 = { from: { title: 'Start', lngLat: O }, to: DEST, mode: 'dep', at: dep16, rides: rides16, via: via() };
  answer = plan([dep16]);
  await choose(sh16.from, DEST, SJ.valid(sh16)!);
  NAV.followOpened();
  await settle();
  check(viaLeft().startsWith('trip plan'), '16f. shared link followed');
  TE.dropVia(false);
  await settle();
  check(viaLeft() === '', '16g. dropVia clears link via');
  resetLogs();
  await stepHist(-1);
  check(!bodies.some((b) => b.via) && viaLeft() === '', '16h. Back after link dropVia');

  const to17 = { ...DEST, kanteId: 'st:k' },
    sv17 = { title: 'Pin', lngLat: DEST.lngLat, kanteId: 'st:k', stayS: 900 };
  const dep17 = fresh(null) + 600,
    sh17 = { from: { title: 'Start', lngLat: O }, to: to17, mode: 'dep', at: dep17, rides: '', via: sv17 };
  answer = fromHere(O, [dep17]);
  await choose(sh17.from, to17, SJ.valid(sh17)!);
  check(
    S.journey.via?.kanteId === 'st:k' &&
      bodies.length >= 2 &&
      !!bodies[0].via?.length &&
      !bodies.at(-1)!.via &&
      said.includes(LEFT),
    '17a. link via at dest',
  );
  fresh();
  metaKnown = false;
  said.length = 0;
  const b18 = await planFrom(O, [nowSec()], { earlier: 'e1' });
  resetLogs();
  await J.more(S.journey.options!, 'earlier');
  metaKnown = true;
  const hasPlace = !!(b18?.via?.[0] as { place?: object } | undefined)?.place;
  check(
    stays(b18) === '[900]' && hasPlace && stays(bodies[0]) === '[900]',
    '18. the via is sent before GetMeta has answered',
  );
}

group('24: Replan without an answer of the engine keeps the journey followed');
{
  const J = S.journey,
    cls = page.body.classList,
    down = () => Promise.reject(Object.assign(new Error('no signal'), { reason: 'down' }));
  const start = { title: 'Start', lngLat: O },
    follow = async () => {
      const t = fresh(null);
      S.searchState.tripStart = start;
      answer = fromHere(O, [t]);
      await PILL.startJourney(J.dest!, true);
      await settle();
      Object.assign(J, { query: { mode: 'dep', date: '', time: '07:30' } });
      TE.setFollowing(true);
      NAV.followOpened();
      await fix(10, 0, clock + 10000);
      await settle();
      said.length = 0;
      Object.assign(J, { join: { friend: { parts: [] }, asking: false } });
      return {
        join: (J as { join?: unknown }).join,
        conn: J.conn,
        steps: J.steps,
        options: J.options,
        origin: J.origin,
        query: J.query,
      };
    };
  const same = (was: Awaited<ReturnType<typeof follow>>) =>
    (Object.keys(was) as (keyof typeof was)[]).filter((k) => was[k] !== (J as unknown as typeof was)[k]).join();
  let was = await follow();
  await replan(down);
  check(
    !!was.conn && bodies.length === 1 && !same(was) && S.searchState.tripStart === start,
    `24a. as it was (changed: ${same(was) || 'nothing'})`,
  );
  check(
    cls.contains('following') && histLayers().some((l) => l.k === 'follow') && said.join().includes('Couldn’t replan'),
    '24b. still followed, and told',
  );
  await replan(fromHere(at(10, 0), [nowSec() + 60]));
  check(
    !!J.conn &&
      J.conn !== was.conn &&
      J.options !== was.options &&
      !S.searchState.tripStart &&
      J.query.time === '' &&
      !(J as { join?: unknown }).join,
    '24c. an answer: planned from here',
  );

  was = await follow();
  let fail!: (e: Error) => void;
  await replan(
    () =>
      new Promise((_, no) => {
        fail = no;
      }),
  );
  answer = fromHere(O, [nowSec() + 120]);
  await PILL.startJourney(J.dest!, true);
  await settle();
  const newer = J.conn;
  fail(Object.assign(new Error('no signal'), { reason: 'down' }));
  await settle(2);
  check(
    !!newer && newer !== was.conn && J.conn === newer && !said.join().includes('Couldn’t replan'),
    '24d. a newer plan stays',
  );
  TE.setFollowing(false);
  S.searchState.tripStart = null;
}

group('25: the screen stays on only while under way');
{
  let held = 0;
  const lock = () => ({
    addEventListener: nothing,
    release: async () => {
      held--;
    },
  });
  Object.defineProperty(globalThis, 'navigator', {
    configurable: true,
    value: { wakeLock: { request: async () => (held++, lock()) } },
  });
  Object.assign(page, { visibilityState: 'visible' });
  const go = async () => {
    const t = fresh(null);
    await planFrom(O, [t], { without: true });
    TE.setFollowing(true);
    await fix(10, 0, clock + 10000);
    PILL.updateProgress();
    await settle();
    return (S.journey.steps.at(-1) as unknown as { time: number }).time;
  };
  let end = await go();
  check(held === 1 && !!S.tracking.track, `25a. under way: on (${held})`);
  await fix(400, -620, end + 60000);
  PILL.updateProgress();
  await settle();
  check(!!(S.tracking.track as { arrived?: boolean } | null)?.arrived && held === 0, `25b. arrived: let go (${held})`);
  TE.setFollowing(false);
  end = await go();
  clock = end + 100000;
  PILL.updateProgress();
  await settle();
  const before = held;
  clock = end + 130000;
  PILL.updateProgress();
  await settle();
  check(before === 1 && held === 0, `25c. ended, without GPS: let go (${before}, ${held})`);
  TE.setFollowing(false);
}

group('20-23: links & shared trips');
{
  const UNREAD = 'This shared journey could not be read.';
  const dep = fresh(null) + 600,
    here = O.map((x) => x.toFixed(6)).join('~'),
    there = DEST.lngLat.map((x) => x.toFixed(6)).join('~');
  // (as the app wrote them before December 2026)
  const hash = `#r=d${dep.toString(36)}~1abc~Your+location~~${DEST.title}~~~${here}~${there}`;
  const endsNow = () => `${S.searchState.tripStart?.title} > ${S.journey.dest?.title}`;
  const openLink = async (h: string) => {
    if (S.journey.dest) Object.assign(S.journey, { dest: null, conn: null, shared: null });
    LAYERS.of('plan').closed();
    await settle(2);
    resetLogs(true);
    LAYERS.openAddress(h);
    await settle(4);
  };
  NAV.start();
  for (const bad of ['#Jsru3aQDnx', hash.slice(0, -25), '#r=x']) {
    await openLink(bad);
    check(
      said.includes(UNREAD) && !S.journey.dest && !LAYERS.of('plan').isOpen(),
      `20. damaged link is said: ${bad.slice(0, 12)}`,
    );
  }
  answer = fromHere(O, [dep]);
  for (const h of [hash, hash.replaceAll('~', '%7E')]) {
    await openLink(h);
    check(
      !said.includes(UNREAD) &&
        endsNow() === `Shared start > ${DEST.title}` &&
        !S.journey.shared &&
        bodies[0]?.time === dep &&
        said.some((s) => /^This older link/.test(s)),
      `21. an old link: its ends (not "Your location"), at its time, and that it says no trains (${endsNow()}, ${said})`,
    );
  }

  // A link of now: letters and digits, one question to the engine for the very rides, and what has changed of them
  const trip = { from: { id: 'st:q' }, to: { id: 'st:r' }, rides: `st:q|${dep}|st:r|11-0`, at: 0 },
    link = `#${rules('share', { write: { trip } })}`,
    theirs = fromHere(Q, [dep - 60, dep + 600]),
    [found, next] = theirs.journeys,
    offers = theirs.journeys.map(({ id, dep }) => ({ id, dep }));
  const stations = `#r=d${dep.toString(36)}~1abc~Start~~End~~st:r~st:q~${here}~${there}~Via~st:v~50~7.9~47.35`;
  const withVia = (v: object) => `#${rules('share', { write: { trip: { ...trip, via: [{ ...v, stay: 180 }] } } })}`;
  for (const h of [stations, withVia({ id: 'st:v' })]) {
    await openLink(h);
    const b = bodies[0],
      end = (e?: End) => [e?.id, !!e?.pos];
    deepEq(
      [b.start!.case, end(b.start!.value), end(b.to), b.via!.map((v) => [end(v.place), v.stayS])],
      ['from', [undefined, true], ['st:r', true], [[['st:v', true], 180]]],
      '21. a station link asks from where its first station is, for the stations of the others',
    );
  }
  const saved = S.journey.shared as { from: object; to: object };
  await choose({ ...saved.from, lngLat: O }, saved.to, saved);
  check(
    bodies.length === 1 && !!bodies[0].start?.value.pos,
    '21. another start in place of a link’s is asked by its position',
  );
  const text = `${new Date(dep * 1000).toLocaleTimeString('de-CH', { timeZone: 'Europe/Zurich', hour: '2-digit', minute: '2-digit' })}`,
    then = `${new Date(dep * 1000 + 120000).toLocaleTimeString('de-CH', { timeZone: 'Europe/Zurich', hour: '2-digit', minute: '2-digit' })}`;
  for (const [what, choice, says] of [
    ['as it was', { wanted: found.id, best: found.id }, ''],
    [
      'two minutes later by now',
      { wanted: found.id, best: found.id, changes: [{ stop: 'Bern, Zytglogge', dep, depNow: dep + 120 }] },
      `Now leaves Bern, Zytglogge at ${then} instead of ${text}`,
    ],
    [
      'of another line by now',
      { wanted: found.id, best: found.id, changes: [{ stop: 'Bern, Zytglogge', dep, depNow: dep, lineNow: '7' }] },
      `The ${text} from Bern, Zytglogge is now line 7`,
    ],
    [
      'gone',
      { best: next.id, changes: [{ stop: 'Bern, Zytglogge', dep }] },
      `The ${text} from Bern, Zytglogge no longer runs.`,
    ],
  ] as const) {
    answer = { ...theirs, choice: { offers, ...choice } } as never;
    await openLink(link);
    const ask = bodies[0];
    check(
      bodies.length === 1 &&
        /^st:q\|\d+\|st:r\|~\d+$/.test(ask.choose!.wanted!.rides) &&
        Number(ask.choose!.wanted!.rides.split('|')[1]) === Math.floor(dep / 60) * 60 &&
        endsNow() === 'Bern, Zytglogge > Bern, Kornhausplatz',
      `21a. a link, ${what}: asked once, by its rides (${bodies.length}, ${endsNow()})`,
    );
    const shared = S.journey.shared as { rides: string } | null;
    if ('wanted' in choice)
      check(
        shared?.rides === RIDES(S.journey.conn) && shared!.rides.endsWith('|11-0') && said.join() === says,
        `21b. ${what}: the shared journey on show, by its full names (${said})`,
      );
    else
      check(
        !S.journey.conn && !!shared && (S as unknown as { sheet: { msg: string } }).sheet.msg === says,
        `21b. ${what}: said, and nothing else shown as it (${(S as unknown as { sheet: { msg: string } }).sheet.msg})`,
      );
  }
  reverseFails = 'down';
  await openLink(
    `#${rules('share', { write: { trip: { ...trip, to: { id: 'st:x' }, rides: trip.rides.replace('st:r', 'st:x') } } })}`,
  );
  reverseFails = 'refused';
  check(
    !S.journey.dest && said.some((s) => /could not be loaded/.test(s)),
    `21c. no connection is not taken for a damaged link (${said})`,
  );

  fresh(null);
  await planFrom(O, [nowSec()], { without: true });
  S.journey.from = 'Your location';
  const sent: { title: string; url: string }[] = [];
  Object.defineProperty(globalThis, 'navigator', {
    configurable: true,
    value: {
      share: async (x: { title: string; url: string }) => {
        sent.push(x);
      },
    },
  });
  await JA.shareJourney();
  check(sent[0].url.startsWith(SERVER.engine + '/j/') && !sent[0].url.includes('j1.'), '22. preview link');
  const preview = inLink(new URL(sent[0].url).pathname.slice(3))!;
  check(preview.from.id === 'st:q' && !!preview.to.id, '22. only stations in the preview');
  const linkIn = (url: string) => inLink(new URL(url).hash.slice(1) || new URL(url).pathname.slice(3))!,
    got = linkIn(sent[0].url),
    leg = (S.journey.conn as { legs: Leg[] }).legs[1].kind.value as { from: { dep: number } };
  check(
    got.from.id === 'st:q' && got.at === Math.floor(leg.from.dep / 60) * 60 - 60 && got.rides.startsWith('st:q|'),
    '22. the stop\u2019s place and a minute before its bus, not where you are',
  );
  const viaAt = async (v: Via) => {
    S.journey.via = v;
    await JA.shareJourney();
    S.journey.via = null;
    return linkIn(sent.pop()!.url);
  };
  const byStop = await viaAt({ title: 'Zytglogge', lngLat: Q, kanteId: 'st:q', stayS: 600 });
  check(
    byStop.from.id === 'st:q' && !byStop.via.length && byStop.rides === got.rides,
    `22. a via at that stop is where it begins (${JSON.stringify(byStop)})`,
  );
  check(
    sent[0].title === `Bern, Zytglogge to ${DEST.title}` && JA.shownJourney().from.title === 'Your location',
    `22. shared from the first stop: ${sent[0].title}`,
  );
  Object.assign(S.journey, {
    steps: [],
    conn: { ...S.journey.conn!, legs: [] },
    query: { mode: 'arr', date: '2026-11-24', time: '10:00' },
  });
  await JA.shareJourney();
  const setsOut = Math.floor((S.journey.conn as unknown as { dep: number }).dep / 60) * 60,
    foot = linkIn(sent.pop()!.url);
  check(foot.at === setsOut, `22. on foot: when one sets out, though it was asked to arrive by (${foot.at - setsOut})`);

  fresh(null);
  const query = { mode: 'arr', date: '2026-11-24', time: '10:00' },
    target = { friend: {}, paths: [], asking: false, query };
  const join = async (arriveBy: boolean) => {
    joined = { ...(await J.plans(O, DEST)), request: { body: { arriveBy } } };
    Object.assign(S.journey, { dest: DEST, origin: null, join: target, query: { ...query } });
    resetLogs(true);
    await PILL.startJourney(DEST, true, { ll: O, label: 'Start' });
    await settle(2);
    return `${S.journey.query.mode} ${S.journey.query.time}|${page.getElementById('whenText').textContent!.split(' ')[0]}`;
  };
  answer = fromHere(O, [nowSec()]);
  const times = [await join(false), await join(true)];
  check(
    times.join() === 'dep |Leave,arr 10:00|Arrive' && said.includes('You can’t catch their trains from here'),
    `23. the time shown is the one planned for: ${times}`,
  );
}

Object.assign(page, {
  addEventListener: (k: string, f: () => void) => {
    if (k === 'visibilitychange') shownSaid.push(f);
  },
});
PILL.start();
FOLLOW.start();
group('24: a trip whose start is reached another way (Ski down)');
{
  const ride = async (query?: object) => {
    // down a road 2 km from the route, at 12 m/s
    const t0 = fresh(null);
    S.journey.join = null;
    await planFrom(O, [t0], { without: true });
    Object.assign(S.journey, { list: false, origin: { ll: O, label: 'Valley stop', ...(query && { query }) } });
    vehiclesAsked = 0;
    for (let k = 0; k <= 60; k += 5) {
      await fix(-2000 - 12 * k, 0, (t0 + 60 + k) * 1000);
      PILL.updateProgress();
    }
    return vehiclesAsked;
  };
  check((await ride()) > 0, '24. off the way of a trip from here: which vehicle you are on is looked for');
  check((await ride({ mode: 'dep', date: '', time: '' })) === 0, '24. not on the way down yet: it is not');
}

group('25: "Your location" from an old position');
{
  Object.defineProperty(globalThis, 'navigator', { configurable: true, value: { geolocation } });
  const from = () => {
    const b = bodies.at(-1) as unknown as { start: { value: { pos: { lonE7: number } } } };
    return Math.round((b.start.value.pos.lonE7 / 1e7 - O[0]) * KX);
  };
  const plannedAt = async (e: number, lost: boolean, later: number) => {
    // planned at 0 m, then `later` s on at `e` m, with no fix since
    Object.assign(phone, { lost: false, at: O });
    const t0 = fresh(null);
    await fix(0, 0, t0 * 1000);
    answer = fromHere(O, [t0]);
    await PILL.startJourney(DEST, false);
    await settle(2);
    Object.assign(phone, { at: at(e, 0), lost, asked: 0 });
    clock += later * 1000;
    resetLogs();
    LL.replan();
    await settle(3);
    return { from: from(), label: S.journey.origin?.label, asked: phone.asked, plans: bodies.length };
  };
  deepEq(
    await plannedAt(900, false, 60),
    { from: 0, label: 'Your location', asked: 0, plans: 1 },
    '25. a minute old: planned at once',
  );
  deepEq(
    await plannedAt(900, false, 3600),
    { from: 900, label: 'Your location', asked: 1, plans: 1 },
    '25. an hour old: from where you are by now',
  );
  deepEq(
    await plannedAt(900, true, 300),
    { from: 0, label: 'Your location', asked: 2, plans: 1 },
    '25. 5 min old, no new one comes: from there',
  );
  deepEq(
    await plannedAt(900, true, 3600),
    { from: 0, label: 'Map centre', asked: 2, plans: 1 },
    '25. an hour old, no new one comes: not from there',
  );
  await plannedAt(900, true, 3600);
  await PILL.retryJourney();
  check(S.journey.origin?.label === 'Map centre', '25. nor when tried again');
  const swapped = async (later: number) => {
    // the ends of that trip, swapped `later` s on, with no new fix
    await plannedAt(0, true, 0);
    clock += later * 1000;
    page.body.classList.add('plan-open');
    page.getElementById('tripBtn').fire('click');
    await settle(3);
    return [S.searchState.tripStart?.title, S.journey.dest?.title];
  };
  TE.start();
  deepEq(await swapped(600), [DEST.title, 'Your location'], '25. ends swapped 10 min later: to where you were');
  deepEq(await swapped(3600), [DEST.title, undefined], '25. an hour later: where to is asked');

  Object.assign(phone, { lost: true, asked: 0 });
  fresh(null);
  Object.assign(S.journey, { origin: null });
  await fix(900, 0);
  clock += 3600_000;
  resetLogs();
  await PILL.startJourney(DEST, false);
  check(
    S.journey.origin?.label === 'Map centre' && from() === 0,
    '25. a first trip with none: from the map\u2019s centre',
  );

  fresh(null);
  Object.assign(S.journey, { origin: null });
  await fix(900, 0);
  clock += 300_000;
  resetLogs();
  await PILL.startJourney(DEST, false);
  check(
    S.journey.origin?.label === 'Your location' && from() === 900,
    '25. a first trip, 5 min after the last position: from there',
  );
}

group('26: a "Leave now" list whose departures have all left');
{
  const seen = () => shownSaid.forEach((f) => f());
  const back = async () => (resetLogs(true), seen(), await settle(3), bodies.length);
  const locked = async (minutes: number) => {
    const t = fresh(null);
    Object.assign(S.journey, { join: null, shared: null });
    answer = fromHere(O, [t + 60, t + 600]);
    S.searchState.tripStart = { title: 'Start', lngLat: O };
    await PILL.startJourney(DEST, true);
    await settle(2);
    clock += minutes * 60000;
    return S.journey.options!;
  };
  await locked(40);
  answer = fromHere(O, [nowSec() + 60, nowSec() + 600]);
  check(
    S.journey.list &&
      (await back()) === 1 &&
      bodies[0].time == null &&
      S.journey.options!.list!.length === 2 &&
      S.journey.list,
    '26a. planned again from now, the list still showing',
  );
  check((await back()) === 0, '26a. once');
  const was = await locked(40);
  answer = () => {
    throw Object.assign(new Error('down'), { reason: 'down' });
  };
  check(
    (await back()) === 1 && S.journey.options === was && S.journey.list && said.join().includes('Couldn’t replan'),
    '26b. no answer: the list stays',
  );
  await locked(8);
  check((await back()) === 0, '26c. one still to leave: not planned again');
  const not: [string, () => void, () => void][] = [
    [
      'a time picked',
      () => {
        S.journey.query = { mode: 'dep', date: '', time: '10:00' };
      },
      nothing,
    ],
    [
      'one journey open',
      () => {
        S.journey.list = false;
      },
      nothing,
    ],
    ['followed', () => page.body.classList.add('following'), () => page.body.classList.remove('following')],
    [
      'shared',
      () => {
        S.journey.shared = {};
      },
      nothing,
    ],
    [
      'joined',
      () => {
        S.journey.join = {};
      },
      nothing,
    ],
    [
      'on board',
      () => {
        onboard = 'pick';
      },
      () => {
        onboard = 'idle';
      },
    ],
    [
      'hidden',
      () => {
        page.hidden = true;
      },
      () => {
        page.hidden = false;
      },
    ],
  ];
  for (const [what, set, undo] of not) {
    await locked(40);
    set();
    check((await back()) === 0, `26d. ${what}: left alone`);
    undo();
  }
  await locked(40);
  S.searchState.tripStart = null;
  Object.defineProperty(globalThis, 'navigator', { configurable: true, value: { geolocation } });
  const lockedHere = async (lost: boolean) => {
    // planned from where you are, then 40 min later 900 m on
    Object.assign(phone, { lost: false, at: O });
    fresh(null);
    await fix(0, 0);
    Object.assign(S.journey, { join: null, shared: null, origin: null });
    answer = fromHere(O, [nowSec() + 60, nowSec() + 600]);
    await PILL.startJourney(DEST, true);
    await settle(2);
    clock += 40 * 60000;
    Object.assign(phone, { at: at(900, 0), lost, asked: 0 });
    return S.journey.options;
  };
  const fromE = () => {
    const b = bodies[0] as unknown as { start: { value: { pos: { lonE7: number } } } };
    return Math.round((b.start.value.pos.lonE7 / 1e7 - O[0]) * KX);
  };
  await lockedHere(false);
  deepEq(
    [await back(), fromE(), phone.asked, S.journey.origin?.label],
    [1, 900, 1, 'Your location'],
    '26e. a new position is asked for once, and planned from',
  );
  const old = await lockedHere(true);
  deepEq(
    [await back(), S.journey.options === old, S.journey.list, phone.asked],
    [0, true, true, 2],
    '26e. none comes, precise or coarse: the old list stays',
  );
}

group('27: The camera leaves for the journey only once the home sheet has kept its view');
{
  const map = given['map.ts'].map as { show: () => void },
    list = page.body.classList,
    order: string[] = [],
    add = list.add;
  fresh(null);
  list.remove('journey-mode');
  list.add = (...c: string[]) => (
    add.apply(list, c as never), void (c.includes('journey-mode') && queueMicrotask(() => order.push('home')))
  ); // as its MutationObserver hears of it
  const { show } = map;
  map.show = () => void order.push('camera');
  answer = fromHere(O, [nowSec() + 60]);
  await PILL.startJourney(DEST, false, { ll: O, label: 'Map centre' });
  await settle();
  [list.add, map.show] = [add, show];
  deepEq(
    order.slice(0, 2),
    ['home', 'camera'],
    '27. a jump ends within its call: Back would return to the route, not to where the map was',
  );
}

group('28: A via added on board: on from the vehicle, not from the middle of its line');
{
  const FAR = quay('far', at(400, -1600), 'Bern, Rosengarten'),
    W: Via = { title: 'Rosengarten', lngLat: at(400, -1600), stayS: 0, kanteId: 'st:far' };
  type Start = { start: { case: string; value: { tripId?: string; nextSeq?: number } } };
  const start = () => (bodies.at(-1) as unknown as Start | undefined)?.start,
    following = (on: boolean) => page.body.classList[on ? 'add' : 'remove']('following');
  const onward = (dep: number) => {
    const leg = ride('11-0', qQ, dep, FAR, dep + 900);
    if (leg.kind.case === 'ride')
      Object.assign(leg.kind.value, { onboard: true, to: { ...leg.kind.value.to, seq: 3 } });
    return create(PlanResponseSchema, {
      journeys: [{ id: 'on', dep, arr: dep + 900, durationS: 900, transfers: 0, walkS: 0, walkM: 0, legs: [leg] }],
    } as MessageInitShape<typeof PlanResponseSchema>);
  };
  /** A trip with bus 11, at its start; when the bus leaves (s). */
  const begin = async (on: (t: number) => Leg[] = () => []) => {
    const t = fresh(null);
    Object.assign(S.journey, { join: null, shared: null });
    PILL.tripCache.clear();
    await fix(0, 0);
    await planFrom(O, [t], { without: true, on: on(t) });
    const dep = t + Math.round(lengthM([O, at(400, 0), Q]) / 1.3) + 60,
      call = (seq: number, q: Quay, at: number) => ({ seq, quay: q, arr: at, dep: at, aimedArr: at, aimedDep: at });
    trip = create(TripSchema, {
      tripId: '11-0',
      serviceDate: '2026-11-24',
      calls: [call(1, qQ, dep), call(2, qR, dep + 300), call(3, FAR, dep + 900)],
    } as MessageInitShape<typeof TripSchema>);
    return dep;
  };
  /** On bus 11, `m` metres past the stop it was boarded at. */
  const board = async (m: number) => {
    const dep = await begin();
    await fix(400, -100, (dep - 5) * 1000);
    for (let d = 0; d <= m; d += 50) await fix(400, -100 - d, (dep + d / 5) * 1000);
    PILL.updateProgress();
    answer = onward(dep);
    resetLogs(true);
    return S.journey.conn;
  };
  const add = async (v: Via | null) => (TE.setVia(v), await settle(4));

  await board(250);
  await add(W);
  deepEq(
    [start()?.case, start()?.value.tripId, start()?.value.nextSeq, stays(bodies.at(-1))],
    ['onboard', '11-0', 2, '[0]'],
    '28a. planned from on board, to its next stop',
  );
  check(!!S.journey.conn && !S.journey.list && S.journey.via === W, '28a. the way on is shown');
  await add({ ...W, stayS: 600 });
  deepEq([start()?.case, stays(bodies.at(-1))], ['onboard', '[600]'], '28b. a stay chosen then: still from on board');

  await board(250);
  TE.setVia(W);
  await add({ ...W, stayS: 600 });
  deepEq(
    [start()?.case, stays(bodies.at(-1)), S.journey.via?.stayS],
    ['onboard', '[600]', 600],
    '28c. changed before the plan is there: still from on board',
  );

  let conn = await board(250);
  answer = () => {
    throw Object.assign(new Error('down'), { reason: 'down' });
  };
  await add(W);
  check(
    S.journey.conn === conn && !S.journey.via && !entryVia() && said.join().includes('Couldn’t replan'),
    '28d. no answer: the journey stays, without the via',
  );
  conn = await board(250);
  answer = create(PlanResponseSchema, {});
  await add(W);
  check(S.journey.conn === conn && !S.journey.via, '28e. no way on through it: the journey stays');
  conn = await board(250);
  trip = null;
  await add(W);
  check(S.journey.conn === conn && !S.journey.via && !bodies.length, '28f. its trip unknown: the journey stays');

  await board(50);
  await add(W);
  check(start()?.case === 'from', '28g. still at the stop: from where you are');
  await board(500);
  await add(W);
  check(start()?.case === 'from', '28h. where you get off: from where you are');

  for (const on of [true, false]) {
    await board(250);
    following(on);
    clock += 100000;
    await add(W);
    check(
      (start()?.case === 'onboard') === on,
      `28i. no GPS for 100 s, ${on ? 'following: by the live times' : 'not following: not taken as on board'}`,
    );
  }

  await board(250);
  following(true);
  clock += 100000;
  for (let k = 0; k < 4; k++) await fix(900, -300, clock + 5000, 300);
  await add(W);
  check(start()?.case === 'onboard', '28j. following with GPS too coarse to tell: by the live times');

  /** At the stop as bus 11 leaves; when that is (s). */
  const atStop = async () => (
    await board(0), following(true), S.journey.steps.find((s) => s.type === 'ride')!.t0! / 1000
  );
  /** So many fixes ten seconds apart. */
  const fixes = async (n: number, e: number, north: number, acc: number) => {
    for (let k = 0; k < n; k++) await fix(e, north, clock + 10000, acc);
  };
  /** What a via and "Replan" plan from now, the bus still being under way. */
  const goesOn = async () => {
    check(clock < STEPS.journeyEnd(), '28j. (the bus is under way)');
    const on = TRACK.aboardNow()?.leg.tripId ?? null;
    await replan(onward(nowSec()));
    return [on, start()?.case];
  };
  let dep = await atStop();
  for (let k = 1; k <= 10; k++) await fix(400 + 50 * k, 0, (dep + 10 * k) * 1000);
  check(!!S.tracking.track?.off, '28j. (off the way)');
  await fixes(1, 900, 0, 250);
  eq(
    TRACK.aboardNow()?.leg.tripId,
    undefined,
    '28j. it left without them and they walk away: the first coarse position',
  );
  await fixes(4, 900, 0, 250);
  deepEq(await goesOn(), [null, 'from'], '28j. and those after it');

  dep = await atStop();
  gone = true;
  await fix(400, -100, (dep + 100) * 1000);
  check(!!S.tracking.track?.missed, '28j. (missed)');
  await fixes(6, 900, -100, 250);
  deepEq(await goesOn(), [null, 'from'], '28j. it left without them and they wait on at the stop');
  gone = false;

  await board(250);
  following(true);
  eq(TRACK.aboardNow()?.leg.tripId, '11-0', '28j. (on it)');
  for (let k = 1; k <= 10; k++) await fix(400 + 50 * k, -350, clock + 10000);
  check(!!S.tracking.track?.off, '28j. (off the way)');
  await fixes(5, 900, -350, 250);
  deepEq(await goesOn(), [null, 'from'], '28j. they got off early');

  dep = await atStop();
  clock = (dep + 30) * 1000;
  await fixes(6, 900, -300, 250);
  deepEq(await goesOn(), ['11-0', 'onboard'], '28j. on it with coarse positions alone');

  await atStop();
  clock += 100000;
  check(!LOC.gpsOn(), '28j. (no position)');
  deepEq(await goesOn(), ['11-0', 'onboard'], '28j. on it without any position');

  await board(250);
  following(true);
  for (let k = 1; k <= 4; k++) await fix(400 + 50 * k, -350, clock + 5000);
  check(!!S.tracking.track?.off, '28j. (off the way)');
  for (let k = 0; k < 3; k++) await fix(400, -420, clock + 5000);
  await fixes(4, 900, -420, 250);
  deepEq(await goesOn(), ['11-0', 'onboard'], '28j. a good position had them on it again');

  // Off the way, or left behind, and then no position at all
  type Bus = {
    t0: number;
    s: {
      legs: { cancelled?: boolean }[];
      live: object[];
      from: { dep: number; skipped?: boolean };
      to: { arr: number; skipped?: boolean };
    };
  };
  const buses = () => S.journey.steps.filter((s) => s.type === 'ride') as unknown as Bus[],
    bus = () => buses()[0];
  /** `s` seconds after bus 11 was to leave, without a position: the vehicle a via ("via") or "Replan" goes on from, else the stop or, in metres east and north, the place. */
  const onFrom = async (dep: number, s: number, by: 'via' | 'replan', lost = true) => {
    clock = (dep + s) * 1000;
    check(!LOC.gpsOn(), '28z. (no position)');
    phone.lost = lost;
    const on = TRACK.aboardNow()?.leg.tripId;
    answer = onward(nowSec());
    if (by === 'via') await add(W);
    else await replan();
    phone.lost = false;
    const { origin } = S.journey;
    return start()?.case === 'onboard'
      ? on === '11-0'
        ? 'bus'
        : on!
      : origin!.label === 'Your location'
        ? [Math.round((origin!.ll[0] - O[0]) * KX), Math.round((origin!.ll[1] - O[1]) * KY)]
        : origin!.label;
  };
  const waited = async () => {
    const dep = await atStop();
    gone = true;
    await fix(400, -100, (dep + 100) * 1000);
    gone = false;
    return dep;
  };
  const walkedOff = async () => {
    const dep = await atStop();
    for (let k = 1; k <= 12; k++) await fix(400 + 50 * k, 0, (dep + 10 * k) * 1000);
    return dep;
  };
  const gotOffEarly = async () => {
    await board(250);
    following(true);
    for (let k = 1; k <= 8; k++) await fix(400 + 50 * k, -350, clock + 10000);
    return bus().t0 / 1000;
  };
  /** Off the way at a place, last seen there so long before the bus leaves (s). */
  const offBefore = (e: number, n: number, before: number, on?: (t: number) => Leg[]) => async () => {
    const dep = await begin(on);
    following(true);
    for (let k = 0; k <= 8; k++) await fix((400 * k) / 30, 0, (dep - 440 + 10 * k) * 1000);
    for (let k = 3; k >= 0; k--) await fix(e, n, (dep - before - 10 * k) * 1000);
    check(!!S.tracking.track?.off, '28z. (off the way)');
    return dep;
  };
  const later = (by: number) => {
    const { s } = bus();
    [s.from.dep, s.to.arr] = [s.from.dep + by, s.to.arr + by];
    STEPS.applyLiveTimes(S.journey.steps);
  };
  /** Bus 12 goes on from where bus 11 ends, 155 s later. */
  const next = (t: number) => ride('12-0', qR, t + 900, FAR, t + 1200),
    two = offBefore(600, 100, 180, (t) => [next(t)]);
  const three = offBefore(600, 100, 180, (t) => [
    next(t),
    ride('13-0', FAR, t + 1300, quay('end', at(400, -2600), 'Bern, Ende'), t + 1600),
  ]);
  /** With bus 12 after it: last seen at the stop of bus 11 before it leaves, or on it. */
  const seenAt = (on: boolean) => async () => {
    const dep = await begin((t) => [next(t)]);
    following(true);
    for (const s of [-20, -5]) await fix(400, -100, (dep + s) * 1000);
    if (on) for (let d = 0; d <= 250; d += 50) await fix(400, -100 - d, (dep + d / 5) * 1000);
    return dep;
  };
  const seenOn = async () => (await board(250), following(true), bus().t0 / 1000);
  /** Off bus 11 at its end, then seen on bus 12, 250 m on. */
  const seenOnNext = async () => {
    const dep = await seenAt(true)();
    for (let d = 300; d <= 500; d += 50) await fix(400, -100 - d, (dep + d / 5) * 1000);
    for (const s of [420, 450]) await fix(400, -600, (dep + s) * 1000);
    for (let d = 50; d <= 250; d += 50) await fix(400, -600 - d, (dep + 455 + d / 5) * 1000);
    return dep;
  };
  const then = (go: () => Promise<number>, change: () => void) => async () => ((dep) => (change(), dep))(await go());
  /** The engine says of the ride `n` that it is cancelled, or `what`. */
  const tell = (n: number, what: object = { cancelled: true }) =>
      say(S.journey.conn as Parameters<typeof say>[0], {}, [...Array.from({ length: n }, () => ({})), what]),
    off = (n: number) => () => void tell(n),
    typed = () => {
      S.searchState.tripStart = { title: 'Start', lngLat: O };
    };
  const near = offBefore(600, 100, 180),
    slow = async () => ((prefs.walkKmh = 0.6 * 3.6), near());
  const cases: [string, () => Promise<number>, number, string | number[]][] = [
    ['left behind at the stop', waited, 235, [400, -100]],
    ['and once its ride is over', waited, 700, [400, -100]],
    ['left behind and walked away', walkedOff, 235, [1000, 0]],
    ['and once its ride is over', walkedOff, 700, [1000, 0]],
    ['got off early', gotOffEarly, 235, [800, -350]],
    ['and once its ride is over', gotOffEarly, 700, [800, -350]],
    ['off the way, but the stop could be reached (283 m in 180 s)', near, 60, 'bus'],
    ['and got off it there', near, 700, 'Bern, Kornhausplatz'],
    ['not at the pace set', slow, 60, [600, 100]],
    ['there 40 s after it left', offBefore(600, 100, 170), 60, 'bus'],
    ['or 80 s', offBefore(600, 100, 130), 60, [600, 100]],
    ['too far', offBefore(1600, 100, 180), 60, [1600, 100]],
    ['off the way after it left', offBefore(600, 100, -20), 280, [600, 100]],
    [
      'it was late and had not left',
      async () => ((dep) => (later(240), dep))(await offBefore(600, 100, -20)()),
      280,
      'bus',
    ],
    ['it is cancelled', async () => ((dep) => (tell(0), dep))(await near()), 60, [600, 100]],
    ['and once its ride would be over', async () => ((dep) => (tell(0), dep))(await near()), 700, [600, 100]],
    [
      'it leaves out the stop',
      async () => ((dep) => (tell(0, { board: { leftOut: true } }), dep))(await near()),
      700,
      [600, 100],
    ],
    ['a ride after one that could be reached counts', two, 600, '12-0'],
    ['but not one that does not run', async () => ((dep) => (tell(1), dep))(await two()), 600, 'Bern, Kornhausplatz'],
    ['a start typed, and got off it', then(seenOn, typed), 700, 'Bern, Kornhausplatz'],
    ['a start typed, and it is cancelled with them on it', then(seenOn, () => (typed(), off(0)())), 150, [400, -350]],
    ['and once its ride would be over', then(seenOn, () => (typed(), off(0)())), 700, [400, -350]],
    [
      'it leaves out the stop where they get off: the last one before',
      then(seenOn, () => {
        bus().s.to.skipped = true;
        tell(0, { alight: { leftOut: true } });
      }),
      700,
      'Bern, Zytglogge',
    ],
    [
      'last seen at the stop of one that is cancelled: not on the one after it',
      then(seenAt(false), off(0)),
      600,
      [400, -100],
    ],
    [
      'nor where that was heard before the signal went',
      then(seenAt(false), () => {
        Object.assign(buses()[0].s.live[0], { trip: { cancelled: true } });
        tell(0);
      }),
      600,
      [400, -100],
    ],
    [
      'nor where it leaves out their stop',
      then(seenAt(false), () => {
        tell(0, { board: { leftOut: true } });
      }),
      600,
      [400, -100],
    ],
    ['seen on it, they may be on the one after it', then(seenAt(true), off(0)), 600, '12-0'],
    ['on the one after it', seenOnNext, 620, '12-0'],
    [
      'that one is cancelled with them on it: not back at the end of the first',
      then(seenOnNext, off(1)),
      620,
      [400, -850],
    ],
    ['the second of three is cancelled: not on the third', then(three, off(1)), 955, 'Bern, Kornhausplatz'],
    ['on the third', three, 955, '13-0'],
    ['in a tunnel on board', async () => (await board(250), following(true), bus().t0 / 1000), 150, 'bus'],
    ['no position since the start', async () => ((dep) => (following(true), dep))(await begin()), 60, 'bus'],
    [
      'on it again by a good position',
      async () => (
        await gotOffEarly(), await fix(400, -420, clock + 5000), await fix(400, -425, clock + 5000), bus().t0 / 1000
      ),
      270,
      'bus',
    ],
  ];
  for (const [what, go, s, want] of cases)
    for (const by of ['via', 'replan'] as const) {
      deepEq(await onFrom(await go(), s, by), want, `28z. ${by}: ${what}`);
      prefs.walkKmh = 4.68;
    }
  dep = await walkedOff();
  clock = (dep + 240) * 1000;
  LOC.onPosition({
    coords: { longitude: at(5000, 5000)[0], latitude: at(5000, 5000)[1], accuracy: 2000 },
    timestamp: clock,
  });
  deepEq(await onFrom(dep, 241, 'replan'), [1000, 0], '28z. not from a rough guess since');
  dep = await walkedOff();
  phone.at = at(300, -50);
  deepEq(await onFrom(dep, 700, 'replan', false), [300, -50], '28z. a new position that comes is better');
  dep = await walkedOff();
  answer = fromHere(at(1000, 0), [dep + 240]);
  clock = (dep + 240) * 1000;
  phone.lost = true;
  LL.replan();
  await settle(4);
  deepEq([S.journey.origin?.label, S.journey.conn !== null], ['Your location', true], '28z. (planned from there)');
  eq(
    await onFrom(bus().t0 / 1000, 700, 'replan'),
    'Bern, Kornhausplatz',
    '28z. a second time without a position: from where that plan led',
  );
  dep = await waited();
  for (let k = 1; k <= 4; k++) await fix(400, -400, (dep + 100 + 10 * k) * 1000, 200);
  check(LOC.gpsOn() && !S.tracking.track?.off && !S.tracking.track?.missed, '28z. (a coarse track along its line)');
  deepEq(await goesOn(), [null, 'from'], '28z. left behind, coarse positions along its line do not put them on it');
  await seenOn();
  clock += 100000;
  const askedFor = phone.asked;
  await replan(onward(nowSec()));
  deepEq([start()?.case, phone.asked], ['onboard', askedFor], '28z. in a tunnel on board no position is waited for');
  dep = await offBefore(1600, 100, 180)();
  clock = (dep - 60) * 1000;
  await planFrom(O, [nowSec()], { without: true });
  eq(await onFrom(bus().t0 / 1000, 60, 'replan'), 'bus', '28z. another plan knows nothing of it');

  const down = () => {
      throw Object.assign(new Error('down'), { reason: 'down' });
    },
    picked = { title: 'Start', lngLat: O };
  const pick = () => (
    Object.assign(S.journey, { query: { mode: 'dep', date: '2020-01-01', time: '08:00' } }),
    (S.searchState.tripStart = picked)
  );
  const state = () => [S.searchState.tripStart?.title ?? null, S.journey.query.time];
  await board(50);
  following(true);
  pick();
  await add(W);
  deepEq(
    [start()?.case, ...state()],
    ['from', null, ''],
    '28k. following, not on a vehicle: from here and now, not the start and time picked',
  );
  conn = await board(50);
  following(true);
  pick();
  answer = down;
  await add(W);
  deepEq(
    [S.journey.conn === conn, S.journey.via, ...state()],
    [true, null, 'Start', '08:00'],
    '28l. no answer there: the journey stays, with its start and time',
  );
  conn = await board(50);
  following(true);
  pick();
  clock = STEPS.journeyStart() - 600000;
  await add(W);
  deepEq(state(), ['Start', '08:00'], '28m. followed before it starts: the start and time picked stay');

  hist.go = (n: number) => void ((hist.i += n), setImmediate(pop));
  pop(); // (a step back asked for before now never came)
  await board(250);
  following(true);
  await add(W);
  conn = S.journey.conn;
  check(
    entryVia()?.title === W.title &&
      STEPS.isOnboard(conn) &&
      JA.shownJourney()!.at < (conn as unknown as { dep: number }).dep,
    '28n. a reload looks for it from before it left its last stop',
  );
  PILL.updateProgress();
  answer = down;
  TE.dropVia();
  await settle(4);
  check(
    S.journey.conn === conn && S.journey.via === W && entryVia()?.title === W.title,
    '28o. removed, but no answer: the journey stays with its via',
  );

  await board(250);
  following(true);
  clock = STEPS.journeyEnd() - 2000;
  check(!LOC.gpsOn(), '28p. (no GPS there)');
  await add(W);
  check(start()?.case === 'from', '28p. some metres before you get off: from where you are');

  const open = () => ['searching', 'via-edit'].filter((c) => page.body.classList.contains(c)).join();
  await board(250);
  TE.openVia();
  const adding = open();
  page.body.classList.remove('searching');
  await add(W);
  TE.openVia();
  deepEq([adding, open()], ['searching', 'via-edit'], '28r. the fields stay after the search only for a via there is');
  page.body.classList.remove('via-edit');

  await board(250);
  following(true);
  pick();
  clock = STEPS.journeyEnd() + 100000;
  TE.setVia(W);
  await add({ ...W, stayS: 600 }); // (changed before the first plan is there)
  deepEq(
    [start()?.case, S.journey.origin?.label, ...state()],
    ['from', 'Bern, Kornhausplatz', null, ''],
    '28q. off the vehicle without GPS: from the stop you got off at, not the start picked',
  );
  following(false);

  conn = await board(250);
  await replan();
  deepEq(
    [start()?.case, start()?.value.tripId, start()?.value.nextSeq, S.journey.origin?.label, S.journey.conn === conn],
    ['onboard', '11-0', 2, 'Bern, Zytglogge', false],
    '28s. Replan on board: on from the vehicle',
  );
  conn = await board(250);
  await replan(create(PlanResponseSchema, {}));
  check(S.journey.conn === conn && said.join().includes('Couldn’t replan'), '28t. no way on: the journey stays');
  await board(50);
  await replan(create(PlanResponseSchema, {}));
  check(
    start()?.case === 'from' && !!S.journey.conn && said.join().includes('Couldn’t replan'),
    '28u. on foot: from where you are; no journeys: it stays',
  );
  await board(250);
  say(S.journey.conn as Parameters<typeof say>[0], {}, [{ cancelled: true }]);
  await replan();
  check(start()?.case === 'from', '28v. it is cancelled: from where you are');

  // "Already on board?" and "Update route" leave the trip's own start, which the vehicle has long left
  const layer = (k: string) =>
    (
      histLayers() as {
        k: string;
        d?: { from?: { title: string; lngLat?: LngLat } | null; origin?: { label: string } };
      }[]
    ).find((l) => l.k === k)?.d;
  await board(250);
  await replan();
  S.journey.origin = { ll: O, label: 'Your location' };
  S.searchState.tripStart = picked;
  cardsEnded = 0;
  NAV.tripOpened();
  await settle(2);
  deepEq(
    [cardsEnded, layer('trip')?.from?.title, layer('plan')?.origin?.label, layer('plan')?.from],
    [1, 'Bern, Zytglogge', 'Bern, Zytglogge', null],
    '28w. a reload finds a journey from on board: from the stop passed last; the card ends as it opens',
  );
  check(Math.abs(layer('trip')!.from!.lngLat![1] - Q[1]) < 1e-6, '28w. where that stop is');
  NAV.followOpened();
  await settle(2);
  check(cardsEnded === 2 && histLayers().some((l) => l.k === 'follow'), '28x. and as it is followed');
  S.journey.list = true;
  NAV.tripClosed();
  await settle(2);
  deepEq(
    [layer('plan')?.from?.title, layer('plan')?.origin?.label],
    ['Start', 'Your location'],
    '28y. back at the list: the trip has its own start',
  );
  S.journey.list = false;
  S.searchState.tripStart = null;
}

group('29: Several vias');
{
  await stepHist(-hist.i); // (group 28 left its trip to join open)
  const A = at(200, 0),
    Z = at(400, -1100),
    qS = quay('s', at(400, -1000), 'Bern, Breitenrain'),
    qT = quay('t', at(400, -2000), 'Bern, Wankdorf'),
    qU = quay('u', at(400, -3000), 'Bern, Papiermühle');
  const lunch: Via = { title: 'Lunch', lngLat: A, stayS: 900 },
    shop: Via = { title: 'Shop', lngLat: Z, stayS: 1800 },
    stop: Via = { title: 'Bern, Wankdorf', lngLat: at(400, -2000), stayS: 0, kanteId: 'st:t' };
  const legs = (t: number) => [
    walkLeg(WalkKind.TO_VIA, [O, A], t, 150),
    walkLeg(WalkKind.FROM_VIA, [A, Q], t + 1050, 154, qQ),
    ride('A', qQ, t + 1260, qS, t + 1560),
    walkLeg(WalkKind.TO_VIA, [at(400, -1000), Z], t + 1560, 80),
    walkLeg(WalkKind.FROM_VIA, [Z, at(400, -1000)], t + 3440, 80, qS),
    ((l) => (
      Object.assign(l.kind.value!, {
        intermediate: [{ seq: 2, quay: qT, arr: t + 3900, dep: t + 3900 }],
        to: { ...(l.kind.value as { to: object }).to, seq: 3 },
      }),
      l
    ))(ride('B', qS, t + 3600, qU, t + 4200)),
  ];
  const through = (t: number) =>
    create(PlanResponseSchema, {
      journeys: [
        { id: 'm', dep: t, arr: t + 4200, durationS: 4200, transfers: 1, walkS: 464, walkM: 600, legs: legs(t) },
      ],
    } as MessageInitShape<typeof PlanResponseSchema>);
  const trip = (legs: (t: number) => Leg[]) => (t: number) =>
    create(PlanResponseSchema, {
      journeys: [
        { id: 'n', dep: t, arr: t + 5000, durationS: 5000, transfers: 1, walkS: 400, walkM: 500, legs: legs(t) },
      ],
    } as MessageInitShape<typeof PlanResponseSchema>);
  const all = SJ.chainVias([lunch, shop, stop]) as Via,
    titles = (v: Via | null | undefined) => (SJ.viasOf(v) as Via[]).map((x) => x.title).join(),
    home = { title: 'Home', lngLat: at(400, -3010) };
  const rows = () => (given['search.ts'].inputs as { via: FEl }).via.closest().rows;
  const planned = async (v: Via, plan = through) => {
    const t = fresh(v);
    Object.assign(S.journey, { dest: home, join: null, shared: null, origin: { ll: O, label: 'Map centre' } });
    page.body.classList.remove('following');
    answer = plan(t);
    resetLogs(true);
    await PILL.startJourney(home, true, S.journey.origin);
    await settle(2);
    return t;
  };
  const t = await planned(all),
    steps = S.journey.steps as unknown as { type: string; via?: string; toName: string; t0: number }[];
  const where = () =>
    (SJ.viasOf(S.journey.via) as Via[]).map((v) => STEPS.viaStep(steps, v.kanteId, SJ.viasOf(v).length));
  deepEq(
    [stays(bodies.at(-1)), where()],
    [
      '[900,1800,0]',
      [
        { i: 0, walk: 'to' },
        { i: 3, walk: 'to' },
        { i: 5, k: 1 },
      ],
    ],
    '29a. each found where the journey has it',
  );
  deepEq(
    [steps[0].toName, steps[3].toName, steps[1].t0, steps[4].t0],
    ['Lunch', 'Shop', (t + 1050) * 1000, (t + 3440) * 1000],
    '29b. each walk with its own via and stay',
  );
  deepEq(pinsOn(), [true, true, true], '29b2. on foot and ridden through: a pin each');
  deepEq(
    [titles(entryVia()), titles(JA.shownJourney()!.via)],
    ['Lunch,Shop,Bern, Wankdorf', 'Lunch,Shop,Bern, Wankdorf'],
    '29c. kept for a reload, a link and a saved journey',
  );
  await backAndForth();
  deepEq(
    [titles(S.journey.via), stays(bodies.at(-1))],
    ['Lunch,Shop,Bern, Wankdorf', '[900,1800,0]'],
    '29d. a reload plans through all',
  );

  const t29 = await planned(all);
  await walkThere(t29);
  await fix(200, 0, (t29 + 1100) * 1000);
  await fix(320, 0, (t29 + 1140) * 1000);
  await replan(through(nowSec()));
  check(shown() && said.join().includes('Lunch?') && !bodies.length, '29e. Replan asks about the one you have been to');
  await clickBtn('Yes');
  deepEq(
    [titles(S.journey.via), stays(bodies.at(-1)), titles(entryVia())],
    ['Shop,Bern, Wankdorf', '[1800,0]', 'Shop,Bern, Wankdorf'],
    '29f. Yes: on through the others only',
  );

  await planned(all);
  const conn = S.journey.conn;
  answer = () => {
    throw Object.assign(new Error('down'), { reason: 'down' });
  };
  TE.dropVia(false, 1);
  deepEq(
    [S.journey.conn === conn, where()],
    [
      true,
      [
        { i: 3, walk: 'to' },
        { i: 5, k: 1 },
      ],
    ],
    '29g. the first gone, the journey on show still has the others in their places',
  );

  for (const [message, want] of [
    [
      'two via places in a row are within walking distance of each other: give them as one via',
      'Two via stops in a row',
    ],
    ['a via station or place is an end of the journey', 'A via stop is too close'],
  ]) {
    const refused = Object.assign(new Error(`engine: ${message}`), { reason: 'refused', code: 3 });
    fresh(all);
    S.journey.dest = home;
    answer = () => {
      throw refused;
    };
    resetLogs();
    await PILL.startJourney(home, true, { ll: O, label: 'Map centre' });
    await settle(2);
    deepEq(
      [S.sheet.msg.startsWith(want), bodies.length, titles(S.journey.via)],
      [true, 1, 'Lunch,Shop,Bern, Wankdorf'],
      `29h. refused (${want}): said, and none left out`,
    );
  }

  fresh(null);
  S.journey.dest = home;
  answer = through(nowSec());
  TE.putVia({ ...lunch });
  await settle(2);
  deepEq([rows().length, TE.pointOf('via')?.title], [0, 'Lunch'], '29i. one via: in its field, as ever');
  TE.putVia({ ...shop }, true);
  await settle(2);
  const press = async (row: number, child: number) => (rows()[row].children[child].fire('click'), await settle(2));
  deepEq(
    [rows().length, TE.pointOf('via'), titles(S.journey.via)],
    [2, null, 'Lunch,Shop'],
    '29j. a second: a row each',
  );
  await press(1, 0);
  deepEq(
    [titles(S.journey.via), stays(bodies.at(-1))],
    ['Shop,Lunch', '[1800,900]'],
    '29k. moved up, its stay with it',
  );
  await press(0, 0);
  eq(titles(S.journey.via), 'Lunch,Shop');
  TE.putVia({ ...stop }, true);
  TE.putVia({ ...lunch }, true);
  eq(titles(S.journey.via), 'Lunch,Shop,Bern, Wankdorf');
  await press(1, 2);
  eq(titles(S.journey.via), 'Lunch,Bern, Wankdorf');
  await press(0, 2);
  deepEq(
    [titles(S.journey.via), TE.pointOf('via')?.title, stays(bodies.at(-1))],
    ['Bern, Wankdorf', 'Bern, Wankdorf', '[0]'],
    '29l. removed down to one: back in its field',
  );

  const t30 = await planned(all);
  await walkThere(t30);
  await fix(200, 0, (t30 + 400) * 1000);
  await replan(through(nowSec()));
  check(
    shown() && said.join().includes('Lunch?') && !bodies.length,
    '29m. Replan while at a via, its stay not over: asks, as the engine would refuse it',
  );
  await clickBtn('Yes');
  eq(stays(bodies.at(-1)), '[1800,0]');

  const t31 = await planned(SJ.chainVias([lunch]) as Via);
  await walkThere(t31);
  await fix(200, 0, (t31 + 1100) * 1000);
  await fix(320, 0, (t31 + 1140) * 1000);
  answer = through(nowSec());
  resetLogs(true);
  TE.putVia({ ...shop }, true);
  await settle(2);
  deepEq(
    [titles(S.journey.via), stays(bodies.at(-1)), said.join().includes('Lunch is behind you')],
    ['Shop', '[1800]', true],
    '29n. another via, one behind you: that one is off the trip, and said so',
  );
  TE.putVia({ ...stop }, true);
  await settle(2);
  eq(titles(S.journey.via), 'Shop,Bern, Wankdorf', '29n. and the next one is added');

  const t35 = await planned(SJ.chainVias([lunch, stop]) as Via, (t) =>
    trip((x) => legs(x).filter((_, i) => i !== 3 && i !== 4))(t),
  );
  TE.dropVia(false, 1);
  const built = STEPS.buildSteps(S.journey.conn, 'Home');
  deepEq(
    [t35 > 0, STEPS.viaStep(built, 'st:t', 1)?.k, built[0].toName],
    [true, 1, 'Lunch'],
    '29t. the first gone, built again: the other keeps its own place',
  );

  const near: Via = { ...shop, lngLat: at(320, 0) },
    t36 = await planned(SJ.chainVias([lunch, near, stop]) as Via);
  await walkThere(t36);
  await fix(200, 0, (t36 + 1100) * 1000);
  await fix(320, 0, (t36 + 1140) * 1000);
  await replan(through(nowSec()));
  await clickBtn('Yes');
  check(
    shown() && said.at(-1)!.includes('Shop?') && !bodies.length,
    '29u. at the second, the first behind you: asks about both',
  );
  await clickBtn('Yes');
  eq(stays(bodies.at(-1)), '[0]');

  // Two stations with a stay each at one change; and a place, then a station walked to from it
  const qM = quay('m', at(400, -1000), 'Bern, Markt'),
    qX = quay('x', at(400, -1200), 'Bern, Kreuz'),
    M: Via = { title: 'Markt', lngLat: at(400, -1000), stayS: 1200, kanteId: 'st:m' },
    X: Via = { title: 'Kreuz', lngLat: at(400, -1200), stayS: 1200, kanteId: 'st:x' };
  type AnyStep = Parameters<typeof STEPS.spareOf>[0];
  const t32 = await planned(
    SJ.chainVias([M, X]) as Via,
    trip((t) => [
      walkLeg(WalkKind.ACCESS, [O, Q], t, 300, qQ),
      ride('A', qQ, t + 360, qM, t + 660),
      walkLeg(WalkKind.TRANSFER, [at(400, -1000), at(400, -1200)], t + 1860, 160, qX),
      ride('B', qX, t + 660 + 1200 + 160 + 1200 + 180, qU, t + 4200),
    ]),
  );
  const ch = S.journey.steps.findIndex((st: { type: string }) => st.type === 'change'),
    spare = () => Math.round(STEPS.spareOf(S.journey.steps[ch] as unknown as AnyStep).s);
  const second = () =>
    Math.round((STEPS.viaArrival(S.journey.steps, 'st:x', 1200, { i: ch, kmIn: 0 }, clock, 1)!.t - t32 * 1000) / 1000);
  clock = (t32 + 300) * 1000;
  deepEq([ch, spare(), second()], [2, 180, 660 + 1200 + 160], '29o. two stays at one change: each at its own stop');
  deepEq(
    pinsOn(),
    [false, false, false],
    '29o. got off at and boarded at: those stops have their marks on the map, no pins beside them',
  );
  await fix(400, -1000, (t32 + 665) * 1000);
  await fix(400, -1000, (t32 + 660 + 600) * 1000);
  deepEq(
    [(S.tracking.track as { i: number } | null)?.i, spare(), second()],
    [ch, 180, 660 + 1200 + 160],
    '29o. waiting at the first: still on time',
  );

  const t33 = await planned(
    SJ.chainVias([lunch, { ...X, lngLat: at(400, -100), kanteId: 'st:q' }]) as Via,
    trip((t) => [
      walkLeg(WalkKind.TO_VIA, [O, A], t, 150),
      walkLeg(WalkKind.FROM_VIA, [A, Q], t + 1050, 154, qQ),
      ride('A', qQ, t + 1050 + 154 + 1200 + 60, qU, t + 4200),
    ]),
  );
  clock = (t33 - 60) * 1000;
  eq(
    Math.round(STEPS.viaSpareOf(S.journey.steps, 1)!.s),
    60,
    '29p. a stay at the stop walked to from a place counts too',
  );

  const cafe: Via = { title: 'Café', lngLat: at(400, -1300), stayS: 600 },
    toCafe = [at(400, -1000), at(400, -1300)],
    back = [...toCafe].reverse();
  const t34 = await planned(
    SJ.chainVias([M, cafe]) as Via,
    trip((t) => [
      walkLeg(WalkKind.ACCESS, [O, Q], t, 300, qQ),
      ride('A', qQ, t + 360, qM, t + 660),
      walkLeg(WalkKind.TO_VIA, toCafe, t + 660 + 1200, 240),
      walkLeg(WalkKind.FROM_VIA, back, t + 660 + 1200 + 240 + 600, 240, qM),
      ride('B', qM, t + 660 + 1200 + 240 + 600 + 240 + 60, qU, t + 4200),
    ]),
  );
  clock = (t34 - 60) * 1000;
  const to = S.journey.steps[2] as unknown as { t0: number };
  deepEq(
    [(to.t0 - t34 * 1000) / 1000, Math.round(STEPS.viaSpareOf(S.journey.steps, 3)!.s)],
    [660 + 1200, 60],
    '29r. a stay where the ride ends comes before the walk to the next via',
  );

  // Out and back: the same station again at the end, with a walk only then
  const again = await planned(
    SJ.chainVias([
      { ...M, stayS: 300 },
      { ...stop, stayS: 300 },
      { ...M, stayS: 300 },
    ]) as Via,
    trip((t) => [
      walkLeg(WalkKind.ACCESS, [O, Q], t, 300, qQ),
      ride('A', qQ, t + 360, qM, t + 660),
      ride('B', qM, t + 1080, qT, t + 1380),
      ride('C', qT, t + 1800, qM, t + 2100),
      walkLeg(WalkKind.FROM_VIA, toCafe, t + 2400, 240),
    ]),
  );
  const kinds = S.journey.steps.map((st: { type: string }) => st.type).join();
  deepEq(
    [
      again > 0,
      kinds,
      (SJ.viasOf(S.journey.via) as Via[]).map((v) => STEPS.viaStep(S.journey.steps, v.kanteId, SJ.viasOf(v).length)?.i),
    ],
    [true, 'walk,ride,change,ride,change,ride,walk,arrive', [2, 4, 6]],
    '29s. a station gone through twice: each visit in its place',
  );

  const ends = { title: 'Start', lngLat: O };
  await planned(all);
  S.searchState.tripStart = ends;
  page.body.classList.add('plan-open');
  resetLogs();
  page.getElementById('tripBtn').fire('click');
  await settle(3);
  deepEq(
    [S.journey.dest?.title, titles(S.journey.via), stays(bodies.at(-1))],
    ['Start', 'Bern, Wankdorf,Shop,Lunch', '[0,1800,900]'],
    '29q. ⇅ turns the vias round',
  );
}

group('30: the time picked, with another destination and after the trip is closed');
{
  const morning = { mode: 'arr', date: '2026-12-27', time: '09:00' },
    now = { mode: 'dep', date: '', time: '' },
    { endJourney } = given['routing.ts'] as { endJourney(keep?: boolean): void };
  const asked = () => (({ arriveBy, time }) => [!!arriveBy, time])(bodies.at(-1)!),
    at9 = [true, Date.parse('2026-12-27T08:00:00Z') / 1000];
  const plannedAt9 = async () => {
    fresh();
    await showDest(DEST);
    S.journey.query = { ...morning };
  };
  const other = { title: 'Zentrum Paul Klee', lngLat: at(900, 500) };
  await plannedAt9();
  await showDest(other);
  deepEq([S.journey.query, asked()], [morning, at9], '30a. a station or address as the new destination keeps it');
  await plannedAt9();
  endJourney(true);
  check(
    !S.journey.dest && S.journey.via?.title === 'Pin',
    "30b. a place's card or a category takes the destination away, the rest of the plan stays",
  );
  await showDest(other);
  deepEq(
    [S.journey.query, asked(), S.journey.via?.title],
    [morning, at9, 'Pin'],
    '30c. Directions to the place: at the time picked',
  );
  for (const card of [false, true]) {
    await plannedAt9();
    if (card) endJourney(true);
    endJourney();
    await showDest(other);
    deepEq(
      [S.journey.query, asked()[0]],
      [now, false],
      `30d. closed${card ? " with the place's card open" : ''}: the next trip leaves now`,
    );
  }
}

group('31: a journey opened again: asked for by its rides, once, and its own time is not taken for one picked');
{
  const now = { mode: 'dep', date: '', time: '' },
    at10 = { mode: 'arr', date: '2026-12-27', time: '10:00' },
    other = { title: 'Zentrum Paul Klee', lngLat: at(900, 500) };
  for (const [query, restore] of [
    [now, true],
    [at10, true],
    [now, false],
  ] as const) {
    const left = fresh(null);
    // (the engine puts the one it is asked for beside what leaves at the time)
    answer = (b: PlanBody) => fromHere(O, b.choose?.wanted ? [left, nowSec() + 60] : [left]);
    await PILL.startJourney(DEST, false, { ll: O, label: 'Start' });
    const was = JA.shownJourney()!,
      rides = RIDES(S.journey.conn);
    clock += 16 * 60000;
    resetLogs();
    S.journey.query = restore ? { ...query } : SJ.sharedQuery(was);
    await PILL.startJourney(DEST, true, { ll: O, label: 'Start' }, was, restore);
    check(RIDES(S.journey.conn) === rides && bodies.length === 1, `31a. found again (${rides})`);
    if (restore)
      deepEq(S.journey.query, query, `31b. reloaded: ${query.time ? 'the time picked stays' : 'still "Leave now"'}`);
    else check(S.journey.query.time === SJ.sharedQuery(was).time, "31c. a shared link: at its sender's time");
    resetLogs();
    TE.showDestinationJourney(other);
    await settle(2);
    if (restore && !query.time)
      check(!bodies.at(-1)!.time, `31d. the next destination leaves now (${bodies.at(-1)!.time})`);
  }
}

group('33: a trip told without the map is asked for again until the full route is available (docs/shared-trips.md)');
{
  const left = fresh(null),
    trip = (isLive: boolean, others: number[] = []) => {
      const res = fromHere(O, [left, ...others]);
      for (const j of res.journeys) if (j.legs[0].kind.case === 'walk') j.legs[0].kind.value.approximate = !isLive;
      res.realtime = isLive;
      return res;
    };
  answer = trip(true);
  await PILL.startJourney(DEST, false, { ll: O, label: 'Start' });
  const was = JA.shownJourney()!,
    isGuessed = () => S.journey.steps.some((st) => st.type === 'walk' && st.kanteWalk === false);
  answer = trip(false);
  await PILL.startJourney(DEST, true, { ll: O, label: 'Start' }, was);
  await settle(3);
  check(isGuessed(), '33a. the walk is a guess');
  const old = S.journey.conn;
  resetLogs(true);
  await LIVE.livePoll();
  await settle(3);
  check(S.journey.conn === old && bodies.length === 1, `33b. still no local route: the page stays (${bodies.length})`);
  answer = trip(true, [left + 600]);
  S.journey.step = 1;
  S.journey.overview = false;
  await LIVE.livePoll();
  await settle(3);
  eq(bodies.at(-1)!.choose!.wanted!.rides, RIDES(old), '33c. asked for by its rides');
  deepEq(
    [isGuessed(), RIDES(S.journey.conn), S.journey.options!.list!.length, S.journey.step, S.journey.overview, said],
    [false, RIDES(old), 2, 1, false, []],
    '33d. the real walk and the others; nobody is moved, nothing is said',
  );
  resetLogs();
  await LIVE.livePoll();
  await settle(3);
  eq(bodies.length, 0, '33e. once');
  answer = trip(false);
  await PILL.startJourney(DEST, false, { ll: O, label: 'Start' });
  resetLogs();
  await LIVE.livePoll();
  await settle(3);
  eq(bodies.length, 0, '33f. a search is not asked again');
}

group(
  '32: on another vehicle of the planned line (docs/journeys.md "Another vehicle than planned"): the ride goes by its times',
);
{
  const qA = quay('a', at(400, -100), 'Bern, Zytglogge'),
    qB = quay('b', at(400, -700), 'Bern, Markt'),
    qC = quay('c', at(400, -1300), 'Bern, Kreuz'),
    qE = quay('e', at(900, -1300), 'Bern, Ende');
  const leg = (id: string, dep: number, line = '12') => {
    const l = ride(id, qA, dep, qC, dep + 120),
      r = l.kind.value as RideLeg;
    r.line!.name = line;
    r.to!.seq = 3;
    r.intermediate = [create(StopCallSchema, { seq: 2, quay: qB, arr: dep + 60, dep: dep + 60 })];
    return l;
  };
  // (the ridden one comes from a stop before, by its own numbers)
  const tripOf = (id: string, dep: number, line = '12', stops = [qA, qB, qC]) =>
    create(TripSchema, {
      tripId: id,
      serviceDate: '2026-11-24',
      line: { name: line, category: 'B', mode: Mode.BUS },
      headsign: 'y',
      calls: [quay('z', at(400, 500), 'Bern, Zoo'), ...stops].map((q, k) => ({
        seq: 4 + k,
        quay: q,
        arr: dep + 60 * (k - 1),
        dep: dep + 60 * (k - 1),
        aimedArr: dep + 60 * (k - 1),
        aimedDep: dep + 60 * (k - 1),
      })),
    });
  const end = () => STEPS.journeyEnd() / 1000,
    rideStep = () =>
      S.journey.steps.find((st) => st.type === 'ride') as unknown as {
        t1: number;
        s: { legs: { tripId: string }[]; stops: { arr?: number }[]; live: { trip: object | null }[] };
      };
  /** Planned `late` s after the one they ride, 10 m/s to the south. */
  const go = async (
    late: number,
    on: (t: number) => Leg[],
    ridden: (t: number) => object,
    best: (t: number) => object | null = () => null,
    /** Whether the planned one is cancelled, by the plan and by its live trip. */
    off: { plan?: boolean; live?: boolean } = {},
    /** Been at on the way to the planned one. */
    been: Via | null = null,
  ) => {
    const t = fresh(null) + 1200,
      planned = leg('12-plan', t + late);
    (planned.kind.value as RideLeg).cancelled = !!off.plan;
    answer = create(PlanResponseSchema, {
      journeys: [
        {
          id: 'j',
          dep: t + late - 300,
          arr: t + late + 120,
          durationS: 420,
          legs: [
            ...(been
              ? [
                  walkLeg(WalkKind.TO_VIA, [O, been.lngLat], t - 1000, 150),
                  walkLeg(WalkKind.FROM_VIA, [been.lngLat, at(400, -100)], t + late - 300, 280, qA),
                ]
              : [walkLeg(WalkKind.ACCESS, [O, at(400, -100)], t + late - 300, 280, qA)]),
            planned,
            ...on(t + late),
          ],
        },
      ],
    } as MessageInitShape<typeof PlanResponseSchema>);
    S.journey.via = been as never;
    await PILL.startJourney(DEST, false, { ll: O, label: 'Start' });
    if (off.live != null) rideStep().s.live[0].trip = { ...tripOf('12-plan', t + late), cancelled: off.live };
    trip = ridden(t);
    around = {
      vehicles: [
        {
          tripId: (trip as { tripId: string }).tripId,
          serviceDate: '2026-11-24',
          from: coord(at(400, -100)),
          to: coord(at(400, -1300)),
        },
      ],
    };
    answer = best(t);
    resetLogs(true);
    [vehiclesAsked, tripsAsked] = [0, 0];
    for (let k = 0; k <= 100; k += 4) await fix(400, -100 - k * 10, (t + k) * 1000), await settle(3);
    return t;
  };
  for (const [late, which] of [
    [600, 'an earlier'],
    [-400, 'a later'],
  ] as const) {
    const t = await go(
      late,
      () => [],
      (t0) => tripOf('12-own', t0),
    );
    deepEq(
      [end() - t, rideStep().t1 / 1000 - t, rideStep().s.legs[0].tripId],
      [120, 120, '12-own'],
      `32a. on ${which} one: its own arrival, in the card and in the steps`,
    );
    deepEq(said, [`Looks like you're on ${which} 12`], '32b. said once, nothing is asked');
    eq(TRACK.aboardNow()?.leg.tripId, '12-own', '32c. Replan goes on from the vehicle they are on');
    check(
      tripsAsked === 1 && !bodies.length,
      `32d. its trip was asked for once (${tripsAsked}), nothing was planned (${bodies.length})`,
    );
  }
  {
    // What was asked of the planned one comes only now
    const t = await go(
        600,
        () => [],
        (t0) => tripOf('12-own', t0),
      ),
      st = rideStep(),
      own = trip;
    let answered = (_: object) => {};
    trip = new Promise<object>((r) => (answered = r));
    st.s.legs[0].tripId = '12-plan';
    refreshes = 0;
    LIVE.livePoll();
    st.s.legs[0].tripId = '12-plan-2';
    LIVE.rideOn(st.s, own, clock);
    eq(refreshes, 2, '32h. the ride they are on is asked about at once');
    const late = tripOf('12-plan', t + 3000);
    answered(late);
    await settle();
    deepEq(
      [st.t1 / 1000 - t, st.s.legs[0].tripId],
      [120, '12-own'],
      '32i. an answer for the planned one is not for the one they are on',
    );
  }
  // A change after it: an earlier connection is offered, one that is no earlier is not
  const change = (t: number) => [ride('20', qC, t + 420, qE, t + 900)],
    early = (arr: number) => (t: number) =>
      create(PlanResponseSchema, {
        journeys: [
          {
            id: 'on',
            dep: t,
            arr: t + arr,
            durationS: arr,
            legs: [
              ((l) => (
                Object.assign(l.kind.value as RideLeg, {
                  from: { seq: 5, quay: qA, dep: t },
                  to: { seq: 7, quay: qC, arr: t + 120 },
                  onboard: true,
                }),
                l
              ))(leg('12-own', t)),
              ride('20-b', qC, t + 180, qE, t + arr),
            ],
          },
        ],
      } as MessageInitShape<typeof PlanResponseSchema>);
  const texts = (x?: FEl): string => (x ? [x.textContent, ...(x.children || []).map((c) => texts(c))].join(' ') : '');
  const note = () => page.body.children.findLast((x) => texts(x).includes('Update route'));
  for (const [arr, offered] of [
    [660, true],
    [1500, false],
  ] as const) {
    const t = await go(600, change, (t0) => tripOf('12-own', t0), early(arr));
    deepEq(
      [rideStep().t1 / 1000 - t, bodies.length],
      [120, 1],
      '32e. the times are its own, and the way on is planned once',
    );
    eq(
      !!note() && !note()!.hidden,
      offered,
      `32f. ${offered ? 'an earlier connection is offered' : 'no news, no question'}`,
    );
    if (offered)
      check(
        texts(note()).includes(`Update the route? Arrive ${STEPS.fmtTime((t + arr) * 1000)} (14 min earlier)`),
        `32g. ${texts(note())}`,
      );
  }
  {
    // Past their stop on it: "Still on 12?", also where that gets there later
    const long = (t: number) => tripOf('12-own', t, '12', [qA, qB, qC, quay('g', at(400, -1900), 'Bern, Gurten')]);
    const t = await go(600, change, long, (t0) =>
      create(PlanResponseSchema, {
        journeys: [
          {
            id: 'on',
            dep: t0,
            arr: t0 + 1700,
            durationS: 1700,
            legs: [
              ((l) => (
                Object.assign(l.kind.value as RideLeg, {
                  from: { seq: 5, quay: qA, dep: t0 },
                  to: { seq: 8, quay: quay('g', at(400, -1900), 'Bern, Gurten'), arr: t0 + 180 },
                  onboard: true,
                }),
                l
              ))(leg('12-own', t0)),
            ],
          },
        ],
      } as MessageInitShape<typeof PlanResponseSchema>),
    );
    around = {
      vehicles: [
        { tripId: '12-own', serviceDate: '2026-11-24', from: coord(at(400, -1300)), to: coord(at(400, -1900)) },
      ],
    };
    for (let k = 104; k <= 176; k += 4) await fix(400, -100 - k * 10, (t + k) * 1000), await settle(3);
    check(!!note() && !note()!.hidden && texts(note()).includes('from here?'), `32j. ${texts(note())}`);
  }
  // Another line, or other stops: the ride stays the planned one's
  for (const [what, ridden] of [
    ['another line', (t: number) => tripOf('11-own', t, '11')],
    ['a stop left out', (t: number) => tripOf('12-own', t, '12', [qA, qC])],
  ] as const) {
    await go(600, () => [], ridden);
    eq(rideStep().s.legs[0].tripId, '12-plan', `32h. ${what}: left as planned`);
  }
  // Cancelled, it is not the one they sit in: the one that comes in its place at its time is found
  for (const [what, off, is] of [
    ['running', {}, '12-plan'],
    ['cancelled in the plan', { plan: true }, '12-own'],
    ['cancelled since', { plan: false, live: true }, '12-own'],
    ['running after all', { plan: true, live: false }, '12-plan'],
  ] as const) {
    await go(
      0,
      () => [],
      (t) => tripOf('12-own', t),
      undefined,
      off,
    );
    eq(rideStep().s.legs[0].tripId, is, `32k. the planned one ${what}`);
  }
  // The clock, the settings and whether anyone sees it (docs/shared-logic.md "Following on another platform")
  const own = (t0: number) => tripOf('12-own', t0),
    another = (t0: number) => tripOf('11-own', t0, '11'),
    isAsking = () => !!note() && !note()!.hidden,
    more = async (t: number, from: number, to: number) => {
      for (let k = from; k <= to; k += 4) await fix(400, -100 - k * 10, (t + k) * 1000), await settle(3);
    };
  {
    const t = await go(600, change, own, early(660));
    check(isAsking(), '34a. offered');
    const asked = vehiclesAsked;
    clockOff = -60000;
    clockSaid.forEach((f) => f());
    check(!isAsking(), '34b. the clock was put right: the offer was judged by the old one');
    await more(t, 104, 116);
    check(vehiclesAsked > asked, '34c. and the fixes count at once, though they are earlier now');
    clockOff = 0;
    clockSaid.forEach((f) => f());
  }
  {
    const t = await go(600, change, another, early(660)),
      planned = bodies.length;
    settingsSaid.forEach((f) => f());
    check(isAsking(), '34d. a setting that plans nothing leaves the offer');
    prefs.walkKmh = 6;
    settingsSaid.forEach((f) => f());
    check(!isAsking(), '34e. another walking speed: the offer was planned with the old one');
    await more(t, 104, 108);
    deepEq([isAsking(), bodies.length], [true, planned + 1], '34f. planned again with the new one');
    prefs.walkKmh = 4.68;
    settingsSaid.forEach((f) => f());
  }
  {
    let say = (_: object) => {};
    const t = await go(600, change, another, (t0) => () => new Promise<object>((r) => (say = () => r(early(660)(t0)))));
    eq(bodies.length, 1, '34g. being planned');
    page.hidden = true;
    shownSaid.forEach((f) => f());
    say({});
    await settle(5);
    check(!isAsking(), '34h. out of sight: an answer that comes late is not offered');
    page.hidden = false;
    answer = early(660)(t);
    await more(t, 104, 108);
    check(isAsking(), '34i. back: planned anew');
  }
  // "Update route" plans once more: what changes meanwhile ends that, and they are told
  for (const [what, between, isTaken] of [
    ['nothing changed', () => {}, true],
    [
      'another walking speed',
      () => {
        prefs.walkKmh = 6;
        settingsSaid.forEach((f) => f());
      },
      false,
    ],
    [
      'the clock put right',
      () => {
        clockOff = -60000;
        clockSaid.forEach((f) => f());
      },
      false,
    ],
  ] as const) {
    const t = await go(600, change, another, early(660)),
      failed = 'Couldn’t update the route. Try again.',
      ride = () => rideStep()?.s.legs[0].tripId;
    check(isAsking(), `34j. ${what}: offered`);
    let say = () => {};
    answer = () => new Promise<object>((r) => (say = () => r(early(660)(t))));
    said.length = 0;
    const planned = bodies.length,
      was = ride();
    note()!.children[1].children[2].fire('click');
    await settle(5);
    eq(bodies.length, planned + 1, `34k. ${what}: planned once more`);
    between();
    say();
    await settle(5);
    deepEq([ride() !== was, said.includes(failed)], [isTaken, !isTaken], `34l. ${what}: ${said}`);
    prefs.walkKmh = 4.68;
    settingsSaid.forEach((f) => f());
    clockOff = 0;
    clockSaid.forEach((f) => f());
  }
  // Accepted, they are asked first whether they have been at the stop on the way. Each answer leads to the new route
  const shop = (): Via => ({ title: 'Shop', lngLat: at(200, -50), stayS: 0 }),
    failed = 'Couldn’t update the route. Try again.',
    update = () => (note()!.children[1].children[2].fire('click'), settle(5));
  for (const [answered, left] of [
    ['Yes', undefined],
    ['No', 'Shop'],
  ] as const) {
    await go(600, change, another, early(660), {}, shop());
    check(isAsking(), `35a. ${answered}: offered`);
    const planned = bodies.length;
    said.length = 0;
    await update();
    check(!isAsking() && said.join().includes('Shop?'), `35b. ${answered}: asked (${said})`);
    eq(bodies.length, planned, `35c. ${answered}: nothing is planned before they have said`);
    await clickBtn(answered, 5);
    deepEq(
      [bodies.length, rideStep().s.legs[0].tripId, S.journey.via?.title, said.at(-1)],
      [planned + 1, '12-own', left, 'Route updated'],
      `35d. ${answered}: planned once more, without a stop they have been at, and installed`,
    );
  }
  {
    // They plan anew instead of answering: that is their way then, and nobody tells them of the offer
    await go(600, change, another, early(660), {}, shop());
    await update();
    said.length = 0;
    await replan(early(700)(nowSec()));
    await clickBtn('No', 5);
    await fix(400, -1200, clock + 4000);
    check(bodies.length > 0 && !said.includes(failed), `35e. another choice: ${said}`);
  }
  {
    // What the rules refuse they never hear: the offer comes to nothing, and that is said
    await go(600, change, another, early(660));
    const was = rideStep().s.legs[0].tripId;
    answer = early(660)(nowSec());
    (answer as { journeys: { arr: number }[] }).journeys[0].arr = NaN;
    said.length = 0;
    await update();
    await fix(400, -1200, clock + 4000);
    await settle(5);
    deepEq(
      [rideStep().s.legs[0].tripId, said.filter((s) => s === failed).length],
      [was, 1],
      `35f. a message refused: said once, the route stays (${said})`,
    );
  }
  [around, trip] = [null, null];
}

finish('via_plan');
process.exit(process.exitCode || 0);
