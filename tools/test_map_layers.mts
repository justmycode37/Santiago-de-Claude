// 3D map layer tests: bridge-layer WebGL mesh lifecycle, bridge-heights retry timers,
// and buildings.ts 3D worker retry, off/on, hidden-page, and decoder backoff behavior.
//
//   node --experimental-test-module-mocks tools/test_map_layers.mts
import { mock } from 'node:test';
import { APP_URL, assert, eq, fakeModule, fakePkg, finish, group, loadMod, nothing, testAsync } from './test-util.mts';

type B = { cls: string; pts: [number, number][]; box: [number, number, number, number] };
const HB = { lng: 8.5403, lat: 47.3779 };
const handlers = new Map<string, ((e?: unknown) => void)[]>();
let bridgeLayer: {
  onAdd(m: unknown, g: unknown): void;
  prerender(g: unknown): void;
  render(g: unknown, a: unknown): void;
} | null = null;

const map = {
  terrain: {},
  getPitch: () => 60,
  getZoom: () => 16.5,
  getBearing: () => 0,
  getCenter: () => HB,
  getCenterElevation: () => 410,
  getVerticalFieldOfView: () => 36.87,
  getCanvas: () => ({ clientWidth: 390, clientHeight: 844 }),
  getPixelRatio: () => 2,
  isMoving: () => false,
  queryTerrainElevation: () => 410,
  project: () => ({ x: 195, y: 422 }),
  getBounds: () => ({ getWest: () => 8, getSouth: () => 47, getEast: () => 9, getNorth: () => 48 }),
  on: (type: string, f: (e?: unknown) => void) => {
    handlers.set(type, [...(handlers.get(type) ?? []), f]);
  },
  getLayer: () => undefined,
  getLayersOrder: () => [],
  getSource: () => ({}),
  addLayer: (l: typeof bridgeLayer) => { bridgeLayer = l; },
  triggerRepaint: nothing,
};

let found: B[] = [];
const ready = new Set<B>();
const made = new Map<B, object>();
const prefs = { buildings3d: true };
let settingChanged: (patch: object) => void = nothing;

fakePkg('maplibre-gl', {
  MercatorCoordinate: {
    fromLngLat: () => ({ x: 0, y: 0, z: 0, meterInMercatorCoordinateUnits: () => 1 }),
  },
});
fakeModule('map.ts', { map, CHECK_STYLES: false });
fakeModule('terrain.ts', {
  drawnLand: () => null,
  drawnLandVersion: () => 0,
  overDraped: () => undefined,
  ramp: (v: number, a: number, b: number) => Math.min(1, Math.max(0, (v - a) / (b - a))),
});
fakeModule('xray-layer.ts', { LAYER: 'xray' });
fakeModule('journey-map.ts', { ROUTE_FC: { features: [] } });
fakeModule('follow-cam.ts', { followCamOn: () => false });
fakeModule('tracking.ts', { tripHere: () => null });
fakeModule('../theme.ts', { currentTheme: () => 'light' });
fakeModule('../settings.ts', {
  SETTINGS: {
    prefs: () => prefs,
    onChange: (f: (patch: object) => void) => { settingChanged = f; },
  },
});
fakeModule('bridge-3d.ts', {
  anyBridges: () => true,
  BRIDGE_CLASSES: ['rail'],
  collected: () => found,
  startBridges: nothing,
  meshOf: (_v: unknown, b: B) => {
    if (!made.has(b) && ready.has(b)) {
      made.set(b, { origin: b.pts[0], data: new Float32Array(4), tris: 3, lines: 0 });
    }
    return made.get(b);
  },
});
fakeModule('vehicle-3d.ts', {
  BRIDGE_ZOOM: 14, drawBridgesWith: nothing, view3D: () => ({}), setBridges: nothing,
});
const buildingsMock = fakeModule('buildings.ts', {
  LAYER: 'buildings',
  LIT: '',
  LOOKS: { light: { wall: [1, 1, 1], roof: [1, 1, 1] } },
  RISE_MS: 450,
  ease: (x: number) => x,
  eye: () => ({ east: 0, north: 0, up: 0 }),
  mul: nothing,
  program: () => ({ p: {}, u: {} }),
  risen: () => 1,
});

