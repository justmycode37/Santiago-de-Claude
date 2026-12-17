// Tilted 3D terrain, lean drapes, warm-up and shader precompilation (docs/map-terrain.md)
import type * as maplibregl from 'maplibre-gl';
import { map } from './map.ts';
import { load } from '../lazy.ts';
import { tileKey, tileOf } from '../geo.ts';

const DEM = 'terrain-dem', SHADE = 'terrain-shade';
export const EXAGGERATION = 1.3;
const TILT_TILES = 1.6, WARM_AFTER = 1500, DRAPE_TILE = 512, KEEP_DRAPES = 6, ANISOTROPY = 4, EXTENT = 8192;
const MESH_FAR = 32, MESH_NEAR = 16, MESH_ZOOM = 15;
const DRAPED = new Set(['background', 'fill', 'line', 'raster', 'hillshade', 'color-relief']);
const DEM_SOURCE: maplibregl.RasterDEMSourceSpecification = {
  type: 'raster-dem',
  tiles: ['https://tiles.mapterhorn.com/{z}/{x}/{y}.webp'],
  encoding: 'terrarium',
  tileSize: 512,
  maxzoom: 13,
  attribution: '<a href="https://mapterhorn.com/attribution">© Mapterhorn</a> · swissALTI3D © swisstopo',
};

let tiltedRelief = 0.38, demWarm = false;

export function ramp(value: number, from: number, to: number): number {
  const t = Math.min(1, Math.max(0, (value - from) / (to - from)));
  return t * t * (3 - 2 * t);
}

export function terrainStyle(style: maplibregl.StyleSpecification, dark: boolean, satellite: boolean) {
  if (map.getPitch() > 0) demWarm = true;
  style.sources[DEM] = DEM_SOURCE;
  delete style.sky;
  style.layers = style.layers.filter((l) => !/^hillshade_(grey|yellow)$/.test(l.id));
  tiltedRelief = satellite ? 0 : 0.38;
  const before = style.layers.findIndex((l) => l.id === 'landuse_outline' || l.type === 'symbol');
  style.layers.splice(before < 0 ? style.layers.length : before, 0, {
    id: SHADE, type: 'hillshade', source: DEM,
    layout: { visibility: demWarm ? 'visible' : 'none' },
    paint: {
      'hillshade-exaggeration': map.getPitch() > 0 ? tiltedRelief : 0,
      'hillshade-exaggeration-transition': { duration: 0, delay: 0 },
      'hillshade-shadow-color': dark ? '#000006' : '#554e49',
      'hillshade-highlight-color': dark ? '#55627e' : '#ffffff',
      'hillshade-accent-color': dark ? '#0b0f18' : '#625c52',
      'hillshade-illumination-anchor': 'map',
    },
  });
  const first = style.layers.findIndex((l) => !DRAPED.has(l.type));
  if (first >= 0) {
    const rest = style.layers.slice(first);
    if (rest.some((l) => DRAPED.has(l.type))) {
      style.layers = [...style.layers.slice(0, first), ...rest.filter((l) => DRAPED.has(l.type)), ...rest.filter((l) => !DRAPED.has(l.type))];
    }
  }
  if (map.getPitch() > 0) style.terrain = { source: DEM, exaggeration: EXAGGERATION };
  else delete style.terrain;
}

export function overDraped(...skip: string[]): string | undefined {
  const order = map.getLayersOrder();
  let last = -1;
  order.forEach((id, i) => { if (!skip.includes(id) && DRAPED.has(map.getLayer(id)?.type ?? '')) last = i; });
  return order.slice(last + 1).find((id) => !skip.includes(id));
}

// ---- MapLibre internals (pinned version in package.json) ----
type Sampler = (x: number, y: number, extent: number) => number;
interface CoverageIndex { zooms: number[]; samplerPerTile: Map<string, Sampler | null> }
interface DrapeTiles { tileSize: number; _renderableTilesKeys: string[]; getTerrainCoords(id: { key: string }, ranges?: unknown): unknown }
interface TerrainInternals {
  meshSize?: number; _meshCache?: object; exaggeration: number;
  coverage?: { getIndex(ownDemOnly?: boolean): CoverageIndex | null };
  tileManager?: DrapeTiles; qualityFactor?: number;
}
interface ProgramVariant { name: string; programConfiguration?: unknown; projectionShaderVariant: unknown; showOverdrawInspector: boolean; useTerrain: boolean; defines?: string[] }
interface ProgramCache { getProgram(v: ProgramVariant): object }
interface Internals {
  painter?: {
    programCache?: ProgramCache; renderToTexture: { rttSize: number } | null;
    context: { extTextureFilterAnisotropicMax?: number };
    _rttObjectRecyclePool?: { texture: { destroy(): void } }[];
    clearRTTPool(): void; releaseRTT?(obj: { texture: { context: unknown } }): void;
  };
  style: null | { tileManagers: Record<string, { reload(): void; getIds(): string[] } | undefined> };
}
const internals = () => map as unknown as Internals;
const terrainInternals = () => map.terrain as unknown as TerrainInternals | null;

