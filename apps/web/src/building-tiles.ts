// Pure swissBUILDINGS3D 3D Tiles addressing, b3dm/glTF parsing, ECEF->ENU projection, and mesh welding.
import { clamp, EQUATOR_M, mercX, mercY, type LngLat } from './geo.ts';
export const BUILDINGS_BASE = 'https://3d.geo.admin.ch/ch.swisstopo.swissbuildings3d.3d/v1/';
export const LEAF_LEVEL: Record<string, number> = { sb3_0: 11, sb2_0: 9 },
  PART_BUILDINGS = 960,
  FOOT = 1024,
  FOOT_POINTS = 8;
const RAD = Math.PI / 180,
  A = 6378137,
  DEG_M = A * RAD,
  F = 1 / 298.257223563,
  E2 = F * (2 - F),
  FOOT_ABOVE = 0.3,
  UPRIGHT = 0.2,
  WALL_OVER = 2.5,
  utf8 = new TextDecoder();
const NOT_ON_GROUND = new Set([
  'Offenes Gebaeude',
  'Flugdach',
  'Verbindungsbrücke',
  'Verbindungsbruecke',
  'Bruecke gedeckt',
  'Brücke gedeckt',
]);
const WAYS = [
  [1, 0],
  [1, 1],
  [0, 1],
  [-1, 1],
  [-1, 0],
  [-1, -1],
  [0, -1],
  [1, -1],
];
export interface Dataset {
  base: string;
  name: string;
  region: [w: number, s: number, e: number, n: number];
  level: number;
}
type TilesetJson = {
  root: {
    boundingVolume?: { region?: number[]; box?: number[] };
    children?: { content?: { uri?: string } }[];
    content?: { uri?: string };
  };
};
export interface Cell {
  url: string;
  key: string;
  dataset: string;
  level: number;
  x: number;
  y: number;
  west: number;
  south: number;
  east: number;
  north: number;
  center: LngLat;
  size: number;
}
export interface Seen {
  onScreen: boolean;
  eyeDist: number;
  rank?: number;
}
export interface Gltf {
  nodes?: {
    mesh?: number;
    children?: number[];
    matrix?: number[];
    translation?: number[];
    rotation?: number[];
    scale?: number[];
  }[];
  meshes?: {
    primitives: {
      mode?: number;
      extensions?: { KHR_draco_mesh_compression?: { bufferView: number; attributes: Record<string, number> } };
    }[];
  }[];
  bufferViews?: { byteOffset?: number; byteLength: number }[];
  scenes?: { nodes: number[] }[];
  scene?: number;
}
export interface B3dm {
  rtc: [number, number, number];
  batchLength: number;
  batch: Record<string, unknown[]>;
  gltf: Gltf;
  bin: Uint8Array;
}
export type Mat4 = Float64Array;
export interface DracoPrimitive {
  data: Uint8Array;
  position: number;
  batchId: number | undefined;
  matrix: Mat4;
}
export interface DecodedMesh {
  positions: Float32Array;
  indices: Uint32Array;
  batchIds: Float32Array | null;
}
export interface BuildingPart {
  positions: Int16Array;
  indices: Uint16Array;
  centers: Float32Array;
  lowest: Float32Array;
  heights: Float32Array;
  keys: Float64Array;
}
export interface BuildingTile {
  parts: BuildingPart[];
  buildings: number;
  triangles: number;
  top: number;
}
type Building = {
  ids: number[];
  tris: number[];
  lo: [number, number, number];
  hi: [number, number, number];
  sx: number;
  sy: number;
};
const gridOf = (ds: Dataset, [w, s, e, n] = ds.region, cells = 2 ** ds.level) => ({
  w: w / RAD,
  s: s / RAD,
  dx: (e - w) / cells / RAD,
  dy: (n - s) / cells / RAD,
  cells,
});
export const datasetTilesets = (root: TilesetJson, base = BUILDINGS_BASE) =>
  (root.root.children ?? []).flatMap((c) =>
    ((u, m) => (m ? [{ name: m[1], url: new URL(u!, base).href }] : []))(
      c.content?.uri,
      c.content?.uri && /(?:^|\/)([\w-]+)\/tileset\.json$/.exec(c.content.uri),
    ),
  );
