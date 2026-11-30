// ---------- The tilted map: the land in 3D and glass stations (docs/map-terrain.md) ----------
// Tilted (a double tap, two fingers under way, the follow camera), the map shows the land's real shape: hills,
// valleys and mountains from a terrain model, with relief shading. No building stands up except train stations, as
// glass volumes (xray.ts).
//
// So that a tilt is instant, everything it needs is ready before it and nothing about the map's style changes
// during it, only the camera moves and the terrain is switched on. The terrain model's tiles are kept loaded all the
// time (by the relief shading layer, too faint to see on the light map), so the land is there from the first frame of
// a tilt; the stations' code, their glass (built in a worker, ghost-build.ts) and the tiles a tilted view of the area
// will need (area-cache.ts) are ready before it too. The terrain is switched off again once the map has lain flat for
// a few seconds: drawing the map onto it costs every frame, and seen from straight above it changes nothing.
import type * as maplibregl from 'maplibre-gl';
import { map } from './map.ts';
import { load } from '../lazy.ts';
import { startAreaCache } from './area-cache.ts';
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
  if (terrainOn) style.terrain = { source: DEM, exaggeration: EXAGGERATION };
}

/** Switches the terrain on (once: it stays), and loads the x-ray parts. */
/** How finely the terrain is drawn: a grid of this many squares a tile side (MapLibre's own is 128, some 33 000
 *  triangles a tile, drawn three times a frame). The terrain model has about 6 m a pixel and is scaled up at street
 *  level, so close in a coarse grid looks the same: 32 from MESH_ZOOM, 64 further out, where mountains need more. */
const MESH_FAR = 64, MESH_NEAR = 32, MESH_ZOOM = 15;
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

/** Fewer tiles in a tilted view, for every source of the map's style (a new style has new sources). */
function fewerTiles() {
  try { map.setSourceTileLodParams(9.314, TILT_TILES); } catch (e) { /* no style yet */ }
}

/** Switches the terrain on or off (it is off on a map that has lain flat for FLAT_OFF ms: drawing the map onto it
 *  costs every frame, and seen from straight above it changes nothing). */
function setTerrain(on: boolean) {
  if (on === terrainOn) return;
  try {
    map.setTerrain(on ? { source: DEM, exaggeration: EXAGGERATION } : null);
    terrainOn = on;
  } catch (e) { /* no style with the terrain yet: the next settle tries again */ }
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
  map.on('terrain', meshDetail); // (a new terrain: MapLibre's own grid)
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
