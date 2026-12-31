// Where they were counts no more: the permission taken back, a place abroad, a simulated ride begun or ended. What was worked out from it goes at once, without
// another fix: src/app/geo-core.ts as it is, with own-vehicle.ts, own-ride.ts and the shared rules. The browser's position and permission are the test's own.
//   node --experimental-test-module-mocks apps/web/tests/test_own_forgotten.mts
import { mock } from 'node:test';
import { LiveState, Mode, encodePath } from '../src/kante-api.ts';
import {
  SRC_URL,
  assert,
  callAt,
  east,
  eq,
  fakeClassList,
  fakeModule,
  finish,
  group,
  loadMod,
  memStorage,
  nothing,
  quayAt,
  testAsync,
  withRules,
} from './test-util.mts';
import { LAST_LOCATION, MAP_GRANTED, MAP_PICTURE } from '../src/storage-names.ts';

const g = globalThis as Record<string, unknown>,
  permission = Object.assign(new EventTarget(), { state: 'granted' }),
  storage = memStorage();
let clock = Date.UTC(2026, 11, 29, 12);
Date.now = () => clock;
Object.defineProperty(globalThis, 'navigator', {
  configurable: true,
  value: {
    userAgent: 'test',
    permissions: { query: async () => permission },
    geolocation: { getCurrentPosition: nothing, watchPosition: () => 1, clearWatch: nothing },
  },
});
const early = { requested: true, held: false, restart: nothing };
Object.assign(g, {
  localStorage: storage,
  sessionStorage: memStorage(),
  EARLY_GEO: early,
  window: { isSecureContext: true, EARLY_GEO: early },
  location: { search: '' },
  MutationObserver: class {
    observe() {}
    disconnect() {}
  },
  document: {
    hidden: false,
    body: { classList: fakeClassList(new Set(['following'])) },
    documentElement: { dataset: { page: 'map' }, hasAttribute: () => false },
    addEventListener: nothing,
    getElementById: () => null,
    querySelectorAll: () => [],
  },
  addEventListener: nothing,
});
withRules();
await (await loadMod('rules.ts', SRC_URL)).loadRules();

fakeModule('toast.ts', { showToast: nothing }, SRC_URL);
fakeModule('settings.ts', { SETTINGS: { prefs: () => ({ alightBuzz: true }), onChange: nothing } }, SRC_URL);
let forgot: boolean[] = [];
const passed = -1;
fakeModule('tracking.ts', {
  tripLive: () => true,
  passedAt: () => passed,
  trackingView: () => ({
    exits: [{ i: 0, arrives: step.t1, isAhead: true, wasOn: false, isThere: false, isFar: false }],
  }),
  forgetTrack: (switched: boolean) => ((tracking.track = null), void forgot.push(switched)),
});
fakeModule('live-engine.ts', { ownTimesCame: (correct: boolean) => void (correct && correctTimes([ride])) });
fakeModule('ride-trouble.ts', { rideTrouble: () => null });
fakeModule('journey-steps.ts', { stopName: () => 'Bern' });
mock.timers.enable({ apis: ['setInterval', 'setTimeout'] });

const geo = await loadMod('geo-core.ts'),
  vehicle = await loadMod('own-vehicle.ts'),
  { correctTimes, start } = await loadMod('own-ride.ts'),
  { journey, tracking } = await loadMod('state.ts');
/** The page opens, and the browser says what the permission is. */
async function open() {
  geo.startGeoCore();
  vehicle.start();
  start();
  for (let i = 0; i < 5; i++) await new Promise((r) => setImmediate(r));
}
await open();

/** A tram that leaves the first of its stops, 900 m apart, 40 s after the start of each test. */
const ZERO: LngLat = [7.44, 46.95],
  ROME: LngLat = [12.4964, 41.9028],
  DAY = '2026-12-29',
  STOPS = [0, 900, 1800].map((m) => east(ZERO, m)),
  LINE = { $typeName: 'kante.v1.Line', name: '9', category: 'T', mode: Mode.TRAM, operator: '' };
let ride: ReturnType<typeof tram>, step: { type: string; s: typeof ride; t1: number; arrLL: LngLat; got?: unknown };
function tram(leaves: number) {
  const calls = STOPS.map((p, k) =>
      callAt(k, quayAt(`q${k}`, p, ''), k ? leaves + 120 * k - 20 : undefined, k < 2 ? leaves + 120 * k : undefined),
    ),
    of = { tripId: 'a', serviceDate: DAY, line: LINE, path: encodePath(STOPS), pathAt: [0, 1, 2] },
    trip = { ...of, calls, liveInfo: { state: LiveState.PREDICTED } };
  return {
    type: 'ride',
    line: LINE,
    legs: [{ ...of, from: calls[0], intermediate: [calls[1]], to: calls[2] }],
    stops: calls.map((c) => ({ ...c })),
    to: calls[2],
    seqIdx: [new Map(calls.map((_, k) => [k, k]))],
    live: [{ trip, engine: trip, at: 1, fails: 0 }],
  };
}
const fix = ([longitude, latitude]: LngLat, speed: number, simulated: boolean) => ({
  coords: { longitude, latitude, accuracy: 6, speed, heading: 90 },
  timestamp: clock,
  ...(simulated && { simulated }),
});
const give = (at: LngLat, speed: number, simulated: boolean) =>
  simulated ? geo.simulatePosition(fix(at, speed, true)) : geo.onPosition(fix(at, speed, false));
