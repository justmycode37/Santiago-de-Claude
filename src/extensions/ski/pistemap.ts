// The ski add-on's piste maps (docs/ski.md): where a point on the ground is on an area's official piste map, the
// operator's own picture (ski/maps.json). No DOM, so tools/test_ski.mts imports it.
import type { LngLat } from './route.ts';

/** One entry of ski/maps.json: the operator's picture, its size in px, and control points [lon, lat, x, y]. */
export interface PisteMap { url: string; w: number; h: number; p: [number, number, number, number][] }
/** Only the operator's PDF or map page: no picture to put you on. */
export interface MapLink { url: string }
/** An area's value in ski/maps.json: one map, several (its panels, or the maps of its parts), or a link only. */
export type AreaMaps = PisteMap | MapLink | (PisteMap | MapLink)[];

/** The pixel of `ll` on the map. A piste map is drawn, not projected: the flattest surface through its control
 *  points, an affine picture plus a cone at each of them (a linear radial basis, weights solved once per call), so
 *  it is exact at them and between two of them runs nearly straight, as a painted lift does. */
export function mapPixel(m: PisteMap, ll: LngLat): [number, number] {
  const p = m.p, n = p.length, N = n + 3, [lon0, lat0] = p[0], k = Math.cos(lat0 * Math.PI / 180);
  // what a ground point is made of: its distance to each control point, then 1, east, north
  const basis = (lon: number, lat: number) => {
    const u = (lon - lon0) * k, v = lat - lat0;
    return [...p.map((q) => Math.hypot(u - (q[0] - lon0) * k, v - (q[1] - lat0))), 1, u, v];
  };
  // n rows "basis · weights = pixel", 3 rows keeping the cones free of any affine part; x and y as two right sides
  const a = p.map(([lon, lat, x, y]) => [...basis(lon, lat), x, y]);
  for (let j = n; j < N; j++) a.push([...p.map((_, i) => a[i][j]), 0, 0, 0, 0, 0]);
  for (let c = 0; c < N; c++) {  // Gauss-Jordan, pivoting: the diagonal starts as zeros
    let r = c;
    for (let i = c + 1; i < N; i++) if (Math.abs(a[i][c]) > Math.abs(a[r][c])) r = i;
    [a[c], a[r]] = [a[r], a[c]];
    // points in a line, or one twice: no fit, NaN (round-off leaves ~1e-18 there, not 0; real maps' least is ~1e-4)
    if (!(Math.abs(a[c][c]) > 1e-10)) return [NaN, NaN];
    for (let i = 0; i < N; i++) if (i !== c) {
      const f = a[i][c] / a[c][c];
      for (let j = c; j < N + 2; j++) a[i][j] -= f * a[c][j];
    }
  }
  const b = basis(ll[0], ll[1]);
  return [b.reduce((s, v, i) => s + v * a[i][N] / a[i][i], 0), b.reduce((s, v, i) => s + v * a[i][N + 1] / a[i][i], 0)];
}

/** 1.5 km, in degrees of latitude: how far from its nearest control point a map is still trusted (further, a
 *  perspective painting may not show the place at all: the dot would land in its sky). */
const NEAR = 1.5 / 111.195;

/** Where `ll` is on the map, or null when it is not on it: further than NEAR from all its control points (an area
 *  can reach beyond its map, Corvatsch beyond Corviglia's), or off the picture. */
export function onMap(m: PisteMap, ll: LngLat): [number, number] | null {
  const k = Math.cos(ll[1] * Math.PI / 180);
  if (!m.p.some((q) => Math.hypot((q[0] - ll[0]) * k, q[1] - ll[1]) <= NEAR)) return null;
  const [x, y] = mapPixel(m, ll);
  return x >= 0 && x <= m.w && y >= 0 && y <= m.h ? [x, y] : null; // (NaN, from points in a line, is never on it)
}

/** The map to offer at `ll`, of the areas `ids` it is in (their boxes overlap), best first: one that puts you on its
 *  picture, of several the one whose control points' centre is nearest; else the first map of ids[0] only (a
 *  neighbour's would be the wrong one); null when it has none. */
export function pickMap(maps: Record<string, AreaMaps>, ids: string[], ll: LngLat): { id: string; m: PisteMap | MapLink } | null {
  type Pick = { id: string; m: PisteMap | MapLink };
  let first: Pick | null = null, best: Pick | null = null, bd = Infinity;
  const k = Math.cos(ll[1] * Math.PI / 180);
  for (const id of ids) for (const m of [maps[id] ?? []].flat()) {
    if (id === ids[0]) first ??= { id, m };
    if (!('p' in m) || !onMap(m, ll)) continue;
    const c = (i: number) => m.p.reduce((s, q) => s + q[i], 0) / m.p.length;
    const d = ((c(0) - ll[0]) * k) ** 2 + (c(1) - ll[1]) ** 2;
    if (d < bd) { bd = d; best = { id, m }; }
  }
  return best ?? first;
}
