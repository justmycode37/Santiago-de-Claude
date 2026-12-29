// Tilted 3D terrain, lean drapes, warm-up and shader precompilation (docs/map-terrain.md)
import type * as maplibregl from 'maplibre-gl';
import { map } from './map.ts';
import { load } from '../lazy.ts';
import { lookIs13 } from '../shell/look.ts';
import { is3dWanted, when3dWanted } from './map13-pace.ts';
import { clamp, tileKey, tileOf } from '../geo.ts';

const DEM = 'terrain-dem',
  SHADE = 'terrain-shade',
  TILT_TILES = 1.6,
  WARM_AFTER = 1500,
  DRAPE_TILE = 512,
  KEEP_DRAPES = 6,
  ANISOTROPY = 4;
const EXTENT = 8192,
  MESH_FAR = 32,
  MESH_NEAR = 16,
  MESH_ZOOM = 15,
  PARALLEL = 2,
  FROM_ZOOM = 12,
  TERRAIN_DOWN = 1,
  COARSE_TERRAIN = 5,
  AHEAD = 2;
const DRAPED = new Set(['background', 'fill', 'line', 'raster', 'hillshade', 'color-relief']);
const OWN_SHADERS = ['terrain', 'terrainDepth', 'sky', 'hillshadePrepare'];
const DEM_SOURCE: maplibregl.RasterDEMSourceSpecification = {
  type: 'raster-dem',
  tiles: ['https://tiles.mapterhorn.com/{z}/{x}/{y}.webp'],
  encoding: 'terrarium',
  tileSize: 512,
  maxzoom: 13,
  attribution: '<a href="https://mapterhorn.com/attribution">© Mapterhorn</a> · swissALTI3D © swisstopo',
};
/** The new look has true heights, and shades the land in greys without a colour (its relief from the iPhone's: `RELIEF13`). */
const look13 = lookIs13();
export const EXAGGERATION = look13 ? 1 : 1.3;
const RELIEF13 = {
  light: { much: 0.3, shadow: '#5B5F61', highlight: '#FFFFFF', accent: '#6E7274' },
  dark: { much: 0.42, shadow: '#000000', highlight: '#77797B', accent: '#0A0A0A' },
};
/** Near by the relief steps back: in the land's model a cutting or an underpass is a pit, which a strong relief makes a black smudge among the houses. */
const relief13 = (much: number) =>
  ['interpolate', ['linear'], ['zoom'], 13, much, 15, much * 0.55, 16.5, much * 0.22] as unknown as number;
let tiltedRelief = 0.38,
  demWarm = false,
  lastIndex: WeakRef<object> | null = null,
  lastMesh = 0,
  landVersion = 0,
  xrayP: Promise<unknown> | null = null;
const safely = (fn: () => void) => {
  try {
    fn();
  } catch {}
};
export const ramp = (value: number, from: number, to: number, t = clamp((value - from) / (to - from), 0, 1)) =>
  t * t * (3 - 2 * t);
export function terrainStyle(style: maplibregl.StyleSpecification, dark: boolean, satellite: boolean) {
  const tilted = map.getPitch() > 0;
  demWarm ||= tilted;
  style.sources[DEM] = DEM_SOURCE;
  delete style.sky;
  style.layers = style.layers.filter((l) => !/^hillshade_(grey|yellow)$/.test(l.id));
  const own = look13 ? RELIEF13[dark ? 'dark' : 'light'] : null;
  tiltedRelief = satellite ? 0 : own ? relief13(own.much) : 0.38;
  const before = style.layers.findIndex((l) => l.id === 'landuse_outline' || l.type === 'symbol');
  style.layers.splice(before < 0 ? style.layers.length : before, 0, {
    id: SHADE,
    type: 'hillshade',
    source: DEM,
    layout: { visibility: demWarm ? 'visible' : 'none' },
    paint: {
      'hillshade-exaggeration': tilted ? tiltedRelief : 0,
      'hillshade-exaggeration-transition': { duration: 0, delay: 0 },
      'hillshade-shadow-color': own?.shadow ?? (dark ? '#000006' : '#554e49'),
      'hillshade-highlight-color': own?.highlight ?? (dark ? '#55627e' : '#ffffff'),
      'hillshade-accent-color': own?.accent ?? (dark ? '#0b0f18' : '#625c52'),
      'hillshade-illumination-anchor': 'map',
    },
  });
  style.layers = [
    ...style.layers.filter((l) => DRAPED.has(l.type)),
    ...style.layers.filter((l) => !DRAPED.has(l.type)),
  ];
  tilted ? (style.terrain = { source: DEM, exaggeration: EXAGGERATION }) : delete style.terrain;
}
/** The new look's landmarks, trees, vehicles and what is dug into the ground, and the levels of a station (model-layer.ts, map13-trees.ts, map13-dug.ts, levels/pit.ts): they find their own place among the others, which go by an order without them. */
export const MODEL_LAYERS = ['landmarks', 'vehicles', 'levels', 'levels-land', 'levels-front', 'levels-signs'],
  orderButModels = (own = '') =>
    map.getLayersOrder().filter((id) => id === own || (id !== 'trees' && id !== 'dug' && !MODEL_LAYERS.includes(id)));
