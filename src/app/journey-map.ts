// Journey route map layers, highlight state, tunnel matching, and 3D-tilt switching.
import { map } from './map.ts';
import { journeyRailParts, stepFeatures } from './journey-steps.ts';
import { distM, lengthKm, tileLat, tileLng } from '../geo.ts';
import { DrawnLines, FILL_KM, railPortals, rideTunnelParts } from '../live-lines.ts';
import type { TileLine } from '../vector-lines.ts';
import { journey } from './state.ts';
import { SETTINGS } from '../settings.ts';
import type { Theme } from '../theme.ts';
import { Mode } from '../kante-api.ts';

export interface RouteFeatureProps {
  kind: 'ride' | 'walk' | 'stop' | 'sign' | 'lvl' | 'pin' | 'wcov' | 'door' | 'depth' | 'portal';
  under?: boolean;
  band?: number;
  step: number;
  done?: boolean;
  color?: string;
  dcolor?: string;
  end?: boolean;
  img?: string;
  sort?: number;
  approx?: boolean;
}

export type RouteFeature = GeoJSON.Feature<GeoJSON.LineString | GeoJSON.Point, RouteFeatureProps>;
type RouteCollection = GeoJSON.FeatureCollection<GeoJSON.LineString | GeoJSON.Point, RouteFeatureProps>;
interface RouteLayers { below: maplibregl.LayerSpecification[]; above: maplibregl.LayerSpecification[] }

export const ROUTE_FC: RouteCollection = { type: 'FeatureCollection', features: [] };
export const journeyEl = document.getElementById('journey')!;
export const jHead = document.getElementById('jHead')!;
export const jBody = document.getElementById('jBody')!;
export const jFoot = document.getElementById('jFoot')!;
export const jHandle = document.getElementById('jHandle')!;

export const WALK = '#FFD34B';
const WALK_EDGE = '#14161A';
const DEPTH_BANDS = [1, 2, 3, 4, 5, 6, 7, 8];
const TILTED = 3;
const AWAY: [number, number] = [0, 1e5];
let routeTilted = false;

const stepOpacity = (dim: number, on = 1): number | maplibregl.ExpressionSpecification =>
  (journey.overview ? on : ['case', ['==', ['get', 'step'], journey.step], on, dim]);
const routeOpacity = (dim: number, on = 1): maplibregl.ExpressionSpecification =>
  ['*', ['case', ['==', ['get', 'done'], true], 0.35, 1], stepOpacity(dim, on)];
const zoomW = (a: number, b: number): maplibregl.ExpressionSpecification => ['interpolate', ['linear'], ['zoom'], 10, a, 17, b];
const depthOffset = (band: number, pitch: number): [number, number] =>
  (SETTINGS.prefs().stations3dMap ? [0, band * 1.65 * Math.sin((pitch * Math.PI) / 180)] : [0, 0]);

