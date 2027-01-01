// The followed journey and the vehicle they sit in (src/app/own-ride.ts): what is planned of it, its times, and how "Get off now" is said.
// When it is said is the rules' (engine/rust/crates/rules/src/follow/tests.rs).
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
const lengthAsked: unknown[][] = [];
const felt: object[] = [];
const OWN = {
  get status() {
    return own.status;
  },
  times: () => own.times,
  follow: (p: unknown) => own.plans.push(p),
  look: nothing,
  felt: (f: object[]) => void felt.push(...f),
};
fakeModule('own-vehicle.ts', {
  OWN,
  ownOn: true,
  ownMap: { lengthOf: (v: object, at: LngLat) => (lengthAsked.push([v, at]), 33) },
  ownKey: () => (own.status as { id?: string } | null)?.id ?? null,
});
/** The position counts no more: what the page's own listeners make of it (test_own_forgotten.mts has the real permission). */
let passed: number | null = null;
let forget: (switched: boolean) => void = nothing;
const fixed = { simulated: false };
fakeModule('geo-core.ts', { takenFix: () => fixed, onForgotten: (fn: typeof forget) => void (forget = fn) });
/** Who listens to what the phone feels. */
const feels = new Set<(felt: object[]) => void>();
fakeModule('../motion.ts', {
  onMotion: (fn: (felt: object[]) => void) => (feels.add(fn), () => void feels.delete(fn)),
});
const hosts: { getOff(ride: object | null, rings: boolean): void } = { getOff: nothing };
fakeModule('follow.ts', { follow: nothing, hosts, lastView: () => ({ passed }) });
fakeModule('tracking.ts', { tripLive: () => true });
fakeModule('live-engine.ts', { ownTimesCame: () => news++ });
fakeModule('ride-trouble.ts', { rideTrouble: () => null });
fakeModule('journey-steps.ts', { stopName: () => 'Bern' });
fakeModule('../toast.ts', { showToast: nothing });
fakeModule('../settings.ts', { SETTINGS: { prefs: () => ({ alightBuzz: true }), onChange: nothing } });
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
const { loadRules, rulesNow } = await loadMod('rules.ts', SRC_URL);
await loadRules();
// (which ride it is, its plan and its times are asked of the rules as ever)
const { OwnVehicle } = await loadMod('own.ts', SRC_URL);
Object.setPrototypeOf(OWN, new OwnVehicle(rulesNow, () => ({ engine: now / 1000, device: now / 1000 })));
mock.timers.enable({ apis: ['setInterval', 'setTimeout'] });
const { journey, tracking } = await loadMod('state.ts', APP_URL);
const { correctTimes, start } = await loadMod('own-ride.ts');
const { held } = await loadMod('said.ts', SRC_URL);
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
test('"Get off now" is on show until it does not hold any more; behind another page the browser says it', () => {
  const notices: string[] = [],
    Notice = class {
      static permission = 'granted';
      private readonly text: string;
      constructor(text: string) {
        notices.push((this.text = text));
      }
      close = () => void notices.push(`no more: ${this.text}`);
    };
  hosts.getOff(ride, true);
  eq([tracking.getOff === ride, tracking.getOffNo, news], [true, 1, 1]);
  hosts.getOff(ride, false);
  eq([tracking.getOffNo, news], [1, 1], 'once');
  hosts.getOff(null, false);
  eq([tracking.getOff, tracking.getOffNo, news], [null, 1, 2]);
  Object.assign(globalThis, { Notification: Notice });
  hosts.getOff(ride, true);
  eq(notices, [], 'the page itself says it');
  Object.assign((globalThis as unknown as { document: object }).document, { hidden: true });
  hosts.getOff(ride, true);
  hosts.getOff(null, false);
  eq(notices, ['Get off now: Bern', 'no more: Get off now: Bern']);
  Object.assign((globalThis as unknown as { document: object }).document, { hidden: false });
});
test('its place makes the times, and the engine’s own are what the next ones begin with', () => {
  own.times = { id, isSeen: true, times: [{ seq: 2, arr: T0 / 1000 + 260, dep: null }] };
  eq(correctTimes([ride]), true);
  eq([ride.live[0].trip.calls[2].arr, ride.stops[2].arr, ride.live[0].at], [T0 / 1000 + 260, T0 / 1000 + 260, 1]);
  eq(correctTimes([ride]), false, 'no news');
  own.times = { id: 'b', isSeen: true, times: [{ seq: 2, arr: 0, dep: null }] };
  eq(correctTimes([ride]), true, 'those of another vehicle are none of this ride');
  eq(ride.live[0].trip.calls[2].arr, T0 / 1000 + 200, 'the engine’s hold again');
  eq(trip.calls[2].arr, T0 / 1000 + 200, 'the answer stays as it was');
});
test('the engine’s own times hold again once its place makes none, and are what the engine is asked with', () => {
  const asked = () =>
      held({
        parts: [ride],
        legs: [{ kind: { case: 'ride', value: { from: calls[0], to: calls[2] } } }],
      }).legs[0].kind.value.lastArr,
    makes = (arr: number) => {
      own.times = { id, isSeen: true, times: [{ seq: 2, arr: T0 / 1000 + arr, dep: null }] };
      correctTimes([ride]);
      return ride.live[0]!.trip!.calls[2]!.arr! - T0 / 1000;
    };
  eq([makes(300), asked()], [300, T0 / 1000 + 200]);
  own.times = null;
  eq(correctTimes([ride]), true);
  eq([ride.live[0].trip === trip, ride.stops[2].arr, asked()], [true, T0 / 1000 + 200, T0 / 1000 + 200]);
  eq(correctTimes([ride]), false);
  eq([makes(260), makes(205)], [260, 200], 'as good as on time');
});
test('it is as long as it is drawn: the operator’s own vehicle, by its trip and where it is boarded', () => {
  Object.assign(journey, { steps: [step, { type: 'walk' }] });
  own.status = { id: null, stands: null, gotOff: null };
  tracking.track = null;
  second();
  eq((own.plans.at(-1) as { id: string; length: number }).length, 33);
  eq(lengthAsked.at(-1), [{ tripId: 'a', serviceDate: DAY, line: {} }, ZERO]);
});
test('a ride that is cancelled is not looked for, and the one that runs is', () => {
  const [off, on] = [
    {
      ...ride,
      legs: [{ ...leg, tripId: 'off' }],
      live: [{ trip: { ...trip, tripId: 'off', cancelled: true }, at: 1 }],
    },
    { ...ride, legs: [{ ...leg, tripId: 'on' }], live: [{ trip: { ...trip, tripId: 'on', cancelled: false }, at: 1 }] },
  ];
  own.status = { id: null, stands: null, gotOff: null };
  tracking.track = null;
  const planned = (...rides: object[]) => {
    Object.assign(journey, { steps: rides.map((s) => ({ ...step, s, t1: now + 500_000 })) });
    second();
    return (own.plans.at(-1) as { id: string } | null)?.id ?? null;
  };
  eq([planned(on), planned(off)], [`on|${DAY}`, null]);
  eq(planned(off, on), null, 'nor the one after it before they are on the way there');
  tracking.track = { i: 1, off: false };
  eq(planned(off, on), `on|${DAY}`);
  // (known from the plan only, the vehicle has not been asked for yet)
  const planOff = { ...off, legs: [{ ...leg, tripId: 'off', cancelled: true }], live: [{ trip: null, at: null }] };
  tracking.track = null;
  eq(planned(planOff), null);
  // (got off the first, and where that was is forgotten)
  eq(planned(ride, on), id);
  passed = 0;
  eq(planned(ride, on), `on|${DAY}`);
  passed = null;
});
test('a position that counts no more takes with it the times that were made of it', () => {
  news = 0;
  forget(false);
  eq(news, 1);
});
test('what the phone feels is listened to near their stop, and at no other time', () => {
  const is = (more: object | null) => (
    (own.status = more && { id, stands: null, gotOff: null, ...more }), second(), feels.size
  );
  eq([is(null), is({}), is({ isNearExit: true }), is({ isNearExit: true })], [0, 0, 1, 1]);
  const one = { t: now / 1000, x: 0, y: 0, z: 9.81 };
  for (const tell of feels) tell([one]);
  eq(felt, [one]);
  eq([is({ isNearExit: false }), is({ isNearExit: true })], [0, 1]);
  forget(false);
  eq(feels.size, 0, 'at once, as where they are counts no more');
  fixed.simulated = true;
  eq(is({ isNearExit: true }), 0, 'a ride that is only simulated');
  fixed.simulated = false;
  eq(is({ isNearExit: true }), 1);
  journey.conn = null;
  own.status = { id: null, isNearExit: true };
  second();
  eq(feels.size, 0, 'no journey is followed');
  journey.conn = {};
  own.status = null;
  second();
});
test('without a journey nothing is followed', () => {
  Object.assign(journey, { conn: null, steps: [] });
  own.plans.length = 0;
  second();
  eq([own.plans.at(-1), own.plans.length > 0], [null, true]);
});
finish('own ride');
