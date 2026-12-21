// Tests for via handling across replanning, history reload, GPS tracking & engine refusals (19 scenarios).
//   node --experimental-test-module-mocks tools/test_via_plan.mts
import fs from 'node:fs';
import { create, type MessageInitShape } from '@bufbuild/protobuf';
import { LiveState, Mode, QuayNoun, QuayPrecision, WalkKind, WalkStepKind, coord, pathOf, type Leg, type Quay } from '../src/kante-api.ts';
import { LegSchema, PlanResponseSchema, QuaySchema, RideLegSchema, WalkSchema } from '../src/gen/kante/v1/engine_pb.js';
import { APP_URL, SRC_URL, check, fakeClassList, fakeModule, fakePkg, finish, group, loadMod, nothing } from './test-util.mts';

type LngLat = [number, number];
const O: LngLat = [7.4405, 46.9485], KX = 111195 * Math.cos(O[1] * Math.PI / 180), KY = 111195;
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
  setAttribute = nothing;
  removeAttribute = nothing;
  remove = nothing;
  focus = nothing;
  blur = nothing;
  add = nothing;
  getAttribute = () => null;
  querySelector = () => new FEl();
  querySelectorAll = () => [];
  closest = () => new FEl();
  getBoundingClientRect = () => ({ top: 0, left: 0, width: 0, height: 0, bottom: 0, right: 0 });
  addEventListener = (k: string, f: (e?: unknown) => void) => this.on.set(k, [...(this.on.get(k) || []), f]);
  fire = (k: string) => (this.on.get(k) || []).forEach((f) => f({}));
  append = (...k: (FEl | string)[]) => k.forEach((c) => c && typeof c !== 'string' && this.children.push(Object.assign(c, { parent: this })));
  appendChild = (c: FEl) => (this.append(c), c);
  replaceChildren = (...k: (FEl | string)[]) => this.append(...(this.children = [], k));
  contains = (c: unknown): boolean => c === this || this.children.some((x) => x.contains(c));
  buttons = () => this.children.filter((c) => c.className === 'toast-act');
}
const byId = new Map<string, FEl>(), listeners = new Map<string, ((e: unknown) => void)[]>();
const page = {
  body: new FEl(), documentElement: new FEl(), hidden: false, activeElement: null as FEl | null, addEventListener: nothing,
  getElementById: (id: string) => byId.get(id) || byId.set(id, Object.assign(new FEl(), { id })).get(id)!,
  createElement: () => new FEl(), createElementNS: () => new FEl(), createTextNode: (t: string) => Object.assign(new FEl(), { textContent: t }),
};
const hist = {
  entries: [{ state: null as unknown, url: '/' }], i: 0, go: nothing,
  get state() { return structuredClone(this.entries[this.i].state); },
  pushState(s: unknown, _t: string, url: string) {
    this.entries.splice(++this.i, Infinity, { state: structuredClone(s), url });
  },
  replaceState(s: unknown, _t: string, url: string) { this.entries[this.i] = { state: structuredClone(s), url }; },
};
let inFrame = false;
Object.assign(globalThis, {
  document: page, window: globalThis, history: hist, location: { pathname: '/', search: '', href: 'https://app.test/' },
  addEventListener: (k: string, f: (e: unknown) => void) => listeners.set(k, [...(listeners.get(k) || []), f]),
  requestAnimationFrame: (f: () => void) => {
    if (!inFrame) {
      inFrame = true;
      try { f(); } finally { inFrame = false; }
    }
    return 0;
  },
  MutationObserver: class { observe = nothing; }, HTMLElement: FEl, Element: FEl, Node: FEl, innerWidth: 400, innerHeight: 800,
});

const any: unknown = new Proxy(function () {}, {
  get: (_t, k) => (k === Symbol.toPrimitive ? () => '' : k === 'then' ? undefined : any),
  apply: () => undefined, construct: () => any as object, set: () => true,
});
const REAL = new Set([
  'live-transfer.ts', 'app/journey-notes.ts', 'app/pill.ts', 'app/tracking.ts', 'app/journey-steps.ts', 'app/live-line.ts', 'app/journey-nav.ts', 'app/trip-ends.ts',
  'app/location.ts', 'app/state.ts', 'layers.ts', 'engine-journey.ts', 'shared-journey.ts', 'kante-api.ts', 'geo.ts',
  'swiss-time.ts', 'gps-filter.ts', 'toast.ts', 'announce.ts', 'line-colors.ts', 'line-color-data.ts', 'dom.ts', 'app/journey-actions.ts',
].map((f) => new URL(f, SRC_URL).href));