export function routeLayers(theme: Theme): RouteLayers {
  const dark = theme === 'dark';
  const casing = dark ? '#0B0D10' : '#FFFFFF';
  const kind = (k: RouteFeatureProps['kind']): maplibregl.ExpressionSpecification => ['==', ['get', 'kind'], k];
  const walkRouted: maplibregl.ExpressionSpecification = ['all', ['==', ['get', 'kind'], 'walk'], ['!', ['has', 'approx']]];
  const walkGuess: maplibregl.FilterSpecification = ['all', ['==', ['get', 'kind'], 'walk'], ['has', 'approx']];
  const round: maplibregl.LineLayerSpecification['layout'] = { 'line-cap': 'round', 'line-join': 'round' };
  const img: maplibregl.ExpressionSpecification = ['concat', ['get', 'img'], '|' + theme];
  const surface = (f: maplibregl.ExpressionSpecification): maplibregl.FilterSpecification => ['all', f, ['!', ['has', 'under']]];
  const belowGround = (f: maplibregl.ExpressionSpecification): maplibregl.FilterSpecification => ['all', f, ['==', ['get', 'under'], true]];
  const fixed = { 'icon-allow-overlap': true, 'icon-ignore-placement': true };
  return {
    below: [
      { id: 'route-ride-casing', type: 'line', source: 'route', filter: surface(kind('ride')), layout: round,
        paint: { 'line-color': casing, 'line-width': zoomW(5, 10), 'line-opacity': routeOpacity(0.5) } },
      { id: 'route-ride-casing-under', type: 'line', source: 'route', filter: belowGround(kind('ride')), layout: round,
        paint: { 'line-color': casing, 'line-width': routeTilted ? 0 : zoomW(5, 10), 'line-opacity': routeOpacity(0.5) } },
      { id: 'route-ride', type: 'line', source: 'route', filter: surface(kind('ride')), layout: round,
        paint: { 'line-color': ['get', dark ? 'dcolor' : 'color'], 'line-width': zoomW(3, 6), 'line-opacity': routeOpacity(0.4) } },
      { id: 'route-ride-tunnel', type: 'line', source: 'route', filter: belowGround(kind('ride')), layout: { 'line-join': 'round' },
        paint: { 'line-color': ['get', dark ? 'dcolor' : 'color'], 'line-width': routeTilted ? 0 : zoomW(3, 6), 'line-dasharray': [2, 1], 'line-opacity': routeOpacity(0.32, 0.76) } },
      ...DEPTH_BANDS.map((band): maplibregl.LineLayerSpecification => ({
        id: 'route-depth-' + band, type: 'line', source: 'route', minzoom: 15, filter: ['==', ['get', 'band'], band], layout: round,
        paint: {
          'line-width': routeTilted ? 0 : zoomW(4, 9),
          'line-color': ['case', ['get', 'under'], dark ? '#8997A8' : '#384151', '#717784'],
          'line-translate-anchor': 'viewport', 'line-translate-transition': { duration: 0 },
          'line-translate': depthOffset(band, map.getPitch()), 'line-opacity': routeOpacity(0.15, 0.45),
        },
      })),
      { id: 'route-walk-casing', type: 'line', source: 'route', filter: surface(walkRouted), layout: round,
        paint: { 'line-color': WALK_EDGE, 'line-width': zoomW(5, 10.5), 'line-opacity': routeOpacity(0.3, 0.75) } },
      { id: 'route-walk-casing-under', type: 'line', source: 'route', filter: belowGround(walkRouted), layout: round,
        paint: { 'line-color': WALK_EDGE, 'line-width': routeTilted ? 0 : zoomW(5, 10.5), 'line-opacity': routeOpacity(0.3, 0.75) } },
      { id: 'route-walk', type: 'line', source: 'route', filter: surface(walkRouted), layout: round,
        paint: { 'line-color': WALK, 'line-width': zoomW(3.5, 8), 'line-opacity': routeOpacity(0.4) } },
      { id: 'route-walk-tunnel', type: 'line', source: 'route', filter: belowGround(walkRouted), layout: { 'line-join': 'round' },
        paint: { 'line-color': '#FFE199', 'line-width': routeTilted ? 0 : zoomW(3.5, 8), 'line-dasharray': [2.5, 0.85], 'line-opacity': routeOpacity(0.4) } },
      { id: 'route-walk-approx', type: 'line', source: 'route', filter: walkGuess,
        paint: { 'line-color': WALK, 'line-width': zoomW(3.5, 8), 'line-dasharray': [1, 1.2], 'line-opacity': routeOpacity(0.4) } },
      { id: 'route-walk-covered', type: 'line', source: 'route', filter: kind('wcov'), minzoom: 15, layout: { 'line-join': 'round' },
        paint: { 'line-color': WALK_EDGE, 'line-width': zoomW(1, 2.2), 'line-dasharray': [2, 2], 'line-opacity': routeOpacity(0.3, 0.8) } },
    ],
    above: [
      ...[false, true].map((under): maplibregl.SymbolLayerSpecification => ({
        id: under ? 'route-walk-arrows-under' : 'route-walk-arrows', type: 'symbol', source: 'route',
        filter: under ? belowGround(walkRouted) : surface(walkRouted), minzoom: 14.5,
        layout: {
          ...fixed, 'symbol-placement': 'line', 'symbol-spacing': ['interpolate', ['linear'], ['zoom'], 14.5, 18, 18, 30],
          'icon-image': 'arr|k|' + theme, 'icon-size': ['interpolate', ['linear'], ['zoom'], 14.5, 0.6, 17, 1],
          'icon-rotation-alignment': 'map', 'icon-padding': 0,
        },
        paint: { 'icon-opacity': routeOpacity(0.4), ...(under ? { 'icon-translate-anchor': 'viewport' as const, 'icon-translate': routeTilted ? AWAY : [0, 0] } : {}) },
      })),
      { id: 'route-stops', type: 'circle', source: 'route', filter: kind('stop'),
        paint: {
          'circle-radius': ['interpolate', ['linear'], ['zoom'], 9, ['case', ['get', 'end'], 3, 0], 13, ['case', ['get', 'end'], 5, 2.5], 17, ['case', ['get', 'end'], 7, 4.5]],
          'circle-color': casing, 'circle-stroke-color': ['get', dark ? 'dcolor' : 'color'], 'circle-stroke-width': ['case', ['get', 'end'], 3, 2],
          'circle-opacity': routeOpacity(0.4), 'circle-stroke-opacity': routeOpacity(0.4),
        } },
      { id: 'route-portals', type: 'symbol', source: 'route', filter: kind('portal'), minzoom: 14,
        layout: { 'icon-image': img, 'icon-padding': 2 }, paint: { 'icon-opacity': routeOpacity(0.4) } },
      { id: 'route-lvl', type: 'symbol', source: 'route', filter: kind('lvl'), minzoom: 16,
        layout: { 'icon-image': img, 'icon-padding': 3, 'icon-anchor': 'left', 'icon-offset': [5, 0] }, paint: { 'icon-opacity': routeOpacity(0.4) } },
      { id: 'route-pins', type: 'symbol', source: 'route', filter: kind('pin'), layout: { ...fixed, 'icon-image': img } },
      { id: 'route-door', type: 'circle', source: 'route', filter: kind('door'), minzoom: 15,
        paint: {
          'circle-radius': ['interpolate', ['linear'], ['zoom'], 15, 3.5, 18, 7], 'circle-color': WALK,
          'circle-stroke-color': WALK_EDGE, 'circle-stroke-width': 2.5, 'circle-opacity': routeOpacity(0.4), 'circle-stroke-opacity': routeOpacity(0.4),
        } },
      { id: 'route-signs', type: 'symbol', source: 'route', filter: kind('sign'), minzoom: 13,
        layout: { ...fixed, 'icon-image': img, 'symbol-sort-key': ['get', 'sort'], 'icon-size': ['interpolate', ['linear'], ['zoom'], 14, 0.85, 16.6, 1, 18.5, 1.15] } },
    ],
  };
}