export const datasetOf = (name: string, url: string, tileset: TilesetJson): Dataset | null =>
  ((r, level) =>
    r && r.length >= 4 && level !== undefined
      ? { base: url.replace(/tileset\.json$/, ''), name, region: [r[0], r[1], r[2], r[3]], level }
      : null)(tileset.root.boundingVolume?.region, LEAF_LEVEL[name]);
export const cellAt = (ds: Dataset, lng: number, lat: number): [x: number, y: number] | null =>
  (({ w, s, dx, dy, cells }) =>
    ((x, y) => (x >= 0 && x < cells && y >= 0 && y < cells ? [x, y] : null))(
      Math.floor((lng - w) / dx),
      Math.floor((lat - s) / dy),
    ))(gridOf(ds));
export function cell(ds: Dataset, x: number, y: number): Cell {
  const { w, s, dx, dy } = gridOf(ds),
    west = w + x * dx,
    east = west + dx,
    south = s + y * dy,
    north = south + dy;
  const center: LngLat = [(west + east) / 2, (south + north) / 2],
    size = Math.max(dx * DEG_M * Math.cos(center[1] * RAD), dy * DEG_M);
  return {
    url: `${ds.base}${ds.level}/${x}/${y}.b3dm`,
    key: `${ds.name}/${x}/${y}`,
    dataset: ds.name,
    level: ds.level,
    x,
    y,
    west,
    south,
    east,
    north,
    center,
    size,
  };
}
export const boxDistance = (b: { west: number; south: number; east: number; north: number }, at: LngLat) =>
  Math.hypot(
    Math.max(b.west - at[0], 0, at[0] - b.east) * DEG_M * Math.cos(at[1] * RAD),
    Math.max(b.south - at[1], 0, at[1] - b.north) * DEG_M,
  );
export function cellsAround(datasets: Dataset[], at: LngLat, radius: number): Cell[] {
  const out: Cell[] = [],
    kx = DEG_M * Math.cos(at[1] * RAD);
  for (const ds of datasets) {
    const { w, s, dx, dy, cells } = gridOf(ds);
    const x0 = Math.max(0, Math.floor((at[0] - radius / kx - w) / dx)),
      x1 = Math.min(cells - 1, Math.floor((at[0] + radius / kx - w) / dx));
    const y0 = Math.max(0, Math.floor((at[1] - radius / DEG_M - s) / dy)),
      y1 = Math.min(cells - 1, Math.floor((at[1] + radius / DEG_M - s) / dy));
    for (let x = x0; x <= x1; x++)
      for (let y = y0; y <= y1; y++) ((c) => boxDistance(c, at) <= radius && out.push(c))(cell(ds, x, y));
  }
  return out;
}
export function cellsUnder(datasets: Dataset[], holder: Cell, middles: readonly ArrayLike<number>[]): Set<string> {
  const out = new Set<string>();
  for (const ds of datasets)
    if (ds.level > holder.level && ds.name !== holder.dataset)
      for (const m of middles)
        for (let i = 0; i + 1 < m.length; i += 2)
          ((at) => at && out.add(`${ds.name}/${at[0]}/${at[1]}`))(
            cellAt(ds, ...mercatorLngLat(holder.center, m[i], m[i + 1])),
          );
  return out;
}
export class EmptyCells {
  private urls = new Set<string>();
  readonly max: number;
  constructor(max = 10000) {
    this.max = max;
  }
  get size() {
    return this.urls.size;
  }
  has(url: string) {
    return this.urls.has(url);
  }
  add(url: string): boolean {
    return this.urls.has(url)
      ? false
      : (this.urls.add(url), this.urls.size > this.max && this.urls.delete(this.urls.values().next().value!), true);
  }
  load(urls: readonly string[], datasets: readonly Dataset[]) {
    for (const u of urls) if (datasets.some((d) => u.startsWith(d.base))) this.add(u);
  }
  list(): string[] {
    return [...this.urls];
  }
}
export const behindEye = (
  x0: number,
  y0: number,
  x1: number,
  y1: number,
  z: number,
  eye: readonly [number, number, number],
  look: readonly [number, number, number],
): boolean =>
  [0, 1, 2, 3].every(
    (i) =>
      ((i & 1 ? x1 : x0) - eye[0]) * look[0] + ((i & 2 ? y1 : y0) - eye[1]) * look[1] + (z - eye[2]) * look[2] <= 0,
  );
