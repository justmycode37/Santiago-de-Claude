// ---------- Journey (public transport and walks, planned by the Kante engine: src/engine-journey.ts) ----------
import { map, MAP_BOUNDS } from './map.ts';
import { journeyRailParts, stepFeatures, type JourneyStep } from './journey-steps.ts';
import { distM, lengthKm, tileLat, tileLng } from '../geo.ts';
import { DrawnLines, FILL_KM, railPortals, rideTunnelParts } from '../live-lines.ts';
import type { TileLine } from '../vector-lines.ts';
import { journey } from './state.ts';
import { SETTINGS } from '../settings.ts';
import type { Theme } from '../theme.ts';
import { Mode } from '../kante-api.ts';

// ---------------------------------------------------------------- the route on the map

/** What a feature of the 'route' source says: the layers of routeLayers() filter and paint by it. */
export interface RouteFeatureProps {
  /** ride, walk: a line; stop: a stop of a ride; sign: where a ride is boarded; lvl: a floor change; pin: the start;
   *  wcov: a covered stretch of a walk (arcade, passage, underpass, indoors); door: the door a walk ends at. */
  name?: string;
  next?: boolean;
  showAt?: number;
  alighting?: boolean;
  transfer?: boolean;
  edge?: string;
  dedge?: string;
  kind: 'ride' | 'walk' | 'stop' | 'sign' | 'lvl' | 'pin' | 'wcov' | 'door' | 'depth' | 'portal';
  under?: boolean;
  band?: number;
  /** The step it belongs to (its index in journeySteps). */
  step: number;
  /** Already behind you: drawn faded. */
  done?: boolean;
  /** The signed colour stays the same against either theme's casing. */
  color?: string;
  /** stop: the last one of its ride. */
  end?: boolean;
  /** sign, lvl, pin: the sprite (sprites.ts), without the theme. */
  img?: string;
  sort?: number;
  /** walk: a straight line, not a routed path (drawn dashed, without arrows). */
  approx?: boolean;
}
export type RouteFeature = GeoJSON.Feature<GeoJSON.LineString | GeoJSON.Point, RouteFeatureProps>;
type RouteCollection = GeoJSON.FeatureCollection<GeoJSON.LineString | GeoJSON.Point, RouteFeatureProps>;
/** The journey's map layers: the lines go under the map's labels, the points and signs on top. */
interface RouteLayers { below: maplibregl.LayerSpecification[]; above: maplibregl.LayerSpecification[] }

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
const routeOpacity = (dim: number, on = 1): maplibregl.ExpressionSpecification => ['*', ['case', ['==', ['get', 'done'], true], .27, 1], stepOpacity(dim, on)];

