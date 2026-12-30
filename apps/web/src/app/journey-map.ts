import { MAP_BOUNDS, map } from './map.ts';
import { journeyRailParts, routeLegs, type JourneyStep } from './journey-steps.ts';
import { distM, lengthKm, tileLat, tileLng } from '../geo.ts';
import { DrawnLines, FILL_KM, railPortals, rideTunnelParts, type TileLine } from '../live-lines.ts';
import { journey, tracking } from './state.ts';
import { transit } from './transit.ts';
import { s3Plan } from './station-walk.ts';
import { SETTINGS } from '../settings.ts';
import { Mode } from '../kante-api.ts';
type Parts = ReturnType<typeof rideTunnelParts>;
type Chunk = {
  path: LngLat[];
  box: number[];
  coverage: string;
  parts: Parts;
  startsAtPortal: boolean;
  unknown?: boolean;
};
export const [journeyEl, jHead, jBody, jFoot, jHandle] = ['journey', 'jHead', 'jBody', 'jFoot', 'jHandle'].map(
  (id) => document.getElementById(id)!,
);
const BASE_SOURCE = 'base_v1.0.0';
const RAIL_MODES = new Set<Mode | undefined>([Mode.RAIL, Mode.RACK, Mode.TRAM, Mode.METRO, Mode.FUNICULAR]);
const S = {
  listening: false,
  active: false,
  timer: 0,
  lastPaths: [] as LngLat[][],
  lastCoverage: '',
  lastManager: undefined as unknown,
};
const chunks = new WeakMap<LngLat[], Chunk[]>(),
  tracksByTile = new WeakMap<object, { lines: TileLine[]; index: DrawnLines }>();
const snapAt = (z: number) => (z >= 14 ? 4 : z === 13 ? 8 : z === 12 ? 15 : 30);
const railPaths = () =>
  journey.steps.flatMap((st) =>
    st.type === 'ride' && st.path !== st.stops && st.s.legs.some((l) => RAIL_MODES.has(l.line?.mode)) ? [st.path] : [],
  );
const intersects = (a: number[], b: number[]) => a[0] <= b[2] && a[1] <= b[3] && a[2] >= b[0] && a[3] >= b[1];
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
let hasRides = false;
export let transitView = false;
function updateTransitView() {
  const step = journey.steps[journey.step],
    next = hasRides && map.getZoom() < (journey.overview || step?.type === 'ride' ? 16.5 : 12);
  if (transitView === next) return false;
  transitView = next;
  transit('quiet', next);
  if (map.style?._loaded) map.setGlobalStateProperty('transit', next);
  return true;
}
function syncTransitView() {
  if (!updateTransitView()) return;
  if (railPaths().some((path) => journeyRailParts.get(path)?.some((p) => p.under))) setRoute(journey.steps);
  if (!transitView) refreshRails();
}
export const friendPaths = (): LngLat[][] => (journey.join && !journey.join.asking ? journey.join.paths : []);

export const startPin = (you: LngLat | null) => transit('location', you);
export function refreshRouteHighlight() {
  syncTransitView();
  const p = tracking.hooks?.journeyProgress?.();
  transit('progress', {
    step: p?.i,
    km: p?.walkedKmIn ?? p?.kmIn ?? 0,
    focus: journey.overview ? undefined : journey.step,
  });
}
/** A storey where the station's own heights are not known. */
const STOREY = 4.5;
function heightsOf(st: JourneyStep, levels: (number | null | undefined)[]): number[] {
  const plan = s3Plan(st),
    table = plan ? window.STATION3D?.[plan.key]?.levels : undefined;
  const z = (id: number): number => {
    if (!table || table.length < 2) return id * STOREY;
    const last = table[table.length - 1],
      known = table.find((l) => l.id === id);
    return known?.z ?? (id < table[0].id ? table[0].z - (table[0].id - id) * STOREY : last.z + (id - last.id) * STOREY);
  };
  return levels.map((level) => {
    const at = level ?? 0,
      low = Math.floor(at);
    return z(low) + (z(Math.ceil(at)) - z(low)) * (at - low);
  });
}
/** The lines above the ground: houses make way for them. */
export const ROUTE = { paths: [] as LngLat[][] };
export function previewRoute(steps: JourneyStep[]) {
  // (its lines alone)
  transit(
    'route',
    routeLegs(steps).map(({ calls: _, ...leg }) => leg),
  );
}
export function setRoute(steps: JourneyStep[]) {
  hasRides = steps.some((s) => s.type === 'ride');
  updateTransitView();
  const legs = routeLegs(steps, !transitView, SETTINGS.prefs().stations3dMap ? heightsOf : undefined);
  ROUTE.paths = legs.flatMap((l) => (l.rail ? l.rail.filter((p) => !p.under).map((p) => p.path) : [l.path]));
  if (S.active !== !!legs.length)
    map.setMaxBounds(
      (S.active = !!legs.length)
        ? [
            [0, 40],
            [17, 53],
          ]
        : MAP_BOUNDS,
    );
  if (!S.listening) {
    S.listening = true;
    SETTINGS.onChange((patch) => 'stations3dMap' in patch && S.active && setRoute(journey.steps));
    map.on('zoomend', syncTransitView);
    map.on('moveend', refreshRails);
    map.on(
      'sourcedata',
      (e) => e.sourceId === BASE_SOURCE && (e.tile || e.sourceDataType === 'content') && refreshRails(),
    );
  }
  if (legs.length && railPaths().some((path) => !journeyRailParts.has(path))) refreshRails();
  transit('route', [...legs, ...(legs.length ? friendPaths().map((path) => ({ kind: 'friend', step: 0, path })) : [])]);
  refreshRouteHighlight();
  globalThis.dispatchEvent?.(new Event('app:route-drawn'));
}
