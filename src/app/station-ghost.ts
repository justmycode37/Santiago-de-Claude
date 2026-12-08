// ---------- Train stations as glass on the tilted map (docs/map-terrain.md) ----------
// The tilted map stands no building up except train stations: their buildings as glass volumes with a clean outline,
// their floors over and under the street as glass plates, the ground over what lies under it frosted
// (ghost-geometry.ts). Not for finding the way (that is the route's), but to see at a glance what the station is like.
// To the buildings the station's data has, the base map's buildings that stand over its platforms and halls are added
// (its halls and platform roofs, with their heights), once the map has their tiles. The four stations nearest the
// middle of the map are drawn (ghost-layer.ts). Their data is fetched as soon as the map is close enough, also while
// it is flat, so a tilt shows them at once.
import { map } from './map.ts';
import { PLATFORMS } from './platforms.ts';
import { GHOST_ZOOM, ramp } from './terrain.ts';
import { setDrawable } from './ghost-layer.ts';
import { loadScript, loadSolid } from '../station-solid-data.ts';
import { isRailLayout, loadRailLayout } from '../station-layout.ts';
import type { GhostMesh, MapBuilding } from '../ghost-geometry.ts';
import { buildExtras, buildStation, keep, kept, type BuiltGhost } from './ghost-build.ts';
import { ghostParts, type GhostParts } from '../station-ghost-parts.ts';
import { SETTINGS } from '../settings.ts';
import { distM, stationFrame } from '../geo.ts';

/** Stations drawn at once: those nearest the middle of the map. */
const SHOWN = 4;
/** Stations kept made, for when the map comes back to them. */
const KEPT = 12;
/** How far from the middle of the map a station may be to be drawn (m), at most; and how far a station reaches round
 *  its middle (m, about: a big one's halls and platforms), so that zoomed in on its end it is still there. */
const REACH = 3000, STATION_SIZE = 600;

// ---- Which stations: every train station that has a model or a layout ----
interface Station { key: string; ll: LngLat }
let stations: Station[] | null = null;
function allStations(): Station[] | null {
  if (stations || !PLATFORMS.size) return stations;
  const layouts = new Set(window.STATION_LAYOUT_IDS ?? []);
  const byKey = new Map<string, { x: number; y: number; n: number }>();
  for (const [uic, stop] of PLATFORMS) {
    if (stop.mode !== 'train') continue;
    const key = window.STATION3D_INDEX?.[uic] ?? (layouts.has(uic) ? 'rail-' + uic : null);
    if (!key) continue;
    const at = byKey.get(key) ?? { x: 0, y: 0, n: 0 };
    for (const e of stop.edges) { at.x += e.ll[0]; at.y += e.ll[1]; at.n++; }
    byKey.set(key, at);
  }
  stations = [...byKey].map(([key, { x, y, n }]) => ({ key, ll: [x / n, y / n] as LngLat }));
  return stations;
}

interface Ghost {
  origin: LngLat;
  mesh: GhostMesh;
  /** Its own floors at and above the street, and the footprints of its buildings drawn (for the base map's). */
  floors: XY[][];
  outside: XY[][];
  /** The base map's buildings over it, once looked for in the map's tiles (or on its way: a promise). */
  extras?: GhostMesh | Promise<unknown>;
}
const made = new Map<string, Ghost | Promise<void>>();
let shown: string[] = [];

// The real outside of the stations that have it (swissBUILDINGS3D: tools/build_station_exteriors.py)
/** stations3d/exterior/<key>.json, or one station of a pack (rails-<uic>.json, the layout stations): positions in
 *  whole units of `scale` metres. */
