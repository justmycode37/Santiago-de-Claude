// Where a place is on the map while its program is on its way (map-engine.ts): on the flat map, seen from straight above.
import { mercX, mercY } from '../geo.ts';
import type { Point } from './map-engine.ts';
import type { Edges, View } from './program.ts';

type Size = readonly [width: number, height: number, ...rest: number[]];
/** (one tile of zoom 0) */
const WORLD = 512;
const middle = ([l, t, r, b]: Edges, [w, h]: Size): Point => ({ x: (w + l - r) / 2, y: (h + t - b) / 2 });
const turned = (x: number, y: number, deg: number): Point => {
  const a = (deg * Math.PI) / 180,
    [c, s] = [Math.cos(a), Math.sin(a)];
  return { x: x * c - y * s, y: x * s + y * c };
};
const lonLat = (x: number, y: number): LngLat => [
  x * 360 - 180,
  (Math.atan(Math.sinh(Math.PI * (1 - 2 * y))) * 180) / Math.PI,
];

export function flatSpot([lon, lat]: LngLat, [lon0, lat0, zoom, bearing]: View, edges: Edges, size: Size): Point {
  const px = WORLD * 2 ** zoom,
    m = middle(edges, size),
    p = turned((mercX(lon) - mercX(lon0)) * px, (mercY(lat) - mercY(lat0)) * px, -bearing);
  return { x: m.x + p.x, y: m.y + p.y };
}
export function flatPlace({ x, y }: Point, [lon0, lat0, zoom, bearing]: View, edges: Edges, size: Size): LngLat {
  const px = WORLD * 2 ** zoom,
    m = middle(edges, size),
    p = turned(x - m.x, y - m.y, bearing);
  return lonLat(mercX(lon0) + p.x / px, mercY(lat0) + p.y / px);
}
/** The view that shows all places between the edges. */
export function flatFit(
  places: readonly LngLat[],
  free: Edges,
  covered: Edges,
  size: Size,
  nearest: number,
  bearing: number,
): View {
  const at = places.map(([lon, lat]) => turned(mercX(lon), mercY(lat), -bearing)),
    [xs, ys] = [at.map((p) => p.x), at.map((p) => p.y)],
    [x0, x1, y0, y1] = [Math.min(...xs), Math.max(...xs), Math.min(...ys), Math.max(...ys)],
    [w, h] = [Math.max(1, size[0] - free[0] - free[2]), Math.max(1, size[1] - free[1] - free[3])],
    zoom = Math.min(nearest, Math.log2(Math.min(w / (x1 - x0 || 1e-12), h / (y1 - y0 || 1e-12)) / WORLD)),
    px = WORLD * 2 ** zoom,
    [is, wants] = [middle(covered, size), middle(free, size)],
    c = turned((x0 + x1) / 2 + (is.x - wants.x) / px, (y0 + y1) / 2 + (is.y - wants.y) / px, bearing);
  return [...lonLat(c.x, c.y), zoom, bearing, 0];
}
