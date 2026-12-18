// Tests for rerouting a walk from where you are (src/app/walk-reroute.ts): following a journey by GPS on a walk, you
// leave its way for another way to the same place, and the walk is asked of the engine again from there. A journey is
// planned as the app plans it (KanteJourney.plans(), buildSteps()), each fix goes in through onPosition()
// (src/app/location.ts) and is followed as updateProgress() (src/app/pill.ts) follows it: trackJourney()
// (src/app/tracking.ts). The engine's PlanWalk is a fake that answers as each test says. What is checked is what the
// page shows: the live line in the sheet's header (liveParts()), the walk drawn and drawn as walked (stepFeatures()),
// the step's times, and how often the engine is asked. The modules are imported as they are, with the parts of the
// page they import stubbed. Offline; exit code 1 on any failure.
//
//   node --experimental-test-module-mocks tools/test_walkreroute.mts
import { mock } from 'node:test';
import { clone, create, type MessageInitShape } from '@bufbuild/protobuf';
import {
  LiveState, Mode, ObservedKind, QuayNoun, QuayPrecision, WalkKind, WalkStepKind, coord, ll, pathOf, type Coord, type LiveInfo, type Leg, type Quay, type StopCall, type Walk, type WalkPointSchema, type WalkRequestSchema,
} from '../src/kante-api.ts';
import {
  LegSchema, PlanResponseSchema, QuaySchema, RideLegSchema, WalkSchema,
} from '../src/gen/kante/v1/engine_pb.js';
type WalkReq = MessageInitShape<typeof WalkRequestSchema>;

let passed = 0, failed = 0;
const check = (ok: boolean, what: string) => { if (ok) passed++; else failed++; console.log(`  ${ok ? 'ok  ' : 'FAIL'}  ${what}`); };

// ---- places: around O, in metres east and north ----
const O: LngLat = [7.4405, 46.9485];
const KX = 111195 * Math.cos(O[1] * Math.PI / 180), KY = 111195;
const at = (e: number, n: number): LngLat => [O[0] + e / KX, O[1] + n / KY];
const en = (p: LngLat): [number, number] => [(p[0] - O[0]) * KX, (p[1] - O[1]) * KY];

// ---- the page around the modules tested, stubbed ----
const APP = new URL('../src/app/', import.meta.url);
const [major, minor] = process.versions.node.split('.').map(Number);
const hasExports = major > 25 || (major === 25 && minor >= 9) || (major === 24 && minor >= 15);
const fake = (file: string, exports: Record<string, unknown>) => mock.module(new URL(file, APP).href,
  (hasExports ? { exports } : { namedExports: exports }) as Parameters<typeof mock.module>[1]);
const nothing = () => {};
const marker = { remove: nothing, setLngLat: nothing, _map: null };
const dest = { _map: {} as object | null, at: O, getLngLat: () => ({ toArray: () => dest.at }), remove: nothing };
let follow = nothing;
fake('map.ts', { map: { flyTo: nothing, jumpTo: nothing, getZoom: () => 16, isZooming: () => false, on: nothing }, dropPadding: nothing, CH_BOUNDS: [[5.9, 45.8], [10.5, 47.9]], LAST_LOCATION_KEY: { set: nothing } });
fake('overlays.ts', { refreshOverlays: nothing });
fake('search.ts', { destMarker: dest, startMarker: marker, inputs: { from: {} } });
fake('search-pins.ts', { clearPlacePins: nothing, render: nothing });
/** Each via setVia() was given (a Replan's, test of the via place). */
const vias: unknown[] = [];
fake('trip-ends.ts', { blurSearch: nothing, setField: nothing, setFollowing: nothing, setPlanOpen: nothing,
  setVia: (v: unknown) => { vias.push(v); S.journey.via = v as object | null; } });
fake('pins.ts', { armPin: nothing, pinMenu: marker });
fake('journey-map.ts', { jBody: null, jFoot: null, jHead: null, setRoute: nothing });
fake('platforms.ts', { platformKey: () => '' });
fake('sprites.ts', { INK: '#000' });
/** The engine's last answer for the bus's trip (live-engine.ts rideTrip()), as a test sets it; null: none. */
let busTrip: { liveInfo: Partial<LiveInfo> } | null = null;
fake('live-engine.ts', { rideTrip: (_s: unknown, _n: number, anyState?: boolean) => (busTrip && (anyState || busTrip.liveInfo.state !== LiveState.TIMETABLE) ? busTrip : null) });
fake('sheet.ts', { MODE_NAME: {}, cancelSheetDrag: () => {}, sheetOverSearch: () => {}, h: (_tag: string, _cls: string, ...kids: unknown[]) => kids.join(''), kBadge: (j: { name: string }) => j.name,
  kDelay: (m: number) => `+${m}`, quayOf: () => null });
fake('live-vehicles.ts', { vehShowsTrip: () => false, levelShort: String, platformOf: () => '–', platformWord: () => 'Platform',
  splitPlatform: () => ({}), vehUpdate: nothing });
fake('sheet-content.ts', { connStart: (c: { t0: number }) => c.t0, connEnd: (c: { t1: number }) => c.t1, queueSheet: nothing, refreshList: nothing, renderHead: nothing });
fake('station-walk.ts', { s3Plan: () => null, s3Prefs: () => ({}) });
/** The start each startJourney() call found (Replan, test 12). */
const replans: unknown[] = [];
fake('pill.ts', { goToStep: nothing, updateProgress: () => follow(), updatePillTimes: nothing, startJourney: () => replans.push(S.searchState.tripStart) });
fake('time-picker.ts', { closeTimeSheet: nothing, updateWhenChip: nothing });
fake('journey-nav.ts', { planClosed: nothing }); // (the journey's layers of the Back stack)
/** Which way the GPS fixes say you go (heading.ts walkCourse()), as each test sets it; null: they do not say. */
let course: number | null = null;
fake('heading.ts', { noteFix: nothing, startHeading: nothing, walkCourse: () => course });
/** The toasts shown: their words and buttons (a Yes / No asked: tracking.ts askViaDone()). */
type Act = { label: string; run: () => void };
const toasts: { text: unknown; acts: Act[]; gone?: () => void }[] = [];
fake('../toast.ts', { showToast: (text: unknown, _ms: number, a?: Act | Act[] | null, gone?: () => void) => {
  toasts.push({ text, acts: !a ? [] : Array.isArray(a) ? a : [a], gone }); return toasts.length; }, hideToast: () => {}, appSettingsAction: () => null });
/** Presses the last toast's button `label` ("Yes", "No"). */
const press = (label: string) => toasts.at(-1)?.acts.find((a) => a.label === label)?.run();
/** A via as the test says it, without when its stay counts from (`at`, kept with it). */
const noAt = (v: unknown) => { if (!v || typeof v !== 'object') return v; const { at: _, to: _t, ...o } = v as { at?: number; to?: object }; return o; }; // (and the trip it is for)
fake('../walk-pace.ts', { WALK_PACE: { fix: nothing, attach: nothing } });
fake('../live.ts', { KANTE_LIVE: { runOrWait: (leftS: number, walkS: number) => ({ text: `${Math.round(leftS - walkS)} s spare`, level: leftS < walkS ? 'late' : 'ok' }),
  liveInfoOf: (x: { liveInfo?: LiveInfo } | null) => (x && x.liveInfo) || null, advance: () => null, rideKm: () => null,
  depMeasured: (info: LiveInfo | null, seq: number) => !!info && info.observedSeq === seq
    && (info.observedKind === ObservedKind.DEP || info.observedKind === ObservedKind.ARR_AND_DEP) } });
const prefs = { walkKmh: 4.68, stepFree: false, fewerStairs: false, noEscalators: false, wheelchair: false, extraChangeMin: 0, maxWalkMin: 20 };
fake('../settings.ts', { SETTINGS: { prefs: () => prefs, transportations: () => [], journey: () => ({}) } });
let planned: object | null = null;
/** What the engine's PlanWalk answers (set by each test), and every request it got. */
let walkAnswer: (req: WalkReq) => Promise<Walk> = () => new Promise(nothing);
const asked: { req: WalkReq; at: number }[] = [];
fake('../engine.ts', { KANTE: { available: () => true, uicOf: () => null, failure: (e: { reason?: string } | null) => (e && e.reason) || null, plan: async () => planned,
  walk: (req: WalkReq) => { asked.push({ req, at: Date.now() }); return walkAnswer(req); } } });
fake('../station3d.ts', { Station3D: { loadData: () => Promise.resolve({}), preload: nothing, setUser: nothing }, indoor: { nav: null },
  stationRouter: () => ({ route: () => null, toLngLat: nothing }) });
class Marker { _map: object | null = null; at: LngLat | null = null; setLngLat(ll: LngLat) { this.at = ll; return this; } addTo() { this._map = {}; return this; } remove() { return this; } }
const element = () => ({ className: '', title: '', style: {}, setAttribute: nothing, addEventListener: nothing, appendChild: nothing });
Object.assign(globalThis, { requestAnimationFrame: (f: () => void) => f(), document: { createElement: element } });
mock.module('maplibre-gl', (hasExports ? { exports: { Marker } } : { namedExports: { Marker } }) as Parameters<typeof mock.module>[1]);

// ---- the modules tested ----
interface Feature { geometry: { type: string; coordinates: LngLat[] }; properties: { kind: string; step: number; done?: boolean; approx?: boolean } }
interface Track { i: number; kmIn: number; km: number; d: number; off: boolean; arrived?: boolean }
interface Foot { type: string; lines: LngLat[][]; walked?: { coords: LngLat[]; guess: boolean }[]; walkRev?: number; walkS?: number; t0: number | null; t1: number | null;
  reroute?: { eta: number }; time?: number | null }
const load = (file: string) => import(new URL(file, APP).href);
const J: { plans(fromLL: LngLat, dest: { lngLat: LngLat }): Promise<{ best: object } | null>; requay(steps: object[], changed: () => void): void } = (await load('../engine-journey.ts')).KanteJourney;
const JS: { buildSteps(conn: object, destTitle: string): Foot[]; stepFeatures(steps: object[]): Feature[]; spareOf(st: object): { s: number; text: string };
  syncEnds(steps: object[]): void; viaStep(steps: object[], station?: string): { i: number; k?: number; walk?: string } | null;
  viaNow(steps: object[], station: string | undefined, stayS: number, p: { i: number; kmIn: number } | null, now?: number, here?: LngLat | null, kept?: number | null): { behind: boolean; at: number | null; stayS: number; sure: boolean };
  applyLiveTimes(steps: object[]): void; viaSpareOf(steps: object[], i: number): { s: number; level: string } | null;
  viaMark(steps: object[]): { i: number; seated: boolean; after: boolean } | null } = await load('journey-steps.ts');
const LOC: { onPosition(pos: { coords: { longitude: number; latitude: number; accuracy: number }; timestamp: number }): void; fixTime(): number } = await load('location.ts');
type ViaKept = { title: string; stayS: number; at?: number };
const TR: { trackJourney(): void; missedRide(t: { i: number; kmIn: number }, now: number): object | null; viaOnBoard(): { via: ViaKept | null; keep: ViaKept | null; done: boolean };
  viaForReplan(): { via: ViaKept | null; keep: ViaKept | null; reached: boolean; done: boolean }; viaAtStart(from: LngLat, end?: LngLat | null): number | null; viaAsked(v: object | null): ViaKept | null; forgetVia(dest: object): void } = await load('tracking.ts');
const LL: { liveParts(now: number): { kind: string; parts: unknown[]; rest?: string; replan?: boolean } | null; replan(): void } = await load('live-line.ts');
const R: { refineWalks(id: number, onlyMoved?: boolean): void } = await load('routing.ts');
const G: { lengthKm(cs: LngLat[]): number } = await load('../geo.ts');
const { swissHm }: { swissHm(ms: number): string } = await load('../swiss-time.ts');
const S: { journey: { steps: Foot[]; conn: object | null; list: boolean; req: number; dest?: object; via?: object | null; query: { mode: string; date: string; time: string; at?: number } }; tracking: { track: Track | null; geoVersion: number; autoStep: number; userPickedAt: number };
  searchState: { tripStart: object | null } } = await load('state.ts');
follow = () => TR.trackJourney();

let clock = Math.floor(Date.now() / 60000) * 60000;
Date.now = () => clock;
/** Lets answers that are already in (resolved promises) be taken, as the page would before the next fix. */
const settle = () => new Promise((r) => setImmediate(r));

// ---- the journey ----
const quay = (id: string, ll: LngLat, name: string): Quay => create(QuaySchema, { id, sloid: id, stationId: `st:${id}`, stationName: name, label: '', noun: QuayNoun.STOP,
  pos: coord(ll), precision: QuayPrecision.STATION, level: 0, modes: [Mode.BUS] });
type PointInit = MessageInitShape<typeof WalkPointSchema>;
/** What a test changes of a walk. */
type WalkX = { approxStart?: number };
const point = (ll: LngLat, q?: Quay): PointInit => ({ name: q ? q.stationName : 'Kunsthaus', pos: coord(ll), quay: q });
const walkOf = (kind: WalkKind, g: LngLat[], from: PointInit, to: PointInit, dep: number, durationS: number, more?: WalkX): Walk => create(WalkSchema, {
  kind, from, to, dep, arr: dep + durationS, durationS, distanceM: Math.round(G.lengthKm(g) * 1000), stairsUp: 0, stairsDown: 0, lifts: 0,
  escalators: 0, stepFree: true, approximate: false, geometry: pathOf(g), levels: g.map(() => ({ level: 0 })),
  steps: [{ kind: WalkStepKind.DEPART, text: 'Head east', distM: 50, durS: 40, from: 0, to: g.length - 1 }], ...more });
const walkLeg = (...a: Parameters<typeof walkOf>): Leg => create(LegSchema, { kind: { case: 'walk', value: walkOf(...a) } });
const ride = (id: string, a: Quay, dep: number, b: Quay, arr: number): Leg => create(LegSchema, { kind: { case: 'ride', value: create(RideLegSchema, {
  tripId: id, serviceDate: '2026-11-24', line: { name: id, category: 'B', mode: Mode.BUS, operator: 'BERNMOBIL' }, headsign: 'x',
  from: { seq: 1, quay: a, dep, aimedDep: dep, live: true }, intermediate: [], to: { seq: 2, quay: b, arr, aimedArr: arr, live: true },
  geometry: '', live: LiveState.PREDICTED }) } });
// The walk to the stop Q, 300 m east along a street (n = 0); a street parallel to it 60 m north (n = 60), joined to it
// by a cross street at e = 60. The bus from Q goes 500 m south to R; from R a 20 m walk to the destination.
const Q = at(300, 0), R0 = at(300, -500), PIN = at(300, -520);
const qQ = quay('q', Q, 'Bern, Zytglogge'), qR = quay('r', R0, 'Bern, Kornhausplatz');
let NOW = Math.floor(clock / 1000) + 3600, DEP = 0;
async function showPlan(plan: object, pin: LngLat, title: string) {
  planned = create(PlanResponseSchema, plan as MessageInitShape<typeof PlanResponseSchema>);
  const o = await J.plans(O, { lngLat: pin });
  Object.assign(S.journey, { conn: o!.best, steps: JS.buildSteps(o!.best, title), list: false });
  Object.assign(S.tracking, { track: null, autoStep: -1, userPickedAt: 0 });
  S.tracking.geoVersion++;
  S.searchState.tripStart = null;
  dest._map = {};
  dest.at = pin;
}
/** The walk to Q and the bus, the walk setting out at NOW (an hour after the last journey's). */
async function show() {
  NOW = Math.max(NOW, Math.floor(clock / 1000)) + 3600;
  DEP = NOW + 600;
  const access = walkLeg(WalkKind.ACCESS, [at(0, 0), at(100, 0), at(200, 0), Q], point(at(0, 0)), point(Q, qQ), NOW, 230);
  const egress = walkLeg(WalkKind.EGRESS, [R0, PIN], point(R0, qR), point(PIN), DEP + 300, 20);
  await showPlan({ journeys: [{ id: 'j1', dep: NOW, arr: DEP + 320, durationS: DEP + 320 - NOW, transfers: 0, walkS: 250, walkM: 320,
    legs: [access, ride('10', qQ, DEP, qR, DEP + 300), egress] }] }, PIN, 'Kunsthaus');
  asked.length = 0;
}
/** The engine's walk from where it is asked: up to the parallel street, along it, and down to the target (the end of
 *  the walk asked for), at 1.3 m/s; `more`: anything else on it (a guessed start). */
