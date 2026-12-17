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
  under?: boolean; band?: number; step: number; done?: boolean; color?: string; dcolor?: string;
  end?: boolean; img?: string; sort?: number; approx?: boolean;
}
export type RouteFeature = GeoJSON.Feature<GeoJSON.LineString | GeoJSON.Point, RouteFeatureProps>;
type RouteCollection = GeoJSON.FeatureCollection<GeoJSON.LineString | GeoJSON.Point, RouteFeatureProps>;
type Expr = maplibregl.ExpressionSpecification;
type Filt = maplibregl.FilterSpecification;
type LineSpec = maplibregl.LineLayerSpecification;
type SymSpec = maplibregl.SymbolLayerSpecification;
type Parts = ReturnType<typeof rideTunnelParts>;
type Chunk = { path: LngLat[]; box: number[]; coverage: string; parts: Parts; startsAtPortal: boolean; unknown?: boolean };
type BaseTile = NonNullable<ReturnType<typeof map.style.tileManagers[string]['getTileByID']>>;

export const ROUTE_FC: RouteCollection = { type: 'FeatureCollection', features: [] };
export const [journeyEl, jHead, jBody, jFoot, jHandle] = ['journey', 'jHead', 'jBody', 'jFoot', 'jHandle'].map((id) => document.getElementById(id)!);
export const WALK = '#FFD34B';
const WALK_EDGE = '#14161A', DEPTH_BANDS = [1, 2, 3, 4, 5, 6, 7, 8], AWAY: [number, number] = [0, 1e5], BASE_SOURCE = 'base_v1.0.0';
const RAIL_MODES = new Set<Mode | undefined>([Mode.RAIL, Mode.RACK, Mode.TRAM, Mode.METRO, Mode.FUNICULAR]);
const S = { tilted: false, listening: false, active: false, hasDepth: false, timer: 0, lastPaths: [] as LngLat[][], lastCoverage: '', lastManager: undefined as unknown };
const chunks = new WeakMap<LngLat[], Chunk[]>(), tracksByTile = new WeakMap<BaseTile, { lines: TileLine[]; index: DrawnLines }>();

const stepOpacity = (dim: number, on = 1): number | Expr => (journey.overview ? on : ['case', ['==', ['get', 'step'], journey.step], on, dim]);
const routeOpacity = (dim: number, on = 1): Expr => ['*', ['case', ['==', ['get', 'done'], true], 0.35, 1], stepOpacity(dim, on)];
const zoomW = (a: number, b: number): Expr => ['interpolate', ['linear'], ['zoom'], 10, a, 17, b];
const depthOffset = (band: number, pitch: number): [number, number] =>
  (SETTINGS.prefs().stations3dMap ? [0, band * 1.65 * Math.sin((pitch * Math.PI) / 180)] : [0, 0]);
const snapAt = (z: number) => (z >= 14 ? 4 : z === 13 ? 8 : z === 12 ? 15 : 30);
const railPaths = () => journey.steps.flatMap((st) => (st.type === 'ride' && st.path !== st.stops && st.s.legs.some((l) => RAIL_MODES.has(l.line?.mode)) ? [st.path] : []));
const intersects = (a: number[], b: number[]) => a[0] <= b[2] && a[1] <= b[3] && a[2] >= b[0] && a[3] >= b[1];

