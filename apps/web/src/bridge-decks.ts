// Joining tiled bridge pieces, matching measured heights, grouping multi-deck bridges, and tilted-map x-ray geometry (docs/map-terrain.md).
import { clamp, distM, kxAt, M_PER_DEG, segAt } from './geo.ts';
import { cumLength, SegmentGrid } from './geom2d.ts';
import { ROAD_HALF } from './live-lines.ts';
export { clipToBox } from './live-lines.ts';
export type Structure = 'arch' | 'beam' | 'truss' | 'suspension' | 'cable-stayed';
type Box = [number, number, number, number];
type XY = [number, number];
type Line = { pts: LngLat[]; along: number[]; box: Box };
export interface Bridge extends Line {
  cls: string;
  solidA: boolean;
  solidB: boolean;
  real?: Float64Array | null;
  structure?: Structure;
  group?: { spine: Bridge; members: Bridge[]; structure?: Structure };
  widen?: number;
  spineS?: Float64Array;
}
export interface RealBridge extends Line {
  i: number;
  c: string;
  s?: Structure;
  h: number[];
}
export interface RealBridgeFile {
  bridges: { i: number; c: string; s?: Structure; p: number[] }[];
}
const JOIN_M = 1,
  PORTAL_M = 3,
  CELL = 0.00005,
  MATCH_M = 6,
  MATCH_SHARE = 0.7;
const GROUP_COS = Math.cos((30 * Math.PI) / 180),
  GROUP_GAP = 3,
  GROUP_DH = 2,
  GROUP_OVERLAP = 30,
  GROUP_STEP = 5,
  GROUP_PAD = 12,
  WIDEN_MAX = 1.5;
export const BLEND_M = 10,
  CABLE_LOW = 1.5,
  GRADE = 0.04,
  DEPTH = 12,
  COVER = 8,
  RAMP = 300;
const dedupe = (pts: LngLat[]) => pts.filter((p, i) => !i || p[0] !== pts[i - 1][0] || p[1] !== pts[i - 1][1]),
  lengthOf = (b: Line) => b.along.at(-1)!;