export const pickCells = <T extends { size: number }>(
  cells: T[],
  seen: (c: T) => Seen,
  opts: { focalPx: number; minPx: number; maxCells: number },
): (T & { eyeDist: number })[] =>
  cells
    .flatMap((c) =>
      ((s) =>
        s.onScreen && (c.size * opts.focalPx) / Math.max(1, s.eyeDist) >= opts.minPx
          ? [{ ...c, eyeDist: s.eyeDist, rank: s.rank ?? s.eyeDist }]
          : [])(seen(c)),
    )
    .sort((a, b) => a.rank - b.rank)
    .slice(0, opts.maxCells);
const parseJson = (bytes: Uint8Array) => JSON.parse(utf8.decode(bytes).replace(/[\0 ]+$/, '')) as unknown;
export function parseB3dm(buffer: ArrayBuffer): B3dm {
  const v = new DataView(buffer),
    bytes = new Uint8Array(buffer);
  if (buffer.byteLength < 28 || utf8.decode(bytes.subarray(0, 4)) !== 'b3dm') throw new Error('not a b3dm');
  const [ftJson, ftBin, btJson, btBin] = [12, 16, 20, 24].map((o) => v.getUint32(o, true)),
    atBt = 28 + ftJson + ftBin,
    atGlb = atBt + btJson + btBin;
  const ft = (ftJson ? parseJson(bytes.subarray(28, 28 + ftJson)) : {}) as {
    BATCH_LENGTH?: number;
    RTC_CENTER?: number[];
  };
  const batch = (btJson ? parseJson(bytes.subarray(atBt, atBt + btJson)) : {}) as Record<string, unknown[]>,
    glb = new DataView(buffer, atGlb);
  if (glb.getUint32(0, true) !== 0x46546c67) throw new Error('no glTF binary in the b3dm');
  const jsonLen = glb.getUint32(12, true),
    binAt = atGlb + 20 + jsonLen,
    gltf = parseJson(bytes.subarray(atGlb + 20, binAt)) as Gltf,
    rtc = ft.RTC_CENTER ?? [0, 0, 0];
  const bin =
    binAt + 8 <= buffer.byteLength && glb.getUint32(20 + jsonLen + 4, true) === 0x004e4942
      ? bytes.subarray(binAt + 8, binAt + 8 + glb.getUint32(20 + jsonLen, true))
      : new Uint8Array(0);
  return { rtc: [rtc[0], rtc[1], rtc[2]], batchLength: ft.BATCH_LENGTH ?? 0, batch, gltf, bin };
}
const mul = (a: Mat4, b: Mat4): Mat4 =>
  Float64Array.from({ length: 16 }, (_, k) =>
    ((r, c) => a[r] * b[c] + a[4 + r] * b[c + 1] + a[8 + r] * b[c + 2] + a[12 + r] * b[c + 3])(k & 3, k & 12),
  );