let clock = Math.floor(Date.now() / 60000) * 60000, renders = 0, metaKnown = true;
Date.now = () => clock;
let answer: object | ((b: never) => object) | null = null;
let refuseVia: boolean | ((b: { options?: { walkSpeed?: number; maxWalkMin?: number } }) => boolean) = false;
const STATIONS = new Map<string, [number, number]>(), bodies: PlanBody[] = [];
type End = { id?: string; pos?: { latE7: number; lonE7: number } };
type PlanBody = { continuation?: { afterS: number }[]; via?: { place?: object; station?: string; stayS: number }[]; time?: number; arriveBy?: boolean; page?: string };
function atEnd(b: { via?: { place?: End; station?: string }[]; to?: End; start?: { case?: string; value?: End } }) {
  const v = b.via?.[0];
  if (!v) return false;
  const ll = (p: End): [number, number] | null => (p.id && STATIONS.get(p.id)) || (p.pos ? [p.pos.lonE7 / 1e7, p.pos.latE7 / 1e7] : null);
  const st = (p: End) => (p.id?.startsWith('st:') ? p.id : undefined), vs = v.place ? st(v.place) : v.station, vll = v.place ? ll(v.place) : null;
  const ends = [b.to, b.start?.case === 'from' ? b.start.value : undefined].filter((e): e is End => !!e);
  return ends.some((e) => (vs ? st(e) === vs : !!vll && !!ll(e) && Math.hypot((vll[0] - ll(e)![0]) * KX, (vll[1] - ll(e)![1]) * KY) < 10));
}
const prefs = { walkKmh: 4.68, stepFree: false, fewerStairs: false, noEscalators: false, wheelchair: false, extraChangeMin: 0, maxWalkMin: 20, lessOutside: false };
const mkMarker = () => ({ setLngLat: () => ({ addTo: nothing }), remove: nothing, _map: null });
const given: Record<string, Record<string, unknown>> = {
  '../engine.ts': {
    KANTE: {
      base: 'https://engine.test', ok: () => metaKnown, ready: async () => null, has: (f: string) => metaKnown && (f === 'via' || f === 'via_place'),
      plan: async (b: PlanBody) => {
        bodies.push(structuredClone(b));
        if ((b.via?.length && (typeof refuseVia === 'function' ? refuseVia(b as never) : refuseVia)) || atEnd(b as never))
          throw Object.assign(new Error('engine: a via station or place is an end of the journey'), { reason: 'refused', code: 3 });
        return typeof answer === 'function' ? answer(b as never) : answer;
      },
      failure: (e: { reason?: string } | null) => e?.reason ?? null, available: () => true,
      trip: async () => null, uicOf: () => null, walk: () => Promise.reject(new Error('down')),
    },
  },
  '../outside.ts': { loadShelter: async () => null, outside: () => ({ cost: 0 }), pickLessOutside: (_l: unknown, best: unknown) => best },
  '../settings.ts': { SETTINGS: { prefs: () => prefs, transportations: () => [], journey: () => ({}) } },
  '../live.ts': { KANTE_LIVE: {
    liveInfoOf: (x?: { liveInfo?: object }) => x?.liveInfo, isLive: (info: unknown) => !!info, glide: (_was: number, km: number) => km, advance: () => null, rideKm: () => null, runOrWait: () => ({ text: '', level: 'ok' }),
    journeyLike: () => ({ name: '' }), liveText: () => ({ text: '' }), depMeasured: () => false,
  } },
  'map.ts': {
    map: {
      getCenter: () => ({ toArray: () => O }), getZoom: () => 15, flyTo: nothing, jumpTo: nothing, on: nothing,
      isZooming: () => false, easeTo: nothing, fitBounds: nothing, getBounds: () => ({ contains: () => true }),
    },
    openedOnFallback: false, CH_BOUNDS: [[5.9, 45.8], [10.5, 47.9]], LAST_LOCATION_KEY: { set: nothing }, dropPadding: nothing,
  },
  'sheet.ts': { h: (_tag: string, cls = '', ...children: (FEl | string)[]) => {
    const el = new FEl(); el.className = cls; el.append(...children.filter(Boolean));
    el.textContent = children.filter((child) => typeof child === 'string').join('');
    return el;
  }, nameSpan: (textContent: string) => Object.assign(new FEl(), { textContent }),
  kBadge: (line: { name: string }) => Object.assign(new FEl(), { className: 'badge', textContent: line.name }), sheetDetent: 'mid', MODE_NAME: {}, openDirs: new Set(), openStops: new Set(), openWays: new Set(), overSearch: () => false },
  'sheet-content.ts': { renderSheet: () => { renders++; }, optionCount: () => 1, connStart: (c: { t0: number }) => c.t0, connEnd: (c: { t1: number }) => c.t1 },
  'routing.ts': { endJourney: () => Object.assign(S.journey, { dest: undefined, via: null }) && (S.searchState.tripStart = null) },
  'live-engine.ts': { rideTrip: () => null },
  'live-vehicles.ts': { vehShowsTrip: () => false, levelShort: String, platformOf: () => '–', platformWord: () => 'Platform', splitPlatform: () => ({}) },
  'vehicle-follow.ts': { followsRide: () => false, vehicleFollowing: () => false },
  'platforms.ts': { engineFailure: () => null, platformKey: () => '' },
  'search.ts': {
    inputs: { from: new FEl(), to: new FEl(), via: new FEl() }, toks: { via: new FEl(), from: new FEl(), to: new FEl() },
    clears: { via: new FEl(), from: new FEl(), to: new FEl() }, destMarker: mkMarker(), startMarker: mkMarker(), viaMarker: mkMarker(),
    FIELDS: [], list: new FEl(), wrap: new FEl(), form: new FEl(),
  },
  '../extensions/slots.ts': { SLOTS: { render: nothing, forget: nothing, on: nothing } },
  '../now.ts': { nowMs: () => Date.now(), toNow: (t: number) => t, engineNow: () => Date.now() / 1000 },
};
const wanted = new Map<string, Set<string>>();
for (const href of REAL)
  for (const m of fs.readFileSync(new URL(href), 'utf8').matchAll(/^import\s+(type\s+)?\{([^}]*)\}\s+from\s+'(\.[^']+\.ts)'/gm)) {
    const to = !m[1] ? new URL(m[3], href).href : '';
    if (!to || REAL.has(to)) continue;
    const names = m[2].split(',').map((n) => n.trim()).filter((n) => n && !n.startsWith('type ')).map((n) => n.split(/\s+as\s+/)[0]);
    wanted.set(to, new Set([...(wanted.get(to) || []), ...names]));
  }
