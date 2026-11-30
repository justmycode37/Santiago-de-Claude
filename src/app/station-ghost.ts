// ---------- Train stations as ghosts on the tilted map (docs/map-terrain.md) ----------
// The tilted map stands no building up except train stations: their buildings as glass volumes with a clean outline,
// their floors over and under the street as glass plates, the ground over what lies under it frosted
// (ghost-geometry.ts). Not for finding the way (that is the route's), but to see at a glance what the station is like.
// The four stations nearest the middle of the map are drawn (ghost-layer.ts). Their data is fetched as soon as the
// map is close enough, also while it is flat, so a tilt shows them at once.
import { map } from './map.ts';
import { PLATFORMS } from './platforms.ts';
import { GHOST_ZOOM, ramp } from './terrain.ts';
import { setDrawable } from './ghost-layer.ts';
import { loadScript, loadSolid } from '../station-solid-data.ts';
import { isRailLayout, loadRailLayout } from '../station-layout.ts';
import { stationGhost, type GhostMesh } from '../ghost-geometry.ts';

/** Stations drawn at once: those nearest the middle of the map. */
const SHOWN = 4;
/** Stations kept made, for when the map comes back to them. */
const KEPT = 12;
/** How far from the middle of the map a station may be to be drawn (m), at most. */
const REACH = 3000;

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

interface Ghost { origin: LngLat; mesh: GhostMesh }
const made = new Map<string, Ghost | Promise<void>>();
let shown: string[] = [];

async function make(key: string): Promise<Ghost> {
  if (isRailLayout(key)) {
    await loadRailLayout(key);
    const solid = window.STATION3D_SOLID![key];
    return { origin: solid.origin, mesh: stationGhost(solid, { ownShell: true }) };
  }
  const solid = await loadSolid(key);
  // the model itself for its real roofs and walls, where it has them, and for which floors are the station's own
  let model: StationModel | undefined;
  try {
    await loadScript('stations3d/' + key + '.js');
    model = window.STATION3D?.[key];
  } catch (e) { /* the slabs and the shell do */ }
  const floors = model?.areas.filter((a) => a.level >= 0 && (a.kind === 'platform' || a.kind === 'floor')).map((a) => a.ring);
  return { origin: solid.origin, mesh: stationGhost(solid, { meshes: model?.shellMesh, floors }) };
}

const zoomFade = (zoom: number) => ramp(zoom, GHOST_ZOOM, GHOST_ZOOM + 1);

/** Picks the stations for where the map is now, and makes those it does not have yet. */
function update() {
  const all = allStations();
  if (!all || map.getZoom() < GHOST_ZOOM - 0.5) return;
  const c = map.getCenter(), b = map.getBounds();
  const kx = 111320 * Math.cos(c.lat * Math.PI / 180), ky = 110540;
  const reach = Math.min(REACH, Math.hypot((b.getEast() - b.getWest()) * kx, (b.getNorth() - b.getSouth()) * ky) / 2);
  const near = all
    .map((s) => ({ s, d: Math.hypot((s.ll[0] - c.lng) * kx, (s.ll[1] - c.lat) * ky) }))
    .filter((x) => x.d < reach)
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
  for (const key of shown) if (!near.includes(key)) setDrawable('station:' + key, null);
  shown = near.filter((key) => {
    const g = made.get(key);
    if (!g || g instanceof Promise) return false;
    if (!shown.includes(key)) setDrawable('station:' + key, { origin: g.origin, mesh: g.mesh, zoomFade, base: () => map.queryTerrainElevation(g.origin) ?? 0 });
    return true;
  });
  // forget the ones made longest ago once there are too many
  const others = [...made.keys()].filter((k) => !near.includes(k) && !(made.get(k) instanceof Promise));
  for (const k of others.slice(0, Math.max(0, others.length + near.length - KEPT))) made.delete(k);
}

/** What this part does when it starts (xray.ts). */
export function start() {
  map.on('moveend', update);
  update();
}
