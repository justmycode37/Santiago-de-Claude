// Joining tiled bridge pieces, matching measured heights, and grouping multi-deck bridges.
import { distM, kxAt, M_PER_DEG } from './geo.ts';
import { ROAD_HALF } from './live-lines.ts';
export { clipToBox } from './vector-lines.ts';

export type Structure = 'arch' | 'beam' | 'truss' | 'suspension' | 'cable-stayed';
export interface Bridge {
  cls: string; pts: LngLat[]; along: number[]; solidA: boolean; solidB: boolean; box: [number, number, number, number];
  real?: Float64Array | null; structure?: Structure;
  group?: { spine: Bridge; members: Bridge[]; structure?: Structure }; widen?: number; spineS?: Float64Array;
}
type Line = { pts: LngLat[]; along: number[]; box: [number, number, number, number] };
export interface RealBridge extends Line { i: number; c: string; s?: Structure; h: number[] }
export interface RealBridgeFile { bridges: { i: number; c: string; s?: Structure; p: number[] }[] }

const JOIN_M = 1, PORTAL_M = 3, CELL = 0.00005, MATCH_M = 6, MATCH_SHARE = 0.7;
const GROUP_COS = Math.cos((30 * Math.PI) / 180), GROUP_GAP = 3, GROUP_DH = 2, GROUP_OVERLAP = 30, GROUP_STEP = 5, GROUP_PAD = 12, WIDEN_MAX = 1.5;
export const BLEND_M = 10;

const dedupe = (pts: LngLat[]) => pts.filter((p, i) => !i || p[0] !== pts[i - 1][0] || p[1] !== pts[i - 1][1]);
const alongOf = (pts: LngLat[]) => {
  const a = [0];
  for (let k = 1; k < pts.length; k++) a.push(a[k - 1] + distM(pts[k - 1], pts[k]));
  return a;
};
const boxOf = (pts: LngLat[]): [number, number, number, number] => {
  let w = Infinity, s = Infinity, e = -Infinity, n = -Infinity;
  for (const [x, y] of pts) { if (x < w) w = x; if (x > e) e = x; if (y < s) s = y; if (y > n) n = y; }
  return [w, s, e, n];
};

export function bridgeChains(pieces: { cls: string; pts: LngLat[] }[], tunnelEnds: LngLat[], openAt: (p: LngLat) => boolean): Bridge[] {
  const cells = new Map<number, number[]>(), tunnels = new Map<number, LngLat[]>(), firsts = new Map<number, number[]>();
  const key = (x: number, y: number) => x * 4194304 + y;
  const add = <T>(m: Map<number, T[]>, p: LngLat, v: T) => { const k = key(Math.floor(p[0] / CELL), Math.floor(p[1] / CELL)); (m.get(k) ?? (m.set(k, []), m.get(k)!)).push(v); };
  const around = <T>(m: Map<number, T[]>, p: LngLat, f: (v: T) => void) => {
    const cx = Math.floor(p[0] / CELL), cy = Math.floor(p[1] / CELL);
    for (let x = cx - 1; x <= cx + 1; x++) for (let y = cy - 1; y <= cy + 1; y++) m.get(key(x, y))?.forEach(f);
  };
  const same = (a: LngLat[], b: LngLat[]) => a.length === b.length && (a.every((p, k) => distM(p, b[k]) <= JOIN_M) || a.every((p, k) => distM(p, b[b.length - 1 - k]) <= JOIN_M));
  const ps: { cls: string; pts: LngLat[] }[] = [];
  for (const p of pieces) {
    const q = { cls: p.cls, pts: dedupe(p.pts) };
    if (q.pts.length < 2) continue;
    let twice = false;
    for (const end of [q.pts[0], q.pts[q.pts.length - 1]]) around(firsts, end, (j) => { twice ||= ps[j].cls === q.cls && same(ps[j].pts, q.pts); });
    if (twice) continue;
    add(firsts, q.pts[0], ps.length);
    ps.push(q);
  }
  const used = ps.map(() => false), endOf = (e: number) => { const q = ps[e >> 1].pts; return e & 1 ? q[q.length - 1] : q[0]; };
  ps.forEach((q, i) => { add(cells, q.pts[0], 2 * i); add(cells, q.pts[q.pts.length - 1], 2 * i + 1); });
  for (const t of tunnelEnds) add(tunnels, t, t);
  const ends = (p: LngLat, i: number, cls?: string) => {
    let n = 0;
    around(cells, p, (e) => { if (e >> 1 !== i && (!cls || ps[e >> 1].cls === cls) && distM(endOf(e), p) <= JOIN_M) n++; });
    return n;
  };
  const next = (cls: string, p: LngLat) => {
    let best = -1, bd = JOIN_M;
    around(cells, p, (e) => { const d = distM(endOf(e), p); if (!used[e >> 1] && ps[e >> 1].cls === cls && d <= bd) { best = e; bd = d; } });
    if (best < 0) return null;
    used[best >> 1] = true;
    const q = ps[best >> 1].pts.slice();
    return best & 1 ? q.reverse() : q;
  };
  const starts = ps.map((q, i) => ({ i, a: !ends(q.pts[0], i, q.cls), b: !ends(q.pts[q.pts.length - 1], i, q.cls) })).sort((x, y) => +(y.a || y.b) - +(x.a || x.b));
  const out: Bridge[] = [];
  for (const { i, a, b } of starts) {
    if (used[i]) continue;
    used[i] = true;
    const { cls } = ps[i];
    let pts = !a && b ? ps[i].pts.slice().reverse() : ps[i].pts.slice();
    for (let n; (n = next(cls, pts[pts.length - 1])); ) pts.push(...n);
    for (let n; (n = next(cls, pts[0])); ) pts.unshift(...n.reverse());
    pts = dedupe(pts);
    const solid = (p: LngLat) => {
      if (openAt(p) || ends(p, -1) > 1) return false;
      let tunnel = false;
      around(tunnels, p, (t) => { tunnel ||= distM(t, p) <= PORTAL_M; });
      return !tunnel;
    };
    out.push({ cls, pts, along: alongOf(pts), solidA: solid(pts[0]), solidB: solid(pts[pts.length - 1]), box: boxOf(pts) });
  }
  return out;
}