// → { below: lines (under the map's labels), above: points and signs }
const depthBands = [1, 2, 3, 4, 5, 6, 7, 8];
// (with "Your route in 3D when tilted" off in Settings, the tilted map draws the route as the flat one: no shift by depth either)
function depthOffset(band: number, pitch: number): [number, number] {
  return SETTINGS.prefs().stations3dMap ? [0, band * 1.65 * Math.sin(pitch * Math.PI / 180)] : [0, 0];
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
  const edge: maplibregl.ExpressionSpecification = ['get', dark ? 'dedge' : 'edge'];
  const ink: maplibregl.ExpressionSpecification = ['get', 'color'];
  const names = dark ? '#ffffff' : '#121a28';
  const schematic: maplibregl.ExpressionSpecification = ['case', ['global-state', 'transit'], 'visible', 'none'];
  const streets: maplibregl.ExpressionSpecification = ['case', ['global-state', 'transit'], 'none', 'visible'];
  const fixed = { 'icon-allow-overlap': true, 'icon-ignore-placement': true };
  const stopVisible: maplibregl.ExpressionSpecification = ['any', ['==', ['get', 'next'], true],
    ['>=', ['zoom'], ['coalesce', ['get', 'showAt'], 0]]];
  const veil = (opacity: number): maplibregl.ExpressionSpecification => ['case', ['global-state', 'transit'], opacity, 0];
  return {
    below: [
      // Above roads, below every route stroke. Never wash out the line itself.
      { id: 'route-veil', type: 'background', paint: {
        'background-color': dark ? '#141a24' : '#f6f8fa',
        'background-opacity': ['interpolate', ['linear'], ['zoom'],
          8, veil(dark ? .38 : .44), 12, veil(dark ? .58 : .6), 14, veil(dark ? .78 : .7),
          15.5, veil(dark ? .8 : .68), 16.6, 0],
        'background-opacity-transition': { duration: 180 } } },
      { id: 'route-ride-casing', type: 'line', source: 'route', filter: surface(kind('ride')), layout: round,
        paint: { 'line-color': edge, 'line-width': zoomW(12, 13), 'line-opacity': routeOpacity(.5) } },
      // (the stretches in tunnels in layers of their own: tilted, xray.ts draws them under the land)
      { id: 'route-ride-casing-under', type: 'line', source: 'route', filter: belowGround(kind('ride')), layout: round,
        paint: { 'line-color': edge, 'line-width': routeTilted ? 0 : zoomW(12, 13), 'line-opacity': routeOpacity(.5) } },
      { id: 'route-ride', type: 'line', source: 'route', filter: surface(kind('ride')), layout: round,
        paint: { 'line-color': ink, 'line-width': zoomW(7, 8), 'line-opacity': routeOpacity(.4) } },
      { id: 'route-ride-tunnel', type: 'line', source: 'route', filter: belowGround(kind('ride')), layout: { 'line-join': 'round' },
        paint: { 'line-color': ink, 'line-width': routeTilted ? 0 : zoomW(7, 8), 'line-dasharray': [2, 1], 'line-opacity': routeOpacity(.32, .76) } },
      ...depthBands.map((band): maplibregl.LineLayerSpecification => ({
        id: 'route-depth-' + band, type: 'line', source: 'route', minzoom: 15, filter: ['==', ['get', 'band'], band], layout: round,
        paint: { 'line-width': routeTilted ? 0 : zoomW(4, 9), 'line-color': ['case', ['get', 'under'], dark ? '#8997A8' : '#384151', '#717784'],
          'line-translate-anchor': 'viewport', 'line-translate-transition': { duration: 0 }, 'line-translate': depthOffset(band, map.getPitch()), 'line-opacity': routeOpacity(.15, .45) },
      })),
      // (the casing, the tunnel line, the depth shading and the arrows of the stretches under ground in layers of their
      // own: tilted, the 3D walk draws those, and they are put away by their width alone, see tiltRoute)
      { id: 'route-walk-casing', type: 'line', source: 'route', filter: surface(walkRouted), layout: round,
        paint: { 'line-color': WALK_EDGE, 'line-width': zoomW(5, 10.5), 'line-opacity': routeOpacity(.3, .75) } },
      { id: 'route-walk-casing-under', type: 'line', source: 'route', filter: belowGround(walkRouted), layout: round,
        paint: { 'line-color': WALK_EDGE, 'line-width': routeTilted ? 0 : zoomW(5, 10.5), 'line-opacity': routeOpacity(.3, .75) } },
      { id: 'route-walk', type: 'line', source: 'route', filter: surface(walkRouted), layout: round,
        paint: { 'line-color': WALK, 'line-width': zoomW(3.5, 8), 'line-opacity': routeOpacity(.4) } },
      { id: 'route-walk-tunnel', type: 'line', source: 'route', filter: belowGround(walkRouted), layout: { 'line-join': 'round' },
        paint: { 'line-color': '#FFE199', 'line-width': routeTilted ? 0 : zoomW(3.5, 8), 'line-dasharray': [2.5, .85], 'line-opacity': routeOpacity(.4) } },
      // no walking route found: a straight line, dashed, so it does not look like a path to follow
      { id: 'route-walk-approx', type: 'line', source: 'route', filter: walkGuess,
        paint: { 'line-color': WALK, 'line-width': zoomW(3.5, 8), 'line-dasharray': [1, 1.2], 'line-opacity': routeOpacity(.4) } },
      // under arcades, through passages and underpasses, indoors: a dashed line down the middle of the walk
      { id: 'route-walk-covered', type: 'line', source: 'route', filter: kind('wcov'), minzoom: 15, layout: { 'line-join': 'round' },
        paint: { 'line-color': WALK_EDGE, 'line-width': zoomW(1, 2.2), 'line-dasharray': [2, 2], 'line-opacity': routeOpacity(.3, .8) } },
    ],
    above: [
      ...[false, true].map((under): maplibregl.SymbolLayerSpecification => ({
        id: under ? 'route-walk-arrows-under' : 'route-walk-arrows', type: 'symbol', source: 'route',
        filter: under ? belowGround(walkRouted) : surface(walkRouted), minzoom: 14.5,
        layout: { ...fixed, 'symbol-placement': 'line', 'symbol-spacing': ['interpolate', ['linear'], ['zoom'], 14.5, 18, 18, 30],
                  'icon-image': 'arr|k|' + theme, 'icon-size': ['interpolate', ['linear'], ['zoom'], 14.5, .6, 17, 1],
                  'icon-rotation-alignment': 'map', 'icon-padding': 0 },
        paint: { 'icon-opacity': routeOpacity(.4), ...(under ? { 'icon-translate-anchor': 'viewport' as const, 'icon-translate': routeTilted ? AWAY : [0, 0] } : {}) },
      })),
      // The outer ring separates black lines from dark streets and pale lines
      // from light streets. A double ring marks a transfer or the next call.
      { id: 'route-interchange', type: 'circle', source: 'route',
        filter: ['all', stopVisible, ['any', ['==', ['get', 'transfer'], true], ['==', ['get', 'next'], true]]],
        layout: { visibility: schematic },
        paint: { 'circle-radius': 10, 'circle-color': casing, 'circle-stroke-color': names, 'circle-stroke-width': 2 } },
      { id: 'route-stops', type: 'circle', source: 'route', filter: ['all', kind('stop'), stopVisible],
        paint: { 'circle-radius': ['interpolate', ['linear'], ['zoom'], 9, ['case', ['get', 'end'], 5, 2.5], 14, ['case', ['get', 'end'], 6, 4], 17, ['case', ['get', 'end'], 7, 4.5]],
                 'circle-color': edge, 'circle-stroke-color': ink, 'circle-stroke-width': ['case', ['get', 'end'], 3, 2.5],
                 'circle-opacity': routeOpacity(.4), 'circle-stroke-opacity': routeOpacity(.4) } },
      { id: 'route-labels', type: 'symbol', source: 'route', filter: ['all', stopVisible, ['has', 'name'], ['!=', ['get', 'done'], true],
          ['any', ['>=', ['zoom'], 14], ['==', ['get', 'end'], true], ['==', ['get', 'next'], true]]],
        layout: { visibility: schematic, 'text-field': ['get', 'name'], 'text-font': ['Frutiger Neue Bold'],
          'symbol-sort-key': ['case', ['get', 'end'], 0, ['==', ['get', 'next'], true], 1, 2],
          'text-size': ['case', ['get', 'end'], 16, ['==', ['get', 'next'], true], 15, 13],
          // Centre endpoints inside the fitted map. On board, leave space above
          // the exit for its destination pin and keep the label off the track.
          'text-variable-anchor-offset': ['case',
            ['==', ['get', 'alighting'], true], ['literal', ['bottom', [0, -2.6], 'top', [0, 1.1]]],
            ['get', 'end'], ['literal', ['top', [0, 1.1], 'bottom', [0, -2.6]]],
            ['==', ['get', 'next'], true], ['literal', ['left', [1.2, 0], 'right', [-1.2, 0], 'bottom', [0, -1.3]]],
            ['literal', ['top', [0, 1.1], 'bottom', [0, -1.1], 'left', [1.1, 0], 'right', [-1.1, 0]]]],
          'text-max-width': 11, 'text-padding': 6 },
        paint: { 'text-color': names, 'text-halo-color': casing, 'text-halo-width': 2.5,
          'text-opacity': routeOpacity(.7) } },
      { id: 'route-portals', type: 'symbol', source: 'route', filter: kind('portal'), minzoom: 14,
        layout: { visibility: streets, 'icon-image': img, 'icon-padding': 2 }, paint: { 'icon-opacity': routeOpacity(.4) } },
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
        layout: { ...fixed, visibility: streets, 'icon-image': img, 'symbol-sort-key': ['get', 'sort'],
                  'icon-size': ['interpolate', ['linear'], ['zoom'], 14, .85, 16.6, 1, 18.5, 1.15] } },
    ],
  };
}