export function routeLayers(theme: Theme): { below: maplibregl.LayerSpecification[]; above: maplibregl.LayerSpecification[] } {
  const dark = theme === 'dark', casing = dark ? '#0B0D10' : '#FFFFFF', rideCol: Expr = ['get', dark ? 'dcolor' : 'color'];
  const kind = (k: RouteFeatureProps['kind']): Expr => ['==', ['get', 'kind'], k], walkRouted: Expr = ['all', kind('walk'), ['!', ['has', 'approx']]];
  const round: LineSpec['layout'] = { 'line-cap': 'round', 'line-join': 'round' }, join: LineSpec['layout'] = { 'line-join': 'round' };
  const img: Expr = ['concat', ['get', 'img'], '|' + theme], op4 = routeOpacity(0.4), fixed = { 'icon-allow-overlap': true, 'icon-ignore-placement': true };
  const surf = (f: Expr): Filt => ['all', f, ['!', ['has', 'under']]], und = (f: Expr): Filt => ['all', f, ['==', ['get', 'under'], true]];
  const wOr0 = (a: number, b: number, u: boolean) => (u && S.tilted ? 0 : zoomW(a, b));
  const ln = (id: string, filter: Filt, paint: LineSpec['paint'], layout?: LineSpec['layout'], minzoom?: number): LineSpec =>
    ({ id, type: 'line', source: 'route', filter, ...(layout ? { layout } : {}), ...(minzoom ? { minzoom } : {}), paint });
  const sym = (id: string, filter: Filt, layout: SymSpec['layout'], paint?: SymSpec['paint'], minzoom?: number): SymSpec =>
    ({ id, type: 'symbol', source: 'route', filter, ...(minzoom ? { minzoom } : {}), layout, ...(paint ? { paint } : {}) });
  const pair = (base: string, f: Expr, color: string, a: number, b: number, dim: number, on?: number) =>
    [false, true].map((u) => ln(u ? `${base}-under` : base, u ? und(f) : surf(f),
      { 'line-color': color, 'line-width': wOr0(a, b, u), 'line-opacity': routeOpacity(dim, on) }, round));
  const circle = (id: string, filter: Filt, paint: maplibregl.CircleLayerSpecification['paint'], minzoom?: number): maplibregl.CircleLayerSpecification =>
    ({ id, type: 'circle', source: 'route', filter, ...(minzoom ? { minzoom } : {}), paint: { ...paint, 'circle-opacity': op4, 'circle-stroke-opacity': op4 } });
  const lines: [string, Filt, LineSpec['paint'], LineSpec['layout']?, number?][] = [
    ['route-ride', surf(kind('ride')), { 'line-color': rideCol, 'line-width': zoomW(3, 6), 'line-opacity': op4 }, round],
    ['route-ride-tunnel', und(kind('ride')), { 'line-color': rideCol, 'line-width': wOr0(3, 6, true), 'line-dasharray': [2, 1], 'line-opacity': routeOpacity(0.32, 0.76) }, join],
    ['route-walk', surf(walkRouted), { 'line-color': WALK, 'line-width': zoomW(3.5, 8), 'line-opacity': op4 }, round],
    ['route-walk-tunnel', und(walkRouted), { 'line-color': '#FFE199', 'line-width': wOr0(3.5, 8, true), 'line-dasharray': [2.5, 0.85], 'line-opacity': op4 }, join],
    ['route-walk-approx', ['all', kind('walk'), ['has', 'approx']], { 'line-color': WALK, 'line-width': zoomW(3.5, 8), 'line-dasharray': [1, 1.2], 'line-opacity': op4 }],
    ['route-walk-covered', kind('wcov'), { 'line-color': WALK_EDGE, 'line-width': zoomW(1, 2.2), 'line-dasharray': [2, 2], 'line-opacity': routeOpacity(0.3, 0.8) }, join, 15],
  ];
  const depths = DEPTH_BANDS.map((band) => ln('route-depth-' + band, ['==', ['get', 'band'], band], {
    'line-width': wOr0(4, 9, true), 'line-color': ['case', ['get', 'under'], dark ? '#8997A8' : '#384151', '#717784'],
    'line-translate-anchor': 'viewport', 'line-translate-transition': { duration: 0 },
    'line-translate': depthOffset(band, map.getPitch()), 'line-opacity': routeOpacity(0.15, 0.45),
  }, round, 15));
  return {
    below: [...pair('route-ride-casing', kind('ride'), casing, 5, 10, 0.5), ...lines.slice(0, 2).map((x) => ln(...x)), ...depths,
      ...pair('route-walk-casing', walkRouted, WALK_EDGE, 5, 10.5, 0.3, 0.75), ...lines.slice(2).map((x) => ln(...x))],
    above: [
      ...[false, true].map((u) => sym(u ? 'route-walk-arrows-under' : 'route-walk-arrows', u ? und(walkRouted) : surf(walkRouted), {
        ...fixed, 'symbol-placement': 'line', 'symbol-spacing': ['interpolate', ['linear'], ['zoom'], 14.5, 18, 18, 30],
        'icon-image': 'arr|k|' + theme, 'icon-size': ['interpolate', ['linear'], ['zoom'], 14.5, 0.6, 17, 1], 'icon-rotation-alignment': 'map', 'icon-padding': 0,
      }, { 'icon-opacity': op4, ...(u ? { 'icon-translate-anchor': 'viewport' as const, 'icon-translate': S.tilted ? AWAY : [0, 0] } : {}) }, 14.5)),
      circle('route-stops', kind('stop'), {
        'circle-radius': ['interpolate', ['linear'], ['zoom'], 9, ['case', ['get', 'end'], 3, 0], 13, ['case', ['get', 'end'], 5, 2.5], 17, ['case', ['get', 'end'], 7, 4.5]],
        'circle-color': casing, 'circle-stroke-color': rideCol, 'circle-stroke-width': ['case', ['get', 'end'], 3, 2],
      }),
      sym('route-portals', kind('portal'), { 'icon-image': img, 'icon-padding': 2 }, { 'icon-opacity': op4 }, 14),
      sym('route-lvl', kind('lvl'), { 'icon-image': img, 'icon-padding': 3, 'icon-anchor': 'left', 'icon-offset': [5, 0] }, { 'icon-opacity': op4 }, 16),
      sym('route-pins', kind('pin'), { ...fixed, 'icon-image': img }),
      circle('route-door', kind('door'), {
        'circle-radius': ['interpolate', ['linear'], ['zoom'], 15, 3.5, 18, 7], 'circle-color': WALK, 'circle-stroke-color': WALK_EDGE, 'circle-stroke-width': 2.5,
      }, 15),
      sym('route-signs', kind('sign'), {
        ...fixed, 'icon-image': img, 'symbol-sort-key': ['get', 'sort'], 'icon-size': ['interpolate', ['linear'], ['zoom'], 14, 0.85, 16.6, 1, 18.5, 1.15],
      }, undefined, 13),
    ],
  };
}