const pushMap = <K, V>(m: Map<K, V[]>, k: K, v: V) => (m.get(k) ?? m.set(k, []).get(k)!).push(v);
const boxOf = (p: LngLat[]): Box => [
  Math.min(...p.map((q) => q[0])),
  Math.min(...p.map((q) => q[1])),
  Math.max(...p.map((q) => q[0])),
  Math.max(...p.map((q) => q[1])),
];
const alongOf = (pts: LngLat[], s = 0) => pts.map((p, k) => (k ? (s += distM(pts[k - 1], p)) : 0));
const topStructure = (
  list: (Structure | undefined)[],
  min = 1,
  by = new Map<Structure, number>(),
): Structure | undefined => (
  list.forEach((s) => s && by.set(s, (by.get(s) ?? 0) + 1)),
  [...by].sort((a, b) => b[1] - a[1]).find(([, c]) => c >= min)?.[0]
);
function projectSegs(
  pts: readonly XY[],
  along: number[],
  px: number,
  py: number,
  dx: number,
  dy: number,
  minCos: number,
  kx = 1,
  ky = 1,
  zero = false,
) {
  const dl = Math.hypot(dx, dy);
  let best: { d: number; s: number; off: boolean } | null = null;
  for (let k = 1; k < pts.length; k++) {
    const ax = pts[k - 1][0] * kx,
      ay = pts[k - 1][1] * ky,
      sx = pts[k][0] * kx - ax,
      sy = pts[k][1] * ky - ay,
      l2 = sx * sx + sy * sy,
      l = Math.sqrt(l2);
    if ((!l2 && !zero) || (dl > 0 && l2 > 0 && Math.abs(sx * dx + sy * dy) < minCos * l * dl)) continue;
    const t = l2 ? ((px - ax) * sx + (py - ay) * sy) / l2 : 0,
      u = clamp(t, 0, 1),
      d = Math.hypot(ax + u * sx - px, ay + u * sy - py);
    if (!best || d < best.d)
      best = {
        d,
        s: along[k - 1] + u * (along[k] - along[k - 1]),
        off: (k === 1 && t * l < -1) || (k === pts.length - 1 && (t - 1) * l > 1),
      };
  }
  return best;
}
export function bridgeChains(
  pieces: { cls: string; pts: LngLat[] }[],
  tunnelEnds: LngLat[],
  openAt: (p: LngLat) => boolean,
): Bridge[] {
  const cells = new Map<number, number[]>(),
    tunnels = new Map<number, LngLat[]>(),
    ps: { cls: string; pts: LngLat[] }[] = [];
  const cell = (v: number) => Math.floor(v / CELL),
    add = <T>(m: Map<number, T[]>, p: LngLat, v: T) => pushMap(m, cell(p[0]) * 4194304 + cell(p[1]), v);
  const hits = <T>(m: Map<number, T[]>, [px, py]: LngLat) =>
    [-1, 0, 1].flatMap((dx) => [-1, 0, 1].flatMap((dy) => m.get((cell(px) + dx) * 4194304 + cell(py) + dy) ?? []));
  const same = (a: LngLat[], b: LngLat[]) =>
    a.length === b.length &&
    (a.every((p, k) => distM(p, b[k]) <= JOIN_M) || a.every((p, k) => distM(p, b[b.length - 1 - k]) <= JOIN_M));
  for (const p of pieces) {
    const pts = dedupe(p.pts);
    if (pts.length >= 2 && !hits(cells, pts[0]).some((e) => ps[e >> 1].cls === p.cls && same(ps[e >> 1].pts, pts)))
      ((i) => [pts[0], pts.at(-1)!].forEach((end, b) => add(cells, end, 2 * i + b)))(ps.push({ cls: p.cls, pts }) - 1);
  }
  tunnelEnds.forEach((t) => add(tunnels, t, t));
  const used = ps.map(() => false),
    endOf = (e: number) => ps[e >> 1].pts.at(e & 1 ? -1 : 0)!;
  const near = (p: LngLat, cls?: string) =>
    hits(cells, p).filter((e) => (!cls || ps[e >> 1].cls === cls) && distM(endOf(e), p) <= JOIN_M);
  const solid = (p: LngLat) =>
    !openAt(p) && near(p).length <= 1 && !hits(tunnels, p).some((t) => distM(t, p) <= PORTAL_M);
  const grow = (cls: string, pts: LngLat[]): LngLat[] =>
    ((p) =>
      ((e) =>
        e == null
          ? pts
          : ((used[e >> 1] = true),
            pts.push(...(e & 1 ? ps[e >> 1].pts.toReversed() : ps[e >> 1].pts)),
            grow(cls, pts)))(
        near(p, cls)
          .filter((k) => !used[k >> 1])
          .sort((a, b) => distM(endOf(a), p) - distM(endOf(b), p))[0],
      ))(pts.at(-1)!);
  const open = (p: LngLat, i: number, cls: string) => near(p, cls).every((e) => e >> 1 === i);
  return ps
    .map((q, i) => [i, open(q.pts[0], i, q.cls), open(q.pts.at(-1)!, i, q.cls)] as const)
    .sort((x, y) => +(y[1] || y[2]) - +(x[1] || x[2]))
    .flatMap(([i, a, b]) =>
      used[i]
        ? []
        : ((used[i] = true),
          ((cls, clean) => [
            {
              cls,
              pts: clean,
              along: alongOf(clean),
              solidA: solid(clean[0]),
              solidB: solid(clean.at(-1)!),
              box: boxOf(clean),
            },
          ])(
            ps[i].cls,
            dedupe(
              grow(
                ps[i].cls,
                grow(ps[i].cls, !a && b ? ps[i].pts.toReversed() : ps[i].pts.slice()).reverse(),
              ).reverse(),
            ),
          )),
    );
}
export function nearestBridge<B extends Line>(
  bridges: B[],
  p: LngLat,
  a: LngLat,
  b: LngLat,
  within = 8,
): { bridge: B; s: number } | null {
  const kx = kxAt(p[1]),
    ky = M_PER_DEG,
    padX = within / kx,
    padY = within / ky;
  const best = bridges.reduce<{ bridge: B; s: number; d: number } | null>((best, bridge) => {
    const [w, s, e, n] = bridge.box;
    if (p[0] < w - padX || p[0] > e + padX || p[1] < s - padY || p[1] > n + padY) return best;
    const hit = projectSegs(
      bridge.pts,
      bridge.along,
      p[0] * kx,
      p[1] * ky,
      (b[0] - a[0]) * kx,
      (b[1] - a[1]) * ky,
      0.7,
      kx,
      ky,
      true,
    );
    return hit && hit.d < (best?.d ?? within) ? { bridge, s: hit.s, d: hit.d } : best;
  }, null);
  return best && { bridge: best.bridge, s: best.s };
}
export const decodeBridges = (file: RealBridgeFile): RealBridge[] =>
  file.bridges.flatMap(({ i, c, s, p }) => {
    const pts: LngLat[] = [],
      h: number[] = [];
    for (let k = 0, x = 0, y = 0, z = 0; k + 2 < p.length; k += 3)
      pts.push([(x += p[k]) / 1e6, (y += p[k + 1]) / 1e6]) && h.push((z += p[k + 2]) / 10);
    return pts.length >= 2 ? [{ i, c, ...(s ? { s } : {}), pts, h, along: alongOf(pts), box: boxOf(pts) }] : [];
  });
