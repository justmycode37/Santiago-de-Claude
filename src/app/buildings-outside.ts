// 3D fill-extrusion buildings outside CH/LI from OpenMapTiles `building` layer (docs/map-terrain.md), fading in with pitch/zoom.
import type * as maplibregl from 'maplibre-gl';
import { map } from './map.ts';
import { overDraped, ramp } from './terrain.ts';
import { LAYER as SWISS_BUILDINGS } from './buildings.ts';
import { OUTSIDE_SOURCE } from '../map-outside-source.ts';
import { currentTheme } from '../theme.ts';
import { SETTINGS } from '../settings.ts';

export const LAYER = 'buildings-outside';
const MIN_ZOOM = 15, FLAT = 3, RISEN = 16; // matches Swiss buildings.ts zoom/tilt ramp
const COLOR = { light: '#ece9e4', dark: '#3b404d' } as const;
const layer = (): maplibregl.FillExtrusionLayerSpecification => ({
  id: LAYER, type: 'fill-extrusion', source: OUTSIDE_SOURCE, 'source-layer': 'building', minzoom: MIN_ZOOM - 0.5,
  filter: ['!=', ['get', 'hide_3d'], true], layout: { visibility: 'none' }, // skip building outlines duplicated by parts
  paint: {
    'fill-extrusion-color': COLOR[currentTheme()], 'fill-extrusion-height': ['coalesce', ['get', 'render_height'], 0],
    'fill-extrusion-base': ['coalesce', ['get', 'render_min_height'], 0], 'fill-extrusion-opacity': 0,
    'fill-extrusion-opacity-transition': { duration: 0, delay: 0 },
  },
});
const risen = () => (SETTINGS.prefs().buildings3d ? ramp(map.getPitch(), FLAT, RISEN) * ramp(map.getZoom(), MIN_ZOOM - 0.5, MIN_ZOOM + 0.5) : 0);

let shown = -1;
function sync() {
  try {
    if (!map.getLayer(LAYER)) return;
    const now = Math.round(risen() * 20) / 20; // stepped opacity (1 = direct draw)
    if (now === shown) return;
    shown = now;
    map.setLayoutProperty(LAYER, 'visibility', now > 0 ? 'visible' : 'none', { validate: false });
    if (now > 0) map.setPaintProperty(LAYER, 'fill-extrusion-opacity', now, { validate: false });
  } catch { /* style still loading */ }
}
/** Insert below Swiss 3D buildings (and glass stations/labels) once outside source and route exist. */
function addLayer() {
  try {
    if (!map.getSource(OUTSIDE_SOURCE) || !map.getSource('route')) return;
    if (!map.getLayer(LAYER)) { map.addLayer(layer(), map.getLayer(SWISS_BUILDINGS) ? SWISS_BUILDINGS : overDraped(LAYER)); shown = -1; }
    sync();
  } catch { /* style still loading */ }
}
export function start() {
  map.on('styledata', addLayer); map.on('pitch', sync); map.on('zoom', sync);
  SETTINGS.onChange((patch) => { if ('buildings3d' in patch) sync(); });
  addLayer();
}
