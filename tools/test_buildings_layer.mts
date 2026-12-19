// Tests for the buildings in 3D's fetching (src/app/buildings.ts): the cells that failed tried again when each may be,
// even with the map still; the setting switched off keeps the worker stopped, whatever timer was waiting; and nothing
// fetched while the page is hidden. The module is imported as it is, with the map, the worker and the parts of the
// page it imports stubbed, and the clock faked (node:test's mock.timers). Offline; exit code 1 on any failure.
//
//   node --experimental-test-module-mocks tools/test_buildings_layer.mts
import { mock } from 'node:test';

let passed = 0, failed = 0;
const check = (ok: boolean, what: string) => { if (ok) passed++; else failed++; console.log(`  ${ok ? 'ok  ' : 'FAIL'}  ${what}`); };

// ---- the page round the module, stubbed ----
const APP = new URL('../src/app/', import.meta.url);
const [major, minor] = process.versions.node.split('.').map(Number);
const hasExports = major > 25 || (major === 25 && minor >= 9) || (major === 24 && minor >= 15);
const shape = (exports: Record<string, unknown>) => (hasExports ? { exports } : { namedExports: exports }) as Parameters<typeof mock.module>[1];
const fake = (file: string, exports: Record<string, unknown>) => mock.module(new URL(file, APP).href, shape(exports));
const nothing = () => {};

const HB = { lng: 8.5403, lat: 47.3779 };
const handlers = new Map<string, ((e?: unknown) => void)[]>();
const map = {
  terrain: {}, getPitch: () => 60, getZoom: () => 16.5, getBearing: () => 0, getCenter: () => HB, getCenterElevation: () => 410,
  getVerticalFieldOfView: () => 36.87, getCanvas: () => ({ clientWidth: 390, clientHeight: 844 }), getPixelRatio: () => 2,
  isMoving: () => false, queryTerrainElevation: () => 410, project: () => ({ x: 195, y: 422 }),
  on: (type: string, f: (e?: unknown) => void) => { handlers.set(type, [...handlers.get(type) ?? [], f]); },
  getLayer: () => undefined, getSource: () => undefined, triggerRepaint: nothing,
};
mock.module('maplibre-gl', shape({ MercatorCoordinate: { fromLngLat: () => ({ x: 0, y: 0, z: 0, meterInMercatorCoordinateUnits: () => 1 }) } }));
fake('map.ts', { map, CHECK_STYLES: false });
fake('terrain.ts', { drawnLand: () => null, drawnLandVersion: () => 0, overDraped: () => undefined, ramp: (v: number, a: number, b: number) => Math.min(1, Math.max(0, (v - a) / (b - a))) });
fake('xray-layer.ts', { LAYER: 'xray' });
fake('journey-map.ts', { transitView: false, ROUTE_FC: { features: [] } });
fake('follow-cam.ts', { followCamOn: () => false });
fake('tracking.ts', { tripHere: () => null });
fake('../theme.ts', { currentTheme: () => 'light' });
const prefs = { buildings3d: true };
let settingChanged: (patch: object) => void = nothing;
fake('../settings.ts', { SETTINGS: { prefs: () => prefs, onChange: (f: (patch: object) => void) => { settingChanged = f; } } });

// the page: a document that may be hidden, the build's files, and swisstopo's tilesets
const listeners = new Map<string, (() => void)[]>();
const doc = { baseURI: 'http://localhost/', hidden: false, addEventListener: (type: string, f: () => void) => { listeners.set(type, [...listeners.get(type) ?? [], f]); } };
const g = globalThis as Record<string, unknown>;
g.window = globalThis;
g.document = doc;
g.__BUILDINGS_WORKER__ = 'buildings-worker.js'; g.__DRACO_JS__ = 'draco.js'; g.__DRACO_WASM__ = 'draco.wasm';
g.__STATION_BUILDINGS__ = 'station-buildings.bin';
const SB3 = { root: { boundingVolume: { region: [0.1124855278350822, 0.7996693598163742, 0.1688218613180878, 0.8342953819889662, 186.5, 3705.0] } } };
g.fetch = async (url: string) => {
  const body = /v1\/tileset\.json$/.test(url) ? { root: { children: [{ content: { uri: '20261116/sb3_0/tileset.json' } }] } } : SB3;
  return { ok: true, status: 200, json: async () => body, arrayBuffer: async () => new Float64Array([0x213EE396847F]).buffer };
};