export function nodeMatrix(node: NonNullable<Gltf['nodes']>[number]): Mat4 {
  if (node.matrix?.length === 16) return new Float64Array(node.matrix);
  const [tx, ty, tz] = node.translation ?? [0, 0, 0],
    [x, y, z, w] = node.rotation ?? [0, 0, 0, 1],
    [sx, sy, sz] = node.scale ?? [1, 1, 1];
  return new Float64Array([
    (1 - 2 * (y * y + z * z)) * sx,
    2 * (x * y + z * w) * sx,
    2 * (x * z - y * w) * sx,
    0,
    2 * (x * y - z * w) * sy,
    (1 - 2 * (x * x + z * z)) * sy,
    2 * (y * z + x * w) * sy,
    0,
    2 * (x * z + y * w) * sz,
    2 * (y * z - x * w) * sz,
    (1 - 2 * (x * x + y * y)) * sz,
    0,
    tx,
    ty,
    tz,
    1,
  ]);
}
export function dracoPrimitives(tile: B3dm): DracoPrimitive[] {
  const { gltf, bin } = tile,
    out: DracoPrimitive[] = [],
    nodes = gltf.nodes ?? [];
  const visit = (i: number, parent?: Mat4) => {
    const node = nodes[i],
      m = node ? (parent ? mul(parent, nodeMatrix(node)) : nodeMatrix(node)) : null;
    if (!m) return;
    for (const prim of node.mesh !== undefined ? (gltf.meshes?.[node.mesh]?.primitives ?? []) : [])
      ((draco) => {
        const view =
          draco && (prim.mode ?? 4) === 4 && draco.attributes.POSITION !== undefined
            ? gltf.bufferViews?.[draco.bufferView]
            : null;
        if (view)
          out.push({
            data: bin.subarray(view.byteOffset ?? 0, (view.byteOffset ?? 0) + view.byteLength),
            position: draco!.attributes.POSITION,
            batchId: draco!.attributes._BATCHID,
            matrix: m,
          });
      })(prim.extensions?.KHR_draco_mesh_compression);
    for (const c of node.children ?? []) visit(c, m);
  };
  for (const r of gltf.scenes?.[gltf.scene ?? 0]?.nodes ??
    nodes.map((_, i) => i).filter((i) => !nodes.some((n) => n.children?.includes(i))))
    visit(r);
  return out;
}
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
export function enuFrame(origin: LngLat): (x: number, y: number, z: number, out: Float64Array, at: number) => void {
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
export const mercatorMetres = (
  origin: LngLat,
  p: LngLat,
  m = EQUATOR_M * Math.cos(origin[1] * RAD),
): [number, number] => [(mercX(p[0]) - mercX(origin[0])) * m, -(mercY(p[1]) - mercY(origin[1])) * m];
export const mercatorLngLat = (
  origin: LngLat,
  x: number,
  y: number,
  m = EQUATOR_M * Math.cos(origin[1] * RAD),
): LngLat => [
  (mercX(origin[0]) + x / m) * 360 - 180,
  Math.atan(Math.sinh(Math.PI * (1 - 2 * (mercY(origin[1]) - y / m)))) / RAD,
];
export const buildingKey = (gmlId: unknown): number =>
  ((m) => (m ? parseInt(m[1] + m[2], 16) : 0))(
    typeof gmlId === 'string' ? /^(?:ID_)?\{?([0-9A-Fa-f]{8})-([0-9A-Fa-f]{4})/.exec(gmlId) : null,
  );
const cornerKey = (x: number, y: number, z: number) =>
  Math.abs(x) < 4096 && Math.abs(y) < 4096 ? ((x + 4096) * 8192 + (y + 4096)) * 65536 + (z + 32768) : -1;
export function tileMesh(tile: B3dm, prims: DracoPrimitive[], decoded: DecodedMesh[], origin: LngLat): BuildingTile {
  const enu = enuFrame(origin),
    count = decoded.reduce((n, d) => n + d.positions.length / 3, 0);
  const xyz = new Float64Array(count * 3),
    batchOf = new Int32Array(count),
    buildings = new Map<number, Building>(),
    [rx, ry, rz] = tile.rtc;
  let base = 0;
  prims.forEach((prim, k) => {
    const { positions, indices, batchIds } = decoded[k],
      m = prim.matrix,
      n = positions.length / 3;
    for (let i = 0; i < n; i++) {
      const x = positions[i * 3],
        y = positions[i * 3 + 1],
        z = positions[i * 3 + 2],
        vi = base + i,
        at = vi * 3;
      enu(
        m[0] * x + m[4] * y + m[8] * z + m[12] + rx,
        -(m[2] * x + m[6] * y + m[10] * z + m[14]) + ry,
        m[1] * x + m[5] * y + m[9] * z + m[13] + rz,
        xyz,
        at,
      );
      xyz[at + 2] += (xyz[at] * xyz[at] + xyz[at + 1] * xyz[at + 1]) / (2 * A);
      const id = (batchOf[vi] = batchIds ? Math.round(batchIds[i]) : 0);
      const b =
        buildings.get(id) ??
        buildings
          .set(id, {
            ids: [],
            tris: [],
            lo: [Infinity, Infinity, Infinity],
            hi: [-Infinity, -Infinity, -Infinity],
            sx: 0,
            sy: 0,
          })
          .get(id)!;
      b.ids.push(vi);
      [b.sx, b.sy] = [b.sx + xyz[at], b.sy + xyz[at + 1]];
      for (let c = 0; c < 3; c++) [b.lo[c], b.hi[c]] = [Math.min(b.lo[c], xyz[at + c]), Math.max(b.hi[c], xyz[at + c])];
    }
    for (let i = 0; i < indices.length; i += 3)
      buildings
        .get(batchOf[indices[i] + base])!
        .tris.push(indices[i] + base, indices[i + 1] + base, indices[i + 2] + base);
    base += n;
  });
  const footOf = feet(tile.batch, buildings),
    order = [...buildings.keys()].sort((a, b) => a - b),
    parts: BuildingPart[] = [];
  const fresh = () => ({
    pos: [] as number[],
    idx: [] as number[],
    centers: [] as number[],
    lowest: [] as number[],
    heights: [] as number[],
    keys: [] as number[],
    weld: new Map<number, number>(),
  });
  let top = 0,
    cur = fresh();
  const flush = () => (
    cur.idx.length &&
      parts.push({
        positions: new Int16Array(cur.pos),
        indices: new Uint16Array(cur.idx),
        centers: new Float32Array(cur.centers),
        lowest: new Float32Array(cur.lowest),
        heights: new Float32Array(cur.heights),
        keys: new Float64Array(cur.keys),
      }),
    (cur = fresh())
  );
  const q = (v: number) => clamp(Math.round(v * 10), -32767, 32767);
  for (const id of order) {
    const b = buildings.get(id)!;
    if (!b.tris.length || b.ids.length >= 65536) continue;
    if (cur.centers.length / 2 >= PART_BUILDINGS || cur.pos.length / 4 + b.ids.length >= 65536) flush();
    const index = cur.centers.length / 2,
      foot = footOf(id),
      h = Math.max(0, b.hi[2] - foot);
    const feetOf =
      NOT_ON_GROUND.has(tile.batch.OBJEKTART?.[id] as string) || foot < b.lo[2] - 0.01
        ? null
        : wallFeet(b.tris, xyz, foot, q);
    cur.centers.push((b.lo[0] + b.hi[0]) / 2, (b.lo[1] + b.hi[1]) / 2);
    cur.lowest.push(...footPoints(xyz, b));
    cur.heights.push(h);
    cur.keys.push(buildingKey(tile.batch['gml:id']?.[id]));
    top = Math.max(top, h);
    const corner = (i: number) => {
      const x = q(xyz[i * 3]),
        y = q(xyz[i * 3 + 1]),
        z = q(xyz[i * 3 + 2] - foot),
        ck = cornerKey(x, y, z);
      const w = index + (z <= FOOT_ABOVE * 10 || feetOf?.has(ck) ? FOOT : 0),
        key = ck >= 0 ? ck * 2048 + w : -1 - i;
      return cur.weld.get(key) ?? ((at) => (cur.weld.set(key, at), cur.pos.push(x, y, z, w), at))(cur.pos.length / 4);
    };
    const seen = new Set<number>();
    for (let t = 0; t < b.tris.length; t += 3) {
      const a = corner(b.tris[t]),
        c = corner(b.tris[t + 1]),
        d = corner(b.tris[t + 2]);
      if (a === c || c === d || a === d) continue;
      const [l, m, n] = [a, c, d].sort((u, v) => u - v),
        key = (l * 65536 + m) * 65536 + n;
      if (!seen.has(key)) seen.add(key) && cur.idx.push(a, c, d);
    }
  }
  flush();
  return { parts, buildings: order.length, triangles: parts.reduce((n, p) => n + p.indices.length / 3, 0), top };
}
function wallFeet(list: number[], xyz: Float64Array, foot: number, q: (v: number) => number): Set<number> {
  const zRange = new Map<number, [number, number]>(),
    flat: { corners: [number, number][]; a: number; b: number; c: number }[] = [];
  const across: [number, number, number, number, number, number, number][] = [];
  for (let t = 0; t < list.length; t += 3) {
    const a = list[t] * 3,
      b = list[t + 1] * 3,
      c = list[t + 2] * 3;
    const ux = xyz[b] - xyz[a],
      uy = xyz[b + 1] - xyz[a + 1],
      uz = xyz[b + 2] - xyz[a + 2],
      vx = xyz[c] - xyz[a],
      vy = xyz[c + 1] - xyz[a + 1],
      vz = xyz[c + 2] - xyz[a + 2];
    const nz = ux * vy - uy * vx,
      l = Math.hypot(uy * vz - uz * vy, uz * vx - ux * vz, nz);
    if (l < 1e-9) continue;
    const corners: [number, number][] = [];
    for (const i of [a, b, c]) {
      const z = q(xyz[i + 2] - foot),
        at = cornerKey(q(xyz[i]), q(xyz[i + 1]), 0);
      if (at < 0) continue;
      corners.push([at, z]);
      const r = zRange.get(at) ?? zRange.set(at, [z, z]).get(at)!;
      [r[0], r[1]] = [Math.min(r[0], z), Math.max(r[1], z)];
    }
    if (Math.abs(nz) / l >= UPRIGHT) flat.push({ corners, a, b, c });
    if (Math.abs(nz) / l > 0.01)
      across.push([
        a,
        b,
        c,
        Math.min(xyz[a], xyz[b], xyz[c]),
        Math.max(xyz[a], xyz[b], xyz[c]),
        Math.min(xyz[a + 1], xyz[b + 1], xyz[c + 1]),
        Math.max(xyz[a + 1], xyz[b + 1], xyz[c + 1]),
      ]);
  }
  const covered = (a: number, b: number, c: number) =>
    (([px, py, pz]) =>
      across.some(([i, j, k, x0, x1, y0, y1]) => {
        const d =
          px < x0 || px > x1 || py < y0 || py > y1
            ? 0
            : (xyz[j + 1] - xyz[k + 1]) * (xyz[i] - xyz[k]) + (xyz[k] - xyz[j]) * (xyz[i + 1] - xyz[k + 1]);
        if (Math.abs(d) < 1e-12) return false;
        const l1 = ((xyz[j + 1] - xyz[k + 1]) * (px - xyz[k]) + (xyz[k] - xyz[j]) * (py - xyz[k + 1])) / d;
        const l2 = ((xyz[k + 1] - xyz[i + 1]) * (px - xyz[k]) + (xyz[i] - xyz[k]) * (py - xyz[k + 1])) / d;
        return (
          l1 >= 0 &&
          l2 >= 0 &&
          l1 + l2 <= 1 &&
          l1 * xyz[i + 2] + l2 * xyz[j + 2] + (1 - l1 - l2) * xyz[k + 2] > pz + 0.05
        );
      }))([0, 1, 2].map((o) => 0.3141 * xyz[a + o] + 0.3359 * xyz[b + o] + 0.35 * xyz[c + o]));
  const isFoot = ([at, z]: [number, number], r = zRange.get(at)!) => r[0] === z && r[1] - z >= WALL_OVER * 10,
    out = new Set<number>(),
    roofed = new Set<number>();
  for (const { corners, a, b, c } of flat)
    if (!(corners.length === 3 && corners.every((k) => isFoot(k)) && covered(a, b, c)))
      for (const [at, z] of corners) roofed.add(at + z);
  for (const [at, [z, hi]] of zRange) if (hi - z >= WALL_OVER * 10 && !roofed.has(at + z)) out.add(at + z);
  return out;
}
function footPoints(xyz: Float64Array, b: Building): number[] {
  const best = WAYS.map(() => -1),
    far = WAYS.map(() => -Infinity),
    out: number[] = [],
    seen = new Set<string>();
  for (const i of b.ids)
    if (xyz[i * 3 + 2] <= b.lo[2] + FOOT_ABOVE)
      WAYS.forEach(([dx, dy], k) =>
        ((d) => {
          if (d > far[k]) [far[k], best[k]] = [d, i];
        })(xyz[i * 3] * dx + xyz[i * 3 + 1] * dy),
      );
  for (const i of best)
    ((x, y, k) => (out.push(...(seen.has(k) ? [out[0], out[1]] : [x, y])), seen.add(k)))(
      xyz[i * 3],
      xyz[i * 3 + 1],
      `${xyz[i * 3]},${xyz[i * 3 + 1]}`,
    );
  return out;
}
export function footGround(lowest: ArrayLike<number>, b: number, ground: (x: number, y: number) => number): number {
  const at = b * FOOT_POINTS * 2,
    x0 = lowest[at],
    y0 = lowest[at + 1];
  let low = ground(x0, y0);
  for (let k = 2; k < FOOT_POINTS * 2; k += 2)
    if (lowest[at + k] !== x0 || lowest[at + k + 1] !== y0)
      low = Math.min(low, ground(lowest[at + k], lowest[at + k + 1]));
  return low;
}
function feet(batch: Record<string, unknown[]>, buildings: Map<number, Building>): (id: number) => number {
  const attr = (name: string, id: number, v = Number(batch[name]?.[id] ?? NaN)) =>
    Number.isFinite(v) && v > 0 ? v : null;
  const grounds = [...buildings].flatMap(([id, b]) =>
    ((g) => (g !== null ? [{ x: b.sx / b.ids.length, y: b.sy / b.ids.length, g }] : []))(attr('GELAENDEPUNKT', id)),
  );
  return (id) => {
    const b = buildings.get(id)!,
      top = attr('DACH_MAX', id),
      bx = b.sx / b.ids.length,
      by = b.sy / b.ids.length;
    const g =
      attr('GELAENDEPUNKT', id) ??
      grounds.reduce<{ d: number; g: number | null }>(
        (m, o) => ((d) => (d < m.d ? { d, g: o.g } : m))(Math.hypot(o.x - bx, o.y - by)),
        { d: Infinity, g: null },
      ).g;
    return ((cl) => (cl > FOOT_ABOVE ? b.lo[2] - Math.min(cl, 40) : b.lo[2]))(
      top !== null && g !== null ? top - (b.hi[2] - b.lo[2]) - g : 0,
    );
  };
}
export const tileBytes = (t: BuildingTile) =>
  t.parts.reduce((n, p) => n + p.positions.byteLength + p.indices.byteLength, 0);
