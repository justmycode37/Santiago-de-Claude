// How often the map's engine is told where the vehicles are while the camera stands still (apps/web/src/app/live-vehicles.ts): the page's frames, the
// map's own, and the shared fleet, on a clock of the test's own.
//   node --experimental-test-module-mocks apps/web/tests/test_vehicle_frames.mts
import { Mode, coord } from '../src/kante-api.ts';
import { assert, eq, fakeModule, fakePkg, finish, group, loadMod, noOwnVehicle } from './test-util.mts';
import { SRC_URL, nothing, settle, testAsync, withRules } from './test-util.mts';

withRules();
const T0 = Date.parse('2026-12-17T10:00:00Z'),
  BEAT = 1000 / 60;
let ms = 0,
  repaints = 0;
const frames = new Map<number, (t: number) => void>(),
  on = new Map<string, (() => void)[]>(),
  drawn: { rows?: { id: string; at: [number, number] }[] }[] = [];
let asked = 0;
const nextFrame = (fn: (t: number) => void) => (frames.set(++asked, fn), asked);
Date.now = () => T0 + ms;
performance.now = () => ms;
Object.assign(globalThis, {
  window: globalThis,
  addEventListener: nothing,
  matchMedia: () => ({ matches: false, addEventListener: nothing }),
  requestAnimationFrame: nextFrame,
  cancelAnimationFrame: (n: number) => frames.delete(n),
  document: {
    hidden: false,
    baseURI: 'http://x/',
    timeline: {
      get currentTime() {
        return ms;
      },
    },
    documentElement: { dataset: { page: 'map' } },
    addEventListener: nothing,
    querySelectorAll: () => [],
    getElementById: () => null,
    body: { classList: { contains: () => false } },
  },
});
/** As MapLibre: the next frame draws once, however often it was asked to. */
const map = {
  _frameRequest: null as number | null,
  triggerRepaint() {
    this._frameRequest ??= nextFrame(() => {
      this._frameRequest = null;
      repaints++;
      on.get('render')?.forEach((fn) => fn());
    });
  },
  on: (type: string, fn: () => void) => void on.set(type, [...(on.get(type) ?? []), fn]),
  getZoom: () => 16,
  getPitch: () => 0,
  isMoving: () => false,
  getCenter: () => ({ lat: 47, lng: 8, toArray: () => [8, 47] }),
  getBounds: () => ({
    getWest: () => 7.98,
    getSouth: () => 46.99,
    getEast: () => 8.02,
    getNorth: () => 47.01,
    toArray: () => [
      [7.98, 46.99],
      [8.02, 47.01],
    ],
  }),
  getCanvas: () => ({ clientWidth: 1200, clientHeight: 800 }),
  getCenterElevation: () => 0,
};
/** Two kilometres in `min` minutes, on its way for 40 s: a long-distance train leaves a little later than told. 0: it stands at its stop. */
const train = (tripId: string, lat: number, min: number) => ({
  tripId,
  serviceDate: '20261217',
  line: { name: 'IC 1', category: 'IC', mode: Mode.RAIL, operator: 'SBB' },
  headsign: 'Bern',
  from: coord([7.99, lat]),
  to: coord([min ? 8.016 : 7.99, lat]),
  dep: T0 / 1000 - (min ? 40 : -600),
  arr: T0 / 1000 + (min ? min * 60 - 40 : -30),
  nextSeq: 2,
  live: 1,
});
let answer = [train('goes', 47, 2), train('stands', 47.001, 0)];

fakePkg('maplibre-gl', {
  Popup: class {
    on = nothing;
    remove = nothing;
  },
});
fakeModule('map.ts', {
  engine: { update: (_channel: string, json: string) => void drawn.push(JSON.parse(json)), hit: () => null },
  map,
});
fakeModule('platforms.ts', {
  PLATFORMS: new Map(),
  addMapTap: nothing,
  platformDetail: {},
  platformPopup: { remove: nothing },
  platformsReady: Promise.resolve(),
  startPlatforms: nothing,
});
fakeModule('sheet.ts', { h: nothing, kBadge: nothing, kBtn: nothing, kSeen: nothing, nameSpan: nothing });
fakeModule('vehicle-3d.ts', {
  BRIDGE_ZOOM: 14,
  TILTED: 3,
  groundAt: () => 0,
  view3D: () => null,
  wayDown: () => null,
  wayHeight: () => 0,
});
fakeModule('map13-pace.ts', {
  is3dWanted: () => false,
  isCovered: () => false,
  when3dWanted: (fn: () => void) => fn(),
});
fakeModule('model-layer.ts', { landmarkDeck: () => null, start: nothing });
fakeModule('../shell/look.ts', { lookIs13: () => true });
fakeModule('../layers.ts', { LAYERS: new Proxy({}, { get: () => nothing }), popupLayer: nothing });
fakeModule('../toast.ts', { reloadAction: nothing, showToast: nothing });
fakeModule('settings.ts', { SETTINGS: { prefs: () => ({}) } }, SRC_URL);
fakeModule('../theme.ts', { currentTheme: () => 'light', onThemeChange: nothing });
fakeModule('../station3d.ts', { Station3D: { has: () => null }, stationRouter: () => null });
fakeModule('../lazy.ts', {
  LoadError: Error,
  load: (_from: string, fn: () => unknown) => fn(),
  reloadNote: () => null,
});
fakeModule(
  'engine.ts',
  { KANTE: { available: () => true, vehicles: async () => ({ t: Date.now() / 1000, vehicles: answer }) } },
  SRC_URL,
);
noOwnVehicle();

await (await loadMod('rules.ts', SRC_URL)).loadRules();
const live = await loadMod('live-vehicles.ts');
/** So many frames of the screen; how often the map was drawn in them, and where a train was in each of its pictures. */
function run(seconds: number, id = 'goes') {
  const [had, first] = [repaints, drawn.length];
  for (const end = ms + seconds * 1000; ms < end; ms += BEAT) {
    const due = [...frames.values()];
    frames.clear();
    due.forEach((fn) => fn(ms));
  }
  const pictures = drawn.slice(first);
  return {
    repaints: (repaints - had) / seconds,
    places: new Set(pictures.map((p) => p.rows?.find((r) => r.id.startsWith(id))?.at.join())).size / seconds,
  };
}
async function told() {
  live.vehStop();
  live.vehUpdate();
  await settle(6);
}

group('Vehicles while the camera stands still');
await testAsync(
  'a train that drives is told as often as it moves by half a point, and the map is asked for nothing',
  async () => {
    live.start();
    await settle(6);
    await told();
    run(1);
    const got = run(5);
    assert(got.places >= 15 && got.repaints === 0, JSON.stringify(got));
  },
);
live.vehStop();
finish('vehicle_frames');