const second = () => ((clock += 1000), mock.timers.tick(1000));
/** They stand at the first stop, and go off with it. It is 35 s late, and there is something to say already. */
function aboard(simulated: boolean) {
  clock += 3_600_000;
  const leaves = clock / 1000 + 5;
  ride = tram(leaves);
  step = { type: 'ride', s: ride, t1: (leaves + 220) * 1000, arrLL: STOPS[2] };
  Object.assign(journey, { conn: {}, steps: [step], list: false });
  Object.assign(tracking, { gotOff: null, getOff: null, track: null });
  let metres = 0;
  for (let t = -40; t < 60; t++) {
    const speed = Math.min(10, Math.max(0, t));
    metres += speed;
    give(east(ZERO, metres), speed, simulated);
    second();
  }
  tracking.track = { i: 0, kmIn: metres / 1000 };
  tracking.getOff = ride;
  eq(vehicle.ownKey(), `a|${DAY}`, 'they are in it');
  assert(vehicle.ownShown(clock), 'it is drawn where the phone is');
  assert(ride.live[0].trip !== ride.live[0].engine && by() > 0, 'its place makes the times');
  storage.setItem(MAP_PICTURE, '{}');
  if (!simulated) assert(kept()[0], 'the next start would open there');
  forgot = [];
}
/** How much later than the engine has it they come to their stop. */
const by = () => ride.live[0].trip.calls[2].arr! - ride.live[0].engine.calls[2].arr!;
/** The last place and the picture of the map there, and that the page might know them. The tiles are the worker's (test_map_keep.mts). */
const kept = () => [LAST_LOCATION, MAP_PICTURE, MAP_GRANTED].map((name) => storage.getItem(name) !== null);
/** Nothing of where they were is left, before anything else has come. */
function gone(switched: boolean) {
  const { OWN } = vehicle;
  eq(
    [vehicle.ownKey(), vehicle.ownShown(clock), vehicle.ownDot(), OWN.times()],
    [null, null, null, null],
    'the vehicle',
  );
  eq([!!OWN.status?.isGoing, !!OWN.status?.wantsGps, OWN.following(() => 0).detected], [false, false, false]);
  eq([tracking.track, tracking.gotOff, tracking.getOff], [null, null, null], 'the journey');
  eq([ride.live[0].trip === ride.live[0].engine, by()], [true, 0], 'the times of the engine');
  eq(forgot, [switched]);
}
/** Nor does anything come back by itself. */
function stays() {
  for (let i = 0; i < 20; i++) second();
  eq([vehicle.ownKey(), by(), tracking.track, tracking.getOff], [null, 0, null, null]);
}
const allow = (state: string) => ((permission.state = state), permission.dispatchEvent(new Event('change')));

group('Where they were counts no more');
await testAsync('the permission is denied', async () => {
  aboard(false);
  allow('denied');
  gone(false);
  eq(kept(), [false, false, false], 'nor what is kept of the place');
  stays();
});
await testAsync(
  'it is allowed again: the vehicle is found anew, and the browser says no with the next fix',
  async () => {
    allow('granted');
    aboard(false);
    geo.onPositionError({ code: 1 });
    gone(false);
    eq(kept().slice(0, 2), [false, false]);
    stays();
  },
);
await testAsync('what was granted is to be asked for again', async () => {
  allow('granted');
  aboard(false);
  allow('prompt');
  gone(false);
  eq(kept(), [false, false, false]);
  stays();
  aboard(false);
  allow('prompt');
  eq(vehicle.ownKey(), `a|${DAY}`, 'allowed for once, it was not taken back');
});
await testAsync('a fix that fails takes nothing away', async () => {
  allow('granted');
  aboard(false);
  geo.onPositionError({ code: 3 });
  eq([vehicle.ownKey(), forgot, kept()], [`a|${DAY}`, [], [true, true, true]]);
});
await testAsync('they are abroad', async () => {
  aboard(false);
  give(ROME, 10, false);
  gone(false);
  stays();
  eq(geo.isOutside(), true);
});
await testAsync('a simulated ride begins, and ends', async () => {
  aboard(false);
  give(ZERO, 0, true);
  eq([vehicle.ownKey(), tracking.track, tracking.getOff, by(), forgot], [null, null, null, 0, [true]]);
  aboard(true);
  geo.restorePosition();
  eq([vehicle.ownKey(), tracking.track, tracking.getOff, by(), forgot.includes(true)], [null, null, null, 0, true]);
  assert(!forgot.includes(false));
});
await testAsync('a permission taken back during a simulated ride leaves that alone', async () => {
  aboard(true);
  allow('denied');
  eq([vehicle.ownKey(), forgot], [`a|${DAY}`, []]);
  geo.restorePosition();
  gone(true);
  stays();
});
for (const now of ['denied', 'prompt'])
  await testAsync(`it was taken back while the page was closed (${now})`, async () => {
    allow('granted');
    aboard(false);
    eq(kept(), [true, true, true]);
    geo.resetGeoCore();
    permission.state = now;
    forgot = [];
    await open();
    eq([vehicle.ownKey(), vehicle.ownDot(), geo.userLngLat, geo.hereLately()], [null, null, null, null]);
    eq([kept(), forgot.includes(false)], [[false, false, false], true]);
    stays();
  });
finish('position forgotten');