export const interp = (xs: ArrayLike<number>, ys: ArrayLike<number>, x: number): number =>
  x <= xs[0] || x >= xs[xs.length - 1]
    ? ys[x <= xs[0] ? 0 : xs.length - 1]
    : ((k) => ys[k - 1] + (ys[k] - ys[k - 1]) * (xs[k] > xs[k - 1] ? (x - xs[k - 1]) / (xs[k] - xs[k - 1]) : 0))(
        segAt(xs, x),
      );
export const sameNumbers = (a: ArrayLike<number>, b: ArrayLike<number>) =>
  a.length === b.length && Array.prototype.every.call(a, (x: number, i: number) => Object.is(x, b[i]));
export const deckFloor = (at: ArrayLike<number>, ground: ArrayLike<number>, clear: number): ((s: number) => number) =>
  ((xs, ys) => (xs.length ? (s: number) => interp(xs, ys, s) : () => -Infinity))(
    Array.from(at).filter((_, i) => ground[i] > 0),
    Array.from(at, (_, i) => ground[i])
      .filter((g) => g > 0)
      .map((g) => g + clear),
  );
export function matchReal(bridge: Bridge, reals: RealBridge[]): void {
  const { pts, along } = bridge,
    n = pts.length - 1,
    cand = bridge.cls === 'transit' ? reals : reals.filter((r) => (r.c === 'rail') === (bridge.cls === 'rail'));
  const hits = cand.length
    ? pts.flatMap((p, k) =>
        ((h) => (h ? [[along[k], interp(h.bridge.along, h.bridge.h, h.s), h.bridge.s] as const] : []))(
          nearestBridge(cand, p, pts[Math.max(0, k - 1)], pts[Math.min(n, k + 1)], MATCH_M),
        ),
      )
    : [];
  const at = hits.map((h) => h[0]),
    hs = hits.map((h) => h[1]),
    real = hits.length >= MATCH_SHARE * (n + 1) ? Float64Array.from(along, (s) => interp(at, hs, s)) : null;
  if (!real || !bridge.real || !sameNumbers(bridge.real, real)) bridge.real = real;
  bridge.structure = real
    ? topStructure(
        hits.map((h) => h[2]),
        (n + 1) / 2,
      )
    : undefined;
}
export const widthOf = (cls: string) => (cls === 'rail' ? 5 : cls === 'transit' ? 4 : 2 * (ROAD_HALF[cls] ?? 2.5) + 1);
function neighbours(p: Bridge, q: Bridge, xp: XY[], xq: XY[]): number | null {
  const h = (widthOf(p.cls) + widthOf(q.cls)) / 2;
  let over = 0,
    gaps = 0;
  for (let k = 1; k < xp.length; k++) {
    const [ax, ay] = xp[k - 1],
      dx = xp[k][0] - ax,
      dy = xp[k][1] - ay,
      l = p.along[k] - p.along[k - 1],
      n = Math.max(1, Math.ceil(l / GROUP_STEP)),
      step = l / n;
    for (let j = 0; j < n; j++) {
      const t = (j + 0.5) / n,
        hit = projectSegs(xq, q.along, ax + dx * t, ay + dy * t, dx, dy, GROUP_COS),
        gap = hit && !hit.off ? hit.d - h : Infinity;
      if (
        gap <= GROUP_GAP &&
        (!p.real ||
          !q.real ||
          Math.abs(interp(p.along, p.real, p.along[k - 1] + l * t) - interp(q.along, q.real, hit!.s)) <= GROUP_DH)
      )
        [over, gaps] = [over + step, gaps + gap * step];
    }
  }
  return over > 0 && over >= Math.min(GROUP_OVERLAP, 0.5 * lengthOf(p)) ? gaps / over : null;
}
export function groupBridges(bridges: Bridge[]): void {
  for (const b of bridges) for (const k of ['group', 'widen', 'spineS'] as const) delete b[k];
  if (bridges.length < 2) return;
  const kx = kxAt(bridges[0].pts[0][1]),
    ky = M_PER_DEG,
    padX = GROUP_PAD / kx,
    padY = GROUP_PAD / ky;
  const xy = bridges.map((b) => b.pts.map(([x, y]): XY => [x * kx, y * ky])),
    ids = bridges.map((_, i) => i),
    root = ids.slice();
  const find = (i: number): number => (root[i] === i ? i : (root[i] = find(root[i]))),
    adj: [number, number][][] = ids.map(() => []);
  const order = ids.slice().sort((i, j) => bridges[i].box[0] - bridges[j].box[0]),
    groups = new Map<number, number[]>();
  for (let a = 0; a < bridges.length; a++)
    for (let c = a + 1; c < bridges.length; c++) {
      const i = order[a],
        j = order[c],
        bi = bridges[i].box,
        bj = bridges[j].box;
      if (bj[0] > bi[2] + padX) break;
      if (bj[1] > bi[3] + padY || bj[3] < bi[1] - padY) continue;
      const gap =
        lengthOf(bridges[i]) <= lengthOf(bridges[j])
          ? neighbours(bridges[i], bridges[j], xy[i], xy[j])
          : neighbours(bridges[j], bridges[i], xy[j], xy[i]);
      if (gap == null) continue;
      for (const [u, v] of [
        [i, j],
        [j, i],
      ])
        adj[u].push([v, gap]);
      root[find(i)] = find(j);
    }
  for (const i of ids) if (adj[i].length) pushMap(groups, find(i), i);
  for (const gids of groups.values()) {
    const s = gids.reduce((x, y) =>
      (bridges[y].real ? 1e9 : 0) + lengthOf(bridges[y]) > (bridges[x].real ? 1e9 : 0) + lengthOf(bridges[x]) ? y : x,
    );
    const members = gids.map((i) => bridges[i]),
      spine = bridges[s],
      structure = topStructure(members.map((m) => m.structure));
    const group = { spine, members, ...(structure ? { structure } : {}) },
      far = new Map([[s, 0]]),
      queue = [s];
    for (const i of queue)
      for (const [j] of adj[i])
        if (!far.has(j))
          far.set(j, far.get(i)! + (widthOf(bridges[i].cls) + widthOf(bridges[j].cls)) / 2 + GROUP_GAP) &&
            queue.push(j);
    for (const i of gids) {
      const b = bridges[i],
        p = xy[i],
        maxD = far.get(i)!;
      const at = (
        k: number,
        a: number,
        c: number,
        h = projectSegs(xy[s], spine.along, p[k][0], p[k][1], p[c][0] - p[a][0], p[c][1] - p[a][1], GROUP_COS),
      ) => (h && !h.off && h.d <= maxD ? h.s : null);
      Object.assign(b, {
        group,
        widen: Math.min(WIDEN_MAX, Math.max(0, Math.min(...adj[i].map((e) => e[1])) / 2)),
        spineS:
          i === s
            ? Float64Array.from(b.along)
            : Float64Array.from(
                p,
                (_, k) => (k > 0 ? at(k, k - 1, k) : null) ?? (k < p.length - 1 ? at(k, k, k + 1) : null) ?? NaN,
              ),
      });
    }
  }
}
export function memberDeck(
  along: number[],
  spineS: ArrayLike<number>,
  own: (s: number) => number,
  spine: (s: number) => number,
): (s: number) => number {
  const off = along
    .slice(1)
    .flatMap((b, k) => (Number.isNaN(spineS[k]) || Number.isNaN(spineS[k + 1]) ? [[along[k], b] as XY] : []));
  return !off.length || off.length === along.length - 1
    ? off.length
      ? own
      : (s) => spine(interp(along, spineS, s))
    : (s) =>
        ((c, z) =>
          ((d) => (d > 0 ? z + (spine(interp(along, spineS, c)) - z) * Math.min(1, d / BLEND_M) : z))(
            Math.min(...off.map(([a, b]) => (c < a ? a - c : c > b ? c - b : 0))),
          ))(clamp(s, 0, along.at(-1)!), own(s));
}
type CableKind = 'suspension' | 'cable-stayed';
export const nodesOf = (fixed: number[], every: number, min = 1): number[] => [
  ...fixed.slice(0, 1),
  ...fixed
    .slice(1)
    .flatMap((b, i) =>
      ((a, n) => Array.from({ length: n }, (_, j) => (j + 1 === n ? b : a + ((b - a) * (j + 1)) / n)))(
        fixed[i],
        Math.max(min, Math.round((b - fixed[i]) / every)),
      ),
    ),
];
export const archRise = (c: number, room: number, r = Math.min(c / 2, room)): number | null =>
  c > 0 && r >= 2 && r >= c / 5 ? r : null;