export function refreshRouteHighlight() {
  syncTransitView();
  if (!map.getLayer('route-ride')) return;
  map.setPaintProperty('route-labels', 'text-opacity', routeOpacity(.7));
  for (const band of depthBands) map.setPaintProperty('route-depth-' + band, 'line-opacity', routeOpacity(.15, .45));
  map.setPaintProperty('route-ride-tunnel', 'line-opacity', routeOpacity(.32, .76));
  map.setPaintProperty('route-walk-tunnel', 'line-opacity', routeOpacity(.4));
  for (const id of ['route-lvl', 'route-portals']) map.setPaintProperty(id, 'icon-opacity', routeOpacity(.4));
  map.setPaintProperty('route-ride-casing', 'line-opacity', routeOpacity(.5));
  map.setPaintProperty('route-ride-casing-under', 'line-opacity', routeOpacity(.5));
  map.setPaintProperty('route-ride', 'line-opacity', routeOpacity(.4));
  map.setPaintProperty('route-walk-casing', 'line-opacity', routeOpacity(.3, .75));
  map.setPaintProperty('route-walk-casing-under', 'line-opacity', routeOpacity(.3, .75));
  map.setPaintProperty('route-walk', 'line-opacity', routeOpacity(.4));
  map.setPaintProperty('route-walk-approx', 'line-opacity', routeOpacity(.4));
  map.setPaintProperty('route-walk-covered', 'line-opacity', routeOpacity(.3, .8));
  map.setPaintProperty('route-door', 'circle-opacity', routeOpacity(.4));
  map.setPaintProperty('route-door', 'circle-stroke-opacity', routeOpacity(.4));
  map.setPaintProperty('route-walk-arrows', 'icon-opacity', routeOpacity(.4));
  map.setPaintProperty('route-walk-arrows-under', 'icon-opacity', routeOpacity(.4));
  map.setPaintProperty('route-stops', 'circle-opacity', routeOpacity(.4));
  map.setPaintProperty('route-stops', 'circle-stroke-opacity', routeOpacity(.4));
}