export const overDraped = (...skip: string[]): string | undefined =>
  ((rest) => rest[rest.findLastIndex((id) => DRAPED.has(map.getLayer(id)?.type ?? '')) + 1])(
    orderButModels().filter((id) => !skip.includes(id)),
  );
type Sampler = (x: number, y: number, extent: number) => number;
type ProgramVariant = {
  name: string;
  programConfiguration?: unknown;
  projectionShaderVariant: unknown;
  showOverdrawInspector: boolean;
  useTerrain: boolean;
  defines?: string[];
};
type ProgramCache = { getProgram(v: ProgramVariant): object };
type Internals = {
  painter?: {
    programCache?: ProgramCache;
    renderToTexture: { rttSize: number } | null;
    context: { extTextureFilterAnisotropicMax?: number };
    _rttObjectRecyclePool?: { texture: { destroy(): void } }[];
    clearRTTPool(): void;
    releaseRTT?(obj: { texture: { context: unknown } }): void;
  };
  style: null | {
    tileManagers: Record<string, { reload(): void; getIds(): string[]; pause?(): void; resume?(): void } | undefined>;
  };
};
type TerrainInternals = {
  meshSize?: number;
  _meshCache?: object;
  exaggeration: number;
  qualityFactor?: number;
  coverage?: {
    getIndex(ownDemOnly?: boolean): { zooms: number[]; samplerPerTile: Map<string, Sampler | null> } | null;
  };
  tileManager?: {
    tileSize: number;
    _renderableTilesKeys: string[];
    getTerrainCoords(id: { key: string }, ranges?: unknown): unknown;
  };
};
const internals = () => map as unknown as Internals,
  terrainInternals = () => map.terrain as unknown as TerrainInternals | null;
const meshDetail = () =>
  ((t, size) =>
    t &&
    typeof t.meshSize === 'number' &&
    t.meshSize !== size &&
    (([t.meshSize, t._meshCache] = [size, {}]), map.triggerRepaint()))(
    terrainInternals(),
    map.getZoom() >= MESH_ZOOM ? MESH_NEAR : MESH_FAR,
  );