export function nearestBridge<B extends Line>(bridges: B[], p: LngLat, a: LngLat, b: LngLat, within = 8): { bridge: B; s: number } | null {
  const kx = kxAt(p[1]), ky = M_PER_DEG, dx = (b[0] - a[0]) * kx, dy = (b[1] - a[1]) * ky, dl = Math.hypot(dx, dy);
  const padX = within / kx, padY = within / ky;
  let best = within, found: { bridge: B; s: number } | null = null;
  for (const bridge of bridges) {
    const [w, s, e, n] = bridge.box;
    if (p[0] < w - padX || p[0] > e + padX || p[1] < s - padY || p[1] > n + padY) continue;
    const { pts, along } = bridge;
    for (let k = 1; k < pts.length; k++) {
      const [ax, ay] = pts[k - 1], [bx, by] = pts[k], sx = (bx - ax) * kx, sy = (by - ay) * ky, l2 = sx * sx + sy * sy;
      if (dl > 0 && l2 > 0 && Math.abs(sx * dx + sy * dy) < 0.7 * Math.sqrt(l2) * dl) continue;
      const u = l2 ? Math.max(0, Math.min(1, ((p[0] - ax) * kx * sx + (p[1] - ay) * ky * sy) / l2)) : 0;
      const d = Math.hypot((ax - p[0]) * kx + u * sx, (ay - p[1]) * ky + u * sy);
      if (d < best) { best = d; found = { bridge, s: along[k - 1] + u * (along[k] - along[k - 1]) }; }
    }
  }
  return found;
}

export function decodeBridges(file: RealBridgeFile): RealBridge[] {
  const out: RealBridge[] = [];
  for (const { i, c, s, p } of file.bridges) {
    const pts: LngLat[] = [], h: number[] = [];
    for (let k = 0, x = 0, y = 0, z = 0; k + 2 < p.length; k += 3) {
      x += p[k]; y += p[k + 1]; z += p[k + 2];
      pts.push([x / 1e6, y / 1e6]); h.push(z / 10);
    }
    if (pts.length >= 2) out.push({ i, c, ...(s ? { s } : {}), pts, h, along: alongOf(pts), box: boxOf(pts) });
  }
  return out;
}

export function interp(xs: ArrayLike<number>, ys: ArrayLike<number>, x: number): number {
  const n = xs.length - 1;
  if (x <= xs[0]) return ys[0];
  if (x >= xs[n]) return ys[n];
  let k = 1;
  while (xs[k] < x) k++;
  const t = xs[k] > xs[k - 1] ? (x - xs[k - 1]) / (xs[k] - xs[k - 1]) : 0;
  return ys[k - 1] + (ys[k] - ys[k - 1]) * t;
}