// The selected ride reads the transportation tiles already in the map, even with live vehicles off.
const base = 'base_v1.0.0';
// (by the engine's own mode: a category the page does not know still runs on rails)
const RAIL_MODES = new Set<Mode | undefined>([Mode.RAIL, Mode.RACK, Mode.TRAM, Mode.METRO, Mode.FUNICULAR]);
let listening = false, active = false, hasDepth = false, timer = 0;
function railPaths() {
  return journey.steps.flatMap(st => st.type === 'ride' && st.path !== st.stops && st.s.legs.some(l => RAIL_MODES.has(l.line?.mode)) ? [st.path] : []);
}
type Parts = ReturnType<typeof rideTunnelParts>;
type Box = number[];
type Chunk = { path: LngLat[]; box: Box; coverage: string; parts: Parts; startsAtPortal: boolean; unknown?: boolean };
const chunks = new WeakMap<LngLat[], Chunk[]>();
// Keep matching local to the new tiles even on a ride across the country.
function chunksOf(path: LngLat[]) {
  let list = chunks.get(path);
  if (list) return list;
  list = [];
  for (let a = 0; a < path.length - 1;) {
    let b = a + 1;
    while (b + 1 < path.length && b - a < 64 && Math.abs(path[b][0] - path[a][0]) < .01
      && Math.abs(path[b][1] - path[a][1]) < .008) b++;
    const pts = path.slice(a, b + 1), xs = pts.map(p => p[0]), ys = pts.map(p => p[1]);
    list.push({ path: pts, box: [Math.min(...xs) - .00015, Math.min(...ys) - .0001,
      Math.max(...xs) + .00015, Math.max(...ys) + .0001], coverage: '', parts: [], startsAtPortal: false });
    a = b;
  }
  chunks.set(path, list);
  return list;
}

