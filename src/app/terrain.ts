// ---------- The tilted map: the land in 3D (docs/map-terrain.md) ----------
// Tilted (a double tap, two fingers under way, the follow camera), the map shows the land's real shape: hills,
// valleys and mountains from a terrain model, every building with its real roof, train stations among them
// (buildings.ts), and the journey's walk and tunnels at their real heights (xray.ts).
//
// The elevation tiles, the extras' code, nearby tiles and shaders (terrain-shaders.ts) warm up while the map is
// flat, once it has first settled (not while its first tiles come). Only a pitched camera draws terrain, so the
// overhead view uses the vector map directly on its first frame back.
//
// Tilted, MapLibre draws the flat map into a texture per terrain tile and lays those over the land (its drape). Most
// of a tilted frame's cost on a phone is that drawing, so it is kept small: one run of draped layers (oneDrapeRun),
// drapes of 512 px (drapeLean), textures kept for the next gesture (leanPainter), and the terrain model's tiles not
// loaded again at the tilt (syncTerrain).
import type * as maplibregl from 'maplibre-gl';
import { map } from './map.ts';
import { load } from '../lazy.ts';
import { tileKey, tileOf } from '../geo.ts';
import { warmShaders, watchShaders } from './terrain-shaders.ts';

const DEM = 'terrain-dem';
const SHADE = 'terrain-shade';
let tiltedRelief = 0.38;
/** Mapterhorn's open terrain tiles (Terrarium): swissALTI3D in Switzerland. */
const DEM_SOURCE: maplibregl.RasterDEMSourceSpecification = {
  type: 'raster-dem', tiles: ['https://tiles.mapterhorn.com/{z}/{x}/{y}.webp'], encoding: 'terrarium', tileSize: 512,
  maxzoom: 13, // about 6 m a pixel: enough for the land's shape; the map's own detail lies on it
  attribution: '<a href="https://mapterhorn.com/attribution">© Mapterhorn</a> · swissALTI3D © swisstopo',
};
/** A little more than true heights: Swiss towns lie on gentle slopes that would read as flat. */
export const EXAGGERATION = 1.3;
/** How many more tiles a tilted view may load than a flat one (MapLibre's own is 3): fewer, so a tilt has less to
 *  fetch, decode and draw; the far ones come a zoom level coarser. */
const TILT_TILES = 1.6;
/** How long (ms) after the map first settles the tilted map's parts are made ready: not while the first tiles come. */
const WARM_AFTER = 1500;

/** 0 below `from` … 1 above `to`, smoothly in between. */
export function ramp(value: number, from: number, to: number): number {
  const t = Math.min(1, Math.max(0, (value - from) / (to - from)));
  return t * t * (3 - 2 * t);
}

/** Whether the terrain model is in use while flat: from shortly after the map first settles (warmDem), so its tiles
 *  (some 200 kB for a phone's screen) do not hold up the first view's. */
let demWarm = false;

/** Keep the DEM source in use while flat (once warm: demWarm). MapLibre loads sources of visible layers even when
 *  their paint is zero, and skips the hillshade draw at zero exaggeration. */
export function terrainStyle(style: maplibregl.StyleSpecification, dark: boolean, satellite: boolean) {
  if (map.getPitch() > 0) demWarm = true; // (tilted: in use from now on, as after warmDem())
  style.sources[DEM] = DEM_SOURCE;
  delete style.sky;
  style.layers = style.layers.filter(l => !/^hillshade_(grey|yellow)$/.test(l.id));
  // Keep slope lighting above the land fills, below water, routes and labels.
  // The satellite imagery already contains directional light and shadows.
  tiltedRelief = satellite ? 0 : 0.38;
  const before = style.layers.findIndex(l => l.id === 'landuse_outline' || l.type === 'symbol');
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
  oneDrapeRun(style);
  if (map.getPitch() > 0) style.terrain = { source: DEM, exaggeration: EXAGGERATION };
  else delete style.terrain;
}

/** MapLibre drapes each run of draped layers on its own: a label between two of them starts a new run, with a texture
 *  of its own for every tile and a pass of its own over the terrain every frame. So the draped layers that lie over a
 *  label (the base map's hazard areas, the add-ons' areas and lines) are put under the first label, in their order:
 *  one run. The layers that are not draped but must lie over the route (the journey's x-ray, the tunnel icons) go over
 *  the last draped layer (overDraped). */
function oneDrapeRun(style: maplibregl.StyleSpecification) {
  const first = style.layers.findIndex((l) => !DRAPED.has(l.type));
  if (first < 0) return;
  const rest = style.layers.slice(first);
  if (!rest.some((l) => DRAPED.has(l.type))) return;
  style.layers = [...style.layers.slice(0, first), ...rest.filter((l) => DRAPED.has(l.type)), ...rest.filter((l) => !DRAPED.has(l.type))];
}