function engineWalk(req: WalkReq, more?: WalkX): Walk {
  const from: LngLat = ll(req.from!.pos as Coord), to: LngLat = ll(req.to!.pos as Coord);
  const [fe] = en(from), [te, tn] = en(to);
  const g: LngLat[] = [from, at(Math.max(fe, 60), 60), at(te, 60), to];
  if (tn === 60) g.pop();
  const m = G.lengthKm(g) * 1000;
  return walkOf(WalkKind.DIRECT, g, point(from), point(to), Math.floor(Date.now() / 1000), Math.round(m / 1.3), more);
}
/** A fix at e, n (m), taken at `when` (unix seconds), 10 m accurate: what the page shows then. */
async function fix(e: number, n: number, when: number, accuracy = 10) {
  clock = when * 1000;
  LOC.onPosition({ coords: { longitude: at(e, n)[0], latitude: at(e, n)[1], accuracy }, timestamp: clock });
  await settle();
  const t = S.tracking.track!, line = LL.liveParts(Date.now());
  const done = JS.stepFeatures(S.journey.steps).filter((f) => f.properties.kind === 'walk' && f.properties.step === 0 && f.properties.done)
    .reduce((m, f) => m + G.lengthKm(f.geometry.coordinates) * 1000, 0);
  return { i: t.i, off: t.off, live: line ? line.parts.join('') : '', done: Math.round(done) };
}
type Shown = Awaited<ReturnType<typeof fix>>;
/** Along the walk's street to e = 60 (fixes every 5 s), then north up the cross street at 1.3 m/s, a fix a second,
 *  up to n = `upTo`: what each fix shows. */
async function walkOff(t0: number, upTo: number) {
  const out: Shown[] = [];
  for (let e = 0; e <= 60; e += 6.5) out.push(await fix(Math.min(e, 60), 0, t0 + e / 1.3));
  let t = t0 + 60 / 1.3;
  for (let n = 1.3; n <= upTo + 0.01; n += 1.3) out.push(await fix(60, n, ++t));
  return { out, t };
}
const step0 = () => S.journey.steps[0];

console.log('1. GPS noise: no request, never "Off the route"');
{
  await show();
  walkAnswer = async (req) => engineWalk(req);
  const shown: Shown[] = [];
  for (let e = 0; e <= 100; e += 6.5) shown.push(await fix(e, 0, NOW + e / 1.3));
  let t = NOW + 100 / 1.3;
  shown.push(await fix(105, 40, ++t)); // one fix 40 m off
  shown.push(await fix(106, 1, ++t));
  shown.push(await fix(110, 50, ++t), await fix(111, 52, ++t)); // two fixes 50 m off, a second apart (multipath)
  for (let e = 112; e <= 140; e += 1.3) shown.push(await fix(e, 0, ++t));
  check(asked.length === 0, `no request to the engine (${asked.length})`);
  check(shown.every((f) => !f.off && !f.live.startsWith('Off the route')), `never "Off the route" (${shown.filter((f) => f.off).length} fixes off)`);
}

console.log('2. onto the parallel street: rerouted along it, the walked part drawn as walked');
{
  await show();
  walkAnswer = async (req) => engineWalk(req);
  course = 3; // going north, up the cross street
  const { out, t } = await walkOff(NOW, 50);
  course = null;
  check(asked.length === 1, `one request (${asked.length})`);
  const req = asked[0] && asked[0].req, [fe, fn] = req ? en(ll(req.from!.pos as Coord)) : [0, 0];
  check(!!req && req.from!.heading === 3, `it sets out the way you are going: north (heading ${req && req.from!.heading})`);
  check(!!req && Math.abs(fe - 60) < 1 && fn > 32 && fn < 46, `asked from where you are, up the cross street (${fe.toFixed(0)}, ${fn.toFixed(0)} m), before the off-route tolerance (45 m)`);
  check(!!req && req.to!.quay === 'q' && req.time === Math.floor(asked[0].at / 1000) && req.limitS != null && req.limitS > 0,
    `to the stop by its id, at the time asked, within the time there is until the bus (limitS ${req && req.limitS})`);
  check(out.every((f) => !f.off && !f.live.startsWith('Off the route')), `never "Off the route" on the way (${out.map((f) => f.live).filter((l) => l.startsWith('Off')).length})`);
  const st = step0();
  check(!!st.walked && st.lines.length === 1 && Math.abs(en(st.lines[0][0])[1] - fn) < 0.5, `the walk's way now starts where it was asked from, the part before it kept as walked (${st.walked && st.walked.length} pieces)`);
  const last = out[out.length - 1];
  check(Math.abs(last.done - (60 + 50)) <= 3, `drawn as walked: 60 m along the street and 50 m up the cross street (${last.done} m)`);
  const along = [await fix(60, 60, t + 8), await fix(150, 60, t + 80), await fix(250, 60, t + 156)];
  check(along.every((f) => !f.off && f.i === 0) && along[1].live.startsWith('210 m to') && along[2].live.startsWith('110 m to'),
    `along the parallel street: the metres left along it ("${along[1].live}", "${along[2].live}")`);
  check(asked.length === 1, `and no more requests along it (${asked.length})`);
  check(along[2].done >= 110 + 190 - 3, `the walk drawn as walked along the new way (${along[2].done} m)`);
  const sheetT1 = st.t1!, eta = st.reroute!.eta;
  check(sheetT1 === eta && Math.abs(eta - (clock + 110 / 1.3 * 1000)) < 1500, `the walk's end: the last fix and the 110 m left at the engine's pace (${((eta - clock) / 1000).toFixed(0)} s on)`);
}

console.log('3. the engine finds you on no way (a guessed start): the walk stays, "Off the route"');
{
  await show();
  walkAnswer = async (req) => engineWalk(req, { approxStart: 1 });
  const before = step0().lines;
  const { out } = await walkOff(NOW, 56);
  check(asked.length === 1 && step0().lines === before && !step0().walked, `asked once, the walk as it was (${asked.length} requests)`);
  check(asked.length === 1 && asked[0].req.from!.heading == null, 'no heading when the fixes do not say which way you go');
  check(out[out.length - 1].off && out[out.length - 1].live.startsWith('Off the route'), `"${out[out.length - 1].live}"`);
  // (a Replan goes by where you left it: live-line.ts replan())
  const lastOn = (S.tracking.track as Track & { lastOn?: { i: number; kmIn: number } }).lastOn;
  check(lastOn?.i === 0 && Math.abs(lastOn.kmIn * 1000 - 60) < 25, `where it last had you on the route kept: ${lastOn && Math.round(lastOn.kmIn * 1000)} m along the walk`);
}

console.log('3b. leaving the route far off: where the last fix within its reach had you, not where one off it lies along it');
{
  await show();
  walkAnswer = () => new Promise(nothing);
  for (let e = 0; e <= 100; e += 6.5) await fix(e, 0, NOW + e / 1.3);
  let t = NOW + 100 / 1.3;
  await fix(250, 180, ++t); // 180 m off, beside a stretch of the walk 150 m on
  await fix(250, 182, ++t);
  const lastOn = (S.tracking.track as Track & { lastOn?: { i: number; kmIn: number } }).lastOn;
  check(lastOn?.i === 0 && Math.abs(lastOn.kmIn * 1000 - 100) < 10, `kept at ${lastOn && Math.round(lastOn.kmIn * 1000)} m along the walk, not at 250 m`);
}

console.log('4. no answer (the engine down): the walk stays, "Off the route", asked again only 30 s later');
{
  await show();
  walkAnswer = () => Promise.reject(Object.assign(new Error('down'), { reason: 'down' }));
  const before = step0().lines;
  const { out, t } = await walkOff(NOW, 56);
  check(asked.length === 1 && step0().lines === before, `the walk as it was (${asked.length} requests)`);
  check(out[out.length - 1].live.startsWith('Off the route'), `"${out[out.length - 1].live}"`);
  const firstAt = asked[0].at;
  let tt = t;
  for (let k = 0; k < 40; k++) await fix(60 + k * 1.3, 58, ++tt); // on along the parallel street, still off the walk
  const second = asked[1];
  check(asked.length === 2 && !!second && second.at - firstAt >= 30000 && second.at - firstAt <= 32000, `asked again ${second ? ((second.at - firstAt) / 1000).toFixed(0) : '–'} s later, not before`);
}

console.log('5. a reroute taken: no new request for 10 s, even off the new way');
{
  await show();
  walkAnswer = async (req) => engineWalk(req);
  const { t } = await walkOff(NOW, 50);
  const firstAt = asked[0].at;
  let tt = t;
  // back west along the street at n = 50, away from the new way (which goes east)
  for (let k = 1; k <= 25; k++) await fix(60 - k * 2, 50, ++tt);
  check(asked.length >= 2 && asked[1].at - firstAt >= 10000, `the next request ${asked[1] ? ((asked[1].at - firstAt) / 1000).toFixed(0) : '–'} s after the first`);
}

console.log('6. the answer comes when it no longer fits: on the bus by then, or the walk routed again meanwhile');
{
  await show();
  let resolve: (w: Walk) => void = nothing;
  walkAnswer = (req) => new Promise((r) => { resolve = (w) => r(w); void req; });
  const before = step0().lines;
  const { t } = await walkOff(NOW, 50);
  const req = asked[0].req;
  step0().walkRev = (step0().walkRev || 0) + 1; // a live platform change routed it again meanwhile
  resolve(engineWalk(req));
  await settle();
  check(step0().lines === before && !step0().walked, 'routed again meanwhile: the answer is dropped');
  walkAnswer = async (r) => engineWalk(r);
  const later: Shown[] = [];
  for (let k = 1; k <= 6; k++) later.push(await fix(60, 50 + 1.3 * k, t + k));
  check(asked.length === 2 && !!step0().walked && later.every((f) => !f.live.startsWith('Off the route')), `asked again from there, and rerouted then (${asked.length} requests)`);
}
{
  await show();
  let resolve: (w: Walk) => void = nothing;
  walkAnswer = () => new Promise((r) => { resolve = (w) => r(w); });
  // to the stop along the walk, then up a side street at the stop (the request goes), then on the bus
  for (let e = 0; e <= 260; e += 13) await fix(e, 0, NOW + e / 1.3);
  let t = NOW + 200;
  for (let n = 1.3; n <= 50; n += 1.3) await fix(260, n, ++t);
  const req = asked[0] && asked[0].req;
  const before = step0().lines;
  clock = DEP * 1000;
  for (let k = 0; k < 4; k++) await fix(300, -20 - k * 40, DEP + 10 + 3 * k);
  if (req) resolve(engineWalk(req));
  await settle();
  check(!!req && S.tracking.track!.i === 1 && step0().lines === before, `on the bus when it comes: the answer is dropped (step ${S.tracking.track!.i})`);
}

console.log('7. a change rerouted: the time to spare from the new way; a delay is not asked for again, a platform move asks for the way on only');
{
  // a bus to I, 150 m north on foot to J (where the next bus leaves 600 s after the first arrives)
  NOW = Math.max(NOW, Math.floor(clock / 1000)) + 3600;
  const I = at(0, 0), Jp = at(300, 0), qI = quay('i', I, 'Bern, Rathaus'), qJ = quay('j', Jp, 'Bern, Theaterplatz');
  const arr = NOW + 300, dep = arr + 600;
  const change = walkLeg(WalkKind.TRANSFER, [I, at(100, 0), at(200, 0), Jp], point(I, qI), point(Jp, qJ), arr, 230);
  await showPlan({ journeys: [{ id: 'j3', dep: NOW, arr: dep + 300, durationS: dep + 300 - NOW, transfers: 1, walkS: 230, walkM: 300,
    legs: [ride('a', qQ, NOW, qI, arr), change, ride('b', qJ, dep, qR, dep + 300)] }] }, R0, 'Kornhausplatz');
  asked.length = 0;
  walkAnswer = async (req) => engineWalk(req);
  const ch = S.journey.steps[1];
  check(ch.type === 'change', `a change (${S.journey.steps.map((s) => s.type).join(' ')})`);
  // got off at I: along the street, then up the cross street at e = 60
  await fix(0, 0, arr + 5);
  let t = arr + 5;
  for (let e = 6.5; e <= 60; e += 6.5) await fix(e, 0, t += 5);
  for (let n = 1.3; n <= 50; n += 1.3) await fix(60, n, ++t);
  check(asked.length === 1 && !!ch.walked, `rerouted (${asked.length} request)`);
  // (the last fix is about where the new way begins: all of it is left)
  const spare = JS.spareOf(ch).s, expected = dep - clock / 1000 - engineWalk(asked[0].req).durationS;
  check(Math.abs(spare - expected) < 15, `time to spare: the departure less the last fix and the new way at the engine's pace (${spare.toFixed(0)} s, about ${expected.toFixed(0)})`);
  // the next bus 2 min late (a live update): not asked for again for the time alone; the time to spare follows the delay
  const walkedBefore = JSON.stringify(ch.walked), start = ch.lines[0][0];
  const next = (S.journey.steps[2] as unknown as { s: { from: StopCall } }).s.from;
  next.dep = (next.aimedDep ?? next.dep!) + 120;
  R.refineWalks(S.journey.req, true);
  await settle();
  const spare2 = JS.spareOf(ch).s;
  check(asked.length === 1 && Math.abs(spare2 - (spare + 120)) < 2, `not asked again (${asked.length} request); the time to spare 2 min more (${spare.toFixed(0)} → ${spare2.toFixed(0)} s)`);
  // the next bus moved to a stop 40 m north (a live platform change, as live-engine.ts follows it): the way on is asked
  // for again, from where it begins, now and within the time until the bus leaves; the part walked stays
  const J2 = at(300, 40);
  next.quay = Object.assign(clone(QuaySchema, next.quay!), { id: 'j2', sloid: 'j2', pos: coord(J2) });
  J.requay(S.journey.steps, () => { JS.syncEnds(S.journey.steps); R.refineWalks(S.journey.req, true); });
  await settle();
  const again = asked[asked.length - 1], depNow = (dep + 120) * 1000;
  check(asked.length === 2 && Math.abs(ll(again.req.from!.pos as Coord)[0] - start[0]) < 1e-7 && Math.abs(ll(again.req.from!.pos as Coord)[1] - start[1]) < 1e-7 && again.req.to!.quay === 'j2',
    `asked again from where the new way begins to the new stop (${asked.length} requests, to ${again.req.to!.quay})`);
  check(again.req.time === Math.floor(clock / 1000) && Math.abs(again.req.limitS! - (depNow - clock) / 1000) <= 1, `at the time asked, within the ${again.req.limitS} s until the bus`);
  const end = ch.lines[ch.lines.length - 1];
  check(JSON.stringify(ch.walked) === walkedBefore && !!ch.reroute && G.lengthKm([end[end.length - 1], J2]) < 0.001, 'the part walked as it was, the way on to the new stop');
  // on the bus from there: a delay of it later does not move when you got to the change's end
  for (const [e, n] of [[150, 60], [300, 60], [300, 40]]) await fix(e, n, t += 60);
  // a stay of 15 min asked at the station walked to (the via st:j: after the change's walk), GPS within 30 m of it from
  // the fix 20 m short of it on: it counts from getting there, not from getting off the bus before (arr), nor from now
  // (the eta, which follows each fix there)
  const thereAt = (ch as { got?: { at: number } }).got?.at;
  S.journey.via = { title: 'J', lngLat: J2, kanteId: 'st:j', stayS: 900 };
  await fix(300, 41, t += 240);
  const stayed = JS.spareOf(ch).s;
  check(thereAt != null && thereAt >= (t - 300) * 1000 && thereAt < (t - 240) * 1000 && (ch as { got?: { at: number } }).got?.at === thereAt && Math.round(stayed) === Math.round((depNow - thereAt - 900000) / 1000),
    `at the via station walked to: the stay from getting there (${stayed.toFixed(0)} s to spare, ${thereAt == null ? 'not there' : (t * 1000 - thereAt) / 1000 + ' s there'})`);
  // GPS jumping there: a fix 40 m off it, 40 m back along the way to it; one 160 m off; back: still there since then
  const there = () => (ch as { got?: { at: number } }).got?.at;
  await fix(270, 60, t += 5);
  // (Replan, and "Update route" on board: the stay left from getting there, as the card counts it, not all of it again)
  const left = Math.ceil((900 - (clock - thereAt!) / 1000) / 60) * 60, replan = TR.viaForReplan().via, onBoard = TR.viaOnBoard().via;
  check(replan?.stayS === left && onBoard?.stayS === left, `GPS jumped 36 m from it, 50 m back along the way: Replan asks the stay left, ${left} s (${replan?.stayS}; on board ${onBoard?.stayS})`);
  for (const [e, n] of [[280, 75], [300, 200], [300, 41]]) await fix(e, n, t += 5);
  check(there() === thereAt && Math.round(JS.spareOf(ch).s) === Math.round(stayed), `GPS jumping off it and back: the stay still from getting there (${JS.spareOf(ch).s.toFixed(0)} s to spare)`);
  // about the station, 160 m and more off it for 30 s (a big one), then 40 m beside it and back: there since then, the
  // stay not begun again
  for (const n of [200, 205, 210, 215]) await fix(300, n, t += 10);
  check(there() === thereAt, `160 m off it for 30 s: still there since then (${there() == null ? 'not there' : (there()! - thereAt!) / 1000 + ' s later'})`);
  await fix(340, 40, t += 30);
  await fix(300, 41, t += 30);
  check(there() === thereAt && Math.round(JS.spareOf(ch).s) === Math.round(stayed), `40 m beside it, back at it: still from getting there (${JS.spareOf(ch).s.toFixed(0)} s to spare)`);
  // GPS gone 2 min into the stay (no fix since): Replan the stay left from getting there still, not all of it
  clock += 120000;
  const leftNow = Math.ceil((900 - (clock - there()!) / 1000) / 60) * 60;
  check(TR.viaForReplan().via?.stayS === leftNow && !TR.viaForReplan().reached, `GPS gone 2 min into the stay: Replan asks the stay left, ${leftNow} s (${TR.viaForReplan().via?.stayS})`);
  // …and its platform moved 200 m (the walk there drawn to it at once, its way still to be asked for): you were at the
  // via all the same, the stay left
  const toJ = ch.lines;
  ch.lines = [[toJ[0][0], at(300, 240)]];
  check(TR.viaForReplan().via?.stayS === leftNow, `GPS gone, the walk's end moved 200 m: Replan asks the stay left (${TR.viaForReplan().via?.stayS})`);
  // …then GPS at that new end (got there, later): the stay still from getting into the station (kept with the via), and
  // the time to spare from the stay over or the walk on to it, whichever is later, not the stay from that platform
  const wasGot = (ch as { got?: object }).got;
  (ch as { got?: object }).got = { at: clock, ll: at(300, 240) };
  const kept7 = (S.journey.via as { at?: number }).at;
  check(kept7 === thereAt && TR.viaForReplan().via?.stayS === leftNow && Math.round(JS.spareOf(ch).s) === Math.round((depNow - Math.max(thereAt! + 900000, clock)) / 1000),
    `…GPS then at that new end: the stay left from getting into the station still (${TR.viaForReplan().via?.stayS}), ${JS.spareOf(ch).s.toFixed(0)} s to spare`);
  (ch as { got?: object }).got = wasGot;
  ch.lines = toJ;
  S.journey.via = null;
  const eta = ch.reroute!.eta;
  clock = depNow + 20000;
  await fix(300, 10, depNow / 1000 + 20);
  await fix(300, -40, depNow / 1000 + 30);
  next.dep = next.aimedDep! + 180;
  R.refineWalks(S.journey.req, true);
  await settle();
  check(S.tracking.track!.i === 2 && ch.reroute!.eta === eta, `on the bus (step ${S.tracking.track!.i}): the change's end stays (${((ch.reroute!.eta - eta) / 1000).toFixed(0)} s moved)`);
}