type BaseTile = NonNullable<ReturnType<typeof map.style.tileManagers[string]['getTileByID']>>;
const tracksByTile = new WeakMap<BaseTile, { lines: TileLine[]; index: DrawnLines }>();
function tileTracks(tile: BaseTile) {
  let tracks = tracksByTile.get(tile);
  if (tracks) return tracks;
  const features: maplibregl.GeoJSONFeature[] = [];
  tile.querySourceFeatures(features, { sourceLayer: 'transportation', filter: ['in', 'class', 'rail', 'transit'],
    worldCoordinateHelper: map.style.projection!.worldCoordinateHelper });
  const lines = features.flatMap(f => {
    const g = f.geometry, parts = g.type === 'MultiLineString' ? g.coordinates : g.type === 'LineString' ? [g.coordinates] : [];
    return parts.map(coords => ({ cls: f.properties.class, tunnel: f.properties.brunnel === 'tunnel', bridge: f.properties.brunnel === 'bridge', oneway: false, pts: coords as LngLat[] }));
  });
  const index = new DrawnLines();
  index.add(tile.tileID.canonical.key, lines);
  tracks = { lines, index };
  tracksByTile.set(tile, tracks);
  return tracks;
}
/** From this zoom the base map's tiles say which of its tracks are in tunnels (zoom 11's: a tilted view of the Alps
 *  shows a ride's whole tunnel, which would otherwise be drawn over the mountain). */
const TUNNELS_ZOOM = 11;
/** How far (m) a ride may be from a track of a tile of a zoom and still run on it: the coarser a tile, the further
 *  its lines are from where the tracks are (4 m from zoom 14, as the live vehicles' tracks). */
