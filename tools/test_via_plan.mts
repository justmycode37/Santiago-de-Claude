// Tests for the via as a trip is planned again (src/app/pill.ts startJourney(), src/app/live-line.ts replan(),
// src/app/tracking.ts viaAsk() / viaDone(), src/app/trip-ends.ts setVia(), showDestinationJourney(), chooseTrip()):
// always all of its stay until you say you have been there; too close to an end for the engine (under 10 m, or the
// same station), refused when picked, else planned without it that once and said so. The request the engine gets
// (src/engine-journey.ts plans() builds it, as it is), and the plan's history entry (src/app/journey-nav.ts on the
// layer stack of src/layers.ts, its entries written to a history that keeps a structured clone of each, as a
// browser does, and read back on a reload). GPS comes in as fixes (src/app/location.ts onPosition()) and is followed
// as the page follows it (pill.ts updateProgress()). The modules these import are stubbed, each name as a no-op unless
// a test gives it. Offline; exit code 1 on any failure.
//
//   node --experimental-test-module-mocks tools/test_via_plan.mts
import { mock } from 'node:test';
import fs from 'node:fs';
import { create, type MessageInitShape } from '@bufbuild/protobuf';
import { Mode, QuayNoun, QuayPrecision, WalkKind, WalkStepKind, LiveState, coord, pathOf, type Leg, type Quay } from '../src/kante-api.ts';
import { LegSchema, PlanResponseSchema, QuaySchema, RideLegSchema, WalkSchema } from '../src/gen/kante/v1/engine_pb.js';

let passed = 0, failed = 0;
const check = (ok: boolean, what: string) => { if (ok) passed++; else failed++; console.log(`  ${ok ? 'ok  ' : 'FAIL'}  ${what}`); };
type LngLat = [number, number];

// ---- places: around O, in metres east and north ----
const O: LngLat = [7.4405, 46.9485];
const KX = 111195 * Math.cos(O[1] * Math.PI / 180), KY = 111195;
const at = (e: number, n: number): LngLat => [O[0] + e / KX, O[1] + n / KY];

// ---- the page: elements enough for the modules' own use of them ----
class FEl {
  id = ''; className = ''; textContent = ''; innerHTML = ''; title = ''; hidden = false; translate = true; type = ''; value = ''; placeholder = '';
  offsetHeight = 0; style = { setProperty: () => {}, removeProperty: () => {} } as Record<string, unknown>; dataset: Record<string, string> = {};
  children: FEl[] = []; parent: FEl | null = null;
  private on = new Map<string, ((e?: unknown) => void)[]>();
  private cls = new Set<string>();
  classList = { add: (...c: string[]) => c.forEach((x) => this.cls.add(x)), remove: (...c: string[]) => c.forEach((x) => this.cls.delete(x)),
    contains: (c: string) => this.cls.has(c), toggle: (c: string, f?: boolean) => { const v = f ?? !this.cls.has(c); if (v) this.cls.add(c); else this.cls.delete(c); return v; } };
  setAttribute() {} removeAttribute() {} getAttribute() { return null; }
  addEventListener(k: string, f: (e?: unknown) => void) { this.on.set(k, [...(this.on.get(k) || []), f]); }
  fire(k: string) { for (const f of this.on.get(k) || []) f({}); }
  append(...k: (FEl | string)[]) { for (const c of k) if (typeof c !== 'string') { c.parent = this; this.children.push(c); } }
  appendChild(c: FEl) { this.append(c); return c; }
  replaceChildren(...k: (FEl | string)[]) { this.children = []; this.append(...k); }
  remove() {} focus() {} blur() {} contains(c: unknown): boolean { return c === this || this.children.some((x) => x.contains(c)); }
  querySelector() { return new FEl(); } querySelectorAll() { return []; } closest() { return new FEl(); }
  add() {} selectedIndex = 0; options: FEl[] = [];
  getBoundingClientRect() { return { top: 0, left: 0, width: 0, height: 0, bottom: 0, right: 0 }; }
  buttons() { return this.children.filter((c) => c.className === 'toast-act'); }
}
const byId = new Map<string, FEl>();
const page = { body: new FEl(), hidden: false, activeElement: null as FEl | null, addEventListener: () => {},
  getElementById: (id: string) => byId.get(id) || (byId.set(id, Object.assign(new FEl(), { id })), byId.get(id)!),
  createElement: () => new FEl(), createElementNS: () => new FEl(), createTextNode: (t: string) => Object.assign(new FEl(), { textContent: t }) };
/** The browser's history: one tab's entries, each state kept as a structured clone (as a browser keeps it). */
const hist = {
  entries: [{ state: null as unknown, url: '/' }], i: 0,
  get state() { return structuredClone(this.entries[this.i].state); },
  pushState(s: unknown, _t: string, url: string) { this.entries.splice(this.i + 1); this.entries.push({ state: structuredClone(s), url }); this.i++; },
  replaceState(s: unknown, _t: string, url: string) { this.entries[this.i] = { state: structuredClone(s), url }; },
  go() {},
};
const listeners = new Map<string, ((e: unknown) => void)[]>();
class Observer { observe() {} }
let inFrame = false; // (a frame asked for within one, as an animation does for its next: not run)
Object.assign(globalThis, { document: page, window: globalThis, history: hist, location: { pathname: '/', search: '', href: 'https://app.test/' },
  addEventListener: (k: string, f: (e: unknown) => void) => listeners.set(k, [...(listeners.get(k) || []), f]),
  requestAnimationFrame: (f: () => void) => { if (!inFrame) { inFrame = true; try { f(); } finally { inFrame = false; } } return 0; }, MutationObserver: Observer, HTMLElement: FEl, Element: FEl, Node: FEl, innerWidth: 400, innerHeight: 800 });

// ---- what the modules tested import, stubbed ----
// A no-op that answers anything: read, it gives itself back; called, nothing ('' as text)
const any: unknown = new Proxy(function () {}, {
  get: (_t, k) => (k === Symbol.toPrimitive ? () => '' : k === 'then' ? undefined : any),
  apply: () => undefined, construct: () => any as object, set: () => true,
});
const SRC = new URL('../src/', import.meta.url), APP = new URL('app/', SRC);
const REAL = new Set(['app/pill.ts', 'app/tracking.ts', 'app/journey-steps.ts', 'app/live-line.ts', 'app/journey-nav.ts', 'app/trip-ends.ts', 'app/location.ts',
  'app/state.ts', 'layers.ts', 'layer-rule.ts', 'engine-journey.ts', 'shared-journey.ts', 'kante-api.ts', 'polyline.ts', 'geo.ts', 'swiss-time.ts',
  'gps-filter.ts', 'toast.ts', 'announce.ts', 'line-colors.ts', 'line-color-data.ts', 'app/journey-actions.ts'].map((f) => new URL(f, SRC).href));
const nothing = () => {};
let clock = Math.floor(Date.now() / 60000) * 60000;
Date.now = () => clock;
/** The engine's answers, as each test sets them, and every request it got. */
let answer: object | ((b: never) => object) | null = null;
/** The engine takes any via (or one in the requests it says) for an end of the journey (a test's own case), beside its
 *  own rule (atEnd()). */
