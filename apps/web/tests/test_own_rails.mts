// When the page asks for the measured tracks of the whole country (src/app/live-vehicles.ts, own-rails.ts): for who is found to sit in a vehicle on rails, and for nobody else.
// The page's own parts, with the shared rules; the map, the phone's places, the engine's answers and the worker are the test's own.
//   node --experimental-test-module-mocks apps/web/tests/test_own_rails.mts
import { spawnSync } from 'node:child_process';
import { LiveState, Mode, encodePath, type StopCall, type Trip } from '../src/kante-api.ts';
import { C, SRC_URL, anyProxy, assert, callAt, east, eq, fakeModule, fakePkg, finish, group } from './test-util.mts';
import { loadMod, nothing, quayAt, settle, test, testAsync, way, withRules } from './test-util.mts';

const OFF = process.env.OWN_OFF === '1';
withRules();
const T0 = Date.parse('2026-12-17T10:00:00Z');
let ms = 0,
  hears: (fix: object) => void = nothing,
  answer: object[] = [];
const asked: { type: string; dirUrl?: string }[] = [],
  net = { saveData: false },
  phone = { onLine: true, connection: net };
Date.now = () => T0 + ms;
performance.now = () => ms;
Object.defineProperty(globalThis, 'navigator', { value: phone, configurable: true });
class Worker {
  onmessage = nothing;
  postMessage(m: { type: string }) {
    asked.push(m);
  }
}
Object.assign(globalThis, {
  ...{ window: globalThis, addEventListener: nothing, Worker, __LINES_WORKER__: 'lines.js', __RAILS_DIR__: 'rails-1' },
  ...{ requestAnimationFrame: nothing, cancelAnimationFrame: nothing, location: { search: OFF ? '?own=0' : '' } },
  matchMedia: () => ({ matches: false, addEventListener: nothing }),
  document: {
    ...{ hidden: false, baseURI: 'http://x/', timeline: { currentTime: 0 }, addEventListener: nothing },
    ...{ documentElement: { dataset: { page: 'map' } }, querySelectorAll: () => [], getElementById: () => null },
    body: { classList: { contains: () => false } },
  },
});
fakePkg('maplibre-gl', {
  Popup: class {
    on = nothing;
    remove = nothing;
  },
});
const [W, S, E, N] = [7.4, 46.9, 7.5, 47];
fakeModule('map.ts', {
  engine: { update: nothing, hit: () => null },
  map: {
    ...{ triggerRepaint: nothing, on: nothing, getZoom: () => 16, getPitch: () => 0, isMoving: () => false },
    getCenter: () => ({ lat: 46.95, lng: 7.44, toArray: () => [7.44, 46.95] }),
    getBounds: () => ({
      ...{ getWest: () => W, getSouth: () => S, getEast: () => E, getNorth: () => N },
      toArray: () => [
        [W, S],
        [E, N],
      ],
    }),
    getCanvas: () => ({ clientWidth: 1200, clientHeight: 800 }),
    getSource: () => null,
    getCenterElevation: () => 0,
  },
  transportSource: () => null,
});
fakeModule('geo-core.ts', {
  ...{ onForgotten: nothing, onAccess: nothing, wantFixes: nothing, syncWatch: nothing, fixAge: () => 0 },
  ...{ onFix: (fn: typeof hears) => void (hears = fn), takenFix: () => null },
});
fakeModule('search-map.ts', { publicMap: () => true });
fakeModule('platforms.ts', {
  ...{ PLATFORMS: new Map(), addMapTap: nothing, platformDetail: {}, platformPopup: { remove: nothing } },
  ...{ platformsReady: Promise.resolve(), startPlatforms: nothing },
});
fakeModule('sheet.ts', { h: nothing, kBadge: nothing, kBtn: nothing, kSeen: nothing, nameSpan: nothing });
fakeModule('vehicle-3d.ts', {
  ...{ BRIDGE_ZOOM: 14, TILTED: 3, groundAt: () => 0, view3D: () => null, wayDown: () => null, wayHeight: () => 0 },
});
fakeModule('map13-pace.ts', { isCovered: () => false, when3dWanted: nothing });
fakeModule('halls.ts', { hallsInSight: () => [], isUnder: () => false });
fakeModule('../shell/look.ts', { lookIs13: () => true });
fakeModule('../layers.ts', { LAYERS: anyProxy(), popupLayer: nothing });
fakeModule('../toast.ts', { reloadAction: nothing, showToast: nothing });
fakeModule('settings.ts', { SETTINGS: { prefs: () => ({}), onChange: nothing } }, SRC_URL);
fakeModule('../theme.ts', { currentTheme: () => 'light', onThemeChange: nothing });
fakeModule('../station3d.ts', { Station3D: { has: () => null }, stationRouter: () => null });
fakeModule('../lazy.ts', { LoadError: Error, load: nothing, reloadNote: () => null });
fakeModule(
  'engine.ts',
  { KANTE: { available: () => true, vehicles: async () => ({ t: Date.now() / 1000, vehicles: answer }) } },
  SRC_URL,
);

