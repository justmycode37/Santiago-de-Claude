// ---------- Journey (public transport and walks, planned by the Kante engine: src/engine-journey.ts) ----------
import { map } from './map.ts';
import { journeyRailParts, stepFeatures } from './journey-steps.ts';
import { DrawnLines, railPortals, rideTunnelParts } from '../live-lines.ts';
import { journey } from './state.ts';
import type { Theme } from '../theme.ts';

// ---------------------------------------------------------------- the route on the map

/** What a feature of the 'route' source says: the layers of routeLayers() filter and paint by it. */
export interface RouteFeatureProps {
  /** ride, walk: a line; stop: a stop of a ride; sign: where a ride is boarded; lvl: a floor change; pin: the start;
   *  wcov: a covered stretch of a walk (arcade, passage, underpass, indoors); door: the door a walk ends at. */
  kind: 'ride' | 'walk' | 'stop' | 'sign' | 'lvl' | 'pin' | 'wcov' | 'door' | 'depth' | 'portal';
  under?: boolean;
  band?: number;
  /** The step it belongs to (its index in journeySteps). */
  step: number;
  /** Already behind you: drawn faded. */
  done?: boolean;
  /** ride, stop: the line's colour on the light and on the dark map. */
  color?: string;
  dcolor?: string;
  /** stop: the last one of its ride. */
  end?: boolean;
  /** sign, lvl, pin: the sprite (sprites.ts), without the theme. */
  img?: string;
  sort?: number;
  /** walk: a straight line, not a routed path (drawn dashed, without arrows). */
  approx?: boolean;
}
export type RouteFeature = GeoJSON.Feature<GeoJSON.LineString | GeoJSON.Point, RouteFeatureProps>;
export type RouteCollection = GeoJSON.FeatureCollection<GeoJSON.LineString | GeoJSON.Point, RouteFeatureProps>;
/** The journey's map layers: the lines go under the map's labels, the points and signs on top. */
export interface RouteLayers { below: maplibregl.LayerSpecification[]; above: maplibregl.LayerSpecification[] }

export const ROUTE_FC: RouteCollection = { type: 'FeatureCollection', features: [] };
export const journeyEl = document.getElementById('journey')!;
export const jHead = document.getElementById('jHead')!;
export const jBody = document.getElementById('jBody')!;
export const jFoot = document.getElementById('jFoot')!;
export const jHandle = document.getElementById('jHandle')!;

// ---- The journey on the map, drawn like the Kante app (nikitas-implementation): rides in their line colour
//      with a casing, a stop circle at every stop, walks as a yellow band with arrows, a sign where you board ----
export const WALK = '#FFD34B';
const WALK_EDGE = '#14161A';
const stepOpacity = (dim: number, on = 1): number | maplibregl.ExpressionSpecification => (journey.overview ? on : ['case', ['==', ['get', 'step'], journey.step], on, dim]);
// …and the part of the trip already behind you fades
const routeOpacity = (dim: number, on = 1): maplibregl.ExpressionSpecification => ['*', ['case', ['==', ['get', 'done'], true], .35, 1], stepOpacity(dim, on)];