const LINE_OPACITIES: [string, number, number?][] = [
  ['route-ride-tunnel', 0.32, 0.76], ['route-walk-tunnel', 0.4], ['route-ride-casing', 0.5], ['route-ride-casing-under', 0.5], ['route-ride', 0.4],
  ['route-walk-casing', 0.3, 0.75], ['route-walk-casing-under', 0.3, 0.75], ['route-walk', 0.4], ['route-walk-approx', 0.4], ['route-walk-covered', 0.3, 0.8],
];
const TILT_WIDTHS: [string, number, number][] = [
  ['route-walk-tunnel', 3.5, 8], ['route-ride-tunnel', 3, 6], ['route-ride-casing-under', 5, 10], ['route-walk-casing-under', 5, 10.5],
];
export function refreshRouteHighlight() {
  if (!map.getLayer('route-ride')) return;
  const depthOp = routeOpacity(0.15, 0.45), op4 = routeOpacity(0.4);
  for (const band of DEPTH_BANDS) map.setPaintProperty('route-depth-' + band, 'line-opacity', depthOp);
  for (const [id, dim, on] of LINE_OPACITIES) map.setPaintProperty(id, 'line-opacity', routeOpacity(dim, on));
  for (const id of ['route-lvl', 'route-portals', 'route-walk-arrows', 'route-walk-arrows-under']) map.setPaintProperty(id, 'icon-opacity', op4);
  for (const id of ['route-door', 'route-stops']) for (const p of ['circle-opacity', 'circle-stroke-opacity'] as const) map.setPaintProperty(id, p, op4);
}

