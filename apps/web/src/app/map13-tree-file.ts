// Trees of the new look (?look=13), the part without a map: swisstopo's vegetation tiles ("i3dm", one or several in a "cmpt"), and the forms of the trees,
// both after the iPhone's TreeFile and TreeShape. Pure, so that it is tested without a browser.
import { boxDistance, clamp, mercatorMetres, type LngLat } from '../geo.ts';
const HOST = 'https://3d.geo.admin.ch/ch.swisstopo.vegetation.3d/v1/20250728/10/',
  SIDE = 1024,
  DEG = 180 / Math.PI;
/** 1,024 by 1,024 tiles over a box round Switzerland, some 340 by 220 m each, rows counted from the south. */
const [WEST, SOUTH, EAST, NORTH] = [0.10395173048091878, 0.799669540091651, 0.18307746929678748, 0.83441919811829].map(
  (v) => v * DEG,
);
const DX = (EAST - WEST) / SIDE,
  DY = (NORTH - SOUTH) / SIDE;
export interface Plot {
  x: number;
  y: number;
  key: string;
  url: string;
  west: number;
  south: number;
  east: number;
  north: number;
  center: LngLat;
}
export function plot(x: number, y: number): Plot {
  const west = WEST + x * DX,
    south = SOUTH + y * DY,
    east = west + DX,
    north = south + DY;
  return {
    x,
    y,
    key: `${x}/${y}`,
    url: `${HOST}${x}/${y}.i3dm`,
    west,
    south,
    east,
    north,
    center: [(west + east) / 2, (south + north) / 2],
  };
}
/** The tiles within so many metres, the nearest first. */
export function plotsAround(at: LngLat, metres: number): Plot[] {
  const dy = metres / 111000,
    dx = dy / Math.cos(at[1] / DEG),
    out: [number, Plot][] = [],
    to = (v: number) => clamp(Math.floor(v), 0, SIDE - 1);
  if (at[0] + dx < WEST || at[0] - dx > EAST || at[1] + dy < SOUTH || at[1] - dy > NORTH) return [];
  for (let x = to((at[0] - dx - WEST) / DX); x <= to((at[0] + dx - WEST) / DX); x++)
    for (let y = to((at[1] - dy - SOUTH) / DY); y <= to((at[1] + dy - SOUTH) / DY); y++)
      ((p, d) => d <= metres && out.push([d, p]))(...((p) => [p, boxDistance(p, at)] as const)(plot(x, y)));
  return out.sort((a, b) => a[0] - b[0]).map(([, p]) => p);
}
// The earth as the tiles have it (WGS 84), and metres round a place on it.
const RAD = Math.PI / 180,
  A = 6378137,
  F = 1 / 298.257223563,
  E2 = F * (2 - F);
