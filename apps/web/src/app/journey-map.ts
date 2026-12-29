import { MAP_BOUNDS, map } from './map.ts';
import { lookIs13 } from '../shell/look.ts';
import { journeyRailParts, stepFeatures, type JourneyStep } from './journey-steps.ts';
import { distM, lengthKm, tileLat, tileLng } from '../geo.ts';
import { DrawnLines, FILL_KM, SLICES_FROM_ZOOM, railPortals, rideTunnelParts, type TileLine } from '../live-lines.ts';
import { journey, searchState } from './state.ts';
import { viasOf } from '../shared-journey.ts';
import { SETTINGS } from '../settings.ts';
import type { Theme } from '../theme.ts';
import { Mode } from '../kante-api.ts';
import { endQuickLine, handOver } from './quick-line.ts';

export interface RouteFeatureProps {
  name?: string;
  next?: boolean;
  showAt?: number;
  alighting?: boolean;
  transfer?: boolean;
  edge?: string;
  dedge?: string;
  kind: 'ride' | 'walk' | 'stop' | 'sign' | 'lvl' | 'pin' | 'wcov' | 'door' | 'depth' | 'portal' | 'friend';
  under?: boolean;
  /** How deep in a tunnel, 0 to 1; `tier`: drawn only from SLICES_FROM_ZOOM on, or only further out. */
  deep?: number;
  tier?: 'far' | 'near';
  band?: number;
  step: number;
  done?: boolean;
  color?: string;
  end?: boolean;
  img?: string;
  sort?: number;
  approx?: boolean;
  pinned?: boolean;
}
export type RouteFeature = GeoJSON.Feature<GeoJSON.LineString | GeoJSON.Point, RouteFeatureProps>;
type Expr = maplibregl.ExpressionSpecification;
type Filt = maplibregl.FilterSpecification;
type LineSpec = maplibregl.LineLayerSpecification;
type Parts = ReturnType<typeof rideTunnelParts>;
type Chunk = {
  path: LngLat[];
  box: number[];
  coverage: string;
  parts: Parts;
  startsAtPortal: boolean;
  unknown?: boolean;
};
export const ROUTE_FC: GeoJSON.FeatureCollection<GeoJSON.LineString | GeoJSON.Point, RouteFeatureProps> = {
  type: 'FeatureCollection',
  features: [],
};
export const [journeyEl, jHead, jBody, jFoot, jHandle] = ['journey', 'jHead', 'jBody', 'jFoot', 'jHandle'].map(
  (id) => document.getElementById(id)!,
);
export const WALK = '#FFD34B';
const WALK_EDGE = '#14161A',
  DEPTH_BANDS = [1, 2, 3, 4, 5, 6, 7, 8],
  AWAY: [number, number] = [0, 1e5],
  BASE_SOURCE = 'base_v1.0.0';
const PINNED_M = 150,
  AT_STATION_M = 700; // (a station's pin may be far from the platform)
const RAIL_MODES = new Set<Mode | undefined>([Mode.RAIL, Mode.RACK, Mode.TRAM, Mode.METRO, Mode.FUNICULAR]);
const look13 = lookIs13();
/** How strong what lies behind you still is. */
export const DONE_OPACITY = 0.27;
/** How strong a ride line is deep in a tunnel (iOS `FlatLines.shares.y`), and how much of its width feathers softly at each rim (iOS `LineShader.feather` = 0.5 of half-width). */
export const TUNNEL_OPACITY = 0.36,
  TUNNEL_FEATHER = 0.25;
/** Widths at zoom 10 and 17; the new look's are JourneyMapLayer.swift's, where a walk is dots without an edge (map13-route.ts). */
export const W: Record<'edge' | 'ride' | 'walk' | 'walkEdge', [number, number]> = look13
  ? { edge: [9, 10.5], ride: [6.5, 8], walk: [3.5, 6], walkEdge: [0, 0] }
  : { edge: [12, 13], ride: [7, 8], walk: [3.5, 8], walkEdge: [5, 10.5] };