function chunksOf(path: LngLat[]) {
  let list = chunks.get(path);
  if (list) return list;
  list = [];
  for (let a = 0, b = 1; a < path.length - 1; a = b, b = a + 1) {
    while (b + 1 < path.length && b - a < 64 && Math.abs(path[b][0] - path[a][0]) < 0.01 && Math.abs(path[b][1] - path[a][1]) < 0.008) b++;
    const pts = path.slice(a, b + 1), xs = pts.map((p) => p[0]), ys = pts.map((p) => p[1]);
    const box = [Math.min(...xs) - 0.00015, Math.min(...ys) - 0.0001, Math.max(...xs) + 0.00015, Math.max(...ys) + 0.0001];
    list.push({ path: pts, box, coverage: '', parts: [], startsAtPortal: false });
  }
  chunks.set(path, list);
  return list;
}
function tileTracks(tile: BaseTile) {
  let tracks = tracksByTile.get(tile);
  if (tracks) return tracks;
  const features: maplibregl.GeoJSONFeature[] = [];
  tile.querySourceFeatures(features, {
    sourceLayer: 'transportation', filter: ['in', 'class', 'rail', 'transit'], worldCoordinateHelper: map.style.projection!.worldCoordinateHelper,
  });
  const lines = features.flatMap((f) => {
    const g = f.geometry, parts = g.type === 'MultiLineString' ? g.coordinates : g.type === 'LineString' ? [g.coordinates] : [];
    return parts.map((coords) => ({
      cls: f.properties.class, tunnel: f.properties.brunnel === 'tunnel', bridge: f.properties.brunnel === 'bridge', oneway: false, pts: coords as LngLat[],
    }));
  });
  const index = new DrawnLines();
  index.add(tile.tileID.canonical.key, lines);
  tracksByTile.set(tile, (tracks = { lines, index }));
  return tracks;
}
function loadedRails() {
  const manager = map.getZoom() >= 11 && map.style.tileManagers[BASE_SOURCE];
  if (!manager || !map.style.projection) return [];
  const seen = new Set<string>();
  return manager.getRenderableIds().flatMap((id) => {
    const tile = manager.getTileByID(id);
    if (!tile || seen.has(tile.tileID.canonical.key)) return [];
    const { key, x, y, z } = tile.tileID.canonical;
    seen.add(key);
    return [{ key, tile, box: [tileLng(x, z), tileLat(y + 1, z), tileLng(x + 1, z), tileLat(y, z)] }];
  });
}
function refreshRails() {
  if (!S.active || S.timer || !railPaths().length) return;
  S.timer = window.setTimeout(() => (window.requestIdleCallback ? window.requestIdleCallback(matchLoadedRails, { timeout: 500 }) : matchLoadedRails()), 1000);
}