const flush = async () => {
  for (let i = 0; i < 20; i++) await new Promise<void>((r) => setImmediate(r));
};
const wait = async (ms: number) => {
  for (let left = ms; left > 0; left -= 100) {
    mock.timers.tick(Math.min(100, left));
    await flush();
  }
};

// ─── Bridge WebGL layer ─────────────────────────────────────────────────────
group('3D map layers: bridge-layer, bridge-heights & buildings');
await testAsync('bridge-layer keeps old meshes during rebuilds without GPU leaks or double draws', async () => {
  let nextVao = 0;
  let drawn: number[] = [];
  let bound = -1;
  const alive = new Set<number>();
  const gl = new Proxy({
    isContextLost: () => false,
    createVertexArray: () => {
      const v = ++nextVao;
      alive.add(v);
      return v;
    },
    deleteVertexArray: (v: number) => { alive.delete(v); },
    bindVertexArray: (v: number | null) => { bound = v ?? -1; },
    drawArrays: (mode: string) => { if (mode === 'TRIANGLES') drawn.push(bound); },
    TRIANGLES: 'TRIANGLES',
    LINES: 'LINES',
  } as Record<string | symbol, unknown>, { get: (t, k) => (k in t ? t[k] : nothing) });

  const L = await loadMod('bridge-layer.ts');
  L.startBridgeLayer();
  bridgeLayer!.onAdd(map, gl);
  const frame = () => {
    drawn = [];
    bridgeLayer!.prerender(gl);
    bridgeLayer!.render(gl, { defaultProjectionData: { mainMatrix: new Float64Array(16) } });
    return drawn;
  };
  const bridge = (x: number): B => ({
    cls: 'rail', pts: [[x, 47.5], [x + 0.001, 47.5]], box: [x, 47.5, x + 0.001, 47.5],
  });
  const span = (x0: number, x1: number): B => ({
    cls: 'rail', pts: [[x0, 47.5], [x1, 47.5]], box: [x0, 47.5, x1, 47.5],
  });
  const setFound = (items: B[], readyIdx: number[]) => {
    found = items;
    for (const i of readyIdx) ready.add(items[i]);
  };

  setFound([bridge(8.1), bridge(8.2)], [0, 1]);
  const first = frame();
  eq(first.length, 2);

  setFound([bridge(8.1), bridge(8.2), bridge(8.3)], [1, 2]);
  const second = frame();
  assert(
    second.length === 3 && second.includes(first[0]) && second.includes(first[1])
      && second.some((v) => !first.includes(v)),
    'old + new c',
  );

  for (let i = 0; i < 20; i++) {
    setFound([bridge(8.1), bridge(8.2), bridge(8.3)], [1, 2]);
    frame();
  }
  assert(frame().length === 3 && alive.size <= 6, 'bounded GPU VAOs');
  for (const b of found) ready.add(b);
  assert(frame().length === 3 && alive.size === 3, 'old released');

  setFound([span(8.4, 8.401)], [0]);
  frame();
  setFound([span(8.4, 8.402), bridge(8.6)], [0]);
  frame();
  setFound([span(8.4, 8.402), bridge(8.6)], [0]);
  assert(frame().length === 1 && alive.size === 2, 'grown bridge drawn once');

  setFound([span(8.7, 8.701), bridge(8.6)], [0]);
  frame();
  setFound([span(8.7, 8.702), bridge(8.6)], [0]);
  frame();
  setFound([span(8.7, 8.701), bridge(8.6)], [0]);
  eq(frame().length, 1);
});