const S = {
  tilted: false,
  listening: false,
  active: false,
  hasDepth: false,
  timer: 0,
  lastPaths: [] as LngLat[][],
  lastCoverage: '',
  lastManager: undefined as unknown,
};
const chunks = new WeakMap<LngLat[], Chunk[]>(),
  tracksByTile = new WeakMap<object, { lines: TileLine[]; index: DrawnLines }>();
const setP = (...a: Parameters<typeof map.setPaintProperty>) => map.setPaintProperty(...a);
const eq = (p: string, v: unknown): Expr => ['==', ['get', p], v] as Expr;
const interp = (...stops: unknown[]): Expr => ['interpolate', ['linear'], ['zoom'], ...stops] as Expr;
const zoomW = (a: number, b: number) => interp(10, a, 17, b);
const routeOpacity = (dim: number, on = 1): Expr => [
  '*',
  ['case', eq('done', true), DONE_OPACITY, 1],
  journey.overview ? on : ['case', eq('step', journey.step), on, dim],
];
const deepOf: Expr = ['coalesce', ['get', 'deep'], 1];
const inTier: Expr = [
  'any',
  ['!', ['has', 'tier']],
  ['==', ['get', 'tier'], ['case', ['>=', ['zoom'], SLICES_FROM_ZOOM], 'near', 'far']],
];
const tunnelOpacity = (dim: number): Expr => ['*', routeOpacity(dim), ['-', 1, ['*', 1 - TUNNEL_OPACITY, deepOf]]];
const tunnelCasingOpacity = (dim: number): Expr => ['*', routeOpacity(dim), ['-', 1, deepOf]];
const tunnelBlur = (a: number, b: number): Expr =>
  interp(10, ['*', deepOf, a * TUNNEL_FEATHER], 17, ['*', deepOf, b * TUNNEL_FEATHER]);
const depthOffset = (band: number, pitch: number): [number, number] =>
  SETTINGS.prefs().stations3dMap ? [0, band * 1.65 * Math.sin((pitch * Math.PI) / 180)] : [0, 0];
const snapAt = (z: number) => (z >= 14 ? 4 : z === 13 ? 8 : z === 12 ? 15 : 30);
const railPaths = () =>
  journey.steps.flatMap((st) =>
    st.type === 'ride' && st.path !== st.stops && st.s.legs.some((l) => RAIL_MODES.has(l.line?.mode)) ? [st.path] : [],
  );