export const toEcef = (
  lng: number,
  lat: number,
  h = 0,
  l = lng * RAD,
  p = lat * RAD,
  n = A / Math.sqrt(1 - E2 * Math.sin(p) ** 2),
): [number, number, number] => [
  (n + h) * Math.cos(p) * Math.cos(l),
  (n + h) * Math.cos(p) * Math.sin(l),
  (n * (1 - E2) + h) * Math.sin(p),
];
function enuFrame(origin: LngLat): (x: number, y: number, z: number, out: Float64Array, at: number) => void {
  const l = origin[0] * RAD,
    p = origin[1] * RAD,
    [ox, oy, oz] = toEcef(origin[0], origin[1], 0);
  const sl = Math.sin(l),
    cl = Math.cos(l),
    sp = Math.sin(p),
    cp = Math.cos(p),
    w = 1 - E2 * sp * sp,
    kx = Math.sqrt(w),
    ky = (w * Math.sqrt(w)) / (1 - E2);
  return (x, y, z, out, at) =>
    ((dx, dy, dz) =>
      out.set(
        [
          (-sl * dx + cl * dy) * kx,
          (-sp * cl * dx - sp * sl * dy + cp * dz) * ky,
          cp * cl * dx + cp * sl * dy + sp * dz,
        ],
        at,
      ))(x - ox, y - oy, z - oz);
}
/** Four numbers a tree: metres to the east and north of the tile's middle, the ground there above the sea, how tall it is. */
export function readTrees(file: ArrayBuffer, center: LngLat): Float32Array {
  const view = new DataView(file),
    out: number[] = [],
    local = enuFrame(center),
    at = new Float64Array(3),
    text = new TextDecoder();
  const json = (from: number, n: number) =>
    (n ? JSON.parse(text.decode(new Uint8Array(file, from, n))) : {}) as Record<string, unknown>;
  const part = (from: number, depth: number): void => {
    const kind = text.decode(new Uint8Array(file, from, 4));
    if (kind === 'cmpt' && depth < 3) {
      for (
        let i = 0, p = from + 16, n = view.getUint32(from + 12, true);
        i < Math.min(1000, n);
        i++, p += view.getUint32(p + 8, true)
      )
        part(p, depth + 1);
      return;
    }
    if (kind !== 'i3dm') throw new Error('not a tile of trees');
    const word = (i: number) => view.getUint32(from + i * 4, true),
      body = from + 32 + word(3),
      table = json(from + 32, word(3)),
      n = Number(table.INSTANCES_LENGTH ?? 0);
    const offset = (k: string) => (table[k] as { byteOffset?: number } | undefined)?.byteOffset,
      position = offset('POSITION'),
      scale = offset('SCALE');
    if (!n) return;
    if (position === undefined || n > 200_000) throw new Error('a damaged tile of trees');
    const [mx, my, mz] = (table.RTC_CENTER as number[] | undefined) ?? [0, 0, 0],
      heights = json(body + word(4), word(5)).Height as number[] | undefined;
    const float = (p: number) => view.getFloat32(body + p, true);
    for (let i = 0; i < n; i++) {
      const tall = scale === undefined ? 12 : float(scale + i * 4),
        ground = heights?.[i] ?? NaN;
      if (!(tall > 1) || !(ground > 100 && ground < 4800)) continue;
      local(float(position + i * 12) + mx, float(position + i * 12 + 4) + my, float(position + i * 12 + 8) + mz, at, 0);
      if (Math.abs(at[0]) < 500 && Math.abs(at[1]) < 400) out.push(at[0], at[1], ground, Math.min(60, tall));
    }
  };
  part(0, 0);
  return new Float32Array(out);
}
export const LEAFY = 0,
  FIR = 4,
  BUSH = 6,
  FORMS = 8,
  STRIDE = 20;
const chance = (i: number, salt: number) =>
  ((h) => ((h = Math.imul(h ^ (h >>> 15), 2_246_822_519)), ((h ^ (h >>> 13)) >>> 0) / 2 ** 32))(
    Math.imul(i + 1, 2_654_435_761) ^ Math.imul(salt, 40_503),
  );
/** What the graphics chip reads for each tree, 20 bytes: where its foot is (metres, from `ground` where the drawn land is known), how tall (quarters of a metre), how wide (sixteenths), its form,
 * how it is turned, and from how near it is seen; those seen from furthest away first, so that from afar a part of the list is enough. On a slope the foot is taken from the lower side. */
export function standTrees(
  trees: Float32Array,
  salt: number,
  ground?: (x: number, y: number) => number | undefined,
): { data: ArrayBuffer; count: number; low: number; high: number } {
  const n = trees.length / 4,
    order = Array.from({ length: n }, (_, i) => [Math.floor(chance(i, salt) * 256), i]).sort((a, b) => b[0] - a[0]);
  const data = new ArrayBuffer(n * STRIDE),
    f = new Float32Array(data),
    b = new Uint8Array(data);
  let count = 0,
    low = Infinity,
    high = -Infinity;
  for (const [seed, i] of order) {
    const [x, y, sea, scan] = trees.subarray(i * 4, i * 4 + 4),
      up = clamp((sea - 600) / 900, 0, 1),
      bush = scan < 3;
    const fir = !bush && (chance(i, salt + 1) < 0.12 + 0.78 * up * up * (3 - 2 * up) || scan > 32);
    // (the scan does not say how wide a crown is; swisstopo's own model of a tree is 0.4 times as wide as it is high)
    let broad =
        (bush
          ? Math.min(2.2, scan * 0.75)
          : fir
            ? Math.min(4.4, 0.2 + scan * 0.165)
            : Math.min(6, 0.4 + scan * 0.215)) *
        (0.86 + 0.28 * chance(i, salt + 2)),
      tall = scan;
    const here = ground?.(x, y),
      east = here && ground!(x + 4, y),
      north = here && ground!(x, y + 4),
      slope = here && east && north ? Math.hypot(east - here, north - here) / 4 : 0;
    if (slope > 1.75) continue; // (in a wall of rock none stands, it would hang before it)
    const small = 1 - 0.45 * clamp((slope - 1) / 0.75, 0, 1),
      foot = (here || sea) - slope * (broad *= small) * (bush || fir ? 0.55 : 0.15);
    tall *= small;
    f.set([x, y, foot], count * 5);
    b.set(
      [
        Math.min(255, tall * 4),
        Math.min(255, broad * 16),
        (bush ? BUSH : fir ? FIR : LEAFY) + Math.floor(chance(i, salt + 3) * (bush || fir ? 2 : 4)),
        chance(i, salt + 4) * 256,
        seed,
      ],
      count * STRIDE + 12,
    );
    [count, low, high] = [count + 1, Math.min(low, foot), Math.max(high, foot + tall)];
  }
  return { data: data.slice(0, count * STRIDE), count, low, high };
}
const HIGH = 4.2,
  LOW = 0.42,
  CONE = [
    [1, 0.27],
    [0.92, 0.35],
  ].map(([foot, tip]) => ({ foot, tip, turn: (foot - tip) / (HIGH - tip - LOW) }));