console.log('8. "Off the route" is not held back for good, nor taken back for a retry');
{
  // fixes 12 s apart, 60 m off the way: never two within 10 s, so never made sure of; said within 15 s all the same
  await show();
  walkAnswer = async (req) => engineWalk(req);
  for (let e = 0; e <= 60; e += 6.5) await fix(e, 0, NOW + e / 1.3);
  let t = NOW + 60 / 1.3;
  const sparse: Shown[] = [];
  for (let k = 0; k < 4; k++) sparse.push(await fix(60 + 15 * k, 60, t += 12));
  check(asked.length === 0 && sparse.slice(2).every((f) => f.live.startsWith('Off the route')), `said by the third fix 24 s on: ${sparse.map((f) => `"${f.live.slice(0, 13)}"`).join(', ')}`);
}
{
  // the engine finds you on no way: once said, it stays said through the retries 20 s on and after
  await show();
  walkAnswer = async (req) => engineWalk(req, { approxStart: 1 });
  const { t } = await walkOff(NOW, 56);
  let tt = t;
  const later: Shown[] = [];
  for (let k = 0; k < 45; k++) later.push(await fix(60 + k * 1.3, 58, ++tt));
  check(asked.length >= 2 && later.every((f) => f.live.startsWith('Off the route')), `${asked.length} requests, "Off the route" at every fix after (${later.filter((f) => !f.live.startsWith('Off')).length} not)`);
}

console.log('9. back on the way before the answer comes: it is dropped');
{
  await show();
  let resolve: (w: Walk) => void = nothing;
  walkAnswer = () => new Promise((r) => { resolve = (w) => r(w); });
  const before = step0().lines;
  const { t } = await walkOff(NOW, 46);
  const req = asked[0] && asked[0].req;
  await fix(60, 20, t + 15);
  await fix(64, 5, t + 26); // back on the walk's street
  if (req) resolve(engineWalk(req));
  await settle();
  check(!!req && step0().lines === before && !step0().walked, 'the walk as it was');
}

console.log('10. the first fix off the way short of the off-route tolerance, the next ones beyond it');
{
  await show();
  walkAnswer = async (req) => engineWalk(req);
  for (let e = 0; e <= 60; e += 6.5) await fix(e, 0, NOW + e / 1.3);
  const t = NOW + 60 / 1.3;
  // 38 m off (counted, short of the 45 m tolerance), then three fixes a second apart 46 to 47 m off (9 m on)
  const shown = [await fix(60, 38, t + 10), await fix(60, 46, t + 11), await fix(60, 46.5, t + 12), await fix(60, 47, t + 13)];
  check(asked.length === 1 && shown.every((f) => !f.live.startsWith('Off the route')), `asked by the third fix beyond it (${asked.length} request)`);
}

console.log('11. walking all the way: the arrival follows the new way');
{
  NOW = Math.max(NOW, Math.floor(clock / 1000)) + 3600;
  const END = at(300, 0);
  const leg = walkLeg(WalkKind.DIRECT, [at(0, 0), at(100, 0), at(200, 0), END], point(at(0, 0)), point(END), NOW, 230);
  await showPlan({ journeys: [], walkOnly: { id: 'w', dep: NOW, arr: NOW + 230, durationS: 230, transfers: 0, walkS: 230, walkM: 300, legs: [leg] } }, END, 'Kunsthaus');
  asked.length = 0;
  walkAnswer = async (req) => engineWalk(req);
  const { t } = await walkOff(NOW, 50);
  const arrive = S.journey.steps[S.journey.steps.length - 1], st = step0();
  check(asked.length === 1 && !!st.walked && arrive.type === 'arrive', `rerouted (${asked.length} request)`);
  const left = G.lengthKm(st.lines[0]) * 1000 - (50 - en(st.lines[0][0])[1]); // (from the last fix, 50 m up the cross street)
  check(arrive.time === st.reroute!.eta && Math.abs(st.reroute!.eta - (clock + left / 1.3 * 1000)) < 2000,
    `arriving when the last fix and the ${Math.round(left)} m left say (${((arrive.time! - clock) / 1000).toFixed(0)} s on)`);
  const on = await fix(150, 60, t + 100);
  check(on.live.startsWith('210 m to Kunsthaus') && Math.abs(arrive.time! - (clock + 210 / 1.3 * 1000)) < 2000, `on along the new way: "${on.live}", arriving ${((arrive.time! - clock) / 1000).toFixed(0)} s on`);
}

// ---- coarse GPS (45 m, 80 m): fixes up to 15 m out either way, the same every run ----
let seed = 3;
const wob = () => { seed = (seed * 16807) % 2147483647; return (seed / 2147483647 - 0.5) * 30; };
const coarse = (e: number, n: number, when: number, accuracy: number) => fix(e + wob(), n + wob(), when, accuracy);

console.log('12. coarse GPS (45 m): onto the parallel street, rerouted all the same, never "Off the route"');
{
  await show();
  walkAnswer = async (req) => engineWalk(req);
  const shown: Shown[] = [];
  let t = NOW;
  for (let e = 0; e <= 60; e += 1.3) shown.push(await coarse(e, 0, ++t, 45));
  for (let n = 0; n <= 60; n += 1.3) shown.push(await coarse(60, n, ++t, 45));
  for (let e = 60; e <= 140; e += 1.3) shown.push(await coarse(e, 60, ++t, 45));
  const req = asked[0] && asked[0].req, [, fn] = req ? en(ll(req.from!.pos as Coord)) : [0, 0];
  check(asked.length === 1 && fn > 35, `one request, from up by the parallel street (${asked.length}, ${fn.toFixed(0)} m north)`);
  check(shown.every((f) => !f.live.startsWith('Off the route')), `never "Off the route" (${shown.filter((f) => f.live.startsWith('Off')).length} fixes)`);
}

console.log('13. coarse GPS (45 m) drifting towards the parallel street while you walk the way: no request');
{
  await show();
  walkAnswer = async (req) => engineWalk(req);
  const shown: Shown[] = [];
  let t = NOW;
  // along the walk's street; for 25 s in the middle the fixes drift 50 m north and back (a street canyon)
  for (let e = 0; e <= 200; e += 1.3) {
    const k = e / 1.3, drift = k > 50 && k < 75 ? 50 * Math.sin(((k - 50) / 25) * Math.PI) : 0;
    shown.push(await coarse(e, drift, ++t, 45));
  }
  check(asked.length === 0, `no request (${asked.length})`);
  check(shown.every((f) => !f.live.startsWith('Off the route')), `never "Off the route" (${shown.filter((f) => f.live.startsWith('Off')).length} fixes)`);
}

console.log('14. GPS coarser than 60 m (80 m): not rerouted, nor "Off the route" 60 m off');
{
  await show();
  walkAnswer = async (req) => engineWalk(req);
  const shown: Shown[] = [];
  let t = NOW;
  for (let e = 0; e <= 60; e += 1.3) shown.push(await coarse(e, 0, ++t, 80));
  for (let n = 0; n <= 60; n += 1.3) shown.push(await coarse(60, n, ++t, 80));
  for (let e = 60; e <= 140; e += 1.3) shown.push(await coarse(e, 60, ++t, 80));
  check(asked.length === 0 && shown.every((f) => !f.live.startsWith('Off the route')), `no request (${asked.length}), never "Off the route"`);
}

console.log('15. waiting at the stop for a bus that is late without the live data saying so: no "Missed", no Replan');
{
  await show();
  walkAnswer = async (req) => engineWalk(req);
  busTrip = null;
  // at the stop; the bus was due 4.5 min ago (by the timetable, already 430 m on): nothing says it has gone
  const wait = await fix(300, 3, DEP + 270);
  check(!wait.live.startsWith('Missed') && wait.live.includes('no departure reported yet'), `still waiting for it ("${wait.live}")`);
  // at the stop, nothing measured: never "Missed", with a forecast or only the timetable, however late
  busTrip = { liveInfo: { state: LiveState.PREDICTED } };
  const fc = await fix(300, 2, DEP + 6 * 60);
  busTrip = null;
  const tt = await fix(300, 3, DEP + 15 * 60);
  check(!fc.live.startsWith('Missed') && !tt.live.startsWith('Missed') && tt.live.includes('no departure reported yet'),
    `at the stop 6 and 15 min after it was due: still waiting ("${fc.live}", "${tt.live}")`);
  // measured leaving the stop: missed 90 s after, "It left at"
  await show();
  busTrip = { liveInfo: { state: LiveState.OBSERVED, observedSeq: 1, observedKind: ObservedKind.DEP } };
  const gone = await fix(300, 3, DEP + 100);
  check(gone.live.startsWith('Missed') && gone.live.includes('It left at'), `at the stop, measured leaving: "${gone.live}"`);
  // still on the way (150 m off), nothing measured: with a forecast missed 3 min after it was due, not 2
  await show();
  busTrip = { liveInfo: { state: LiveState.PREDICTED } };
  check(!(await fix(150, 0, DEP + 120)).live.startsWith('Missed'), 'on the way, with a forecast, 2 min after it was due: not "Missed"');
  const late = await fix(152, 0, DEP + 250);
  check(late.live.startsWith('Missed') && late.live.includes('It was due at'), `on the way, with a forecast, 4 min after: "${late.live}"`);
  // …with only the timetable, 8 min after
  await show();
  busTrip = null;
  check(!(await fix(150, 0, DEP + 7 * 60)).live.startsWith('Missed'), 'on the way, timetable only, 7 min after it was due: not "Missed"');
  const long = await fix(152, 0, DEP + 8 * 60 + 5);
  check(long.live.startsWith('Missed') && long.live.includes('It was due at'), `on the way, timetable only, 8 min after: "${long.live}"`);
  busTrip = null;
}

console.log('16. Replan with a picked start: from it before you are on the trip, from where you are once GPS follows you');
{
  await show();
  const BERN = { title: 'Bern', lngLat: at(-2000, 0) };
  S.journey.dest = { title: 'Kunsthaus', lngLat: PIN };
  S.searchState.tripStart = BERN;
  replans.length = 0;
  // a fix far from the trip: GPS on, not following it (tracking.ts keeps no track for a trip from elsewhere)
  clock = NOW * 1000;
  LOC.onPosition({ coords: { longitude: at(0, 900)[0], latitude: at(0, 900)[1], accuracy: 10 }, timestamp: clock });
  await settle();
  LL.replan();
  check(S.tracking.track === null && replans[0] === BERN && S.searchState.tripStart === BERN, 'not on the trip yet: replanned from the picked start');
  // on the walk to the stop: followed, so replanned from your position and the picked start is gone
  await fix(100, 0, NOW + 100 / 1.3);
  LL.replan();
  check(replans[1] === null && S.searchState.tripStart === null, 'followed by GPS: replanned from where you are');
}