/** The layer to put a layer under that is not draped, so that it lies over all the draped ones without splitting them
 *  into two runs (oneDrapeRun): the first one after the last draped layer, other than those in `skip`. */
export function overDraped(...skip: string[]): string | undefined {
  const order = map.getLayersOrder();
  let last = -1;
  order.forEach((id, i) => { if (!skip.includes(id) && DRAPED.has(map.getLayer(id)?.type ?? '')) last = i; });
  return order.slice(last + 1).find((id) => !skip.includes(id));
}

/** How finely the terrain is drawn: a grid of this many squares a tile side (MapLibre's own is 128, some 33 000
 *  triangles a tile). The terrain model has about 6 m a pixel and is scaled up at street level, so close in a coarse
 *  grid looks the same: 16 from MESH_ZOOM, 32 further out, where mountains need more (on DRAPE_TILE tiles: about 50 m
 *  a square at zoom 15, as before on tiles twice as wide). */
const MESH_FAR = 32, MESH_NEAR = 16, MESH_ZOOM = 15;
/** The size (px) of a terrain tile's drape: the map drawn into a texture for that tile. MapLibre's own is 1024, at
 *  twice that in texture pixels: 2048 x 2048, three or four of them for a phone's screen, each drawn again whole
 *  whenever a tile under it changes. At 512 (1024 x 1024 in the texture) the map is as sharp, each redraw a quarter,
 *  and a tilted view draws less beyond the screen's edges. The terrain model's tiles stay a zoom level coarser. */
const DRAPE_TILE = 512;
/** Drape textures kept for the next gesture when the map comes to rest (MapLibre frees them all, so every gesture
 *  made them again): about 5.6 MB each. */
const KEEP_DRAPES = 6;
/** Anisotropic filtering of the drapes (and the aerial images): phones offer up to 16 samples a pixel, which the
 *  tilted map pays on every pixel of every frame; 4 keeps the far land sharp. */
const ANISOTROPY = 4;
/** The layer types MapLibre draws into the drapes (the others, names and icons, are drawn over the terrain). */
const DRAPED = new Set(['background', 'fill', 'line', 'raster', 'hillshade', 'color-relief']);
/** Sets the terrain's grid for the zoom (MapLibre has no option for it: its Terrain's meshSize, in the version this app
 *  pins, package.json). Its tiles' meshes are made again only when the grid changes. */
function meshDetail() {
  const t = map.terrain as unknown as { meshSize?: number; _meshCache?: object } | null;
  if (!t || typeof t.meshSize !== 'number') return;
  const size = map.getZoom() >= MESH_ZOOM ? MESH_NEAR : MESH_FAR;
  if (t.meshSize === size) return;
  t.meshSize = size;
  t._meshCache = {};
  map.triggerRepaint();
}

// ---- The land as drawn ----
/** A terrain tile's DEM sampler (MapLibre's TerrainCoverage: raw metres at tile coordinates 0–extent, bilinear between
 *  the DEM's pixels as its vertex shader samples them), and the index of the drawn tiles' samplers. */
type Sampler = (x: number, y: number, extent: number) => number;
interface CoverageIndex { zooms: number[]; samplerPerTile: Map<string, Sampler | null> }
interface TerrainInternals { meshSize?: number; exaggeration: number; coverage?: { getIndex(ownDemOnly?: boolean): CoverageIndex | null } }
/** Tile coordinates' extent in MapLibre. */
const EXTENT = 8192;
// (the index only weakly: it holds the drawn tiles' elevation data, kept after the buildings are turned off)
let lastIndex: WeakRef<object> | null = null, lastMesh = 0, landVersion = 0;
/** Raised whenever the land drawn changes shape (drawnLand()): other tiles drawn (MapLibre makes its index of them
 *  anew), or a coarser or finer grid (meshDetail()). */
export function drawnLandVersion(): number {
  const t = map.terrain as unknown as TerrainInternals | null;
  const index = t?.coverage?.getIndex?.() ?? null, mesh = t?.meshSize ?? 0;
  if ((lastIndex?.deref() ?? null) !== index || mesh !== lastMesh) { lastIndex = index && new WeakRef(index); lastMesh = mesh; landVersion++; }
  return landVersion;
}
/**
 * The land as MapLibre draws it (m, with the exaggeration), at a point in Mercator world coordinates (0–1): each drawn
 * terrain tile is a grid of `meshSize` squares (meshDetail()), its corners sampled from the DEM, two flat triangles
 * a square (split from corner (i, j) to (i + 1, j + 1), as Terrain.getTerrainMesh() makes them). queryTerrainElevation()
 * samples the DEM itself, which lies off that by metres between the corners (up to 6 m on the ETH's hill). 0 where a
 * drawn tile has no DEM yet (drawn flat at 0), undefined where no tile is drawn. Null without the terrain, or when
 * MapLibre's internals are not as expected (the app pins its version, package.json).
 */
