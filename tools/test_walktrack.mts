// Tests for following a journey by GPS along walks whose ends the engine only guessed (approxStart / approxEnd on a
// walking leg): what the page shows as each fix comes in. A journey is planned as the app plans it
// (KanteJourney.plans() in src/engine-journey.ts, buildSteps() in src/app/journey-steps.ts), each fix goes in through
// onPosition() (src/app/location.ts) and is followed as updateProgress() (src/app/pill.ts) follows it: trackJourney()
// (src/app/tracking.ts). What is checked is what the page shows from it: the live line in the sheet's header
// (liveParts() in src/app/live-line.ts), the bar at the top (progressTime()), the walk drawn as walked
// (stepFeatures()), and the step the cards follow. The modules are imported as they are, with the parts of the page
// they import stubbed. Offline; exit code 1 on any failure.
//
//   node --experimental-test-module-mocks tools/test_walktrack.mts
import { mock } from 'node:test';
import { create, fromJson, type JsonValue, type MessageInitShape } from '@bufbuild/protobuf';
import {
  DoorKind, LiveState, Mode, QuayNoun, QuayPrecision, WalkKind, WalkStepKind, coord, pathOf, type Coord, type Journey, type JourneySchema, type Leg, type Quay, type RideLeg, type Walk, type WalkPoint, type WalkPointSchema,
} from '../src/kante-api.ts';
import {
  LegSchema, PlanResponseSchema, QuaySchema, RideLegSchema, TripSchema, WalkSchema,
} from '../src/gen/kante/v1/engine_pb.js';

let passed = 0, failed = 0;
const check = (ok: boolean, what: string) => { if (ok) passed++; else failed++; console.log(`  ${ok ? 'ok  ' : 'FAIL'}  ${what}`); };

// ---- places: around O, in metres east and north ----
const O: LngLat = [7.4405, 46.9485];
const at = (e: number, n: number): LngLat => [O[0] + e / (111195 * Math.cos(O[1] * Math.PI / 180)), O[1] + n / 111195];

// ---- the page around the modules tested, stubbed ----
const APP = new URL('../src/app/', import.meta.url);
const [major, minor] = process.versions.node.split('.').map(Number);
const hasExports = major > 25 || (major === 25 && minor >= 9) || (major === 24 && minor >= 15);
const fake = (file: string, exports: Record<string, unknown>) => mock.module(new URL(file, APP).href,
  (hasExports ? { exports } : { namedExports: exports }) as Parameters<typeof mock.module>[1]);
const nothing = () => {};
const marker = { remove: nothing, setLngLat: nothing, _map: null };
/** The destination pin: on the map where a test puts it. */
const dest = { _map: {} as object | null, at: O, getLngLat: () => ({ toArray: () => dest.at }), remove: nothing };
/** The page's own updateProgress() (pill.ts) follows the trip with every fix: trackJourney() first, then it draws. */
let follow = nothing;
fake('map.ts', { map: { flyTo: nothing, jumpTo: nothing, getZoom: () => 16, isZooming: () => false, on: nothing },
  CH_BOUNDS: [[5.9, 45.8], [10.5, 47.9]], LAST_LOCATION_KEY: { set: nothing }, dropPadding: nothing });
fake('overlays.ts', { refreshOverlays: nothing });
fake('search.ts', { destMarker: dest, startMarker: marker, inputs: { from: {} } });
fake('search-pins.ts', { clearPlacePins: nothing, render: nothing });
fake('trip-ends.ts', { blurSearch: nothing, setField: nothing, setFollowing: nothing, setPlanOpen: nothing, setVia: nothing, dropVia: nothing });
fake('pins.ts', { armPin: nothing, pinMenu: marker });
fake('journey-map.ts', { jBody: null, jFoot: null, jHead: null, setRoute: nothing });
const platforms = new Map<string, object>();
fake('platforms.ts', { PLATFORMS: platforms, platformKey: () => '' });
fake('sprites.ts', { INK: '#000' });
let activeTrip: object | null = null;
fake('live-engine.ts', { rideTrip: () => activeTrip });
// the header's pieces as text: a line's badge is its name
fake('sheet.ts', { MODE_NAME: {}, cancelSheetDrag: () => {}, sheetOverSearch: () => {}, h: (_tag: string, cls: string, ...kids: unknown[]) => cls === 'stop-name' ? { toString: () => kids.join('') } : kids.flat().join(''), kBadge: (j: { name: string }) => j.name,
  kDelay: (m: number) => `+${m}`, quayOf: () => null });
fake('live-vehicles.ts', { vehShowsTrip: () => false, levelShort: String, platformOf: () => '–', platformWord: () => 'Platform',
  splitPlatform: () => ({}), vehUpdate: nothing });
fake('sheet-content.ts', { connStart: (c: { t0: number }) => c.t0, connEnd: (c: { t1: number }) => c.t1, queueSheet: nothing, refreshList: nothing, renderHead: nothing });
fake('station-walk.ts', { s3Plan: () => null, s3Prefs: () => ({}) });
fake('pill.ts', { goToStep: nothing, updateProgress: () => follow(), updatePillTimes: nothing, startJourney: nothing });
fake('time-picker.ts', { closeTimeSheet: nothing, updateWhenChip: nothing });
fake('journey-nav.ts', { planClosed: nothing }); // (the journey's layers of the Back stack)
fake('heading.ts', { noteFix: nothing, startHeading: nothing, walkCourse: () => null }); // (the beam of which way you face: tests of its own)
fake('../toast.ts', { showToast: nothing, appSettingsAction: () => null });
fake('../walk-pace.ts', { WALK_PACE: { fix: nothing, attach: nothing } });
fake('../live.ts', { KANTE_LIVE: { runOrWait: () => ({ text: '', level: null }), liveInfoOf: () => ({}), advance: () => null, rideKm: () => null } });
const prefs = { walkKmh: 4.68, stepFree: false, fewerStairs: false, noEscalators: false, wheelchair: false, extraChangeMin: 0, maxWalkMin: 20 };
fake('../settings.ts', { SETTINGS: { prefs: () => prefs, transportations: () => [], journey: () => ({}) } });
let planned: object | null = null; // the engine's PlanResponse
fake('../engine.ts', { KANTE: { available: () => true, uicOf: () => null, failure: () => 'down', plan: async () => planned, walk: () => new Promise(nothing) } });
fake('../station3d.ts', { Station3D: { loadData: () => Promise.resolve({}), preload: nothing, setUser: nothing }, indoor: { nav: null },
  stationRouter: () => ({ route: () => null, toLngLat: nothing }) });