const OPACITY_LAYERS: [string, 'line-opacity' | 'icon-opacity' | 'circle-opacity' | 'circle-stroke-opacity', number, number?][] = [
  ['route-ride-tunnel', 'line-opacity', 0.32, 0.76],
  ['route-walk-tunnel', 'line-opacity', 0.4],
  ['route-ride-casing', 'line-opacity', 0.5],
  ['route-ride-casing-under', 'line-opacity', 0.5],
  ['route-ride', 'line-opacity', 0.4],
  ['route-walk-casing', 'line-opacity', 0.3, 0.75],
  ['route-walk-casing-under', 'line-opacity', 0.3, 0.75],
  ['route-walk', 'line-opacity', 0.4],
  ['route-walk-approx', 'line-opacity', 0.4],
  ['route-walk-covered', 'line-opacity', 0.3, 0.8],
  ['route-lvl', 'icon-opacity', 0.4],
  ['route-portals', 'icon-opacity', 0.4],
  ['route-walk-arrows', 'icon-opacity', 0.4],
  ['route-walk-arrows-under', 'icon-opacity', 0.4],
  ['route-door', 'circle-opacity', 0.4],
  ['route-door', 'circle-stroke-opacity', 0.4],
  ['route-stops', 'circle-opacity', 0.4],
  ['route-stops', 'circle-stroke-opacity', 0.4],
];