export function drawnLandVersion(): number {
  const t = terrainInternals(),
    index = t?.coverage?.getIndex?.() ?? null,
    mesh = t?.meshSize ?? 0;
  if ((lastIndex?.deref() ?? null) !== index || mesh !== lastMesh)
    [lastIndex, lastMesh, landVersion] = [index && new WeakRef(index), mesh, landVersion + 1];
  return landVersion;
}
export function drawnLand(): ((wx: number, wy: number) => number | undefined) | null {
  const t = terrainInternals(),
    index = t?.coverage?.getIndex?.();
  if (!t || !index || typeof t.meshSize !== 'number' || !(index.samplerPerTile instanceof Map)) return null;
  const n = t.meshSize,
    step = EXTENT / n,
    ex = t.exaggeration,
    side = n + 1,
    corners = new Map<Sampler, Float64Array>();
  let lz = -1,
    ltx = 0,
    lty = 0,
    ls: Sampler | null = null,
    grid: Float64Array | null = null;
  return (wx, wy) => {
    if (wy < 0 || wy >= 1) return undefined;
    const x0 = wx - Math.floor(wx);
    if (lz < 0 || Math.floor(x0 * 2 ** lz) !== ltx || Math.floor(wy * 2 ** lz) !== lty) {
      lz = -1;
      for (const z of index.zooms) {
        const s = 2 ** z,
          tx = Math.floor(x0 * s),
          ty = Math.floor(wy * s),
          key = `0/${z}/${tx}/${ty}`;
        if (!index.samplerPerTile.has(key)) continue;
        ls = index.samplerPerTile.get(key) ?? null;
        if (ls && !corners.has(ls)) corners.set(ls, new Float64Array(side * side).fill(NaN));
        [lz, ltx, lty, grid] = [z, tx, ty, ls && corners.get(ls)!];
        break;
      }
      if (lz < 0) return undefined;
    }
    if (!ls) return 0;
    const s = 2 ** lz,
      u = (x0 * s - ltx) * n,
      v = (wy * s - lty) * n,
      g = grid!;
    const i = Math.min(n - 1, Math.floor(u)),
      j = Math.min(n - 1, Math.floor(v)),
      fu = u - i,
      fv = v - j;
    const h = (a: number, b: number, at = b * side + a) =>
      Number.isNaN(g[at]) ? (g[at] = ls!(a * step, b * step, EXTENT)) : g[at];
    const h00 = h(i, j),
      h11 = h(i + 1, j + 1),
      d = fv >= fu ? h(i, j + 1) : h(i + 1, j);
    return (fv >= fu ? h00 + (h11 - d) * fu + (d - h00) * fv : h00 + (d - h00) * fu + (h11 - d) * fv) * ex;
  };
}
const leanPainters = new WeakSet<object>();
function leanPainter() {
  const p = internals().painter;
  if (!p || leanPainters.has(p)) return;
  leanPainters.add(p);
  const { context: ctx, _rttObjectRecyclePool: pool } = p;
  if (typeof ctx.extTextureFilterAnisotropicMax === 'number')
    ctx.extTextureFilterAnisotropicMax = Math.min(ctx.extTextureFilterAnisotropicMax, ANISOTROPY);
  if (typeof p.releaseRTT === 'function')
    p.releaseRTT = (
      (release) => (obj) =>
        obj.texture.context === ctx && release(obj)
    )(p.releaseRTT.bind(p));
  if (Array.isArray(pool) && typeof p.clearRTTPool === 'function')
    p.clearRTTPool = (
      (clear) => () =>
        !map.terrain
          ? clear()
          : (() => {
              while (pool.length > KEEP_DRAPES) pool.shift()!.texture.destroy();
            })()
    )(p.clearRTTPool.bind(p));
}
function drapeLean() {
  const t = terrainInternals(),
    rtt = internals().painter?.renderToTexture;
  if (t?.tileManager && rtt && t.tileManager.tileSize !== DRAPE_TILE) {
    const tiles = t.tileManager,
      find = tiles.getTerrainCoords.bind(tiles),
      found = new Map<string, unknown>();
    [tiles.tileSize, rtt.rttSize] = [DRAPE_TILE, DRAPE_TILE * (t.qualityFactor ?? 1)];
    let drapes = '';
    tiles.getTerrainCoords = (id, ranges) =>
      ranges
        ? find(id, ranges)
        : (((now) => now !== drapes && ((drapes = now), found.clear()))(tiles._renderableTilesKeys.join()),
          found.get(id.key) ?? found.set(id.key, find(id)).get(id.key));
  }
  leanPainter();
  meshDetail();
}
export const fewerTiles = () => safely(() => map.setSourceTileLodParams(9.314, TILT_TILES));
const warmDem = () => (
  (demWarm = true), safely(() => map.getLayer(SHADE) && map.setLayoutProperty(SHADE, 'visibility', 'visible'))
);
// The flat map's relief is not seen, only kept for the next tilt: while the flat map zooms it asks for no tiles (a flight across the
// country asked for those of every zoom it passed, megabytes of them), only once it rests somewhere near enough to tilt.
let restTimer = 0,
  demHeld = false;
