// The ski add-on's piste maps (docs/ski.md): where a point on the ground is on an area's official piste map, the
// operator's own picture (ski/maps.json). No DOM, so tools/test_ski.mts imports it.
import type { LngLat } from './route.ts';

/** One entry of ski/maps.json: the operator's picture, its size in px, and control points [lon, lat, x, y]. */
export interface PisteMap { url: string; w: number; h: number; p: [number, number, number, number][] }
/** Only the operator's PDF or map page: no picture to put you on. */
export interface MapLink { url: string }
/** An area's value in ski/maps.json: one map, several (its panels, or the maps of its parts), or a link only. */
export type AreaMaps = PisteMap | MapLink | (PisteMap | MapLink)[];

/** The pixel of `ll` on the map. A piste map is drawn, not projected: a least-squares affine fit over its control
 *  points, plus what it misses at each of them spread by inverse distance squared, so it is exact at them and
 *  smooth between. */
export function mapPixel(m: PisteMap, ll: LngLat): [number, number] {
  const p = m.p, n = p.length, k = Math.cos(p[0][1] * Math.PI / 180);
  const mean = (i: number) => p.reduce((s, q) => s + q[i], 0) / n;
  const lon0 = mean(0), lat0 = mean(1), x0 = mean(2), y0 = mean(3);
  let uu = 0, uv = 0, vv = 0, ux = 0, vx = 0, uy = 0, vy = 0;
  for (const [lon, lat, x, y] of p) {
    const u = (lon - lon0) * k, v = lat - lat0;
    uu += u * u; uv += u * v; vv += v * v; ux += u * (x - x0); vx += v * (x - x0); uy += u * (y - y0); vy += v * (y - y0);
  }
  const det = uu * vv - uv * uv;
  const ax = (ux * vv - vx * uv) / det, bx = (vx * uu - ux * uv) / det, ay = (uy * vv - vy * uv) / det, by = (vy * uu - uy * uv) / det;
  const fit = (lon: number, lat: number): [number, number] =>
    [x0 + ax * (lon - lon0) * k + bx * (lat - lat0), y0 + ay * (lon - lon0) * k + by * (lat - lat0)];
  let sw = 0, dx = 0, dy = 0;
  for (const [lon, lat, x, y] of p) {
    const d2 = ((ll[0] - lon) * k) ** 2 + (ll[1] - lat) ** 2;
    if (!d2) return [x, y];
    const [fx, fy] = fit(lon, lat);
    sw += 1 / d2; dx += (x - fx) / d2; dy += (y - fy) / d2;
  }
  const [fx, fy] = fit(ll[0], ll[1]);
  return [fx + dx / sw, fy + dy / sw];
}

/** About 1 km: how far beyond its control points a map is still trusted. */
const PAD = .01;

/** Where `ll` is on the map, or null when it is not on it: further out than PAD beyond its control points (an area
 *  can reach beyond its map, Corvatsch beyond Corviglia's), or off the picture. */
export function onMap(m: PisteMap, ll: LngLat): [number, number] | null {
  const lon = m.p.map((q) => q[0]), lat = m.p.map((q) => q[1]);
  if (ll[0] < Math.min(...lon) - PAD || ll[0] > Math.max(...lon) + PAD || ll[1] < Math.min(...lat) - PAD || ll[1] > Math.max(...lat) + PAD) return null;
  const [x, y] = mapPixel(m, ll);
  return x >= 0 && x <= m.w && y >= 0 && y <= m.h ? [x, y] : null;
}

/** The map to offer at `ll`, of the areas `ids` it is in (their boxes overlap): one that puts you on its picture, of
 *  several the one whose control points' centre is nearest; else the first map of those areas; null when none has one. */
export function pickMap(maps: Record<string, AreaMaps>, ids: string[], ll: LngLat): { id: string; m: PisteMap | MapLink } | null {
  type Pick = { id: string; m: PisteMap | MapLink };
  let first: Pick | null = null, best: Pick | null = null, bd = Infinity;
  const k = Math.cos(ll[1] * Math.PI / 180);
  for (const id of ids) for (const m of [maps[id] ?? []].flat()) {
    first ??= { id, m };
    if (!('p' in m) || !onMap(m, ll)) continue;
    const c = (i: number) => m.p.reduce((s, q) => s + q[i], 0) / m.p.length;
    const d = ((c(0) - ll[0]) * k) ** 2 + (c(1) - ll[1]) ** 2;
    if (d < bd) { bd = d; best = { id, m }; }
  }
  return best ?? first;
}