/** How often the sheet was drawn again (sheet-content.ts renderSheet()). */
let renders = 0;
/** Whether the engine's meta (its features) has answered. */
let metaKnown = true;
let refuseVia: boolean | ((b: { options?: { walkSpeed?: number; maxWalkMin?: number } }) => boolean) = false;
/** Where the engine has a station, by its id (its own point: the app may have another for it, a stop board's). */
const STATIONS = new Map<string, [number, number]>();
type C = { latE7: number; lonE7: number };
type End = { id?: string; pos?: C };
/** The engine's rule (kante plan.rs): a via station that is an end's station, or a via place under 10 m of an end (a
 *  station end at the station's own point); the start, unless on board. */
function atEnd(b: { via?: { place?: End; station?: string }[]; to?: End; start?: { case?: string; value?: End } }) {
  const v = b.via?.[0];
  if (!v) return false;
  const ll = (p: End): [number, number] | null => (p.id && STATIONS.get(p.id)) || (p.pos ? [p.pos.lonE7 / 1e7, p.pos.latE7 / 1e7] : null);
  const st = (p: End) => (p.id?.startsWith('st:') ? p.id : undefined);
  const vs = v.place ? st(v.place) : v.station, vll = v.place ? ll(v.place) : null;
  const ends = [b.to, b.start?.case === 'from' ? b.start.value : undefined].filter((e): e is End => !!e);
  return ends.some((e) => (vs ? st(e) === vs : !!vll && !!ll(e) && Math.hypot((vll[0] - ll(e)![0]) * KX, (vll[1] - ll(e)![1]) * KY) < 10));
}
const bodies: { via?: { place?: object; station?: string; stayS: number }[]; time?: number; arriveBy?: boolean; page?: string }[] = [];
const prefs = { walkKmh: 4.68, stepFree: false, fewerStairs: false, noEscalators: false, wheelchair: false, extraChangeMin: 0, maxWalkMin: 20, lessOutside: false };
/** Each journey the sheet was asked to show (pill.ts renderJourney() is real: what it draws is not). */
const given: Record<string, Record<string, unknown>> = {
  '../engine.ts': { KANTE: { base: 'https://engine.test', ok: () => metaKnown, ready: async () => null, has: (f: string) => metaKnown && (f === 'via' || f === 'via_place'),
    plan: async (b: (typeof bodies)[number]) => {
      bodies.push(structuredClone(b));
      // (the engine's refusal of a via at an end, where it places that end: kante plan.rs)
      if ((b.via?.length && (typeof refuseVia === 'function' ? refuseVia(b as never) : refuseVia)) || atEnd(b as never)) {
        throw Object.assign(new Error('engine: a via station or place is an end of the journey'), { reason: 'refused', code: 3 });
      }
      return typeof answer === 'function' ? answer(b as never) : answer;
    }, failure: (e: { reason?: string } | null) => e?.reason ?? null, available: () => true,
    trip: async () => null, uicOf: () => null, walk: () => Promise.reject(new Error('down')) } },
  // ("Less outside": the journey shown first as planned, none kept outside longer than another)
  '../outside.ts': { loadShelter: async () => null, outside: () => ({ cost: 0 }), pickLessOutside: (_l: unknown, best: unknown) => best },
  '../settings.ts': { SETTINGS: { prefs: () => prefs, transportations: () => [], journey: () => ({}) } },
  '../live.ts': { KANTE_LIVE: { liveInfoOf: () => null, advance: () => null, rideKm: () => null, runOrWait: () => ({ text: '', level: 'ok' }), journeyLike: () => ({ name: '' }),
    liveText: () => ({ text: '' }), depMeasured: () => false } },
  'map.ts': { map: { getCenter: () => ({ toArray: () => O }), getZoom: () => 15, flyTo: nothing, jumpTo: nothing, on: nothing, isZooming: () => false,
    easeTo: nothing, fitBounds: nothing, getBounds: () => ({ contains: () => true }) }, openedOnFallback: false, CH_BOUNDS: [[5.9, 45.8], [10.5, 47.9]],
    LAST_LOCATION_KEY: { set: nothing }, dropPadding: nothing },
  'sheet.ts': { sheetDetent: 'mid', MODE_NAME: {}, openDirs: new Set(), openStops: new Set(), openWays: new Set(), overSearch: () => false },
  'sheet-content.ts': { renderSheet: () => { renders++; }, optionCount: () => 1, connStart: (c: { t0: number }) => c.t0, connEnd: (c: { t1: number }) => c.t1 },
  'routing.ts': { endJourney: () => { S.journey.dest = undefined; S.journey.via = null; S.searchState.tripStart = null; } }, // (as routing.ts's does)
  'live-engine.ts': { rideTrip: () => null },
  'live-vehicles.ts': { vehShowsTrip: () => false, levelShort: String, platformOf: () => '–', platformWord: () => 'Platform', splitPlatform: () => ({}) },
  'vehicle-follow.ts': { followsRide: () => false, vehicleFollowing: () => false },
  'platforms.ts': { engineFailure: () => null, platformKey: () => '' },
  'search.ts': { inputs: { from: new FEl(), to: new FEl(), via: new FEl() }, toks: { via: new FEl(), from: new FEl(), to: new FEl() }, clears: { via: new FEl(), from: new FEl(), to: new FEl() },
    destMarker: { setLngLat: () => ({ addTo: nothing }), remove: nothing, _map: null }, startMarker: { setLngLat: () => ({ addTo: nothing }), remove: nothing },
    viaMarker: { setLngLat: () => ({ addTo: nothing }), remove: nothing }, FIELDS: [], list: new FEl(), wrap: new FEl(), form: new FEl() },
  '../extensions/slots.ts': { SLOTS: { render: nothing, forget: nothing, on: nothing } },
  'heading.ts': { walkCourse: () => null },
  '../now.ts': { nowMs: () => Date.now(), toNow: (t: number) => t, engineNow: () => Date.now() / 1000 },
};
const [major, minor] = process.versions.node.split('.').map(Number);
const hasExports = major > 25 || (major === 25 && minor >= 9) || (major === 24 && minor >= 15);
const fake = (href: string, exports: Record<string, unknown>) => mock.module(href, (hasExports ? { exports } : { namedExports: exports }) as Parameters<typeof mock.module>[1]);
// The names each real module imports from the others
const wanted = new Map<string, Set<string>>();
for (const href of REAL) {
  const src = fs.readFileSync(new URL(href), 'utf8');
  for (const m of src.matchAll(/^import\s+(type\s+)?\{([^}]*)\}\s+from\s+'(\.[^']+\.ts)'/gm)) {
    if (m[1]) continue;
    const to = new URL(m[3], href).href;
    if (REAL.has(to)) continue;
    const names = m[2].split(',').map((n) => n.trim()).filter((n) => n && !n.startsWith('type ')).map((n) => n.split(/\s+as\s+/)[0]);
    wanted.set(to, new Set([...(wanted.get(to) || []), ...names]));
  }
}
for (const [href, names] of wanted) {
  const own = Object.entries(given).find(([f]) => new URL(f, APP).href === href)?.[1] || {};
  fake(href, Object.fromEntries([...names].map((n) => [n, n in own ? own[n] : any])));
}
class Marker { _map: object | null = null; setLngLat() { return this; } addTo() { this._map = {}; return this; } remove() { this._map = null; return this; } getElement() { return new FEl(); }
  setRotation() { return this; } setOpacity() { return this; } }
class LngLatBounds { extend() { return this; } }
mock.module('maplibre-gl', (hasExports ? { exports: { Marker, LngLatBounds } } : { namedExports: { Marker, LngLatBounds } }) as Parameters<typeof mock.module>[1]);