const dem = () => internals().style?.tileManagers[DEM];
const holdDem = (on: boolean) => void ((demHeld = on), safely(() => (on ? dem()?.pause?.() : dem()?.resume?.())));
function resting() {
  if (map.isMoving() || map.getPitch() > 0 || map.getZoom() < FROM_ZOOM) return;
  if (!demWarm) warmDem();
  if (demHeld) holdDem(false), fewerTiles(); // (`resume()` asks for the tiles of where it was held; the latter makes the map ask for those here)
  warmArea();
}
const rested = () => (clearTimeout(restTimer), void (restTimer = window.setTimeout(resting, WARM_AFTER)));
function moving() {
  clearTimeout(restTimer);
  queue.splice(0).forEach((u) => done.delete(u)); // what the new view needs comes first
  [lastArea, lastPlace] = ['', ''];
}
const xray = () =>
  (xrayP ||= load(import.meta.url, () => import('./xray.ts'))
    .then((m) => m.start())
    .catch((e: unknown) => ((xrayP = null), console.warn(e))));
function syncTerrain() {
  const on = map.getPitch() > 0 && is3dWanted();
  if (look13 && on) xray(); // (3D from the start: the houses need not wait for the map's first rest)
  if (on === !!map.getTerrain() || !map.getSource(DEM)) return;
  if (on && !demWarm) warmDem();
  if (on && demHeld) holdDem(false);
  const tiles = on ? dem() : undefined,
    reload = tiles?.reload;
  try {
    if (tiles && reload && tiles.getIds().length) tiles.reload = () => {};
    map.setTerrain(on ? { source: DEM, exaggeration: EXAGGERATION } : null);
    if (tiltedRelief) map.setPaintProperty(SHADE, 'hillshade-exaggeration', on ? tiltedRelief : 0);
    if (on) xray();
  } catch {
  } finally {
    if (tiles && reload) tiles.reload = reload;
  }
}
let shaderCache: ProgramCache | null = null,
  shaderCompile: ((v: ProgramVariant) => object) | null = null;
let shaderQueue: ProgramVariant[] = [],
  shadersWarm = false,
  shaderWaiting = false,
  lastInput = 0;
for (const type of ['pointerdown', 'pointermove', 'keydown', 'wheel', 'touchstart'])
  addEventListener(
    type,
    () => {
      lastInput = performance.now();
    },
    { capture: true, passive: true },
  );
function watchShaders(): void {
  const c = internals().painter?.programCache;
  if (!c || c === shaderCache || typeof c.getProgram !== 'function') return;
  const get = c.getProgram.bind(c),
    seen = new WeakSet<object>();
  [shaderCache, shaderCompile, shaderQueue] = [c, get, []];
  let own = false;
  c.getProgram = (v) => {
    const p = get(v);
    if (!v.useTerrain && !seen.has(p)) {
      seen.add(p);
      shaderQueue.push({ ...v, useTerrain: true });
      if (!own && (own = true))
        shaderQueue.push(
          ...OWN_SHADERS.map((name) => ({
            name,
            projectionShaderVariant: v.projectionShaderVariant,
            showOverdrawInspector: false,
            useTerrain: true,
            defines: [],
          })),
        );
      nextShader();
    }
    return p;
  };
}
function nextShader() {
  if (!shadersWarm || shaderWaiting || !shaderQueue.length) return;
  shaderWaiting = true;
  const ready = () => performance.now() - lastInput >= 300;
  const run = () => {
    if (map.isMoving() || !map.loaded()) return map.once('idle', step);
    shaderWaiting = false;
    if (internals().painter?.programCache !== shaderCache) return void (shaderQueue = []);
    safely(() => ((v) => v && shaderCompile?.(v))(shaderQueue.shift()));
    nextShader();
  };
  const step = () =>
    typeof requestIdleCallback === 'function'
      ? requestIdleCallback((d) => (d.timeRemaining() >= 8 && ready() ? run() : step()))
      : setTimeout(() => (ready() ? run() : step()), 250);
  step();
}
const done = new Set<string>(),
  queue: string[] = [];
let active = 0,
  lastArea = '',
  lastPlace = '',
  styles = 0;