class Marker { _map: object | null = null; at: LngLat | null = null; setLngLat(ll: LngLat) { this.at = ll; return this; } addTo() { this._map = {}; return this; } remove() { return this; } }
const element = () => ({ className: '', title: '', style: {}, setAttribute: nothing, addEventListener: nothing, appendChild: nothing });
Object.assign(globalThis, { requestAnimationFrame: (f: () => void) => f(), document: { createElement: element } });
// the map library, which the modules import (src/app/tracking.ts: its markers)
mock.module('maplibre-gl', (hasExports ? { exports: { Marker } } : { namedExports: { Marker } }) as Parameters<typeof mock.module>[1]);

// ---- the modules tested, as far as these tests call them ----
interface Feature { geometry: { type: string; coordinates: LngLat[] }; properties: { kind: string; step: number; done?: boolean } }
interface Track { i: number; kmIn: number; km: number; d: number; off: boolean; arrived?: boolean }
const load = (file: string) => import(new URL(file, APP).href);
const J: { plans(fromLL: LngLat, dest: { lngLat: LngLat }): Promise<{ best: { t0: number; t1: number } } | null> } = (await load('../engine-journey.ts')).KanteJourney;
const JS: { buildSteps(conn: object, destTitle: string): { type: string }[]; stepFeatures(steps: object[]): Feature[]; spareOf(st: object): { s: number; text: string };
  hasForecast(c: object, which: 'arr' | 'dep'): boolean; lateMin(c: object, which: 'arr' | 'dep'): number } = await load('journey-steps.ts');
const LOC: { onPosition(pos: { coords: { longitude: number; latitude: number; accuracy: number }; timestamp: number }): void; userMarker: { at: LngLat | null } } = await load('location.ts');
const TR: { trackJourney(): void; progressTime(): { t: number; gps: boolean } } = await load('tracking.ts');
const LL: { liveParts(now: number, following?: boolean): { kind: string; parts: unknown[] } | null } = await load('live-line.ts');
const R: { lengthKm(cs: LngLat[]): number } = await load('../geo.ts');
const S: { journey: { steps: { type: string }[]; conn: object | null; list: boolean }; tracking: { track: Track | null; geoVersion: number; autoStep: number; userPickedAt: number; arrivedAt: object | null };
  searchState: { tripStart: null } } = await load('state.ts');
follow = () => TR.trackJourney();

// ---- the clock: the page reads Date.now(), set here to when each fix is taken ----
let clock = Math.floor(Date.now() / 60000) * 60000;
Date.now = () => clock;

// ---- the journey: planned by the engine, laid out as the app lays it out ----
let NOW = clock / 1000; // when the access walk starts: an hour on for each journey shown (GPS fixes come in in order)
const quay = (id: string, ll: LngLat, name: string): Quay => create(QuaySchema, { id, sloid: id, stationId: `st:${id}`, stationName: name, label: '', noun: QuayNoun.STOP,
  pos: coord(ll), precision: QuayPrecision.STATION, level: 0, modes: [Mode.BUS] });
/** What a test changes of a walk. */
type WalkX = { approxStart?: number; approxEnd?: number; approximate?: boolean; door?: { pos: Coord; kind: DoorKind };
  steps?: MessageInitShape<typeof WalkSchema>['steps'] };
type PointInit = MessageInitShape<typeof WalkPointSchema>;
const walkLeg = (kind: WalkKind, g: LngLat[], from: PointInit, to: PointInit, dep: number, durationS: number, more: WalkX): Leg => create(LegSchema, { kind: { case: 'walk', value: create(WalkSchema, {
  kind, from, to, dep, arr: dep + durationS, durationS, distanceM: Math.round(R.lengthKm(g) * 1000), stairsUp: 0, stairsDown: 0, lifts: 0,
  escalators: 0, stepFree: true, approximate: false, geometry: pathOf(g), levels: g.map(() => ({ level: 0 })),
  steps: [{ kind: WalkStepKind.DEPART, text: 'Head east', distM: 50, durS: 40, from: 0, to: g.length - 1 }], ...more }) } });
const point = (ll: LngLat, q?: Quay): PointInit => ({ name: q ? q.stationName : 'Kunsthaus', pos: coord(ll), quay: q });
/** The walk of a leg. */
const walkOfLeg = (l: Leg) => l.kind.value as Walk;
type JourneyInit = MessageInitShape<typeof JourneySchema>;
// The access walk: 70 m east on paths, then 150 m straight on (a guess) to the stop Q, 220 m in all. The bus from Q
// doubles back west, 2 m beside the walk, to R 400 m on. From R the last walk goes 60 m north on paths and 40 m on to
// the door D (a guess); the destination pin is 30 m inside the building.
const Q = at(220, 0), I = at(210, 2), R0 = at(-180, 2), D = at(-180, 102), PIN = at(-180, 132);
const qQ = quay('q', Q, 'Bern, Zytglogge'), qI = quay('i', I, 'Bern, Rathaus'), qR = quay('r', R0, 'Bern, Kornhausplatz');
let DEP = 0, ARR = 0; // the bus: show()
const access = (x: WalkX) => walkLeg(WalkKind.ACCESS, [at(0, 0), at(35, 0), at(70, 0), Q], point(at(0, 0)), point(Q, qQ), NOW, 240, x);
const egress = (x: WalkX) => walkLeg(WalkKind.EGRESS, [R0, at(-180, 60), D], point(R0, qR), point(PIN), ARR, 120, { ...x, door: { pos: coord(D), kind: DoorKind.MAIN } });
const bus = (): Leg => create(LegSchema, { kind: { case: 'ride', value: create(RideLegSchema, { tripId: 't1', serviceDate: '2026-11-24',
  line: { name: '10', category: 'B', mode: Mode.BUS, operator: 'BERNMOBIL' },
  headsign: 'Kornhausplatz', from: { seq: 1, quay: qQ, dep: DEP }, intermediate: [{ seq: 2, quay: qI, arr: DEP + 20, dep: DEP + 20 }],
  to: { seq: 3, quay: qR, arr: ARR }, live: LiveState.TIMETABLE }) } });