// ---- the modules tested ----
const load = (file: string) => import(new URL(file, SRC).href);
type Via = { title: string; lngLat: LngLat; stayS: number; kanteId?: string };
type Query = { mode: string; date: string; time: string; at?: number };
const S: { journey: { dest?: { title: string; lngLat: LngLat }; via: Via | null; steps: { type: string; got?: { at: number; ll: LngLat }; t1?: number | null }[];
  conn: object | null; list: boolean; req: number; query: Query; origin: { ll: LngLat; label: string } | null; options: { earlier: boolean } | null };
  tracking: { track: object | null; geoVersion: number; autoStep: number; userPickedAt: number; viaAsk: number }; searchState: { tripStart: { title: string; lngLat: LngLat; kanteId?: string } | null } } = await load('app/state.ts');
const LAYERS: { start(r?: null): void } = (await load('layers.ts')).LAYERS;
const PILL: { startJourney(r: object, keepQuery?: boolean, origin?: object): Promise<void>; updateProgress(): void } = await load('app/pill.ts');
const LL: { replan(): void } = await load('app/live-line.ts');
const NAV: { followOpened(): void } = await load('app/journey-nav.ts');
const TR: { trackJourney(): void; viaDone(onBoard?: boolean): boolean } = await load('app/tracking.ts');
const LEFT = 'Pin is too close to the start or destination to route through it. Planned without it this time.';
const TE: { setVia(v: Via | null, plan?: boolean): true; dropVia(plan?: boolean): void; showDestinationJourney(r: object): boolean; setStart(r: object | null): boolean } = await load('app/trip-ends.ts');
const LOC: { onPosition(pos: { coords: { longitude: number; latitude: number; accuracy: number }; timestamp: number }): void } = await load('app/location.ts');
const J: { plans(from: LngLat, dest: object, query?: object | null, want?: object, via?: object): Promise<{ best: object } | null>; more(o: object, dir: string): Promise<boolean>} = (await load('engine-journey.ts')).KanteJourney;
const RIDES: (j: object) => string = (await load('engine-journey.ts')).ridesOf;
const LEFT_OUT: (o: unknown) => boolean = (await load('engine-journey.ts')).viaLeftOut;
const JS: { buildSteps(conn: object, title: string): typeof S.journey.steps } = await load('app/journey-steps.ts');
const SJ: { valid(s: object): { via?: Via } | null } = await load('shared-journey.ts');
const settle = () => new Promise((r) => setImmediate(r));
LAYERS.start(null);
await settle();
/** What each toast said (its words and names as one line). */
const said: string[] = [];
{
  const t = page.getElementById('toast'), put = t.replaceChildren.bind(t);
  t.replaceChildren = (...k: (FEl | string)[]) => { said.push(k.map((x) => (typeof x === 'string' ? x : x.textContent)).join('')); put(...k); };
}

// ---- a journey through a via place: the walk to it, the walk on from it to the stop Q, the bus from Q ----
const quay = (id: string, p: LngLat, name: string): Quay => create(QuaySchema, { id, sloid: id, stationId: `st:${id}`, stationName: name, label: '', noun: QuayNoun.STOP,
  pos: coord(p), precision: QuayPrecision.STATION, level: 0, modes: [Mode.BUS] });
const lengthM = (g: LngLat[]) => g.slice(1).reduce((m, p, k) => m + Math.hypot((p[0] - g[k][0]) * KX, (p[1] - g[k][1]) * KY), 0);
const walkLeg = (kind: WalkKind, g: LngLat[], dep: number, durationS: number, q?: Quay): Leg => create(LegSchema, { kind: { case: 'walk', value: create(WalkSchema, {
  kind, from: { name: 'A', pos: coord(g[0]) }, to: { name: q ? q.stationName : 'B', pos: coord(g[g.length - 1]), quay: q }, dep, arr: dep + durationS, durationS,
  distanceM: Math.round(lengthM(g)), stairsUp: 0, stairsDown: 0, lifts: 0, escalators: 0, stepFree: true, approximate: false, geometry: pathOf(g),
  levels: g.map(() => ({ level: 0 })), steps: [{ kind: WalkStepKind.DEPART, text: 'Head east', distM: 50, durS: 40, from: 0, to: g.length - 1 }] }) } });
const ride = (id: string, a: Quay, dep: number, b: Quay, arr: number): Leg => create(LegSchema, { kind: { case: 'ride', value: create(RideLegSchema, {
  tripId: id, serviceDate: '2026-11-24', line: { name: id, category: 'B', mode: Mode.BUS, operator: 'BERNMOBIL' }, headsign: 'x',
  from: { seq: 1, quay: a, dep, aimedDep: dep, live: true }, intermediate: [], to: { seq: 2, quay: b, arr, aimedArr: arr, live: true },
  geometry: '', live: LiveState.PREDICTED }) } });
const V = at(200, 0), Q = at(400, -100), R = at(400, -600), DEST = { title: 'Kornhausplatz', lngLat: at(400, -620) };
const qQ = quay('q', Q, 'Bern, Zytglogge'), qR = quay('r', R, 'Bern, Kornhausplatz');
/** The engine's answer: journeys leaving at each `deps` (unix s), through the via (its walks: the walk there along
 *  `toG`, as long as it is at 1.3 m/s) or from it (`from`: no walk to it). */
const STRAIGHT = [O, at(100, 0), V];
function plan(deps: number[], from = false, toG = STRAIGHT, more: { earlier?: string } = {}) {
  return create(PlanResponseSchema, { ...more, journeys: deps.map((d, k) => {
    const toS = Math.round(lengthM(toG) / 1.3), onS = 154, onDep = d + (from ? 0 : toS + 900), busDep = onDep + onS + 60;
    const legs = [...(from ? [] : [walkLeg(WalkKind.TO_VIA, toG, d, toS)]), walkLeg(WalkKind.FROM_VIA, [V, at(400, 0), Q], onDep, onS, qQ),
      ride(`10-${k}`, qQ, busDep, qR, busDep + 300)];
    return { id: `j${d}`, dep: d, arr: busDep + 300, durationS: busDep + 300 - d, transfers: 0, walkS: 300, walkM: 400, legs };
  }) } as MessageInitShape<typeof PlanResponseSchema>);
}
const via = (): Via => ({ title: 'Pin', lngLat: V, stayS: 900 });
/** The engine's answer to a request without the via, from `from` (beside it): a walk to the stop Q, the bus from Q. */
function fromHere(from: LngLat, deps: number[]) {
  const g = [from, at(400, 0), Q], gS = Math.round(lengthM(g) / 1.3);
  return create(PlanResponseSchema, { journeys: deps.map((d) => ({ id: `p${d}`, dep: d, arr: d + gS + 360, durationS: gS + 360, transfers: 0, walkS: gS,
    walkM: 300, legs: [walkLeg(WalkKind.ACCESS, g, d, gS, qQ), ride('11-0', qQ, d + gS + 60, qR, d + gS + 360)] })) } as MessageInitShape<typeof PlanResponseSchema>);
}
/** A fix at e, n (m), now. */
const fix = (e: number, n: number) => LOC.onPosition({ coords: { longitude: at(e, n)[0], latitude: at(e, n)[1], accuracy: 10 }, timestamp: clock });
/** The trip planned as the page plans it (startJourney()), from `from`: the request the engine got, and what is on show. */
async function planFrom(from: LngLat, deps: number[], opts: { keepQuery?: boolean; fromVia?: boolean; toG?: LngLat[]; earlier?: string; without?: boolean } = {}) {
  S.journey.origin = { ll: from, label: 'Map centre' };
  answer = opts.without ? fromHere(from, deps) : plan(deps, opts.fromVia, opts.toG, opts.earlier ? { earlier: opts.earlier } : {});
  bodies.length = 0;
  await PILL.startJourney(S.journey.dest!, opts.keepQuery ?? true, S.journey.origin);
  await settle();
  return bodies.at(-1);
}
/** The plan's entry (or another, `k`) as the history keeps it (what a reload opens again). */
const entryVia = (k = 'plan') => {
  const layers = (hist.state as { layers?: { layers: { k: string; d?: { via?: Via } }[] } } | null)?.layers?.layers || [];
  return layers.find((e) => e.k === k)?.d?.via;
};
const NOW0 = Math.floor(clock / 1000) + 3600;