function pump() {
  while (active < PARALLEL && queue.length)
    active++,
      fetch(queue.shift()!, { priority: 'low', credentials: 'omit' } as RequestInit)
        .then(
          (r) => r.arrayBuffer(),
          () => null,
        )
        .catch(() => null)
        .finally(() => (active--, pump()));
}
function warmArea() {
  const c = (navigator as { connection?: { saveData?: boolean; effectiveType?: string } }).connection;
  if (map.isMoving() || (c && (c.saveData || /^(slow-2g|2g|3g)$/.test(c.effectiveType ?? '')))) return;
  const zoom = map.getZoom(),
    zInt = Math.floor(zoom),
    { lng, lat } = map.getCenter(),
    b = (map.getBearing() * Math.PI) / 180;
  const ahead: [number, number] = [Math.round(AHEAD * Math.sin(b)), Math.round(-AHEAD * Math.cos(b))],
    place = `${styles}/${zInt}/${tileKey([lng, lat], zInt)}/${ahead}`;
  if (place === lastPlace || zoom < FROM_ZOOM) return;
  lastPlace = place;
  const at: LngLat = [lng, lat],
    urls: string[] = [];
  let key = `${ahead};`;
  for (const id of new Set(
    map
      .getLayersOrder()
      .map((l) => map.getLayer(l)?.source)
      .filter((s): s is string => !!s),
  )) {
    const src = map.getSource(id);
    if (src?.type !== 'raster-dem') continue;
    const { tiles } = src as maplibregl.RasterDEMTileSource,
      minzoom = src.minzoom ?? 0;
    const z = Math.min(src.maxzoom ?? 22, Math.floor(zoom + Math.log2(512 / (src.tileSize ?? 512))) - TERRAIN_DOWN);
    if (!tiles?.length || z < minzoom) continue;
    const add = (tz: number, x: number, y: number, n = 2 ** tz) =>
      y >= 0 &&
      y < n &&
      urls.push(
        tiles[((x = (x + n) % n) + y) % tiles.length]
          .replace('{z}', '' + tz)
          .replace('{x}', '' + x)
          .replace('{y}', '' + y),
      );
    const [cx, cy] = tileOf(at, z);
    key += `${id}/${z}/${cx}/${cy};`;
    if (COARSE_TERRAIN >= minzoom && COARSE_TERRAIN < z) add(COARSE_TERRAIN, ...tileOf(at, COARSE_TERRAIN));
    for (let dx = -1; dx <= 1; dx++) for (let dy = -1; dy <= 1; dy++) add(z, cx + dx, cy + dy);
    if (z - 1 < minzoom) continue;
    const x0 = cx - 1 + Math.min(0, ahead[0]),
      x1 = cx + 1 + Math.max(0, ahead[0]),
      y0 = cy - 1 + Math.min(0, ahead[1]),
      y1 = cy + 1 + Math.max(0, ahead[1]);
    for (let x = Math.floor(x0 / 2); x <= Math.floor(x1 / 2); x++)
      for (let y = Math.floor(y0 / 2); y <= Math.floor(y1 / 2); y++) add(z - 1, x, y);
  }
  if (key === lastArea) return;
  lastArea = key;
  queue.splice(0).forEach((u) => done.delete(u));
  urls.forEach((u) => !done.has(u) && done.add(u) && queue.push(u));
  pump();
}
export function start() {
  for (const [ev, fn] of [
    ['pitch', syncTerrain],
    ['terrain', drapeLean],
    ['zoomend', meshDetail],
    ['webglcontextrestored', () => (leanPainter(), watchShaders())],
    ['style.load', () => (demHeld && holdDem(false), fewerTiles(), syncTerrain())],
  ] as const)
    map.on(ev as never, fn as never);
  if (!is3dWanted()) when3dWanted(() => map.getSource(DEM) && (syncTerrain(), map.triggerRepaint()));
  leanPainter();
  watchShaders();
  const settle = () =>
    map.getSource(DEM) &&
    (map.off('idle', settle),
    fewerTiles(),
    setTimeout(() => {
      [xray, syncTerrain, () => ((shadersWarm = true), nextShader()), () => map.triggerRepaint()].forEach((f) => f());
      map.on('styledata', () => styles++);
      for (const [ev, fn] of [
        ['movestart', moving],
        ['zoomstart', () => demWarm && !demHeld && map.getPitch() === 0 && holdDem(true)],
        ['moveend', rested],
      ] as const)
        map.on(ev, fn);
      resting();
    }, WARM_AFTER));
  map.on('idle', settle);
}