await (await loadMod('rules.ts', SRC_URL)).loadRules();
const live = await loadMod('live-vehicles.ts'),
  { OWN, ownOn, start } = await loadMod('own-vehicle.ts');
start();
live.start();

const ZERO: LngLat = [7.44, 46.95],
  DAY = '2026-12-17',
  STOPS = [0, 900, 1800].map((m) => east(ZERO, m)),
  path = encodePath(STOPS);
/** It leaves the first stop forty seconds from now, and needs two minutes from each stop to the next. */
function ride(id: string, mode: Mode) {
  const go = T0 / 1000 + ms / 1000 + 40,
    line = { $typeName: 'kante.v1.Line' as const, name: '9', category: '', mode, operator: '' },
    of = { tripId: id, serviceDate: DAY, line, path, pathAt: [0, 1, 2] },
    calls = STOPS.map(
      (p, k): StopCall =>
        callAt(k, quayAt(`q${k}`, p, ''), k ? go + 120 * k - 20 : undefined, k < 2 ? go + 120 * k : undefined),
    ),
    [from, mid, to] = calls;
  return {
    plan: () =>
      OWN.planOf(
        { legs: [{ ...of, from, to, intermediate: [mid] }] },
        0,
        { ...of, calls, liveInfo: { state: LiveState.PREDICTED } } as unknown as Trip,
        40,
      ),
    seen: {
      ...{ tripId: id, serviceDate: DAY, line, headsign: '', from: C(STOPS[0]), to: C(STOPS[1]), live: 1 },
      ...{ dep: go, arr: go + 100, nextSeq: 1, way: way(encodePath([STOPS[0], STOPS[1]], 5)) },
    },
  };
}
/** So many seconds of fixes: they stand, and go off after forty with up to `most` m/s, some metres beside the line. */
async function goes(most: number, seconds = 80, beside = 0) {
  let metres = 0;
  for (let t = 0; t < seconds; t++, ms += 1000) {
    const speed = Math.min(most, Math.max(0, t - 40)),
      at = east(ZERO, (metres += speed));
    // (an answer of the engine now and then)
    if (t % 10 === 0) {
      live.vehStop();
      live.vehUpdate();
      await settle(4);
    }
    hears({ ll: [at[0], at[1] + beside / 111_320], acc: 6, t: Date.now(), speed, course: 90 });
  }
}
const loads = () => asked.filter((m) => m.type === 'railAll').length;
async function trip(id: string, mode: Mode, isFollowed = true) {
  OWN.reset();
  ms += 600_000;
  const r = ride(id, mode);
  answer = [r.seen];
  OWN.follow(isFollowed ? r.plan() : null);
  await goes(10);
  return OWN.status?.id ?? null;
}

if (OFF) {
  group('Their own vehicle is switched off');
  await testAsync('in a train nothing is asked for', async () => {
    eq([ownOn, await trip('train', Mode.RAIL), loads()], [false, null, 0]);
    assert(answer.length === 1 && !asked.some((m) => m.type === 'ownRail'));
  });
} else {
  group('For whom the tracks are loaded');
  await testAsync(
    'one page: in a car, a bus, and a train with data saver or without a network; then in the train',
    async () => {
      // In a car beside the railway: the train there stands at its stop all the while.
      OWN.reset();
      const late = ride('beside', Mode.RAIL).seen;
      answer = [{ ...late, dep: late.dep + 600, arr: late.arr + 600 }];
      await goes(22, 110, 12);
      eq([OWN.status?.id ?? null, OWN.status?.isGoing, loads()], [null, true, 0], 'a car');
      eq([await trip('bus', Mode.BUS), loads()], [`bus|${DAY}`, 0], 'a bus');
      net.saveData = true;
      eq([await trip('saver', Mode.RAIL), loads()], [`saver|${DAY}`, 0], 'data saver');
      [net.saveData, phone.onLine] = [false, false];
      eq([await trip('dark', Mode.RAIL), loads()], [`dark|${DAY}`, 0], 'no network');
      phone.onLine = true;
      eq([await trip('train', Mode.RAIL), loads()], [`train|${DAY}`, 1], 'once');
      eq(asked.find((m) => m.type === 'railAll')!.dirUrl, 'http://x/rails-1/', 'an address that says nothing of them');
    },
  );
  test('with their own vehicle switched off (`?own=0`): never', () => {
    const { status, stdout } = spawnSync(process.execPath, [...process.execArgv, process.argv[1]], {
      env: { ...process.env, OWN_OFF: '1', TEST_PART: '1/1' },
      encoding: 'utf8',
    });
    assert(status === 0, stdout);
  });
}
// (else the page goes on asking the engine)
live.vehStop();
finish('own rails');