for (const [href, names] of wanted) {
  const own = Object.entries(given).find(([f]) => new URL(f, APP_URL).href === href)?.[1] || {};
  fakeModule(href, Object.fromEntries([...names].map((n) => [n, n in own ? own[n] : any])), SRC_URL);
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
fakePkg('maplibre-gl', { Marker, LngLatBounds: class { extend = () => this; } });

type Via = { title: string; lngLat: LngLat; stayS: number; kanteId?: string };
const S = await loadMod('app/state.ts', SRC_URL) as {
  journey: {
    dest?: { title: string; lngLat: LngLat }; via: Via | null; steps: { type: string; got?: { at: number; ll: LngLat }; t1?: number | null }[];
    conn: object | null; list: boolean; req: number; query: { mode: string; date: string; time: string; at?: number };
    origin: { ll: LngLat; label: string } | null; options: { earlier: boolean } | null;
  };
  tracking: { track: object | null; geoVersion: number; autoStep: number; userPickedAt: number; viaAsk: number };
  searchState: { tripStart: { title: string; lngLat: LngLat; kanteId?: string } | null };
};
const [{ LAYERS }, PILL, LL, NAV, TE, LOC, EJ, SJ] = await Promise.all([
  'layers.ts', 'app/pill.ts', 'app/live-line.ts', 'app/journey-nav.ts', 'app/trip-ends.ts', 'app/location.ts',
  'engine-journey.ts', 'shared-journey.ts',
].map((m) => loadMod(m, SRC_URL)));
const J = EJ.KanteJourney, RIDES = EJ.ridesOf, LEFT_OUT = EJ.viaLeftOut;
const LEFT = 'Pin is too close to the start or destination to route through it. Planned without it this time.';
const settle = async (n = 1) => {
  for (let i = 0; i < n; i++) await new Promise((r) => setImmediate(r));
};
LAYERS.start(null);
await settle();

const said: string[] = [], toast = page.getElementById('toast'), putToast = toast.replaceChildren.bind(toast);
toast.replaceChildren = (...k: (FEl | string)[]) => {
  said.push(k.map((x) => (typeof x === 'string' ? x : x.textContent)).join(''));
  putToast(...k);
};
const shown = () => toast.classList.contains('show'), button = (label: string) => toast.buttons().find((b) => b.textContent === label);
const resetLogs = (clearSaid = false) => {
  bodies.length = 0;
  if (clearSaid) said.length = 0;
};
const nowSec = () => Math.floor(clock / 1000);
const quay = (id: string, p: LngLat, name: string): Quay => create(QuaySchema, {
  id, sloid: id, stationId: `st:${id}`, stationName: name, label: '', noun: QuayNoun.STOP,
  pos: coord(p), precision: QuayPrecision.STATION, level: 0, modes: [Mode.BUS],
});
const lengthM = (g: LngLat[]) => g.slice(1).reduce((m, p, k) => m + Math.hypot((p[0] - g[k][0]) * KX, (p[1] - g[k][1]) * KY), 0);
const walkLeg = (kind: WalkKind, g: LngLat[], dep: number, durationS: number, q?: Quay): Leg => create(LegSchema, {
  kind: { case: 'walk', value: create(WalkSchema, {
    kind, from: { name: 'A', pos: coord(g[0]) }, to: { name: q ? q.stationName : 'B', pos: coord(g.at(-1)!), quay: q },
    dep, arr: dep + durationS, durationS, distanceM: Math.round(lengthM(g)), stairsUp: 0, stairsDown: 0, lifts: 0, escalators: 0,
    stepFree: true, approximate: false, geometry: pathOf(g), levels: g.map(() => ({ level: 0 })),
    steps: [{ kind: WalkStepKind.DEPART, text: 'Head east', distM: 50, durS: 40, from: 0, to: g.length - 1 }],
  }) },
});
const ride = (id: string, a: Quay, dep: number, b: Quay, arr: number): Leg => create(LegSchema, {
  kind: { case: 'ride', value: create(RideLegSchema, {
    tripId: id, serviceDate: '2026-11-24', line: { name: id, category: 'B', mode: Mode.BUS, operator: 'BERNMOBIL' }, headsign: 'x',
    from: { seq: 1, quay: a, dep, aimedDep: dep, live: true }, intermediate: [], to: { seq: 2, quay: b, arr, aimedArr: arr, live: true },
    geometry: '', live: LiveState.PREDICTED,
  }) },
});
const V = at(200, 0), Q = at(400, -100), R = at(400, -600), DEST = { title: 'Kornhausplatz', lngLat: at(400, -620) };
const qQ = quay('q', Q, 'Bern, Zytglogge'), qR = quay('r', R, 'Bern, Kornhausplatz'), STRAIGHT = [O, at(100, 0), V];
const via = (): Via => ({ title: 'Pin', lngLat: V, stayS: 900 });
const plan = (deps: number[], from = false, toG = STRAIGHT, more: { earlier?: string } = {}) => create(PlanResponseSchema, {
  ...more, journeys: deps.map((d, k) => {
    const toS = Math.round(lengthM(toG) / 1.3), onS = 154, onDep = d + (from ? 0 : toS + 900), busDep = onDep + onS + 60;
    const legs = [...(from ? [] : [walkLeg(WalkKind.TO_VIA, toG, d, toS)]), walkLeg(WalkKind.FROM_VIA, [V, at(400, 0), Q], onDep, onS, qQ),
      ride(`10-${k}`, qQ, busDep, qR, busDep + 300)];
    return { id: `j${d}`, dep: d, arr: busDep + 300, durationS: busDep + 300 - d, transfers: 0, walkS: 300, walkM: 400, legs };
  }),
} as MessageInitShape<typeof PlanResponseSchema>);
const fromHere = (from: LngLat, deps: number[]) => {
  const g = [from, at(400, 0), Q], gS = Math.round(lengthM(g) / 1.3);
  return create(PlanResponseSchema, { journeys: deps.map((d) => ({
    id: `p${d}`, dep: d, arr: d + gS + 360, durationS: gS + 360, transfers: 0, walkS: gS, walkM: 300,
    legs: [walkLeg(WalkKind.ACCESS, g, d, gS, qQ), ride('11-0', qQ, d + gS + 60, qR, d + gS + 360)],
  })) } as MessageInitShape<typeof PlanResponseSchema>);
};
const fix = async (e: number, n: number, atMs?: number) => {
  if (atMs != null) clock = atMs;
  LOC.onPosition({ coords: { longitude: at(e, n)[0], latitude: at(e, n)[1], accuracy: 10 }, timestamp: clock });
  await settle();
};
async function planFrom(from: LngLat, deps: number[], opts: { keepQuery?: boolean; fromVia?: boolean; toG?: LngLat[]; earlier?: string; without?: boolean } = {}) {
  S.journey.origin = { ll: from, label: 'Map centre' };
  answer = opts.without ? fromHere(from, deps) : plan(deps, opts.fromVia, opts.toG, opts.earlier ? { earlier: opts.earlier } : {});
  resetLogs();
  await PILL.startJourney(S.journey.dest!, opts.keepQuery ?? true, S.journey.origin);
  await settle();
  return bodies.at(-1);
}
const histLayers = () => (hist.state as { layers?: { layers: { k: string; d?: { via?: Via; shared?: { via?: Via } } }[] } } | null)?.layers?.layers || [];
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
  Object.assign(S.journey, { dest: DEST, via: v, query: { mode: 'dep', date: '', time: '' } });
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
const showDest = async (to: object, n = 2) => {
  answer = plan([nowSec()]);
  resetLogs(true);
  TE.showDestinationJourney(to);
  await settle(n);
};
const NOW0 = nowSec() + 3600;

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
  check(entryVia()?.title === 'Pin' && entryVia()?.stayS === 900 && Object.keys(entryVia()!).sort().join() === 'lngLat,stayS,title', '2. clean history entry');
  const t2e = await walkThere(t2, 0, 30);
  check(Object.keys(S.journey.via!).sort().join() === 'lngLat,stayS,title', '2. via object unchanged by GPS');
  clock = (t2e + 300) * 1000;
  answer = plan([nowSec()], false, STRAIGHT, { earlier: 'e2' });
  await backAndForth();
  check(stays(bodies.at(-1)) === '[900]', '2. reload keeps full 900 s');
  resetLogs();
  const more = await J.more(S.journey.options!, 'earlier');
  check(more && bodies.length === 1 && bodies[0].page === 'e2' && stays(bodies[0]) === '[900]', '2. Earlier keeps full 900 s');

  const t3 = fresh();
  said.length = 0;
  const b3 = await planFrom(at(203, 0), [t3, t3 + 600], { without: true });
  check(bodies.length === 2 && stays(bodies[0]) === '[900]' && !!b3 && !b3.via && said.includes(LEFT)
    && S.journey.via?.stayS === 900 && entryVia()?.stayS === 900, '3. 3 m start refused then retried');
  check(b3?.time === undefined || b3.time <= t3, '3. keeps asked time');
  await fix(203, 0, clock + 300000);
  said.length = 0;
  await replan(fromHere(at(203, 0), [nowSec()]));
  check(!toast.buttons().length && bodies.length === 2 && stays(bodies[0]) === '[900]' && !bodies[1].via
    && said.includes(LEFT) && S.journey.via?.stayS === 900, '3. replan 3 m not asked');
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
  let timers: Timer[] = [], tnow = 0;
  const real = { set: globalThis.setTimeout, clear: globalThis.clearTimeout };
  Object.assign(globalThis, {
    setTimeout: (f: () => void, ms = 0) => (timers.push({ at: tnow + ms, f, dead: false }), timers.at(-1)!),
    clearTimeout: (t?: Timer) => { if (t) t.dead = true; },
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
  check(!shown() && S.journey.via?.title === 'Pin' && bodies.length === 1 && stays(bodies[0]) === '[900]', '5h. leave expires & keeps via');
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
  const t6 = fresh(null), dep = t6 + 600;
  const shared = { from: { title: 'Start', lngLat: V }, to: DEST, mode: 'dep', at: dep, rides: '', via: via() };
  answer = fromHere(V, [dep]);
  await choose(shared.from, DEST, shared);
  const b6 = bodies.at(-1);
  check(S.journey.via?.stayS === 900 && !!b6 && !b6.via && b6.time === dep && said.includes(LEFT), '6a. link starting at via');
  await backAndForth();
  check(S.journey.via?.title === 'Pin' && !!bodies.at(-1) && !bodies.at(-1)!.via && bodies.at(-1)!.time === dep, '6b. reload keeps link time');
  answer = fromHere(V, [t6 + 1200]);
  TE.setVia({ ...S.journey.via!, stayS: 1200 });
  await settle(2);
  check(S.journey.via?.stayS === 1200, '6c. new stay kept');
  for (const saved of [false, true]) {
    const sh = { from: { title: 'Start', lngLat: at(220, 0) }, to: DEST, mode: 'dep', at: fresh(null) + 600, rides: '', via: via() };
    answer = plan([sh.at]);
    await choose(sh.from, DEST, SJ.valid(sh)!, saved);
    check(S.journey.via?.title === 'Pin' && stays(bodies.at(-1)) === '[900]', `6d. ${saved ? 'saved' : 'link'} 20 m off via`);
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
  check(!button('Yes') && stays(bodies.at(-1)) === '[900]' && S.journey.via?.stayS === 900, '7a. gone from left-out via not asked');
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
  const rideAt = (d: number) => ({ id: `s${d}`, dep: d, arr: d + 300, durationS: 300, transfers: 0, walkS: 0, walkM: 0, legs: [ride(`12-${d}`, qQ, d, qR, d + 300)] });
  answer = create(PlanResponseSchema, { journeys: [rideAt(t10 + 180), rideAt(t10 + 1080)], earlier: 'e1' } as MessageInitShape<typeof PlanResponseSchema>);
  resetLogs();
  await PILL.startJourney(S.journey.dest!, true, S.journey.origin);
  await settle();
  const o10 = S.journey.options as unknown as { list: { dep: number }[]; earlier: boolean } | null, v10 = bodies.at(-1)?.via?.[0];
  const st10 = v10?.station === 'st:q' || (v10?.place as { id?: string } | undefined)?.id === 'st:q';
  check(!!o10 && o10.list.length === 2 && o10.earlier && v10?.stayS === 900 && st10, '10. at via station offers all rides');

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
    ['start', () => { S.searchState.tripStart = { title: 'Start', lngLat: at(205, 0) }; }],
    ['dest', () => { S.journey.dest = { title: 'Kiosk', lngLat: at(205, 0) }; }],
  ] as const) {
    fresh(null);
    set();
    await pick(via());
    check(S.journey.via?.title === 'Pin' && bodies.length === 2 && stays(bodies[0]) === '[900]' && !bodies[1].via && said.includes(LEFT), `12. via 5 m from ${what}`);
    await pick({ ...via(), lngLat: at(216, 0) });
    check(S.journey.via?.lngLat.join() === at(216, 0).join() && bodies.length === 1 && stays(bodies[0]) === '[900]', `12. via 11 m from ${what}`);
  }
  S.searchState.tripStart = null;
  fresh();
  S.journey.dest = { title: 'Kiosk', lngLat: at(205, 0) };
  await pick({ ...via(), title: 'Pin', lngLat: at(207, 0) });
  check(S.journey.via?.lngLat.join() === at(207, 0).join() && said.includes(LEFT), '12. replace via near dest');
  fresh(null);
  S.journey.dest = { title: 'Bern, Zytglogge', lngLat: at(400, -90), kanteId: 'st:q' } as never;
  await pick({ title: 'Pin', lngLat: Q, stayS: 600, kanteId: 'st:q' });
  check(S.journey.via?.kanteId === 'st:q' && bodies.length === 2 && !bodies[1].via && said.includes(LEFT), '12. via same station as dest');
}

group('13-18: Companion/Earlier refusals, station point, valley/top, dropVia & unknown meta');
{
  const t13 = fresh();
  prefs.lessOutside = true;
  answer = fromHere(at(203, 0), [t13]);
  resetLogs();
  const lo = await J.plans(at(203, 0), DEST, null, undefined, via());
  prefs.lessOutside = false;
  const ok13a = bodies.length === 4 && bodies.filter((b) => b.via?.length).length === 2 && bodies.filter((b) => !b.via?.length).length === 2;
  check(ok13a && LEFT_OUT(lo), '13a. plan & companion refused');

  const dep0 = fresh();
  prefs.lessOutside = true;
  refuseVia = (b) => b.options?.maxWalkMin === 8;
  answer = (b: { options?: { maxWalkMin?: number } }) => (b.options?.maxWalkMin === 8 ? fromHere(O, [dep0 + 3000]) : plan([dep0]));
  resetLogs();
  const lo2 = await J.plans(O, DEST, null, undefined, via()) as { list: { id: string; viaLeftOut?: boolean }[] } | null;
  prefs.lessOutside = false;
  refuseVia = false;
  const sig13b = lo2?.list.map((j) => `${j.id}:${!!j.viaLeftOut}`).join(' ');
  check(bodies.length === 3 && LEFT_OUT(lo2) && sig13b === `j${dep0}:false p${dep0 + 3000}:true`, '13b. companion alone refused');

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
  check(sig13c === 'e1:[900] e1:null e2:[900] e2:null e2:[900]' && LEFT_OUT(o13) && !!o13.request.body.via?.length, '13c. Earlier per-page refusal');

  fresh();
  STATIONS.set('st:z', at(203, 0));
  await showDest({ title: 'Bern, Zytglogge', lngLat: at(240, 0), kanteId: 'st:z' }, 3);
  const ok14a = bodies.length === 2 && stays(bodies[0]) === '[900]' && !bodies[1].via && !!S.journey.conn;
  check(ok14a && S.journey.via?.title === 'Pin' && said.includes(LEFT), '14a. engine station point refusal');
  const o14 = S.journey.options as unknown as { request: { earlier?: string } };
  resetLogs();
  answer = plan([nowSec() - 600]);
  o14.request.earlier = 'e9';
  await J.more(o14, 'earlier');
  check(bodies.length === 2 && stays(bodies[0]) === '[900]' && !bodies[1].via, '14b. Earlier refuses again');

  const X = at(600, 600), tal = { title: 'Hammetschwand Talstation', lngLat: X, kanteId: 'st:tal', stayS: 600 };
  const berg = { title: 'Hammetschwand Bergstation', lngLat: X, kanteId: 'st:berg' };
  const sh15 = { from: { title: 'Start', lngLat: O }, to: berg, mode: 'dep', at: fresh(null) + 600, rides: '', via: tal };
  answer = plan([sh15.at]);
  await choose(sh15.from, berg, sh15);
  check(S.journey.via?.kanteId === 'st:tal' && stays(bodies.at(-1)) === '[600]', '15a. valley/top same coords kept by id');
  answer = plan([nowSec()]);
  TE.setStart({ title: berg.title, lngLat: X, kanteId: 'st:berg' });
  await settle(2);
  check(S.journey.via?.kanteId === 'st:tal', '15b. start at berg keeps tal via');
  S.searchState.tripStart = null;

  const viaLeft = () => {
    const hash = hist.entries[hist.i].url.split('#')[1];
    const tags = [S.journey.via && 'trip', ...histLayers().filter((e) => e.d?.via || e.d?.shared?.via).map((e) => e.k)];
    if (hash && SJ.readSharedJourney(`#${hash}`)?.via) tags.push('address');
    return tags.filter(Boolean).join(' ');
  };
  const t16 = fresh();
  await planFrom(O, [t16]);
  NAV.followOpened();
  await settle();
  check(viaLeft() === 'trip plan follow address', '16a. via in trip, layers & address');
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
  const dep16 = fresh(null) + 600, rides16 = RIDES((plan([dep16]) as unknown as { journeys: object[] }).journeys[0]);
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

  const to17 = { ...DEST, kanteId: 'st:k' }, sv17 = { title: 'Pin', lngLat: DEST.lngLat, kanteId: 'st:k', stayS: 900 };
  const dep17 = fresh(null) + 600, sh17 = { from: { title: 'Start', lngLat: O }, to: to17, mode: 'dep', at: dep17, rides: '', via: sv17 };
  answer = fromHere(O, [dep17]);
  await choose(sh17.from, to17, SJ.valid(sh17)!);
  check(S.journey.via?.kanteId === 'st:k' && bodies.length >= 2 && !!bodies[0].via?.length && !bodies.at(-1)!.via && said.includes(LEFT), '17a. link via at dest');
  fresh();
  const theirs = fromHere(O, [dep17]), rides17 = RIDES((theirs as unknown as { journeys: object[] }).journeys[0]);
  const sh17b = { from: { title: 'Start', lngLat: O }, to: DEST, mode: 'dep', at: dep17, rides: rides17, via: via(), options: { walkSpeed: 0.9 } };
  refuseVia = (b) => b.options?.walkSpeed === 0.9;
  answer = (b: { options?: { walkSpeed?: number } }) => (b.options?.walkSpeed === 0.9 ? theirs : plan([dep17]));
  await choose(sh17b.from, DEST, SJ.valid(sh17b)!, false, 8);
  refuseVia = false;
  check(!!(S.journey.conn as { viaLeftOut?: boolean } | null)?.viaLeftOut && said.includes(LEFT) && S.journey.via?.title === 'Pin', '17b. sender pace via left out');

  fresh();
  metaKnown = false;
  said.length = 0;
  const b18 = await planFrom(O, [nowSec()], { earlier: 'e1' });
  resetLogs();
  await J.more(S.journey.options!, 'earlier');
  metaKnown = true;
  const hasPlace = !!(b18?.via?.[0] as { place?: object } | undefined)?.place;
  check(stays(b18) === '[900]' && hasPlace && stays(bodies[0]) === '[900]' && !said.some((x) => x.includes('Via stops')), '18. unknown meta still sends via');
}

group('19. during active guidance a live change appears, expires, and is rechecked on tap');
{
  const start = fresh(null);
  prefs.walkKmh = 4.7;
  S.journey.conn = null;
  fix(400, -420);
  await settle();
  const selected = ride('S4', qQ, start - 200, qR, start + 400);
  if (selected.kind.case !== 'ride') throw Error('ride');
  const leg = selected.kind.value;
  leg.to!.seq = 3;
  const exit = { ...leg.to!, seq: 2, quay: quay('hall', at(400, -530), 'Saalsporthalle'), arr: start + 60, dep: start + 90 };
  leg.intermediate = [exit];
  const finalWalk = walkLeg(WalkKind.EGRESS, [R, DEST.lngLat], start + 400, 17);
  answer = create(PlanResponseSchema, { journeys: [{ id: 'original', dep: start - 200, arr: start + 417, legs: [selected, finalWalk] }] });
  const planned = await J.plans(O, DEST);
  if (!planned) throw Error('missing original');
  const original = planned.best;
  S.journey.req++;
  S.journey.list = false;
  S.journey.origin = null;
  S.journey.options = null;
  PILL.renderJourney(original, DEST.title);
  const st = S.journey.steps.find((x) => x.type === 'ride') as unknown as { s: { live: object[] } };
  const live = { trip: { ...leg, liveInfo: { state: LiveState.PREDICTED }, calls: [leg.from, exit, leg.to], path: '', pathAt: [], straightHops: [] }, at: clock, fails: 0 };
  st.s.live[0] = live;
  const track = { i: 0, kmIn: .32, onRoute: true, d: 0, off: false };
  S.tracking.track = track;
  const offer = (line: string) => {
    const left = ride('S4', qQ, start, qR, start + 60);
    if (left.kind.case !== 'ride') throw Error('ride');
    Object.assign(left.kind.value, { from: exit, to: exit, onboard: true });
    const onward = ride(line, qR, start + 200, quay('end', DEST.lngLat, DEST.title), start + 300);
    return create(PlanResponseSchema, { realtime: true, currentArr: start + 417, journeys: [{ id: line, dep: start, arr: start + 300, transfers: 1,
      legs: [left, walkLeg(WalkKind.TRANSFER, [at(400, -530), R], start + 60, 124), onward] }] });
  };
  bodies.length = 0;
  page.body.classList.remove('following');
  answer = offer('5');
  await PILL.checkTransfer(true);
  check(!bodies.length, 'a route opened for inspection makes no proactive requests');
  page.body.classList.add('following');
  track.kmIn = 0;
  await PILL.checkTransfer(true);
  check(!bodies.length, 'waiting to board does not count as riding');
  track.kmIn = .32;
  S.journey.via = { title: 'Kornhausplatz', kanteId: 'st:r', lngLat: R, stayS: 90 };
  refuseVia = true;
  await PILL.checkTransfer(true);
  check(bodies.length === 1 && stays(bodies[0]) === '[90]' && bodies[0].continuation?.[0].afterS === 107,
    'a required stay counts once with the short final walk, and a refusal never retries without the via');
  S.journey.via = null;
  refuseVia = false;
  bodies.length = 0;
  await PILL.checkTransfer(true);
  check(bodies[0]?.continuation?.[0].afterS === 17, 'the final walk counts even when too short to display');
  const note = page.body.children.find((e) => e.className.includes('ride-note'));
  if (!note) throw Error('missing transfer suggestion: ' + JSON.stringify(bodies));
  const [route, summary, go] = note.children[1].children;
  const parts = (cls: string) => route.children.filter((el) => el.className === cls);
  const detail = () => parts('change-detail')[0].children;
  check(parts('badge').length === 2 && parts('change-stop').map((s) => s.children[1].textContent).join('/') === 'Saalsporthalle/Bern, Kornhausplatz',
    'the two badges sit beside the exit and boarding stops in order');
  check(detail()[0].textContent === '70 m' && detail()[1].textContent === '16 s to spare', 'walking distance and remaining margin appear together');
  check(summary.children[1].textContent === '1 min earlier' && go.textContent === 'Update route', 'gain and route action are separate from the stops');
  check(!note.hidden && S.journey.conn === original, 'the live alternative is shown without switching routes');
  await PILL.checkTransfer();
  check(bodies.length === 1, 'unchanged progress causes no extra searches');
  let resolve!: (value: object) => void;
  const pending = new Promise<object>((done) => { resolve = done; });
  answer = () => pending;
  const old = PILL.checkTransfer(true);
  live.at += 1;
  answer = null;
  await PILL.checkTransfer(true);
  resolve(offer('5'));
  await old;
  check(note.hidden, 'a late response cannot restore the offer after a newer failed live check');
  answer = offer('5');
  await PILL.checkTransfer(true);
  page.hidden = true;
  await PILL.checkTransfer();
  check(note.hidden, 'leaving the map withdraws a suggestion');
  page.hidden = false;
  const atStop = (elapsed: number) => {
    clock = (start + elapsed) * 1000;
    live.at = clock;
    fix(400, -530);
    track.kmIn = .43;
    S.tracking.track = track;
  };
  clock += 16000;
  await PILL.checkTransfer();
  check(note.hidden, 'a stale fix cannot trigger another suggestion');
  atStop(20);
  await settle();
  await PILL.checkTransfer();
  check(!note.hidden, 'fresh progress triggers a new check');
  note.children[2].fire('click');
  await PILL.checkTransfer(true);
  check(note.hidden, 'dismissed change stays hidden');
  answer = offer('7');
  await PILL.checkTransfer(true);
  check(!note.hidden, 'a different change is still eligible');
  answer = offer('9');
  go.fire('click');
  await settle();
  check(note.hidden && S.journey.conn === original, 'a changed connection at acceptance leaves guidance intact');
  await PILL.checkTransfer(true);
  go.fire('click');
  await settle();
  check((S.journey.conn as { id?: string } | null)?.id === '9', 'the confirmed transfer is installed');
  S.journey.req++;
  PILL.renderJourney(original, DEST.title);
  atStop(30);
  await settle();
  await PILL.checkTransfer(true);
  atStop(60);
  await settle();
  await PILL.checkTransfer(true);
  check(!note.hidden, 'a stationary rider still sees the earlier suggestion on arrival');
  atStop(76);
  await settle();
  await PILL.checkTransfer(true);
  check(!note.hidden && detail()[1].textContent === '0 s to spare', 'the last feasible instant shows no time to spare');
  clock += 1000;
  await PILL.checkTransfer();
  check(note.hidden, 'one second later it disappears without waiting for a live update');
}

finish('via_plan');
process.exit(process.exitCode || 0);