export function drawnLand(): ((wx: number, wy: number) => number | undefined) | null {
  const t = map.terrain as unknown as TerrainInternals | null;
  const index = t?.coverage?.getIndex?.();
  if (!t || !index || typeof t.meshSize !== 'number' || !(index.samplerPerTile instanceof Map)) return null;
  const n = t.meshSize, step = EXTENT / n, ex = t.exaggeration, side = n + 1;
  // each tile's corners as sampled (NaN: not yet; the points asked for share them), and the last tile found (the
  // points lie close together)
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

// The parts of MapLibre the lean drape changes (none of them has an option; the app pins its version, package.json)
interface Internals {
  painter: {
    renderToTexture: { rttSize: number } | null;
    context: { extTextureFilterAnisotropicMax?: number };
    _rttObjectRecyclePool?: { texture: { destroy(): void } }[];
    clearRTTPool(): void;
    releaseRTT?(obj: { texture: { context: unknown } }): void;
  };
  style: null | { tileManagers: Record<string, { reload(): void; getIds(): string[] } | undefined> };
}
const internals = () => map as unknown as Internals;

interface DrapeTiles {
  tileSize: number;
  _renderableTilesKeys: string[];
  getTerrainCoords(id: { key: string }, ranges?: unknown): unknown;
}

/** Makes a new terrain's drape lean (DRAPE_TILE) and sets its grid. */
function drapeLean() {
  const t = map.terrain as unknown as { tileManager: DrapeTiles; qualityFactor: number } | null;
  const rtt = internals().painter.renderToTexture;
  if (t && rtt && t.tileManager.tileSize !== DRAPE_TILE) {
    const tiles = t.tileManager;
    tiles.tileSize = DRAPE_TILE; // (only the drapes' tiles: the terrain model's keep theirs)
    rtt.rttSize = DRAPE_TILE * t.qualityFactor;
    // Every frame MapLibre works out again, for each tile of each source drawn into the drapes, where it lies in each
    // drape (a matrix for every pair, all new objects). That only changes with the drapes' tiles: kept until then
    const find = tiles.getTerrainCoords.bind(tiles);
    const found = new Map<string, unknown>();
    let drapes = '';
    tiles.getTerrainCoords = (id, ranges) => {
      if (ranges) return find(id, ranges); // (image sources: their own ranges)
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

/** Once a painter (MapLibre makes a new one when the phone gives the map's WebGL back after taking it): drape
 *  textures kept from one gesture to the next (KEEP_DRAPES), less anisotropic filtering (ANISOTROPY), and no drapes of
 *  a lost context. (As the map's style comes back after one, MapLibre's setTerrain() ends the old terrain, whose
 *  tiles give their drapes back to the map's painter, by then the new one: they went into its pool and were drawn
 *  into and onto the land again, textures of a context that no longer is. A white square with a name's letters over
 *  the land, a tile's route and areas missing, a WebGL error each frame; the pool kept here never let them go.) */
const leanPainters = new WeakSet<object>();
function leanPainter() {
  const p = internals().painter;
  if (!p || leanPainters.has(p)) return;
  leanPainters.add(p);
  const max = p.context.extTextureFilterAnisotropicMax;
  if (typeof max === 'number') p.context.extTextureFilterAnisotropicMax = Math.min(max, ANISOTROPY);
  if (typeof p.releaseRTT === 'function') {
    const release = p.releaseRTT.bind(p);
    p.releaseRTT = (obj) => { if (obj.texture.context === p.context) release(obj); }; // (another's: gone with its context)
  }
  const pool = p._rttObjectRecyclePool;
  if (!Array.isArray(pool) || typeof p.clearRTTPool !== 'function') return;
  const clear = p.clearRTTPool.bind(p);
  // (MapLibre clears the pool at every frame at rest, and all of it when the terrain goes: then it still does)
  p.clearRTTPool = () => {
    if (!map.terrain) clear();
    else while (pool.length > KEEP_DRAPES) pool.shift()!.texture.destroy();
  };
}

/** Fewer tiles in a tilted view, for every source of the map's style (a new style has new sources; one added to the
 *  style in place, app/map-view.ts, too). */
export function fewerTiles(): void {
  try { map.setSourceTileLodParams(9.314, TILT_TILES); } catch (e) { /* no style yet */ }
}

/** The terrain model in use from now on, also while flat (its tiles load and are kept for the tilt). */
function warmDem() {
  demWarm = true;
  try { if (map.getLayer(SHADE)) map.setLayoutProperty(SHADE, 'visibility', 'visible'); } catch (e) { /* no style yet: the next one has it */ }
}

function syncTerrain() {
  const on = map.getPitch() > 0;
  if (on === !!map.getTerrain() || !map.getSource(DEM)) return;
  if (on && !demWarm) warmDem();
  // MapLibre loads all the terrain model's tiles again when the terrain comes on (and each one that comes draws the
  // drapes over it again). Reuse any tiles already loaded by the hillshade source.
  let dem: { reload(): void; getIds(): string[] } | undefined, reload: (() => void) | undefined;
  try {
    // (no style while the phone has taken the map's WebGL away)
    dem = on ? internals().style?.tileManagers[DEM] : undefined;
    reload = dem?.reload;
    if (dem && reload && dem.getIds().length) dem.reload = () => {};
    map.setTerrain(on ? { source: DEM, exaggeration: EXAGGERATION } : null);
    if (tiltedRelief) map.setPaintProperty(SHADE, 'hillshade-exaggeration', on ? tiltedRelief : 0);
    if (on) xray();
  } catch (e) { /* no style with the terrain yet: the next settle tries again */ } finally {
    if (dem && reload) dem.reload = reload;
  }
}
// The tilted map's extras (buildings and bridges in 3D, the journey's x-ray, road tunnel icons): loaded with the
// terrain, before they are needed
let xrayP: Promise<unknown> | null = null;
function xray() {
  xrayP ||= load(import.meta.url, () => import('./xray.ts')).then((m) => m.start())
    .catch((e: unknown) => { xrayP = null; console.warn(e); });
}

export function start() {
  map.on('pitch', syncTerrain);
  map.on('terrain', drapeLean); // (a new terrain: MapLibre's own drape and grid)
  leanPainter();
  watchShaders();
  // (the new painter made lean before the style comes back: its terrain is set as it loads, leanPainter())
  map.on('webglcontextrestored', () => { leanPainter(); watchShaders(); });
  map.on('zoomend', meshDetail);
  map.on('style.load', () => { fewerTiles(); syncTerrain(); });
  // ready shortly after the map first settles with its real style
  const settle = () => {
    if (!map.getSource(DEM)) return;
    map.off('idle', settle);
    fewerTiles();
    // the tilted map's parts ready (its code, the area's tiles, its shaders); the terrain waits for
    // a tilt.
    // The area's tiles once the terrain tiles warmDem() has the map load are in: those the warm-up lists too are then
    // in the browser's cache, not fetched twice (Safari would, both at once)
    setTimeout(() => {
      warmDem(); xray(); syncTerrain(); warmShaders();
      map.once('idle', startAreaCache);
      map.triggerRepaint(); // (an idle comes after a frame)
    }, WARM_AFTER);
  };
  map.on('idle', settle);
}

// ---- The terrain of the local area, fetched ahead of a tilt (docs/map-terrain.md) ----
// Tilted, the map draws the land's shape from the terrain model, which a flat map does not load, and sees further,
// towards the horizon. So whenever the map settles somewhere new, the terrain tiles the first tilted view of this
// place draws are fetched quietly in the background: MapLibre's coarse tile first, then round the middle the 3 × 3
// at the zoom it draws the terrain at near, and one zoom lower the tiles under those and a little further the way the
// map faces (where a tilted view looks). The service worker keeps them (src/sw/sw.ts), so a tilt draws its land from
// the device instead of waiting on the network; MapLibre still reads them, but nothing is fetched. The base map's own
// tiles of a tilted view are left to the tilt: mostly those the flat view has, and measured, fetching them ahead made
// a tilt no faster on a good connection, for some 2 MB at every place the map settles.
/** Tiles fetched at once, so the map's own requests come first. */
const PARALLEL = 2;
/** From this zoom (closer, the area is small enough to fetch). */
const FROM_ZOOM = 12;
/** How many zoom levels coarser than the map MapLibre draws the terrain near the middle. */
const TERRAIN_DOWN = 1;
/** The terrain's coarse tile, of this zoom, which MapLibre asks for at every first tilt (measured: 5/16/11 for all of
 *  Switzerland, 0.2 MB). */
const COARSE_TERRAIN = 5;
/** How many tiles further the way the map faces the lower zoom's tiles reach (a tilted view looks that way). */
const AHEAD = 2;

const done = new Set<string>(); // fetched (or on their way) in this visit
const queue: string[] = [];
let active = 0;
let lastArea = '';

/** The data saver is on, or the connection is slow (as the browser tells: Chrome on Android does, Safari not): nothing
 *  is fetched ahead, a tilt fetches what it needs itself (some 0.7–1.1 MB) instead of every place the map settles at. */
function saving(): boolean {
  const c = (navigator as { connection?: { saveData?: boolean; effectiveType?: string } }).connection;
  return !!c && (!!c.saveData || /^(slow-2g|2g|3g)$/.test(c.effectiveType ?? ''));
}

function pump() {
  while (active < PARALLEL && queue.length) {
    const url = queue.shift()!;
    active++;
    fetch(url, { priority: 'low', credentials: 'omit' } as RequestInit)
      .then((r) => r.arrayBuffer(), () => null)
      .catch(() => null)
      .finally(() => { active--; pump(); });
  }
}

/** The ids of the sources the map's layers draw from (the terrain's among them, by its shading), in the order of
 *  the layers: not by getStyle(), which copies the whole style. */
function drawnSources(): Set<string> {
  const ids = new Set<string>();
  for (const id of map.getLayersOrder()) {
    const source = map.getLayer(id)?.source;
    if (source) ids.add(source);
  }
  return ids;
}
/** The way the map faces, in tiles: AHEAD tiles east (x, west when negative) and south (y, north when negative),
 *  rounded to whole ones. */
function facing(): [x: number, y: number] {
  const b = map.getBearing() * Math.PI / 180;
  return [Math.round(AHEAD * Math.sin(b)), Math.round(-AHEAD * Math.cos(b))];
}

/** The terrain tiles (their addresses) the first tilted view round the map's middle draws, in the order they are
 *  fetched: the coarse tile, the 3 × 3 round the middle, the tiles one zoom lower under those and ahead. */
function areaTiles(): { key: string; urls: string[] } | null {
  const zoom = map.getZoom();
  if (zoom < FROM_ZOOM) return null;
  const at: LngLat = [map.getCenter().lng, map.getCenter().lat];
  const ahead = facing();
  const urls: string[] = [];
  let key = `${ahead};`;
  for (const id of drawnSources()) {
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
      urls.push(tiles[(x + y) % tiles.length].replace('{z}', String(tz)).replace('{x}', String(x)).replace('{y}', String(y))); // (as MapLibre picks among a source's servers)
    };
    const [cx, cy] = tileOf(at, z);
    key += `${id}/${z}/${cx}/${cy};`;
    if (COARSE_TERRAIN >= minzoom && COARSE_TERRAIN < z) add(COARSE_TERRAIN, ...tileOf(at, COARSE_TERRAIN));
    for (let dx = -1; dx <= 1; dx++) for (let dy = -1; dy <= 1; dy++) add(z, cx + dx, cy + dy);
    if (z - 1 < minzoom) continue;
    const x0 = cx - 1 + Math.min(0, ahead[0]), x1 = cx + 1 + Math.max(0, ahead[0]);
    const y0 = cy - 1 + Math.min(0, ahead[1]), y1 = cy + 1 + Math.max(0, ahead[1]);
    for (let x = Math.floor(x0 / 2); x <= Math.floor(x1 / 2); x++) for (let y = Math.floor(y0 / 2); y <= Math.floor(y1 / 2); y++) add(z - 1, x, y);
  }
  return { key, urls };
}

/** The place and style last looked at: the map is idle after every frame drawn at rest. */
let lastPlace = '', styles = 0;

function warmArea() {
  if (map.isMoving() || saving()) return;
  const zoom = Math.floor(map.getZoom()), { lng, lat } = map.getCenter();
  const place = `${styles}/${zoom}/${tileKey([lng, lat], zoom)}/${facing()}`; // (turned, the strip ahead is another)
  if (place === lastPlace) return;
  lastPlace = place;
  const area = areaTiles();
  if (!area || area.key === lastArea) return;
  lastArea = area.key;
  // a new place: what still waited for the last one is not needed now (and may be fetched again later)
  for (const url of queue) done.delete(url);
  queue.length = 0;
  for (const url of area.urls) if (!done.has(url)) { done.add(url); queue.push(url); }
  pump();
}

/** Starts fetching the area round wherever the map settles (terrain.ts, once the map is warm). */
function startAreaCache() {
  map.on('styledata', () => { styles++; }); // (a new style or view may have other sources)
  map.on('idle', warmArea);
  warmArea();
}