{
  console.log('the via station: the change there, else the ride that has it among its stops');
  const call = (id: string) => ({ quay: { stationId: id } });
  const steps = [{ type: 'walk' }, { type: 'ride', s: { stops: [call('st:a'), call('st:v'), call('st:b')] } },
    { type: 'change', prev: { to: call('st:b') }, next: { from: call('st:b') } }, { type: 'ride', s: { stops: [call('st:b'), call('st:c')] } },
    { type: 'walk', final: true }, { type: 'arrive' }];
  check(JSON.stringify(JS.viaStep(steps, 'st:v')) === '{"i":1,"k":1}', 'passed seated: the ride, and the stop in it');
  check(JSON.stringify(JS.viaStep(steps, 'st:b')) === '{"i":2}', 'changed at: the change');
  check(JSON.stringify(JS.viaStep(steps, 'st:a')) === '{"i":1,"k":0}', 'walked to from the start: the first ride, boarded there');
  check(JSON.stringify(JS.viaStep(steps, 'st:c')) === '{"i":3,"k":1}', 'walked on from to the destination: the last ride, left there');
  check(JS.viaStep(steps, 'st:x') === null, 'not on it: none');
  const through = [{ type: 'ride', s: { stops: [call('st:a'), call('st:b')] } },
    { type: 'change', prev: { to: call('st:b') }, next: { from: call('st:d') }, engineWalks: [{ to: call('st:w') }, { to: call('st:d') }] },
    { type: 'ride', s: { stops: [call('st:d'), call('st:e')] } }, { type: 'arrive' }];
  check(JSON.stringify(JS.viaStep(through, 'st:w')) === '{"i":1}', 'walked through between two rides: the change');
  const skipped = [{ type: 'ride', s: { stops: [call('st:a'), { ...call('st:v'), skipped: true }, call('st:b')] } }, { type: 'arrive' }];
  check(JS.viaStep(skipped, 'st:v') === null, 'its stop skipped today (live): the journey goes through it no more');
  // where the journey's chain of badges puts the via's ring (sheet-content.ts)
  const mark = (station: string) => { S.journey.via = { kanteId: station, stayS: 0 }; const m = JS.viaMark(steps); S.journey.via = null; return JSON.stringify(m); };
  check(mark('st:v') === '{"i":1,"seated":true,"after":true}', 'passed seated: on the ride\'s badge, no arrow between');
  check(mark('st:a') === '{"i":1,"seated":false,"after":false}' && mark('st:c') === '{"i":3,"seated":false,"after":true}',
    'boarded there: before the ride; left there: after it');
  check(mark('st:b') === '{"i":2,"seated":false,"after":false}' && mark('st:x') === 'null', 'changed at: before the change; not on it: none');

  console.log('past the via station (a replan, a journey from on board, then go without it)');
  // the seated ride's stops 1.1 km apart along its line (st:v the middle one: at 1.11 km)
  const line: LngLat[] = [[0, 0], [0.01, 0], [0.02, 0]];
  Object.assign(steps[1], { path: line, stops: line, stopIdx: [0, 1, 2], pathIdx: [0, 1, 2] });
  Object.assign(steps[3], { path: [line[0], line[1]], stops: [line[0], line[1]], stopIdx: [0, 1], pathIdx: [0, 1] });
  const past = (station: string, i: number, kmIn = 0) => JS.viaNow(steps, station, 0, { i, kmIn }).behind;
  check(!past('st:v', 0) && !past('st:v', 1, 0.5) && !past('st:v', 1, 1.0), 'passed seated: ahead before its stop');
  check(past('st:v', 1, 1.1) && past('st:v', 1, 1.5) && past('st:v', 3), 'passed seated: behind from its stop on');
  check(!past('st:b', 1, 2.2) && !past('st:b', 2, 0.1) && !past('st:b', 3), 'changed at: ahead until the change there is over, and waiting for the ride on');
  check(!past('st:b', 3, 0.1) && past('st:b', 3, 0.15) && past('st:b', 4), 'changed at: behind once the ride on from it has moved off (100 m on: not GPS along the platform)');
  check(!past('st:a', 0, 0.5) && !past('st:a', 1) && !past('st:a', 1, 0.02) && !past('st:a', 1, 0.08) && past('st:a', 1, 0.15) && past('st:a', 3),
    'boarded there: ahead on the walk to it and waiting there, behind once the ride has moved off it');
  check(!past('st:c', 3, 99) && !past('st:c', 4), 'left there: ahead until the ride there is over, and GPS snapped past it no sign it is');
  Object.assign(steps[3], { t1: 1, got: { at: 1, ll: line[1] } }); // (its time: set below)
  check(past('st:c', 4), 'left there, the tracker having had you off the ride: behind (no stay)');
  delete (steps[3] as { got?: object }).got;
  check(!past('st:x', 4) && !JS.viaNow(steps, 'st:b', 0, null).behind, 'not on the journey, or no place on it: not behind');

  console.log('the stay left at the via station, once there (a replan there counts only that)');
  const T = 1_800_000_000_000, MIN = 60000;
  Object.assign(steps[0], { t0: T - 10 * MIN, t1: T, lines: [[[0, -0.01], [0, 0]]] });
  Object.assign(steps[1], { t0: T + 30 * MIN, t1: T + 60 * MIN });
  Object.assign(steps[2], { t0: T + 60 * MIN, t1: T + 65 * MIN, walkMin: 5 });
  Object.assign(steps[3], { t0: T + 95 * MIN, t1: T + 120 * MIN });
  const left = (station: string, i: number, now: number) => JS.viaNow(steps, station, 1800, { i, kmIn: 0 }, now).stayS;
  const got = (k: number, at: number, ll: LngLat) => { (steps[k] as { got?: object }).got = { at, ll }; };
  // (there by the timetable alone, not by GPS: `at`, not `sure`; the stay is all of it still)
  const there = (station: string, i: number | null, now: number) => {
    const s = JS.viaNow(steps, station, 1800, i == null ? null : { i, kmIn: 0 }, now);
    return s.sure ? -1 : s.at;
  };
  check(left('st:a', 0, T + 20 * MIN) === 1800 && left('st:a', 1, T + 20 * MIN) === 1800 && there('st:a', 0, T + 20 * MIN) === null && there('st:a', 1, T + 20 * MIN) === T,
    'walked to, GPS never at the walk\'s end: on it past its time, not there; past it, there by its time, by the timetable alone: all of the stay');
  (steps[0] as { seen?: number }).seen = T + 15 * MIN; // (a fix had you short of it at T+15)
  check(there('st:a', 1, T + 20 * MIN) === T + 15 * MIN && there('st:a', null, T + 20 * MIN) === T + 15 * MIN && left('st:a', 1, T + 20 * MIN) === 1800,
    '…GPS last short of it at T+15: there no sooner, GPS gone too; all of the stay');
  delete (steps[0] as { seen?: number }).seen;
  got(0, T, [0, 0]);
  check(left('st:a', 0, T - 5 * MIN) === 1800 && left('st:a', 1, T + 20 * MIN) === 600 && left('st:a', 1, T + 45 * MIN) === 0,
    'walked to, GPS having had you at the walk\'s end: from then, to nothing');
  check(JS.viaNow(steps, 'st:a', 1800, null, T + 20 * MIN).stayS === 600, '…GPS gone since: the same');
  const justNow = JS.viaNow(steps, 'st:a', 1800, { i: 1, kmIn: 0 }, T);
  check(justNow.sure && justNow.at === T && justNow.stayS === 1800, `…GPS having had you there this very moment: there, sure, from now (${justNow.at != null ? justNow.at - T : '-'}, ${justNow.sure})`);
  (steps[0] as { got?: object }).got = { at: T, ll: [0, 0], guess: true }; // (tracking.ts gotAndSeen(): GPS on the step after it)
  const guessed = JS.viaNow(steps, 'st:a', 1800, { i: 1, kmIn: 0 }, T + 20 * MIN);
  check(guessed.at === T && !guessed.sure && guessed.stayS === 1800, `…only a guess (GPS on the step after it, never at it): there for the question, not sure, all of the stay (${guessed.stayS})`);
  got(0, T, [0, 0]);
  (steps[0] as unknown as { lines: LngLat[][] }).lines = [[[0, -0.01], [0, 0.002]]];
  check(left('st:a', 1, T + 20 * MIN) === 600, '…the walk now ending elsewhere (its platform moved): at the via all the same, from then');
  // got there by GPS at T+5, kept with the via; this journey (an earlier one, GPS gone) has it there sooner: the kept one stands
  const k5 = JS.viaNow(steps, 'st:a', 1800, null, T + 20 * MIN, null, T + 5 * MIN);
  check(k5.at === T + 5 * MIN && k5.stayS === 900, `…kept from T+5, this journey there at T: from T+5 (${k5.at != null ? (k5.at - T) / MIN : '-'}, ${k5.stayS} s left)`);
  check(left('st:b', 1, T + 80.5 * MIN) === 1800 && there('st:b', 1, T + 80.5 * MIN) === null && left('st:b', 2, T + 80.5 * MIN) === 1800 && there('st:b', 2, T + 80.5 * MIN) === T + 60 * MIN,
    'changed at, GPS never at the ride\'s end: on it (late), not there; past it, by its time: all of the stay');
  (steps[1] as { seen?: number }).seen = T + 70 * MIN;
  check(there('st:b', 2, T + 80.5 * MIN) === T + 70 * MIN && left('st:b', 2, T + 80.5 * MIN) === 1800, '…GPS on it at T+70 (10 min late, the live times not knowing): from then, all of it');
  delete (steps[1] as { seen?: number }).seen;
  got(1, T + 60 * MIN, line[2]);
  check(left('st:b', 2, T + 80.5 * MIN) === 600 && left('st:b', 1, T + 59 * MIN) === 1800 && JS.viaNow(steps, 'st:b', 1800, null, T + 80.5 * MIN).stayS === 600,
    '…once it had: from getting off there, to the minute up, GPS gone too');
  check(left('st:c', 3, T + 125 * MIN) === 1800 && left('st:c', 4, T + 125 * MIN) === 1800 && there('st:c', 4, T + 125 * MIN) === T + 120 * MIN,
    'left there: on the ride past its time (late), all of it; past it, by its time: all of it');
  got(3, T + 120 * MIN, line[1]);
  check(left('st:c', 4, T + 125 * MIN) === 1500 && left('st:c', 3, T + 110 * MIN) === 1800, '…once it had: from its arrival');
  check(left('st:v', 1, T + 50 * MIN) === 1800, 'passed seated: as asked');
  // left there, the walk on from it leaving after the stay: still there (a few steps into the station) until it does
  Object.assign(steps[4], { t0: T + 150 * MIN, engineWalks: [{ waitS: 1800 }] });
  const atC = { i: 4, kmIn: 0.04 };
  check(!JS.viaNow(steps, 'st:c', 1800, atC, T + 130 * MIN).behind && JS.viaNow(steps, 'st:c', 1800, atC, T + 150 * MIN).behind, 'left there: behind once the stay is over');
  check(JS.viaNow(steps, 'st:c', 1800, atC, T + 130 * MIN).stayS === 1200, 'left there: the stay counted down in the walk on from it too');
  check(!JS.viaNow(steps, 'st:c', 1800, { i: 4, kmIn: 0.3 }, T + 130 * MIN, [0.0101, 0]).behind && JS.viaNow(steps, 'st:c', 1800, { i: 4, kmIn: 0.1 }, T + 130 * MIN, [0.0131, 0]).behind,
    '…on the walk on, 11 m from where the ride got you there (however far along it: a guessed bit), not behind; 340 m (a station\'s): behind');
  // the ride 10 min late, the live times not knowing: from when the tracker had you at its end
  (steps[3] as { got?: { at: number } }).got!.at = T + 130 * MIN;
  check(JS.viaNow(steps, 'st:c', 1800, atC, T + 135 * MIN).stayS === 1500, `…late, the live times not knowing: from getting there (${JS.viaNow(steps, 'st:c', 1800, atC, T + 135 * MIN).stayS})`);
  delete (steps[4] as { engineWalks?: object }).engineWalks;
  for (const k of [0, 1, 3]) delete (steps[k] as { got?: object }).got;
  // planned again while there: the journey starts with the ride boarded there (no walk to it)
  const fromVia = [{ type: 'ride', s: { stops: [call('st:a'), call('st:b')] }, t0: T + 30 * MIN, t1: T + 60 * MIN,
    path: line, stops: line, stopIdx: [0, 1], pathIdx: [0, 2] }, { type: 'arrive' }];
  check(!JS.viaNow(fromVia, 'st:a', 1200, { i: 0, kmIn: 0 }).behind, 'planned again there, waiting for the ride: not behind');
  const fv = JS.viaNow(fromVia, 'st:a', 1200, { i: 0, kmIn: 0 }, T + 15 * MIN);
  check(JS.viaNow(fromVia, 'st:a', 1200, { i: 0, kmIn: 0 }, T + 5 * MIN).stayS === 1200 && fv.at === T + 10 * MIN && !fv.sure && fv.stayS === 1200,
    'planned again there: there by its ride\'s departure less the stay, by the timetable alone: all of it');

  console.log('the stay at a via change is not time to spare');
  const chg = { type: 'change', prev: { to: { ...call('st:b'), arr: T / 1000 } }, next: { from: { ...call('st:b'), dep: T / 1000 + 1800 } }, walkS: 120, walkMin: 2 };
  check(JS.spareOf(chg).s === 1680, 'no via: the wait less the walk');
  S.journey.via = { kanteId: 'st:b', stayS: 1200 };
  check(JS.spareOf(chg).s === 480, `the via there: less its stay too (${JS.spareOf(chg).s})`);
  // there before by GPS (10 min before getting off here: kept with it): less only the stay left by then
  S.journey.via = { kanteId: 'st:b', stayS: 1200, at: T - 10 * MIN };
  check(JS.spareOf(chg).s === 1080, `got there 10 min before: less the 600 s left of its stay (${JS.spareOf(chg).s})`);
  S.journey.via = null;

  // …and the walk on from it to the destination leaves after the stay
  const ride = { from: { dep: T / 1000 }, to: { arr: T / 1000 + 600 } };
  const tail = [{ type: 'ride', s: ride }, { type: 'walk', final: true, from: ride, walkS: 300, min: 5, engineWalks: [{ waitS: 1800 }] }, { type: 'arrive' }] as Foot[];
  JS.applyLiveTimes(tail);
  check(tail[1].t0 === T + 40 * MIN && tail[2].time === T + 45 * MIN, `the walk on from it after the stay (${tail[1].t0! - T}, ${tail[2].time! - T})`);

  console.log('a via place, walked to and on from (WalkKind.TO_VIA, FROM_VIA: buildSteps())');
  const pv = [{ type: 'ride', s: { stops: [call('st:a'), call('st:b')] }, t0: T, t1: T + 20 * MIN },
    { type: 'walk', via: 'to', t0: T + 20 * MIN, t1: T + 25 * MIN, lines: [[[0, -0.002], [0, 0]]] }, { type: 'walk', via: 'from', t0: T + 55 * MIN, t1: T + 60 * MIN },
    { type: 'ride', s: { stops: [call('st:c'), call('st:d')] }, t0: T + 65 * MIN, t1: T + 90 * MIN }, { type: 'arrive' }];
  check(JSON.stringify(JS.viaStep(pv)) === '{"i":1,"walk":"to"}' && JSON.stringify(JS.viaStep(pv, 'st:b')) === '{"i":1,"walk":"to"}',
    'by the walk to it, whatever station it is near');
  check(JSON.stringify(JS.viaStep([pv[0], pv[2], pv[3]])) === '{"i":1,"walk":"from"}', 'a ride left you there: by the walk on from it');
  check(JS.viaStep([pv[0], pv[3]]) === null, 'neither walk: it goes there no more');
  Object.assign(pv[3], { path: [[0, 0], [0, 0.01]], stops: [[0, 0], [0, 0.01]], stopIdx: [0, 1], pathIdx: [0, 1] });
  const pvAt = (i: number, kmIn: number, at: number, here: LngLat | null = null) => JS.viaNow(pv, undefined, 1800, { i, kmIn }, T + at * MIN, here);
  // GPS snapped onto the walk on from it (along the street the walk there came by), never at the walk there's end:
  // there by its time (T+25), no sooner than GPS last had you short of it (T+38): the stay from then
  (pv[1] as { seen?: number }).seen = T + 38 * MIN;
  check(!pvAt(2, 0, 38).behind && pvAt(2, 0, 38).stayS === 1800 && pvAt(2, 0, 40).at === T + 38 * MIN && !pvAt(2, 0, 40).sure && pvAt(2, 0, 40).stayS === 1800
    && !pvAt(2, 0.2, 57).behind && pvAt(3, 0, 60).behind,
    'GPS snapped onto the walk on from it, last short of the place at T+38: there from then, not before (no sign of it: all of the stay); not past it, until past the walk on');
  check(pvAt(2, 0, 68).behind, '…the stay from then over: behind');
  delete (pv[1] as { seen?: number }).seen;
  check(pvAt(3, 0.15, 60).behind, '…on board the ride on from it, moved off: past it');
  const pvGot = { at: T + 25 * MIN, ll: [0, 0] };
  (pv[1] as { got?: object }).got = pvGot;
  check(!pvAt(1, 0.1, 22).behind && !pvAt(1, 0.4, 40).behind && !pvAt(2, 0, 40).behind, 'got there: ahead on the walk to it, and there while the stay lasts');
  check(pvAt(2, 0, 55).behind && pvAt(2, 0.1, 40, [0, 0.002]).behind && pvAt(3, 0, 40).behind, '…behind once its stay is over, 220 m from it on the walk on, or past that walk');
  check(!pvAt(2, 0.15, 40, [0, 0.0002]).behind, '…back at it, 150 m along the walk on (a bit of it guessed, rerouted from 100 m off): not behind');
  check(pvAt(1, 0, 22).stayS === 1800 && pvAt(2, 0, 35).stayS === 1200 && pvAt(2, 0, 56).stayS === 0 && JS.viaNow(pv, undefined, 1800, null, T + 35 * MIN).stayS === 1200,
    '…the stay counted from getting there, GPS gone too');
  (pv[1] as unknown as { lines: LngLat[][] }).lines = [[[0, -0.002], [0, 0.002]]];
  check(pvAt(2, 0, 35).stayS === 1200, '…the walk there moved to end elsewhere: there all the same, from then');
  (pv[1] as unknown as { lines: LngLat[][] }).lines = [[[0, -0.002], [0, 0]]];
  delete (pv[1] as { got?: object }).got;
  const byRide = JS.viaNow([pv[0], pv[2], pv[3]], undefined, 1800, { i: 1, kmIn: 0 }, T + 30 * MIN);
  check(JS.viaNow([pv[0], pv[2], pv[3]], undefined, 1800, { i: 0, kmIn: 0.1 }, T + 30 * MIN).stayS === 1800
    && byRide.at === T + 20 * MIN && !byRide.sure && byRide.stayS === 1800, 'left there by a ride: on it, not there; past it, by its time: all of the stay');
  check(!JS.viaNow([pv[0], pv[2], pv[3]], undefined, 1800, { i: 1, kmIn: 0.153 }, T + 30 * MIN, [0, 0.002]).behind,
    '…GPS snapped onto the walk on from it, 153 m along (beside the ride\'s line, still on board): not behind');
  (pv[0] as { got?: object }).got = { at: T + 20 * MIN, ll: [0, 0] };
  check(JS.viaNow([pv[0], pv[2], pv[3]], undefined, 1800, { i: 1, kmIn: 0 }, T + 30 * MIN).stayS === 1200, '…once it had: from its arrival');
  delete (pv[0] as { got?: object }).got;
  const pa = JS.viaNow([{ type: 'walk', via: 'from', t0: T + 30 * MIN, t1: T + 35 * MIN }, { type: 'arrive' }], undefined, 1200, { i: 0, kmIn: 0 }, T + 15 * MIN);
  check(pa.at === T + 10 * MIN && !pa.sure && pa.stayS === 1200, 'planned again there: there by the walk on\'s start less the stay, by the timetable alone: all of it');
  // the walk to it follows the ride's live arrival, and the walk on from it the whole stay after that: the arrival too
  S.journey.via = { title: 'Pin', lngLat: [7.5, 46.9], stayS: 1800 };
  const late = { from: { dep: T / 1000 }, to: { arr: T / 1000 + 1500 } };
  const tv = [{ type: 'ride', s: late }, { type: 'walk', via: 'to', from: late, walkS: 300, min: 5, engineWalks: [{}] },
    { type: 'walk', via: 'from', final: true, from: null, t0: T + 55 * MIN, t1: T + 60 * MIN, min: 5 }, { type: 'arrive' }] as unknown as Foot[];
  JS.applyLiveTimes(tv);
  check(tv[1].t0 === T + 25 * MIN && tv[1].t1 === T + 30 * MIN && tv[2].t0 === T + 60 * MIN && tv[3].time === T + 65 * MIN,
    `5 min late: there 5 min later, on from it the stay after that, arriving 5 min later (${(tv[1].t1! - T) / MIN}, ${(tv[2].t0! - T) / MIN}, ${(tv[3].time! - T) / MIN})`);
  // there long before (an hour ago, kept with it: a trip back through it later): its stay over, on from it no sooner
  // than the walk there ends
  (S.journey.via as { at?: number }).at = T - 60 * MIN;
  JS.applyLiveTimes(tv);
  check(tv[2].t0 === tv[1].t1 && tv[2].t0 === T + 30 * MIN, `there an hour before: on from it once the walk there ends (${(tv[2].t0! - T) / MIN} min, the walk there ${(tv[1].t1! - T) / MIN})`);
  delete (S.journey.via as { at?: number }).at;
  JS.applyLiveTimes(tv);
  // rerouted, GPS at the place since T+25 (its eta following each fix there, now T+40): the walk on after the stay
  // from T+25, the arrival with it (not from the eta: 15 min late)
  Object.assign(tv[1], { reroute: { eta: T + 40 * MIN, sPerM: 1 }, lines: [[at(0, -100), at(0, 0)]], got: { at: T + 25 * MIN, ll: at(0, 0) } });
  JS.applyLiveTimes(tv);
  check(tv[2].t0 === T + 55 * MIN && tv[2].t1 === T + 60 * MIN && tv[3].time === T + 60 * MIN,
    `rerouted, there since T+25: on from it at the stay's end, arriving then (${(tv[2].t0! - T) / MIN}–${(tv[2].t1! - T) / MIN}, ${(tv[3].time! - T) / MIN})`);
  // on from it to a ride, 2 min to spare as planned: at the stop when the engine has it there, unless the stay ends later
  const r1 = { from: { dep: T / 1000 }, to: { arr: T / 1000 + 1200 }, legs: [] };
  const r2 = { from: { dep: T / 1000 + 62 * 60, quay: { stationName: 'Zytglogge' } }, to: { arr: T / 1000 + 90 * 60 }, line: { name: 'B9' }, legs: [] };
  const on = [{ type: 'ride', s: r1 }, { type: 'walk', via: 'to', from: r1, walkS: 300, min: 5 },
    { type: 'walk', via: 'from', walkS: 300, min: 5, t0: T + 55 * MIN, t1: T + 60 * MIN, engineWalks: [{ arr: T / 1000 + 3600 }] },
    { type: 'ride', s: r2 }, { type: 'arrive' }] as unknown as Foot[];
  (on[2] as { nextRide?: object }).nextRide = on[3];
  JS.applyLiveTimes(on);
  check(on[2].t0 === T + 55 * MIN && on[2].t1 === T + 60 * MIN && JS.viaSpareOf(on, 2)?.s === 120 && JS.viaSpareOf(on, 2)?.level === 'ok',
    `on time: as planned, 2 min to spare (${JS.viaSpareOf(on, 2)?.s})`);
  // rerouted there, GPS there since T+25 (its eta following each fix there, now T+40): the walk on timed from the stay
  // from T+25, as the time to spare is
  Object.assign(on[1], { reroute: { eta: T + 40 * MIN, sPerM: 1 }, lines: [[at(0, -100), at(0, 0)]], got: { at: T + 25 * MIN, ll: at(0, 0) } });
  JS.applyLiveTimes(on);
  check(on[2].t0 === T + 55 * MIN && on[2].t1 === T + 60 * MIN && JS.viaSpareOf(on, 2)?.s === 120,
    `rerouted, there since T+25: the walk on ${(on[2].t0! - T) / MIN}–${(on[2].t1! - T) / MIN}, ${JS.viaSpareOf(on, 2)?.s} s to spare`);
  // …there since T+30 (missed by 3 min): said while the stay runs, not once it is over and its ride gone, the eta
  // there going on all the same (T+63 + a minute)
  Object.assign(on[1], { reroute: { eta: T + 64 * MIN, sPerM: 1 }, got: { at: T + 30 * MIN, ll: at(0, 0) } });
  JS.applyLiveTimes(on);
  S.journey.steps = on;
  on.forEach((st) => { if (st.type === 'ride') (st as { path?: LngLat[] }).path ??= []; }); // (no lines: placed by the time)
  S.tracking.geoVersion++;
  S.tracking.track = null; // (no GPS: by the times; at T+63 on the bus 9 by them, its stops none)
  (r2 as { stops?: unknown[] }).stops ??= [];
  const during = LL.liveParts(T + 40 * MIN), after = LL.liveParts(T + 63 * MIN);
  check(JS.viaSpareOf(on, 2)?.level === 'missed' && during?.kind === 'off' && during.parts.join('').startsWith('Not enough time to change at Zytglogge')
    && !(after?.kind === 'off' && after.parts.join('').startsWith('Not enough time')),
    `missed: said during the stay (${during?.parts.join('')}), not after it and its ride (${after ? after.parts.join('') : 'nothing'})`);
  delete (on[1] as { reroute?: object }).reroute;
  delete (on[1] as { got?: object }).got;
  check(JS.viaSpareOf(on, 3) === null && JS.viaSpareOf(on, 1) === null, 'only the walk on from it to a ride counts so');
  r1.to.arr += 300;
  JS.applyLiveTimes(on);
  check(on[2].t0 === T + 60 * MIN && on[2].t1 === T + 65 * MIN && on[2].t0! >= on[1].t1! + 1800000,
    `5 min late: the walk on leaves after the whole stay (${(on[2].t0! - T) / MIN}–${(on[2].t1! - T) / MIN})`);
  check(JS.viaSpareOf(on, 2)?.level === 'missed' && JS.viaSpareOf(on, 2)?.s === -180, `…and its ride is missed, as a change would be (${JS.viaSpareOf(on, 2)?.s})`);
  S.journey.steps = on;
  const head = LL.liveParts(T + 10 * MIN);
  check(head?.kind === 'off' && head.parts.join('').startsWith('Not enough time to change at Zytglogge'), `the live line says so: ${head && head.parts.join('')}`);
  // GPS 5 m past the place, on the walk on from it (300 m), its stay still running (to T+60): still missed, it cannot be made
  const was0 = clock;
  clock = T + 35 * MIN; // (no later: the fixes of the Replan's tests below are not to be older than this one)
  follow = nothing;
  LOC.onPosition({ coords: { longitude: O[0], latitude: O[1], accuracy: 10 }, timestamp: clock });
  follow = () => TR.trackJourney();
  (on[2] as { lines?: LngLat[][] }).lines = [[at(0, 0), at(0, 300)]];
  on.forEach((st) => { if (st.type === 'ride') (st as { path?: LngLat[] }).path ??= []; }); // (the rides with no line: placed by the time)
  S.tracking.geoVersion++;
  S.tracking.track = { i: 2, kmIn: 0.005, km: 0, d: 0, off: false };
  const noSign = LL.liveParts(clock);
  // (GPS had you at the place when the late ride got you there: T+30)
  (on[1] as { got?: object }).got = { at: T + 30 * MIN, ll: at(0, 0) };
  JS.applyLiveTimes(on);
  const justPast = LL.liveParts(clock);
  check(justPast?.kind === 'off' && justPast.parts.join('').startsWith('Not enough time to change at Zytglogge'), `GPS just past the place, its stay running: still missed (${justPast && justPast.parts.join('')})`);
  // on time (2 min to spare as planned): the run or wait counts the 20 min of the stay left, not only the 295 m to walk
  check(noSign?.kind === 'off' && noSign.parts.join('').startsWith('Not enough time to change at Zytglogge'), `…GPS never at the place (snapped onto the walk on): said all the same (${noSign && noSign.parts.join('')})`);
  r1.to.arr -= 300;
  (on[1] as { got?: object }).got = { at: T + 25 * MIN, ll: at(0, 0) }; // (on time: there at T+25)
  JS.applyLiveTimes(on);
  const onTime = LL.liveParts(clock);
  delete (on[1] as { got?: object }).got;
  (on[1] as { seen?: number }).seen = T + 34 * MIN; // (GPS had you short of the place a minute ago, then on the walk on)
  JS.applyLiveTimes(on);
  const unsure = LL.liveParts(clock);
  check(unsure?.kind === 'off' && unsure.parts.join('').startsWith('Not enough time to change at Zytglogge'),
    `…GPS never at the place, short of it a minute ago: there no sooner, the stay from then, its ride missed (${unsure && unsure.parts.join('')})`);
  delete (on[1] as { seen?: number }).seen;
  (on[1] as { got?: object }).got = { at: T + 25 * MIN, ll: at(0, 0) };
  check(onTime?.kind === 'gps' && onTime.rest === `${Math.round(27 * 60 - 1200 - 295 / (4.68 / 3.6))} s spare`, `…on time: the stay left counted (${onTime && onTime.rest})`);
  r1.to.arr += 300;
  delete (on[1] as { got?: object }).got;
  JS.applyLiveTimes(on);
  S.tracking.track = null;
  clock = was0;
  // boarded right at the place walked to (no walk on from it): ride, walk there, ride; 2 min walk, 5 min stay
  S.journey.via = { title: 'Pin', lngLat: [7.5, 46.9], stayS: 300 };
  const a1 = { from: { dep: T / 1000 }, to: { arr: T / 1000 + 10 * 60 }, legs: [] };
  const a2 = { from: { dep: T / 1000 + 20 * 60, quay: { stationName: 'Bahnhof' } }, to: { arr: T / 1000 + 40 * 60 }, line: { name: 'S1' }, legs: [] };
  const direct = [{ type: 'ride', s: a1, path: [] }, { type: 'walk', via: 'to', from: a1, walkS: 120, min: 2 }, { type: 'ride', s: a2, path: [] }, { type: 'arrive' }] as unknown as Foot[];
  JS.applyLiveTimes(direct);
  check(JS.viaSpareOf(direct, 1)?.s === 180 && JS.viaSpareOf(direct, 1)?.level === 'ok', `ride on from the place itself: 3 min to spare (${JS.viaSpareOf(direct, 1)?.s})`);
  // rerouted, GPS at the place since 10:13 (the eta following each fix there, 10:16): the stay from 10:13, 4 min to spare
  Object.assign(direct[1], { reroute: { eta: T + 16 * MIN, sPerM: 1 }, lines: [[at(0, -100), at(0, 0)]], got: { at: T + 13 * MIN, ll: at(0, 0) } });
  JS.applyLiveTimes(direct);
  check(JS.viaSpareOf(direct, 1)?.s === 120, `rerouted, at the place since 10:13: the stay from then (${JS.viaSpareOf(direct, 1)?.s})`);
  delete (direct[1] as { reroute?: object }).reroute;
  delete (direct[1] as { got?: object }).got;
  JS.applyLiveTimes(direct);
  a1.to.arr += 5 * 60; // there at 10:15 (+2 walk, +5 stay: 10:22) for the 10:20
  JS.applyLiveTimes(direct);
  check(JS.viaSpareOf(direct, 1)?.level === 'missed' && JS.viaSpareOf(direct, 1)?.s === -120, `5 min late: missed (${JS.viaSpareOf(direct, 1)?.s})`);
  S.journey.steps = direct;
  const head2 = LL.liveParts(T + 5 * MIN);
  check(head2?.kind === 'off' && head2.parts.join('').startsWith('Not enough time to change at Bahnhof'), `the live line says so: ${head2 && head2.parts.join('')}`);
  // GPS has you on the walk there: still said (no ride of its own to run or wait for)
  const wasClock = clock;
  clock = T + 16 * MIN;
  follow = nothing; // (the fix only turns GPS on: where it has you is set here)
  LOC.onPosition({ coords: { longitude: O[0], latitude: O[1], accuracy: 10 }, timestamp: clock });
  follow = () => TR.trackJourney();
  S.tracking.track = { i: 1, kmIn: 0, km: 0, d: 0, off: false };
  const head3 = LL.liveParts(clock);
  check(head3?.kind === 'off' && head3.parts.join('').startsWith('Not enough time to change at Bahnhof'), `on the walk there by GPS: still said (${head3 && head3.parts.join('')})`);
  S.tracking.track = null;
  // no GPS: the onward ride gone while you are still walking there (there 10:19, the walk to 10:21, it left 10:20)
  a1.to.arr += 4 * 60;
  JS.applyLiveTimes(direct);
  clock = T + 20 * MIN + 30000;
  const head4 = LL.liveParts(clock);
  check(head4?.kind === 'off' && head4.parts.join('').startsWith('Not enough time to change at Bahnhof'), `walking there, its ride gone: still said (${head4 && head4.parts.join('')})`);
  // there (10:21), the stay (to 10:26) running: still said, though its ride has left
  clock = T + 24 * MIN;
  const head5 = LL.liveParts(clock);
  check(head5?.kind === 'off' && head5.parts.join('').startsWith('Not enough time to change at Bahnhof'), `during the stay: still said (${head5 && head5.parts.join('')})`);
  // GPS at the place, its ride measured gone: missed, as at a stop (tracking.ts missedRide(): the ride on from it)
  Object.assign(a2, { legs: [{ from: { seq: 1 } }] });
  busTrip = { liveInfo: { observedSeq: 2, state: LiveState.PREDICTED } };
  clock = T + 21 * MIN + 40000;
  follow = nothing;
  LOC.onPosition({ coords: { longitude: O[0], latitude: O[1], accuracy: 10 }, timestamp: clock });
  follow = () => TR.trackJourney();
  check(TR.missedRide({ i: 1, kmIn: 0 }, clock) === direct[2], 'at the place, its ride measured gone 100 s ago: missed');
  check(TR.missedRide({ i: 1, kmIn: 0 }, T + 20 * MIN + 60000) === null, '…not before the 90 s a measured departure is given');
  busTrip = null;
  Object.assign(a2, { legs: [] });
  clock = wasClock;
  S.journey.steps = on;
  S.journey.via = { title: 'Pin', lngLat: [7.5, 46.9], stayS: 1800 };
  // much later: still on the ride there, the via is not behind (the walk on from it no longer leaves before you arrive)
  r1.to.arr += 3000;
  JS.applyLiveTimes(on);
  check(!JS.viaNow(on, undefined, 1800, { i: 0, kmIn: 0 }, T + 70 * MIN).behind && on[2].t0! > on[0].t1!, 'far later: the walk on leaves after you get there');
  S.journey.via = null;

  console.log('Replan at a via place, its stay running: from there without it, leaving once the stay left is over');
  S.journey.dest = { title: 'Kunsthaus', lngLat: PIN };
  S.searchState.tripStart = null;
  S.tracking.track = null;
  // (the rides with no line: placed by the time; the walk there 250 m)
  S.journey.steps = pv.map((st) => (st.type === 'ride' ? { ...st, path: [] } : st.via === 'to' ? { ...st, lines: [[at(0, -250), at(0, 0)]] } : st)) as unknown as Foot[];
  const was = clock;
  // (from where you are, GPS following you on the walk to it: what the trip has you at is where you are; set after the
  // fix, which the trip's own following would move)
  const onWalk = (off = false, lastOn?: { i: number; kmIn: number }, i = 1) => () => { S.tracking.track = { i, kmIn: 0, km: 0, d: 0, off, ...(lastOn ? { lastOn } : {}) } as Track; };
  const onFrom = onWalk(false, undefined, 2); // (on the walk on from it: past the walk there)
  const replanAt = (via: object, at: number, gps: (() => void) | null = onFrom, fixAt: LngLat = O) => {
    S.journey.via = via; vias.length = 0; clock = T + at * MIN;
    LOC.onPosition({ coords: { longitude: fixAt[0], latitude: fixAt[1], accuracy: 10 }, timestamp: clock });
    S.tracking.track = null;
    gps?.();
    LL.replan();
    return vias;
  };
  const pin = { title: 'Pin', lngLat: [7.5, 46.9], stayS: 1800 };
  const st = { ...pin, kanteId: 'st:b' };
  // ---- no sign of getting there (GPS never at the walk there's end): through it, all of its stay
  check(replanAt(pin, 22, onWalk()).length === 0 && S.journey.query.time === '', 'still walking there: through it, as before');
  check(replanAt(pin, 35, onWalk()).length === 0 && S.journey.query.time === '', 'on the walk there past its time, not near: through it, its whole stay');
  // GPS snapped onto the walk on from it (along the street the walk there came by), 60 m from the walk there's end,
  // having had you short of it a minute ago: there no sooner (its time was T+25), not at it: through it, all of its
  // stay (no sign of getting there: the timetable's guess shortens no stay)
  const short = S.journey.steps[1] as { seen?: number };
  short.seen = T + 34 * MIN;
  check(replanAt(pin, 35, onFrom, at(0, 60)).length === 0 && TR.viaAsked(S.journey.via) === S.journey.via && S.journey.query.time === ''
    && replanAt(st, 35, onFrom, at(0, 60)).length === 0 && TR.viaAsked(S.journey.via)?.stayS === 1800,
    'GPS snapped onto the walk on from it, 60 m from the place, short of it a minute ago: through it, all of its stay');
  delete short.seen;
  // a few metres from it: the engine takes no via at an end, so from there without it (pill.ts startJourney(): the via
  // kept, its stay from now), after the whole stay (the walk there over by the timetable: no more of it)
  const few = replanAt(pin, 35, onFrom, pin.lngLat as LngLat)[0] as (ViaKept & { since?: number }) | undefined;
  check(few?.stayS === 1800 && few.at === undefined && few.since === T + 35 * MIN && TR.viaAtStart(pin.lngLat as LngLat) === T + 65 * MIN
    && TR.viaAtStart(at(0, 20)) === null,
    `GPS a few metres from the place, no sign of getting there: from there, the via kept, no arrival kept, leaving after the whole stay (${TR.viaAtStart(pin.lngLat as LngLat)! - T}); 20 m off, through it`);
  // planned again from the start picked (GPS not on the trip: the timetable's guess of where you are is no more than that)
  const start = { title: 'Start', lngLat: at(0, 0) };
  const fixed = (via: object, gps: (() => void) | null) => { S.searchState.tripStart = start; const v = replanAt(via, 35, gps); S.searchState.tripStart = null; return v; };
  check(fixed(pin, null).length === 0 && S.journey.query.time === '', 'from the start picked, past the via by the timetable: through it, the whole stay');
  check(fixed(st, null).length === 0, '…a via station too: kept, its whole stay');
  check(replanAt(st, 35, onWalk(true, { i: 1, kmIn: 0.24 })).length === 0 && replanAt(st, 35, onWalk(true, { i: 1, kmIn: 0 })).length === 0,
    'off the route, last on it at the end of the walk to a via station, or 250 m before it: its whole stay');
  // GPS following you on the walk to a via station, 220 m still to go, 10 and 31 min after the timetable had you there,
  // or snapped onto its last 10 m: the stay is not counted down, not to nothing either
  const onWalkAt = (kmIn: number) => () => { S.tracking.track = { i: 1, kmIn, km: kmIn, d: 0, off: false } as Track; };
  check(replanAt(st, 35, onWalkAt(0.03)).length === 0 && replanAt(st, 56, onWalkAt(0.03)).length === 0 && replanAt(st, 35, onWalkAt(0.24)).length === 0,
    'on the walk to a via station, past its time, 220 m to go or snapped onto its end: its whole stay');
  check(replanAt(pin, 35, onWalk(true, { i: 0, kmIn: 0 })).length === 0 && S.journey.query.time === '', 'off the route before getting there: through it, the whole stay');
  check(replanAt(pin, 35, onWalk(true)).length === 0 && S.journey.query.time === '', 'off the route, never on it: through it, as the timetable is no guide');
  // ---- GPS had you at the walk there's end at T+25 (walk-reroute.ts there())
  const walkThere = S.journey.steps[1] as { got?: object };
  walkThere.got = { at: T + 25 * MIN, ll: at(0, 0) };
  // (the via kept with when its stay counts from: all of it from T+25, 20 min of it left)
  const left20 = (v: unknown) => (v as ViaKept | undefined)?.stayS === 1800 && (v as ViaKept).at === T + 25 * MIN && TR.viaAsked(v as object)?.stayS === 1200;
  check(left20(replanAt(pin, 35)[0]) && TR.viaAtStart(O) === T + 55 * MIN,
    `got there, GPS on the walk on: 20 min of the stay left, the via kept, from there without it, leaving at ${(TR.viaAtStart(O)! - T) / MIN}`);
  check(left20(replanAt(pin, 35, onWalk())[0]) && TR.viaAtStart(O) === T + 55 * MIN, '…GPS on the walk there: the same');
  check(JSON.stringify(noAt(TR.viaAsked(replanAt(st, 35)[0] as object))) === JSON.stringify({ ...st, stayS: 1200 }) && left20(vias[0]) && S.journey.query.time === '',
    'a via station: through it, the stay left as its stay, as before');
  check(JSON.stringify(noAt(TR.viaAsked(replanAt(st, 35, onWalkAt(0.03))[0] as object))) === JSON.stringify({ ...st, stayS: 1200 }), '…GPS back along the walk there: the stay left all the same');
  // off the route (a wrong stop, a detour): not there now; the via again, with the stay left
  check(JSON.stringify(noAt(TR.viaAsked(replanAt(pin, 35, onWalk(true, { i: 2, kmIn: 0 }))[0] as object))) === JSON.stringify({ ...pin, stayS: 1200 }) && S.journey.query.time === '',
    'off the route after getting there: through it again, the stay left');
  check(JSON.stringify(noAt(TR.viaAsked(replanAt(st, 35, onWalk(true, { i: 1, kmIn: 0 }))[0] as object))) === JSON.stringify({ ...st, stayS: 1200 }), '…a via station: the stay left');

  console.log('a journey from on board (pill.ts: offered, and asked again on "Update route"): the via as a Replan has it');
  const onBoard = (via: object, at: number, gps: () => void, fixAt: LngLat = O) => { S.journey.via = via; clock = T + at * MIN;
    LOC.onPosition({ coords: { longitude: fixAt[0], latitude: fixAt[1], accuracy: 10 }, timestamp: clock }); S.tracking.track = null; gps();
    const v = TR.viaOnBoard(); return v.done ? null : v.via; }; // (done: asked whether it goes, pill.ts accept())
  check(onBoard(pin, 35, onFrom) === null && onBoard(st, 35, onFrom)?.stayS === 1200, 'got there: a place behind you on board; a station, the stay left');
  check(onBoard(st, 60, onFrom) === null, '…a station, its stay over: behind you on board too');
  S.searchState.tripStart = start;
  check(onBoard(pin, 35, onFrom) === null && onBoard(st, 35, onFrom)?.stayS === 1200, '…from a picked start too, once GPS follows you on the trip');
  S.searchState.tripStart = null;
  delete walkThere.got;
  // on another vehicle (off the route), GPS last on the trip on the ride before the via: the timetable's guess has you
  // past it (the stay over at T+55), or 20 min into the stay at T+35; you have not been there
  const beforeIt = onWalk(true, { i: 0, kmIn: 0 }, 0);
  check(onBoard(pin, 60, beforeIt) === pin && onBoard(st, 60, beforeIt) === st, 'the scheduled stay over, last on the trip before the via: through it, its whole stay');
  check(onBoard(pin, 35, beforeIt) === pin && onBoard(st, 35, beforeIt) === st, '…during the scheduled stay: its whole stay, not what the timetable leaves of it');
  check(onBoard(pin, 22, onFrom) === pin && onBoard(st, 22, onFrom) === st, 'GPS snapped onto the walk on from it before its time to get there (T+25): through it, its whole stay');
  // never on the trip by GPS, a vehicle passing the via place: not there for all that
  check(onBoard(pin, 60, onWalk(true), pin.lngLat as LngLat) === pin, 'never on the trip, passing within 30 m of the via place: through it, its whole stay');
  S.searchState.tripStart = start;
  check(onBoard(pin, 60, () => {}) === pin, 'a picked start not left: through it, its whole stay');
  S.searchState.tripStart = null;
  S.tracking.track = null;
  clock = was;
  S.journey.via = null;
}