const snapAt = (z: number) => (z >= 14 ? 4 : z === 13 ? 8 : z === 12 ? 15 : 30);
function loadedRails() {
  const manager = map.getZoom() >= TUNNELS_ZOOM && map.style.tileManagers[base];
  if (!manager || !map.style.projection) return [];
  const seen = new Set<string>();
  return manager.getRenderableIds().flatMap(id => {
    const tile = manager.getTileByID(id);
    if (!tile) return [];
    const { key, x, y, z } = tile.tileID.canonical;
    if (seen.has(key)) return [];
    seen.add(key);
    return [{ key, tile, box: [tileLng(x, z), tileLat(y + 1, z), tileLng(x + 1, z), tileLat(y, z)] }];
  });
}
const intersects = (a: Box, b: Box) => a[0] <= b[2] && a[1] <= b[3] && a[2] >= b[0] && a[3] >= b[1];
let lastPaths: LngLat[][] = [], lastCoverage = '', lastManager: unknown;
function refreshRails() {
  if (!active || transitView || timer || !railPaths().length) return;
  timer = window.setTimeout(() => {
    if (window.requestIdleCallback) window.requestIdleCallback(matchLoadedRails, { timeout: 500 });
    else matchLoadedRails();
  }, 1000);
}
function matchLoadedRails() {
  timer = 0;
  const paths = railPaths();
  if (!active || transitView || !paths.length) return;
  const manager = map.style.tileManagers[base];
  const tiles = loadedRails().sort((a, b) => a.key.localeCompare(b.key));
  const coverage = tiles.map(t => t.key).join(',');
  const styleChanged = lastManager !== manager;
  if (styleChanged) for (const path of paths) chunks.delete(path);
  else if (coverage === lastCoverage && paths.length === lastPaths.length && paths.every((p, i) => p === lastPaths[i])) return;
  if (!styleChanged) paths.forEach((path, i) => {
    const old = lastPaths[i], cached = old && chunks.get(old);
    if (cached && !chunks.has(path) && path.length === old.length &&
      path.every((p, j) => p[0] === old[j][0] && p[1] === old[j][1])) chunks.set(path, cached);
  });
  lastManager = manager; lastPaths = paths; lastCoverage = coverage;
  let changed = false;
  const indexes = new Map<string, { rails: Pick<DrawnLines, 'covers' | 'near'>; portals: LngLat[]; hasTracks: boolean }>();
  for (const path of paths) {
    const list = chunksOf(path);
    let dirty = styleChanged || !journeyRailParts.has(path);
    for (const c of list) {
      const local = tiles.filter(t => intersects(t.box, c.box)), key = local.map(t => t.key).join(',');
      if (key === c.coverage) continue;
      c.coverage = key;
      let index = indexes.get(key);
      if (!index) {
        const tiles = local.map(t => tileTracks(t.tile));
        const rails: Pick<DrawnLines, 'covers' | 'near'> = {
          covers: () => false, // route matching only uses the flags, not the completeness estimate
          near: (p, visit) => { for (const t of tiles) t.index.near(p, visit); },
        };
        index = { rails, hasTracks: tiles.some(t => t.index.size), portals: railPortals(tiles.flatMap(t => t.lines)) };
        indexes.set(key, index);
      }
      const snap = snapAt(Math.min(...local.map(t => t.tile.tileID.canonical.z)));
      const parts = index.hasTracks ? rideTunnelParts(c.path, index.rails, c.box, index.portals, snap) : [];
      const start = c.path[0];
      const startsAtPortal = index.portals.some(p => distM(p, start) < 9);
      if (startsAtPortal !== c.startsAtPortal) { c.startsAtPortal = startsAtPortal; dirty = true; }
      const tunnels = parts.some(p => p.under) ? parts : [];
      // (none of it by a drawn track: between two tunnels, in the tunnel too, see below)
      const unknown = !tunnels.length && parts.length > 0 && parts.every(p => p.unknown);
      if (unknown !== !!c.unknown) { c.unknown = unknown; dirty = true; }
      if (JSON.stringify(c.parts) !== JSON.stringify(tunnels)) { c.parts = tunnels; dirty = true; }
    }
    if (!dirty) continue;
    const parts: Parts = [];
    for (const c of list) for (const p of c.parts.length ? c.parts : [{ coords: c.path, under: false, portal: false, unknown: c.unknown }]) {
      const prev = parts.at(-1);
      if (prev && prev.under === p.under) { prev.coords.push(...p.coords.slice(1)); if (!p.unknown) delete prev.unknown; }
      else parts.push({ ...p, coords: [...p.coords], portal: p.portal || (!!prev && p.coords[0][0] === c.path[0][0] &&
        p.coords[0][1] === c.path[0][1] && c.startsAtPortal) });
    }
    // a stretch by no drawn track between two in a tunnel (a coarse tile's line strays from the way, a long straight
    // piece of the way is a chunk of its own): in the tunnel too, not up on the land in between
    for (let k = 1; k + 1 < parts.length; k++) {
      if (parts[k].under || !parts[k].unknown || !parts[k - 1].under || !parts[k + 1].under) continue;
      const c = parts[k].coords;
      if (lengthKm(c) > FILL_KM) continue;
      parts[k - 1].coords.push(...parts[k].coords.slice(1), ...parts[k + 1].coords.slice(1));
      parts.splice(k, 2);
      k--;
    }
    for (const p of parts) delete p.unknown;
    const previous = journeyRailParts.get(path);
    if ((parts.some(p => p.under) || previous?.some(p => p.under)) &&
      JSON.stringify(parts) !== JSON.stringify(previous)) changed = true;
    journeyRailParts.set(path, parts);
  }
  if (changed) setRoute(journey.steps);
}
function syncDepth() {
  for (const band of depthBands) map.setPaintProperty('route-depth-' + band, 'line-translate', depthOffset(band, map.getPitch()));
}
// Tilted, the walk's stretches off the street are drawn in 3D at their floors' heights (xray.ts), and the rides'
// stretches in tunnels under the land (xray.ts): the flat map's way of showing them (dashed under ground, shaded
// and shifted by depth) is put away meanwhile, and nothing of
// the route's style changes while the map tilts, only as it passes TILTED.
const TILTED = 3;
let routeTilted = false;
/** Where the arrows under ground go while the map is tilted: off the screen. */
const AWAY: [number, number] = [0, 1e5];
const routeW = (a: number, b: number): maplibregl.ExpressionSpecification => ['interpolate', ['linear'], ['zoom'], 10, a, 17, b];
// Only paint values that are the same for every feature change here (a width by the zoom, or none; a shift): MapLibre
// redraws with those at once. A change of a layer's filter or visibility, or of a value read from the features, would
// lay the route out again, in the worker, while the map tilts.
function tiltRoute(force = false) {
  const tilted = map.getPitch() > TILTED && SETTINGS.prefs().stations3dMap;
  if ((tilted === routeTilted && !force) || !map.getLayer('route-walk-tunnel')) return;
  routeTilted = tilted;
  map.setPaintProperty('route-walk-tunnel', 'line-width', tilted ? 0 : routeW(3.5, 8));
  map.setPaintProperty('route-ride-tunnel', 'line-width', tilted ? 0 : routeW(7, 8));
  map.setPaintProperty('route-ride-casing-under', 'line-width', tilted ? 0 : routeW(12, 13));
  map.setPaintProperty('route-walk-casing-under', 'line-width', tilted ? 0 : routeW(5, 10.5));
  for (const b of depthBands) map.setPaintProperty('route-depth-' + b, 'line-width', tilted ? 0 : routeW(4, 9));
  map.setPaintProperty('route-walk-arrows-under', 'icon-translate', tilted ? AWAY : [0, 0]);
  if (!tilted && hasDepth) syncDepth();
}
// Keep the street network for the walk and the transfer. On a ride, manual
// zoom into a block still reveals streets and entrances without a mode switch.
let hasRides = false;
export let transitView = false;
function updateTransitView() {
  const step = journey.steps[journey.step];
  const limit = journey.overview || step?.type === 'ride' ? 16.5 : 12;
  const next = hasRides && map.getZoom() < limit;
  if (transitView === next) return false;
  transitView = next;
  if (map.getLayer('route-veil')) map.setGlobalStateProperty('transit', next);
  return true;
}
// Tunnel detection reads street tiles. Keep it out of the schematic view
// so tile arrivals during a pinch cannot repeatedly replace the route.
function syncTransitView() {
  if (!updateTransitView()) return;
  if (railPaths().some(path => journeyRailParts.get(path)?.some(p => p.under))) setRoute(journey.steps);
  if (!transitView) refreshRails();
}