// → { below: lines (under the map's labels), above: points and signs }
const depthBands = [1, 2, 3, 4, 5, 6, 7, 8];
function depthOffset(band: number, pitch: number): [number, number] {
  return [0, band * 1.65 * Math.sin(pitch * Math.PI / 180)];
}
export function routeLayers(theme: Theme): RouteLayers {
  const dark = theme === 'dark';
  const casing = dark ? '#0B0D10' : '#FFFFFF';
  const zoomW = (a: number, b: number): maplibregl.ExpressionSpecification => ['interpolate', ['linear'], ['zoom'], 10, a, 17, b];
  const kind = (k: RouteFeatureProps['kind']): maplibregl.ExpressionSpecification => ['==', ['get', 'kind'], k];
  // walks drawn as routed paths, and the straight lines no router found a way for (drawn dashed, without arrows)
  const walkRouted: maplibregl.ExpressionSpecification = ['all', ['==', ['get', 'kind'], 'walk'], ['!', ['has', 'approx']]];
  const walkGuess: maplibregl.FilterSpecification = ['all', ['==', ['get', 'kind'], 'walk'], ['has', 'approx']];
  const round: maplibregl.LineLayerSpecification['layout'] = { 'line-cap': 'round', 'line-join': 'round' };
  const img: maplibregl.ExpressionSpecification = ['concat', ['get', 'img'], '|' + theme];
  const surface = (f: maplibregl.ExpressionSpecification): maplibregl.FilterSpecification => ['all', f, ['!', ['has', 'under']]];
  const belowGround = (f: maplibregl.ExpressionSpecification): maplibregl.FilterSpecification => ['all', f, ['==', ['get', 'under'], true]];
  const fixed = { 'icon-allow-overlap': true, 'icon-ignore-placement': true };
  return {
    below: [
      { id: 'route-ride-casing', type: 'line', source: 'route', filter: kind('ride'), layout: round,
        paint: { 'line-color': casing, 'line-width': zoomW(5, 10), 'line-opacity': routeOpacity(.5) } },
      { id: 'route-ride', type: 'line', source: 'route', filter: surface(kind('ride')), layout: round,
        paint: { 'line-color': ['get', dark ? 'dcolor' : 'color'], 'line-width': zoomW(3, 6), 'line-opacity': routeOpacity(.4) } },
      { id: 'route-ride-tunnel', type: 'line', source: 'route', filter: belowGround(kind('ride')), layout: { 'line-join': 'round' },
        paint: { 'line-color': ['get', dark ? 'dcolor' : 'color'], 'line-width': zoomW(3, 6), 'line-dasharray': [2, 1], 'line-opacity': routeOpacity(.32, .76) } },
      ...depthBands.map((band): maplibregl.LineLayerSpecification => ({
        id: 'route-depth-' + band, type: 'line', source: 'route', minzoom: 15, filter: ['==', ['get', 'band'], band], layout: round,
        paint: { 'line-width': zoomW(4, 9), 'line-color': ['case', ['get', 'under'], dark ? '#8997A8' : '#384151', '#717784'],
          'line-translate-anchor': 'viewport', 'line-translate-transition': { duration: 0 }, 'line-translate': depthOffset(band, map.getPitch()), 'line-opacity': routeOpacity(.15, .45) },
      })),
      { id: 'route-walk-casing', type: 'line', source: 'route', filter: walkRouted, layout: round,
        paint: { 'line-color': WALK_EDGE, 'line-width': zoomW(5, 10.5), 'line-opacity': routeOpacity(.3, .75) } },
      { id: 'route-walk', type: 'line', source: 'route', filter: surface(walkRouted), layout: round,
        paint: { 'line-color': WALK, 'line-width': zoomW(3.5, 8), 'line-opacity': routeOpacity(.4) } },
      { id: 'route-walk-tunnel', type: 'line', source: 'route', filter: belowGround(walkRouted), layout: { 'line-join': 'round' },
        paint: { 'line-color': '#FFE199', 'line-width': zoomW(3.5, 8), 'line-dasharray': [2.5, .85], 'line-opacity': routeOpacity(.4) } },
      // no walking route found: a straight line, dashed, so it does not look like a path to follow
      { id: 'route-walk-approx', type: 'line', source: 'route', filter: walkGuess,
        paint: { 'line-color': WALK, 'line-width': zoomW(3.5, 8), 'line-dasharray': [1, 1.2], 'line-opacity': routeOpacity(.4) } },
      // under arcades, through passages and underpasses, indoors: a dashed line down the middle of the walk
      { id: 'route-walk-covered', type: 'line', source: 'route', filter: kind('wcov'), minzoom: 15, layout: { 'line-join': 'round' },
        paint: { 'line-color': WALK_EDGE, 'line-width': zoomW(1, 2.2), 'line-dasharray': [2, 2], 'line-opacity': routeOpacity(.3, .8) } },
    ],
    above: [
      { id: 'route-walk-arrows', type: 'symbol', source: 'route', filter: walkRouted, minzoom: 14.5,
        layout: { ...fixed, 'symbol-placement': 'line', 'symbol-spacing': ['interpolate', ['linear'], ['zoom'], 14.5, 18, 18, 30],
                  'icon-image': 'arr|k|' + theme, 'icon-size': ['interpolate', ['linear'], ['zoom'], 14.5, .6, 17, 1],
                  'icon-rotation-alignment': 'map', 'icon-padding': 0 },
        paint: { 'icon-opacity': routeOpacity(.4) } },
      { id: 'route-stops', type: 'circle', source: 'route', filter: kind('stop'),
        paint: { 'circle-radius': ['interpolate', ['linear'], ['zoom'], 9, ['case', ['get', 'end'], 3, 0], 13, ['case', ['get', 'end'], 5, 2.5], 17, ['case', ['get', 'end'], 7, 4.5]],
                 'circle-color': casing, 'circle-stroke-color': ['get', dark ? 'dcolor' : 'color'], 'circle-stroke-width': ['case', ['get', 'end'], 3, 2],
                 'circle-opacity': routeOpacity(.4), 'circle-stroke-opacity': routeOpacity(.4) } },
      { id: 'route-portals', type: 'symbol', source: 'route', filter: kind('portal'), minzoom: 14,
        layout: { 'icon-image': img, 'icon-padding': 2 }, paint: { 'icon-opacity': routeOpacity(.4) } },
      // where the walk changes floor: which way, and to which level
      { id: 'route-lvl', type: 'symbol', source: 'route', filter: kind('lvl'), minzoom: 16,
        layout: { 'icon-image': img, 'icon-padding': 3, 'icon-anchor': 'left', 'icon-offset': [5, 0] }, paint: { 'icon-opacity': routeOpacity(.4) } },
      { id: 'route-pins', type: 'symbol', source: 'route', filter: kind('pin'), layout: { ...fixed, 'icon-image': img } },
      // the door the walk ends at
      { id: 'route-door', type: 'circle', source: 'route', filter: kind('door'), minzoom: 15,
        paint: { 'circle-radius': ['interpolate', ['linear'], ['zoom'], 15, 3.5, 18, 7], 'circle-color': WALK,
                 'circle-stroke-color': WALK_EDGE, 'circle-stroke-width': 2.5, 'circle-opacity': routeOpacity(.4), 'circle-stroke-opacity': routeOpacity(.4) } },
      // "Platform 7" / "Bay C" where you board
      { id: 'route-signs', type: 'symbol', source: 'route', filter: kind('sign'), minzoom: 13,
        layout: { ...fixed, 'icon-image': img, 'symbol-sort-key': ['get', 'sort'],
                  'icon-size': ['interpolate', ['linear'], ['zoom'], 14, .85, 16.6, 1, 18.5, 1.15] } },
    ],
  };
}