function meshDetail() {
  const t = terrainInternals();
  if (!t || typeof t.meshSize !== 'number') return;
  const size = map.getZoom() >= MESH_ZOOM ? MESH_NEAR : MESH_FAR;
  if (t.meshSize === size) return;
  t.meshSize = size;
  t._meshCache = {};
  map.triggerRepaint();
}

let lastIndex: WeakRef<object> | null = null, lastMesh = 0, landVersion = 0;
export function drawnLandVersion(): number {
  const t = terrainInternals(), index = t?.coverage?.getIndex?.() ?? null, mesh = t?.meshSize ?? 0;
  if ((lastIndex?.deref() ?? null) !== index || mesh !== lastMesh) { lastIndex = index && new WeakRef(index); lastMesh = mesh; landVersion++; }
  return landVersion;
}

export function drawnLand(): ((wx: number, wy: number) => number | undefined) | null {
  const t = terrainInternals(), index = t?.coverage?.getIndex?.();
  if (!t || !index || typeof t.meshSize !== 'number' || !(index.samplerPerTile instanceof Map)) return null;
  const n = t.meshSize, step = EXTENT / n, ex = t.exaggeration, side = n + 1;
  const corners = new Map<Sampler, Float64Array>();
  let lz = -1, ltx = 0, lty = 0, ls: Sampler | null = null, grid: Float64Array | null = null;
  return (wx, wy) => {
    if (wy < 0 || wy >= 1) return undefined;
    const x0 = wx - Math.floor(wx);
    let sampler: Sampler | null = null, X = 0, Y = 0, tx = 0, ty = 0, found = false;
    if (lz >= 0) {
      const s = 2 ** lz;
      X = x0 * s; Y = wy * s; tx = Math.floor(X); ty = Math.floor(Y);
      if (tx === ltx && ty === lty) { sampler = ls; found = true; }
    }
    if (!found) {
      for (const z of index.zooms) {
        const s = 2 ** z;
        X = x0 * s; Y = wy * s; tx = Math.floor(X); ty = Math.floor(Y);
        const key = `0/${z}/${tx}/${ty}`;
        if (!index.samplerPerTile.has(key)) continue;
        sampler = index.samplerPerTile.get(key) ?? null;
        if (sampler && !corners.has(sampler)) corners.set(sampler, new Float64Array(side * side).fill(NaN));
        lz = z; ltx = tx; lty = ty; ls = sampler; grid = sampler && corners.get(sampler)!; found = true;
        break;
      }
    }
    if (!found) return undefined;
    if (!sampler) return 0;
    const u = (X - tx) * n, v = (Y - ty) * n, g = grid!;
    const i = Math.min(n - 1, Math.floor(u)), j = Math.min(n - 1, Math.floor(v)), fu = u - i, fv = v - j;
    const h = (a: number, b: number) => {
      const at = b * side + a;
      return Number.isNaN(g[at]) ? (g[at] = sampler!(a * step, b * step, EXTENT)) : g[at];
    };
    const h00 = h(i, j), h11 = h(i + 1, j + 1);
    if (fv >= fu) { const h01 = h(i, j + 1); return (h00 + (h11 - h01) * fu + (h01 - h00) * fv) * ex; }
    const h10 = h(i + 1, j);
    return (h00 + (h10 - h00) * fu + (h11 - h10) * fv) * ex;
  };
}

function drapeLean() {
  const t = terrainInternals(), rtt = internals().painter?.renderToTexture;
  if (t?.tileManager && rtt && t.tileManager.tileSize !== DRAPE_TILE) {
    const tiles = t.tileManager;
    tiles.tileSize = DRAPE_TILE;
    rtt.rttSize = DRAPE_TILE * (t.qualityFactor ?? 1);
    const find = tiles.getTerrainCoords.bind(tiles), found = new Map<string, unknown>();
    let drapes = '';
    tiles.getTerrainCoords = (id, ranges) => {
      if (ranges) return find(id, ranges);
      const now = tiles._renderableTilesKeys.join();
      if (now !== drapes) { drapes = now; found.clear(); }
      let coords = found.get(id.key);
      if (!coords) found.set(id.key, coords = find(id));
      return coords;
    };
  }
  leanPainter();
  meshDetail();
}