export function setRoute(steps: JourneyStep[]) {
  hasRides = steps.some(step => step.type === 'ride');
  updateTransitView();
  const features = stepFeatures(steps, !transitView);
  if (active !== (features.length > 0)) {
    active = features.length > 0;
    // Bounds constrain the entire canvas, including the part behind the sheet.
    // Give the padded overview enough room to centre long north/south routes.
    map.setMaxBounds(active ? [[0, 40], [17, 53]] : MAP_BOUNDS);
  }
  const depth = features.some(f => f.properties.band);
  if (depth && !hasDepth && map.getLayer('route-depth-1')) syncDepth();
  hasDepth = depth;
  if (!listening) {
    listening = true;
    map.on('zoomend', syncTransitView);
    map.on('moveend', refreshRails);
    map.on('sourcedata', e => { if (e.sourceId === base && (e.tile || e.sourceDataType === 'content')) refreshRails(); });
    SETTINGS.onChange((patch) => { if ('stations3dMap' in patch && map.getLayer('route-depth-1')) { tiltRoute(); syncDepth(); } });
    map.on('pitch', () => { tiltRoute(); if (hasDepth && !routeTilted && map.getLayer('route-depth-1')) syncDepth(); });
    map.on('styledata', () => tiltRoute(true)); // (a new style: as tilted as the map; nothing changes when it already is)
  }
  if (features.length && railPaths().some(path => !journeyRailParts.has(path))) refreshRails();
  ROUTE_FC.features = features;
  const src = map.getSource<maplibregl.GeoJSONSource>('route');
  if (src) src.setData(ROUTE_FC);
}