/** The workers started, and what each was asked. */
interface Ask { type: string; id: number; url?: string }
class FakeWorker {
  asked: Ask[] = [];
  answered = new Set<number>();
  terminated = false;
  onmessage: ((e: { data: unknown }) => void) | null = null;
  onerror: unknown = null;
  constructor() { workers.push(this); }
  postMessage(a: Ask) { this.asked.push(a); }
  terminate() { this.terminated = true; }
  /** The asks not answered yet (cells, or the decoder). */
  open(type = 'buildings') { return this.asked.filter((a) => a.type === type && !this.answered.has(a.id)); }
  answer(a: Ask, data: object) { this.answered.add(a.id); this.onmessage!({ data: { id: a.id, ...data } }); }
}
const workers: FakeWorker[] = [];
g.Worker = FakeWorker;

mock.timers.enable({ apis: ['setTimeout', 'Date'], now: Date.parse('2026-12-10T10:00:00Z') });
const flush = async () => { for (let i = 0; i < 20; i++) await new Promise<void>((r) => setImmediate(r)); };
/** The clock moved on by `ms`, the timers due fired, and what they started settled. */
const wait = async (ms: number) => { for (let left = ms; left > 0; left -= 100) { mock.timers.tick(Math.min(100, left)); await flush(); } };

// (by its address: the type checks of tools/ go without the DOM's types, which the module and what it imports need)
const B = await import(new URL('buildings.ts', APP).href) as { start(): void; stats: { ride: boolean | null; worker(): boolean } };
B.stats.ride = true; // (only the 12 cells round the middle of the map: fewer to answer)
B.start();
await flush();
const w = workers.at(-1)!;
/** Every cell asked for answered as empty, but those in `keep`, until none is left (each answer asks for the next). */
const drain = async (keep: Set<string> = new Set(), w = workers.at(-1)!) => {
  for (let open = w.open().filter((a) => !keep.has(a.url!)); open.length; open = w.open().filter((a) => !keep.has(a.url!))) {
    for (const a of open) w.answer(a, { tile: null, bytes: 0 });
    await wait(100);
  }
};
const askedFor = (url: string) => workers.at(-1)!.asked.filter((a) => a.url === url).length;

console.log('Cells that failed, tried again with the map still');
{
  check(workers.length === 1 && w.open('buildings-decoder').length === 1, 'the decoder is loaded first');
  w.answer(w.open('buildings-decoder')[0], { tile: null, bytes: 0 });
  await flush();
  const first = w.open();
  check(first.length === 4, `then four cells at a time (${first.length})`);
  // the first fails; the second is still on its way 1.5 s later, and fails then; the others are empty
  const [a, b] = first;
  w.answer(a, { error: 'a: 502' });
  await drain(new Set([b.url!]));
  await wait(1500);
  w.answer(b, { error: 'b: 502' });
  await drain();
  check(askedFor(a.url!) === 1 && askedFor(b.url!) === 1, 'both failed, none asked again yet');
  await wait(20000 - 1500 + 200);
  check(askedFor(a.url!) === 2, '20 s after it failed, the first is asked for again');
  w.answer(w.open()[0], { tile: null, bytes: 0 });
  await flush();
  check(askedFor(b.url!) === 1, 'the second not yet');
  await wait(1500);
  check(askedFor(b.url!) === 2, '20 s after it failed, so is the second (it waited for the map to move)');
  await drain();
}

