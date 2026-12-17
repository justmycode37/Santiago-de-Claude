// Joining tiled bridge pieces, matching measured heights, and grouping multi-deck bridges.
import { distM, kxAt, M_PER_DEG, segAt } from './geo.ts';
import { ROAD_HALF } from './live-lines.ts';
export { clipToBox } from './vector-lines.ts';
export type Structure = 'arch' | 'beam' | 'truss' | 'suspension' | 'cable-stayed';
type Box = [number, number, number, number];
type XY = [number, number];
type Line = { pts: LngLat[]; along: number[]; box: Box };
export interface Bridge extends Line { cls: string; solidA: boolean; solidB: boolean; real?: Float64Array | null; structure?: Structure;
  group?: { spine: Bridge; members: Bridge[]; structure?: Structure }; widen?: number; spineS?: Float64Array; }
export interface RealBridge extends Line { i: number; c: string; s?: Structure; h: number[] }
export interface RealBridgeFile { bridges: { i: number; c: string; s?: Structure; p: number[] }[] }
const JOIN_M = 1, PORTAL_M = 3, CELL = 0.00005, MATCH_M = 6, MATCH_SHARE = 0.7;
const GROUP_COS = Math.cos((30 * Math.PI) / 180), GROUP_GAP = 3, GROUP_DH = 2, GROUP_OVERLAP = 30, GROUP_STEP = 5, GROUP_PAD = 12, WIDEN_MAX = 1.5;
export const BLEND_M = 10;
const dedupe = (pts: LngLat[]) => pts.filter((p, i) => !i || p[0] !== pts[i - 1][0] || p[1] !== pts[i - 1][1]), lengthOf = (b: Line) => b.along.at(-1)!;
const pushMap = <K, V>(m: Map<K, V[]>, k: K, v: V) => (m.get(k) ?? m.set(k, []).get(k)!).push(v);
const boxOf = (p: LngLat[]): Box => [Math.min(...p.map((q) => q[0])), Math.min(...p.map((q) => q[1])), Math.max(...p.map((q) => q[0])), Math.max(...p.map((q) => q[1]))];
function alongOf(pts: LngLat[], a = [0]) {
  for (let k = 1; k < pts.length; k++) a.push(a[k - 1] + distM(pts[k - 1], pts[k]));
  return a;
}
function topStructure(list: (Structure | undefined)[], min = 1, by = new Map<Structure, number>()): Structure | undefined {
  for (const s of list) if (s) by.set(s, (by.get(s) ?? 0) + 1);
  return [...by].sort((a, b) => b[1] - a[1]).find(([, c]) => c >= min)?.[0];
}
function projectSegs(pts: readonly XY[], along: number[], px: number, py: number, dx: number, dy: number, minCos: number, kx = 1, ky = 1, zero = false) {
  const dl = Math.hypot(dx, dy);
  let best: { d: number; s: number; off: boolean } | null = null;
  for (let k = 1; k < pts.length; k++) {
    const ax = pts[k - 1][0] * kx, ay = pts[k - 1][1] * ky, sx = pts[k][0] * kx - ax, sy = pts[k][1] * ky - ay, l2 = sx * sx + sy * sy, l = Math.sqrt(l2);
    if ((!l2 && !zero) || (dl > 0 && l2 > 0 && Math.abs(sx * dx + sy * dy) < minCos * l * dl)) continue;
    const t = l2 ? ((px - ax) * sx + (py - ay) * sy) / l2 : 0, u = Math.max(0, Math.min(1, t)), d = Math.hypot(ax + u * sx - px, ay + u * sy - py);
    if (!best || d < best.d) best = { d, s: along[k - 1] + u * (along[k] - along[k - 1]), off: (k === 1 && t * l < -1) || (k === pts.length - 1 && (t - 1) * l > 1) };
  }
  return best;
}
export function bridgeChains(pieces: { cls: string; pts: LngLat[] }[], tunnelEnds: LngLat[], openAt: (p: LngLat) => boolean): Bridge[] {
  const cells = new Map<number, number[]>(), tunnels = new Map<number, LngLat[]>(), ps: { cls: string; pts: LngLat[] }[] = [];
  const cell = (v: number) => Math.floor(v / CELL), add = <T>(m: Map<number, T[]>, p: LngLat, v: T) => pushMap(m, cell(p[0]) * 4194304 + cell(p[1]), v);
  const hits = <T>(m: Map<number, T[]>, [px, py]: LngLat) => [-1, 0, 1].flatMap((dx) => [-1, 0, 1].flatMap((dy) => m.get((cell(px) + dx) * 4194304 + cell(py) + dy) ?? []));
  const same = (a: LngLat[], b: LngLat[]) => a.length === b.length && (a.every((p, k) => distM(p, b[k]) <= JOIN_M) || a.every((p, k) => distM(p, b[b.length - 1 - k]) <= JOIN_M));
  for (const p of pieces) {
    const pts = dedupe(p.pts);
    if (pts.length < 2 || hits(cells, pts[0]).some((e) => ps[e >> 1].cls === p.cls && same(ps[e >> 1].pts, pts))) continue;
    const i = ps.push({ cls: p.cls, pts }) - 1;
    [pts[0], pts.at(-1)!].forEach((end, b) => add(cells, end, 2 * i + b));
  }
  tunnelEnds.forEach((t) => add(tunnels, t, t));
  const used = ps.map(() => false), endOf = (e: number) => ps[e >> 1].pts.at(e & 1 ? -1 : 0)!;
  const near = (p: LngLat, cls?: string) => hits(cells, p).filter((e) => (!cls || ps[e >> 1].cls === cls) && distM(endOf(e), p) <= JOIN_M);
  const solid = (p: LngLat) => !openAt(p) && near(p).length <= 1 && !hits(tunnels, p).some((t) => distM(t, p) <= PORTAL_M);
  const grow = (cls: string, pts: LngLat[]): LngLat[] => {
    const p = pts.at(-1)!, e = near(p, cls).filter((k) => !used[k >> 1]).sort((a, b) => distM(endOf(a), p) - distM(endOf(b), p))[0];
    if (e == null) return pts;
    used[e >> 1] = true;
    pts.push(...(e & 1 ? ps[e >> 1].pts.toReversed() : ps[e >> 1].pts));
    return grow(cls, pts);
  };
  const open = (p: LngLat, i: number, cls: string) => near(p, cls).every((e) => e >> 1 === i);
  return ps.map((q, i) => [i, open(q.pts[0], i, q.cls), open(q.pts.at(-1)!, i, q.cls)] as const).sort((x, y) => +(y[1] || y[2]) - +(x[1] || x[2])).flatMap(([i, a, b]) => {
    if (used[i]) return [];
    used[i] = true;
    const { cls } = ps[i], clean = dedupe(grow(cls, grow(cls, !a && b ? ps[i].pts.toReversed() : ps[i].pts.slice()).reverse()).reverse());
    return [{ cls, pts: clean, along: alongOf(clean), solidA: solid(clean[0]), solidB: solid(clean.at(-1)!), box: boxOf(clean) }];
  });
}
export function nearestBridge<B extends Line>(bridges: B[], p: LngLat, a: LngLat, b: LngLat, within = 8): { bridge: B; s: number } | null {
  const kx = kxAt(p[1]), ky = M_PER_DEG, padX = within / kx, padY = within / ky;
  let best: { bridge: B; s: number; d: number } | null = null;
  for (const bridge of bridges) {
    const [w, s, e, n] = bridge.box;
    if (p[0] < w - padX || p[0] > e + padX || p[1] < s - padY || p[1] > n + padY) continue;
    const hit = projectSegs(bridge.pts, bridge.along, p[0] * kx, p[1] * ky, (b[0] - a[0]) * kx, (b[1] - a[1]) * ky, 0.7, kx, ky, true);
    if (hit && hit.d < (best?.d ?? within)) best = { bridge, s: hit.s, d: hit.d };
  }
  return best && { bridge: best.bridge, s: best.s };
}
export const decodeBridges = (file: RealBridgeFile): RealBridge[] => file.bridges.flatMap(({ i, c, s, p }) => {
  const pts: LngLat[] = [], h: number[] = [];
  for (let k = 0, x = 0, y = 0, z = 0; k + 2 < p.length; k += 3) pts.push([(x += p[k]) / 1e6, (y += p[k + 1]) / 1e6]) && h.push((z += p[k + 2]) / 10);
  return pts.length >= 2 ? [{ i, c, ...(s ? { s } : {}), pts, h, along: alongOf(pts), box: boxOf(pts) }] : [];
});
export function interp(xs: ArrayLike<number>, ys: ArrayLike<number>, x: number): number {
  if (x <= xs[0] || x >= xs[xs.length - 1]) return ys[x <= xs[0] ? 0 : xs.length - 1];
  const k = segAt(xs, x), t = xs[k] > xs[k - 1] ? (x - xs[k - 1]) / (xs[k] - xs[k - 1]) : 0;
  return ys[k - 1] + (ys[k] - ys[k - 1]) * t;
}
export const sameNumbers = (a: ArrayLike<number>, b: ArrayLike<number>) => a.length === b.length && Array.prototype.every.call(a, (x: number, i: number) => Object.is(x, b[i]));
export function deckFloor(at: ArrayLike<number>, ground: ArrayLike<number>, clear: number): (s: number) => number {
  const xs = Array.from(at).filter((_, i) => ground[i] > 0), ys = Array.from(at, (_, i) => ground[i]).filter((g) => g > 0).map((g) => g + clear);
  return xs.length ? (s) => interp(xs, ys, s) : () => -Infinity;
}
export function matchReal(bridge: Bridge, reals: RealBridge[]): void {
  const { pts, along } = bridge, n = pts.length - 1, cand = bridge.cls === 'transit' ? reals : reals.filter((r) => (r.c === 'rail') === (bridge.cls === 'rail'));
  const hits = cand.length ? pts.flatMap((p, k) => {
    const hit = nearestBridge(cand, p, pts[Math.max(0, k - 1)], pts[Math.min(n, k + 1)], MATCH_M);
    return hit ? [[along[k], interp(hit.bridge.along, hit.bridge.h, hit.s), hit.bridge.s] as const] : [];
  }) : [];
  const at = hits.map((h) => h[0]), hs = hits.map((h) => h[1]), real = hits.length >= MATCH_SHARE * (n + 1) ? Float64Array.from(along, (s) => interp(at, hs, s)) : null;
  if (!real || !bridge.real || !sameNumbers(bridge.real, real)) bridge.real = real;
  bridge.structure = real ? topStructure(hits.map((h) => h[2]), (n + 1) / 2) : undefined;
}
export const widthOf = (cls: string) => (cls === 'rail' ? 5 : cls === 'transit' ? 4 : 2 * (ROAD_HALF[cls] ?? 2.5) + 1);
function neighbours(p: Bridge, q: Bridge, xp: XY[], xq: XY[]): number | null {
  const h = (widthOf(p.cls) + widthOf(q.cls)) / 2;
  let over = 0, gaps = 0;
  for (let k = 1; k < xp.length; k++) {
    const [ax, ay] = xp[k - 1], dx = xp[k][0] - ax, dy = xp[k][1] - ay, l = p.along[k] - p.along[k - 1], n = Math.max(1, Math.ceil(l / GROUP_STEP)), step = l / n;
    for (let j = 0; j < n; j++) {
      const t = (j + 0.5) / n, hit = projectSegs(xq, q.along, ax + dx * t, ay + dy * t, dx, dy, GROUP_COS), gap = hit && !hit.off ? hit.d - h : Infinity;
      if (gap > GROUP_GAP || (p.real && q.real && Math.abs(interp(p.along, p.real, p.along[k - 1] + l * t) - interp(q.along, q.real, hit!.s)) > GROUP_DH)) continue;
      over += step;
      gaps += gap * step;
    }
  }
  return over > 0 && over >= Math.min(GROUP_OVERLAP, 0.5 * lengthOf(p)) ? gaps / over : null;
}
export function groupBridges(bridges: Bridge[]): void {
  for (const b of bridges) for (const k of ['group', 'widen', 'spineS'] as const) delete b[k];
  if (bridges.length < 2) return;
  const kx = kxAt(bridges[0].pts[0][1]), ky = M_PER_DEG, padX = GROUP_PAD / kx, padY = GROUP_PAD / ky;
  const xy = bridges.map((b) => b.pts.map(([x, y]): XY => [x * kx, y * ky])), ids = bridges.map((_, i) => i), root = ids.slice();
  const find = (i: number): number => (root[i] === i ? i : (root[i] = find(root[i]))), adj: [number, number][][] = ids.map(() => []);
  const order = ids.slice().sort((i, j) => bridges[i].box[0] - bridges[j].box[0]), groups = new Map<number, number[]>();
  for (let a = 0; a < bridges.length; a++) for (let c = a + 1; c < bridges.length; c++) {
    const i = order[a], j = order[c], bi = bridges[i].box, bj = bridges[j].box;
    if (bj[0] > bi[2] + padX) break;
    if (bj[1] > bi[3] + padY || bj[3] < bi[1] - padY) continue;
    const gap = lengthOf(bridges[i]) <= lengthOf(bridges[j]) ? neighbours(bridges[i], bridges[j], xy[i], xy[j]) : neighbours(bridges[j], bridges[i], xy[j], xy[i]);
    if (gap == null) continue;
    for (const [u, v] of [[i, j], [j, i]]) adj[u].push([v, gap]);
    root[find(i)] = find(j);
  }
  for (const i of ids) if (adj[i].length) pushMap(groups, find(i), i);
  for (const gids of groups.values()) {
    const s = gids.reduce((x, y) => ((bridges[y].real ? 1e9 : 0) + lengthOf(bridges[y]) > (bridges[x].real ? 1e9 : 0) + lengthOf(bridges[x]) ? y : x));
    const members = gids.map((i) => bridges[i]), spine = bridges[s], structure = topStructure(members.map((m) => m.structure));
    const group = { spine, members, ...(structure ? { structure } : {}) }, far = new Map([[s, 0]]), queue = [s];
    for (const i of queue) for (const [j] of adj[i]) if (!far.has(j))
      far.set(j, far.get(i)! + (widthOf(bridges[i].cls) + widthOf(bridges[j].cls)) / 2 + GROUP_GAP) && queue.push(j);
    for (const i of gids) {
      const b = bridges[i], p = xy[i], maxD = far.get(i)!;
      const at = (k: number, a: number, c: number, h = projectSegs(xy[s], spine.along, p[k][0], p[k][1], p[c][0] - p[a][0], p[c][1] - p[a][1], GROUP_COS)) =>
        h && !h.off && h.d <= maxD ? h.s : null;
      Object.assign(b, { group, widen: Math.min(WIDEN_MAX, Math.max(0, Math.min(...adj[i].map((e) => e[1])) / 2)),
        spineS: i === s ? Float64Array.from(b.along) : Float64Array.from(p, (_, k) => (k > 0 ? at(k, k - 1, k) : null) ?? (k < p.length - 1 ? at(k, k, k + 1) : null) ?? NaN) });
    }
  }
}
export function memberDeck(along: number[], spineS: ArrayLike<number>, own: (s: number) => number, spine: (s: number) => number): (s: number) => number {
  const off = along.slice(1).flatMap((b, k) => (Number.isNaN(spineS[k]) || Number.isNaN(spineS[k + 1]) ? [[along[k], b] as XY] : []));
  if (!off.length || off.length === along.length - 1) return off.length ? own : (s) => spine(interp(along, spineS, s));
  return (s) => {
    const c = Math.min(along.at(-1)!, Math.max(0, s)), z = own(s), d = Math.min(...off.map(([a, b]) => (c < a ? a - c : c > b ? c - b : 0)));
    return d > 0 ? z + (spine(interp(along, spineS, c)) - z) * Math.min(1, d / BLEND_M) : z;
  };
}