console.log('1. GPS gone 2 min, last 20 m across a wall from the via place, 104 m of the way round still to walk: the via asked for, all of its stay');
{
  clock = NOW0 * 1000;
  S.journey.dest = DEST;
  S.journey.via = via();
  S.journey.query = { mode: 'dep', date: '', time: '' };
  // the walk there goes round a block: by where GPS has you 20 m from the place (across a wall), early on it
  const ROUND = [O, at(180, 30), at(180, 120), at(300, 120), at(300, 0), V];
  await planFrom(O, [NOW0], { toG: ROUND });
  check(S.journey.steps.length > 0 && !!S.journey.conn, `planned through it (${S.journey.steps.map((s) => s.type).join(' ')})`);
  // (its way as routed: refineJourney(), stubbed, would draw it so)
  (S.journey.steps[0] as unknown as { lines: LngLat[][] }).lines = [ROUND];
  S.tracking.geoVersion++;
  // a fix 20 m across from the place, past the walk's time there (by the timetable you are there)
  clock = (NOW0 + Math.round(lengthM(ROUND) / 1.3) + 60) * 1000;
  fix(180, 20);
  await settle();
  fix(181, 20);
  await settle();
  check(!S.journey.steps[0].got, `GPS short of the walk there's end: not there (${JSON.stringify(S.journey.steps[0].got)})`);
  clock += 120000; // (no fix since: GPS gone)
  bodies.length = 0;
  LL.replan();
  await settle(); await settle();
  const b = bodies.at(-1);
  check(!!b?.via?.length && b.via[0].stayS === 900, `the request goes through it, all 900 s of its stay (${JSON.stringify(b?.via)})`);
}

/** Walks the walk there along y = 0 from e0 to the place (fixes every 5 s at 1.3 m/s from `t0`, unix s), then `on` m
 *  along the walk on from it (east). */
async function walkThere(t0: number, e0 = 0, on = 0) {
  let t = t0;
  for (let e = e0; e <= 200; e += 6.5) { clock = (t = t0 + (e - e0) / 1.3) * 1000; fix(Math.min(e, 200), 0); await settle(); }
  for (let k = 4; k <= on; k += 6.5) { clock = (t += 5) * 1000; fix(200 + k, 0); await settle(); }
  return t;
}
/** Back, then Forward: the plan opened again from its entry as the history keeps it (a reload opens it so too). */
async function backAndForth() {
  const pop = () => { for (const f of listeners.get('popstate') || []) f({ state: hist.state }); };
  hist.i--; pop(); await settle();
  hist.i++; pop(); await settle(); await settle(); await settle();
}
/** A fresh trip through the via, its time an hour on: a clean slate. */
function fresh(v = via()) {
  clock = (Math.floor(clock / 1000 / 3600) + 2) * 3600000;
  S.journey.dest = DEST;
  S.journey.via = v;
  S.journey.query = { mode: 'dep', date: '', time: '' };
  S.tracking.track = null;
  S.searchState.tripStart = null;
  return Math.floor(clock / 1000);
}
const toast = page.getElementById('toast'), shown = () => toast.classList.contains('show');
const button = (label: string) => toast.buttons().find((b) => b.textContent === label);
/** The via as a request asked for it: all of its stay (900 s), or none. */
const stays = (b: (typeof bodies)[number] | undefined) => JSON.stringify(b?.via?.map((x) => x.stayS) ?? null);
const replan = async () => { bodies.length = 0; LL.replan(); await settle(); await settle(); };

console.log('2. got to the via place by GPS, reloaded 5 min on, Earlier and Later: through it, all of its stay (no stay counted down)');
{
  const t0 = fresh();
  await planFrom(O, [t0], { earlier: 'e1' });
  check(entryVia()?.title === 'Pin' && entryVia()?.stayS === 900 && Object.keys(entryVia()!).sort().join() === 'lngLat,stayS,title',
    `the plan's entry has the via as picked, nothing more (${JSON.stringify(entryVia())})`);
  const t = await walkThere(t0, 0, 30);
  check(Object.keys(S.journey.via!).sort().join() === 'lngLat,stayS,title', 'GPS had you there: nothing kept with the via');
  // 5 min on, Back and Forward (as a reload): planned again from the entry, all of its stay
  clock = (t + 300) * 1000;
  bodies.length = 0;
  answer = plan([Math.floor(clock / 1000)], false, STRAIGHT, { earlier: 'e2' });
  await backAndForth();
  check(stays(bodies.at(-1)) === '[900]', `reloaded 5 min into the stay: through it, all 900 s (${stays(bodies.at(-1))})`);
  // Earlier (the engine's page before): the same via, all of its stay
  const o = S.journey.options as unknown as object;
  bodies.length = 0;
  const more = await J.more(o, 'earlier');
  check(more && bodies.length === 1 && bodies[0].page === 'e2' && stays(bodies[0]) === '[900]', `Earlier: through it, all 900 s (${stays(bodies[0])}, page ${bodies[0]?.page})`);
}

console.log('3. planned from 3 m of the via place: the engine takes it for the start; asked again without it, said so, the via kept; Replan there the same');
{
  const t0 = fresh();
  said.length = 0;
  await planFrom(at(203, 0), [t0, t0 + 600], { without: true });
  const b = bodies.at(-1);
  check(bodies.length === 2 && stays(bodies[0]) === '[900]' && !!b && !b.via && said.includes(LEFT) && S.journey.via?.title === 'Pin' && S.journey.via.stayS === 900
    && entryVia()?.stayS === 900, `from 3 m of it: asked through it, refused; without it, said why (${said.at(-1)}); the via kept, all of its stay, in the entry too`);
  check(b?.time === undefined || b.time <= t0, `…leaving when asked, no earliest departure made up (${b?.time != null ? b.time - t0 : 'now'})`);
  // Replan there 5 min on (GPS 3 m from it): not done with it (not asked); the same
  clock += 300000;
  fix(203, 0);
  await settle();
  answer = fromHere(at(203, 0), [Math.floor(clock / 1000)]);
  said.length = 0;
  await replan();
  check(toast.buttons().length === 0 && bodies.length === 2 && stays(bodies[0]) === '[900]' && !bodies[1].via && said.includes(LEFT) && S.journey.via?.stayS === 900,
    `Replan 3 m from it: not asked; through it, refused, without it this once, said (${said.at(-1)}); the via kept`);
  // 20 m on (outside the engine's limit, not yet 100 m away): through it, all of its stay
  for (let e = 206; e <= 223; e += 3) { clock += 3000; fix(e, 0); await settle(); }
  answer = plan([Math.floor(clock / 1000)]);
  await replan();
  check(toast.buttons().length === 0 && bodies.length === 1 && stays(bodies[0]) === '[900]', `Replan 20 m from it: not asked, through it, all 900 s (${stays(bodies.at(-1))})`);
}