export function refreshRouteHighlight() {
  if (!map.getLayer('route-ride')) return;
  const depthOp = routeOpacity(0.15, 0.45);
  for (const band of DEPTH_BANDS) map.setPaintProperty('route-depth-' + band, 'line-opacity', depthOp);
  for (const [id, prop, dim, on] of OPACITY_LAYERS) map.setPaintProperty(id, prop, routeOpacity(dim, on));
}

const BASE_SOURCE = 'base_v1.0.0';
const RAIL_MODES = new Set<Mode | undefined>([Mode.RAIL, Mode.RACK, Mode.TRAM, Mode.METRO, Mode.FUNICULAR]);
const TUNNELS_ZOOM = 11;
const snapAt = (z: number) => (z >= 14 ? 4 : z === 13 ? 8 : z === 12 ? 15 : 30);

type Parts = ReturnType<typeof rideTunnelParts>;
type Box = number[];
type Chunk = { path: LngLat[]; box: Box; coverage: string; parts: Parts; startsAtPortal: boolean; unknown?: boolean };
type BaseTile = NonNullable<ReturnType<typeof map.style.tileManagers[string]['getTileByID']>>;

let listening = false;
let active = false;
let hasDepth = false;
let timer = 0;
let lastPaths: LngLat[][] = [];
let lastCoverage = '';
let lastManager: unknown;

const chunks = new WeakMap<LngLat[], Chunk[]>();
const tracksByTile = new WeakMap<BaseTile, { lines: TileLine[]; index: DrawnLines }>();

const railPaths = () =>
  journey.steps.flatMap((st) => (st.type === 'ride' && st.path !== st.stops && st.s.legs.some((l) => RAIL_MODES.has(l.line?.mode)) ? [st.path] : []));

function chunksOf(path: LngLat[]) {
  let list = chunks.get(path);
  if (list) return list;
  list = [];
  for (let a = 0; a < path.length - 1;) {
    let b = a + 1;
    while (b + 1 < path.length && b - a < 64 && Math.abs(path[b][0] - path[a][0]) < 0.01 && Math.abs(path[b][1] - path[a][1]) < 0.008) b++;
    const pts = path.slice(a, b + 1);
    const xs = pts.map((p) => p[0]);
    const ys = pts.map((p) => p[1]);
    list.push({
      path: pts,
      box: [Math.min(...xs) - 0.00015, Math.min(...ys) - 0.0001, Math.max(...xs) + 0.00015, Math.max(...ys) + 0.0001],
      coverage: '', parts: [], startsAtPortal: false,
    });
    a = b;
  }
  chunks.set(path, list);
  return list;
}

function tileTracks(tile: BaseTile) {
  let tracks = tracksByTile.get(tile);
  if (tracks) return tracks;
  const features: maplibregl.GeoJSONFeature[] = [];
  tile.querySourceFeatures(features, {
    sourceLayer: 'transportation', filter: ['in', 'class', 'rail', 'transit'],
    worldCoordinateHelper: map.style.projection!.worldCoordinateHelper,
  });
  const lines = features.flatMap((f) => {
    const g = f.geometry;
    const parts = g.type === 'MultiLineString' ? g.coordinates : g.type === 'LineString' ? [g.coordinates] : [];
    return parts.map((coords) => ({ cls: f.properties.class, tunnel: f.properties.brunnel === 'tunnel', bridge: f.properties.brunnel === 'bridge', oneway: false, pts: coords as LngLat[] }));
  });
  const index = new DrawnLines();
  index.add(tile.tileID.canonical.key, lines);
  tracks = { lines, index };
  tracksByTile.set(tile, tracks);
  return tracks;
}