console.log('Switched off: the worker stays stopped');
{
  // a cell failing (its retry waiting), then the setting off
  map.getCenter = () => ({ lng: 8.5486, lat: 47.3664 }); // (another view, cells not known yet)
  handlers.get('moveend')![0]();
  await wait(400);
  const open = w.open();
  check(open.length > 0, `the new view's cells are asked for (${open.length})`);
  w.answer(open[0], { error: 'c: 502' });
  await flush();
  prefs.buildings3d = false;
  settingChanged({ buildings3d: false });
  await flush();
  check(w.terminated && B.stats.worker() === false, 'switched off: the worker is stopped');
  const started = workers.length;
  await wait(90000);
  check(workers.length === started, `no worker started again when the retry's time came (${workers.length - started} started)`);
  // on again: the decoder fails to load once (tried again 20 s later), and the setting goes off meanwhile
  prefs.buildings3d = true;
  settingChanged({ buildings3d: true });
  await flush();
  const w2 = workers.at(-1)!;
  check(workers.length === started + 1 && w2.open('buildings-decoder').length === 1, 'on again: a new worker, the decoder asked for');
  w2.answer(w2.open('buildings-decoder')[0], { error: 'offline', decoder: true });
  await flush();
  prefs.buildings3d = false;
  settingChanged({ buildings3d: false });
  await wait(90000);
  check(workers.length === started + 1 && w2.terminated, `none started when the decoder's time came (${workers.length - started - 1} started)`);
}

console.log('A hidden page fetches nothing');
{
  const n = workers.length;
  doc.hidden = true;
  prefs.buildings3d = true;
  settingChanged({ buildings3d: true });
  await wait(30000);
  check(n === workers.length && workers.at(-1)!.terminated, 'hidden: no worker started, nothing asked');
  doc.hidden = false;
  for (const f of listeners.get('visibilitychange') ?? []) f();
  await flush();
  const w3 = workers.at(-1)!;
  check(workers.length === n + 1 && w3.open('buildings-decoder').length === 1, 'shown again: the decoder asked for, then the cells');
  w3.answer(w3.open('buildings-decoder')[0], { tile: null, bytes: 0 });
  await flush();
  const open = w3.open();
  check(open.length === 4, `four cells asked for (${open.length})`);
  // one fails, the page is hidden: its time comes, and it is not asked for till the page shows
  w3.answer(open[0], { error: 'd: 502' });
  await drain();
  doc.hidden = true;
  for (const f of listeners.get('visibilitychange') ?? []) f();
  await flush();
  const before = w3.asked.length;
  await wait(25000);
  check(w3.asked.length === before, `hidden: nothing asked for (${w3.asked.length - before})`);
  doc.hidden = false;
  for (const f of listeners.get('visibilitychange') ?? []) f();
  await flush();
  check(w3.asked.some((a, i) => i >= before && a.url === open[0].url), 'shown: the failed cell asked for again');
}

console.log('Off and on in the pause after a decoder that did not load');
{
  prefs.buildings3d = false;
  settingChanged({ buildings3d: false });
  await flush();
  prefs.buildings3d = true;
  settingChanged({ buildings3d: true });
  await flush();
  const w4 = workers.at(-1)!;
  check(w4.open('buildings-decoder').length === 1, 'on: the decoder asked for');
  w4.answer(w4.open('buildings-decoder')[0], { error: 'offline', decoder: true });
  await flush();
  // off and on again at once: the timer armed with the failure went with the stopped worker
  prefs.buildings3d = false;
  settingChanged({ buildings3d: false });
  await flush();
  prefs.buildings3d = true;
  settingChanged({ buildings3d: true });
  await flush();
  const n = workers.length;
  check(n === workers.indexOf(w4) + 1, 'in the pause: no worker started yet');
  await wait(40200);
  const w5 = workers.at(-1)!;
  check(workers.length === n + 1 && w5.open('buildings-decoder').length === 1, 'the pause over: a new worker, the decoder asked for again (the map not moved)');
}

mock.timers.reset();
console.log(`\n${passed} passed, ${failed} failed`);
process.exit(failed ? 1 : 0);