const intersects = (a: number[], b: number[]) => a[0] <= b[2] && a[1] <= b[3] && a[2] >= b[0] && a[3] >= b[1];
export function routeLayers(theme: Theme): {
  below: maplibregl.LayerSpecification[];
  above: maplibregl.LayerSpecification[];
} {
  const dark = theme === 'dark',
    casing = dark ? '#0B0D10' : '#FFFFFF',
    edge: Expr = ['get', dark ? 'dedge' : 'edge'],
    ink: Expr = ['get', 'color'];
  const names = dark ? '#ffffff' : '#121a28',
    vis = (a: string, b: string): Expr => ['case', ['global-state', 'transit'], a, b];
  const schematic = vis('visible', 'none'),
    streets = vis('none', 'visible'),
    veil = (op: number): Expr => ['case', ['global-state', 'transit'], op, 0];
  const stopVisible: Expr = ['any', eq('next', true), ['>=', ['zoom'], ['coalesce', ['get', 'showAt'], 0]]];
  const kind = (k: RouteFeatureProps['kind']) => eq('kind', k),
    walkRouted: Expr = ['all', kind('walk'), ['!', ['has', 'approx']]];
  const round: LineSpec['layout'] = { 'line-cap': 'round', 'line-join': 'round' },
    join: LineSpec['layout'] = { 'line-join': 'round' };
  const img: Expr = ['concat', ['get', 'img'], '|' + theme],
    op4 = routeOpacity(0.4),
    fixed = { 'icon-allow-overlap': true, 'icon-ignore-placement': true };
  const surf = (f: Expr): Filt => ['all', f, ['!', ['has', 'under']]],
    und = (f: Expr): Filt => ['all', f, eq('under', true)];
  const wOr0 = (a: number, b: number, u: boolean) => (u && S.tilted ? 0 : zoomW(a, b)),
    endCase = (a: number, b: number): Expr => ['case', ['get', 'end'], a, b];
  const ln = (
    id: string,
    filter: Filt,
    paint: LineSpec['paint'],
    layout?: LineSpec['layout'],
    minzoom?: number,
  ): LineSpec => ({
    id,
    type: 'line',
    source: 'route',
    filter,
    ...(layout && { layout }),
    ...(minzoom && { minzoom }),
    paint,
  });
  const sym = (
    id: string,
    filter: Filt,
    layout: maplibregl.SymbolLayerSpecification['layout'],
    paint?: maplibregl.SymbolLayerSpecification['paint'],
    minzoom?: number,
  ) => ({
    id,
    type: 'symbol' as const,
    source: 'route',
    filter,
    ...(minzoom && { minzoom }),
    layout,
    ...(paint && { paint }),
  });
  const pair = (base: string, f: Expr, color: string | Expr, a: number, b: number, dim: number, on?: number) =>
    [false, true].map((u) =>
      ln(
        u ? `${base}-under` : base,
        u ? und(f) : surf(f),
        { 'line-color': color, 'line-width': wOr0(a, b, u), 'line-opacity': routeOpacity(dim, on) },
        round,
      ),
    );
  const circle = (
    id: string,
    filter: Filt,
    paint: maplibregl.CircleLayerSpecification['paint'],
    minzoom?: number,
  ): maplibregl.CircleLayerSpecification => ({
    id,
    type: 'circle',
    source: 'route',
    filter,
    ...(minzoom && { minzoom }),
    paint: { ...paint, 'circle-opacity': op4, 'circle-stroke-opacity': op4 },
  });
  const lit = (v: unknown): Expr => ['literal', v] as Expr;
  return {
    below: [
      {
        id: 'route-veil',
        type: 'background',
        paint: {
          'background-color': dark ? '#141a24' : '#f6f8fa',
          'background-opacity-transition': { duration: 180 },
          'background-opacity': interp(
            8,
            veil(dark ? 0.38 : 0.44),
            12,
            veil(dark ? 0.58 : 0.6),
            14,
            veil(dark ? 0.78 : 0.7),
            15.5,
            veil(dark ? 0.8 : 0.68),
            16.6,
            0,
          ),
        },
      },
      ln('route-friend', kind('friend'), {
        'line-color': dark ? '#8997A8' : '#717784',
        'line-width': zoomW(4, 6),
        'line-dasharray': [1.6, 1.4],
      }),
      ln(
        'route-ride-casing',
        surf(kind('ride')),
        { 'line-color': edge, 'line-width': zoomW(...W.edge), 'line-opacity': routeOpacity(0.5) },
        join,
      ),
      ln(
        'route-ride-casing-under',
        ['all', kind('ride'), eq('under', true), inTier, ['<', deepOf, 1]],
        { 'line-color': edge, 'line-width': wOr0(...W.edge, true), 'line-opacity': tunnelCasingOpacity(0.5) },
        join,
      ),
      ln(
        'route-ride-tunnel',
        ['all', kind('ride'), eq('under', true), inTier],
        {
          'line-color': ink,
          'line-width': wOr0(...W.ride, true),
          'line-blur': tunnelBlur(...W.ride),
          'line-opacity': tunnelOpacity(0.4),
        },
        join,
      ),
      ln(
        'route-ride',
        surf(kind('ride')),
        { 'line-color': ink, 'line-width': zoomW(...W.ride), 'line-opacity': op4 },
        round,
      ),
      ...DEPTH_BANDS.map((band) =>
        ln(
          'route-depth-' + band,
          eq('band', band),
          {
            'line-width': wOr0(4, 9, true),
            'line-translate-anchor': 'viewport',
            'line-color': ['case', ['get', 'under'], dark ? '#8997A8' : '#384151', '#717784'],
            'line-translate-transition': { duration: 0 },
            'line-translate': depthOffset(band, map.getPitch()),
            'line-opacity': routeOpacity(0.15, 0.45),
          },
          round,
          15,
        ),
      ),
      ...pair('route-walk-casing', walkRouted, WALK_EDGE, ...W.walkEdge, 0.3, 0.75),
      ln(
        'route-walk',
        surf(walkRouted),
        { 'line-color': WALK, 'line-width': zoomW(...W.walk), 'line-opacity': op4 },
        round,
      ),
      ln(
        'route-walk-tunnel',
        und(walkRouted),
        {
          'line-color': '#FFE199',
          'line-width': wOr0(...W.walk, true),
          'line-dasharray': [2.5, 0.85],
          'line-opacity': op4,
        },
        join,
      ),
      ln('route-walk-approx', ['all', kind('walk'), ['has', 'approx']], {
        'line-color': WALK,
        'line-width': zoomW(...W.walk),
        'line-dasharray': [1, 1.2],
        'line-opacity': op4,
      }),
      ln(
        'route-walk-covered',
        kind('wcov'),
        {
          'line-color': WALK_EDGE,
          'line-width': zoomW(1, 2.2),
          'line-dasharray': [2, 2],
          'line-opacity': routeOpacity(0.3, 0.8),
        },
        join,
        15,
      ),
    ],
    above: [
      ...[false, true].map((u) =>
        sym(
          u ? 'route-walk-arrows-under' : 'route-walk-arrows',
          u ? und(walkRouted) : surf(walkRouted),
          {
            ...fixed,
            'symbol-placement': 'line',
            'symbol-spacing': interp(14.5, 18, 18, 30),
            'icon-image': 'arr|k|' + theme,
            'icon-size': interp(14.5, 0.6, 17, 1),
            'icon-rotation-alignment': 'map',
            'icon-padding': 0,
          },
          {
            'icon-opacity': op4,
            ...(u && { 'icon-translate-anchor': 'viewport' as const, 'icon-translate': S.tilted ? AWAY : [0, 0] }),
          },
          14.5,
        ),
      ),
      {
        id: 'route-interchange',
        type: 'circle',
        source: 'route',
        filter: ['all', stopVisible, ['!=', ['get', 'pinned'], true], ['any', eq('transfer', true), eq('next', true)]],
        layout: { visibility: schematic },
        paint: { 'circle-radius': 10, 'circle-color': casing, 'circle-stroke-color': names, 'circle-stroke-width': 2 },
      },
      circle('route-stops', ['all', kind('stop'), stopVisible, ['!=', ['get', 'pinned'], true]], {
        'circle-color': edge,
        'circle-stroke-color': ink,
        'circle-stroke-width': endCase(3, 2.5),
        'circle-radius': interp(9, endCase(5, 2.5), 14, endCase(6, 4), 17, endCase(7, 4.5)),
      }),
      sym(
        'route-labels',
        [
          'all',
          stopVisible,
          ['has', 'name'],
          ['!=', ['get', 'done'], true],
          ['any', ['>=', ['zoom'], 14], eq('end', true), eq('next', true)],
        ],
        {
          visibility: schematic,
          'text-field': ['get', 'name'],
          'text-font': ['Frutiger Neue Bold'],
          'text-max-width': 11,
          'text-padding': 6,
          'symbol-sort-key': ['case', ['get', 'end'], 0, eq('next', true), 1, 2],
          'text-size': ['case', ['get', 'end'], 16, eq('next', true), 15, 13],
          'text-variable-anchor-offset': [
            'case',
            eq('alighting', true),
            lit(['bottom', [0, -2.6], 'top', [0, 1.1]]),
            ['get', 'end'],
            lit(['top', [0, 1.1], 'bottom', [0, -2.6]]),
            eq('next', true),
            lit(['left', [1.2, 0], 'right', [-1.2, 0], 'bottom', [0, -1.3]]),
            lit(['top', [0, 1.1], 'bottom', [0, -1.1], 'left', [1.1, 0], 'right', [-1.1, 0]]),
          ],
        },
        { 'text-color': names, 'text-halo-color': casing, 'text-halo-width': 2.5, 'text-opacity': routeOpacity(0.7) },
      ),
      sym(
        'route-portals',
        kind('portal'),
        { visibility: streets, 'icon-image': img, 'icon-padding': 2 },
        { 'icon-opacity': op4 },
        14,
      ),
      sym(
        'route-lvl',
        kind('lvl'),
        { 'icon-image': img, 'icon-padding': 3, 'icon-anchor': 'left', 'icon-offset': [5, 0] },
        { 'icon-opacity': op4 },
        16,
      ),
      sym('route-pins', kind('pin'), { ...fixed, 'icon-image': img }),
      circle(
        'route-door',
        kind('door'),
        {
          'circle-radius': interp(15, 3.5, 18, 7),
          'circle-color': WALK,
          'circle-stroke-color': WALK_EDGE,
          'circle-stroke-width': 2.5,
        },
        15,
      ),
      sym(
        'route-signs',
        kind('sign'),
        {
          ...fixed,
          visibility: streets,
          'icon-image': img,
          'symbol-sort-key': ['get', 'sort'],
          'icon-size': interp(14, 0.85, 16.6, 1, 18.5, 1.15),
        },
        undefined,
        13,
      ),
    ],
  };
}
const LINE_OPACITIES: [string, number, number?][] = look13
  ? [
      ['route-walk-tunnel', 0.4, 0.5],
      ['route-ride-casing', 0.5],
      ['route-ride', 0.4],
      ['route-walk', 0.4],
      ['route-walk-approx', 0.4, 0.6],
      ['route-walk-covered', 0.4, 0.6],
    ]
  : [
      ['route-walk-tunnel', 0.4],
      ['route-ride-casing', 0.5],
      ['route-ride', 0.4],
      ['route-walk-casing', 0.3, 0.75],
      ['route-walk-casing-under', 0.3, 0.75],
      ['route-walk', 0.4],
      ['route-walk-approx', 0.4],
      ['route-walk-covered', 0.3, 0.8],
    ];