function loadedRails() {
  const manager = map.getZoom() >= TUNNELS_ZOOM && map.style.tileManagers[BASE_SOURCE];
  if (!manager || !map.style.projection) return [];
  const seen = new Set<string>();
  return manager.getRenderableIds().flatMap((id) => {
    const tile = manager.getTileByID(id);
    if (!tile) return [];
    const { key, x, y, z } = tile.tileID.canonical;
    if (seen.has(key)) return [];
    seen.add(key);
    return [{ key, tile, box: [tileLng(x, z), tileLat(y + 1, z), tileLng(x + 1, z), tileLat(y, z)] }];
  });
}

const intersects = (a: Box, b: Box) => a[0] <= b[2] && a[1] <= b[3] && a[2] >= b[0] && a[3] >= b[1];

function refreshRails() {
  if (!active || timer || !railPaths().length) return;
  timer = window.setTimeout(() => {
    if (window.requestIdleCallback) window.requestIdleCallback(matchLoadedRails, { timeout: 500 });
    else matchLoadedRails();
  }, 1000);
}

function matchLoadedRails() {
  timer = 0;
  const paths = railPaths();
  if (!active || !paths.length) return;
  const manager = map.style.tileManagers[BASE_SOURCE];
  const tiles = loadedRails().sort((a, b) => a.key.localeCompare(b.key));
  const coverage = tiles.map((t) => t.key).join(',');
  const styleChanged = lastManager !== manager;
  if (styleChanged) for (const path of paths) chunks.delete(path);
  else if (coverage === lastCoverage && paths.length === lastPaths.length && paths.every((p, i) => p === lastPaths[i])) return;
  if (!styleChanged) {
    paths.forEach((path, i) => {
      const old = lastPaths[i];
      const cached = old && chunks.get(old);
      if (cached && !chunks.has(path) && path.length === old.length && path.every((p, j) => p[0] === old[j][0] && p[1] === old[j][1])) {
        chunks.set(path, cached);
      }
    });
  }
  lastManager = manager;
  lastPaths = paths;
  lastCoverage = coverage;
  let changed = false;
  const indexes = new Map<string, { rails: Pick<DrawnLines, 'covers' | 'near'>; portals: LngLat[]; hasTracks: boolean }>();
  for (const path of paths) {
    const list = chunksOf(path);
    let dirty = styleChanged || !journeyRailParts.has(path);
    for (const c of list) {
      const local = tiles.filter((t) => intersects(t.box, c.box));
      const key = local.map((t) => t.key).join(',');
      if (key === c.coverage) continue;
      c.coverage = key;
      let index = indexes.get(key);
      if (!index) {
        const localTracks = local.map((t) => tileTracks(t.tile));
        const rails: Pick<DrawnLines, 'covers' | 'near'> = {
          covers: () => false,
          near: (p, visit) => { for (const t of localTracks) t.index.near(p, visit); },
        };
        index = { rails, hasTracks: localTracks.some((t) => t.index.size), portals: railPortals(localTracks.flatMap((t) => t.lines)) };
        indexes.set(key, index);
      }
      const snap = snapAt(Math.min(...local.map((t) => t.tile.tileID.canonical.z)));
      const parts = index.hasTracks ? rideTunnelParts(c.path, index.rails, c.box, index.portals, snap) : [];
      const startsAtPortal = index.portals.some((p) => distM(p, c.path[0]) < 9);
      if (startsAtPortal !== c.startsAtPortal) { c.startsAtPortal = startsAtPortal; dirty = true; }
      const tunnels = parts.some((p) => p.under) ? parts : [];
      const unknown = !tunnels.length && parts.length > 0 && parts.every((p) => p.unknown);
      if (unknown !== !!c.unknown) { c.unknown = unknown; dirty = true; }
      if (JSON.stringify(c.parts) !== JSON.stringify(tunnels)) { c.parts = tunnels; dirty = true; }
    }
    if (!dirty) continue;
    const parts: Parts = [];
    for (const c of list) {
      for (const p of c.parts.length ? c.parts : [{ coords: c.path, under: false, portal: false, unknown: c.unknown }]) {
        const prev = parts.at(-1);
        if (prev && prev.under === p.under) {
          prev.coords.push(...p.coords.slice(1));
          if (!p.unknown) delete prev.unknown;
        } else {
          parts.push({
            ...p,
            coords: [...p.coords],
            portal: p.portal || (!!prev && p.coords[0][0] === c.path[0][0] && p.coords[0][1] === c.path[0][1] && c.startsAtPortal),
          });
        }
      }
    }
    for (let k = 1; k + 1 < parts.length; k++) {
      if (parts[k].under || !parts[k].unknown || !parts[k - 1].under || !parts[k + 1].under) continue;
      if (lengthKm(parts[k].coords) > FILL_KM) continue;
      parts[k - 1].coords.push(...parts[k].coords.slice(1), ...parts[k + 1].coords.slice(1));
      parts.splice(k, 2);
      k--;
    }
    for (const p of parts) delete p.unknown;
    const previous = journeyRailParts.get(path);
    if ((parts.some((p) => p.under) || previous?.some((p) => p.under)) && JSON.stringify(parts) !== JSON.stringify(previous)) changed = true;
    journeyRailParts.set(path, parts);
  }
  if (changed) setRoute(stepFeatures(journey.steps));
}