{
  console.log('the live line on the walk to a via station, short of the walk\'s end: the stay counted once GPS has had you at that end');
  // a 100 m walk to the station st:a (20 m past the walk's end), there at T+10, a 30 min stay, the ride from it at T+45;
  // GPS at T+20, 40 m short of the walk's end, 20 m from the station: near it is no sign you got there
  const T = 1_800_000_000_000 + 100 * 60000, MIN = 60000, here = at(0, 0), station = at(0, 20);
  const ride = { type: 'ride', s: { stops: [{ quay: { stationId: 'st:a' } }, { quay: { stationId: 'st:b' } }], from: { quay: { stationId: 'st:a' }, dep: (T + 45 * MIN) / 1000 },
    to: { quay: { stationId: 'st:b' } }, line: { name: 'S1' }, legs: [] }, t0: T + 45 * MIN, t1: T + 60 * MIN, path: [] };
  const walk = { type: 'walk', lines: [[at(0, -100), at(0, 0)]], t0: T, t1: T + 10 * MIN, nextRide: ride };
  S.journey.steps = [walk, ride, { type: 'arrive' }] as unknown as Foot[];
  S.journey.via = { title: 'A', lngLat: station, kanteId: 'st:a', stayS: 1800 };
  clock = T + 20 * MIN;
  follow = nothing;
  LOC.onPosition({ coords: { longitude: here[0], latitude: here[1], accuracy: 10 }, timestamp: clock });
  follow = () => TR.trackJourney();
  S.tracking.geoVersion++;
  S.tracking.track = { i: 0, kmIn: 0.06, km: 0.06, d: 0, off: false }; // (40 m of the walk left)
  const near = LL.liveParts(clock);
  check(near?.kind === 'gps' && !near.rest, `near it, never at the walk's end: all of the stay to come, no time to spare (${near && near.rest})`);
  // GPS had you at the walk's end at T+10 (back 40 m along it since)
  (walk as { got?: object }).got = { at: T + 10 * MIN, ll: at(0, 0) };
  const lp = LL.liveParts(clock);
  // 25 min to the ride, 20 of the stay left: 5 min less the 40 m
  check(lp?.kind === 'gps' && lp.rest === `${Math.round(25 * 60 - 1200 - 40 / (4.68 / 3.6))} s spare`, `the stay left counted, not all of it (${lp && lp.rest})`);
  S.tracking.track = null;
  S.journey.via = null;
}