/** The journey on show, with or without the guessed ends, and nothing tracked yet. */
async function show(guessed: boolean, accessX?: WalkX) {
  NOW += 3600;
  DEP = NOW + 270; // the walk takes 240 s, then 30 s at the stop
  ARR = DEP + 300;
  const legs = [access(accessX || (guessed ? { approxEnd: 2 } : {})), bus(), egress(guessed ? { approxEnd: 1 } : {})];
  planned = create(PlanResponseSchema, { journeys: [{ id: 'j1', dep: NOW, arr: ARR + 120, durationS: ARR + 120 - NOW, transfers: 0, walkS: 360, walkM: 320, legs }] });
  const o = await J.plans(O, { lngLat: PIN });
  Object.assign(S.journey, { conn: o!.best, steps: JS.buildSteps(o!.best, 'Kunsthaus'), list: false });
  Object.assign(S.tracking, { track: null, autoStep: -1, userPickedAt: 0 });
  S.tracking.geoVersion++;
  S.searchState.tripStart = null;
  dest._map = {};
  dest.at = PIN;
}
/** Another journey on show, as the engine plans it (walkOnly: walking all the way), with its destination pin. */
async function showPlan(plan: { journeys: (Journey | JourneyInit)[]; walkOnly?: Journey | JourneyInit }, pin: LngLat, title: string) {
  planned = create(PlanResponseSchema, plan);
  const o = await J.plans(O, { lngLat: pin });
  Object.assign(S.journey, { conn: o!.best, steps: JS.buildSteps(o!.best, title), list: false });
  Object.assign(S.tracking, { track: null, autoStep: -1, userPickedAt: 0 }); // (opening it as pill.ts does)
  S.tracking.geoVersion++;
  S.searchState.tripStart = null;
  dest._map = {};
  dest.at = pin;
}
/** A GPS fix at e m east and n m north of O, 10 m accurate, taken at `when` (unix seconds): what the page shows then (bar: the moment of the trip it shows, s after the walk starts). */
const fix = (e: number, n: number, when: number) => fixAt(at(e, n), when);
/** …at a point, `accuracy` m accurate. */
function fixAt(ll: LngLat, when: number, accuracy = 10) {
  clock = when * 1000;
  LOC.onPosition({ coords: { longitude: ll[0], latitude: ll[1], accuracy }, timestamp: clock });
  const t = S.tracking.track!, line = LL.liveParts(Date.now());
  const walked = JS.stepFeatures(S.journey.steps).filter((f) => f.properties.kind === 'walk' && f.properties.step === t.i && f.properties.done)
    .reduce((m, f) => m + R.lengthKm(f.geometry.coordinates) * 1000, 0);
  return { i: t.i, km: t.km, arrived: !!t.arrived, off: t.off, live: line ? line.parts.join('') : '', bar: (TR.progressTime().t - NOW * 1000) / 1000, walked: Math.round(walked) };
}
const steps = () => S.journey.steps.map((s) => s.type);

console.log('the journey as laid out');
await show(true);
check(steps().join(' ') === 'walk ride walk arrive', `walk, bus, walk, arrive (${steps().join(' ')})`);

// along the access walk at its pace, the last fix 40 m before the stop (and then at the stop)
const walkToStop = (wait = true) => [20, 50, 100, 150, 180, ...(wait ? [220] : [])].map((x) => fix(x, 0, NOW + (x / 220) * 240 + (x === 220 ? 20 : 0)));

console.log('1. boarding after a walk with a guessed tail, the bus doubling back 2 m beside it');
async function boarding(guessed: boolean) {
  await show(guessed);
  const walking = walkToStop(false); // (no fix at the stop: the bus is boarded straight from the guessed tail)
  const riding = [62, 87, 112, 137, 162].map((m, k) => fix(220 - m, 2, DEP + 15 + 5 * k)); // 18 km/h
  return { walking, riding, firstRide: riding.findIndex((f) => f.i === 1) };
}
const plainBoard = await boarding(false), guessBoard = await boarding(true);
check(plainBoard.firstRide === 0, `(without the fields: on the bus at the first fix on it, ${plainBoard.riding[0].live})`);
check(guessBoard.firstRide === 0, `with them: on the bus at the first fix on it too (fix ${guessBoard.firstRide + 1}, 62 m in: "${guessBoard.riding[0].live}")`);
check(guessBoard.riding.every((f, k) => f.live === plainBoard.riding[k].live && f.i === plainBoard.riding[k].i), 'every fix on the bus shows what it shows without the fields');
check(Math.abs(guessBoard.walking[4].km - 0.18) < 0.002, `the next fix is snapped from where you are on the guessed tail (${guessBoard.walking[4].km.toFixed(3)} km into the trip, not where the paths end)`);

