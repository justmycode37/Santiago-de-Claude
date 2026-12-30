// 3D map layer tests: bridge-layer WebGL mesh lifecycle & height retry timers,
// and buildings.ts 3D worker retry, off/on, hidden-page, decoder backoff and give-up behavior.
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
const ROUTE_FC = { features: [] as object[] },
  uncut = new WeakMap<object, object>();
fakeModule('journey-map.ts', { transitView: false, ROUTE_FC });
fakeModule('journey-steps.ts', { uncut });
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
const buildingsMock = fakeModule('buildings.ts', {
  LAYER: 'buildings',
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

group('3D map layers: bridge-layer & buildings');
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

buildingsMock.restore();
await testAsync(
  'buildings.ts retries failed cells, stops worker when off, pauses when hidden & backs off decoder',
  async () => {
    const listeners = new Map<string, (() => void)[]>(),
      workers: FakeWorker[] = [];
    let online: () => void = nothing;
    const doc = {
      baseURI: 'http://localhost/',
      hidden: false,
      addEventListener: (type: string, f: () => void) => void listeners.set(type, [...(listeners.get(type) ?? []), f]),
    };
    const SB3 = {
      root: {
        boundingVolume: {
          region: [0.1124855278350822, 0.7996693598163742, 0.1688218613180878, 0.8342953819889662, 186.5, 3705.0],
        },
      },
    };
    interface Ask {
      type: string;
      id: number;
      url?: string;
    }
    class FakeWorker {
      asked: Ask[] = [];
      answered = new Set<number>();
      terminated = false;
      onmessage: ((e: { data: unknown }) => void) | null = null;
      onerror: unknown = null;
      constructor() {
        workers.push(this);
      }
      postMessage = (a: Ask) => void this.asked.push(a);
      terminate = () => {
        this.terminated = true;
      };
      open = (type = 'buildings') => this.asked.filter((a) => a.type === type && !this.answered.has(a.id));
      answer = (a: Ask, data: object) => (this.answered.add(a.id), this.onmessage!({ data: { id: a.id, ...data } }));
    }
    Object.assign(globalThis, {
      window: globalThis,
      document: doc,
      Worker: FakeWorker,
      addEventListener: (type: string, f: () => void) => {
        if (type === 'online') online = f;
      },
      __BUILDINGS_WORKER__: 'buildings-worker.js',
      __DRACO_JS__: 'draco.js',
      __DRACO_WASM__: 'draco.wasm',
      __STATION_BUILDINGS__: 'station-buildings.bin',
      fetch: async (url: string) => ({
        ok: true,
        status: 200,
        arrayBuffer: async () => new Float64Array([0x213ee396847f]).buffer,
        json: async () =>
          /v1\/tileset\.json$/.test(url)
            ? { root: { children: [{ content: { uri: '20261116/sb3_0/tileset.json' } }] } }
            : SB3,
      }),
    });
    handlers.clear();
    map.getSource = () => undefined as unknown as object;
    mock.timers.enable({ apis: ['setTimeout', 'Date'], now: Date.parse('2026-12-10T10:00:00Z') });
    try {
      const B = await import(new URL('buildings.ts?real', APP_URL).href);
      // The route's mask is kept while you move along the same lines, and worked out again for any others
      const line = [pt(0), pt(0.5), pt(1)],
        walk = [pt(1), pt(1, 0.6)];
      const route = (l: object[], at: number, under = false) => {
        const [a, b] = [
          [...l.slice(0, 1), pt(at)],
          [pt(at), ...l.slice(1)],
        ];
        uncut.set(a, l).set(b, []);
        return (ROUTE_FC.features = [a, b, walk].map((coordinates, i) => ({
          geometry: { type: 'LineString', coordinates },
          properties: { kind: i < 2 ? 'ride' : 'walk', under: under && i < 2 },
        })));
      };
      const kept = (now: () => void, terrain = 0) => {
        const s = { features: route(line, 0.2) as unknown, lines: [line, walk], terrain };
        now();
        const k = B.routeKept(s);
        assert(!k || s.features === ROUTE_FC.features, 'mask of the features now');
        return k;
      };
      eq(
        [kept(nothing), kept(() => route(line, 0.3)), kept(() => route([...line], 0.3))],
        [true, true, true],
        'mask kept',
      );
      eq(
        [
          kept(() => route([line[0], pt(0.5, 0.7), line[2]], 0.3)),
          kept(() => route(line, 0.3, true)),
          kept(() => {
            ROUTE_FC.features = [];
          }),
          kept(() => route(line, 0.3), -1),
        ],
        [false, false, false, false],
        'mask due',
      );
      let looks = 0;
      map.queryTerrainElevation = () => (looks++, 410);
      const synced = (east: number, r: number, on = line) => (
        (looks = 0), route(on, 0.3), B.syncRoute([line[1][0] + east / 75400, line[1][1]], r), looks > 0
      );
      eq(
        [
          synced(0, 420),
          synced(130, 420),
          synced(125, 460),
          synced(125, 460),
          synced(300, 460),
          synced(300, 460, [...line].reverse()),
        ],
        [true, false, true, false, true, true],
        'worked out again when it would not reach 1.1 radii, or for other lines',
      );
      map.queryTerrainElevation = () => 410;
      ROUTE_FC.features = [];
      const toggle3d = (on: boolean) => ((prefs.buildings3d = on), settingChanged({ buildings3d: on }), flush());
      const setHidden = (hidden: boolean) => (
        (doc.hidden = hidden), (listeners.get('visibilitychange') ?? []).forEach((f) => f()), flush()
      );
      const drain = async (keep = new Set<string>(), wk = workers.at(-1)!) => {
        for (
          let open = wk.open().filter((a) => !keep.has(a.url!));
          open.length;
          open = wk.open().filter((a) => !keep.has(a.url!))
        ) {
          open.forEach((a) => wk.answer(a, { tile: null, bytes: 0 }));
          await wait(100);
        }
      };
      const askedFor = (url: string) => workers.at(-1)!.asked.filter((a) => a.url === url).length;
      const dec = (wk: FakeWorker, ok: boolean) => (
        wk.answer(wk.open('buildings-decoder')[0], ok ? { tile: null, bytes: 0 } : { error: 'offline', decoder: true }),
        flush()
      );

      B.stats.ride = true;
      B.start();
      await flush();
      const w = workers.at(-1)!;
      assert(workers.length === 1 && w.open('buildings-decoder').length === 1, 'decoder first');
      await dec(w, true);
      const first = w.open(),
        [a, b] = first;
      eq(first.length, 4);
      w.answer(a, { error: 'a: 502' });
      await drain(new Set([b.url!]));
      await wait(1500);
      w.answer(b, { error: 'b: 502' });
      await drain();
      eq([askedFor(a.url!), askedFor(b.url!)], [1, 1]);
      await wait(18700);
      eq(askedFor(a.url!), 2);
      w.answer(w.open()[0], { tile: null, bytes: 0 });
      await flush();
      eq(askedFor(b.url!), 1);
      await wait(1500);
      eq(askedFor(b.url!), 2);
      await drain();

      map.getCenter = () => ({ lng: 8.5486, lat: 47.3664 });
      handlers.get('moveend')![0]();
      await wait(400);
      w.answer(w.open()[0], { error: 'c: 502' });
      await flush();
      await toggle3d(false);
      const started = workers.length;
      assert(w.terminated && B.stats.worker() === false, 'stopped when off');
      await wait(90000);
      eq(workers.length, started);
      await toggle3d(true);
      const w2 = workers.at(-1)!;
      assert(workers.length === started + 1 && w2.open('buildings-decoder').length === 1, 'restarted');
      await dec(w2, false);
      await toggle3d(false);
      await wait(90000);
      assert(workers.length === started + 1 && w2.terminated, 'decoder timer cancelled');

      const nVis = workers.length;
      doc.hidden = prefs.buildings3d = true;
      settingChanged({ buildings3d: true });
      await wait(30000);
      assert(workers.length === nVis && workers.at(-1)!.terminated, 'hidden fetches nothing');
      await setHidden(false);
      const w3 = workers.at(-1)!;
      eq(workers.length, nVis + 1);
      await dec(w3, true);
      const open3 = w3.open();
      eq(open3.length, 4);
      w3.answer(open3[0], { error: 'd: 502' });
      await drain();
      await setHidden(true);
      const bef3 = w3.asked.length;
      await wait(25000);
      eq(w3.asked.length, bef3);
      await setHidden(false);
      assert(
        w3.asked.some((x, i) => i >= bef3 && x.url === open3[0].url),
        'retried on visible',
      );

      await toggle3d(false);
      await toggle3d(true);
      const w4 = workers.at(-1)!;
      await dec(w4, false);
      await toggle3d(false);
      await toggle3d(true);
      const n4 = workers.length;
      eq(n4, workers.indexOf(w4) + 1);
      await wait(40200);
      assert(
        workers.length === n4 + 1 && workers.at(-1)!.open('buildings-decoder').length === 1,
        'resumed after pause',
      );

      const giveUp = async () => {
        for (let tries = 0; !B.stats.broken() && tries < 3; tries++) {
          await dec(workers.at(-1)!, false);
          await wait(40200);
        }
        assert(/decoder/.test(B.stats.broken()) && workers.at(-1)!.terminated, 'given up');
        return workers.length;
      };
      let gone = await giveUp();
      await wait(90000);
      eq(workers.length, gone);
      online();
      await flush();
      assert(
        !B.stats.broken() && workers.length === gone + 1 && workers.at(-1)!.open('buildings-decoder').length === 1,
        'back online: afresh',
      );
      gone = await giveUp();
      await toggle3d(false);
      assert(!!B.stats.broken(), 'switched off: still given up');
      await toggle3d(true);
      assert(!B.stats.broken() && workers.length === gone + 1, 'switched on: afresh');
      await dec(workers.at(-1)!, true);
      assert(workers.at(-1)!.open().length > 0, 'cells asked for again');

      const noShaders = new Proxy(
        {},
        { get: (_t, k) => (k === 'getShaderParameter' || k === 'isContextLost' ? () => false : () => []) },
      );
      map.getSource = () => ({});
      handlers.get('styledata')![0]();
      bridgeLayer!.onAdd(map, noShaders);
      await wait(100);
      online();
      await toggle3d(false);
      await toggle3d(true);
      assert(/shader/.test(B.stats.broken()), 'shaders that do not build: off for the visit');
    } finally {
      mock.timers.reset();
    }
  },
);

finish('map_layers');