{
  console.log('GPS lost on board, 500 m before a via station passed seated: the via kept, not dropped by the timetable');
  // the ride T to T+10 (stops st:a, st:v, st:b at 0, 1.5, 3 km), late: the last fix 1 km along at T+12, the timetable
  // has it at its end; the place shown follows the vehicle 15 s on (tracking.ts ridingPlace()), Replan and on board not
  const T = 1_800_000_000_000 + 300 * 60000, MIN = 60000, stop = (id: string) => ({ quay: { stationId: id } });
  const path = [at(0, 0), at(0, 1500), at(0, 3000)];
  const ride = { type: 'ride', s: { stops: [stop('st:a'), stop('st:v'), stop('st:b')], from: stop('st:a'), to: stop('st:b'), line: { name: 'S1' }, legs: [] },
    stops: path, stopIdx: [0, 1, 2], pathIdx: [0, 1, 2], t0: T, t1: T + 10 * MIN, path };
  S.journey.steps = [ride, { type: 'arrive' }] as unknown as Foot[];
  S.tracking.geoVersion++;
  const via = { title: 'V', lngLat: at(0, 1500), kanteId: 'st:v', stayS: 0 };
  const lost = (s: number) => {
    S.journey.via = via; vias.length = 0; clock = T + 12 * MIN;
    follow = nothing;
    LOC.onPosition({ coords: { longitude: path[0][0], latitude: path[0][1] + 1000 / KY, accuracy: 10 }, timestamp: clock });
    follow = () => TR.trackJourney();
    S.tracking.track = { i: 0, kmIn: 1, km: 1, d: 0, off: false };
    clock += s * 1000;
    const onBoard = TR.viaOnBoard().via;
    LL.replan();
    return { onBoard, replanned: vias.slice() };
  };
  const a = lost(14), b = lost(16);
  check(a.onBoard === via && a.replanned.length === 0, '14 s without a fix: kept');
  check(b.onBoard === via && b.replanned.length === 0, `16 s without a fix: kept, on board and on Replan (${JSON.stringify(b.replanned)})`);
  S.tracking.track = null;
  S.journey.via = null;
}

{
  console.log('a change at a via station made impossible by a late arrival: said until the stay there is over');
  // the S1 into st:b due at T, 20 min late (T+20); a 15 min stay there, a 2 min walk to the S2 at T+30: 420 s short.
  // At T+30 the S2 is due and the S1 long in, but 5 min of the stay are still to come: still not to be made
  const T = 1_800_000_000_000 + 500 * 60000, MIN = 60000, s = T / 1000;
  const b = { stationId: 'st:b', stationName: 'Bahnhof' };
  const s1 = { from: { dep: s - 1200 }, to: { quay: b, arr: s + 1200, aimedArr: s, live: true }, line: { name: 'S1' }, legs: [] };
  const s2 = { from: { quay: b, dep: s + 1800, aimedDep: s + 1800, live: true }, to: { arr: s + 3000 }, line: { name: 'S2' }, legs: [] };
  Object.assign(s2, { stops: [s2.from, s2.to] });
  const r1 = { type: 'ride', s: s1, t0: T - 20 * MIN, t1: T + 20 * MIN, path: [] }, r2 = { type: 'ride', s: s2, t0: T + 30 * MIN, t1: T + 50 * MIN, path: [] };
  S.journey.steps = [r1, { type: 'change', prev: s1, next: s2, walkS: 120, walkMin: 2, t0: T + 20 * MIN, t1: T + 22 * MIN }, r2, { type: 'arrive' }] as unknown as Foot[];
  S.journey.via = { title: 'Bahnhof', lngLat: at(0, 0), kanteId: 'st:b', stayS: 900 };
  S.tracking.track = null;
  const said = (m: number) => { const lp = LL.liveParts(T + m * MIN); return lp?.kind === 'off' && lp.replan === true && lp.parts.join('').startsWith('Not enough time to change at Bahnhof'); };
  check(said(25), 'during the stay, before the S2 is due: said');
  check(said(30) && said(34), 'from the S2\'s departure on, 5 min of the stay still to come: still said, with Replan');
  check(!said(36), 'the stay over: no more');
  // into another station: the S1 into st:a at T (5 min late), 2 min on foot to the via station st:v, 15 min there (to
  // T+17), the S2 from st:v at T+10: missed, and still at T+16, the stay counted from getting to st:v (viaArrival())
  const a = { stationId: 'st:a', stationName: 'Ankunft' }, v = { stationId: 'st:v', stationName: 'Bahnhof' };
  const s3 = { from: { dep: s - 1200 }, to: { quay: a, arr: s, aimedArr: s - 300, live: true }, line: { name: 'S1' }, legs: [] };
  const s4 = { from: { quay: v, dep: s + 600, aimedDep: s + 600, live: true }, to: { arr: s + 1800 }, line: { name: 'S2' }, legs: [] };
  Object.assign(s4, { stops: [s4.from, s4.to] });
  S.journey.steps = [{ type: 'ride', s: s3, t0: T - 20 * MIN, t1: T, path: [] }, { type: 'change', prev: s3, next: s4, walkS: 120, walkMin: 2, t0: T, t1: T + 2 * MIN },
    { type: 'ride', s: s4, t0: T + 10 * MIN, t1: T + 30 * MIN, path: [] }, { type: 'arrive' }] as unknown as Foot[];
  S.journey.via = { title: 'Bahnhof', lngLat: at(0, 0), kanteId: 'st:v', stayS: 900 };
  check(said(12) && said(16), 'a walk into the via station: said until the stay from getting there is over');
  check(!said(18), '…and no longer');
  // the S1 into st:b 5 min late, the live times not knowing (due at T): the tracker had you at its end at T+5; a 15
  // min stay there to T+20, the S2 at T+10: said until T+20, as Replan counts the stay (viaNow()), not T+15
  const s5 = { from: { dep: s - 1200 }, to: { quay: b, arr: s, aimedArr: s, live: true }, line: { name: 'S1' }, legs: [] };
  const s6 = { from: { quay: b, dep: s + 600, aimedDep: s + 600, live: true }, to: { arr: s + 1800 }, line: { name: 'S2' }, legs: [] };
  Object.assign(s6, { stops: [s6.from, s6.to] });
  const late = { type: 'ride', s: s5, t0: T - 20 * MIN, t1: T, path: [], got: { at: T + 5 * MIN, ll: at(0, 0) } };
  const chB = { type: 'change', prev: s5, next: s6, walkS: 0, walkMin: 0, t0: T, t1: T, prevRide: late };
  S.journey.steps = [late, chB, { type: 'ride', s: s6, t0: T + 10 * MIN, t1: T + 30 * MIN, path: [] }, { type: 'arrive' }] as unknown as Foot[];
  S.journey.via = { title: 'Bahnhof', lngLat: at(0, 0), kanteId: 'st:b', stayS: 900 };
  const lateLeft = JS.viaNow(S.journey.steps, 'st:b', 900, null, T + 17 * MIN).stayS;
  check(said(12) && said(17) && lateLeft === 180, `the ride there late, the live times not knowing: said at T+17, 3 min of the stay from the tracked arrival left (${lateLeft} s)`);
  check(!said(21), '…and no longer once that stay is over');
  S.journey.via = null;
}