console.log('6. along the guessed tail: the distance and the bar from where you are, the walk drawn as walked up to the paths');
{
  const tail = guessBoard.walking.slice(2, 5), plain = plainBoard.walking.slice(2, 5);
  check(tail.every((f, k) => f.live === plain[k].live), `the distance to the stop as without the fields: ${tail.map((f) => `"${f.live}"`).join(', ')}`);
  check(tail[0].live.startsWith('120 m to') && tail[1].live.startsWith('70 m to') && tail[2].live.startsWith('40 m to'), 'it goes down as you walk: 120 m, 70 m, 40 m');
  check(tail[0].bar < tail[1].bar && tail[1].bar < tail[2].bar && tail.every((f, k) => f.bar === plain[k].bar), 'the bar moves on with you, as without the fields');
  check(tail.every((f) => f.walked === 70) && plain[2].walked >= 180, `drawn as walked: the 70 m of paths, not the guess (${tail.map((f) => f.walked).join(', ')} m; without the fields ${plain.map((f) => f.walked).join(', ')} m)`);
}

console.log('5. into the building at the end: once arrived, arrived');
async function arriving(guessed: boolean) {
  await show(guessed);
  walkToStop();
  [62, 200, 390].forEach((m, k) => fix(220 - m, 2, DEP + [15, 60, 290][k])); // on the bus to R
  const walk = [[-180, 30], [-180, 60], [-180, 72]].map(([e, n], k) => fix(e, n, ARR + 30 * (k + 1)));
  const door = fix(-180, 102, ARR + 120);
  // inside: back along the guessed line 30 m behind the door, then 70 m to one side (twice)
  const inside = [[-185, 72], [-110, 132], [-110, 132]].map(([e, n], k) => fix(e, n, ARR + 130 + 10 * k));
  return { walk, door, inside };
}
{
  const p = await arriving(false), g = await arriving(true);
  check(g.door.arrived && g.door.live === 'You have arrived', `at the door: "${g.door.live}"`);
  check(g.inside.every((f) => f.arrived && f.live === 'You have arrived' && !f.off), `walking on inside, it stays so (${g.inside.map((f) => `"${f.live}"`).join(', ')})`);
  check(p.inside.every((f) => f.arrived && f.live === 'You have arrived'), '(without the fields too)');
  check(g.walk.every((f) => !f.arrived) && g.walk[2].live === '30 m to Kunsthaus', `before the door, not yet: "${g.walk.map((f) => f.live).join('", "')}"`);
}
{
  // the bus passes 10 m from the destination pin, which is then within the GPS accuracy (counted as at least 20 m)
  await show(true);
  walkToStop();
  fix(158, 2, DEP + 15);
  dest.at = at(0, 12);
  const passing = fix(0, 2, DEP + 60);
  check(!passing.arrived && passing.i === 1 && /get off/i.test(passing.live), `passing the destination on the bus: not arrived ("${passing.live}")`);
}

// ---- the review's findings (round 3): arrival, guessed walks, the change's seconds ----
// Each journey below starts a day later than the one before, so its fixes come after every fix before them.
let day = 0;
/** 09:00 on a day after every fix so far (unix seconds). */
function nineAm() {
  const d = new Date(clock + (++day) * 864e5);
  d.setHours(9, 0, 0, 0);
  return Math.floor(d.getTime() / 1000);
}
const W0: LngLat = [7.4382, 46.9485], RATHAUS: LngLat = [7.4520, 46.9481], BEND: LngLat = [7.4450, 46.9481];
/** A point m metres before the end of the line a → b (along it). */
const before = (a: LngLat, b: LngLat, m: number): LngLat => { const f = m / (R.lengthKm([a, b]) * 1000); return [b[0] + (a[0] - b[0]) * f, b[1] + (a[1] - b[1]) * f]; };
/** Walking all the way to Bern Rathaus, leaving at 09:00 (with or without a guessed start). */
async function walkToRathaus(guessed: boolean) {
  const t0 = nineAm(), g: LngLat[] = guessed ? [W0, before(BEND, W0, 20), BEND, RATHAUS] : [W0, BEND, RATHAUS];
  const leg = walkLeg(WalkKind.DIRECT, g, point(W0), { name: 'Bern Rathaus', pos: coord(RATHAUS) }, t0, 810, guessed ? { approxStart: 1 } : {});
  await showPlan({ journeys: [], walkOnly: { id: 'w', dep: t0, arr: t0 + 810, durationS: 810, transfers: 0, walkS: 810, walkM: walkOfLeg(leg).distanceM, legs: [leg] } }, RATHAUS, 'Bern Rathaus');
  return t0;
}

console.log('7. arrival: one stray fix does not end the journey for good (review finding 1)');
for (const guessed of [true, false]) {
  const t0 = await walkToRathaus(guessed), at908 = t0 + 8 * 60;
  const here: LngLat = [7.450753, 46.9480774], stray: LngLat = [7.4519996, 46.9493026];
  const a = fixAt(here, at908, 8), b = fixAt(stray, at908 + 5, 8), c = fixAt(here, at908 + 10, 8);
  const tag = guessed ? '' : ' (without the approx fields)';
  check(a.live === '90 m to Bern Rathaus', `at 09:08: "${a.live}"${tag}`);
  check(c.live === '90 m to Bern Rathaus' && !c.arrived, `a stray fix ${Math.round(R.lengthKm([stray, RATHAUS]) * 1000)} m off the end ("${b.live}") and back: "${c.live}"${tag}`);
}
{
  // 82 m left, then a fix 129 m beyond the end (on the line's extension, 120 m accurate: within the off-route tolerance)
  const t0 = await walkToRathaus(false);
  const beyond: LngLat = [RATHAUS[0] + 129 / (111195 * Math.cos(RATHAUS[1] * Math.PI / 180)), RATHAUS[1]];
  fixAt(before(BEND, RATHAUS, 82), t0 + 700);
  const b = fixAt(beyond, t0 + 705, 120), c = fixAt(before(BEND, RATHAUS, 82), t0 + 710);
  check(!b.off && c.live === '80 m to Bern Rathaus', `a fix 129 m beyond the end with 120 m accuracy ("${b.live}"), then 82 m before it: "${c.live}"`);
}
{
  // a ride, then a walk of 12 m: on the bus 10 m before its last stop is within 25 m of the trip's end along its line
  NOW = nineAm();
  DEP = NOW + 60; ARR = DEP + 300;
  const P12 = at(-180, 14);
  const leg = walkLeg(WalkKind.EGRESS, [R0, P12], point(R0, qR), point(P12), ARR, 20, {});
  await showPlan({ journeys: [{ id: 'j2', dep: DEP, arr: ARR + 20, durationS: ARR + 20 - DEP, transfers: 0, walkS: 20, walkM: 12, legs: [bus(), leg] }] }, P12, 'Kunsthaus');
  check(steps().join(' ') === 'ride walk arrive', `a bus, then 12 m on foot (${steps().join(' ')})`);
  const onBus = fix(-170, 2, ARR - 5);
  check(onBus.i === 0 && !onBus.arrived && /get off/i.test(onBus.live), `on the bus 10 m before the stop: not arrived ("${onBus.live}")`);
  const there = fix(-180, 14, ARR + 25);
  check(there.arrived && there.live === 'You have arrived', `at the destination: "${there.live}"`);
}

