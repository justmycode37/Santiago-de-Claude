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
const lengthAsked: unknown[][] = [];
const felt: object[] = [];
const track = (kmIn: number, more = {}) => ({ i: 0, kmIn, km: kmIn, d: 2, cost: 0, off: false, ...more });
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
let passed = -1;
let forget: (switched: boolean) => void = nothing,
  forgotten: boolean[] = [];
const fixed = { simulated: false };
fakeModule('geo-core.ts', { takenFix: () => fixed, onForgotten: (fn: typeof forget) => void (forget = fn) });
/** Who listens to what the phone feels. */
const feels = new Set<(felt: object[]) => void>();
fakeModule('../motion.ts', {
  onMotion: (fn: (felt: object[]) => void) => (feels.add(fn), () => void feels.delete(fn)),
});
fakeModule('tracking.ts', {
  tripLive: () => true,
  passedAt: () => passed,
  forgetTrack: (switched: boolean) => ((tracking.track = null), void forgotten.push(switched)),
  trackingView: () => ({
    exits: journey.steps.flatMap((st: Step, i: number) =>
      st.s
        ? [
            {
              i,
              arrives: st.t1,
              // (as the shared rules have it: a ride they have got off from is past, also once it is forgotten where that was)
              isAhead: !tracking.track?.off && !tracking.track?.missed && tracking.gotOff !== st.s && i > passed,
              wasOn: false,
              isThere: !!(own.status as { stands?: unknown } | null)?.stands,
              isFar: !!tracking.track && tracking.track.kmIn < 1,
            },
          ]
        : [],
    ),
  }),
});
fakeModule('live-engine.ts', { ownTimesCame: () => news++ });
fakeModule('ride-trouble.ts', { rideTrouble: () => null });
fakeModule('journey-steps.ts', { stopName: () => 'Bern' });
fakeModule('../toast.ts', { showToast: nothing });
const prefs = { alightBuzz: true };
let changed = nothing;
fakeModule('../settings.ts', { SETTINGS: { prefs: () => prefs, onChange: (fn: () => void) => void (changed = fn) } });
const wants = (is: boolean) => ((prefs.alightBuzz = is), changed());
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
/** A ride of its own (nothing has been said of it), `arrives` seconds from now. */
let rides = 0;
function another(arrives: number) {
  const stop = call(++rides + 10, 2000, (now - T0) / 1000 + arrives),
    s = { ...ride, legs: [{ ...leg, to: stop }], to: stop };
  Object.assign(journey, { steps: [{ ...step, s, t1: now + arrives * 1000 }, { type: 'walk' }] });
  own.status = { id: null, stands: null, gotOff: null };
  tracking.getOff = null;
  return s;
}
test('what was said too early goes from the header, and what comes then is said anew', () => {
  const s = another(20);
  tracking.track = null;
  for (let t = 0; t < 20 && !tracking.getOff; t++) second();
  eq(tracking.getOff === s, true);
  const no = tracking.getOffNo;
  tracking.track = track(0.5);
  journey.steps[0].t1 = now + 300_000;
  second();
  eq(tracking.getOff, null, 'far from there still');
  for (let t = 0; t < 400 && !tracking.getOff; t++) (tracking.track = track(Math.min(2, 0.5 + t / 200))), second();
  eq([tracking.getOff === s, tracking.getOffNo], [true, no + 1]);
});
test('off the route, or with a ride missed, none comes', () => {
  for (const more of [{ off: true }, { missed: step }]) {
    another(20);
    tracking.track = null;
    second();
    tracking.track = track(1, more);
    for (let t = 0; t < 60; t++) second();
    eq(tracking.getOff, null);
  }
});
test('after a sleep only what still holds is said', () => {
  tracking.track = null;
  another(60);
  second();
  now += 600_000;
  second();
  second();
  eq(tracking.getOff, null, 'long over');
  const s = another(60);
  second();
  now += 90_000;
  second();
  eq(tracking.getOff === s, true, 'it may stand there still');
  another(60);
  second();
  now += 90_000;
  journey.steps[0].t1 = now + 120_000;
  second();
  eq(tracking.getOff, null, 'it is late: booked again');
  for (let t = 0; t < 125 && !tracking.getOff; t++) second();
  eq(!!tracking.getOff, true);
  Object.assign(journey, { steps: [step, { type: 'walk' }] });
});
test('it is as long as it is drawn: the operator’s own vehicle, by its trip and where it is boarded', () => {
  Object.assign(journey, { steps: [step, { type: 'walk' }] });
  own.status = { id: null, stands: null, gotOff: null };
  [tracking.track, tracking.gotOff] = [null, null];
  second();
  eq((own.plans.at(-1) as { id: string; length: number }).length, 33);
  eq(lengthAsked.at(-1), [{ tripId: 'a', serviceDate: DAY, line: {} }, ZERO]);
});
/** Until `seconds` have gone by, or it is said. */
const until = (seconds: number) => {
  let t = 0;
  while (t < seconds && !tracking.getOff) second(), t++;
  return t;
};
test('with "Vibrate before your stop" switched off it is never said, and switched off as it is being said it goes at once', () => {
  tracking.track = null;
  wants(false);
  another(60);
  const no = tracking.getOffNo;
  eq([until(90), tracking.getOff, tracking.getOffNo], [90, null, no], 'neither in the header nor aloud');
  wants(true);
  const s = another(60);
  until(90);
  eq(tracking.getOff === s, true);
  news = 0;
  wants(false);
  eq([tracking.getOff, news > 0], [null, true], 'without a second more, and the sheet is told');
  eq([until(60), tracking.getOff], [60, null]);
  wants(true);
  eq([until(30), tracking.getOffNo], [30, no + 1], 'and it is not said twice');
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
  tracking.track = track(0, { i: 1 });
  eq(planned(off, on), `on|${DAY}`);
  // (known from the plan only, the vehicle has not been asked for yet)
  const planOff = { ...off, legs: [{ ...leg, tripId: 'off', cancelled: true }], live: [{ trip: null, at: null }] };
  tracking.track = null;
  eq(planned(planOff), null);
  // (got off the first, and where that was is forgotten)
  eq(planned(ride, on), id);
  passed = 0;
  eq(planned(ride, on), `on|${DAY}`);
  passed = -1;
});
test('a position that counts no more takes with it what was made of it', () => {
  Object.assign(journey, { steps: [step, { type: 'walk' }] });
  for (const switched of [false, true]) {
    step.got = undefined;
    own.status = { id: null, stands: null, gotOff: { id, seq: 2, t: now / 1000 - 3, at: [46.95, 7.4662] } };
    second();
    eq([tracking.gotOff === ride, !!step.got], [true, true]);
    const s = another(20);
    journey.steps = [step, ...journey.steps];
    tracking.track = null;
    until(20);
    eq([tracking.getOff === s, tracking.getOffNo > 0], [true, true]);
    own.status = null;
    [forgotten, news] = [[], 0];
    passed = switched ? -1 : 0;
    forget(switched);
    eq([tracking.gotOff, step.got, tracking.getOff, tracking.track], [null, undefined, null, null]);
    eq([forgotten, news > 0], [[switched], true], 'its times are looked at again');
    const no = tracking.getOffNo;
    until(20);
    eq(tracking.getOffNo - no, switched ? 1 : 0, 'the times alone do not say it again, but for a simulated ride');
    tracking.getOff = null;
  }
  passed = -1;
  // (what they did there themselves is not from the vehicle)
  const mine = { at: 1, ll: ZERO };
  step.got = mine;
  forget(false);
  eq(step.got === mine, true);
  step.got = undefined;
  Object.assign(journey, { steps: [step, { type: 'walk' }] });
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
test('off it: the ride is over for them, until they are in it again', () => {
  own.status = { id: null, stands: null, gotOff: { id, seq: 2, t: now / 1000 - 3, at: [46.95, 7.4662] } };
  second();
  eq(tracking.gotOff === ride, true);
  eq(step.got, { at: now - 4000, ll: [7.4662, 46.95] });
  eq(own.plans.at(-1), null, 'nothing more is expected of it');
  own.status = { ...own.status, id };
  second();
  eq(tracking.gotOff, null);
  own.status = { ...own.status, id: null };
  second();
  eq(tracking.gotOff === ride, true);
  another(500);
  second();
  eq(tracking.gotOff, null, 'not in another journey');
  Object.assign(journey, { conn: null, steps: [] });
  own.plans.length = 0;
  second();
  eq(own.plans.at(-1), null, 'no journey: nothing is followed');
  eq(own.plans.length > 0, true);
});
finish('own ride');