console.log('17. Replan on a walk to a via place rerouted: its stay, by GPS having had you at its end');
{
  // a walk to a via place rerouted (100 m north, a 15 min stay), Replan by where GPS has you: there only once GPS has
  // had you at its end (`got`), then the stay left from then, with GPS gone too; a few metres from it, from there
  clock = Math.max(clock, LOC.fixTime()) + 60000; // (after the newest fix so far: GPS goes by it)
  const b1 = { from: { dep: clock / 1000 - 900 }, to: { arr: clock / 1000 - 600 }, legs: [] };
  const b2 = { from: { dep: clock / 1000 + 600, quay: { stationName: 'Bahnhof' } }, to: { arr: clock / 1000 + 1800 }, line: { name: 'S1' }, legs: [] };
  const now0 = clock, wk = { type: 'walk', via: 'to', from: b1, walkS: 120, min: 2, lines: [[at(0, 0), at(0, 100)]], reroute: { eta: now0, sPerM: 1 } };
  const rr = [{ type: 'ride', s: b1, path: [] }, wk, { type: 'ride', s: b2, path: [] }, { type: 'arrive' }] as unknown as Foot[];
  JS.applyLiveTimes(rr);
  Object.assign(S.journey, { steps: rr, via: { title: 'Pin', lngLat: at(0, 100), stayS: 900 } });
  S.tracking.geoVersion++;
  const gps = (e: number, n: number, track: object) => {
    follow = nothing; // (where GPS has you on the trip: set here)
    clock += 5000; // (a fix of its own)
    LOC.onPosition({ coords: { longitude: at(e, n)[0], latitude: at(e, n)[1], accuracy: 10 }, timestamp: clock });
    follow = () => TR.trackJourney();
    S.tracking.track = track as unknown as typeof S.tracking.track;
    return TR.viaForReplan();
  };
  // 40 m beside its end (snapped to it); 20 m from it across a wall, all 100 m of the way left: not there
  const beside = gps(40, 100, { i: 1, kmIn: 0.1, km: 0, d: 40, off: false });
  wk.reroute.eta = clock + 5000 + 104000; // (its eta from there, as the app has it: 104 m to walk)
  JS.applyLiveTimes(rr);
  const across = gps(20, 100, { i: 1, kmIn: 0, km: 0, d: 5, off: false });
  (wk as { seen?: number }).seen = clock; // (that fix had you short of it: tracking.ts)
  check(!beside.reached && beside.via?.stayS === 900 && !across.reached && across.via?.stayS === 900,
    `rerouted walk to a via place, not yet at its end: Replan keeps the via and its whole stay (beside: ${beside.reached}, ${beside.via?.stayS}; across: ${across.reached}, ${across.via?.stayS})`);
  // GPS gone 2 min, where it last had you 20 m across: no fix to say you are at it: still kept, the stay from when that
  // walk would have got you there (104 s after: 16 s ago, all of it to the minute)
  clock += 120000;
  const acrossGone = TR.viaForReplan();
  check(!acrossGone.reached && acrossGone.via?.stayS === 900, `…GPS gone 2 min, last 20 m across: kept, the stay from its time there (${acrossGone.reached}, ${acrossGone.via?.stayS})`);
  // 8 m across, 104 m of the way still to walk: the engine takes no via at an end (under 10 m), so from there without
  // it, leaving after the walk and the whole stay
  wk.reroute.eta = clock + 5000 + 104000;
  JS.applyLiveTimes(rr);
  const close = gps(8, 100, { i: 1, kmIn: 0, km: 0, d: 0, off: false });
  vias.length = 0;
  LL.replan();
  const leave = clock + (900 + 104) * 1000, since = (k: unknown) => (k as { since?: number } | null)?.since;
  check(close.reached && close.keep?.stayS === 900 && close.keep.at === undefined && since(close.keep) === clock + 104000 && S.journey.via === vias[0]
    && TR.viaAtStart(at(8, 100)) === leave,
    `…8 m across, 104 m to walk: the via kept (no arrival kept), from there without it, leaving after the walk and the whole stay (${close.reached}, from ${since(close.keep) != null ? (since(close.keep)! - clock) / 1000 : '-'} s)`);
  // Replan again 45 s on: the same time to leave, not the stay from then (its stay counts from where it was kept)
  clock += 45000;
  LL.replan();
  check(TR.viaAtStart(at(8, 100)) === leave, `…Replan again 45 s on: still leaving at ${swissHm(leave)}`);
  S.journey.via = { title: 'Pin', lngLat: at(0, 100), stayS: 900 };
  wk.reroute.eta = now0;
  JS.applyLiveTimes(rr);
  // GPS had you at its end since 5 min ago: there, 10 min of the stay left; GPS gone 2 min later, where it last had
  // you at it: from there all the same (the engine takes no via at an end), after the 8 min left, not 15
  (wk as { got?: object }).got = { at: clock + 5000 - 300000, ll: at(0, 100) };
  JS.applyLiveTimes(rr);
  const at0 = gps(0, 100, { i: 1, kmIn: 0.1, km: 0, d: 0, off: false });
  clock += 120000;
  const gone = TR.viaForReplan();
  check(at0.reached && at0.via?.stayS === 600 && gone.reached && gone.via?.stayS === 480,
    `…at it 5 min: reached, 600 s left (${at0.reached}, ${at0.via?.stayS}); GPS gone 2 min later, last at it: from there, 480 s (${gone.reached}, ${gone.via?.stayS})`);
  // …GPS gone 2 min, last 20 m from it: no fix to say you are still there: the via, with the stay left
  const by = gps(20, 100, { i: 1, kmIn: 0.1, km: 0, d: 0, off: false });
  clock += 120000;
  const goneBy = TR.viaForReplan(), leftBy = Math.ceil((900 - (clock - (wk as { got?: { at: number } }).got!.at) / 1000) / 60) * 60;
  check(by.reached && !goneBy.reached && goneBy.via?.stayS === leftBy,
    `…GPS gone 2 min, last 20 m from it: not there by GPS, the via with the stay left, ${leftBy} s (${goneBy.reached}, ${goneBy.via?.stayS})`);
  S.tracking.track = null;
  S.journey.via = null;
}

console.log('18. the signs of getting somewhere, as GPS gives them: a walk\'s end (not rerouted), a ride\'s');
{
  await show();
  walkAnswer = async (req) => engineWalk(req);
  type Got = { got?: { at: number; ll: LngLat } };
  // along the walk to Q (300 m east): 40 m short of it, nothing; from 30 m short on, got there, from the first such fix
  let firstNear = 0;
  for (let e = 0; e <= 300; e += 6.5) {
    const s = await fix(e, 0, NOW + e / 1.3);
    if (e === 260) check(s.i === 0 && !(step0() as Got).got, `on the walk, 40 m short of its end: not there (${JSON.stringify((step0() as Got).got)})`);
    if (!firstNear && 300 - e < 30) firstNear = clock;
  }
  const g = (step0() as Got).got;
  check(!!g && g.at === firstNear && G.lengthKm([g.ll, Q]) < 0.001, `at its end: got there, from the first fix within 30 m of it (${g ? (g.at - firstNear) / 1000 : 'none'} s)`);
  // a fix 40 m back along it: still there (GPS jumping)
  await fix(260, 0, NOW + 300 / 1.3 + 5);
  check((step0() as Got).got?.at === firstNear, 'a fix 40 m back: still there since then');
  // the bus south from Q to R (500 m in 300 s): on it, not got to R; past it, on the walk from R: got there, by the bus
  const bus = S.journey.steps[1] as Got & { t1: number };
  for (let k = 0; k <= 8; k++) await fix(300, -50 * k, DEP + 30 * k);
  check(S.tracking.track!.i === 1 && !bus.got, `on the bus, 100 m short of R at its time less a minute: not there (step ${S.tracking.track!.i})`);
  await fix(300, -460, DEP + 290);
  check(!!bus.got && bus.got.at === (DEP + 290) * 1000 && G.lengthKm([bus.got.ll, R0]) < 0.01,
    `40 m short of R, due: there (a bus's length), from then (${bus.got ? (bus.got.at - bus.t1) / 1000 : 'none'} s to its time)`);
}

console.log('19. "Missed" the ride on from a via station, GPS along its platform: Replan keeps the via and the stay left');
{
  // the S1 into st:v at T (the tracker had you at its end), a 15 min stay, the S2 from st:v at T+10, measured gone;
  // at T+12 GPS 60 m along the S2's line from its stop (along the platform): missed, not on board; Replan: the via with
  // the 3 min left, as the header's Missed says you are still there
  clock = Math.max(clock, LOC.fixTime()) + 60000;
  const T = Math.floor(clock / 60000) * 60000 - 12 * 60000, MIN = 60000, s = T / 1000;
  const v = { stationId: 'st:v', stationName: 'Bahnhof' };
  const s1 = { from: { dep: s - 1200 }, to: { quay: v, arr: s, aimedArr: s, live: true }, line: { name: 'S1' }, legs: [] };
  const s2 = { from: { quay: v, dep: s + 600, aimedDep: s + 600, live: true, seq: 1 }, to: { arr: s + 1800 }, line: { name: 'S2' }, legs: [{ from: { seq: 1 } }] };
  Object.assign(s2, { stops: [s2.from, s2.to] });
  const r1 = { type: 'ride', s: s1, t0: T - 20 * MIN, t1: T, path: [], got: { at: T, ll: at(0, 0) } };
  const r2 = { type: 'ride', s: s2, t0: T + 10 * MIN, t1: T + 30 * MIN, path: [at(0, 0), at(0, 1000)], stops: [at(0, 0), at(0, 1000)], stopIdx: [0, 1], pathIdx: [0, 1] };
  const chV = { type: 'change', prev: s1, next: s2, walkS: 0, walkMin: 0, t0: T, t1: T, prevRide: r1, nextRide: r2 };
  S.journey.steps = [r1, chV, r2, { type: 'arrive' }] as unknown as Foot[];
  S.journey.via = { title: 'Bahnhof', lngLat: at(0, 0), kanteId: 'st:v', stayS: 900 };
  S.tracking.geoVersion++;
  busTrip = { liveInfo: { observedSeq: 2, state: LiveState.PREDICTED } };
  follow = nothing;
  LOC.onPosition({ coords: { longitude: at(0, 60)[0], latitude: at(0, 60)[1], accuracy: 10 }, timestamp: clock });
  follow = () => TR.trackJourney();
  const track = { i: 2, kmIn: 0.06, km: 0.06, d: 0, off: false };
  S.tracking.track = track;
  const missed = TR.missedRide(track, clock), rp = TR.viaForReplan();
  check(missed === S.journey.steps[2] && rp.via?.stayS === 180, `missed (${missed ? 'yes' : 'no'}), and Replan keeps the via with the 3 min left (${JSON.stringify(rp.via?.stayS)})`);
  // 150 m along it: on board, not missed; the via behind
  const onIt = { ...track, kmIn: 0.15, km: 0.15 };
  S.tracking.track = onIt;
  check(TR.missedRide(onIt, clock) === null && TR.viaForReplan().done, '150 m along it: on board, not missed, done with the via');
  busTrip = null;
  S.tracking.track = null;
  S.journey.via = null;
}

console.log('20. a via station walked to, by the fixes as they come: a gap before getting there, wandering, leaving; a train');
{
  // the walk to Q (the via station st:q, boarded there: a 10 min stay), the bus at DEP
  await show();
  walkAnswer = async (req) => engineWalk(req);
  const via = { title: 'Zytglogge', lngLat: Q, kanteId: 'st:q', stayS: 600 };
  S.journey.via = via;
  type Got = { got?: { at: number; ll: LngLat }; t1: number };
  // along the walk to 100 m short of Q, then no fix (the phone in a pocket) until 5 min after its time there
  for (let e = 0; e <= 200; e += 6.5) await fix(e, 0, NOW + e / 1.3);
  const t1 = (step0() as Got).t1, stayLeft = (s: number) => Math.ceil((600 - s) / 60) * 60;
  await fix(300, 0, t1 / 1000 + 300);
  check((step0() as Got).got?.at === t1 && TR.viaForReplan().via?.stayS === stayLeft(300),
    `the first fix at it 5 min after its time: there by its time, not by that fix; Replan asks ${stayLeft(300)} s (${TR.viaForReplan().via?.stayS})`);
  // about the station: 100 m off it for 40 s, back: still there since then, the stay not begun again
  for (let k = 1; k <= 4; k++) await fix(300, 100, t1 / 1000 + 300 + 10 * k);
  await fix(300, 2, t1 / 1000 + 350);
  check((step0() as Got).got?.at === t1 && TR.viaForReplan().via?.stayS === stayLeft(350), `100 m off it for 40 s, back: the stay from getting there still (${TR.viaForReplan().via?.stayS})`);
  // off the route 300 m away, 7 min into the stay: the via again with the stay left; once it is over, none
  await fix(300, 300, t1 / 1000 + 420);
  await fix(305, 300, t1 / 1000 + 425);
  const off = TR.viaForReplan().via;
  await fix(310, 300, t1 / 1000 + 610);
  check(S.tracking.track!.off && off?.stayS === stayLeft(425) && TR.viaForReplan().done,
    `off the route 7 min in: the via, ${off?.stayS} s left; the stay over: done (${JSON.stringify(TR.viaForReplan())})`);

  // a train (an S-Bahn) into the via station st:r: the fix as it stops 80 m from where the ride ends (the platform's
  // far end): there, as a train is that long; a bus that far off is not
  for (const train of [true, false]) {
    await show();
    walkAnswer = async (req) => engineWalk(req);
    const ride = S.journey.steps[1] as unknown as Got & { s: { line: { category: string } } };
    ride.s.line.category = train ? 'S' : 'B';
    S.journey.via = { title: 'Kornhausplatz', lngLat: R0, kanteId: 'st:r', stayS: 600 };
    for (let k = 0; k <= 6; k++) await fix(300, -60 * k, DEP + 30 * k);
    await fix(300, -420, DEP + 300);
    await fix(301, -420, DEP + 360);
    check(train ? ride.got?.at === ride.t1 && TR.viaForReplan().via?.stayS === 540 : !ride.got && TR.viaForReplan().via?.stayS === 600,
      train ? `a train stopped 80 m short of the ride's end: there from its time, 9 min of the stay left (${TR.viaForReplan().via?.stayS})`
        : `a bus 80 m short of it: not there, all of the stay (${TR.viaForReplan().via?.stayS})`);
  }
  S.journey.via = null;
}