console.log('8. arrived for good: kept through a gap in GPS (review finding 8)');
{
  const t0 = await walkToRathaus(true);
  const end = fixAt(RATHAUS, t0 + 800);
  clock += 100000; // 100 s without a fix: the progress timer runs on
  TR.trackJourney();
  const back = fixAt(before(BEND, RATHAUS, 54), t0 + 920);
  check(end.arrived && back.arrived && back.live === 'You have arrived', `at the end, then 100 s later a fix 54 m back: "${back.live}"`);
  const t1 = await walkToRathaus(true); // another trip opened: not arrived there
  const again = fixAt(before(BEND, RATHAUS, 54), t1 + 700);
  check(!again.arrived && again.live === '50 m to Bern Rathaus', `another trip opened: "${again.live}"`);
}

console.log('9. a walk that is all a guess is not drawn as walked; the blue dot stays off guessed stretches (review finding 7)');
{
  const t0 = nineAm(), B300 = at(300, 0);
  const leg = walkLeg(WalkKind.DIRECT, [O, B300], point(O), point(B300), t0, 300, { approximate: true, steps: [{ kind: WalkStepKind.WALK, text: 'Walk about 390 m to Kunsthaus', distM: 50, durS: 40, from: 0, to: 1 }] });
  await showPlan({ journeys: [], walkOnly: { id: 'w', dep: t0, arr: t0 + 300, durationS: 300, transfers: 0, walkS: 300, walkM: 300, legs: [leg] } }, B300, 'Kunsthaus');
  const f = fix(130, 2, t0 + 130);
  check(f.walked === 0 && f.live === '170 m to Kunsthaus', `130 m into a walk with no path: none of it drawn as walked (${f.walked} m), "${f.live}"`);
}
{
  // a walk in two parts: the engine's path, then a straight line it found no path for (a station model's way that
  // failed, a moved end): the dot does not go onto the straight part
  NOW = nineAm() - 3600; // (show() moves it on an hour)
  await show(false);
  const st = S.journey.steps[0] as unknown as { lines: LngLat[][]; walks: object[] };
  const l1: LngLat[] = [at(0, 0), at(35, 0), at(70, 0)], l2: LngLat[] = [at(70, 0), Q];
  st.lines = [l1, l2];
  st.walks = [{ ...st.walks[0], coords: l1 }, { coords: l2, steps: null, dist: null, approx: true }];
  S.tracking.geoVersion++;
  fix(20, 0, NOW + 20);
  const f = fix(150, 3, NOW + 160);
  const dot = LOC.userMarker.at!;
  check(R.lengthKm([dot, at(150, 3)]) < 0.0005, `on the straight part, 3 m off it: the dot where GPS says (${Math.round(R.lengthKm([dot, at(150, 0)]) * 1000)} m from the line)`);
  check(f.walked === 70, `drawn as walked: the path, not the straight part (${f.walked} m)`);
}
{
  // a guessed tail, 20 m before the stop: within 25 m of the walk's end the walk is drawn as walked, but the dot stays
  // off the guess
  NOW = nineAm() - 3600;
  await show(true);
  [20, 50, 100, 150].forEach((x) => fix(x, 0, NOW + (x / 220) * 240));
  const f = fix(200, 3, NOW + 200);
  const dot = LOC.userMarker.at!;
  check(R.lengthKm([dot, at(200, 3)]) < 0.0005, `20 m before the stop, on the guessed tail: the dot where GPS says (${Math.round(R.lengthKm([dot, at(200, 0)]) * 1000)} m from the line)`);
  check(f.walked === 200, `and the walk drawn as walked up to you (${f.walked} m)`);
}
{
  // a guessed start, a fix 3 m behind its first point (review Neon 6)
  NOW = nineAm() - 3600;
  await show(false, { approxStart: 1 });
  fix(-3, 0, NOW + 1);
  const dot = LOC.userMarker.at!;
  check(R.lengthKm([dot, at(-3, 0)]) < 0.0005, `3 m behind the start of a guessed start: the dot where GPS says (${Math.round(R.lengthKm([dot, at(0, 0)]) * 1000)} m from its first point)`);
}