interface Exterior { scale?: number; meshes: StationShellMesh[] }
/** Each station with an exterior → the file that holds it. */
let exteriorFiles: Promise<Map<string, string>> | null = null;
const loadingFiles = new Map<string, Promise<Record<string, Exterior>>>(); // one request for stations of one pack
function exterior(key: string): Promise<StationShellMesh[]> {
  exteriorFiles ||= fetch('stations3d/exterior/index.json').then((r) => (r.ok ? r.json() : { keys: [] }))
    .then((j: { keys: string[]; packs?: Record<string, string[]> }) => new Map([...j.keys.map((k) => [k, k] as const),
      ...Object.entries(j.packs ?? {}).flatMap(([file, keys]) => keys.map((k) => [k, file] as const))]),
    () => { exteriorFiles = null; return new Map<string, string>(); });
  return exteriorFiles.then((files) => {
    const file = files.get(key);
    if (!file) return [];
    let got = loadingFiles.get(file);
    if (!got) {
      got = fetch(`stations3d/exterior/${file}.json`)
        .then((r): Promise<Exterior | { stations: Record<string, Exterior> }> => (r.ok ? r.json() : Promise.resolve({ stations: {} })))
        .then((j) => ('stations' in j ? j.stations : { [key]: j }))
        .finally(() => loadingFiles.delete(file));
      loadingFiles.set(file, got);
    }
    return got.then((all) => {
      const e = all[key];
      return e?.meshes ? e.meshes.map((m) => ({ ...m, positions: m.positions.map((v) => v * (e.scale ?? 1)) })) : [];
    }, () => []);
  });
}

/** A station's glass: kept on this device from before, else its data loaded and built in the worker (and kept). */
async function make(key: string): Promise<Ghost> {
  const stored = await kept<BuiltGhost & { origin: LngLat; extras?: GhostMesh }>(key, 'station');
  if (stored) {
    const extras = await kept<GhostMesh>(key, 'extras');
    return { ...stored, ...(extras ? { extras } : {}) };
  }
  const g = await build(key);
  void keep(key, 'station', g);
  return g;
}
async function build(key: string): Promise<Ghost> {
  if (isRailLayout(key)) {
    const [meshes] = await Promise.all([exterior(key), loadRailLayout(key)]);
    const solid = window.STATION3D_SOLID![key];
    return { origin: solid.origin, ...await buildStation(solid, { ownShell: true, meshes }) };
  }
  const [solid, real, parts] = await Promise.all([loadSolid(key), exterior(key), partsOf(key)]);
  return { origin: solid.origin, ...await buildStation(solid, { meshes: [...parts?.shellMesh ?? [], ...real], floors: parts?.floors }) };
}

// Of the model itself: its hand-picked real roofs (Bern's), and which floors are the station's own (ghostParts). Those
// of every model come in one small file the build makes (station-ghosts-<hash>.json), not with the whole model.
declare const __STATION_GHOSTS__: string | undefined;
let allParts: Promise<Record<string, GhostParts>> | null = null;
async function partsOf(key: string): Promise<GhostParts | undefined> {
  const model = window.STATION3D?.[key]; // (loaded already: for a journey through it, or its 3D view)
  if (model) return ghostParts(model);
  allParts ||= fetch(typeof __STATION_GHOSTS__ === 'string' ? __STATION_GHOSTS__ : 'station-ghosts.json')
    .then((r) => (r.ok ? r.json() as Promise<Record<string, GhostParts>> : Promise.reject(new Error(`HTTP ${r.status}`))))
    .catch((e: unknown) => { allParts = null; throw e; });
  try {
    const parts = (await allParts)[key];
    if (parts) return parts;
  } catch (e) { /* the model itself, then */ }
  try {
    await loadScript('stations3d/' + key + '.js');
    const loaded = window.STATION3D?.[key];
    return loaded ? ghostParts(loaded) : undefined;
  } catch (e) { return undefined; } // (the slabs and the shell do)
}

const zoomFade = (zoom: number) => ramp(zoom, GHOST_ZOOM, GHOST_ZOOM + 1);

