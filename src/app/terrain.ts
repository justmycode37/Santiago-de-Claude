// ---------- The tilted map: the land in 3D and glass stations (docs/map-terrain.md) ----------
// Tilted (a double tap, two fingers under way, the follow camera), the map shows the land's real shape: hills,
// valleys and mountains from a terrain model, with relief shading. No building stands up except train stations, as
// glass volumes (xray.ts).
//
// So that a tilt is instant, everything it needs is ready before it and nothing about the map's style changes
// during it, only the camera moves and the terrain is switched on. The terrain model's tiles are kept loaded all the
// time (by the relief shading layer, too faint to see on the light map), so the land is there from the first frame of
// a tilt; the stations' code, their glass (built in a worker, ghost-build.ts) and the tiles a tilted view of the area
// will need (below) are ready before it too. The terrain is switched off again once the map has lain flat for
// a few seconds: drawing the map onto it costs every frame, and seen from straight above it changes nothing.
//
// Tilted, MapLibre draws the flat map into a texture per terrain tile and lays those over the land (its drape). Most
// of a tilted frame's cost on a phone is that drawing, so it is kept small: one run of draped layers (oneDrapeRun),
// drapes of 512 px (drapeLean), textures kept for the next gesture (leanPainter), and the terrain model's tiles not
// loaded again at the tilt (setTerrain).
import type * as maplibregl from 'maplibre-gl';
import { map } from './map.ts';
import { load } from '../lazy.ts';
import type { Theme } from '../theme.ts';

const DEM = 'terrain-dem';
const SHADE = 'terrain-shade';
/** Mapterhorn's open terrain tiles (Terrarium): swissALTI3D in Switzerland. */
const DEM_SOURCE: maplibregl.RasterDEMSourceSpecification = {
  type: 'raster-dem', tiles: ['https://tiles.mapterhorn.com/{z}/{x}/{y}.webp'], encoding: 'terrarium', tileSize: 512,
  maxzoom: 13, // about 6 m a pixel: enough for the land's shape; the map's own detail lies on it
  attribution: '<a href="https://mapterhorn.com/attribution">© Mapterhorn</a> · swissALTI3D © swisstopo',
};
/** A little more than true heights: Swiss towns lie on gentle slopes that would read as flat. */
const EXAGGERATION = 1.3;
/** How many more tiles a tilted view may load than a flat one (MapLibre's own is 3): fewer, so a tilt has less to
 *  fetch, decode and draw; the far ones come a zoom level coarser. */
const TILT_TILES = 1.6;
/** How long (ms) the map lies flat before its terrain is switched off. */
const FLAT_OFF = 10000;
/** How long (ms) after the map first settles the tilted map's parts are made ready: not while the first tiles come. */
const WARM_AFTER = 1500;
/** From this zoom the ghost stations may show (station-ghost.ts fades them in from there). */
export const GHOST_ZOOM = 14.3;

let terrainOn = false;

/** The map is tilted (and has its terrain). */
export const tilted = () => terrainOn && map.getPitch() > 3;

/** 0 below `from` … 1 above `to`, smoothly in between. */
export function ramp(value: number, from: number, to: number): number {
  const t = Math.min(1, Math.max(0, (value - from) / (to - from)));
  return t * t * (3 - 2 * t);
}

/** Puts the terrain into a style the map is about to get (map-view.ts): the terrain model, its shading under the
 *  roads, and the terrain itself once it is on. */
export function terrainStyle(style: maplibregl.StyleSpecification, theme: Theme, view: string) {
  style.sources[DEM] = DEM_SOURCE;
  // Relief shading from the terrain model, shown only on the dark map, which leaves swisstopo's own relief out: the
  // light map has that (a cheap fill), and the aerial images have their own shadows. Elsewhere it is there too, too
  // faint to see: it keeps the terrain model's tiles loaded, so a tilt has the land at once (switching the terrain on
  // reloads them, and MapLibre draws with the tiles it has meanwhile). Over the land, under roads, water outlines and
  // names; from the terrain's own source (its tiles are decoded once, for both).
  const shown = theme === 'dark' && view !== 'satellite';
  let at = style.layers.findIndex((l) => l.type === 'line' || l.type === 'symbol');
  if (at < 0) at = style.layers.length;
  style.layers.splice(at, 0, {
    id: SHADE, type: 'hillshade', source: DEM,
    paint: {
      'hillshade-exaggeration': shown ? 0.38 : 0.001,
      'hillshade-shadow-color': '#000006',
      'hillshade-highlight-color': '#55627e',
      'hillshade-accent-color': '#0b0f18',
      'hillshade-illumination-anchor': 'viewport',
    },
  });
  oneDrapeRun(style);
  if (terrainOn) style.terrain = { source: DEM, exaggeration: EXAGGERATION };
}