const leanPainters = new WeakSet<object>();
function leanPainter() {
  const p = internals().painter;
  if (!p || leanPainters.has(p)) return;
  leanPainters.add(p);
  const max = p.context.extTextureFilterAnisotropicMax;
  if (typeof max === 'number') p.context.extTextureFilterAnisotropicMax = Math.min(max, ANISOTROPY);
  if (typeof p.releaseRTT === 'function') {
    const release = p.releaseRTT.bind(p);
    p.releaseRTT = (obj) => { if (obj.texture.context === p.context) release(obj); };
  }
  const pool = p._rttObjectRecyclePool;
  if (!Array.isArray(pool) || typeof p.clearRTTPool !== 'function') return;
  const clear = p.clearRTTPool.bind(p);
  p.clearRTTPool = () => {
    if (!map.terrain) clear();
    else while (pool.length > KEEP_DRAPES) pool.shift()!.texture.destroy();
  };
}

export function fewerTiles(): void {
  try { map.setSourceTileLodParams(9.314, TILT_TILES); } catch { /* no style yet */ }
}

function warmDem() {
  demWarm = true;
  try { if (map.getLayer(SHADE)) map.setLayoutProperty(SHADE, 'visibility', 'visible'); } catch { /* no style yet */ }
}

function syncTerrain() {
  const on = map.getPitch() > 0;
  if (on === !!map.getTerrain() || !map.getSource(DEM)) return;
  if (on && !demWarm) warmDem();
  let dem: { reload(): void; getIds(): string[] } | undefined, reload: (() => void) | undefined;
  try {
    dem = on ? internals().style?.tileManagers[DEM] : undefined;
    reload = dem?.reload;
    if (dem && reload && dem.getIds().length) dem.reload = () => {};
    map.setTerrain(on ? { source: DEM, exaggeration: EXAGGERATION } : null);
    if (tiltedRelief) map.setPaintProperty(SHADE, 'hillshade-exaggeration', on ? tiltedRelief : 0);
    if (on) xray();
  } catch { /* style not ready */ } finally {
    if (dem && reload) dem.reload = reload;
  }
}

let xrayP: Promise<unknown> | null = null;
function xray() {
  xrayP ||= load(import.meta.url, () => import('./xray.ts')).then((m) => m.start())
    .catch((e: unknown) => { xrayP = null; console.warn(e); });
}

// ---- Precompile terrain shader twins while flat and idle ----
const OWN_SHADERS = ['terrain', 'terrainDepth', 'sky', 'hillshadePrepare'];
let shaderCache: ProgramCache | null = null, shaderCompile: ((v: ProgramVariant) => object) | null = null;
let shaderQueue: ProgramVariant[] = [], shadersWarm = false, shaderWaiting = false, lastInput = 0;
for (const type of ['pointerdown', 'pointermove', 'keydown', 'wheel', 'touchstart']) {
  addEventListener(type, () => { lastInput = performance.now(); }, { capture: true, passive: true });
}

function watchShaders(): void {
  const c = internals().painter?.programCache;
  if (!c || c === shaderCache || typeof c.getProgram !== 'function') return;
  const get = c.getProgram.bind(c), seen = new WeakSet<object>();
  shaderCache = c; shaderCompile = get; shaderQueue = [];
  let own = false;
  c.getProgram = (v) => {
    const p = get(v);
    if (!v.useTerrain && !seen.has(p)) {
      seen.add(p);
      shaderQueue.push({ ...v, useTerrain: true });
      if (!own) {
        own = true;
        for (const name of OWN_SHADERS) {
          shaderQueue.push({ name, projectionShaderVariant: v.projectionShaderVariant, showOverdrawInspector: false, useTerrain: true, defines: [] });
        }
      }
      nextShader();
    }
    return p;
  };
}

function whenIdle(f: () => void): void {
  const ready = () => performance.now() - lastInput >= 300;
  if (typeof requestIdleCallback === 'function') requestIdleCallback((d) => { if (d.timeRemaining() >= 8 && ready()) f(); else whenIdle(f); });
  else setTimeout(() => { if (ready()) f(); else whenIdle(f); }, 250);
}

function nextShader() {
  if (!shadersWarm || shaderWaiting || !shaderQueue.length) return;
  shaderWaiting = true;
  const step = () => whenIdle(() => {
    if (map.isMoving() || !map.loaded()) { map.once('idle', step); return; }
    shaderWaiting = false;
    if (internals().painter?.programCache !== shaderCache) { shaderQueue = []; return; }
    const v = shaderQueue.shift();
    try { if (v) shaderCompile?.(v); } catch { /* MapLibre reports on draw */ }
    nextShader();
  });
  step();
}