export const archCurve = (c: number, r: number, k: number): [number, number][] =>
  ((R) =>
    ((a) =>
      Array.from({ length: k + 1 }, (_, i): [number, number] =>
        !i
          ? [0, 0]
          : i === k
            ? [c, 0]
            : [c / 2 + R * Math.sin(-a + (2 * a * i) / k), r - R + R * Math.cos(-a + (2 * a * i) / k)],
      ))(Math.atan2(c / 2, R - r)))(((c * c) / 4 + r * r) / (2 * r));
export const towersOf = (s: CableKind, len: number): number[] =>
  s === 'suspension' ? [len / 5, (4 * len) / 5] : len < 150 ? [len / 2] : [len / 4, (3 * len) / 4];
export const towerHeight = (s: CableKind, len: number, towers: number[]): number =>
  s === 'suspension'
    ? (towers.at(-1)! - towers[0]) / 8 + CABLE_LOW
    : Math.max(
        6,
        0.4 * Math.max(towers[0], len - towers.at(-1)!, ...towers.slice(1).map((t, i) => (t - towers[i]) / 2)),
      );
export const cableZ = (s: number, len: number, [a, b]: number[], top: number): number =>
  s <= a
    ? a > 0
      ? top * (Math.max(0, s) / a) ** 2
      : top
    : s >= b
      ? len > b
        ? top * (Math.max(0, len - s) / (len - b)) ** 2
        : top
      : CABLE_LOW + (top - CABLE_LOW) * ((2 * (s - a)) / (b - a) - 1) ** 2;