console.log('10. the live header and the change card count the same seconds (review finding 5)');
{
  // a bus to I, 155 s on foot to the next stop, which the next bus leaves 165 s after the first arrives
  NOW = nineAm();
  const qJ = quay('j', at(210, 150), 'Bern, Theaterplatz');
  const ride = (id: string, a: Quay, dep: number, b: Quay, arr: number): Leg => create(LegSchema, { kind: { case: 'ride', value: create(RideLegSchema, { tripId: id, serviceDate: '2026-11-24',
    line: { name: id, category: 'B', mode: Mode.BUS, operator: 'BERNMOBIL' }, headsign: 'x', from: { seq: 1, quay: a, dep, aimedDep: dep, live: true },
    to: { seq: 2, quay: b, arr, aimedArr: arr, live: true }, live: LiveState.PREDICTED }) } });
  const arr = NOW + 600, dep = arr + 165;
  const change = walkLeg(WalkKind.TRANSFER, [I, at(210, 75), at(210, 150)], point(I, qI), point(at(210, 150), qJ), arr, 155, {});
  await showPlan({ journeys: [{ id: 'j3', dep: NOW, arr: dep + 300, durationS: dep + 300 - NOW, transfers: 1, walkS: 155, walkM: 150,
    legs: [ride('10', qQ, NOW, qI, arr), change, ride('12', qJ, dep, qR, dep + 300)] }] }, R0, 'Kornhausplatz');
  const ch = S.journey.steps.find((x) => x.type === 'change')!;
  clock = (NOW + 60) * 1000; // no GPS (the last fix is a day old)
  const line = LL.liveParts(Date.now()), head = line ? line.parts.join('') : '';
  check(JS.spareOf(ch).text === '10 s to spare', `the card: "${JS.spareOf(ch).text}"`);
  check(!head.startsWith('Not enough time'), `the header agrees: "${head}"`);
}

console.log('11. got off the tram, the last walk doubling back beside its line: arrived at the destination (review round 4, A)');
{
  // The engine's journey (#60's engine, as it answered Plan) from Bern, Steigerhubel way [7.4121, 46.9386] to an
  // address in Bern's old town [7.44718246, 46.94711594] at 09:00 on 24 November 2026: tram 7 to Bern, Zytglogge
  // (arriving 09:26), then 68 m back west along the tram's line to the address. Moved to 09:00 on a later day.
  // (protobuf JSON of the PlanResponse)
  const recorded = JSON.parse((await import('node:fs')).readFileSync(new URL('test_walktrack_zytglogge.json', import.meta.url), 'utf8')) as JsonValue;
  const ADDR: LngLat = [7.44718246, 46.94711594], NINE = 1795507200; // 2026-11-24 09:00 in Zürich
  /** The recorded journey, moved to 09:00 on a day after every fix so far (shift: by how many seconds). */
  const plan = (): { journeys: Journey[]; shift: number } => {
    const shift = nineAm() - NINE;
    const moved = (o: unknown): unknown => (Array.isArray(o) ? o.map(moved) : o && typeof o === 'object'
      ? Object.fromEntries(Object.entries(o).map(([k, v]) => [k, (k === 'dep' || k === 'arr') && typeof v === 'number' ? v + shift : moved(v)])) : o);
    return { journeys: fromJson(PlanResponseSchema, moved(recorded) as JsonValue).journeys, shift };
  };
  /** h:m:s on the journey's day (unix seconds). */
  const hm = (p: { shift: number }, h: number, m: number, s = 0) => NINE + p.shift + (h - 9) * 3600 + m * 60 + s;
  let p = plan();
  await showPlan(p, ADDR, 'Kramgasse');
  check(steps().join(' ') === 'walk ride walk arrive', `a walk, tram 7, a walk, arrive (${steps().join(' ')})`);
  const onTram = fixAt([7.44590209, 46.94747353], hm(p, 9, 25, 30), 8);
  const there = [fixAt(ADDR, hm(p, 9, 27, 25), 8), fixAt(ADDR, hm(p, 9, 27, 40), 8)];
  check(/^T 7.*get off/i.test(onTram.live), `09:25:30, on the tram: "${onTram.live}"`);
  check(there.every((f) => f.arrived && f.live === 'You have arrived'), `09:27:25 and 09:27:40 at the address: ${there.map((f) => `"${f.live}"`).join(', ')}`);
  // before the tram gets there (a minute before its arrival at 09:26), a fix at the address is the tram passing it
  p = plan();
  await showPlan(p, ADDR, 'Kramgasse');
  fixAt([7.44590209, 46.94747353], hm(p, 9, 24, 0), 8);
  const passing = fixAt(ADDR, hm(p, 9, 24, 50), 8);
  check(!passing.arrived && /^T 7.*get off/i.test(passing.live), `09:24:50 at the address, the tram not at its stop yet: not arrived ("${passing.live}")`);
  // in the minute before its arrival (a tram a little early): at the address, 55 m back along the line from its stop
  p = plan();
  await showPlan(p, ADDR, 'Kramgasse');
  fixAt([7.44590209, 46.94747353], hm(p, 9, 25, 0), 8);
  const early = fixAt(ADDR, hm(p, 9, 25, 45), 8);
  check(early.arrived && early.live === 'You have arrived', `09:25:45 at the address: "${early.live}"`);
}