const TILT_WIDTHS: [string, number, number][] = [
  ['route-walk-tunnel', ...W.walk],
  ['route-ride-tunnel', ...W.ride],
  ['route-ride-casing-under', ...W.edge],
  ['route-walk-casing-under', ...W.walkEdge],
];
export function refreshRouteHighlight() {
  syncTransitView();
  if (!map.getLayer('route-ride')) return;
  const depthOp = routeOpacity(0.15, 0.45),
    op4 = routeOpacity(0.4);
  setP('route-labels', 'text-opacity', routeOpacity(0.7));
  for (const band of DEPTH_BANDS) setP('route-depth-' + band, 'line-opacity', depthOp);
  for (const [id, dim, on] of LINE_OPACITIES) setP(id, 'line-opacity', routeOpacity(dim, on));
  setP('route-ride-tunnel', 'line-opacity', tunnelOpacity(0.4));
  setP('route-ride-casing-under', 'line-opacity', tunnelCasingOpacity(0.5));
  for (const id of ['route-lvl', 'route-portals', 'route-walk-arrows', 'route-walk-arrows-under'])
    setP(id, 'icon-opacity', op4);
  for (const id of ['route-door', 'route-stops'])
    for (const p of ['circle-opacity', 'circle-stroke-opacity'] as const) setP(id, p, op4);
}
function chunksOf(path: LngLat[]) {
  if (chunks.has(path)) return chunks.get(path)!;
  const list: Chunk[] = [];
  for (let a = 0, b = 1; a < path.length - 1; a = b, b = a + 1) {
    while (
      b + 1 < path.length &&
      b - a < 64 &&
      Math.abs(path[b][0] - path[a][0]) < 0.01 &&
      Math.abs(path[b][1] - path[a][1]) < 0.008
    )
      b++;
    const pts = path.slice(a, b + 1),
      xs = pts.map((p) => p[0]),
      ys = pts.map((p) => p[1]);
    const box = [
      Math.min(...xs) - 0.00015,
      Math.min(...ys) - 0.0001,
      Math.max(...xs) + 0.00015,
      Math.max(...ys) + 0.0001,
    ];
    list.push({ path: pts, box, coverage: '', parts: [], startsAtPortal: false });
  }
  return chunks.set(path, list).get(path)!;
}
function tileTracks(tile: NonNullable<ReturnType<(typeof map.style.tileManagers)[string]['getTileByID']>>) {
  if (tracksByTile.has(tile)) return tracksByTile.get(tile)!;
  const features: maplibregl.GeoJSONFeature[] = [],
    index = new DrawnLines();
  tile.querySourceFeatures(features, {
    sourceLayer: 'transportation',
    filter: ['in', 'class', 'rail', 'transit'],
    worldCoordinateHelper: map.style.projection!.worldCoordinateHelper,
  });
  const lines = features.flatMap(({ geometry: g, properties: p }) =>
    (g.type === 'MultiLineString' ? g.coordinates : g.type === 'LineString' ? [g.coordinates] : []).map((pts) => ({
      cls: p.class,
      tunnel: p.brunnel === 'tunnel',
      bridge: p.brunnel === 'bridge',
      oneway: false,
      pts: pts as LngLat[],
    })),
  );
  index.add(tile.tileID.canonical.key, lines);
  return tracksByTile.set(tile, { lines, index }).get(tile)!;
}
function loadedRails() {
  const m = map.getZoom() >= 11 && map.style.tileManagers[BASE_SOURCE],
    seen = new Set<string>();
  return !m || !map.style.projection
    ? []
    : m.getRenderableIds().flatMap((id) => {
        const tile = m.getTileByID(id),
          c = tile?.tileID.canonical;
        if (!c || seen.has(c.key)) return [];
        seen.add(c.key);
        return [
          {
            key: c.key,
            tile: tile!,
            box: [tileLng(c.x, c.z), tileLat(c.y + 1, c.z), tileLng(c.x + 1, c.z), tileLat(c.y, c.z)],
          },
        ];
      });
}
const refreshRails = () =>
  void (
    S.active &&
    !transitView &&
    !S.timer &&
    railPaths().length &&
    (S.timer = window.setTimeout(
      () =>
        window.requestIdleCallback
          ? window.requestIdleCallback(matchLoadedRails, { timeout: 500 })
          : matchLoadedRails(),
      1000,
    ))
  );