function syncDepth() {
  const pitch = map.getPitch();
  for (const band of DEPTH_BANDS) map.setPaintProperty('route-depth-' + band, 'line-translate', depthOffset(band, pitch));
}

const TILT_WIDTHS: [string, number, number][] = [
  ['route-walk-tunnel', 3.5, 8],
  ['route-ride-tunnel', 3, 6],
  ['route-ride-casing-under', 5, 10],
  ['route-walk-casing-under', 5, 10.5],
];

function tiltRoute(force = false) {
  const tilted = map.getPitch() > TILTED && SETTINGS.prefs().stations3dMap;
  if ((tilted === routeTilted && !force) || !map.getLayer('route-walk-tunnel')) return;
  routeTilted = tilted;
  for (const [id, a, b] of TILT_WIDTHS) map.setPaintProperty(id, 'line-width', tilted ? 0 : zoomW(a, b));
  for (const b of DEPTH_BANDS) map.setPaintProperty('route-depth-' + b, 'line-width', tilted ? 0 : zoomW(4, 9));
  map.setPaintProperty('route-walk-arrows-under', 'icon-translate', tilted ? AWAY : [0, 0]);
  if (!tilted && hasDepth) syncDepth();
}

export function setRoute(features: RouteFeature[]) {
  active = features.length > 0;
  const depth = features.some((f) => f.properties.band);
  if (depth && !hasDepth && map.getLayer('route-depth-1')) syncDepth();
  hasDepth = depth;
  if (!listening) {
    listening = true;
    map.on('moveend', refreshRails);
    map.on('sourcedata', (e) => { if (e.sourceId === BASE_SOURCE && (e.tile || e.sourceDataType === 'content')) refreshRails(); });
    SETTINGS.onChange((patch) => { if ('stations3dMap' in patch && map.getLayer('route-depth-1')) { tiltRoute(); syncDepth(); } });
    map.on('pitch', () => { tiltRoute(); if (hasDepth && !routeTilted && map.getLayer('route-depth-1')) syncDepth(); });
    map.on('styledata', () => tiltRoute(true));
  }
  if (features.length && railPaths().some((path) => !journeyRailParts.has(path))) refreshRails();
  ROUTE_FC.features = features;
  map.getSource<maplibregl.GeoJSONSource>('route')?.setData(ROUTE_FC);
}
