// ---------- The tilted map: the land in 3D, ghost stations and tunnels in x-ray (docs/map-terrain.md) ----------
// Tilted (a double tap, two fingers under way, the follow camera), the map shows the land's real shape: hills,
// valleys and mountains from a terrain model, with relief shading. No building stands up except train stations, as
// glass ghosts, and tunnels show inside the hills (xray.ts).
//
// So that a tilt starts at once, everything it needs is ready before it: the terrain is switched on shortly after
// the map first settles and stays on (seen from straight above it changes nothing; switching it on is what is slow:
// it rebuilds how the map is drawn and decodes the terrain tiles again), and the x-ray code and the stations' data
// load then too. During a tilt only the camera moves: the relief shading fades in or out once, as the map passes
// SHADE_AT, and the ghosts fade with the tilt in their own shader.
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
/** Past this tilt (degrees) the relief shading shows; it fades in or out over FADE ms. Flat, it is kept at a strength
 *  too faint to see (not 0): so the map has already prepared it, tile by tile, and a tilt only turns it up. */
const SHADE_AT = 8, FADE = 250, SHADE_HIDDEN = 0.001;
/** How long (ms) after the map first settles the terrain is switched on: not while the first tiles still come. */
const WARM_AFTER = 1500;
/** From this zoom the ghost stations may show (station-ghost.ts fades them in from there). */
export const GHOST_ZOOM = 14.3;

let terrainOn = false;
let shaded = false; // the relief shading shows (the map is tilted past SHADE_AT)
let shadeMax = 0.32; // how strong it is then (the aerial images have their own shadows)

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
  shadeMax = view === 'satellite' ? 0.15 : theme === 'dark' ? 0.45 : 0.32;
  // over the land and its own relief shading, under roads, water outlines and names. (From the terrain's own source:
  // its tiles are decoded once, for both.)
  let at = style.layers.findIndex((l) => l.type === 'line' || l.type === 'symbol');
  if (at < 0) at = style.layers.length;
  style.layers.splice(at, 0, {
    id: SHADE, type: 'hillshade', source: DEM, layout: { visibility: terrainOn ? 'visible' : 'none' },
    paint: {
      'hillshade-exaggeration': shaded ? shadeMax : SHADE_HIDDEN,
      'hillshade-exaggeration-transition': { duration: FADE, delay: 0 },
      'hillshade-shadow-color': theme === 'dark' ? '#000006' : '#47506a',
      'hillshade-highlight-color': theme === 'dark' ? '#55627e' : '#ffffff',
      'hillshade-accent-color': theme === 'dark' ? '#0b0f18' : '#5b6478',
      'hillshade-illumination-anchor': 'viewport',
    },
  });
  if (terrainOn) style.terrain = { source: DEM, exaggeration: EXAGGERATION };
}

/** Switches the terrain on (once: it stays), and loads the x-ray parts. */
function warm() {
  if (!terrainOn) {
    try {
      map.setTerrain({ source: DEM, exaggeration: EXAGGERATION });
      if (map.getLayer(SHADE)) map.setLayoutProperty(SHADE, 'visibility', 'visible');
      terrainOn = true;
    } catch (e) {
      return; // no style with the terrain yet: the next settle tries again
    }
  }
  xray();
}

function shade() {
  const want = map.getPitch() > SHADE_AT;
  if (want === shaded || !map.getLayer(SHADE)) return;
  shaded = want;
  map.setPaintProperty(SHADE, 'hillshade-exaggeration', shaded ? shadeMax : SHADE_HIDDEN);
}

// The x-ray parts (ghost stations, tunnels): loaded with the terrain, before they are needed
let xrayP: Promise<unknown> | null = null;
function xray() {
  xrayP ||= load(import.meta.url, () => import('./xray.ts')).then((m) => m.start())
    .catch((e: unknown) => { xrayP = null; console.warn(e); });
}

/** What this part of the page does when it starts (main.ts calls it, in the order the parts start). */
export function start() {
  // a tilt before it was warm: at once
  map.on('pitchstart', warm);
  map.on('pitch', shade);
  map.on('moveend', shade);
  // ready shortly after the map first settles with its real style
  const settle = () => {
    if (!map.getSource(DEM)) return;
    map.off('idle', settle);
    setTimeout(warm, WARM_AFTER);
  };
  map.on('idle', settle);
}