// ─── Bridge heights retry timers ────────────────────────────────────────────
await testAsync('bridge-heights retries failed tiles on schedule even when map is still', async () => {
  const A = 'bridges/12-2145-1434.json';
  const B = 'bridges/12-2146-1434.json';
  const C = 'bridges/12-2147-1434.json';
  const asked = new Map<string, number>();
  let failB: (() => void) | null = null;
  const g = globalThis as Record<string, unknown>;
  g.window = globalThis;
  g.fetch = (url: string) => {
    const n = (asked.get(url) ?? 0) + 1;
    asked.set(url, n);
    const ok = (body: object) => Promise.resolve({ ok: true, status: 200, json: async () => body });
    if (url === 'bridges/index.json') return ok({ tiles: ['2145-1434', '2146-1434', '2147-1434'] });
    if (url === C) return Promise.reject(new Error('offline'));
    if (url === A) return n === 1 ? Promise.reject(new Error('offline')) : ok({ bridges: [] });
    return new Promise((_, reject) => { failB = () => reject(new Error('offline')); });
  };
  mock.timers.enable({ apis: ['setTimeout', 'Date'], now: Date.parse('2026-12-15T10:00:00Z') });
  try {
    const H = await loadMod('bridge-heights.ts');
    const br = { cls: 'road', pts: [[8.55, 47.37], [8.551, 47.37]], along: [0, 75] };
    H.realHeights([br], [[8.54, 47.369, 8.62, 47.371]]);
    await flush();
    assert(asked.get(A) === 1 && asked.get(B) === 1, 'initial fetches');

    await wait(5000);
    failB!();
    await flush();
    await wait(26000);
    assert(asked.get(A) === 2 && asked.get(B) === 1, 'A retried before B');

    await wait(30000);
    eq(asked.get(B), 2);
    failB!();
    await flush();
    await wait(20000);

    const wide = [[8.54, 47.369, 8.75, 47.371]];
    const aOnly = [[8.54, 47.369, 8.545, 47.371]];
    H.realHeights([br], wide);
    await flush();
    eq(asked.get(C), 1);

    H.realHeights([br], aOnly);
    await wait(10500);
    H.realHeights([br], wide);
    await flush();
    await wait(31000);
    eq(asked.get(C), 2);
  } finally {
    mock.timers.reset();
  }
});