export const sameNumbers = (a: ArrayLike<number>, b: ArrayLike<number>) =>
  a.length === b.length && Array.prototype.every.call(a, (x: number, i: number) => Object.is(x, b[i]));

export function deckFloor(at: ArrayLike<number>, ground: ArrayLike<number>, clear: number): (s: number) => number {
  const xs: number[] = [], ys: number[] = [];
  for (let i = 0; i < at.length; i++) if (ground[i] > 0) { xs.push(at[i]); ys.push(ground[i] + clear); }
  return xs.length ? (s) => interp(xs, ys, s) : () => -Infinity;
}

export function matchReal(bridge: Bridge, reals: RealBridge[]): void {
  const { pts, along } = bridge, n = pts.length - 1, at: number[] = [], hs: number[] = [], by = new Map<Structure, number>();
  const rail = bridge.cls === 'rail';
  if (bridge.cls !== 'transit') reals = reals.filter((r) => (r.c === 'rail') === rail);
  for (let k = 0; k <= n; k++) {
    const hit = reals.length ? nearestBridge(reals, pts[k], pts[Math.max(0, k - 1)], pts[Math.min(n, k + 1)], MATCH_M) : null;
    if (!hit) continue;
    at.push(along[k]); hs.push(interp(hit.bridge.along, hit.bridge.h, hit.s));
    if (hit.bridge.s) by.set(hit.bridge.s, (by.get(hit.bridge.s) ?? 0) + 1);
  }
  if (at.length < MATCH_SHARE * (n + 1)) { bridge.real = null; bridge.structure = undefined; return; }
  const real = Float64Array.from(along, (s) => interp(at, hs, s));
  if (!bridge.real || !sameNumbers(bridge.real, real)) bridge.real = real;
  bridge.structure = [...by].find(([, c]) => c >= (n + 1) / 2)?.[0];
}

export const widthOf = (cls: string) => (cls === 'rail' ? 5 : cls === 'transit' ? 4 : 2 * (ROAD_HALF[cls] ?? 2.5) + 1);

type XY = [number, number];
function onto(xy: XY[], along: number[], px: number, py: number, dx: number, dy: number) {
  const dl = Math.hypot(dx, dy);
  let best: { d: number; s: number; off: boolean } | null = null;
  for (let k = 1; k < xy.length; k++) {
    const [ax, ay] = xy[k - 1], sx = xy[k][0] - ax, sy = xy[k][1] - ay, l2 = sx * sx + sy * sy, l = Math.sqrt(l2);
    if (!l2 || Math.abs(sx * dx + sy * dy) < GROUP_COS * l * dl) continue;
    const t = ((px - ax) * sx + (py - ay) * sy) / l2, u = Math.max(0, Math.min(1, t)), d = Math.hypot(ax + u * sx - px, ay + u * sy - py);
    if (!best || d < best.d) best = { d, s: along[k - 1] + u * (along[k] - along[k - 1]), off: (k === 1 && t * l < -1) || (k === xy.length - 1 && (t - 1) * l > 1) };
  }
  return best;
}

const lengthOf = (b: Bridge) => b.along[b.along.length - 1];
function neighbours(p: Bridge, q: Bridge, xp: XY[], xq: XY[]): number | null {
  const hp = widthOf(p.cls) / 2, hq = widthOf(q.cls) / 2, rp = p.real, rq = q.real;
  let over = 0, gaps = 0;
  for (let k = 1; k < xp.length; k++) {
    const [ax, ay] = xp[k - 1], dx = xp[k][0] - ax, dy = xp[k][1] - ay, l = p.along[k] - p.along[k - 1], n = Math.max(1, Math.ceil(l / GROUP_STEP));
    for (let j = 0; j < n; j++) {
      const t = (j + 0.5) / n, hit = onto(xq, q.along, ax + dx * t, ay + dy * t, dx, dy);
      if (!hit || hit.off) continue;
      const gap = hit.d - hp - hq;
      if (gap > GROUP_GAP) continue;
      if (rp && rq && Math.abs(interp(p.along, rp, p.along[k - 1] + l * t) - interp(q.along, rq, hit.s)) > GROUP_DH) continue;
      over += l / n; gaps += (gap * l) / n;
    }
  }
  return over > 0 && over >= Math.min(GROUP_OVERLAP, 0.5 * lengthOf(p)) ? gaps / over : null;
}