type V3 = [number, number, number];
const LUMPS: [V3, number][][] = [
  [
    [[0, 0, 0], 1],
    [[0.3, 0.12, 0.42], 0.74],
    [[-0.34, -0.2, 0.16], 0.78],
  ],
  [
    [[0, 0, 0], 1],
    [[-0.18, 0.3, 0.48], 0.72],
  ],
  [
    [[0, 0, 0], 0.98],
    [[0.4, -0.1, 0.05], 0.72],
    [[-0.16, 0.2, 0.5], 0.7],
  ],
  [
    [[0, 0, 0], 1],
    [[0.1, -0.12, 0.4], 0.8],
  ],
];
/** The surface of a crown: `t` 0 its foot … π its tip, `a` round it; x and y in widths of the crown (its half), z in heights of the tree. */
function crown(form: number, t: number, a: number): V3 {
  const d: V3 = [Math.sin(t) * Math.cos(a), Math.sin(t) * Math.sin(a), -Math.cos(t)];
  if (form >= BUSH) {
    const r = Math.sin(t) * (1 + (form === BUSH ? 0.07 : 0.05) * Math.sin((form - 4) * a + 1) * Math.sin(t));
    return [
      Math.cos(a) * r,
      Math.sin(a) * r,
      d[2] < 0 ? d[2] * 0.12 : d[2] * (1 - 0.06 * Math.sin(3 * a) * Math.sin(t)),
    ];
  }
  if (form >= FIR) {
    // a rounded cone: what a large ball near the ground and a small one at the tip have between them
    const c = CONE[form - FIR],
      tip = d[2] > c.turn,
      ball = tip ? c.tip : c.foot,
      wide = Math.sin(t) * ball * (1 + 0.035 * Math.sin(2 * a + form));
    return [
      Math.cos(a) * wide,
      Math.sin(a) * wide,
      tip ? 1 - ((1 - d[2]) * ball) / HIGH : (LOW + d[2] * ball * (d[2] < 0 ? 0.5 : 1)) / HIGH,
    ];
  }
  let sum = 0;
  for (const [c, r] of LUMPS[form]) {
    const b = d[0] * c[0] + d[1] * c[1] + d[2] * c[2];
    sum += (b + Math.sqrt(Math.max(0, b * b - c[0] ** 2 - c[1] ** 2 - c[2] ** 2 + r * r))) ** 9;
  }
  const s = sum ** (1 / 9) * 0.95,
    w = 1 - 0.1 * d[2]; // (heavier below than above)
  return [d[0] * s * w, d[1] * s * w, 0.25 + ((d[2] * s + 0.95) / (0.95 + 1.22)) * 0.75];
}
export type TreeMesh = { points: Float32Array; each: number; triangles: Uint16Array };
/** From near to far: sides, the crown's rings in degrees, sides of the trunk. */
export const FINE = [
  { sides: 12, rings: [38, 76, 116, 152], trunk: 5 },
  { sides: 9, rings: [52, 97, 148], trunk: 3 },
];
/** All forms have the same triangles and only their points differ (eight numbers each: the place and whether it is trunk, the way up), so the trees of a tile are one draw. */
export function treeMesh({ sides, rings, trunk }: (typeof FINE)[number]): TreeMesh {
  const points: number[] = [],
    triangles: number[] = [],
    sub = (a: V3, b: V3): V3 => [a[0] - b[0], a[1] - b[1], a[2] - b[2]];
  for (let f = 0; f < FORMS; f++) {
    points.push(...crown(f, 0, 0), 0, 0, 0, -1, 0);
    rings.forEach((deg, r) => {
      for (let s = 0; s < sides; s++) {
        const t = deg / DEG,
          a = ((s + ((r + 1) % 2) * 0.5) / sides) * 2 * Math.PI,
          e = 0.01,
          u = sub(crown(f, t, a + e), crown(f, t, a - e)),
          v = sub(crown(f, t + e, a), crown(f, t - e, a));
        const n: V3 = [u[1] * v[2] - u[2] * v[1], u[2] * v[0] - u[0] * v[2], u[0] * v[1] - u[1] * v[0]],
          l = Math.hypot(...n);
        points.push(...crown(f, t, a), 0, n[0] / l, n[1] / l, n[2] / l, 0);
      }
    });
    points.push(...crown(f, Math.PI, 0), 0, 0, 0, 1, 0);
    for (let s = 0; s < trunk; s++) {
      const a = (s / trunk) * 2 * Math.PI,
        c = Math.cos(a),
        d = Math.sin(a),
        has = f < FIR ? 1 : 0;
      points.push(
        c * 0.23 * has,
        d * 0.23 * has,
        has ? -0.08 : 0.3,
        1,
        c,
        d,
        0,
        0,
        c * 0.15 * has,
        d * 0.15 * has,
        0.3,
        1,
        c,
        d,
        0,
        0,
      );
    }
  }
  const point = (r: number, s: number) => 1 + (r - 1) * sides + (s % sides),
    last = rings.length,
    tip = 1 + last * sides;
  for (let s = 0; s < sides; s++) {
    triangles.push(0, point(1, s + 1), point(1, s), point(last, s), point(last, s + 1), tip);
    for (let r = 1; r < last; r++)
      ((k) =>
        triangles.push(
          point(r, s),
          point(r, s + 1),
          point(r + 1, s + k),
          point(r, s + 1),
          point(r + 1, s + 1 + k),
          point(r + 1, s + k),
        ))(r % 2);
  }
  for (let s = 0; s < trunk; s++)
    ((a, b) => triangles.push(a, b, a + 1, b, b + 1, a + 1))(tip + 1 + s * 2, tip + 1 + ((s + 1) % trunk) * 2);
  return { points: new Float32Array(points), each: points.length / 8 / FORMS, triangles: new Uint16Array(triangles) };
}
export const FAR = 2,
  LID = 10,
  NEAR_M = [170, 420];
