// Use only the map tiles already on the phone. No request with the rider's
// position, and no dependence on the camera's pitch or vertical exaggeration.
import type { GeoJSONFeature } from 'maplibre-gl';
import { boxAround, distM, mercX, mercY, tileKey, type LngLat } from '../geo.ts';
import type { Fix } from '../gps-filter.ts';
import { hillStart, type HillCue, type StreetSegment } from '../walk-start.ts';
import { map } from './map.ts';
import type { RoutedWalk } from './routing.ts';

type Tile = NonNullable<ReturnType<typeof map.style.tileManagers[string]['getTileByID']>>;
const streetCache = new WeakMap<Tile, StreetSegment[]>();
function streets(tile: Tile): StreetSegment[] {
  const cached = streetCache.get(tile);
  if (cached) return cached;
  const features: GeoJSONFeature[] = [];
  tile.querySourceFeatures(features, { sourceLayer: 'transportation', worldCoordinateHelper: map.style.projection!.worldCoordinateHelper });
  const result: StreetSegment[] = [];
  for (const f of features) {
    const g = f.geometry, p = f.properties;
    if (p.class === 'rail' || p.class === 'transit') continue;
    const separated = !!p.brunnel || p.subclass === 'steps' || !!Number(p.layer);
    const lines = g.type === 'LineString' ? [g.coordinates] : g.type === 'MultiLineString' ? g.coordinates : [];
    for (const line of lines) for (let i = 1; i < line.length; i++) {
      result.push({ a: line[i - 1] as LngLat, b: line[i] as LngLat, separated });
    }
  }
  streetCache.set(tile, result);
  return result;
}

function loadedAt(source: string, origin: LngLat, minZoom: number): Tile | undefined {
  const manager = map.style?.tileManagers[source];
  if (!manager) return;
  for (const id of manager.getRenderableIds()) {
    const tile = manager.getTileByID(id);
    if (!tile) continue;
    const { x, y, z } = tile.tileID.canonical;
    if (z >= minZoom && Math.floor(mercX(origin[0]) * 2 ** z) === x && Math.floor(mercY(origin[1]) * 2 ** z) === y) return tile;
  }
}

const resolved = new WeakMap<RoutedWalk, HillCue | null>();
export function walkingGrade(path: RoutedWalk, fix: Fix | null, now: number): HillCue | null {
  const origin = path.coords[0], facts = path.facts;
  if (!origin || !fix || !(fix.acc > 0 && fix.acc <= 15) || now - fix.t > 20000 || distM(fix.ll, origin) > 15 ||
      !facts || facts.approximate || facts.stairsUp || facts.stairsDown || facts.lifts || facts.escalators ||
      path.covered?.length || path.floors?.length) return null;
  if (resolved.has(path)) return resolved.get(path)!;
  const terrain = loadedAt('terrain-dem', origin, 13), base = loadedAt('base_v1.0.0', origin, 16);
  if (!terrain?.dem || !base || !map.style.projection) return null;
  // A road branching just across the tile boundary may be missing.
  const [w, s, e, n] = boxAround(origin, 42);
  const zoom = base.tileID.canonical.z;
  if (tileKey([w, s], zoom) !== tileKey([e, n], zoom)) return null;
  const { x, y, z } = terrain.tileID.canonical, dem = terrain.dem;
  const height = (p: LngLat) => {
    const u = (mercX(p[0]) * 2 ** z - x) * dem.dim - .5, v = (mercY(p[1]) * 2 ** z - y) * dem.dim - .5;
    return u >= 0 && v >= 0 && u < dem.dim - 1 && v < dem.dim - 1 ? dem.sampleBilinear(u, v) : NaN;
  };
  const cue = hillStart(path, height, () => streets(base));
  resolved.set(path, cue);
  return cue;
}