export function groupBridges(bridges: Bridge[]): void {
  for (const b of bridges) { delete b.group; delete b.widen; delete b.spineS; }
  const n = bridges.length;
  if (n < 2) return;
  const kx = kxAt(bridges[0].pts[0][1]), ky = M_PER_DEG, xy = bridges.map((b) => b.pts.map(([x, y]): XY => [x * kx, y * ky]));
  const root = bridges.map((_, i) => i), find = (i: number): number => (root[i] === i ? i : (root[i] = find(root[i])));
  const adj: { j: number; gap: number }[][] = bridges.map(() => []);
  const order = bridges.map((_, i) => i).sort((i, j) => bridges[i].box[0] - bridges[j].box[0]), padX = GROUP_PAD / kx, padY = GROUP_PAD / ky;
  for (let a = 0; a < n; a++) {
    const i = order[a], bi = bridges[i].box;
    for (let c = a + 1; c < n; c++) {
      const j = order[c], bj = bridges[j].box;
      if (bj[0] > bi[2] + padX) break;
      if (bj[1] > bi[3] + padY || bj[3] < bi[1] - padY) continue;
      const gap = lengthOf(bridges[i]) <= lengthOf(bridges[j]) ? neighbours(bridges[i], bridges[j], xy[i], xy[j]) : neighbours(bridges[j], bridges[i], xy[j], xy[i]);
      if (gap == null) continue;
      adj[i].push({ j, gap }); adj[j].push({ j: i, gap }); root[find(i)] = find(j);
    }
  }
  const groups = new Map<number, number[]>();
  for (let i = 0; i < n; i++) if (adj[i].length) { const r = find(i); (groups.get(r) ?? (groups.set(r, []), groups.get(r)!)).push(i); }
  for (const ids of groups.values()) {
    const members = ids.map((i) => bridges[i]), rank = (i: number) => (bridges[i].real ? 1e9 : 0) + lengthOf(bridges[i]);
    const s = ids.reduce((x, y) => (rank(y) > rank(x) ? y : x)), spine = bridges[s], by = new Map<Structure, number>();
    for (const m of members) if (m.structure) by.set(m.structure, (by.get(m.structure) ?? 0) + 1);
    const structure = [...by].sort((x, y) => y[1] - x[1])[0]?.[0], group = { spine, members, ...(structure ? { structure } : {}) };
    const corridor = new Map([[s, 0]]), queue = [s];
    for (let i; (i = queue.shift()) !== undefined; ) {
      for (const { j } of adj[i]) if (!corridor.has(j)) { corridor.set(j, corridor.get(i)! + widthOf(bridges[i].cls) / 2 + widthOf(bridges[j].cls) / 2 + GROUP_GAP); queue.push(j); }
    }
    for (const i of ids) {
      const b = bridges[i], p = xy[i], last = p.length - 1, far = corridor.get(i)!;
      b.group = group;
      b.widen = Math.min(WIDEN_MAX, Math.max(0, Math.min(...adj[i].map((e) => e.gap)) / 2));
      const at = (x: number, y: number, a: XY, c: XY) => { const hit = onto(xy[s], spine.along, x, y, c[0] - a[0], c[1] - a[1]); return hit && !hit.off && hit.d <= far ? hit.s : NaN; };
      b.spineS = i === s ? Float64Array.from(b.along) : Float64Array.from(p, ([x, y], k) => {
        const back = k > 0 ? at(x, y, p[k - 1], p[k]) : NaN;
        return Number.isNaN(back) && k < last ? at(x, y, p[k], p[k + 1]) : back;
      });
    }
  }
}

export function memberDeck(along: number[], spineS: ArrayLike<number>, own: (s: number) => number, spine: (s: number) => number): (s: number) => number {
  const off: [number, number][] = [];
  for (let k = 1; k < along.length; k++) if (Number.isNaN(spineS[k - 1]) || Number.isNaN(spineS[k])) off.push([along[k - 1], along[k]]);
  if (!off.length) return (s) => spine(interp(along, spineS, s));
  if (off.length === along.length - 1) return own;
  const len = along[along.length - 1];
  return (s) => {
    const c = Math.min(len, Math.max(0, s)), z = own(s);
    let d = Infinity;
    for (const [a, b] of off) d = Math.min(d, c < a ? a - c : c > b ? c - b : 0);
    return d > 0 ? z + (spine(interp(along, spineS, c)) - z) * Math.min(1, d / BLEND_M) : z;
  };
}