/** How many of a tile's trees may be seen at a distance: they are sorted by how far each is seen. */
export const seenAt = (count: number, away: number, reach: number) =>
  away >= reach ? 0 : Math.min(count, Math.floor(count * Math.min(1, (1 - away / reach) / 0.7 + 0.02)) + 1);
/** As far and as fine as `most` triangles allow: first trees are coarser from nearer on, then they are seen from less far. */
export function fitTrees(
  tiles: readonly { count: number; away: number }[],
  cost: readonly number[],
  reach: number,
  most: number,
): { fine: number; reach: number } {
  const all = (fine: number, r: number) =>
    tiles.reduce((sum, t) => sum + seenAt(t.count, t.away, r) * cost[fineAt(t.away, fine)], 0);
  for (const fine of [1.4, 1.15, 1, 0.8, 0.6, 0.45, 0.3, 0.15, 0]) if (all(fine, reach) <= most) return { fine, reach };
  for (const thin of [0.85, 0.7, 0.55, 0.42, 0.3])
    if (all(0, reach * thin) <= most) return { fine: 0, reach: reach * thin };
  return { fine: 0, reach: reach * 0.2 };
}
export const fineAt = (away: number, fine: number) =>
  ((k) => (k < 0 ? FAR : k))(NEAR_M.findIndex((m) => away < m * fine));
export const middleOf = (origin: LngLat, at: LngLat) => mercatorMetres(origin, at);