function matchLoadedRails() {
  S.timer = 0;
  const paths = railPaths();
  if (!S.active || !paths.length) return;
  const manager = map.style.tileManagers[BASE_SOURCE], tiles = loadedRails().sort((a, b) => a.key.localeCompare(b.key));
  const coverage = tiles.map((t) => t.key).join(','), styleChanged = S.lastManager !== manager;
  if (styleChanged) for (const path of paths) chunks.delete(path);
  else if (coverage === S.lastCoverage && paths.length === S.lastPaths.length && paths.every((p, i) => p === S.lastPaths[i])) return;
  if (!styleChanged) paths.forEach((path, i) => {
    const old = S.lastPaths[i], cached = old && chunks.get(old);
    if (cached && !chunks.has(path) && path.length === old.length && path.every((p, j) => p[0] === old[j][0] && p[1] === old[j][1])) chunks.set(path, cached);
  });
  Object.assign(S, { lastManager: manager, lastPaths: paths, lastCoverage: coverage });
  let changed = false;
  const indexes = new Map<string, { rails: Pick<DrawnLines, 'covers' | 'near'>; portals: LngLat[]; hasTracks: boolean }>();
  for (const path of paths) {
    const list = chunksOf(path);
    let dirty = styleChanged || !journeyRailParts.has(path);
    for (const c of list) {
      const local = tiles.filter((t) => intersects(t.box, c.box)), key = local.map((t) => t.key).join(',');
      if (key === c.coverage) continue;
      c.coverage = key;
      let index = indexes.get(key);
      if (!index) {
        const lt = local.map((t) => tileTracks(t.tile));
        const rails: Pick<DrawnLines, 'covers' | 'near'> = { covers: () => false, near: (p, visit) => { for (const t of lt) t.index.near(p, visit); } };
        indexes.set(key, (index = { rails, hasTracks: lt.some((t) => t.index.size), portals: railPortals(lt.flatMap((t) => t.lines)) }));
      }
      const parts = index.hasTracks ? rideTunnelParts(c.path, index.rails, c.box, index.portals, snapAt(Math.min(...local.map((t) => t.tile.tileID.canonical.z)))) : [];
      const startsAtPortal = index.portals.some((p) => distM(p, c.path[0]) < 9), tunnels = parts.some((p) => p.under) ? parts : [];
      const unknown = !tunnels.length && parts.length > 0 && parts.every((p) => p.unknown);
      if (startsAtPortal !== c.startsAtPortal || unknown !== !!c.unknown || JSON.stringify(c.parts) !== JSON.stringify(tunnels)) {
        Object.assign(c, { startsAtPortal, unknown, parts: tunnels });
        dirty = true;
      }
    }
    if (!dirty) continue;
    const parts: Parts = [];
    for (const c of list) {
      for (const p of c.parts.length ? c.parts : [{ coords: c.path, under: false, portal: false, unknown: c.unknown }]) {
        const prev = parts.at(-1);
        if (prev && prev.under === p.under) {
          prev.coords.push(...p.coords.slice(1));
          if (!p.unknown) delete prev.unknown;
        } else parts.push({ ...p, coords: [...p.coords], portal: p.portal || (!!prev && p.coords[0][0] === c.path[0][0] && p.coords[0][1] === c.path[0][1] && c.startsAtPortal) });
      }
    }
    for (let k = 1; k + 1 < parts.length; k++) {
      if (parts[k].under || !parts[k].unknown || !parts[k - 1].under || !parts[k + 1].under || lengthKm(parts[k].coords) > FILL_KM) continue;
      parts[k - 1].coords.push(...parts[k].coords.slice(1), ...parts[k + 1].coords.slice(1));
      parts.splice(k--, 2);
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
function tiltRoute(force = false) {
  const tilted = map.getPitch() > 3 && SETTINGS.prefs().stations3dMap;
  if ((tilted === S.tilted && !force) || !map.getLayer('route-walk-tunnel')) return;
  S.tilted = tilted;
  for (const [id, a, b] of TILT_WIDTHS) map.setPaintProperty(id, 'line-width', tilted ? 0 : zoomW(a, b));
  for (const b of DEPTH_BANDS) map.setPaintProperty('route-depth-' + b, 'line-width', tilted ? 0 : zoomW(4, 9));
  map.setPaintProperty('route-walk-arrows-under', 'icon-translate', tilted ? AWAY : [0, 0]);
  if (!tilted && S.hasDepth) syncDepth();
}
export function setRoute(features: RouteFeature[]) {
  S.active = features.length > 0;
  const depth = features.some((f) => f.properties.band);
  if (depth && !S.hasDepth && map.getLayer('route-depth-1')) syncDepth();
  S.hasDepth = depth;
  if (!S.listening) {
    S.listening = true;
    map.on('moveend', refreshRails);
    map.on('sourcedata', (e) => { if (e.sourceId === BASE_SOURCE && (e.tile || e.sourceDataType === 'content')) refreshRails(); });
    SETTINGS.onChange((patch) => {
      if ('stations3dMap' in patch && map.getLayer('route-depth-1')) {
        tiltRoute();
        syncDepth();
      }
    });
    map.on('pitch', () => {
      tiltRoute();
      if (S.hasDepth && !S.tilted && map.getLayer('route-depth-1')) syncDepth();
    });
    map.on('styledata', () => tiltRoute(true));
  }
  if (features.length && railPaths().some((path) => !journeyRailParts.has(path))) refreshRails();
  ROUTE_FC.features = features;
  map.getSource<maplibregl.GeoJSONSource>('route')?.setData(ROUTE_FC);
}