// ─── Buildings 3D worker & retry lifecycle ──────────────────────────────────
buildingsMock.restore();
await testAsync('buildings.ts retries failed cells, stops worker when off, pauses when hidden & backs off decoder', async () => {
  const listeners = new Map<string, (() => void)[]>();
  const doc = {
    baseURI: 'http://localhost/',
    hidden: false,
    addEventListener: (type: string, f: () => void) => {
      listeners.set(type, [...(listeners.get(type) ?? []), f]);
    },
  };
  const g = globalThis as Record<string, unknown>;
  Object.assign(g, {
    window: globalThis,
    document: doc,
    __BUILDINGS_WORKER__: 'buildings-worker.js',
    __DRACO_JS__: 'draco.js',
    __DRACO_WASM__: 'draco.wasm',
    __STATION_BUILDINGS__: 'station-buildings.bin',
  });
  const SB3 = {
    root: {
      boundingVolume: {
        region: [0.1124855278350822, 0.7996693598163742, 0.1688218613180878, 0.8342953819889662, 186.5, 3705.0],
      },
    },
  };
  g.fetch = async (url: string) => ({
    ok: true,
    status: 200,
    json: async () => (
      /v1\/tileset\.json$/.test(url)
        ? { root: { children: [{ content: { uri: '20261116/sb3_0/tileset.json' } }] } }
        : SB3
    ),
    arrayBuffer: async () => new Float64Array([0x213EE396847F]).buffer,
  });

  interface Ask { type: string; id: number; url?: string }
  const workers: FakeWorker[] = [];
  class FakeWorker {
    asked: Ask[] = [];
    answered = new Set<number>();
    terminated = false;
    onmessage: ((e: { data: unknown }) => void) | null = null;
    onerror: unknown = null;
    constructor() { workers.push(this); }
    postMessage(a: Ask) { this.asked.push(a); }
    terminate() { this.terminated = true; }
    open(type = 'buildings') { return this.asked.filter((a) => a.type === type && !this.answered.has(a.id)); }
    answer(a: Ask, data: object) {
      this.answered.add(a.id);
      this.onmessage!({ data: { id: a.id, ...data } });
    }
  }
  g.Worker = FakeWorker;
  handlers.clear();
  map.getSource = () => undefined as unknown as object;

  mock.timers.enable({ apis: ['setTimeout', 'Date'], now: Date.parse('2026-12-10T10:00:00Z') });
  try {
    const B = await import(new URL('buildings.ts?real', APP_URL).href);
    const toggle3d = async (on: boolean) => {
      prefs.buildings3d = on;
      settingChanged({ buildings3d: on });
      await flush();
    };
    const setHidden = async (hidden: boolean) => {
      doc.hidden = hidden;
      for (const f of listeners.get('visibilitychange') ?? []) f();
      await flush();
    };
    B.stats.ride = true;
    B.start();
    await flush();
    const w = workers.at(-1)!;
    const drain = async (keep: Set<string> = new Set(), wk = workers.at(-1)!) => {
      for (
        let open = wk.open().filter((a) => !keep.has(a.url!));
        open.length;
        open = wk.open().filter((a) => !keep.has(a.url!))
      ) {
        for (const a of open) wk.answer(a, { tile: null, bytes: 0 });
        await wait(100);
      }
    };
    const askedFor = (url: string) => workers.at(-1)!.asked.filter((a) => a.url === url).length;

    assert(workers.length === 1 && w.open('buildings-decoder').length === 1, 'decoder first');
    w.answer(w.open('buildings-decoder')[0], { tile: null, bytes: 0 });
    await flush();
    const first = w.open();
    eq(first.length, 4);
    const [a, b] = first;
    w.answer(a, { error: 'a: 502' });
    await drain(new Set([b.url!]));
    await wait(1500);
    w.answer(b, { error: 'b: 502' });
    await drain();
    assert(askedFor(a.url!) === 1 && askedFor(b.url!) === 1, 'both failed');

    await wait(18700);
    eq(askedFor(a.url!), 2);
    w.answer(w.open()[0], { tile: null, bytes: 0 });
    await flush();
    eq(askedFor(b.url!), 1);
    await wait(1500);
    eq(askedFor(b.url!), 2);
    await drain();

    // switched off
    map.getCenter = () => ({ lng: 8.5486, lat: 47.3664 });
    handlers.get('moveend')![0]();
    await wait(400);
    w.answer(w.open()[0], { error: 'c: 502' });
    await flush();
    await toggle3d(false);
    assert(w.terminated && B.stats.worker() === false, 'stopped when off');
    const started = workers.length;
    await wait(90000);
    eq(workers.length, started);
    await toggle3d(true);
    const w2 = workers.at(-1)!;
    assert(workers.length === started + 1 && w2.open('buildings-decoder').length === 1, 'restarted');
    w2.answer(w2.open('buildings-decoder')[0], { error: 'offline', decoder: true });
    await flush();
    await toggle3d(false);
    await wait(90000);
    assert(workers.length === started + 1 && w2.terminated, 'decoder timer cancelled');

    // hidden page
    const nVis = workers.length;
    doc.hidden = true;
    prefs.buildings3d = true;
    settingChanged({ buildings3d: true });
    await wait(30000);
    assert(workers.length === nVis && workers.at(-1)!.terminated, 'hidden fetches nothing');
    await setHidden(false);
    const w3 = workers.at(-1)!;
    eq(workers.length, nVis + 1);
    w3.answer(w3.open('buildings-decoder')[0], { tile: null, bytes: 0 });
    await flush();
    const open3 = w3.open();
    eq(open3.length, 4);
    w3.answer(open3[0], { error: 'd: 502' });
    await drain();
    await setHidden(true);
    const bef3 = w3.asked.length;
    await wait(25000);
    eq(w3.asked.length, bef3);
    await setHidden(false);
    assert(w3.asked.some((x, i) => i >= bef3 && x.url === open3[0].url), 'retried on visible');

    // off/on during decoder backoff pause
    await toggle3d(false);
    await toggle3d(true);
    const w4 = workers.at(-1)!;
    w4.answer(w4.open('buildings-decoder')[0], { error: 'offline', decoder: true });
    await flush();
    await toggle3d(false);
    await toggle3d(true);
    const n4 = workers.length;
    eq(n4, workers.indexOf(w4) + 1);
    await wait(40200);
    assert(workers.length === n4 + 1 && workers.at(-1)!.open('buildings-decoder').length === 1, 'resumed after pause');
  } finally {
    mock.timers.reset();
  }
});

finish('map_layers');