console.log('4. another destination picked after getting there: through the via again, all of its stay');
{
  const t0 = fresh();
  await planFrom(O, [t0]);
  await walkThere(t0, 0, 30);
  answer = plan([Math.floor(clock / 1000)]);
  bodies.length = 0;
  TE.showDestinationJourney({ title: 'Elsewhere', lngLat: at(-500, -800) });
  await settle(); await settle();
  check(stays(bodies.at(-1)) === '[900]', `another destination: all 900 s asked (${stays(bodies.at(-1))})`);
}

console.log('5. "Have you been to …?" (done with it by GPS): one question at a time, kept while you are at it; Yes drops it, No and no answer keep it, all of its stay');
{
  // the toast's timers, run by the test
  type Timer = { at: number; f: () => void; dead: boolean };
  let timers: Timer[] = [], tnow = 0;
  const real = { set: globalThis.setTimeout, clear: globalThis.clearTimeout };
  Object.assign(globalThis, { setTimeout: (f: () => void, ms = 0) => { const t = { at: tnow + ms, f, dead: false }; timers.push(t); return t; },
    clearTimeout: (t?: Timer) => { if (t) t.dead = true; } });
  const advance = (ms: number) => { tnow += ms; for (const t of timers.filter((x) => !x.dead && x.at <= tnow)) { t.dead = true; t.f(); } };
  // got there by GPS, its stay over, 120 m along the walk on: Replan asks
  const ready = async () => {
    const t0 = fresh();
    await planFrom(O, [t0]);
    clock = t0 * 1000;
    await walkThere(t0 + 900, 0, 0);
    await walkThere(Math.floor(clock / 1000) + 900, 200, 120);
    answer = plan([Math.floor(clock / 1000)]);
    bodies.length = 0;
    timers = [];
  };
  const ask = async () => { LL.replan(); await settle(); };
  await ready();
  await ask();
  check(shown() && toast.buttons().length === 2 && bodies.length === 0, `asked, nothing planned yet (${toast.buttons().map((b) => b.textContent).join(', ')})`);
  button('Yes')!.fire('focus');
  advance(12000);
  await settle();
  check(shown() && bodies.length === 0, 'Yes has the focus: the question stays, 12 s on, not taken for "No"');
  button('Yes')!.fire('click');
  await settle(); await settle();
  check(S.journey.via === null && bodies.length === 1 && !bodies[0].via, `…Yes, then: without it (${JSON.stringify(bodies[0]?.via)})`);
  // No: through it, all of its stay
  await ready();
  await ask();
  button('No')!.fire('click');
  await settle(); await settle();
  check(S.journey.via?.title === 'Pin' && bodies.length === 1 && stays(bodies[0]) === '[900]', `No: the via kept, through it, all 900 s (${stays(bodies[0])})`);
  // asked twice (Replan again 5 s on): the first one's time running out answers neither
  await ready();
  await ask();
  advance(5000);
  await ask();
  advance(6000);
  await settle();
  check(shown() && bodies.length === 0, 'asked again 5 s on: 11 s after the first, nothing taken for an answer');
  button('Yes')!.fire('click');
  await settle(); await settle();
  check(S.journey.via === null && bodies.length === 1, '…Yes to the second: without it');
  // the pointer over it: it stays; once it leaves, the question goes unanswered: kept, planned through it
  await ready();
  await ask();
  toast.fire('pointerenter');
  advance(12000);
  await settle();
  check(shown() && bodies.length === 0, 'the pointer over it: it stays, 12 s on');
  toast.fire('pointerleave');
  advance(3100);
  await settle(); await settle();
  check(!shown() && S.journey.via?.title === 'Pin' && bodies.length === 1 && stays(bodies[0]) === '[900]',
    `…left: gone unanswered, the via kept as it was: through it, all 900 s (${stays(bodies[0])})`);
  // its stay long over by then, unanswered (timed out): all of it all the same
  await ready();
  for (let k = 0; k < 15; k++) { clock += 60000; fix(325, 0); await settle(); }
  bodies.length = 0;
  await ask();
  check(shown(), 'its stay over, 125 m on: asked');
  advance(10100);
  await settle(); await settle();
  check(!shown() && bodies.length === 1 && stays(bodies[0]) === '[900]', `…timed out: the via kept, all 900 s (${stays(bodies[0])})`);
  // back to the list meanwhile: the answer plans nothing over it
  await ready();
  await ask();
  S.journey.list = true;
  button('No')!.fire('click');
  await settle(); await settle();
  check(bodies.length === 0, 'the list shown again meanwhile: "No" plans nothing over it');
  S.journey.list = false;
  // the list shown (sheet-content.ts showOptions(): tracking.viaAsk bumped), then back to the same connection: the
  // question asked before answers nothing
  await ready();
  await ask();
  S.journey.list = true;
  S.tracking.viaAsk++;
  S.journey.list = false;
  button('Yes')!.fire('click');
  await settle(); await settle();
  check(bodies.length === 0 && S.journey.via?.title === 'Pin', 'the list, then the same connection again: "Yes" from before plans nothing, the via kept');
  // a button's focus gone while the pointer is still over it: it stays
  await ready();
  await ask();
  toast.fire('pointerenter');
  button('Yes')!.fire('focus');
  button('Yes')!.fire('blur');
  advance(5000);
  await settle();
  check(shown() && bodies.length === 0, 'the focus gone, the pointer still over it: it stays, 5 s on');
  toast.fire('pointerleave');
  advance(3100);
  await settle(); await settle();
  check(!shown(), '…the pointer gone: it goes');
  Object.assign(globalThis, { setTimeout: real.set, clearTimeout: real.clear });
}

console.log('6. a link\'s or a saved journey\'s via, opened again: kept, all of its stay; at its start (too close for the engine), without it that once, said so');
{
  const t0 = fresh(null as unknown as Via);
  const TEx: { chooseTrip(from: object, to: object, shared?: object, saved?: boolean): boolean } = TE as never;
  // a link that starts at its own via (as one planned from there is shared)
  const dep = t0 + 600, shared = { from: { title: 'Start', lngLat: V }, to: DEST, mode: 'dep', at: dep, rides: '', via: via() };
  answer = fromHere(V, [dep]);
  bodies.length = 0; said.length = 0;
  TEx.chooseTrip(shared.from, DEST, shared);
  await settle(); await settle(); await settle();
  const b = bodies.at(-1);
  check(S.journey.via?.title === 'Pin' && S.journey.via.stayS === 900 && !!b && !b.via && b.time === dep && said.includes(LEFT),
    `at the pin: the via kept, all of its stay, planned without it this once at the link's time (${b ? b.time! - t0 : '-'} s), said why`);
  bodies.length = 0;
  await backAndForth();
  const b2 = bodies.at(-1);
  check(S.journey.via?.title === 'Pin' && !!b2 && !b2.via && b2.time === dep, `…opened again (a reload): the same (${b2 ? b2.time! - t0 : '-'} s)`);
  answer = fromHere(V, [t0 + 1200]);
  TE.setVia({ ...S.journey.via!, stayS: 1200 });
  await settle(); await settle();
  check(S.journey.via?.stayS === 1200, '…the via kept, its new stay');
  // a start 20 m off it (across a fence): through it, all of its stay, reloaded too; saved on this device the same
  for (const saved of [false, true]) {
    fresh(null as unknown as Via);
    const sh = { from: { title: 'Start', lngLat: at(220, 0) }, to: DEST, mode: 'dep', at: Math.floor(clock / 1000) + 600, rides: '', via: via() };
    const valid = SJ.valid(sh);
    answer = plan([sh.at]);
    bodies.length = 0;
    TEx.chooseTrip(sh.from, DEST, valid!, saved);
    await settle(); await settle(); await settle();
    check(S.journey.via?.title === 'Pin' && stays(bodies.at(-1)) === '[900]', `${saved ? 'saved' : 'a link'}, a start 20 m off it: through it, all 900 s (${stays(bodies.at(-1))})`);
    bodies.length = 0;
    await backAndForth();
    check(S.journey.via?.title === 'Pin' && stays(bodies.at(-1)) === '[900]', `…reloaded: the same (${stays(bodies.at(-1))})`);
  }
  S.searchState.tripStart = null;
}

