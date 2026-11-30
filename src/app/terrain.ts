// ---------- The tilted map: the land in 3D, and train stations as ghosts (docs/map-terrain.md) ----------
// Flat, the map is the plain swisstopo map. As soon as it tilts (a double tap, two fingers under way, the follow
// camera), the ground takes its real shape: hills, valleys and mountains from a terrain model, with relief shading
// that fades in with the tilt. No building stands up except train stations, drawn as ghosts, outside and in
// (station-ghost.ts, loaded the first time it is needed).
//
// The terrain is switched on the moment the tilt begins and off once the map lies flat again: seen from straight
// above it would change nothing, and drawing the map onto the terrain costs every frame. Seen nearly flat, the land
// barely stands up, so it grows with the tilt and nothing jumps.
import type * as maplibregl from 'maplibre-gl';
import { map } from './map.ts';
import { load } from '../lazy.ts';
import type { Theme } from '../theme.ts';

const DEM = 'terrain-dem';
export const SHADE = 'terrain-shade';
/** Mapterhorn's open terrain tiles (Terrarium): swissALTI3D in Switzerland. */
const DEM_SOURCE: maplibregl.RasterDEMSourceSpecification = {
  type: 'raster-dem', tiles: ['https://tiles.mapterhorn.com/{z}/{x}/{y}.webp'], encoding: 'terrarium', tileSize: 512,
  maxzoom: 13, // about 6 m a pixel: enough for the land's shape; the map's own detail lies on it
  attribution: '<a href="https://mapterhorn.com/attribution">© Mapterhorn</a> · swissALTI3D © swisstopo',
};
/** A little more than true heights: Swiss towns lie on gentle slopes that would read as flat. */
const EXAGGERATION = 1.3;
/** Tilts (degrees) between which the relief shading fades in. */
const SHADE_FROM = 3, SHADE_TO = 30;
/** From this zoom the ghost stations may show (station-ghost.ts fades them in from there). */
export const GHOST_ZOOM = 14.3;

let on = false; // the terrain is on: the map is tilted (or was until its glide ends)

/** The map is tilted (and so has its terrain). */
export const tilted = () => on;

/** 0 below `from` … 1 above `to`, smoothly in between. */
export function ramp(value: number, from: number, to: number): number {
  const t = Math.min(1, Math.max(0, (value - from) / (to - from)));
  return t * t * (3 - 2 * t);
}
/** 0 flat … 1 fully tilted: how strongly the relief shading shows. */
const tiltFade = (pitch = map.getPitch()) => ramp(pitch, SHADE_FROM, SHADE_TO);

/** How strong the relief shading is once the map is fully tilted (the aerial images have their own shadows). */
let shadeMax = 0.32;
const shadePaint = (theme: Theme): maplibregl.HillshadeLayerSpecification['paint'] => ({
  'hillshade-exaggeration': shadeMax * tiltFade(),
  'hillshade-shadow-color': theme === 'dark' ? '#000006' : '#47506a',
  'hillshade-highlight-color': theme === 'dark' ? '#55627e' : '#ffffff',
  'hillshade-accent-color': theme === 'dark' ? '#0b0f18' : '#5b6478',
  'hillshade-illumination-anchor': 'viewport',
});

/** Puts the terrain into a style the map is about to get (map-view.ts): the terrain model, its shading under the
 *  roads, and the terrain itself while the map is tilted. */
export function terrainStyle(style: maplibregl.StyleSpecification, theme: Theme, view: string) {
  style.sources[DEM] = DEM_SOURCE;
  style.sources[DEM + '-shade'] = DEM_SOURCE; // (a source of its own: MapLibre shades better from one the terrain does not use)
  shadeMax = view === 'satellite' ? 0.15 : theme === 'dark' ? 0.45 : 0.32;
  // over the land and its own relief shading, under roads, water outlines and names
  let at = style.layers.findIndex((l) => l.type === 'line' || l.type === 'symbol');
  if (at < 0) at = style.layers.length;
  style.layers.splice(at, 0, { id: SHADE, type: 'hillshade', source: DEM + '-shade', layout: { visibility: on ? 'visible' : 'none' }, paint: shadePaint(theme) });
  if (on) style.terrain = { source: DEM, exaggeration: EXAGGERATION };
}

function setOn(value: boolean) {
  if (on === value) return;
  try {
    map.setTerrain(value ? { source: DEM, exaggeration: EXAGGERATION } : null);
    if (map.getLayer(SHADE)) map.setLayoutProperty(SHADE, 'visibility', value ? 'visible' : 'none');
  } catch (e) {
    return; // no style yet (or not this one): the next style has it, by `on`
  }
  on = value;
  if (on) ghosts();
}

// The ghost stations: their code is loaded the first time the map is tilted close enough for them
let ghostsP: Promise<unknown> | null = null;
function ghosts() {
  if (ghostsP || !on || map.getZoom() < GHOST_ZOOM - 1) return;
  ghostsP = load(import.meta.url, () => import('./station-ghost.ts')).then((m) => m.start())
    .catch((e: unknown) => { ghostsP = null; console.warn(e); });
}

/** What this part of the page does when it starts (main.ts calls it, in the order the parts start). */
export function start() {
  // the terrain is there from the first moment of a tilt, so the land rises with it
  map.on('pitchstart', () => setOn(true));
  map.on('pitch', () => {
    const pitch = map.getPitch();
    if (pitch > 0.5) setOn(true);
    if (on && map.getLayer(SHADE)) map.setPaintProperty(SHADE, 'hillshade-exaggeration', shadeMax * tiltFade(pitch));
  });
  // and gone once the map lies flat again
  map.on('moveend', () => {
    if (map.getPitch() <= 0.5) setOn(false);
    else { setOn(true); ghosts(); }
  });
}