export const KIND = { walk: 0, walkUnder: 1, walkArrow: 2, walkCasing: 3, walkTread: 4 } as const,
  KINDS = 5;
export type Kind = (typeof KIND)[keyof typeof KIND];
export const LINE_ORDER: Kind[] = [KIND.walkCasing, KIND.walkUnder, KIND.walk, KIND.walkTread, KIND.walkArrow];
export interface LineMesh {
  lines: Float32Array;
  box: number[];
}
export class MeshBuilder {
  private parts: number[][] = [];
  path(pts: readonly (readonly number[])[], closed: boolean, kind: Kind) {
    const n = pts.length,
      part = (this.parts[LINE_ORDER.indexOf(kind)] ||= []);
    for (let i = 0; i < (closed ? n : n - 1); i++) {
      const a = pts[i],
        b = pts[(i + 1) % n],
        p = closed || i > 0 ? pts[(i + n - 1) % n] : a,
        q = closed || i + 2 < n ? pts[(i + 2) % n] : b;
      if (a[0] !== b[0] || a[1] !== b[1] || a[2] !== b[2])
        part.push(p[0], p[1], p[2], a[0], a[1], a[2], b[0], b[1], b[2], q[0], q[1], q[2], kind);
    }
  }
  build(): LineMesh {
    const lines = new Float32Array(this.parts.flat()),
      box = [Infinity, Infinity, Infinity, -Infinity, -Infinity, -Infinity];
    for (let i = 0; i < lines.length; i += 13)
      for (const o of [3, 6])
        for (let c = 0; c < 3; c++)
          [box[c], box[c + 3]] = [Math.min(box[c], lines[i + o + c]), Math.max(box[c + 3], lines[i + o + c])];
    return { lines, box };
  }
}
const gridOf = (lines: XY[][], g = new SegmentGrid(50)) => (lines.forEach((l, i) => g.addLine(l, i)), g);
export const nearLines =
  (lines: XY[][], within: number, index = gridOf(lines)): ((p: XY) => boolean) =>
  (p) =>
    index.closest(p[0], p[1], within) >= 0;