console.log('7. planned from the via place (the engine leaving it out), then gone from it: not asked (only GPS says done with it), through it again; a start picked at it');
{
  const t0 = fresh();
  // (the engine plans from there as from anywhere: a walk to the stop, no via in it)
  S.journey.origin = { ll: at(203, 0), label: 'Map centre' };
  answer = fromHere(at(203, 0), [t0 + 900]);
  await PILL.startJourney(S.journey.dest!, true, S.journey.origin);
  await settle();
  // 200 m on, and round the corner
  let t = t0 + 900;
  for (let e = 203; e <= 400; e += 6.5) { clock = (t += 5) * 1000; fix(e, 0); await settle(); }
  for (let n = 0; n >= -60; n -= 6.5) { clock = (t += 5) * 1000; fix(400, n); await settle(); }
  answer = plan([Math.floor(clock / 1000)]);
  await replan();
  check(!button('Yes') && stays(bodies.at(-1)) === '[900]' && S.journey.via?.stayS === 900,
    `200 m on from it: Replan not asked (planned without it says nothing of having been there), through it, all 900 s (${stays(bodies.at(-1))})`);
  // the destination the via (the engine leaving it out), GPS at the start: not asked either
  fresh({ title: 'Pin', lngLat: DEST.lngLat, stayS: 900 });
  said.length = 0;
  const here = at(400, -60);
  await planFrom(here, [Math.floor(clock / 1000)], { without: true });
  check(said.includes(LEFT) && !stays(bodies.at(-1)).includes('900'), `a via at the destination: planned without it, said (${stays(bodies.at(-1))})`);
  answer = fromHere(here, [Math.floor(clock / 1000)]);
  await replan();
  check(!button('Yes') && bodies.length > 0, `…GPS at the start, Replan: not asked whether you have been there (${said.at(-1)})`);
  // a start picked at the via place: the via stays
  fresh();
  answer = plan([Math.floor(clock / 1000)], true);
  TE.setStart({ title: 'There', lngLat: at(215, 0) });
  await settle(); await settle();
  check(S.journey.via?.title === 'Pin', 'a start picked 15 m from the via: the via kept');
  S.searchState.tripStart = null;
}

console.log('8. walked past it on a street beside it (GPS accurate, 40 m off it): asked, No: all of its stay');
{
  const t0 = fresh();
  await planFrom(O, [t0]);
  let t = t0;
  for (let e = 0; e <= 380; e += 6.5) { clock = (t += 5) * 1000; fix(e, e < 150 ? 0 : 40); await settle(); }
  answer = plan([Math.floor(clock / 1000)]);
  await replan();
  const asked = shown() && bodies.length === 0;
  check(asked, 'Replan: asked whether you have been there');
  if (asked) button('No')!.fire('click');
  await settle(); await settle();
  check(stays(bodies.at(-1)) === '[900]', `…No: through it, all of its stay (${stays(bodies.at(-1))})`);
}

console.log('9. a trip closed (a place card opened, its via kept) and Directions to another place: all of the stay');
{
  fresh();
  await planFrom(O, [Math.floor(clock / 1000)]);
  S.journey.dest = undefined; // (routing.ts endJourney(true): a place card opened; the via and the start stay)
  answer = plan([Math.floor(clock / 1000)]);
  bodies.length = 0;
  TE.showDestinationJourney({ title: 'Restaurant', lngLat: at(300, -300) });
  await settle(); await settle();
  check(S.journey.via?.title === 'Pin' && stays(bodies.at(-1)) === '[900]', `Directions to the restaurant: the via kept, all of its stay (${stays(bodies.at(-1))})`);
}

console.log('10. at a via station (by where you are, not its id): through it, all of its stay; every ride offered');
{
  fresh();
  const t = Math.floor(clock / 1000);
  S.journey.via = { title: 'Bern, Zytglogge', lngLat: Q, stayS: 900, kanteId: 'st:q' };
  S.journey.origin = { ll: Q, label: 'Map centre' };
  const rideAt = (d: number) => ({ id: `s${d}`, dep: d, arr: d + 300, durationS: 300, transfers: 0, walkS: 0, walkM: 0, legs: [ride(`12-${d}`, qQ, d, qR, d + 300)] });
  answer = create(PlanResponseSchema, { journeys: [rideAt(t + 180), rideAt(t + 1080)], earlier: 'e1' } as MessageInitShape<typeof PlanResponseSchema>);
  bodies.length = 0;
  await PILL.startJourney(S.journey.dest!, true, S.journey.origin);
  await settle();
  const o = S.journey.options as unknown as { list: { dep: number }[]; earlier: boolean } | null;
  const v = bodies.at(-1)?.via?.[0];
  check(!!o && o.list.length === 2 && o.earlier && v?.stayS === 900 && (v.station === 'st:q' || (v.place as { id?: string } | undefined)?.id === 'st:q'),
    `the request through it, all 900 s; the engine's answers as given (${o?.list.map((j) => j.dep - t)}; earlier ${o?.earlier}; ${JSON.stringify(v)})`);
}

console.log('11. a destination picked a few metres from the via (a place beside it): the via stays');
{
  fresh();
  answer = plan([Math.floor(clock / 1000)]);
  bodies.length = 0;
  TE.showDestinationJourney({ title: 'Kiosk', lngLat: at(215, 0) });
  await settle(); await settle();
  check(S.journey.via?.title === 'Pin' && !!bodies.at(-1)?.via?.length, 'the kiosk 15 m from it: the via kept, planned through it');
}