console.log('\non a line that comes back beside itself: one stray fix does not move you onto its way back');
{
  // A bus as the engine lays it onto the roads (its legs' path and pathAt): 600 m east from A, 60 m north round the
  // turn to B, and 600 m back west to C, 60 m beside the way out. The traveller boards at A and the walks are none.
  const A = at(0, -400), B = at(600, -370), C = at(0, -340);
  const qA = quay('a', A, 'Loop, A'), qB = quay('b', B, 'Loop, B'), qC = quay('c', C, 'Loop, C');
  /** The bus leaving A at `dep`, as the engine plans it. */
  const planAt = (dep: number) => {
    const arr = dep + 240;
    const loop = create(LegSchema, { kind: { case: 'ride', value: create(RideLegSchema, { tripId: 'loop', serviceDate: '2026-11-24', line: { name: '31', category: 'B', mode: Mode.BUS, operator: 'BERNMOBIL' },
      headsign: 'Loop, C', from: { seq: 1, quay: qA, dep }, intermediate: [{ seq: 2, quay: qB, arr: dep + 120, dep: dep + 120 }], to: { seq: 3, quay: qC, arr },
      geometry: pathOf([A, B, C]), path: pathOf([A, at(600, -400), B, at(600, -340), C]), pathAt: [0, 2, 4], live: LiveState.TIMETABLE }) } });
    return { journeys: [{ id: 'loop', dep, arr, durationS: arr - dep, transfers: 0, walkS: 0, walkM: 0, legs: [loop] }] };
  };
  NOW = Math.max(NOW, clock / 1000) + 3600; // after every fix so far (the last journey was on a later day)
  let dep = NOW + 60;
  const plan = planAt(dep);
  await showPlan(plan, C, 'Loop, C');
  const rideStep = S.journey.steps.find((s) => s.type === 'ride') as unknown as { path: LngLat[] };
  check(!!rideStep && rideStep.path.length === 7, `the ride drawn along the engine's way, not through the stops (${rideStep ? rideStep.path.length : 0} points)`);
  const km = (e: number, n: number, when: number) => fixAt(at(e, n), when).km;
  const out = [km(0, -400, dep), km(100, -400, dep + 10), km(200, -400, dep + 20)];
  // 55 m from the way out, 5 m from the way back (which is 960 m on): you cannot have got there in 10 s
  const stray = km(300, -345, dep + 30);
  const after = km(400, -400, dep + 40);
  check(out.every((k, n) => Math.abs(k - n * 0.1) < 0.01), `on the way out: ${out.map((k) => k.toFixed(2)).join(', ')} km`);
  check(stray < 0.4, `the stray fix beside the way back: still on the way out (${stray.toFixed(2)} km, not 0.96)`);
  check(Math.abs(after - 0.4) < 0.01, `and on from there (${after.toFixed(2)} km)`);
  // having really come round: on the way back, beside the way out, it stays on the way back
  const back = [km(600, -360, dep + 120), km(450, -340, dep + 140), km(300, -345, dep + 160)];
  check(back.every((k, n) => k > 0.6 + n * 0.1), `come round, on the way back: ${back.map((k) => k.toFixed(2)).join(', ')} km`);
  // the way out is one straight 600 m segment: a stray fix near its far end 2 s on does not carry you there
  dep += 3600;
  await showPlan(planAt(dep), C, 'Loop, C');
  km(100, -400, dep + 10);
  const far = km(590, -390, dep + 12);
  check(far < 0.3, `a stray fix 490 m on along a straight stretch, 2 s later: ${far.toFixed(2)} km (not 0.59)`);
  // the same fix followed again (the page does every few seconds): no further, not off the route
  const again = fixAt(at(590, -390), dep + 12);
  check(again.km <= far + 0.001 && !again.off, `the same fix again: ${again.km.toFixed(2)} km, ${again.off ? 'off' : 'on'} the route`);
  // the first fix put you on the way back (a stray fix beside it): three fixes in a row on the way out bring you back
  dep += 3600;
  await showPlan(planAt(dep), C, 'Loop, C');
  const wrong = km(300, -345, dep + 60);
  const regain = [km(350, -400, dep + 65), km(400, -400, dep + 70), km(450, -400, dep + 75)];
  check(wrong > 0.9 && regain[2] < 0.5, `put on the way back by a first stray fix (${wrong.toFixed(2)} km), back on the way out by the third fix there: ${regain.map((k) => k.toFixed(2)).join(', ')} km`);
  // GPS lost on the way out, then three fixes in a row on the way back: believed
  dep += 3600;
  await showPlan(planAt(dep), C, 'Loop, C');
  km(100, -400, dep + 10);
  const lost = [km(500, -340, dep + 15), km(450, -340, dep + 17), km(400, -340, dep + 19)];
  check(lost[0] < 0.6 && lost[1] < 0.6 && lost[2] > 0.8, `on the way back only from the third fix in a row there on: ${lost.map((k) => k.toFixed(2)).join(', ')} km`);
}

console.log('\ncoarse GPS (60 m): "Off the route" takes three fixes over 8 s, not two (and waits while a way back is looked for)');
{
  NOW = Math.max(NOW, Math.ceil(clock / 1000)); // (after every fix so far: GPS fixes come in in order)
  await show(false);
  for (const x of [0, 20, 40]) fixAt(at(x, 0), NOW + x, 60);
  const off: ReturnType<typeof fixAt>[] = [];
  for (let k = 1; k <= 12; k++) off.push(fixAt(at(40, 250), NOW + 40 + 2 * k, 60)); // 250 m north, a fix every 2 s
  const first = off.findIndex((f) => f.off);
  check(first >= 3, `not off at the first fixes off it (first "Off the route" at fix ${first + 1}, ${2 * (first + 1)} s)`);
  check(first >= 0 && first < 12 && off[first].live.startsWith('Off the route'), `but said all the same, ${2 * (first + 1)} s on`);
  const back = fixAt(at(45, 0), NOW + 66, 60);
  check(back.off, 'one coarse fix back near the way: still off (it says little)');
  const back2 = fixAt(at(50, 0), NOW + 68, 60), back3 = fixAt(at(55, 0), NOW + 70, 60);
  check(back2.off && !back3.off, 'two in a row near it: back on the route (not at the first)');
}

