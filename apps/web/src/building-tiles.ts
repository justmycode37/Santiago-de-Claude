// Pure swissBUILDINGS3D 3D Tiles addressing, b3dm/glTF parsing, ECEF->ENU projection, and mesh welding.
import { sceneBatch } from './rules-door.ts';
import { EQUATOR_M, mercX, mercY, type LngLat } from './geo.ts';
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
  utf8 = new TextDecoder();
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
  const parts: ArrayBufferView[] = [
    new Uint32Array([0, datasets.length]),
    new Float64Array([...at, radius]),
    new Uint32Array([0]),
  ];
  for (const ds of datasets) {
    const { w, s, dx, dy, cells } = gridOf(ds);
    parts.push(new Float64Array([w, s, dx, dy]), new Uint32Array([cells]));
  }
  const result = new Uint32Array(sceneBatch(12, parts));
  return Array.from({ length: result[0] }, (_, i) =>
    cell(datasets[result[i * 3 + 1]], result[i * 3 + 2], result[i * 3 + 3]),
  );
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
export function tileMesh(tile: B3dm, prims: DracoPrimitive[], decoded: DecodedMesh[], origin: LngLat): BuildingTile {
  const input: ArrayBufferView[] = [
    new Uint32Array([1]),
    new Float64Array([...origin, ...tile.rtc]),
    new Uint32Array([prims.length]),
  ];
  prims.forEach(({ matrix }, k) => {
    const { positions, indices, batchIds } = decoded[k];
    input.push(
      matrix,
      new Uint32Array([positions.length / 3, indices.length, batchIds?.length ?? 0]),
      positions,
      indices,
    );
    if (batchIds) input.push(batchIds);
  });
  const { GELAENDEPUNKT, DACH_MAX, OBJEKTART } = tile.batch;
  input.push(
    new TextEncoder().encode(
      JSON.stringify({
        GELAENDEPUNKT,
        DACH_MAX,
        OBJEKTART,
        keys: tile.batch['gml:id']?.map(buildingKey),
      }),
    ),
  );
  const bytes = sceneBatch(6, input),
    view = new DataView(bytes);
  let at = 0;
  const count = () => view.getUint32((at += 4) - 4, true);
  const take = (n: number) => bytes.slice(at, (at += n));
  const buildings = count(),
    length = count(),
    top = view.getFloat64(at, true);
  at += 8;
  let triangles = 0;
  const parts = Array.from({ length }, () => {
    const points = count(),
      corners = count(),
      houses = count();
    triangles += corners / 3;
    return {
      positions: new Int16Array(take(points * 8)),
      indices: new Uint16Array(take(corners * 2)),
      centers: new Float32Array(take(houses * 8)),
      lowest: new Float32Array(take(houses * FOOT_POINTS * 8)),
      heights: new Float32Array(take(houses * 4)),
      keys: new Float64Array(take(houses * 8)),
    };
  });
  return { parts, buildings, triangles, top };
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
export const tileBytes = (t: BuildingTile) =>
  t.parts.reduce((n, p) => n + p.positions.byteLength + p.indices.byteLength, 0);