function matchLoadedRails() {
  S.timer = 0;
  const paths = railPaths();
  if (!S.active || transitView || !paths.length) return;
  const manager = map.style.tileManagers[BASE_SOURCE],
    tiles = loadedRails().sort((a, b) => a.key.localeCompare(b.key));
  const coverage = tiles.map((t) => t.key).join(','),
    styleChanged = S.lastManager !== manager;
  if (styleChanged) paths.forEach((path) => chunks.delete(path));
  else if (
    coverage === S.lastCoverage &&
    paths.length === S.lastPaths.length &&
    paths.every((p, i) => p === S.lastPaths[i])
  )
    return;
  else
    paths.forEach((path, i) => {
      const old = S.lastPaths[i],
        cached = old && chunks.get(old);
      if (
        cached &&
        !chunks.has(path) &&
        path.length === old.length &&
        path.every((p, j) => p[0] === old[j][0] && p[1] === old[j][1])
      )
        chunks.set(path, cached);
    });
  Object.assign(S, { lastManager: manager, lastPaths: paths, lastCoverage: coverage });
  let changed = false;
  const indexes = new Map<
    string,
    { rails: Pick<DrawnLines, 'covers' | 'near'>; portals: LngLat[]; hasTracks: boolean }
  >();
  for (const path of paths) {
    const list = chunksOf(path);
    let dirty = styleChanged || !journeyRailParts.has(path);
    for (const c of list) {
      const local = tiles.filter((t) => intersects(t.box, c.box)),
        key = local.map((t) => t.key).join(',');
      if (key === c.coverage) continue;
      c.coverage = key;
      let index = indexes.get(key);
      if (!index) {
        const lt = local.map((t) => tileTracks(t.tile));
        const rails: Pick<DrawnLines, 'covers' | 'near'> = {
          covers: () => false,
          near: (p, visit) => lt.forEach((t) => t.index.near(p, visit)),
        };
        indexes.set(
          key,
          (index = {
            rails,
            hasTracks: lt.some((t) => t.index.size),
            portals: railPortals(lt.flatMap((t) => t.lines)),
          }),
        );
      }
      const parts = index.hasTracks
        ? rideTunnelParts(
            c.path,
            index.rails,
            c.box,
            index.portals,
            snapAt(Math.min(...local.map((t) => t.tile.tileID.canonical.z))),
          )
        : [];
      const startsAtPortal = index.portals.some((p) => distM(p, c.path[0]) < 9),
        tunnels = parts.some((p) => p.under) ? parts : [];
      const unknown = !tunnels.length && parts.length > 0 && parts.every((p) => p.unknown);
      if (
        startsAtPortal !== c.startsAtPortal ||
        unknown !== !!c.unknown ||
        JSON.stringify(c.parts) !== JSON.stringify(tunnels)
      ) {
        Object.assign(c, { startsAtPortal, unknown, parts: tunnels });
        dirty = true;
      }
    }
    if (!dirty) continue;
    const parts: Parts = [];
    for (const c of list)
      for (const p of c.parts.length
        ? c.parts
        : [{ coords: c.path, under: false, portal: false, unknown: c.unknown }]) {
        const prev = parts.at(-1);
        if (prev && prev.under === p.under) {
          prev.coords.push(...p.coords.slice(1));
          if (!p.unknown) delete prev.unknown;
        } else
          parts.push({
            ...p,
            coords: [...p.coords],
            portal:
              p.portal ||
              (!!prev && p.coords[0][0] === c.path[0][0] && p.coords[0][1] === c.path[0][1] && c.startsAtPortal),
          });
      }
    for (let k = 1; k + 1 < parts.length; k++) {
      if (
        parts[k].under ||
        !parts[k].unknown ||
        !parts[k - 1].under ||
        !parts[k + 1].under ||
        lengthKm(parts[k].coords) > FILL_KM
      )
        continue;
      parts[k - 1].coords.push(...parts[k].coords.slice(1), ...parts[k + 1].coords.slice(1));
      parts.splice(k--, 2);
    }
    for (const p of parts) delete p.unknown;
    const previous = journeyRailParts.get(path);
    if (
      (parts.some((p) => p.under) || previous?.some((p) => p.under)) &&
      JSON.stringify(parts) !== JSON.stringify(previous)
    )
      changed = true;
    journeyRailParts.set(path, parts);
  }
  if (changed) setRoute(journey.steps);
}
const syncDepth = () =>
  DEPTH_BANDS.forEach((b) => setP('route-depth-' + b, 'line-translate', depthOffset(b, map.getPitch())));