export function refreshRouteHighlight() {
  if (!map.getLayer('route-ride')) return;
  for (const band of depthBands) map.setPaintProperty('route-depth-' + band, 'line-opacity', routeOpacity(.15, .45));
  map.setPaintProperty('route-ride-tunnel', 'line-opacity', routeOpacity(.32, .76));
  map.setPaintProperty('route-walk-tunnel', 'line-opacity', routeOpacity(.4));
  for (const id of ['route-lvl', 'route-portals']) map.setPaintProperty(id, 'icon-opacity', routeOpacity(.4));
  map.setPaintProperty('route-ride-casing', 'line-opacity', routeOpacity(.5));
  map.setPaintProperty('route-ride', 'line-opacity', routeOpacity(.4));
  map.setPaintProperty('route-walk-casing', 'line-opacity', routeOpacity(.3, .75));
  map.setPaintProperty('route-walk', 'line-opacity', routeOpacity(.4));
  map.setPaintProperty('route-walk-approx', 'line-opacity', routeOpacity(.4));
  map.setPaintProperty('route-walk-covered', 'line-opacity', routeOpacity(.3, .8));
  map.setPaintProperty('route-door', 'circle-opacity', routeOpacity(.4));
  map.setPaintProperty('route-door', 'circle-stroke-opacity', routeOpacity(.4));
  map.setPaintProperty('route-walk-arrows', 'icon-opacity', routeOpacity(.4));
  map.setPaintProperty('route-stops', 'circle-opacity', routeOpacity(.4));
  map.setPaintProperty('route-stops', 'circle-stroke-opacity', routeOpacity(.4));
}