console.log('21. a via place walked to and on from, by the fixes as they come: past it with no fix at it, 8 m across, off the route, its bus gone');
{
  type Got = { got?: { at: number; ll: LngLat }; t1: number; s?: object };
  // the walk to the place (its last point), the walk on from it to the stop Q, the bus from Q 500 m south; a 15 min stay
  const showVia = async (toG: LngLat[], fromG: LngLat[]) => {
    NOW = Math.max(NOW, Math.floor(clock / 1000)) + 3600;
    const V = toG[toG.length - 1], Qx = fromG[fromG.length - 1], Rx = at(en(Qx)[0], en(Qx)[1] - 500), qQx = quay('q', Qx, 'Bern, Zytglogge');
    const toS = Math.round(G.lengthKm(toG) * 1000 / 1.3), fromS = Math.round(G.lengthKm(fromG) * 1000 / 1.3), fromDep = NOW + toS + 900;
    DEP = fromDep + fromS + 120;
    const via = { title: 'Pin', lngLat: V, stayS: 900 };
    S.journey.via = via;
    await showPlan({ journeys: [{ id: 'j1', dep: NOW, arr: DEP + 300, durationS: DEP + 300 - NOW, transfers: 0, walkS: 250, walkM: 320,
      legs: [walkLeg(WalkKind.TO_VIA, toG, point(toG[0]), point(V), NOW, toS), walkLeg(WalkKind.FROM_VIA, fromG, point(V), point(Qx, qQx), fromDep, fromS),
        ride('10', qQx, DEP, quay('r', Rx, 'Bern, Kornhausplatz'), DEP + 300)] }] }, Rx, 'Kornhausplatz');
    S.journey.via = via;
    walkAnswer = () => Promise.reject(new Error('down')); // (no way asked for answers: the walks as planned)
    return S.journey.steps as unknown as Got[];
  };
  const V = at(200, 0), toV = [at(0, 0), at(100, 0), V], north = [V, at(200, 100), at(200, 200)];
  // along the walk there to 40 m short, no fix for 25 s, then 4 m along the walk on and on to the stop: got there (no
  // sooner than the last fix short of it, no later than the first past it), and left it on the way on
  let steps = await showVia(toV, north), t = NOW;
  for (let e = 0; e <= 168; e += 6.5) await fix(e, 0, t = NOW + e / 1.3);
  const short = t;
  await fix(200, 4, t += 25);
  const g = steps[0].got;
  for (let n = 10; n <= 200; n += 10) await fix(200, n, t += 7.7);
  check(!!g && g.at >= short * 1000 && g.at <= (short + 25) * 1000 && TR.viaForReplan().done,
    `no fix at the via place, on the walk on past it: got there (${g ? (g.at / 1000 - short).toFixed(0) : 'never'} s after the last fix short of it), left it at the stop 200 m on (${JSON.stringify(TR.viaForReplan().via)})`);
  // 8 m across from it, the walk there going round a block (112 m of it left): not got there (GPS never at the walk's
  // end); a Replan has you there (a few metres from it), its whole stay from once the 112 m are walked (at your pace
  // from where GPS has you on the walk), kept, no arrival kept: a Replan 2 min on leaves at the same time, not 2 min later
  steps = await showVia([at(0, 8), at(200, 8), at(226, 8), at(226, -26), at(200, -26), V], [V, at(200, -100), at(200, -200)]);
  for (let e = 0; e <= 200; e += 6.5) await fix(Math.min(e, 200), 8, t = NOW + e / 1.3);
  for (let k = 0; k < 48; k++) await fix(200 + (k % 2), 8, t += 15);
  vias.length = 0;
  LL.replan();
  const first = TR.viaAtStart(at(200, 8)), v8 = S.journey.via as unknown as ViaKept & { since?: number }, from8 = clock;
  for (let k = 0; k < 8; k++) await fix(200 + (k % 2), 8, t += 15);
  LL.replan();
  check(!steps[0].got && v8.at === undefined && v8.since! >= from8 + 60000 && first === v8.since! + 900000 && TR.viaAtStart(at(200, 8)) === first,
    `8 m across from it, 112 m of the walk left: Replan leaves after the walk and the stay, and 2 min on still at ${first != null ? swissHm(first) : '-'} (walk ${v8.since != null ? (v8.since - from8) / 1000 : '-'} s)`);
  // off the route 7 min on the way there (no way asked for answers), then at it: not there before the fixes off it
  steps = await showVia(toV, [V, at(200, -100), at(200, -200)]);
  for (let e = 0; e <= 50; e += 6.5) await fix(e, 0, t = NOW + e / 1.3);
  for (let n = 10; n <= 120; n += 10) await fix(50, n, t += 8);
  for (let e = 60; e <= 200; e += 5) await fix(e, 120, t += 15);
  const offTill = t;
  check(S.tracking.track!.off, 'off the route on the way to it');
  for (let n = 110; n >= 0; n -= 10) await fix(200, n, t += 8);
  for (let k = 0; k < 3; k++) await fix(199, 0, t += 5);
  const back = steps[0].got?.at;
  check(back != null && back >= offTill * 1000, `off the route 7 min, then at it: there no sooner than the last fix off it (${back == null ? 'never' : (back / 1000 - offTill).toFixed(0)} s after it)`);
  // at it late (stood still 10 min on the way), the stay over, the bus on from it measured gone: missed, as the warning
  // before it said
  steps = await showVia(toV, north);
  for (let e = 0; e <= 100; e += 6.5) await fix(e, 0, t = NOW + e / 1.3);
  for (let k = 0; k < 60; k++) await fix(100 + (k % 2), 0, t += 10);
  for (let e = 106.5; e <= 199; e += 6.5) await fix(Math.min(e, 199), 0, t += 5);
  for (let k = 0; k < 124; k++) await fix(198 + (k % 2), 0, t += 15);
  busTrip = { liveInfo: { observedSeq: 2, state: LiveState.PREDICTED } };
  Object.assign(steps[2].s!, { legs: [{ from: { seq: 1 } }] });
  await fix(199, 0, t += 15);
  check(S.tracking.track!.i === 0 && TR.missedRide(S.tracking.track!, clock) === steps[2], `at the via place, the bus on from it gone: missed (step ${S.tracking.track!.i})`);
  busTrip = null;

  console.log('22. done with the via by GPS: it goes only once you say so (Yes / No; unanswered, kept); got there, kept for a reload');
  const ask = () => { toasts.length = 0; vias.length = 0; replans.length = 0; LL.replan(); return toasts.at(-1); };
  const asked = (q: { text: unknown; acts: Act[] } | undefined) => !!q && JSON.stringify(q.text) === JSON.stringify(['Have you been to', { asIs: 'Pin?' }])
    && q.acts.map((a) => a.label).join() === 'Yes,No' && !vias.length && !replans.length;
  // GPS lost 200 m short of a via place with no stay, never at it, 2 min after its time there: by the timetable past
  // it; asked, not dropped. No: kept, planned through it. Yes: without it
  steps = await showVia(toV, north);
  const pin0 = { ...(S.journey.via as unknown as object), stayS: 0 };
  S.journey.via = pin0;
  await fix(0, 0, t = NOW);
  clock = steps[0].t1 + 120000;
  let q = ask();
  check(asked(q) && TR.viaForReplan().done, `GPS lost 200 m short of a via place with no stay, its time past: Replan asks whether you have been there (${JSON.stringify(q?.text)})`);
  press('No');
  check(S.journey.via === pin0 && replans.length === 1, '…No: the via kept, planned through it');
  ask();
  press('Yes');
  check(S.journey.via === null && vias.at(-1) === null && replans.length === 1, '…Yes: without it');
  // unanswered (the message goes): kept, planned through it
  const again0 = { ...pin0 };
  S.journey.via = again0;
  q = ask();
  const wasAsked = asked(q);
  q?.gone?.(); // (the message faded out, or another took its place)
  check(wasAsked && S.journey.via === again0 && replans.length === 1, '…unanswered: kept, planned through it');
  // got there, then 120 m along the walk on from it: done by GPS (on board too), asked; No: the stay left from getting there
  steps = await showVia(toV, north);
  for (let e = 0; e <= 200; e += 6.5) await fix(Math.min(e, 199), 0, t = NOW + e / 1.3);
  const got0 = steps[0].got?.at;
  check(got0 != null && (S.journey.via as { at?: number }).at === got0, 'got there: when, kept with the via (for the plan\'s entry: a reload)');
  for (let n = 10; n <= 120; n += 10) await fix(200, n, t += 7.7);
  const ob = TR.viaOnBoard(), left2 = Math.ceil((900 - (clock - got0!) / 1000) / 60) * 60;
  q = ask();
  const asked2 = asked(q);
  press('No');
  check(ob.done && ob.via?.stayS === left2 && asked2 && TR.viaAsked(S.journey.via)?.stayS === left2 && (S.journey.via as unknown as ViaKept).at === got0 && replans.length === 1,
    `120 m along the walk on from it: done by GPS, on board too, asked; No: kept, the ${left2} s left (${TR.viaAsked(S.journey.via)?.stayS})`);
  // at it 5 min, the page reloaded: the trip planned again (no sign of getting there on it), the via as the plan's entry
  // keeps it: the stay left from getting there; from there (a few metres from it: no via asked) after the stay
  steps = await showVia(toV, north);
  for (let e = 0; e <= 200; e += 6.5) await fix(Math.min(e, 199), 0, t = NOW + e / 1.3);
  for (let k = 0; k < 20; k++) await fix(199 + (k % 2), 0, t += 15);
  const kept5 = (S.journey.via as { at?: number }).at!;
  for (const st of steps) { delete st.got; delete (st as { seen?: number }).seen; }
  S.tracking.track = null;
  const r3 = TR.viaForReplan(), left3 = Math.ceil((900 - (clock - kept5) / 1000) / 60) * 60;
  q = ask();
  check(kept5 != null && !q && r3.reached && r3.via?.stayS === left3 && TR.viaAtStart(V) === kept5 + 900000,
    `reloaded 5 min into the stay, at it: the ${left3} s left (${r3.via?.stayS}), from there leaving after it (${(TR.viaAtStart(V)! - kept5) / 1000} s from getting there)`);
  // (the Replan has kept the stay left with when it counts from: the same end)
  const kv = S.journey.via as unknown as ViaKept, end5 = kv.at! + kv.stayS * 1000;
  // …reloaded 60 m from it: planned through it, asking the engine for the stay left, not all of it again
  await fix(199, 60, t += 15);
  const asks = TR.viaAsked(S.journey.via), left60 = Math.ceil((end5 - clock) / 60000) * 60;
  check(end5 === kept5 + 900000 && TR.viaAtStart(at(199, 60), null) === null && asks?.stayS === left60 && left60 < 900,
    `…reloaded 60 m from it: through it, the ${left60} s left asked for (${asks?.stayS})`);
  // …standing where the walk there ends, 40 m from the place: from there without it while the stay runs (the trip
  // before's walk end, as startJourney() takes it before the trip goes)
  check(TR.viaAtStart(at(160, 20), at(160, 20)) === end5 && TR.viaAtStart(at(160, 20), null) === null, '…at where the walk there ended, 40 m from it: from there without it');
  // another destination, or the plan opened again a day later: not this trip's; the same trip again: kept
  const keptAt5 = kv.at, viaAt = () => (S.journey.via as unknown as ViaKept).at;
  TR.forgetVia(S.journey.dest!);
  const same = viaAt();
  TR.forgetVia({ title: 'Elsewhere', lngLat: at(5000, 5000) });
  const other = viaAt();
  S.journey.via = kv;
  clock += 4 * 3600000;
  TR.forgetVia(S.journey.dest!);
  const later = viaAt();
  clock -= 4 * 3600000;
  check(same === keptAt5 && other === undefined && later === undefined && kv.at === keptAt5,
    'when its stay counts from: kept for the same trip, not for another destination, nor 4 h on (a new via: the old one as it was)');
  // got there, its stay over, still near: asked; No (not done there): its stay again (as the chip has it), not none
  S.journey.via = { ...kv, at: clock - 1000000 };
  q = ask();
  const asked3 = asked(q);
  press('No');
  check(asked3 && (S.journey.via as unknown as ViaKept).stayS === kv.stayS && kv.stayS > 0 && (S.journey.via as unknown as ViaKept).at === undefined && replans.length === 1,
    `…its stay over, asked; No: its stay again, not none (${JSON.stringify(S.journey.via)})`);
  // asked, and another trip planned meanwhile (another time picked): the answer does not plan over it
  (S.journey.via as unknown as ViaKept).at = clock - 1000000;
  q = ask();
  S.journey.req++;
  press('No');
  check(asked(q) && replans.length === 0, 'answered once another trip is planned meanwhile: that one stands');
  // planned from there without it (a Replan at it: no step goes to it), then 150 m on: done with it, asked; 20 m: not
  await show();
  S.journey.via = { title: 'Pin', lngLat: at(150, 0), stayS: 900, at: (NOW + 115) * 1000 - 300000 };
  await fix(130, 0, NOW + 115);
  const near20 = TR.viaForReplan();
  await fix(300, 0, NOW + 235);
  check(!near20.done && TR.viaForReplan().done, `planned from it without it: 150 m on, done with it (asked), not at 20 m (${near20.done})`);
  S.journey.via = null;
}

console.log('23. a late ride into the via station the trip ends at: the walk on after the stay from getting off, as the stay has it');
{
  // the S1 into st:z, due at T; GPS on it 290 s after that; the walk to the destination after a 10 min stay there
  const T = Math.floor(clock / 60000) * 60000, s = T / 1000;
  const r = { from: { dep: s - 600 }, to: { quay: { stationId: 'st:z' }, arr: s, aimedArr: s, live: true }, line: { name: 'S1' }, legs: [] };
  const lr = [{ type: 'ride', s: r, path: [], seen: T + 290000 }, { type: 'walk', final: true, from: r, walkS: 120, min: 2, engineWalks: [{ waitS: 600 }] },
    { type: 'arrive' }] as unknown as (Foot & { t0?: number })[];
  JS.applyLiveTimes(lr);
  check(lr[1].t0 === T + 290000 + 600000, `GPS on the ride 290 s after its time: the walk on leaves after the stay from then (${lr[1].t0 != null ? (lr[1].t0 - T) / 1000 : '-'} s after its time)`);
}

console.log('24. waiting at a via station, GPS down the platform along the line of a train that does not leave: asked, the stay left kept');
{
  // the S1 into st:v at T (GPS had you at its end), a 15 min stay, the S2 from st:v at T+10 (cancelled: it does not
  // come); at T+5 GPS 120 m down the platform along its line: by GPS on board it, done with the via; No: the 10 min left
  clock = Math.max(clock, LOC.fixTime()) + 60000;
  const T = clock - 5 * 60000, MIN = 60000, s = T / 1000;
  const v = { stationId: 'st:v', stationName: 'Bahnhof' };
  const s1 = { from: { dep: s - 1200 }, to: { quay: v, arr: s, aimedArr: s, live: true }, line: { name: 'S1' }, legs: [] };
  const s2 = { from: { quay: v, dep: s + 600, aimedDep: s + 600, live: true, seq: 1 }, to: { arr: s + 1800 }, line: { name: 'S2' }, legs: [{ from: { seq: 1 } }] };
  Object.assign(s2, { stops: [s2.from, s2.to] });
  const r1 = { type: 'ride', s: s1, t0: T - 20 * MIN, t1: T, path: [], got: { at: T, ll: at(0, 0) } };
  const r2 = { type: 'ride', s: s2, t0: T + 10 * MIN, t1: T + 30 * MIN, path: [at(0, 0), at(0, 1000)], stops: [at(0, 0), at(0, 1000)], stopIdx: [0, 1], pathIdx: [0, 1] };
  const chV = { type: 'change', prev: s1, next: s2, walkS: 0, walkMin: 0, t0: T, t1: T, prevRide: r1, nextRide: r2 };
  S.journey.steps = [r1, chV, r2, { type: 'arrive' }] as unknown as Foot[];
  const via = { title: 'Bahnhof', lngLat: at(0, 0), kanteId: 'st:v', stayS: 900 };
  S.journey.via = via;
  S.tracking.geoVersion++;
  follow = nothing;
  LOC.onPosition({ coords: { longitude: at(0, 120)[0], latitude: at(0, 120)[1], accuracy: 10 }, timestamp: clock });
  follow = () => TR.trackJourney();
  S.tracking.track = { i: 2, kmIn: 0.12, km: 0.12, d: 0, off: false };
  const rp = TR.viaForReplan();
  toasts.length = 0; vias.length = 0; replans.length = 0;
  LL.replan();
  const q = toasts.at(-1), waited = !!q && !vias.length && !replans.length;
  press('No');
  check(rp.done && waited && TR.viaAsked(S.journey.via)?.stayS === 600 && (S.journey.via as unknown as ViaKept).at === T && replans.length === 1,
    `120 m down the platform before its train leaves: asked, not dropped; No: the via with the 600 s left (${TR.viaAsked(S.journey.via)?.stayS})`);
  S.tracking.track = null;
  S.journey.via = null;
}

console.log(`\n${passed} passed, ${failed} failed`);
process.exit(failed ? 1 : 0);