/** Picks the stations for where the map is now, and makes those it does not have yet. */
function update() {
  if (!SETTINGS.prefs().stations3dMap) { // (Settings: off)
    for (const key of shown) { setDrawable('station:' + key, null); setDrawable('station-extras:' + key, null); }
    shown = [];
    return;
  }
  const all = allStations();
  if (!all || map.getZoom() < GHOST_ZOOM - 0.5) return;
  const c = map.getCenter(), b = map.getBounds();
  const at: LngLat = [c.lng, c.lat];
  const reach = Math.min(REACH, distM([b.getWest(), b.getSouth()], [b.getEast(), b.getNorth()]) / 2);
  const near = all
    .map((s) => ({ s, d: distM(s.ll, at) }))
    .filter((x) => x.d < reach + STATION_SIZE)
    .sort((x, y) => x.d - y.d)
    .slice(0, SHOWN)
    .map((x) => x.s.key);
  for (const key of near) {
    if (made.has(key)) continue;
    made.set(key, make(key).then((g) => { made.set(key, g); update(); }, (e: unknown) => {
      made.delete(key);
      console.warn('No ghost for ' + key, e);
    }));
  }
  for (const key of shown) if (!near.includes(key)) { setDrawable('station:' + key, null); setDrawable('station-extras:' + key, null); }
  shown = near.filter((key) => {
    const g = made.get(key);
    if (!g || g instanceof Promise) return false;
    if (!shown.includes(key)) {
      setDrawable('station:' + key, { origin: g.origin, mesh: g.mesh, zoomFade, base: () => map.queryTerrainElevation(g.origin) ?? 0 });
      if (g.extras && !(g.extras instanceof Promise)) setDrawable('station-extras:' + key, { origin: g.origin, mesh: g.extras, zoomFade, base: () => map.queryTerrainElevation(g.origin) ?? 0 });
    }
    return true;
  });
  // forget the ones made longest ago once there are too many
  const others = [...made.keys()].filter((k) => !near.includes(k) && !(made.get(k) instanceof Promise));
  for (const k of others.slice(0, Math.max(0, others.length + near.length - KEPT))) made.delete(k);
}

/** From this zoom the base map has its buildings' heights. */
const BUILDINGS_ZOOM = 15;

/** The base map's source of buildings (its name differs between the normal and the satellite style). */
function buildingSource(): string | undefined {
  for (const id of map.getLayersOrder()) {
    const l = map.getLayer(id);
    if (l?.sourceLayer === 'building') return l.source;
  }
  return undefined;
}
/** The stations already looked for in the base map's tiles as the map has them now (looked for again when new tiles
 *  come or the map has moved, which may bring back tiles it kept): the map is idle after every frame drawn at rest,
 *  and looking reads every building the map has. */
const looked = new Set<string>();

/** The base map's buildings over the stations drawn, for those that do not have them yet (when the map has settled,
 *  so its tiles are there). */
function addExtras() {
  if (map.getZoom() < BUILDINGS_ZOOM) return;
  const source = buildingSource();
  if (!source) return;
  let features: ReturnType<typeof map.querySourceFeatures> | null = null;
  for (const key of shown) {
    const g = made.get(key);
    if (!g || g instanceof Promise || g.extras !== undefined || !g.floors.length || looked.has(key)) continue;
    looked.add(key);
    features ??= map.querySourceFeatures(source, { sourceLayer: 'building' });
    // in the station's own metres (as its data: x east, y north from its origin)
    const xy = stationFrame(g.origin).toXY;
    let x0 = Infinity, y0 = Infinity, x1 = -Infinity, y1 = -Infinity;
    for (const r of g.floors) for (const [x, y] of r) { x0 = Math.min(x0, x); y0 = Math.min(y0, y); x1 = Math.max(x1, x); y1 = Math.max(y1, y); }
    const buildings: MapBuilding[] = [];
    for (const f of features) {
      const geom = f.geometry;
      const polys = geom.type === 'Polygon' ? [geom.coordinates] : geom.type === 'MultiPolygon' ? geom.coordinates : [];
      for (const poly of polys) {
        const ring = poly[0].map(xy);
        if (!ring.some(([x, y]) => x > x0 && x < x1 && y > y0 && y < y1)) continue;
        const top = Number(f.properties.render_height), base = Number(f.properties.render_min_height) || 0;
        if (Number.isFinite(top)) buildings.push({ ring, base, top, roof: f.properties.class === 'roof' });
      }
    }
    if (!buildings.length) continue; // (not in the tiles yet: looked for again when they change)
    g.extras = buildExtras(buildings, g.floors, g.outside).then((mesh) => {
      g.extras = mesh;
      void keep(key, 'extras', mesh);
      if (shown.includes(key)) setDrawable('station-extras:' + key, { origin: g.origin, mesh, zoomFade, base: () => map.queryTerrainElevation(g.origin) ?? 0 });
    }, () => { g.extras = undefined; looked.delete(key); });
  }
}

export function start() {
  map.on('moveend', update);
  map.on('idle', addExtras);
  map.on('sourcedata', (e) => { if (e.tile && e.sourceId === buildingSource()) looked.clear(); });
  map.on('moveend', () => looked.clear());
  SETTINGS.onChange((patch) => { if ('stations3dMap' in patch) update(); });
  update();
}