console.log('12. a via picked at an end (under 10 m of one, or its station): taken, never refused by the app; the engine leaves it out, said so');
{
  const pick = async (v: Via) => { said.length = 0; bodies.length = 0; answer = plan([Math.floor(clock / 1000)]); TE.setVia(v); await settle(); await settle(); };
  // 5 m from the start picked, from the destination; a station that is the destination's: the via set (the chip has
  // it), the plan without it this once, said; 11 m off: through it
  for (const [what, set] of [['the start picked', () => { S.searchState.tripStart = { title: 'Start', lngLat: at(205, 0) }; }],
    ['the destination', () => { S.journey.dest = { title: 'Kiosk', lngLat: at(205, 0) }; }]] as const) {
    fresh(null as unknown as Via);
    set();
    await pick(via());
    check(S.journey.via?.title === 'Pin' && bodies.length === 2 && stays(bodies[0]) === '[900]' && !bodies[1].via && said.includes(LEFT),
      `a via 5 m from ${what}: taken, planned without it this once, said (${said.at(-1)})`);
    await pick({ ...via(), lngLat: at(216, 0) });
    check(S.journey.via?.lngLat.join() === at(216, 0).join() && bodies.length === 1 && stays(bodies[0]) === '[900]', `…11 m from it: through it`);
  }
  S.searchState.tripStart = null;
  // replacing a via with one at the destination: the new one, never the old one dropped unsaid
  fresh();
  S.journey.dest = { title: 'Kiosk', lngLat: at(205, 0) };
  await pick({ ...via(), title: 'Pin', lngLat: at(207, 0) });
  check(S.journey.via?.lngLat.join() === at(207, 0).join() && said.includes(LEFT), `a via replaced by one 2 m from the destination: that one set, said (${said.at(-1)})`);
  // a station via that is the destination's station
  fresh(null as unknown as Via);
  S.journey.dest = { title: 'Bern, Zytglogge', lngLat: at(400, -90), kanteId: 'st:q' } as never;
  await pick({ title: 'Pin', lngLat: Q, stayS: 600, kanteId: 'st:q' });
  check(S.journey.via?.kanteId === 'st:q' && bodies.length === 2 && !bodies[1].via && said.includes(LEFT), `a via station that is the destination: taken, left out, said (${said.at(-1)})`);
}

console.log('13. the engine\'s refusal handled once for every request: the "Less outside" companion, Earlier / Later');
{
  // from 3 m of it, "Less outside" on: the plan and its companion, each refused, each asked again without it (as the
  // engine is asked: engine-journey.ts plans())
  const t0 = fresh();
  prefs.lessOutside = true;
  answer = fromHere(at(203, 0), [t0]);
  bodies.length = 0;
  const lo = await J.plans(at(203, 0), DEST, null, undefined, via()) as { viaLeftOut?: boolean } | null;
  prefs.lessOutside = false;
  const withVia = bodies.filter((b) => b.via?.length), without = bodies.filter((b) => !b.via?.length);
  check(bodies.length === 4 && withVia.length === 2 && without.length === 2 && withVia.every((b) => stays(b) === '[900]') && LEFT_OUT(lo),
    `the plan and its companion: both refused through it, both asked again without it (${bodies.map(stays).join(' ')}; left out: ${LEFT_OUT(lo)})`);
  // the companion alone refused (its shorter walks: a test's case): its journeys planned without it, said so; the
  // plan's own through it
  fresh();
  prefs.lessOutside = true;
  refuseVia = (b) => b.options?.maxWalkMin === 8;
  const dep0 = Math.floor(clock / 1000); // (the companion's leaving and arriving later: neither beats the other)
  answer = (b: { options?: { maxWalkMin?: number } }) => (b.options?.maxWalkMin === 8 ? fromHere(O, [dep0 + 3000]) : plan([dep0]));
  bodies.length = 0;
  const lo2 = await J.plans(O, DEST, null, undefined, via()) as { list: { id: string; viaLeftOut?: boolean }[] } | null;
  prefs.lessOutside = false; refuseVia = false;
  const flags = lo2?.list.map((j) => `${j.id}:${!!j.viaLeftOut}`).join(' ');
  check(bodies.length === 3 && LEFT_OUT(lo2) && flags === `j${dep0}:false p${dep0 + 3000}:true`, `the companion alone refused: its journey alone without it (${flags})`);
  // Earlier on a plan through it, the engine then refusing it (a test's case): the page asked again without it; every
  // page after it asks through it again, each on its own
  fresh();
  await planFrom(O, [Math.floor(clock / 1000)], { earlier: 'e1' });
  const o = S.journey.options as unknown as { request: { body: { via?: object[] }; earlier?: string } };
  refuseVia = true;
  bodies.length = 0;
  answer = plan([Math.floor(clock / 1000) - 600], false, STRAIGHT, { earlier: 'e2' });
  await J.more(o, 'earlier');
  await J.more(o, 'earlier');
  refuseVia = false;
  await J.more(o, 'earlier');
  const pages = bodies.map((b) => `${b.page}:${stays(b)}`).join(' ');
  check(pages === 'e1:[900] e1:null e2:[900] e2:null e2:[900]' && LEFT_OUT(o) && !!o.request.body.via?.length,
    `Earlier: each page through it, refused, asked again without it on its own; the engine taking it again, through it (${pages})`);
}

console.log('14. the engine taking the via for an end where the app could not tell (a station by its own point): asked again without it, said so, the via kept');
{
  // a stop board's Directions: the station's id, the middle of its platforms 40 m from the via (the engine's own point
  // of the station is not known to the app)
  fresh();
  const station = { title: 'Bern, Zytglogge', lngLat: at(240, 0), kanteId: 'st:z' };
  STATIONS.set('st:z', at(203, 0));
  answer = plan([Math.floor(clock / 1000)]);
  said.length = 0; bodies.length = 0;
  TE.showDestinationJourney(station);
  await settle(); await settle(); await settle();
  check(bodies.length === 2 && stays(bodies[0]) === '[900]' && !bodies[1].via && !!S.journey.conn && S.journey.via?.title === 'Pin'
    && said.includes(LEFT),
    `asked through it, refused; asked again without it, planned, said why (${said.at(-1)}); the via kept, all of its stay`);
  // Earlier on that plan: through it, as every request is, refused again on its own
  const o = S.journey.options as unknown as object;
  bodies.length = 0;
  answer = plan([Math.floor(clock / 1000) - 600]);
  (o as { request: { earlier?: string } }).request.earlier = 'e9';
  await J.more(o, 'earlier');
  check(bodies.length === 2 && stays(bodies[0]) === '[900]' && !bodies[1].via, `Earlier: through it, refused again, without it (${bodies.map(stays).join(' ')})`);
}

console.log('15. two stations at one point (a lift\'s valley and top station): told apart by their ids, the via kept');
{
  // a link from the valley to the top station, its via the valley station, 600 s: the via kept, through it
  fresh(null as unknown as Via);
  const X = at(600, 600), tal = { title: 'Hammetschwand Talstation', lngLat: X, kanteId: 'st:tal', stayS: 600 };
  const berg = { title: 'Hammetschwand Bergstation', lngLat: X, kanteId: 'st:berg' };
  const sh = { from: { title: 'Start', lngLat: O }, to: berg, mode: 'dep', at: Math.floor(clock / 1000) + 600, rides: '', via: tal };
  answer = plan([sh.at]);
  bodies.length = 0;
  (TE as unknown as { chooseTrip(f: object, t: object, s: object): boolean }).chooseTrip(sh.from, berg, sh);
  await settle(); await settle(); await settle();
  check(S.journey.via?.kanteId === 'st:tal' && stays(bodies.at(-1)) === '[600]', `to the top station through the valley station: the via kept, all 600 s (${stays(bodies.at(-1))})`);
  // the start picked at the top station: the via kept too
  answer = plan([Math.floor(clock / 1000)]);
  TE.setStart({ title: berg.title, lngLat: X, kanteId: 'st:berg' } as never);
  await settle(); await settle();
  check(S.journey.via?.kanteId === 'st:tal', 'a start at the station beside it: the via kept');
  S.searchState.tripStart = null;
}