// ---- Background local DEM prefetch ahead of first tilt ----
const PARALLEL = 2, FROM_ZOOM = 12, TERRAIN_DOWN = 1, COARSE_TERRAIN = 5, AHEAD = 2;
const done = new Set<string>(), queue: string[] = [];
let active = 0, lastArea = '', lastPlace = '', styles = 0;

function saving(): boolean {
  const c = (navigator as { connection?: { saveData?: boolean; effectiveType?: string } }).connection;
  return !!c && (!!c.saveData || /^(slow-2g|2g|3g)$/.test(c.effectiveType ?? ''));
}

function pump() {
  while (active < PARALLEL && queue.length) {
    const url = queue.shift()!;
    active++;
    fetch(url, { priority: 'low', credentials: 'omit' } as RequestInit)
      .then((r) => r.arrayBuffer(), () => null).catch(() => null).finally(() => { active--; pump(); });
  }
}

function facing(): [number, number] {
  const b = (map.getBearing() * Math.PI) / 180;
  return [Math.round(AHEAD * Math.sin(b)), Math.round(-AHEAD * Math.cos(b))];
}

function areaTiles(): { key: string; urls: string[] } | null {
  const zoom = map.getZoom();
  if (zoom < FROM_ZOOM) return null;
  const at: LngLat = [map.getCenter().lng, map.getCenter().lat], ahead = facing(), urls: string[] = [];
  const sources = new Set(map.getLayersOrder().map((id) => map.getLayer(id)?.source).filter((s): s is string => !!s));
  let key = `${ahead};`;
  for (const id of sources) {
    const src = map.getSource(id);
    if (src?.type !== 'raster-dem') continue;
    const { tiles } = src as maplibregl.RasterDEMTileSource;
    if (!tiles?.length) continue;
    const minzoom = src.minzoom ?? 0;
    const z = Math.min(src.maxzoom ?? 22, Math.floor(zoom + Math.log2(512 / (src.tileSize ?? 512))) - TERRAIN_DOWN);
    if (z < minzoom) continue;
    const add = (tz: number, x: number, y: number) => {
      const n = 2 ** tz;
      if (y < 0 || y >= n) return;
      x = (x + n) % n;
      urls.push(tiles[(x + y) % tiles.length].replace('{z}', String(tz)).replace('{x}', String(x)).replace('{y}', String(y)));
    };
    const [cx, cy] = tileOf(at, z);
    key += `${id}/${z}/${cx}/${cy};`;
    if (COARSE_TERRAIN >= minzoom && COARSE_TERRAIN < z) add(COARSE_TERRAIN, ...tileOf(at, COARSE_TERRAIN));
    for (let dx = -1; dx <= 1; dx++) for (let dy = -1; dy <= 1; dy++) add(z, cx + dx, cy + dy);
    if (z - 1 < minzoom) continue;
    const x0 = cx - 1 + Math.min(0, ahead[0]), x1 = cx + 1 + Math.max(0, ahead[0]);
    const y0 = cy - 1 + Math.min(0, ahead[1]), y1 = cy + 1 + Math.max(0, ahead[1]);
    for (let x = Math.floor(x0 / 2); x <= Math.floor(x1 / 2); x++) {
      for (let y = Math.floor(y0 / 2); y <= Math.floor(y1 / 2); y++) add(z - 1, x, y);
    }
  }
  return { key, urls };
}

function warmArea() {
  if (map.isMoving() || saving()) return;
  const zoom = Math.floor(map.getZoom()), { lng, lat } = map.getCenter();
  const place = `${styles}/${zoom}/${tileKey([lng, lat], zoom)}/${facing()}`;
  if (place === lastPlace) return;
  lastPlace = place;
  const area = areaTiles();
  if (!area || area.key === lastArea) return;
  lastArea = area.key;
  for (const url of queue) done.delete(url);
  queue.length = 0;
  for (const url of area.urls) if (!done.has(url)) { done.add(url); queue.push(url); }
  pump();
}

export function start() {
  map.on('pitch', syncTerrain);
  map.on('terrain', drapeLean);
  leanPainter();
  watchShaders();
  map.on('webglcontextrestored', () => { leanPainter(); watchShaders(); });
  map.on('zoomend', meshDetail);
  map.on('style.load', () => { fewerTiles(); syncTerrain(); });
  const settle = () => {
    if (!map.getSource(DEM)) return;
    map.off('idle', settle);
    fewerTiles();
    setTimeout(() => {
      warmDem(); xray(); syncTerrain();
      shadersWarm = true; nextShader();
      map.once('idle', () => { map.on('styledata', () => { styles++; }); map.on('idle', warmArea); warmArea(); });
      map.triggerRepaint();
    }, WARM_AFTER);
  };
  map.on('idle', settle);
}