function tiltRoute(force = false) {
  const tilted = map.getPitch() > 3 && SETTINGS.prefs().stations3dMap;
  if ((tilted === S.tilted && !force) || !map.getLayer('route-walk-tunnel')) return;
  S.tilted = tilted;
  for (const [id, a, b] of TILT_WIDTHS) setP(id, 'line-width', tilted ? 0 : zoomW(a, b));
  for (const b of DEPTH_BANDS) setP('route-depth-' + b, 'line-width', tilted ? 0 : zoomW(4, 9));
  setP('route-walk-arrows-under', 'icon-translate', tilted ? AWAY : [0, 0]);
  if (!tilted && S.hasDepth) syncDepth();
}
let hasRides = false;
export let transitView = false;
function updateTransitView() {
  const step = journey.steps[journey.step],
    next = hasRides && map.getZoom() < (journey.overview || step?.type === 'ride' ? 16.5 : 12);
  if (transitView === next) return false;
  transitView = next;
  if (map.getLayer('route-veil')) map.setGlobalStateProperty('transit', next);
  return true;
}
function syncTransitView() {
  if (!updateTransitView()) return;
  if (railPaths().some((path) => journeyRailParts.get(path)?.some((p) => p.under))) setRoute(journey.steps);
  if (!transitView) refreshRails();
}
export const friendPaths = (): LngLat[][] => (journey.join && !journey.join.asking ? journey.join.paths : []);
const AT_START_M = 60;
let youAt: LngLat | null = null;
/** The new look has no pin for the start while you stand at it: your own dot is there (JourneyMapLayer's `atStart`). */
export function startPin(you: LngLat | null = youAt) {
  youAt = you;
  if (!look13 || !map.getLayer('route-pins')) return;
  const at = ROUTE_FC.features.find((f) => f.properties.kind === 'pin')?.geometry.coordinates as LngLat | undefined,
    seen = you && at && distM(you, at) <= AT_START_M ? 0 : 1;
  if ((map.getPaintProperty('route-pins', 'icon-opacity') ?? 1) !== seen) setP('route-pins', 'icon-opacity', seen);
}
export function setRoute(steps: JourneyStep[]) {
  hasRides = steps.some((step) => step.type === 'ride');
  updateTransitView();
  const features = stepFeatures(steps, !transitView),
    depth = features.some((f) => f.properties.band);
  if (S.active !== features.length > 0)
    map.setMaxBounds(
      (S.active = features.length > 0)
        ? [
            [0, 40],
            [17, 53],
          ]
        : MAP_BOUNDS,
    );
  // (the new look has one mark for an end: under the trip's pin no ring of the line; its name stays)
  if (lookIs13()) {
    const from = searchState.tripStart?.lngLat,
      to = journey.dest?.lngLat,
      vias = viasOf(journey.via).map((v) => v.lngLat);
    const near = (p: LngLat | undefined, at: LngLat, m: number) => !!p && distM(p, at) < m;
    for (const { geometry: g, properties: p } of features)
      if (p.kind === 'stop' && p.end && g.type === 'Point') {
        const at = g.coordinates as LngLat;
        p.pinned =
          near(from, at, p.step ? PINNED_M : AT_STATION_M) ||
          near(to, at, steps[p.step + 1]?.type === 'arrive' ? AT_STATION_M : PINNED_M) ||
          vias.some((v) => near(v, at, AT_STATION_M));
      }
  }
  if (depth && !S.hasDepth && map.getLayer('route-depth-1')) syncDepth();
  S.hasDepth = depth;
  if (!S.listening) {
    S.listening = true;
    const onPitch = (all?: boolean) => {
      tiltRoute();
      if ((all || (S.hasDepth && !S.tilted)) && map.getLayer('route-depth-1')) syncDepth();
    };
    for (const [ev, fn] of [
      ['zoomend', syncTransitView],
      ['moveend', refreshRails],
      ['styledata', () => (tiltRoute(true), startPin())],
      ['pitch', () => onPitch()],
    ] as const)
      map.on(ev, fn);
    map.on(
      'sourcedata',
      (e) => e.sourceId === BASE_SOURCE && (e.tile || e.sourceDataType === 'content') && refreshRails(),
    );
    SETTINGS.onChange((patch) => 'stations3dMap' in patch && map.getLayer('route-depth-1') && onPitch(true));
  }
  if (features.length && railPaths().some((path) => !journeyRailParts.has(path))) refreshRails();
  if (features.length)
    features.unshift(
      ...friendPaths().map(
        (coordinates): RouteFeature => ({
          type: 'Feature',
          geometry: { type: 'LineString', coordinates },
          properties: { kind: 'friend', step: -1 },
        }),
      ),
    );
  ROUTE_FC.features = features;
  map.getSource<maplibregl.GeoJSONSource>('route')?.setData(ROUTE_FC);
  startPin();
  features.length ? handOver() : endQuickLine();
}
