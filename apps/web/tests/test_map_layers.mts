// 3D map layer tests: bridge-layer WebGL mesh lifecycle & height retry timers,
//   node --experimental-test-module-mocks apps/web/tests/test_map_layers.mts
import { loadRules } from '../src/rules.ts';
import { mock } from 'node:test';
import { tileLat, tileLng } from '../src/geo.ts';
import {
  APP_URL,
  assert,
  eq,
  fakeModule,
  fakePkg,
  finish,
  group,
  loadMod,
  nothing,
  testAsync,
  withRules,
} from './test-util.mts';

withRules();
await loadRules();

type Span = [number, number, number];
const handlers = new Map<string, ((e?: unknown) => void)[]>();
let bridgeLayer: {
  onAdd(m: unknown, g: unknown): void;
  prerender(g: unknown): void;
  render(g: unknown, a: unknown): void;
} | null = null;
let curSpans: Span[] = [],
  tileVer = 0,
  settingChanged: (patch: object) => void = nothing;
const TX = 8581,
  TY = 5742,
  TZ = 14,
  TILE_W = tileLng(TX, TZ),
  TILE_S = tileLat(TY + 1, TZ),
  TILE_E = tileLng(TX + 1, TZ),
  TILE_N = tileLat(TY, TZ);
const pt = (fx: number, fy = 0.5): [number, number] => [
  TILE_W + (TILE_E - TILE_W) * fx,
  TILE_S + (TILE_N - TILE_S) * fy,
];
const makeTile = () => ({
  tileID: { canonical: { x: TX, y: TY, z: TZ, key: `t${++tileVer}` } },
  querySourceFeatures: (out: unknown[]) =>
    curSpans.forEach(([a, b, y]) =>
      out.push({
        geometry: { type: 'LineString', coordinates: [pt(a, y), pt(b, y)] },
        properties: { brunnel: 'bridge', class: 'rail' },
      }),
    ),
});
let curTile = makeTile();
const prefs = { buildings3d: true };
const map = {
  terrain: {},
  getPitch: () => 60,
  getZoom: () => 16.5,
  getBearing: () => 0,
  getCenter: () => ({ lng: 8.5403, lat: 47.3779 }),
  getCenterElevation: () => 410,
  getVerticalFieldOfView: () => 36.87,
  getCanvas: () => ({ clientWidth: 390, clientHeight: 844 }),
  getPixelRatio: () => 2,
  isMoving: () => false,
  queryTerrainElevation: () => 410,
  project: () => ({ x: 195, y: 422 }),
  getBounds: () => ({ getWest: () => 8, getSouth: () => 47, getEast: () => 9, getNorth: () => 48 }),
  on: (type: string, f: (e?: unknown) => void) => void handlers.set(type, [...(handlers.get(type) ?? []), f]),
  getLayer: () => undefined,
  getLayersOrder: () => [],
  getSource: () => ({}),
  addLayer: (l: typeof bridgeLayer) => {
    bridgeLayer = l;
  },
  triggerRepaint: nothing,
  style: {
    _loaded: true,
    projection: { worldCoordinateHelper: {} },
    tileManagers: { src: { getRenderableIds: () => ['id'], getTileByID: () => curTile } },
  },
};