export function tunnelPortals(pieces: XY[][], portalAt: (p: XY) => boolean = () => true, minLength = 40): XY[] {
  const lines = pieces.filter((l) => l.length >= 2),
    near = gridOf(lines),
    parent = lines.map((_, i) => i);
  const root = (i: number): number => (parent[i] === i ? i : (parent[i] = root(parent[i]))),
    free: [number, XY][] = [],
    len = new Map<number, number>();
  lines.forEach((l, i) =>
    [l[0], l.at(-1)!].forEach((end) =>
      ((o) => (o < 0 ? free.push([i, end]) : (parent[root(i)] = root(near.tags[o]))))(
        near.closest(end[0], end[1], 3, i),
      ),
    ),
  );
  lines.forEach((l, i) => len.set(root(i), (len.get(root(i)) ?? 0) + cumLength(l).at(-1)!));
  return free.filter(([p, end]) => len.get(root(p))! >= minLength && portalAt(end)).map(([, end]) => end);
}
export function sloped(xy: number[][], z: number[], lift: (i: number) => boolean = () => false): number[][] {
  const along = cumLength(xy),
    total = along.at(-1)!;
  const changes = xy
    .slice(1)
    .flatMap((_, k): [number, number, number][] =>
      ((dz) =>
        !dz
          ? []
          : ((run) => ((a) => [[a, a + run, dz]])(clamp((along[k + 1] + along[k] - run) / 2, 0, total - run)))(
              lift(k + 1) ? 0 : Math.min(total, Math.abs(dz) * 1.65),
            ))(z[k + 1] - z[k]),
    );
  if (!changes.length) return xy.map((p, i) => [p[0], p[1], z[i]]);
  const marks: [number, number][] = [
    ...along.map((d): [number, number] => [d, 0]),
    ...changes.flatMap(([a, b]): [number, number][] =>
      a === b
        ? [
            [a, 1],
            [a, 0],
          ]
        : [
            [a, 0],
            [b, 0],
          ],
    ),
  ];
  return marks
    .sort((x, y) => x[0] - y[0] || y[1] - x[1])
    .reduce<number[][]>((out, [d, before]) => {
      const k = segAt(along, d),
        seg = along[k] - along[k - 1],
        f = seg ? clamp((d - along[k - 1]) / seg, 0, 1) : 0;
      const h = changes.reduce(
        (s, [a, b, dz]) =>
          s + (b === a ? ((before ? d > b : d >= b) ? dz : 0) : d >= b ? dz : d > a ? (dz * (d - a)) / (b - a) : 0),
        z[0],
      );
      const p = [xy[k - 1][0] + (xy[k][0] - xy[k - 1][0]) * f, xy[k - 1][1] + (xy[k][1] - xy[k - 1][1]) * f, h],
        last = out.at(-1);
      if (!last || Math.hypot(p[0] - last[0], p[1] - last[1]) > 1e-6 || Math.abs(p[2] - last[2]) > 1e-6) out.push(p);
      return out;
    }, []);
}
export function stairTreads(pts: number[][]): number[][] {
  const out: number[][] = [],
    sloping = (i: number) =>
      Math.hypot(pts[i][0] - pts[i - 1][0], pts[i][1] - pts[i - 1][1]) >= 0.05 && pts[i][2] !== pts[i - 1][2];
  for (let i = 1; i < pts.length; i++)
    if (sloping(i)) {
      let j = i;
      const dir = Math.sign(pts[i][2] - pts[i - 1][2]);
      while (j + 1 < pts.length && sloping(j + 1) && Math.sign(pts[j + 1][2] - pts[j][2]) === dir) j++;
      const z0 = pts[i - 1][2],
        dz = pts[j][2] - z0,
        n = Math.max(1, Math.round(Math.abs(dz) / 0.75));
      for (let k = 1, m = i; k < n; k++) {
        const h = z0 + (dz * k) / n;
        while (m < j && (pts[m][2] - h) * dir < 0) m++;
        const [ax, ay, az] = pts[m - 1],
          [bx, by, bz] = pts[m],
          f = (h - az) / (bz - az),
          len = Math.hypot(bx - ax, by - ay);
        out.push([ax + (bx - ax) * f, ay + (by - ay) * f, h, (bx - ax) / len, (by - ay) / len]);
      }
      i = j;
    }
  return out;
}
const pos = (v?: number | null) => (v != null && v > 0 ? v : 0);
export function tunnelProfile(
  along: ArrayLike<number>,
  ground: ArrayLike<number | null>,
  mouthA: boolean,
  mouthB: boolean,
  zMouthA?: number | null,
  zMouthB?: number | null,
): (s: number, zs: number | null) => number | null {
  const n = along.length,
    setA = mouthA ? pos(zMouthA) : 0,
    setB = mouthB ? pos(zMouthB) : 0;
  const g = (i: number) => (!i && setA) || (i === n - 1 && setB) || pos(ground[i]) || Infinity,
    fwd = new Float64Array(n),
    bwd = new Float64Array(n);
  for (let i = 0; i < n; i++) fwd[i] = Math.min(g(i), i ? fwd[i - 1] + GRADE * (along[i] - along[i - 1]) : Infinity);
  for (let i = n - 1; i >= 0; i--)
    bwd[i] = Math.min(g(i), i < n - 1 ? bwd[i + 1] + GRADE * (along[i + 1] - along[i]) : Infinity);
  if (!n || !Number.isFinite(fwd[n - 1])) return () => null;
  const env = (s: number, hi = s > along[0] && s < along[n - 1] ? segAt(along, s) : 1) =>
    s <= along[0]
      ? bwd[0] + GRADE * (along[0] - s)
      : s >= along[n - 1]
        ? fwd[n - 1] + GRADE * (s - along[n - 1])
        : Math.min(fwd[hi - 1] + GRADE * (s - along[hi - 1]), bwd[hi] + GRADE * (along[hi] - s));
  const mA = g(0),
    mB = g(n - 1),
    okA = mouthA && Number.isFinite(mA),
    okB = mouthB && Number.isFinite(mB);
  const za = okA ? mA : env(along[0]),
    zb = okB ? mB : env(along[n - 1]),
    len = along[n - 1] - along[0];
  return (s, zs) => {
    const dA = okA ? s - along[0] : Infinity,
      dB = okB ? along[n - 1] - s : Infinity,
      ramp = clamp(Math.min(dA, dB) / RAMP, 0, 1);
    const grade = za + (zb - za) * (len > 0 ? clamp((s - along[0]) / len, 0, 1) : 0),
      z = grade - ramp * (Math.max(0, grade - env(s)) + DEPTH);
    return zs != null && zs > 0
      ? Math.min(
          z,
          zs -
            ramp * COVER +
            Math.max(
              (1 - clamp(dA / RAMP, 0, 1)) * Math.max(0, setA - zs),
              (1 - clamp(dB / RAMP, 0, 1)) * Math.max(0, setB - zs),
            ),
        )
      : z;
  };
}
export function bridgeProfile(
  len: number,
  zA: number | null,
  zB: number | null,
  solidA: boolean,
  solidB: boolean,
): ((s: number) => number) | null {
  const a = pos(zA) || Infinity,
    b = pos(zB) || Infinity,
    okA = solidA && a < Infinity,
    okB = solidB && b < Infinity,
    z = okA ? a : okB ? b : Math.min(a, b);
  return okA && okB ? (s) => a + (b - a) * (len > 0 ? clamp(s / len, 0, 1) : 0) : z < Infinity ? () => z : null;
}
export interface TunnelSpot {
  pts: ArrayLike<LngLat>;
  cum: ArrayLike<number>;
  level: ArrayLike<number>;
  from: number;
  to: number;
  mouthA: boolean;
  mouthB: boolean;
  bridge: boolean;
  km: number;
  road?: boolean;
}
export function tunnelSpot(
  pts: ArrayLike<LngLat>,
  cum: ArrayLike<number>,
  level: ArrayLike<number>,
  km: number,
  at?: number,
): TunnelSpot | null {
  const n = Math.min(pts.length, cum.length, level.length);
  let lo = n < 2 ? -1 : (at ?? (km <= cum[0] ? 0 : Math.min(n - 1, segAt(cum, km))));
  if (
    lo > 0 &&
    at == null &&
    km < cum[lo] &&
    (level[lo - 1] === 1 || level[lo - 1] === 2) &&
    level[lo - 1] !== level[lo]
  )
    lo--;
  const v = lo < 0 ? 0 : level[lo];
  if (v !== 1 && v !== 2) return null;
  let i0 = lo,
    i1 = lo;
  while (i0 > 0 && level[i0 - 1] === v) i0--;
  while (i1 < n - 1 && level[i1 + 1] === v) i1++;
  return {
    pts,
    cum,
    level,
    from: Math.max(0, i0 - 1),
    to: Math.min(n - 1, i1 + 1),
    mouthA: i0 > 0,
    mouthB: i1 < n - 1,
    bridge: v === 2,
    km,
  };
}
export function tunnelLine(
  coords: LngLat[],
  openStart: boolean,
  openEnd: boolean,
  ground: (p: LngLat) => number | null,
  step = 50,
): { pts: LngLat[]; z: (number | null)[] } {
  const pts: LngLat[] = [],
    along: number[] = [];
  for (let i = 0, d = 0; i < coords.length; i++) {
    const p = coords[i],
      q = coords[i - 1],
      len = i ? distM(q, p) : 0;
    for (let k = 1, t; len && (t = (k * step) / len) < 1 - 1e-6; k++)
      pts.push([q[0] + (p[0] - q[0]) * t, q[1] + (p[1] - q[1]) * t]) && along.push(d + k * step);
    pts.push(p) && along.push((d += len));
  }
  const g = pts.map(ground),
    height = tunnelProfile(along, g, !openStart, !openEnd);
  return { pts, z: pts.map((_, i) => height(along[i], g[i])) };
}