console.log('16. Yes (dropVia()): the via gone from the trip, every entry and its address, the request Earlier asks with, a link\'s; a plan failing after, Back');
{
  const SJR: { readSharedJourney(h: string): { via?: Via } | null } = await load('shared-journey.ts');
  /** Where the via still is: the trip, an entry of the history as it is now (its data, a link's), its address. */
  const viaLeft = () => {
    const layers = (hist.state as { layers?: { layers: { k: string; d?: { via?: Via; shared?: { via?: Via } } }[] } } | null)?.layers?.layers || [];
    const hash = hist.entries[hist.i].url.split('#')[1];
    return [S.journey.via && 'trip', ...layers.filter((e) => e.d?.via || e.d?.shared?.via).map((e) => e.k), hash && SJR.readSharedJourney(`#${hash}`)?.via && 'address']
      .filter(Boolean).join(' ');
  };
  const back = async () => {
    hist.i--;
    for (const f of listeners.get('popstate') || []) f({ state: hist.state });
    await settle(); await settle(); await settle();
  };
  // Replan, Yes (got there by GPS, followed), the plan failing: nowhere; Back: without it
  const t0 = fresh();
  await planFrom(O, [t0]);
  NAV.followOpened();
  await settle();
  check(viaLeft() === 'trip plan follow address', `followed: the via in the trip, its entries and its address (${viaLeft()})`);
  clock = t0 * 1000;
  await walkThere(t0 + 900, 0, 0);
  await walkThere(Math.floor(clock / 1000) + 900, 200, 120);
  answer = null; // (the engine finding nothing)
  bodies.length = 0;
  LL.replan();
  await settle();
  button('Yes')!.fire('click');
  await settle(); await settle(); await settle();
  check(bodies.length > 0 && !bodies.some((b) => b.via) && viaLeft() === '', `Replan, Yes, the plan failing: the via nowhere (${viaLeft()}; ${bodies.map(stays).join(' ')})`);
  answer = plan([Math.floor(clock / 1000)]);
  bodies.length = 0;
  await back();
  check(!bodies.some((b) => b.via) && viaLeft() === '', `…Back: without it (${viaLeft()}; ${bodies.map(stays).join(' ')})`);
  // Update route, Yes (pill.ts take(): dropVia() before the journey from on board is asked), that failing: Earlier on
  // the plan without it
  fresh();
  await planFrom(O, [Math.floor(clock / 1000)], { earlier: 'e1' });
  renders = 0;
  TE.dropVia(false);
  check(renders > 0, 'Update route, Yes: the sheet drawn again at once (its timeline, its bookmark: as the trip is now, the plan failing after)');
  await settle();
  bodies.length = 0;
  await J.more(S.journey.options!, 'earlier');
  check(bodies.length === 1 && !bodies[0].via && viaLeft() === '', `Update route, Yes: Earlier without it, nowhere else either (${stays(bodies[0])}; ${viaLeft()})`);
  // a link's journey through it, followed, Yes: its link without it too; Back, planned again: without it
  const t1 = fresh(null as unknown as Via), dep = t1 + 600;
  const rides = RIDES((plan([dep]) as unknown as { journeys: object[] }).journeys[0]);
  const sh = { from: { title: 'Start', lngLat: O }, to: DEST, mode: 'dep', at: dep, rides, via: via() };
  answer = plan([dep]);
  (TE as unknown as { chooseTrip(f: object, t: object, s: object): boolean }).chooseTrip(sh.from, DEST, SJ.valid(sh)!);
  await settle(); await settle(); await settle();
  NAV.followOpened();
  await settle();
  check(viaLeft().startsWith('trip plan'), `a link's journey followed: the via in it (${viaLeft()})`);
  TE.dropVia(false);
  await settle();
  check(viaLeft() === '', `Yes: the via nowhere, the link's neither (${viaLeft()})`);
  bodies.length = 0;
  await back();
  check(!bodies.some((b) => b.via) && viaLeft() === '', `…Back: without it (${viaLeft()}; ${bodies.map(stays).join(' ')})`);
}

console.log('17. a link\'s via the destination station itself: kept, the engine leaving it out; a shared journey found only at the sender\'s pace, left out there: said');
{
  // a link whose via is its destination's station: opened, the via kept (the engine's to leave out), said
  const t0 = fresh(null as unknown as Via);
  const TEx: { chooseTrip(from: object, to: object, shared?: object, saved?: boolean): boolean } = TE as never;
  const to = { ...DEST, kanteId: 'st:k' }, sv = { title: 'Pin', lngLat: DEST.lngLat, kanteId: 'st:k', stayS: 900 };
  const dep = t0 + 600, sh = { from: { title: 'Start', lngLat: O }, to, mode: 'dep', at: dep, rides: '', via: sv };
  answer = fromHere(O, [dep]);
  bodies.length = 0; said.length = 0;
  TEx.chooseTrip(sh.from, to, SJ.valid(sh)!);
  await settle(); await settle(); await settle();
  check(S.journey.via?.kanteId === 'st:k' && bodies.length >= 2 && !!bodies[0].via?.length && !bodies.at(-1)!.via && said.includes(LEFT),
    `the destination station its via: kept, asked through it, left out by the engine, said (${bodies.map(stays).join(' ')})`);
  // a shared journey through the via, found only at the sender's pace, the engine leaving the via out there: said
  fresh();
  const theirs = fromHere(O, [dep]), rides = RIDES((theirs as unknown as { journeys: object[] }).journeys[0]);
  const sh2 = { from: { title: 'Start', lngLat: O }, to: DEST, mode: 'dep', at: dep, rides, via: via(), options: { walkSpeed: 0.9 } };
  refuseVia = (b) => b.options?.walkSpeed === 0.9;
  answer = (b: { options?: { walkSpeed?: number } }) => (b.options?.walkSpeed === 0.9 ? theirs : plan([dep]));
  bodies.length = 0; said.length = 0;
  TEx.chooseTrip(sh2.from, DEST, SJ.valid(sh2)!);
  for (let k = 0; k < 8; k++) await settle();
  refuseVia = false;
  const c = S.journey.conn as unknown as { viaLeftOut?: boolean } | null;
  check(!!c?.viaLeftOut && said.includes(LEFT) && S.journey.via?.title === 'Pin',
    `found at the sender's pace without it: the journey on show left out, said, the via kept (${said.at(-1)}; left out: ${c?.viaLeftOut})`);
}

console.log('18. the engine\'s features not known (its meta not answering), planning working: through the via all the same, Earlier too');
{
  fresh();
  metaKnown = false;
  said.length = 0;
  const b = await planFrom(O, [Math.floor(clock / 1000)], { earlier: 'e1' });
  bodies.length = 0;
  await J.more(S.journey.options!, 'earlier');
  metaKnown = true;
  check(stays(b) === '[900]' && !!(b?.via?.[0] as { place?: object } | undefined)?.place && stays(bodies[0]) === '[900]' && !said.some((x) => x.includes('Via stops')),
    `through it, as a place, all 900 s; Earlier the same; no "not available" (${stays(b)} ${stays(bodies[0])}; ${said.join(' | ')})`);
}

console.log(`\n${passed} passed, ${failed} failed`);
// (the trip's own timers, startJourney()'s, run on: done here)
process.exit(failed ? 1 : 0);