fakePkg('maplibre-gl', {
  MercatorCoordinate: { fromLngLat: () => ({ x: 0, y: 0, z: 0, meterInMercatorCoordinateUnits: () => 1 }) },
});
fakeModule('map.ts', { map, engine: { update: nothing }, CHECK_STYLES: false, transportSource: () => 'src' });
fakeModule('terrain.ts', {
  drawnLand: () => null,
  drawnLandVersion: () => 0,
  overDraped: () => undefined,
  orderButModels: () => [],
  ramp: (v: number, a: number, b: number) => Math.min(1, Math.max(0, (v - a) / (b - a))),
});
fakeModule('xray.ts', { LAYER: 'xray' });
const ROUTE = { paths: [] as LngLat[][] };
fakeModule('journey-map.ts', { transitView: false, ROUTE });
fakeModule('follow-cam.ts', { followCamOn: () => false });
fakeModule('tracking.ts', { tripHere: () => null });
fakeModule('../theme.ts', { currentTheme: () => 'light' });
fakeModule('../settings.ts', {
  SETTINGS: {
    prefs: () => prefs,
    onChange: (f: (patch: object) => void) => {
      settingChanged = f;
    },
  },
});
fakeModule('vehicle-3d.ts', {
  BRIDGE_ZOOM: 14,
  TILTED: 3,
  deckOf: () => () => 420,
  groundAt: () => 410,
  terrainGen: () => 0,
  drawBridgesWith: nothing,
  view3D: () => ({}),
  setBridges: nothing,
});
fakeModule('scenery.ts', { LAYER: 'buildings' });
fakeModule('gl-layer.ts', {
  LIT: '',
  lookNow: () => ({ wall: [1, 1, 1], roof: [1, 1, 1] }),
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

group('3D map layers: bridge-layer');
await testAsync('bridge-layer keeps old meshes during rebuilds without GPU leaks or double draws', async () => {
  let nextVao = 0,
    drawn: number[] = [],
    bound = -1,
    now = 1000,
    builtInFrame = 0,
    budget = Infinity;
  const alive = new Set<number>(),
    origNow = performance.now.bind(performance);
  Object.assign(globalThis, {
    window: globalThis,
    fetch: () => Promise.resolve({ ok: true, status: 200, json: async () => ({ tiles: [] }) }),
  });
  performance.now = () => now;
  const gl = new Proxy(
    {
      isContextLost: () => false,
      createVertexArray: () => (alive.add(++nextVao), nextVao),
      deleteVertexArray: (v: number) => void alive.delete(v),
      bindVertexArray: (v: number | null) => {
        bound = v ?? -1;
      },
      bufferData: () => {
        if (++builtInFrame >= budget) now += 10;
      },
      drawArrays: (mode: string) => {
        if (mode === 'TRIANGLES') drawn.push(bound);
      },
      TRIANGLES: 'TRIANGLES',
      LINES: 'LINES',
    } as Record<string | symbol, unknown>,
    { get: (t, k) => (k in t ? t[k] : nothing) },
  );
  try {
    (await loadMod('bridge-layer.ts')).startBridgeLayer();
    bridgeLayer!.onAdd(map, gl);
    const frame = (maxBuild = Infinity) => {
      [drawn, builtInFrame, budget] = [[], 0, maxBuild];
      bridgeLayer!.prerender(gl);
      bridgeLayer!.render(gl, { defaultProjectionData: { mainMatrix: new Float64Array(16) } });
      return drawn;
    };
    const span = (a: number, b = a + 0.04, y = 0.5): Span => [a, b, y];
    const setFound = (items: Span[]) => {
      [curSpans, curTile] = [items, makeTile()];
      handlers.get('idle')![0]();
    };
    setFound([span(0.1), span(0.2)]);
    const first = frame();
    eq(first.length, 2);
    setFound([span(0.3), span(0.2), span(0.1)]);
    const second = frame(2);
    assert(
      second.length === 3 &&
        second.includes(first[0]) &&
        second.includes(first[1]) &&
        second.some((v) => !first.includes(v)),
      'old + new c',
    );
    for (let i = 0; i < 20; i++) {
      setFound([span(0.3), span(0.2), span(0.1)]);
      frame(2);
    }
    assert(
      frame(2).length === 3 && alive.size <= 6 && frame().length === 3 && alive.size === 3,
      'bounded VAOs & released',
    );
    for (const items of [[span(0.4, 0.44)], [span(0.4, 0.48), span(0.6)], [span(0.4, 0.48), span(0.6)]]) {
      setFound(items);
      frame(1);
    }
    assert(frame(1).length === 1 && alive.size === 2, 'grown bridge drawn once');
    for (const x1 of [0.74, 0.78, 0.74]) {
      setFound([span(0.7, x1), span(0.6)]);
      frame(1);
    }
    eq(frame(1).length, 1);
  } finally {
    performance.now = origNow;
  }
});

await testAsync('bridge-layer realHeights retries failed tiles on schedule even when map is still', async () => {
  const [A, B, C] = ['2145-1434', '2146-1434', '2147-1434'].map((t) => `bridges/12-${t}.json`),
    asked = new Map<string, number>();
  let failB: (() => void) | null = null;
  Object.assign(globalThis, {
    window: globalThis,
    fetch: (url: string) => {
      const n = (asked.get(url) ?? 0) + 1;
      asked.set(url, n);
      const ok = (body: object) => Promise.resolve({ ok: true, status: 200, json: async () => body });
      if (url === 'bridges/index.json') return ok({ tiles: ['2145-1434', '2146-1434', '2147-1434'] });
      if (url === C || (url === A && n === 1)) return Promise.reject(new Error('offline'));
      if (url === A) return ok({ bridges: [] });
      return new Promise((_, reject) => {
        failB = () => reject(new Error('offline'));
      });
    },
  });
  mock.timers.enable({ apis: ['setTimeout', 'Date'], now: Date.parse('2026-12-15T10:00:00Z') });
  try {
    const H = await import(new URL('bridge-layer.ts?heights', APP_URL).href);
    const br = {
      cls: 'road',
      pts: [
        [8.55, 47.37],
        [8.551, 47.37],
      ],
      along: [0, 75],
    };
    const wide = [[8.54, 47.369, 8.75, 47.371]],
      aOnly = [[8.54, 47.369, 8.545, 47.371]];
    H.realHeights([br], [[8.54, 47.369, 8.62, 47.371]]);
    await flush();
    eq([asked.get(A), asked.get(B)], [1, 1]);
    await wait(5000);
    failB!();
    await flush();
    await wait(26000);
    eq([asked.get(A), asked.get(B)], [2, 1]);
    await wait(30000);
    eq(asked.get(B), 2);
    failB!();
    await flush();
    await wait(20000);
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


finish('map_layers');