console.log('\nin a tunnel on the bus: the bar follows the bus while GPS is lost');
{
  NOW = Math.max(NOW, Math.ceil(clock / 1000));
  await show(false);
  walkToStop();
  // on the bus, with it as its times have it (Q to Rathaus 10 m in 20 s, then 390 m in 280 s), up to 310 m in
  const kmAt = (tau: number) => (tau <= 20 ? 0.01 * tau / 20 : 0.01 + 0.39 * (tau - 20) / 280);
  let last: ReturnType<typeof fixAt> | null = null;
  for (const tau of [40, 80, 120, 160, 200, 235]) last = fixAt(at(220 - kmAt(tau) * 1000, 2), DEP + tau);
  check(!!last && last.i === 1, `on the bus (step ${last && last.i})`);
  clock = (DEP + 265) * 1000; // 30 s without a fix
  const bar = (TR.progressTime().t - NOW * 1000) / 1000;
  check(!!last && bar > last.bar + 20, `30 s into the tunnel the bar has moved on with the bus (${last && last.bar.toFixed(0)} s → ${bar.toFixed(0)} s)`);
  const out = fixAt(at(220 - kmAt(270) * 1000, 2), DEP + 270);
  check(out.i === 1 && Math.abs(out.km - (0.22 + kmAt(270))) < 0.01, `out of it, GPS decides again (${out.km.toFixed(3)} km)`);
}

console.log('\narrived for good only by a fix that is itself there, not by a position steadied between two either side (review)');
{
  NOW = Math.max(NOW, Math.ceil(clock / 1000)) + 3600;
  const END = at(300, 0);
  const leg = walkLeg(WalkKind.DIRECT, [at(0, 0), at(100, 0), at(200, 0), END], point(at(0, 0)), point(END), NOW, 230, {});
  await showPlan({ journeys: [], walkOnly: { id: 'w', dep: NOW, arr: NOW + 230, durationS: 230, transfers: 0, walkS: 230, walkM: 300, legs: [leg] } }, END, 'Kunsthaus');
  for (const x of [0, 100, 200]) fixAt(at(x, 0), NOW + x / 1.3);
  for (const dt of [218, 222, 226, 230]) fixAt(at(300, 60), NOW + dt); // standing 60 m north of the destination, 10 m accurate
  const between = fixAt(at(300, -60), NOW + 243, 40); // 60 m south of it, 40 m accurate: steadied about at it
  check(S.tracking.arrivedAt !== S.journey.steps, `not arrived for good (${between.arrived ? 'arrived on the line' : 'not arrived'}, neither fix within 40 m of it)`);
  const away = fixAt(at(150, 0), NOW + 300);
  check(!away.arrived, 'walking back: not arrived');
}

console.log('\nfixes 500 m accurate: GPS is not followed (as before the steadying), never "Off the route" by them (review)');
{
  NOW = Math.max(NOW, Math.ceil(clock / 1000));
  await show(false);
  fixAt(at(20, 0), NOW + 20);
  let off = 0, followed = 0;
  for (let k = 1; k <= 30; k++) {
    clock = (NOW + 20 + 2 * k) * 1000;
    LOC.onPosition({ coords: { longitude: at(20, 250)[0], latitude: at(20, 250)[1], accuracy: 500 }, timestamp: clock });
    const t = S.tracking.track;
    if (t && t.off) off++;
    if (t) followed++;
  }
  check(off === 0, `never "Off the route" (${off} of 30 fixes, ${followed} followed by GPS)`);
}

console.log('a live time without a timetable time (an extra journey) is no forecast');
{
  const t = 1796000000;
  const late = { seq: 1, dep: t + 180, aimedDep: t, live: true }, extra = { seq: 1, dep: t + 180, live: true };
  check(JS.hasForecast(late, 'dep') && JS.lateMin(late, 'dep') === 3, 'a forecast: 3 min late');
  check(!JS.hasForecast(extra, 'dep') && JS.lateMin(extra, 'dep') === 0, 'an extra journey: no forecast, not late');
  check(!JS.hasForecast({ seq: 1, dep: t, aimedDep: t, live: false }, 'dep'), 'the timetable alone: no forecast');
}

console.log('first steps off a through bus');
{
  NOW = Math.ceil(clock / 1000) + 3600;
  DEP = NOW + 30;
  ARR = DEP + 300;
  const ride = bus(), leg = ride.kind.value as RideLeg;
  const to = leg.to!;
  to.quay!.precision = QuayPrecision.EDGE;
  const next = { seq: 4, quay: quay('z', at(-480, 2), 'Bern, Next') };
  const trip = create(TripSchema, { tripId: leg.tripId, serviceDate: leg.serviceDate, line: leg.line,
    calls: [leg.from!, ...leg.intermediate, to, next] });
  const end = at(-60, 2);
  const walk = walkLeg(WalkKind.EGRESS, [R0, end], point(R0, to.quay), point(end), ARR, 90, {});
  await showPlan({ journeys: [{ id: 'exit', dep: DEP, arr: ARR + 90, durationS: 390, legs: [ride, walk] }] }, end, 'Park');
  platforms.set('st:r', { edges: [{ ll: R0, bearing: 270, recordedBearing: true }] });
  const guide = () => LL.liveParts(clock, true)?.parts.join('') || '';
  fixAt(Q, DEP);
  fixAt(at(140, 2), DEP + 40, 4);
  check(!guide().includes('of the bus'), 'no orientation without a recent trip');
  activeTrip = trip;
  check(guide().includes('When you get off, head toward the back of the bus'), 'the last stop gives a direction before getting off: ' + guide());
  check(!LL.liveParts(clock)?.parts.join('').includes('of the bus'), 'no instruction in the planner');
  fixAt(R0, ARR, 4);
  fixAt(at(-175, 2), ARR + 4, 4);
  check(guide().includes('Head toward the back of the bus'), 'same reference just after stepping off: ' + guide());
  fixAt(at(-169, 2), ARR + 8, 4);
  fixAt(at(-162, 2), ARR + 13, 4);
  check(guide().includes('Continue straight') && !guide().includes('of the bus'), 'once moving the bus is no longer needed: ' + guide());
  fixAt(at(-134, 2), ARR + 34, 4);
  check(!guide().includes('Continue straight'), 'no lingering prompt once established');
}

console.log(`\n${passed} passed, ${failed} failed`);
process.exit(failed ? 1 : 0);
