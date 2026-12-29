// The followed journey and the vehicle they sit in (src/app/own-ride.ts): "Get off now" once, its times, and the ride they have got off.
//   node --experimental-test-module-mocks apps/web/tests/test_own_ride.mts
import { mock } from 'node:test';
import {
  APP_URL,
  SRC_URL,
  callAt,
  east,
  eq,
  fakeModule,
  finish,
  group,
  loadMod,
  nothing,
  quayAt,
  test,
  withRules,
} from './test-util.mts';

const ZERO: LngLat = [7.44, 46.95],
  DAY = '2026-12-29',
  T0 = Date.UTC(2026, 11, 29, 12),
  call = (seq: number, m: number, t: number) =>
    callAt(seq, quayAt(`q${seq}`, east(ZERO, m), ''), T0 / 1000 + t, T0 / 1000 + t);
/** What the rules say of the vehicle: given here, they have their own tests. */
const own: { status: object | null; times: object | null; plans: unknown[] } = { status: null, times: null, plans: [] };
let news = 0,
  now = T0;
const track = (kmIn: number, more = {}) => ({ i: 0, kmIn, km: kmIn, d: 2, cost: 0, off: false, ...more });
const seen = { acc: 8, speed: 10, ll: east(ZERO, 2000) };
fakeModule('own-vehicle.ts', {
  OWN: {
    get status() {
      return own.status;
    },
    times: () => own.times,
    follow: (p: unknown) => own.plans.push(p),
    look: nothing,
  },
  ownKey: () => (own.status as { id?: string } | null)?.id ?? null,
});
fakeModule('tracking.ts', { tripLayout: () => ({ lens: [2, 0.3] }), tripLive: () => true, wasOnRide: () => true });
fakeModule('live-line.ts', {
  isClose: (_: unknown, km: number) => km > 1,
  lastSpeed: () => 10,
  waitingToBoard: () => false,
});
fakeModule('live-engine.ts', { ownTimesCame: () => news++ });
fakeModule('ride-trouble.ts', { rideTrouble: () => null });
fakeModule('geo-core.ts', { fixAge: () => 500, takenFix: () => seen });
fakeModule('journey-steps.ts', { stopName: () => 'Bern' });
fakeModule('../toast.ts', { showToast: nothing });
fakeModule('../settings.ts', { SETTINGS: { prefs: () => ({ alightBuzz: true }) } });
fakeModule('../now.ts', {
  nowMs: () => now,
  engineNow: () => now / 1000,
  toNow: (t: number) => t,
  CLOCK: { era: () => 0, nowMs: () => now, onChange: nothing },
});
Object.assign(globalThis, {
  document: {
    hidden: false,
    getElementById: () => null,
    querySelectorAll: () => [],
    body: { classList: { contains: (c: string) => c === 'following' } },
  },
});
withRules();
await (await loadMod('rules.ts', SRC_URL)).loadRules();
mock.timers.enable({ apis: ['setInterval', 'setTimeout'] });
const { journey, tracking } = await loadMod('state.ts', APP_URL);
const { correctTimes, start } = await loadMod('own-ride.ts');
start();
const second = () => ((now += 1000), mock.timers.tick(1000));

const calls = [call(0, 0, 0), call(1, 1000, 100), call(2, 2000, 200)];
const trip = { tripId: 'a', serviceDate: DAY, calls, path: '', pathAt: [], liveInfo: { state: 1 } };
const leg = {
  tripId: 'a',
  serviceDate: DAY,
  from: calls[0],
  to: calls[2],
  intermediate: [calls[1]],
  path: '',
  pathAt: [],
};
const ride = {
  type: 'ride',
  legs: [leg],
  line: {},
  stops: calls.map((c) => ({ ...c })),
  to: calls[2],
  seqIdx: [
    new Map([
      [0, 0],
      [1, 1],
      [2, 2],
    ]),
  ],
  live: [{ trip, at: 1, fails: 0 }],
};
type Step = { type: string; s?: typeof ride; t1?: number; arrLL?: LngLat; got?: unknown };
const step: Step = { type: 'ride', s: ride, t1: T0 + 200_000, arrLL: east(ZERO, 2000) };
Object.assign(journey, { conn: {}, steps: [step, { type: 'walk' }], list: false });
const id = `a|${DAY}`;

group('The followed ride');
test('"Get off now" comes once, as it comes into their stop', () => {
  own.status = { id, isGoing: true, stands: null, gotOff: null };
  const said: number[] = [];
  for (let t = 0; t < 230; t++) {
    tracking.track = track(Math.min(2, t / 100));
    if (t === 200) own.status = { ...own.status, stands: { seq: 2 } };
    second();
    if (tracking.getOff === ride) said.push(t), (tracking.getOff = null);
  }
  eq(said.length, 1, `at ${said}`);
  eq(said[0] >= 185 && said[0] <= 200, true, `at ${said}`);
});
test('its place makes the times, and the engine’s own are what the next ones begin with', () => {
  own.times = { id, isSeen: true, times: [{ seq: 2, arr: T0 / 1000 + 260, dep: null }] };
  eq(correctTimes([ride]), true);
  eq([ride.live[0].trip.calls[2].arr, ride.stops[2].arr, ride.live[0].at], [T0 / 1000 + 260, T0 / 1000 + 260, 1]);
  eq(correctTimes([ride]), false, 'no news');
  own.times = { id: 'b', isSeen: true, times: [{ seq: 2, arr: 0, dep: null }] };
  eq(correctTimes([ride]), false, 'not of another vehicle');
  eq(trip.calls[2].arr, T0 / 1000 + 200, 'the answer stays as it was');
});
test('off it: the ride is over for them, until they are in it again', () => {
  own.status = { id: null, stands: null, gotOff: { id, seq: 2, t: now / 1000 - 3, at: [46.95, 7.4662] } };
  second();
  eq(tracking.gotOff === ride, true);
  eq(step.got, { at: now - 4000, ll: [7.4662, 46.95] });
  eq(own.plans.at(-1), null, 'nothing more is expected of it');
  own.status = { ...own.status, id };
  second();
  eq(tracking.gotOff, null);
});
finish('own ride');
