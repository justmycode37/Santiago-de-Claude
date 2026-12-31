// Under a wide roof a train is seen as in a tunnel, also where the map has only the roof's outline (Bern's station from far away, or its deck,
// which no house stands for). Read from the tiles the bridges are read from, so nothing has to be drawn for it.
import type * as maplibregl from 'maplibre-gl';
import { inRing } from '../geom2d.ts';
import { M_PER_DEG, kxAt } from '../geo.ts';

/** Metres to each side of the track that have to lie under it. */
const HALF = 11;
export interface Hall {
  rings: LngLat[][];
  box: [w: number, s: number, e: number, n: number];
}
type Tile = NonNullable<ReturnType<maplibregl.Map['style']['tileManagers'][string]['getTileByID']>>;
type Shape = Pick<maplibregl.GeoJSONFeature, 'geometry' | 'properties'>;

/** The buildings that could be one. Not the platforms' roofs (`roof`): there one looks in from the side. */
export function hallsOf(features: Shape[]): Hall[] {
  return features
    .filter((f) => f.properties.class !== 'roof')
    .flatMap(({ geometry: g }) =>
      g.type === 'Polygon' ? [g.coordinates] : g.type === 'MultiPolygon' ? g.coordinates : [],
    )
    .map((polygon): Hall => {
      const rings = polygon as LngLat[][],
        [xs, ys] = [0, 1].map((k) => rings[0].map((p) => p[k]));
      return { rings, box: [Math.min(...xs), Math.min(...ys), Math.max(...xs), Math.max(...ys)] };
    });
}
const isIn = ([x, y]: LngLat, { rings, box: [w, s, e, n] }: Hall) =>
  x >= w && x <= e && y >= s && y <= n && rings.filter((r) => inRing(x, y, r)).length % 2 === 1;

/** Whether the middle of a car lies under them, from one side of its track to the other. */
export function isUnder([p, q]: [LngLat, LngLat], halls: Hall[]): boolean {
  const mid = [(p[0] + q[0]) / 2, (p[1] + q[1]) / 2],
    k = kxAt(mid[1]),
    [dx, dy] = [(q[0] - p[0]) * k, (q[1] - p[1]) * M_PER_DEG],
    by = HALF / (Math.hypot(dx, dy) || 1);
  return [-1, -0.35, 0.35, 1].every((side) => {
    const at: LngLat = [mid[0] - (side * dy * by) / k, mid[1] + (side * dx * by) / M_PER_DEG];
    return halls.some((h) => isIn(at, h));
  });
}

const known = new WeakMap<Tile, Hall[]>();
/** Those of the tiles in the picture, each read once. */
export function hallsInSight(map: maplibregl.Map, source: string | null): Hall[] {
  const tiles = source && map.style.projection ? map.style.tileManagers[source] : null;
  return (tiles?.getRenderableIds() ?? []).flatMap((id) => {
    const tile = tiles!.getTileByID(id);
    if (!tile || tile.tileID.canonical.z < 14) return [];
    if (!known.has(tile)) {
      const features: maplibregl.GeoJSONFeature[] = [];
      tile.querySourceFeatures(features, {
        sourceLayer: 'building',
        worldCoordinateHelper: map.style.projection!.worldCoordinateHelper,
      });
      known.set(tile, hallsOf(features));
    }
    return known.get(tile)!;
  });
}
