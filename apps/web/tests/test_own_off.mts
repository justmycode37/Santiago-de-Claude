// The vehicle they sit in is looked for in any page (src/app/own-vehicle.ts). With `?own=0` it is nobody's concern: nothing is started, asked, booked or drawn.
//   node --experimental-test-module-mocks apps/web/tests/test_own_off.mts
import { mock } from 'node:test';
import { APP_URL, SRC_URL, eq, fakeModule, finish, group, loadMod, nothing, test } from './test-util.mts';

type Listener = (fix: object) => void;
let listeners = 0,
  kept = 0,
  asked = 0,
  synced = 0,
  hears: Listener | null = null,
  needs = () => [''];
/** What the rules answer to a fix. */
const said = { wantsGps: false };
fakeModule('geo-core.ts', {
  onForgotten: () => kept++,
  onFix: (fn: Listener) => void (listeners++, (hears = fn)),
  wantFixes: (fn: () => string[]) => void (needs = fn),
  syncWatch: () => synced++,
  fixAge: () => 500,
  takenFix: () => ({ ll: [7.44, 46.95], acc: 5 }),
});
fakeModule('../rules.ts', {
  rulesThere: () => undefined,
  rulesNow: () => () => (asked++, { ...said }),
  loadRules: async () => asked++,
});
fakeModule('../now.ts', {
  nowMs: () => 0,
  engineNow: () => 0,
  toNow: (t: number) => t,
  CLOCK: { era: () => 0, nowMs: () => 0, onChange: nothing },
});
fakeModule('tracking.ts', { tripLive: () => true });
fakeModule('follow.ts', { follow: () => asked++, hosts: {}, lastView: nothing });
fakeModule('live-line.ts', { isClose: nothing, lastSpeed: nothing, waitingToBoard: nothing });
fakeModule('live-engine.ts', { ownTimesCame: () => asked++ });
fakeModule('ride-trouble.ts', { rideTrouble: nothing });
fakeModule('journey-steps.ts', { stopName: nothing });
fakeModule('../toast.ts', { showToast: () => asked++ });
fakeModule('../settings.ts', { SETTINGS: { prefs: () => ({ alightBuzz: true }), onChange: () => listeners++ } });
Object.assign(globalThis, {
  document: { getElementById: () => null, querySelectorAll: () => [], body: { classList: { contains: () => true } } },
});
Object.assign(globalThis, { location: { search: '?own=0' } });
mock.timers.enable({ apis: ['setInterval', 'setTimeout'] });

const vehicle = await loadMod('own-vehicle.ts', APP_URL),
  ride = await loadMod('own-ride.ts', APP_URL),
  { journey, tracking } = await loadMod('state.ts', APP_URL),
  { answered } = await loadMod('said.ts', SRC_URL);

group('Left out for a visit');
test('nothing is started, asked, booked or drawn', () => {
  Object.assign(journey, { conn: {}, steps: [], list: false });
  vehicle.start();
  ride.start();
  mock.timers.tick(60_000);
  const trip = { tripId: 'a', serviceDate: '2026-12-29', calls: [] },
    live = [{ trip, at: 1, fails: 0 }];
  eq(ride.correctTimes([{ legs: [trip], live }]), false);
  eq([live[0].trip === trip, answered(trip) === trip], [true, true]);
  eq([vehicle.ownOn, listeners, kept, asked], [false, 0, 0, 0]);
  eq([vehicle.ownKey(), vehicle.ownDot(), vehicle.ownShown(1)], [null, null, null]);
  eq(vehicle.ownDrawn(trip, 1), null);
  eq(tracking.getOff, null);
});

group('For everybody else');
test('it is on without a word in the address, and asks for good fixes while they go in a vehicle', async () => {
  for (const [search, is] of [
    ['', true],
    ['?own=1', true],
    ['?from=Bern', true],
    ['?own=0', false],
  ] as const) {
    Object.assign(globalThis, { location: { search } });
    eq((await loadMod(`own-vehicle.ts?${search.slice(1)}#${is}`, APP_URL)).ownOn, is, search);
  }
  Object.assign(globalThis, { location: { search: '' } });
  const on = await loadMod('own-vehicle.ts?on', APP_URL);
  on.start();
  eq([listeners, kept, needs()], [1, 1, []]);
  const fix = { ll: [7.44, 46.95], acc: 60, t: 0, speed: 20, course: 90 };
  hears!(fix);
  eq([asked > 0, needs(), synced], [true, [], 0]);
  said.wantsGps = true;
  hears!(fix);
  hears!(fix);
  eq([needs(), synced], [['vehicle'], 1], 'asked anew once, not with each fix');
  said.wantsGps = false;
  hears!(fix);
  eq([needs(), synced], [[], 2]);
});
finish('own vehicle, on and off');
