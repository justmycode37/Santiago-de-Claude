// Without its switch the vehicle they sit in is nobody's concern (src/app/own-vehicle.ts): nothing is started, asked, booked or drawn.
//   node --experimental-test-module-mocks apps/web/tests/test_own_off.mts
import { mock } from 'node:test';
import { APP_URL, SRC_URL, eq, fakeModule, finish, group, loadMod, nothing, test } from './test-util.mts';

let listeners = 0,
  asked = 0;
fakeModule('geo-core.ts', {
  onFix: () => listeners++,
  fixAge: () => 500,
  takenFix: () => ({ ll: [7.44, 46.95], acc: 5 }),
});
fakeModule('../rules.ts', { rulesNow: () => () => asked++, loadRules: async () => asked++ });
fakeModule('../now.ts', {
  nowMs: () => 0,
  engineNow: () => 0,
  toNow: (t: number) => t,
  CLOCK: { era: () => 0, nowMs: () => 0, onChange: nothing },
});
fakeModule('tracking.ts', { tripLayout: nothing, tripLive: () => true, wasOnRide: () => true });
fakeModule('live-line.ts', { isClose: nothing, lastSpeed: nothing, waitingToBoard: nothing });
fakeModule('live-engine.ts', { ownTimesCame: () => asked++ });
fakeModule('ride-trouble.ts', { rideTrouble: nothing });
fakeModule('journey-steps.ts', { stopName: nothing });
fakeModule('../toast.ts', { showToast: () => asked++ });
fakeModule('../settings.ts', { SETTINGS: { prefs: () => ({ alightBuzz: true }) } });
Object.assign(globalThis, {
  document: { getElementById: () => null, querySelectorAll: () => [], body: { classList: { contains: () => true } } },
});
mock.timers.enable({ apis: ['setInterval', 'setTimeout'] });

const vehicle = await loadMod('own-vehicle.ts', APP_URL),
  ride = await loadMod('own-ride.ts', APP_URL),
  { journey, tracking } = await loadMod('state.ts', APP_URL),
  { answered } = await loadMod('said.ts', SRC_URL);

group('Without its switch');
test('nothing is started, asked, booked or drawn', () => {
  Object.assign(journey, { conn: {}, steps: [], list: false });
  vehicle.start();
  ride.start();
  mock.timers.tick(60_000);
  const trip = { tripId: 'a', serviceDate: '2026-12-29', calls: [] },
    live = [{ trip, at: 1, fails: 0 }];
  eq(ride.correctTimes([{ legs: [trip], live }]), false);
  eq([live[0].trip === trip, answered(trip) === trip], [true, true]);
  eq([vehicle.ownOn, listeners, asked], [false, 0, 0]);
  eq([vehicle.ownKey(), vehicle.ownDot(), vehicle.ownShown(1)], [null, null, null]);
  eq(vehicle.ownDrawn(trip, 1), null);
  eq([tracking.gotOff, tracking.getOff], [null, null]);
});
finish('own vehicle, off');