// The selected ride reads the transportation tiles already in the map, even with live vehicles off.
const base = 'base_v1.0.0';
// (by the engine's own mode: a category the page does not know, "RJ", still runs on rails)
const RAIL_MODES = new Set<KanteMode>(['rail', 'rack', 'tram', 'metro', 'funicular']);
let listening = false, active = false, hasDepth = false, timer = 0;
function railPaths() {
  return journey.steps.flatMap(st => st.type === 'ride' && st.path !== st.stops && st.s.legs.some(l => RAIL_MODES.has(l.line.mode)) ? [st.path] : []);
}
function refreshRails() {
  if (!active || timer || !railPaths().length) return;
  timer = window.setTimeout(() => {
    timer = 0;
    const paths = railPaths();
    if (!active || !paths.length) return;
    if (map.isMoving()) return; // moveend asks again once the follow camera settles
    const bounds = map.getBounds(), box = [bounds.getWest(), bounds.getSouth(), bounds.getEast(), bounds.getNorth()];
    const rails = new DrawnLines();
    let portals: LngLat[] = [];
    if (map.getZoom() >= 14 && map.getSource(base)) {
      const features = map.querySourceFeatures(base, { sourceLayer: 'transportation', filter: ['in', 'class', 'rail', 'transit'] });
      const tracks = features.flatMap(f => {
        const g = f.geometry, parts = g.type === 'MultiLineString' ? g.coordinates : g.type === 'LineString' ? [g.coordinates] : [];
        return parts.map(coords => ({ cls: f.properties.class, tunnel: f.properties.brunnel === 'tunnel', oneway: false, pts: coords as LngLat[] }));
      });
      rails.add('view', tracks);
      portals = railPortals(tracks);
    }
    for (const path of paths) journeyRailParts.set(path, rails.size ? rideTunnelParts(path, rails, box, portals) : [{ coords: path, under: false, portal: false }]);
    setRoute(stepFeatures(journey.steps));
  }, 120);
}
function syncDepth() {
  for (const band of depthBands) map.setPaintProperty('route-depth-' + band, 'line-translate', depthOffset(band, map.getPitch()));
}
export function setRoute(features: RouteFeature[]) {
  active = features.length > 0;
  const depth = features.some(f => f.properties.band);
  if (depth && !hasDepth && map.getLayer('route-depth-1')) syncDepth();
  hasDepth = depth;
  if (!listening) {
    listening = true;
    map.on('moveend', refreshRails);
    map.on('sourcedata', e => { if (e.sourceId === base && (e.tile || e.sourceDataType === 'content')) refreshRails(); });
    map.on('pitch', () => { if (hasDepth && map.getLayer('route-depth-1')) syncDepth(); });
  }
  if (features.length && railPaths().some(path => !journeyRailParts.has(path))) refreshRails();
  ROUTE_FC.features = features;
  const src = map.getSource<maplibregl.GeoJSONSource>('route');
  if (src) src.setData(ROUTE_FC);
}
