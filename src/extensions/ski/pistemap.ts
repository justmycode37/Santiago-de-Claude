import type { LngLat } from './route.ts';

export interface PisteMap { url: string; w: number; h: number; p: [number, number, number, number][] }
export interface MapLink { url: string }
export type AreaMaps = PisteMap | MapLink | (PisteMap | MapLink)[];

/** Linear RBF fit through control points [lon, lat, x, y] for painted piste maps. */
export function mapPixel(m: PisteMap, ll: LngLat): [number, number] {
  const p = m.p, n = p.length, N = n + 3, [lon0, lat0] = p[0], k = Math.cos(lat0 * Math.PI / 180);
  const basis = (lon: number, lat: number) => {
    const u = (lon - lon0) * k, v = lat - lat0;
    return [...p.map((q) => Math.hypot(u - (q[0] - lon0) * k, v - (q[1] - lat0))), 1, u, v];
  };
  const a = p.map(([lon, lat, x, y]) => [...basis(lon, lat), x, y]);
  for (let j = n; j < N; j++) a.push([...p.map((_, i) => a[i][j]), 0, 0, 0, 0, 0]);
  for (let c = 0; c < N; c++) {
    let r = c;
    for (let i = c + 1; i < N; i++) if (Math.abs(a[i][c]) > Math.abs(a[r][c])) r = i;
    [a[c], a[r]] = [a[r], a[c]];
    if (!(Math.abs(a[c][c]) > 1e-10)) return [NaN, NaN];
    for (let i = 0; i < N; i++) if (i !== c) {
      const f = a[i][c] / a[c][c];
      for (let j = c; j < N + 2; j++) a[i][j] -= f * a[c][j];
    }
  }
  const b = basis(ll[0], ll[1]);
  return [b.reduce((s, v, i) => s + v * a[i][N] / a[i][i], 0), b.reduce((s, v, i) => s + v * a[i][N + 1] / a[i][i], 0)];
}

const NEAR = 1.5 / 111.195;
export function onMap(m: PisteMap, ll: LngLat): [number, number] | null {
  const k = Math.cos(ll[1] * Math.PI / 180);
  if (!m.p.some((q) => Math.hypot((q[0] - ll[0]) * k, q[1] - ll[1]) <= NEAR)) return null;
  const [x, y] = mapPixel(m, ll);
  return x >= 0 && x <= m.w && y >= 0 && y <= m.h ? [x, y] : null;
}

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