/** MapLibre drapes each run of draped layers on its own: a label between two of them starts a new run, with a texture
 *  of its own for every tile and a pass of its own over the terrain every frame. So the draped layers that lie over a
 *  label (the base map's hazard areas, the add-ons' areas and lines) are put under the first label, in their order:
 *  one run. The layers that are not draped but must lie over the route (the glass stations, the tunnel icons) go over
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

/** Switches the terrain on (once: it stays), and loads the x-ray parts. */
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

// The parts of MapLibre the lean drape changes (none of them has an option; the app pins its version, package.json)
interface Internals {
  painter: {
    renderToTexture: { rttSize: number } | null;
    context: { extTextureFilterAnisotropicMax?: number };
    _rttObjectRecyclePool?: { texture: { destroy(): void } }[];
    clearRTTPool(): void;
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
 *  textures kept from one gesture to the next (KEEP_DRAPES), less anisotropic filtering (ANISOTROPY). */
const leanPainters = new WeakSet<object>();
function leanPainter() {
  const p = internals().painter;
  if (!p || leanPainters.has(p)) return;
  leanPainters.add(p);
  const max = p.context.extTextureFilterAnisotropicMax;
  if (typeof max === 'number') p.context.extTextureFilterAnisotropicMax = Math.min(max, ANISOTROPY);
  const pool = p._rttObjectRecyclePool;
  if (!Array.isArray(pool) || typeof p.clearRTTPool !== 'function') return;
  const clear = p.clearRTTPool.bind(p);
  // (MapLibre clears the pool at every frame at rest, and all of it when the terrain goes: then it still does)
  p.clearRTTPool = () => {
    if (!map.terrain) clear();
    else while (pool.length > KEEP_DRAPES) pool.shift()!.texture.destroy();
  };
}

/** Fewer tiles in a tilted view, for every source of the map's style (a new style has new sources). */
function fewerTiles() {
  try { map.setSourceTileLodParams(9.314, TILT_TILES); } catch (e) { /* no style yet */ }
}

/** Switches the terrain on or off (it is off on a map that has lain flat for FLAT_OFF ms: drawing the map onto it
 *  costs every frame, and seen from straight above it changes nothing). */
function setTerrain(on: boolean) {
  if (on === terrainOn) return;
  // MapLibre loads all the terrain model's tiles again when the terrain comes on (and each one that comes draws the
  // drapes over it again). The relief shading has them loaded already, so that is skipped
  let dem: { reload(): void; getIds(): string[] } | undefined, reload: (() => void) | undefined;
  try {
    // (no style while the phone has taken the map's WebGL away)
    dem = on ? internals().style?.tileManagers[DEM] : undefined;
    reload = dem?.reload;
    if (dem && reload && dem.getIds().length) dem.reload = () => {};
    map.setTerrain(on ? { source: DEM, exaggeration: EXAGGERATION } : null);
    terrainOn = on;
  } catch (e) { /* no style with the terrain yet: the next settle tries again */ } finally {
    if (dem && reload) dem.reload = reload;
  }
}
function warm() {
  setTerrain(true);
  xray();
}
// The first frame drawn on the terrain compiles the terrain's version of every layer's shaders: up to a second on a
// phone, in the middle of the first tilt. So it is drawn once ahead, while the map lies still: the terrain on for a
// frame, then off again (MapLibre keeps the shaders it has compiled).
function compileAhead() {
  if (terrainOn || map.isMoving()) return;
  setTerrain(true);
  map.once('render', () => requestAnimationFrame(() => { if (map.getPitch() <= 0.5 && !map.isMoving()) setTerrain(false); }));
}
// off once the map has lain flat for a while (not at once: tilting again soon after needs no switching back)
let flatTimer: ReturnType<typeof setTimeout> | undefined;
function flatLater() {
  clearTimeout(flatTimer);
  if (map.getPitch() > 0.5) return;
  flatTimer = setTimeout(() => { if (map.getPitch() <= 0.5 && !map.isMoving()) setTerrain(false); }, FLAT_OFF);
}

// The tilted map's extras (glass stations, road tunnel icons): loaded with the terrain, before they are needed
let xrayP: Promise<unknown> | null = null;
function xray() {
  xrayP ||= load(import.meta.url, () => import('./xray.ts')).then((m) => m.start())
    .catch((e: unknown) => { xrayP = null; console.warn(e); });
}

/** What this part of the page does when it starts (main.ts calls it, in the order the parts start). */
export function start() {
  // a tilt before it was warm: at once
  map.on('pitchstart', () => { clearTimeout(flatTimer); warm(); });
  map.on('moveend', flatLater);
  map.on('terrain', drapeLean); // (a new terrain: MapLibre's own drape and grid)
  leanPainter();
  map.on('zoomend', meshDetail);
  map.on('style.load', fewerTiles);
  // ready shortly after the map first settles with its real style
  const settle = () => {
    if (!map.getSource(DEM)) return;
    map.off('idle', settle);
    fewerTiles();
    // the tilted map's parts ready (its code, the stations near, the area's tiles); the terrain waits for a tilt
    setTimeout(() => { xray(); startAreaCache(); if (map.getPitch() > 0.5) setTerrain(true); else compileAhead(); }, WARM_AFTER);
  };
  map.on('idle', settle);
}

// ---- The local area, fetched ahead of a tilt (docs/map-terrain.md) ----
// Tilted, the map sees much further than flat: towards the horizon it needs tiles of lower zooms it has not loaded,
// and the terrain under all of it. So whenever the map settles somewhere new, the tiles a tilted view of this place
// would need, in every direction, are fetched quietly in the background: those of the base map and of the terrain,
// the 3 × 3 around the middle at the map's zoom and the two below it. The service worker keeps them (src/sw/sw.ts),
// so a tilt draws from the device instead of waiting on the network; MapLibre still reads them, but nothing is fetched.
/** Tiles fetched at once, so the map's own requests come first. */
const PARALLEL = 2;
/** From this zoom (closer, the area is small enough to fetch). */
const FROM_ZOOM = 12;
/** Zoom levels below the map's own, for the base map and (coarser, it is drawn from lower zooms) the terrain. */
const LEVELS = [0, 1, 2], TERRAIN_LEVELS = [1, 2, 3];

const done = new Set<string>(); // fetched (or on their way) in this visit
const queue: string[] = [];
let active = 0;
let lastArea = '';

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

/** The tiles (their addresses) a tilted view round the map's middle would need, of each of the map's tiled sources. */
function areaTiles(): { key: string; urls: string[] } | null {
  const zoom = map.getZoom();
  if (zoom < FROM_ZOOM) return null;
  const { lng, lat } = map.getCenter();
  const urls: string[] = [];
  let key = '';
  for (const [id, src] of Object.entries(map.getStyle().sources)) {
    if ((src.type !== 'vector' && src.type !== 'raster-dem') || !('tiles' in src) || !src.tiles?.length) continue;
    const tileSize = 'tileSize' in src && src.tileSize ? src.tileSize : 512;
    const top = Math.floor(zoom + Math.log2(512 / tileSize));
    for (const down of src.type === 'raster-dem' ? TERRAIN_LEVELS : LEVELS) {
      const z = Math.min(src.maxzoom ?? 22, top - down);
      if (z < (src.minzoom ?? 0)) continue;
      const n = 2 ** z;
      const cx = Math.floor((lng + 180) / 360 * n);
      const cy = Math.floor((1 - Math.log(Math.tan(lat * Math.PI / 180) + 1 / Math.cos(lat * Math.PI / 180)) / Math.PI) / 2 * n);
      if (down === 0) key += `${id}/${z}/${cx}/${cy};`;
      for (let dx = -1; dx <= 1; dx++) for (let dy = -1; dy <= 1; dy++) {
        const x = (cx + dx + n) % n, y = cy + dy;
        if (y < 0 || y >= n) continue;
        const t = src.tiles[(x + y) % src.tiles.length]; // (as MapLibre picks among a source's servers)
        urls.push(t.replace('{z}', String(z)).replace('{x}', String(x)).replace('{y}', String(y)));
      }
    }
  }
  return { key, urls };
}

/** The place and style last looked at: the map is idle after every frame drawn at rest, and listing the area's tiles
 *  reads the whole style. */
let lastPlace = '', styles = 0;

function warmArea() {
  if (map.isMoving()) return;
  const zoom = Math.floor(map.getZoom()), { lng, lat } = map.getCenter(), n = 2 ** zoom;
  const place = `${styles}/${zoom}/${Math.floor((lng + 180) / 360 * n)}/${Math.floor((1 - Math.asinh(Math.tan(lat * Math.PI / 180)) / Math.PI) / 2 * n)}`;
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
