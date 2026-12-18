// Tests for the via as a trip is planned again (src/app/pill.ts startJourney(), src/app/live-line.ts replan(),
// src/app/tracking.ts viaForReplan(), src/app/trip-ends.ts showDestinationJourney()): the request the engine gets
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
  offsetHeight = 0; style = { setProperty: () => {} } as Record<string, unknown>; dataset: Record<string, string> = {};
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
  createElement: () => new FEl(), createElementNS: () => new FEl() };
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
Object.assign(globalThis, { document: page, window: globalThis, history: hist, location: { pathname: '/', search: '', href: 'https://app.test/' },
  addEventListener: (k: string, f: (e: unknown) => void) => listeners.set(k, [...(listeners.get(k) || []), f]),
  requestAnimationFrame: (f: () => void) => { f(); return 0; }, MutationObserver: Observer, HTMLElement: FEl, Element: FEl, Node: FEl, innerWidth: 400, innerHeight: 800 });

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
let answer: object | null = null;
const bodies: { via?: { place?: object; station?: string; stayS: number }[]; time?: number; arriveBy?: boolean; page?: string }[] = [];
const prefs = { walkKmh: 4.68, stepFree: false, fewerStairs: false, noEscalators: false, wheelchair: false, extraChangeMin: 0, maxWalkMin: 20, lessOutside: false };
/** Each journey the sheet was asked to show (pill.ts renderJourney() is real: what it draws is not). */
const given: Record<string, Record<string, unknown>> = {
  '../engine.ts': { KANTE: { base: 'https://engine.test', ok: () => true, ready: async () => null, has: (f: string) => f === 'via' || f === 'via_place',
    plan: async (b: (typeof bodies)[number]) => { bodies.push(structuredClone(b)); return answer; }, failure: () => null, available: () => true,
    trip: async () => null, uicOf: () => null, walk: () => Promise.reject(new Error('down')) } },
  '../settings.ts': { SETTINGS: { prefs: () => prefs, transportations: () => [], journey: () => ({}) } },
  '../live.ts': { KANTE_LIVE: { liveInfoOf: () => null, advance: () => null, rideKm: () => null, runOrWait: () => ({ text: '', level: 'ok' }), journeyLike: () => ({ name: '' }),
    liveText: () => ({ text: '' }), depMeasured: () => false } },
  'map.ts': { map: { getCenter: () => ({ toArray: () => O }), getZoom: () => 15, flyTo: nothing, jumpTo: nothing, on: nothing, isZooming: () => false,
    easeTo: nothing, fitBounds: nothing, getBounds: () => ({ contains: () => true }) }, openedOnFallback: false, CH_BOUNDS: [[5.9, 45.8], [10.5, 47.9]],
    LAST_LOCATION_KEY: { set: nothing }, dropPadding: nothing },
  'sheet.ts': { sheetDetent: 'mid', MODE_NAME: {}, openDirs: new Set(), openStops: new Set(), openWays: new Set(), overSearch: () => false },
  'sheet-content.ts': { optionCount: () => 1, connStart: (c: { t0: number }) => c.t0, connEnd: (c: { t1: number }) => c.t1 },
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
type Via = { title: string; lngLat: LngLat; stayS: number; at?: number; since?: number; kanteId?: string; to?: { title: string } };
type Query = { mode: string; date: string; time: string; at?: number };
const S: { journey: { dest?: { title: string; lngLat: LngLat }; via: Via | null; steps: { type: string; got?: { at: number; ll: LngLat }; t1?: number | null }[];
  conn: object | null; list: boolean; req: number; query: Query; origin: { ll: LngLat; label: string } | null; options: { earlier: boolean } | null };
  tracking: { track: object | null; geoVersion: number; autoStep: number; userPickedAt: number; viaAsk: number }; searchState: { tripStart: object | null } } = await load('app/state.ts');
const LAYERS: { start(r?: null): void } = (await load('layers.ts')).LAYERS;
const PILL: { startJourney(r: object, keepQuery?: boolean, origin?: object): Promise<void>; updateProgress(): void } = await load('app/pill.ts');
const LL: { replan(): void } = await load('app/live-line.ts');
const TR: { trackJourney(): void; viaAnswered(r: object, a: boolean | null): { keep: Via | null } } = await load('app/tracking.ts');
const TE: { setVia(v: Via | null, plan?: boolean): boolean; showDestinationJourney(r: object): boolean; setStart(r: object | null): boolean } = await load('app/trip-ends.ts');
const LOC: { onPosition(pos: { coords: { longitude: number; latitude: number; accuracy: number }; timestamp: number }): void } = await load('app/location.ts');
const J: { plans(from: LngLat, dest: object): Promise<{ best: object } | null>; more(o: object, dir: string): Promise<boolean> } = (await load('engine-journey.ts')).KanteJourney;
const JS: { buildSteps(conn: object, title: string): typeof S.journey.steps } = await load('app/journey-steps.ts');
const SJ: { valid(s: object, own?: boolean): { via?: Via } | null } = await load('shared-journey.ts');
const { swissDate, swissHm }: { swissDate(ms: number): string; swissHm(ms: number): string } = await load('swiss-time.ts');
const settle = () => new Promise((r) => setImmediate(r));
LAYERS.start(null);
await settle();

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
/** A fix at e, n (m), now. */
const fix = (e: number, n: number) => LOC.onPosition({ coords: { longitude: at(e, n)[0], latitude: at(e, n)[1], accuracy: 10 }, timestamp: clock });
/** The trip planned as the page plans it (startJourney()), from `from`: the request the engine got, and what is on show. */
async function planFrom(from: LngLat, deps: number[], opts: { keepQuery?: boolean; fromVia?: boolean; toG?: LngLat[]; earlier?: string } = {}) {
  S.journey.origin = { ll: from, label: 'Map centre' };
  answer = plan(deps, opts.fromVia, opts.toG, opts.earlier ? { earlier: opts.earlier } : {});
  bodies.length = 0;
  await PILL.startJourney(S.journey.dest!, opts.keepQuery ?? true, S.journey.origin);
  await settle();
  return bodies.at(-1);
}
/** The plan's entry as the history keeps it (what a reload opens again). */
const entryVia = () => {
  const layers = (hist.state as { layers?: { layers: { k: string; d?: { via?: Via } }[] } } | null)?.layers?.layers || [];
  return layers.find((e) => e.k === 'plan')?.d?.via;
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
  const tk = S.tracking.track as { i: number; kmIn: number; off: boolean } | null;
  check(!S.journey.steps[0].got && S.journey.via?.at === undefined, `GPS short of the walk there's end: not there (${JSON.stringify(tk)} ${JSON.stringify(S.journey.steps[0].got)})`);
  clock += 120000; // (no fix since: GPS gone)
  bodies.length = 0;
  LL.replan();
  await settle(); await settle();
  const b = bodies.at(-1), v = S.journey.via;
  check(!!b?.via?.length && b.via[0].stayS === 900 && v?.at === undefined,
    `the request goes through it, all 900 s of its stay (${JSON.stringify(b?.via)}); no arrival kept (${v?.at})`);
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
  return Math.floor(clock / 1000);
}

console.log('2. got to the via place by GPS: when, in the plan\'s history entry; a reload asks for the stay left');
{
  const t0 = fresh();
  await planFrom(O, [t0]);
  check(entryVia()?.title === 'Pin' && entryVia()?.at === undefined, 'the plan\'s entry has the via, not been there');
  const t = await walkThere(t0, 0, 30);
  const got = S.journey.via?.at;
  check(got != null && entryVia()?.at === got, `GPS had you there: when, in the entry as the history keeps it (${got != null ? (got / 1000 - t0) : '-'} s on; entry: ${entryVia()?.at})`);
  // 5 min on, Back and Forward (as a reload): planned again from the entry, the stay left asked for
  clock = (t + 300) * 1000;
  bodies.length = 0;
  answer = plan([Math.floor(clock / 1000)]);
  await backAndForth();
  const left = got != null ? Math.ceil((got + 900000 - clock) / 60000) * 60 : -1;
  const b = bodies.at(-1);
  check(!!b?.via?.length && b.via[0].stayS === left && left < 900, `opened again: through it, the ${left} s left asked for (${JSON.stringify(b?.via?.map((x) => x.stayS))})`);
}

console.log('3. planned from the via place, no arrival kept: one earliest departure, whatever is asked');
{
  const t0 = fresh();
  const end = (t0 + 900) * 1000, leave = Math.ceil(end / 60000) * 60;
  const b = await planFrom(at(203, 0), [Math.ceil(end / 60000) * 60, Math.ceil(end / 60000) * 60 + 600], { fromVia: true });
  check(!!b && !b.via && b.time === leave && S.journey.via?.since === t0 * 1000 && entryVia()?.since === t0 * 1000,
    `3 m from it: from there without it, leaving after all of its stay (${b ? b.time! - t0 : '-'} s), counted from now, kept in the entry`);
  // Replan there 5 min on (GPS 3 m from it; as after "No" to having been there before): leaving at the same time, not
  // 5 min later
  clock += 300000;
  fix(203, 0);
  await settle();
  answer = plan([leave], true);
  bodies.length = 0;
  LL.replan();
  await settle(); await settle();
  const b2 = bodies.at(-1);
  check(!!b2 && !b2.via && b2.time === leave && S.journey.via?.at === undefined,
    `Replan there 5 min on: still leaving at ${b2 ? b2.time! - t0 : '-'} s, not ${leave + 300 - t0}; no arrival kept (${S.journey.via?.at})`);
  // a time asked for that is before then (a reload of a trip planned for a time before, now past): then, not sooner
  const past = (t0 - 1800) * 1000;
  S.journey.query = { mode: 'dep', date: swissDate(past), time: swissHm(past) };
  const b3 = await planFrom(at(203, 0), [leave], { fromVia: true });
  check(b3?.time === leave && S.journey.query.time === swissHm(leave * 1000), `a time before it asked for (${swissHm(past)}): leaving at ${b3 ? swissHm(b3.time! * 1000) : '-'}, the time shown too`);
  // a longer stay picked: leaving after it, from the same moment
  answer = plan([leave + 900], true);
  bodies.length = 0;
  TE.setVia({ ...S.journey.via!, stayS: 1800 });
  await settle(); await settle();
  const b4 = bodies.at(-1), leave30 = Math.ceil((t0 + 1800) / 60) * 60;
  check(b4?.time === leave30, `the stay made 30 min: leaving at ${b4 ? b4.time! - t0 : '-'} s, not ${leave - t0}`);
  // the engine offering one sooner (an earlier page, a page before): not offered, and no page before
  S.journey.via = { ...S.journey.via!, stayS: 900 };
  const b5 = await planFrom(at(203, 0), [leave - 180, leave, leave + 600], { fromVia: true, earlier: 'before' });
  const o = S.journey.options as unknown as { list: { dep: number }[]; earlier: boolean } | null;
  const more = o ? await J.more(o, 'earlier') : null;
  check(!!b5 && !!o && o.list.every((j) => j.dep >= leave) && !o.earlier && more === false,
    `the engine's journey 3 min sooner left out (${o?.list.map((j) => j.dep - t0).join(', ')}), no earlier page (${o?.earlier}, ${more})`);
}

console.log('4. another destination, another day: the arrival kept is the other trip\'s');
{
  const t0 = fresh();
  await planFrom(O, [t0]);
  await walkThere(t0, 0, 30);
  const got = S.journey.via?.at;
  // another destination picked (the search): through the via again, all of its stay
  answer = plan([Math.floor(clock / 1000)]);
  bodies.length = 0;
  TE.showDestinationJourney({ title: 'Elsewhere', lngLat: at(-500, -800) });
  await settle(); await settle();
  const b = bodies.at(-1);
  check(got != null && S.journey.via?.at === undefined && b?.via?.[0].stayS === 900, `another destination: not been there, all 900 s asked (${JSON.stringify(b?.via?.map((x) => x.stayS))}, ${S.journey.via?.at})`);
  // the same trip tomorrow, in the 3 h after: all of it
  S.journey.dest = DEST;
  S.journey.via = { ...via(), at: got! };
  const tomorrow = clock + 86400000;
  S.journey.query = { mode: 'dep', date: swissDate(tomorrow), time: swissHm(clock) };
  const b2 = await planFrom(O, [Math.floor(tomorrow / 1000)]);
  check(S.journey.via?.at === undefined && b2?.via?.[0].stayS === 900, `the same trip tomorrow: all 900 s (${JSON.stringify(b2?.via?.map((x) => x.stayS))})`);
}

console.log('5. "Have you been to …?" (done with it by GPS): one question at a time, kept while you are at it, for the trip it was asked on');
{
  // the toast's timers, run by the test
  type Timer = { at: number; f: () => void; dead: boolean };
  let timers: Timer[] = [], tnow = 0;
  const real = { set: globalThis.setTimeout, clear: globalThis.clearTimeout };
  Object.assign(globalThis, { setTimeout: (f: () => void, ms = 0) => { const t = { at: tnow + ms, f, dead: false }; timers.push(t); return t; },
    clearTimeout: (t?: Timer) => { if (t) t.dead = true; } });
  const advance = (ms: number) => { tnow += ms; for (const t of timers.filter((x) => !x.dead && x.at <= tnow)) { t.dead = true; t.f(); } };
  const toast = page.getElementById('toast'), shown = () => toast.classList.contains('show');
  const button = (label: string) => toast.buttons().find((b) => b.textContent === label)!;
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
  button('Yes').fire('focus');
  advance(12000);
  await settle();
  check(shown() && bodies.length === 0, 'Yes has the focus: the question stays, 12 s on, not taken for "No"');
  button('Yes').fire('click');
  await settle(); await settle();
  check(S.journey.via === null && bodies.length === 1 && !bodies[0].via, `…Yes, then: without it (${JSON.stringify(bodies[0]?.via)})`);
  // asked twice (Replan again 5 s on): the first one's time running out answers neither
  await ready();
  await ask();
  advance(5000);
  await ask();
  advance(6000);
  await settle();
  check(shown() && bodies.length === 0, 'asked again 5 s on: 11 s after the first, nothing taken for an answer');
  button('Yes').fire('click');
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
  check(!shown() && S.journey.via?.title === 'Pin' && S.journey.via.at != null && bodies.length === 1 && bodies[0].via?.[0].stayS === Math.ceil((S.journey.via.at + 900000 - clock) / 60000) * 60 && bodies[0].via[0].stayS < 900,
    `…left: gone unanswered, the via kept as it was, GPS's arrival with it: through it, the stay left (${JSON.stringify(bodies[0]?.via?.map((x) => x.stayS))})`);
  // its stay over by then, unanswered: none of it again, not all of it as if never there
  await ready();
  for (let k = 0; k < 15; k++) { clock += 60000; fix(325, 0); await settle(); }
  bodies.length = 0;
  await ask();
  check(shown(), 'its stay over, 125 m on: asked');
  advance(10100);
  await settle(); await settle();
  check(!shown() && S.journey.via?.at != null && bodies.length === 1 && bodies[0].via?.[0].stayS === 0,
    `…gone unanswered: the arrival kept, none of its stay again (${JSON.stringify(bodies[0]?.via?.map((x) => x.stayS))})`);
  // back to the list meanwhile: the answer plans nothing over it
  await ready();
  await ask();
  S.journey.list = true;
  button('No').fire('click');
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
  button('Yes').fire('click');
  await settle(); await settle();
  check(bodies.length === 0 && S.journey.via?.title === 'Pin', 'the list, then the same connection again: "Yes" from before plans nothing, the via kept');
  // a button's focus gone while the pointer is still over it: it stays
  await ready();
  await ask();
  toast.fire('pointerenter');
  button('Yes').fire('focus');
  button('Yes').fire('blur');
  advance(5000);
  await settle();
  check(shown() && bodies.length === 0, 'the focus gone, the pointer still over it: it stays, 5 s on');
  toast.fire('pointerleave');
  advance(3100);
  await settle(); await settle();
  check(!shown(), '…the pointer gone: it goes');
  Object.assign(globalThis, { setTimeout: real.set, clearTimeout: real.clear });
}

console.log('6. a link\'s journey that starts at its own via (planned again while staying there): the via kept');
{
  const t0 = fresh(null as unknown as Via);
  const TEx: { chooseTrip(from: object, to: object, shared?: object): boolean } = TE as never;
  for (const [what, start] of [['at the pin (as one planned from there is shared)', V]] as const) {
    const dep = t0 + 600, shared = { from: { title: 'Start', lngLat: start }, to: DEST, mode: 'dep', at: dep, rides: '', via: via() };
    answer = plan([dep], true);
    bodies.length = 0;
    S.journey.via = null;
    TEx.chooseTrip(shared.from, DEST, shared);
    await settle(); await settle(); await settle();
    const b = bodies.at(-1);
    const kept = S.journey.via as Via | null;
    check(kept?.title === 'Pin' && !!b && !b.via && b.time === dep, `${what}: the via kept, from there without it, at the link's time (${b ? b.time! - t0 : '-'} s; ${kept?.title})`);
    bodies.length = 0;
    await backAndForth();
    const again = S.journey.via as Via | null, b2 = bodies.at(-1);
    check(again?.title === 'Pin' && !!b2 && !b2.via && b2.time === dep, `…opened again (a reload): the via still, leaving at the link's time (${b2 ? b2.time! - t0 : '-'} s; ${again?.title})`);
  }
  answer = plan([t0 + 1200], true);
  TE.setVia({ ...(S.journey.via as Via), stayS: 1200 });
  await settle(); await settle();
  check((S.journey.via as Via | null)?.stayS === 1200, 'its stay changed: the via kept, at the start all the same');
  // a start 20 m off it (across a fence): not one that starts at its via; through it, all of its stay, reloaded too
  fresh(null as unknown as Via);
  const shared = { from: { title: 'Start', lngLat: at(220, 0) }, to: DEST, mode: 'dep', at: Math.floor(clock / 1000) + 600, rides: '', via: via() };
  answer = plan([shared.at]);
  bodies.length = 0;
  TEx.chooseTrip(shared.from, DEST, shared);
  await settle(); await settle(); await settle();
  const b = bodies.at(-1);
  check(S.journey.via?.title === 'Pin' && S.journey.via.since == null && b?.via?.[0].stayS === 900, `a start 20 m off it: the via kept, through it, all of its stay (${JSON.stringify(b?.via?.map((x) => x.stayS))})`);
  bodies.length = 0;
  await backAndForth();
  const b2 = bodies.at(-1);
  check(S.journey.via?.title === 'Pin' && b2?.via?.[0].stayS === 900, `…reloaded: the same (${JSON.stringify(b2?.via?.map((x) => x.stayS))})`);
  S.searchState.tripStart = null;
}

console.log('6b. planned from the via place, then gone from it: asked, not routed back for a second stay; a start picked at it, an add-on\'s stop');
{
  const t0 = fresh();
  // (the engine plans from there as from anywhere: a walk to the stop, no via in it)
  S.journey.origin = { ll: at(203, 0), label: 'Map centre' };
  const g = [at(203, 0), at(400, 0), Q], gS = Math.round(lengthM(g) / 1.3);
  answer = create(PlanResponseSchema, { journeys: [t0 + 900].map((d) => ({ id: `p${d}`, dep: d, arr: d + gS + 360, durationS: gS + 360, transfers: 0, walkS: gS,
    walkM: 300, legs: [walkLeg(WalkKind.ACCESS, g, d, gS, qQ), ride('11-0', qQ, d + gS + 60, qR, d + gS + 360)] })) } as MessageInitShape<typeof PlanResponseSchema>);
  await PILL.startJourney(S.journey.dest!, true, S.journey.origin);
  await settle();
  check(S.journey.via?.since === t0 * 1000, 'from 3 m of it: its stay from now');
  const sh = ((await load('app/journey-actions.ts')) as { shownJourney(): { from: { lngLat: LngLat } } | null }).shownJourney();
  check(!!sh && sh.from.lngLat.join() === V.join(), `saved or shared, it starts at the via itself (${sh?.from.lngLat})`);
  // its stay over, on that walk: 200 m on, and round the corner
  let t = t0 + 900;
  for (let e = 203; e <= 400; e += 6.5) { clock = (t += 5) * 1000; fix(e, 0); await settle(); }
  for (let n = 0; n >= -60; n -= 6.5) { clock = (t += 5) * 1000; fix(400, n); await settle(); }
  answer = plan([Math.floor(clock / 1000)]);
  bodies.length = 0;
  LL.replan();
  await settle(); await settle();
  check(bodies.length === 0 && page.getElementById('toast').classList.contains('show'), `200 m on from it, its stay over: Replan asks whether you have been there, not back to it (${JSON.stringify(bodies.at(-1)?.via)})`);
  page.getElementById('toast').buttons().find((b) => b.textContent === 'Yes')!.fire('click');
  await settle(); await settle();
  // a start picked at the via place: the via stays
  fresh();
  answer = plan([Math.floor(clock / 1000)], true);
  TE.setStart({ title: 'There', lngLat: at(215, 0) });
  await settle(); await settle();
  check(S.journey.via?.title === 'Pin', 'a start picked 15 m from the via: the via kept');
  S.searchState.tripStart = null;
  // an add-on's stand-in stop for the same destination (Ski there, Ride there): the arrival kept is still this trip's
  fresh();
  S.journey.via = { ...via(), at: clock - 60000 };
  answer = plan([Math.floor(clock / 1000)]);
  TE.showDestinationJourney({ title: 'Valley stop', lngLat: at(400, -100), own: DEST });
  await settle(); await settle();
  check(S.journey.via?.at === clock - 60000, 'an add-on\'s stop standing in for the destination: the arrival kept');
  // got there by GPS while the question was up, and it goes unanswered: that arrival stands
  S.journey.via = { ...via(), at: clock - 60000 };
  const k = TR.viaAnswered({ via: via(), keep: via(), no: null }, null).keep;
  check(k?.at === clock - 60000, 'unanswered, GPS having had you there meanwhile: that arrival kept');
}

console.log('7. a journey saved on this device keeps when the via\'s stay counts from; a link never has it');
{
  const j = { from: { title: 'A', lngLat: O }, to: DEST, mode: 'dep', at: 1800000000, rides: 'x', via: { ...via(), at: 1800000000000 } };
  check(SJ.valid(j, true)?.via?.at === 1800000000000 && SJ.valid(j)?.via?.at === undefined, 'saved here: kept; a link\'s: left out');
}

console.log('8. walked past it on a street beside it (GPS accurate, 40 m off it): snapped onto the walk on is no arrival: no stay counted, asked, No: all of it');
{
  const t0 = fresh();
  await planFrom(O, [t0]);
  let t = t0;
  for (let e = 0; e <= 380; e += 6.5) { clock = (t += 5) * 1000; fix(e, e < 150 ? 0 : 40); await settle(); }
  check(S.journey.via?.at == null, `on along the street beside it, snapped onto the walk on: no arrival kept (${S.journey.via?.at})`);
  answer = plan([Math.floor(clock / 1000)]);
  bodies.length = 0;
  LL.replan();
  await settle(); await settle();
  const toast = page.getElementById('toast');
  const asked = toast.classList.contains('show') && bodies.length === 0;
  check(asked, 'Replan: asked whether you have been there');
  if (asked) toast.buttons().find((b) => b.textContent === 'No')!.fire('click');
  await settle(); await settle();
  check(bodies.at(-1)?.via?.[0].stayS === 900 && S.journey.via?.at == null, `…No: through it, all of its stay (${JSON.stringify(bodies.at(-1)?.via?.map((x) => x.stayS))})`);
}

console.log('9. got there on a trip, then a place card opened (the trip closed, its via kept) and Directions to it: another trip, all of the stay');
{
  fresh();
  S.journey.via = { ...via(), at: clock - 60000 };
  await planFrom(O, [Math.floor(clock / 1000)]);
  check(S.journey.via?.to?.title === DEST.title, 'the arrival kept with the trip it is for');
  S.journey.dest = undefined; // (routing.ts endJourney(true): a place card opened; the via and the start stay)
  answer = plan([Math.floor(clock / 1000)]);
  bodies.length = 0;
  TE.showDestinationJourney({ title: 'Restaurant', lngLat: at(300, -300) });
  await settle(); await settle();
  check(S.journey.via?.title === 'Pin' && S.journey.via.at == null && bodies.at(-1)?.via?.[0].stayS === 900,
    `Directions to the restaurant: the via kept, all of its stay (${JSON.stringify(bodies.at(-1)?.via?.map((x) => x.stayS))})`);
}

console.log('10. at a via station GPS had you get to, its stay running: no ride boarded there before it is over, Earlier\'s too');
{
  fresh();
  const t = Math.floor(clock / 1000);
  S.journey.via = { title: 'Bern, Zytglogge', lngLat: Q, stayS: 900, kanteId: 'st:q', at: clock - 300000 };
  S.journey.origin = { ll: Q, label: 'Map centre' };
  const rideAt = (d: number) => ({ id: `s${d}`, dep: d, arr: d + 300, durationS: 300, transfers: 0, walkS: 0, walkM: 0, legs: [ride(`12-${d}`, qQ, d, qR, d + 300)] });
  answer = create(PlanResponseSchema, { journeys: [rideAt(t + 180), rideAt(t + 720)], earlier: 'e1' } as MessageInitShape<typeof PlanResponseSchema>);
  bodies.length = 0;
  await PILL.startJourney(S.journey.dest!, true, S.journey.origin);
  await settle();
  const o = S.journey.options as unknown as { list: { dep: number }[]; earlier: boolean } | null;
  check(!!o && o.list.length === 1 && o.list[0].dep === t + 720 && !o.earlier && bodies.at(-1)?.via?.[0].stayS === 600,
    `the bus in 3 min, 10 min of its stay still due: not offered, nor an earlier page (${o?.list.map((j) => j.dep - t)}; earlier ${o?.earlier})`);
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

console.log(`\n${passed} passed, ${failed} failed`);
// (the trip's own timers, startJourney()'s, run on: done here)
process.exit(failed ? 1 : 0);
