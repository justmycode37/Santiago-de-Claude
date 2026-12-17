// Pure swissBUILDINGS3D 3D Tiles addressing, b3dm/glTF parsing, ECEF->ENU projection, and mesh welding.
import { EQUATOR_M, mercX, mercY, type LngLat } from './geo.ts';

export const BUILDINGS_BASE = 'https://3d.geo.admin.ch/ch.swisstopo.swissbuildings3d.3d/v1/';
export const LEAF_LEVEL: Record<string, number> = { sb3_0: 11, sb2_0: 9 };
export const PART_BUILDINGS = 960, FOOT = 1024, FOOT_POINTS = 8;

const RAD = Math.PI / 180, A = 6378137, DEG_M = A * RAD, F = 1 / 298.257223563, E2 = F * (2 - F);
const FOOT_ABOVE = 0.3, UPRIGHT = 0.2, WALL_OVER = 2.5;
const NOT_ON_GROUND = new Set(['Offenes Gebaeude', 'Flugdach', 'Verbindungsbrücke', 'Verbindungsbruecke', 'Bruecke gedeckt', 'Brücke gedeckt']);
const WAYS = [[1, 0], [1, 1], [0, 1], [-1, 1], [-1, 0], [-1, -1], [0, -1], [1, -1]];

export interface Dataset { base: string; name: string; region: [w: number, s: number, e: number, n: number]; level: number }
interface TilesetJson { root: { boundingVolume?: { region?: number[]; box?: number[] }; children?: { content?: { uri?: string } }[]; content?: { uri?: string } } }
export interface Cell {
  url: string; key: string; dataset: string; level: number; x: number; y: number;
  west: number; south: number; east: number; north: number; center: LngLat; size: number;
}
export interface Seen { onScreen: boolean; eyeDist: number; rank?: number }
export interface Gltf {
  nodes?: { mesh?: number; children?: number[]; matrix?: number[]; translation?: number[]; rotation?: number[]; scale?: number[] }[];
  meshes?: { primitives: { mode?: number; extensions?: { KHR_draco_mesh_compression?: { bufferView: number; attributes: Record<string, number> } } }[] }[];
  bufferViews?: { byteOffset?: number; byteLength: number }[];
  scenes?: { nodes: number[] }[];
  scene?: number;
}
export interface B3dm { rtc: [number, number, number]; batchLength: number; batch: Record<string, unknown[]>; gltf: Gltf; bin: Uint8Array }
export type Mat4 = Float64Array;
export interface DracoPrimitive { data: Uint8Array; position: number; batchId: number | undefined; matrix: Mat4 }
export interface DecodedMesh { positions: Float32Array; indices: Uint32Array; batchIds: Float32Array | null }
export interface BuildingPart { positions: Int16Array; indices: Uint16Array; centers: Float32Array; lowest: Float32Array; heights: Float32Array; keys: Float64Array }
export interface BuildingTile { parts: BuildingPart[]; buildings: number; triangles: number; top: number }
interface Building { ids: number[]; minH: number; maxH: number; x: number; y: number }

export function datasetTilesets(root: TilesetJson, base = BUILDINGS_BASE): { name: string; url: string }[] {
  return (root.root.children ?? []).flatMap((c) => {
    const uri = c.content?.uri, m = uri && /(?:^|\/)([\w-]+)\/tileset\.json$/.exec(uri);
    return m ? [{ name: m[1], url: new URL(uri!, base).href }] : [];
  });
}

export function datasetOf(name: string, url: string, tileset: TilesetJson): Dataset | null {
  const r = tileset.root.boundingVolume?.region, level = LEAF_LEVEL[name];
  return r && r.length >= 4 && level !== undefined ? { base: url.replace(/tileset\.json$/, ''), name, region: [r[0], r[1], r[2], r[3]], level } : null;
}

export function cellAt(ds: Dataset, lng: number, lat: number): [x: number, y: number] | null {
  const [w, s, e, n] = ds.region, cells = 2 ** ds.level;
  const fx = (lng * RAD - w) / (e - w), fy = (lat * RAD - s) / (n - s);
  return fx >= 0 && fx < 1 && fy >= 0 && fy < 1 ? [Math.floor(fx * cells), Math.floor(fy * cells)] : null;
}

export function cell(ds: Dataset, x: number, y: number): Cell {
  const [w, s, e, n] = ds.region, cells = 2 ** ds.level, dx = (e - w) / cells, dy = (n - s) / cells;
  const west = (w + x * dx) / RAD, east = (w + (x + 1) * dx) / RAD, south = (s + y * dy) / RAD, north = (s + (y + 1) * dy) / RAD;
  const center: LngLat = [(west + east) / 2, (south + north) / 2];
  const size = Math.max((east - west) * DEG_M * Math.cos(center[1] * RAD), (north - south) * DEG_M);
  return { url: `${ds.base}${ds.level}/${x}/${y}.b3dm`, key: `${ds.name}/${x}/${y}`, dataset: ds.name, level: ds.level, x, y, west, south, east, north, center, size };
}

export function boxDistance(box: { west: number; south: number; east: number; north: number }, at: LngLat): number {
  return Math.hypot(Math.max(box.west - at[0], 0, at[0] - box.east) * DEG_M * Math.cos(at[1] * RAD), Math.max(box.south - at[1], 0, at[1] - box.north) * DEG_M);
}

export function cellsAround(datasets: Dataset[], at: LngLat, radius: number): Cell[] {
  const out: Cell[] = [], kx = DEG_M * Math.cos(at[1] * RAD);
  for (const ds of datasets) {
    const [w, s, e, n] = ds.region, cells = 2 ** ds.level;
    const dxDeg = (e - w) / cells / RAD, dyDeg = (n - s) / cells / RAD;
    const x0 = Math.max(0, Math.floor((at[0] - radius / kx - w / RAD) / dxDeg)), x1 = Math.min(cells - 1, Math.floor((at[0] + radius / kx - w / RAD) / dxDeg));
    const y0 = Math.max(0, Math.floor((at[1] - radius / DEG_M - s / RAD) / dyDeg)), y1 = Math.min(cells - 1, Math.floor((at[1] + radius / DEG_M - s / RAD) / dyDeg));
    for (let x = x0; x <= x1; x++) {
      for (let y = y0; y <= y1; y++) {
        const c = cell(ds, x, y);
        if (boxDistance(c, at) <= radius) out.push(c);
      }
    }
  }
  return out;
}

export function cellsUnder(datasets: Dataset[], holder: Cell, middles: readonly ArrayLike<number>[]): Set<string> {
  const out = new Set<string>();
  for (const ds of datasets) {
    if (ds.level <= holder.level || ds.name === holder.dataset) continue;
    for (const m of middles) {
      for (let i = 0; i + 1 < m.length; i += 2) {
        const at = cellAt(ds, ...mercatorLngLat(holder.center, m[i], m[i + 1]));
        if (at) out.add(`${ds.name}/${at[0]}/${at[1]}`);
      }
    }
  }
  return out;
}

export class EmptyCells {
  private urls = new Set<string>();
  readonly max: number;
  constructor(max = 10000) { this.max = max; }
  get size() { return this.urls.size; }
  has(url: string) { return this.urls.has(url); }
  add(url: string): boolean {
    if (this.urls.has(url)) return false;
    this.urls.add(url);
    if (this.urls.size > this.max) this.urls.delete(this.urls.values().next().value!);
    return true;
  }
  load(urls: readonly string[], datasets: readonly Dataset[]) {
    for (const u of urls) if (datasets.some((d) => u.startsWith(d.base))) this.add(u);
  }
  list(): string[] { return [...this.urls]; }
}

export function behindEye(x0: number, y0: number, x1: number, y1: number, z: number, eye: readonly [number, number, number], look: readonly [number, number, number]): boolean {
  for (let i = 0; i < 4; i++) {
    if (((i & 1 ? x1 : x0) - eye[0]) * look[0] + ((i & 2 ? y1 : y0) - eye[1]) * look[1] + (z - eye[2]) * look[2] > 0) return false;
  }
  return true;
}

export function pickCells<T extends { size: number }>(cells: T[], seen: (c: T) => Seen, opts: { focalPx: number; minPx: number; maxCells: number }): (T & { eyeDist: number })[] {
  const out: (T & { eyeDist: number; rank: number })[] = [];
  for (const c of cells) {
    const s = seen(c);
    if (!s.onScreen || (c.size * opts.focalPx) / Math.max(1, s.eyeDist) < opts.minPx) continue;
    out.push({ ...c, eyeDist: s.eyeDist, rank: s.rank ?? s.eyeDist });
  }
  return out.sort((a, b) => a.rank - b.rank).slice(0, opts.maxCells);
}

const utf8 = new TextDecoder();
const parseJson = (bytes: Uint8Array) => JSON.parse(utf8.decode(bytes).replace(/[\0 ]+$/, '')) as unknown;

export function parseB3dm(buffer: ArrayBuffer): B3dm {
  const v = new DataView(buffer), bytes = new Uint8Array(buffer);
  if (buffer.byteLength < 28 || utf8.decode(bytes.subarray(0, 4)) !== 'b3dm') throw new Error('not a b3dm');
  const [ftJson, ftBin, btJson, btBin] = [12, 16, 20, 24].map((o) => v.getUint32(o, true));
  const atBt = 28 + ftJson + ftBin, atGlb = atBt + btJson + btBin;
  const ft = (ftJson ? parseJson(bytes.subarray(28, 28 + ftJson)) : {}) as { BATCH_LENGTH?: number; RTC_CENTER?: number[] };
  const batch = (btJson ? parseJson(bytes.subarray(atBt, atBt + btJson)) : {}) as Record<string, unknown[]>;
  const glb = new DataView(buffer, atGlb);
  if (glb.getUint32(0, true) !== 0x46546c67) throw new Error('no glTF binary in the b3dm');
  const jsonLen = glb.getUint32(12, true), binAt = atGlb + 20 + jsonLen;
  const gltf = parseJson(bytes.subarray(atGlb + 20, binAt)) as Gltf;
  const bin = binAt + 8 <= buffer.byteLength && glb.getUint32(20 + jsonLen + 4, true) === 0x004e4942
    ? bytes.subarray(binAt + 8, binAt + 8 + glb.getUint32(20 + jsonLen, true)) : new Uint8Array(0);
  const rtc = ft.RTC_CENTER ?? [0, 0, 0];
  return { rtc: [rtc[0], rtc[1], rtc[2]], batchLength: ft.BATCH_LENGTH ?? 0, batch, gltf, bin };
}

function mul(a: Mat4, b: Mat4): Mat4 {
  const o = new Float64Array(16);
  for (let c = 0; c < 4; c++) {
    for (let r = 0; r < 4; r++) o[c * 4 + r] = a[r] * b[c * 4] + a[4 + r] * b[c * 4 + 1] + a[8 + r] * b[c * 4 + 2] + a[12 + r] * b[c * 4 + 3];
  }
  return o;
}

export function nodeMatrix(node: NonNullable<Gltf['nodes']>[number]): Mat4 {
  if (node.matrix?.length === 16) return new Float64Array(node.matrix);
  const [tx, ty, tz] = node.translation ?? [0, 0, 0], [x, y, z, w] = node.rotation ?? [0, 0, 0, 1], [sx, sy, sz] = node.scale ?? [1, 1, 1];
  return new Float64Array([
    (1 - 2 * (y * y + z * z)) * sx, 2 * (x * y + z * w) * sx, 2 * (x * z - y * w) * sx, 0,
    2 * (x * y - z * w) * sy, (1 - 2 * (x * x + z * z)) * sy, 2 * (y * z + x * w) * sy, 0,
    2 * (x * z + y * w) * sz, 2 * (y * z - x * w) * sz, (1 - 2 * (x * x + y * y)) * sz, 0,
    tx, ty, tz, 1,
  ]);
}

export function dracoPrimitives(tile: B3dm): DracoPrimitive[] {
  const { gltf, bin } = tile, out: DracoPrimitive[] = [], nodes = gltf.nodes ?? [];
  const visit = (i: number, parent: Mat4) => {
    const node = nodes[i];
    if (!node) return;
    const m = mul(parent, nodeMatrix(node));
    for (const prim of node.mesh !== undefined ? gltf.meshes?.[node.mesh]?.primitives ?? [] : []) {
      const draco = prim.extensions?.KHR_draco_mesh_compression;
      const view = draco && (prim.mode ?? 4) === 4 && draco.attributes.POSITION !== undefined ? gltf.bufferViews?.[draco.bufferView] : null;
      if (!view) continue;
      const from = view.byteOffset ?? 0;
      out.push({ data: bin.subarray(from, from + view.byteLength), position: draco!.attributes.POSITION, batchId: draco!.attributes._BATCHID, matrix: m });
    }
    for (const c of node.children ?? []) visit(c, m);
  };
  const scene = gltf.scenes?.[gltf.scene ?? 0];
  const roots = scene ? scene.nodes : nodes.map((_, i) => i).filter((i) => !nodes.some((n) => n.children?.includes(i)));
  const id = new Float64Array([1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1]);
  for (const r of roots) visit(r, id);
  return out;
}

export function toEcef(lng: number, lat: number, h = 0): [number, number, number] {
  const l = lng * RAD, p = lat * RAD, n = A / Math.sqrt(1 - E2 * Math.sin(p) ** 2);
  return [(n + h) * Math.cos(p) * Math.cos(l), (n + h) * Math.cos(p) * Math.sin(l), (n * (1 - E2) + h) * Math.sin(p)];
}

export function enuFrame(origin: LngLat): (x: number, y: number, z: number, out: Float64Array, at: number) => void {
  const l = origin[0] * RAD, p = origin[1] * RAD, [ox, oy, oz] = toEcef(origin[0], origin[1], 0);
  const sl = Math.sin(l), cl = Math.cos(l), sp = Math.sin(p), cp = Math.cos(p);
  const w = 1 - E2 * sp * sp, kx = Math.sqrt(w), ky = (w * Math.sqrt(w)) / (1 - E2);
  return (x, y, z, out, at) => {
    const dx = x - ox, dy = y - oy, dz = z - oz;
    out[at] = (-sl * dx + cl * dy) * kx;
    out[at + 1] = (-sp * cl * dx - sp * sl * dy + cp * dz) * ky;
    out[at + 2] = cp * cl * dx + cp * sl * dy + sp * dz;
  };
}

export function mercatorMetres(origin: LngLat, p: LngLat): [number, number] {
  const m = EQUATOR_M * Math.cos(origin[1] * RAD);
  return [(mercX(p[0]) - mercX(origin[0])) * m, -(mercY(p[1]) - mercY(origin[1])) * m];
}

export function mercatorLngLat(origin: LngLat, x: number, y: number): LngLat {
  const m = EQUATOR_M * Math.cos(origin[1] * RAD), my = mercY(origin[1]) - y / m;
  return [(mercX(origin[0]) + x / m) * 360 - 180, Math.atan(Math.sinh(Math.PI * (1 - 2 * my))) / RAD];
}

export function buildingKey(gmlId: unknown): number {
  const m = typeof gmlId === 'string' ? /^(?:ID_)?\{?([0-9A-Fa-f]{8})-([0-9A-Fa-f]{4})/.exec(gmlId) : null;
  return m ? parseInt(m[1] + m[2], 16) : 0;
}

const cornerKey = (x: number, y: number, z: number) =>
  Math.abs(x) < 4096 && Math.abs(y) < 4096 ? ((x + 4096) * 8192 + (y + 4096)) * 65536 + (z + 32768) : -1;

export function tileMesh(tile: B3dm, prims: DracoPrimitive[], decoded: DecodedMesh[], origin: LngLat): BuildingTile {
  const enu = enuFrame(origin), count = decoded.reduce((n, d) => n + d.positions.length / 3, 0);
  const xyz = new Float64Array(count * 3), batchOf = new Int32Array(count), tris: number[] = [];
  const [rx, ry, rz] = tile.rtc;
  let base = 0;
  prims.forEach((prim, k) => {
    const { positions, indices, batchIds } = decoded[k], m = prim.matrix, n = positions.length / 3;
    for (let i = 0; i < n; i++) {
      const x = positions[i * 3], y = positions[i * 3 + 1], z = positions[i * 3 + 2], at = (base + i) * 3;
      const gx = m[0] * x + m[4] * y + m[8] * z + m[12], gy = m[1] * x + m[5] * y + m[9] * z + m[13], gz = m[2] * x + m[6] * y + m[10] * z + m[14];
      enu(gx + rx, -gz + ry, gy + rz, xyz, at);
      xyz[at + 2] += (xyz[at] * xyz[at] + xyz[at + 1] * xyz[at + 1]) / (2 * A);
      batchOf[base + i] = batchIds ? Math.round(batchIds[i]) : 0;
    }
    for (let i = 0; i < indices.length; i++) tris.push(indices[i] + base);
    base += n;
  });
  const buildings = new Map<number, Building>(), triOf = new Map<number, number[]>();
  for (let i = 0; i < count; i++) {
    let b = buildings.get(batchOf[i]);
    if (!b) buildings.set(batchOf[i], b = { ids: [], minH: Infinity, maxH: -Infinity, x: 0, y: 0 });
    b.ids.push(i);
    b.x += xyz[i * 3]; b.y += xyz[i * 3 + 1];
    b.minH = Math.min(b.minH, xyz[i * 3 + 2]); b.maxH = Math.max(b.maxH, xyz[i * 3 + 2]);
  }
  for (let t = 0; t < tris.length; t += 3) {
    const id = batchOf[tris[t]], list = triOf.get(id);
    if (list) list.push(tris[t], tris[t + 1], tris[t + 2]); else triOf.set(id, [tris[t], tris[t + 1], tris[t + 2]]);
  }
  const footOf = feet(tile.batch, buildings), order = [...buildings.keys()].sort((a, b) => a - b);
  const parts: BuildingPart[] = [];
  let triangles = 0, top = 0;
  let pos: number[] = [], idx: number[] = [], centers: number[] = [], lowest: number[] = [], heights: number[] = [], keys: number[] = [];
  let weld = new Map<number, number>();
  const flush = () => {
    if (idx.length) {
      parts.push({ positions: new Int16Array(pos), indices: new Uint16Array(idx), centers: new Float32Array(centers), lowest: new Float32Array(lowest), heights: new Float32Array(heights), keys: new Float64Array(keys) });
    }
    pos = []; idx = []; centers = []; lowest = []; heights = []; keys = []; weld = new Map();
  };
  const q = (v: number) => Math.max(-32767, Math.min(32767, Math.round(v * 10)));
  for (const id of order) {
    const b = buildings.get(id)!, list = triOf.get(id);
    if (!list?.length || b.ids.length >= 65536) continue;
    if (centers.length / 2 >= PART_BUILDINGS || pos.length / 4 + b.ids.length >= 65536) flush();
    const index = centers.length / 2, foot = footOf(id);
    let x0 = Infinity, y0 = Infinity, x1 = -Infinity, y1 = -Infinity, h = 0;
    for (const i of b.ids) {
      x0 = Math.min(x0, xyz[i * 3]); x1 = Math.max(x1, xyz[i * 3]);
      y0 = Math.min(y0, xyz[i * 3 + 1]); y1 = Math.max(y1, xyz[i * 3 + 1]);
      h = Math.max(h, xyz[i * 3 + 2] - foot);
    }
    const feetOf = NOT_ON_GROUND.has(tile.batch.OBJEKTART?.[id] as string) || foot < b.minH - 0.01 ? null : wallFeet(list, xyz, foot, q);
    centers.push((x0 + x1) / 2, (y0 + y1) / 2);
    lowest.push(...footPoints(xyz, b));
    heights.push(h);
    keys.push(buildingKey(tile.batch['gml:id']?.[id]));
    top = Math.max(top, h);
    const corner = (i: number) => {
      const x = q(xyz[i * 3]), y = q(xyz[i * 3 + 1]), z = q(xyz[i * 3 + 2] - foot);
      const ck = cornerKey(x, y, z), w = index + (z <= FOOT_ABOVE * 10 || feetOf?.has(ck) ? FOOT : 0);
      const key = ck >= 0 ? ck * 2048 + w : -1 - i;
      let at = weld.get(key);
      if (at === undefined) { at = pos.length / 4; pos.push(x, y, z, w); weld.set(key, at); }
      return at;
    };
    const seen = new Set<number>();
    for (let t = 0; t < list.length; t += 3) {
      const a = corner(list[t]), c = corner(list[t + 1]), d = corner(list[t + 2]);
      if (a === c || c === d || a === d) continue;
      const [l, m, n] = [a, c, d].sort((u, v) => u - v), key = (l * 65536 + m) * 65536 + n;
      if (seen.has(key)) continue;
      seen.add(key);
      idx.push(a, c, d);
      triangles++;
    }
  }
  flush();
  return { parts, buildings: order.length, triangles, top };
}

function wallFeet(list: number[], xyz: Float64Array, foot: number, q: (v: number) => number): Set<number> {
  const low = new Map<number, number>(), high = new Map<number, number>();
  const flat: { corners: number[]; t: number }[] = [], across: number[] = [];
  const triIdx = (t: number): [number, number, number] => [list[t] * 3, list[t + 1] * 3, list[t + 2] * 3];
  for (let t = 0; t < list.length; t += 3) {
    const [a, b, c] = triIdx(t);
    const ux = xyz[b] - xyz[a], uy = xyz[b + 1] - xyz[a + 1], uz = xyz[b + 2] - xyz[a + 2];
    const vx = xyz[c] - xyz[a], vy = xyz[c + 1] - xyz[a + 1], vz = xyz[c + 2] - xyz[a + 2];
    const nz = ux * vy - uy * vx, l = Math.hypot(uy * vz - uz * vy, uz * vx - ux * vz, nz);
    if (l < 1e-9) continue;
    const corners: number[] = [];
    for (const i of [a, b, c]) {
      const z = q(xyz[i + 2] - foot), at = cornerKey(q(xyz[i]), q(xyz[i + 1]), 0);
      if (at < 0) continue;
      corners.push(at + z);
      low.set(at, Math.min(low.get(at) ?? Infinity, z));
      high.set(at, Math.max(high.get(at) ?? -Infinity, z));
    }
    if (Math.abs(nz) / l >= UPRIGHT) flat.push({ corners, t });
    if (Math.abs(nz) / l > 0.01) across.push(t);
  }
  let box: Float64Array | null = null;
  const covered = (t: number) => {
    const [a, b, c] = triIdx(t);
    const px = 0.3141 * xyz[a] + 0.3359 * xyz[b] + 0.35 * xyz[c];
    const py = 0.3141 * xyz[a + 1] + 0.3359 * xyz[b + 1] + 0.35 * xyz[c + 1];
    const pz = 0.3141 * xyz[a + 2] + 0.3359 * xyz[b + 2] + 0.35 * xyz[c + 2];
    if (!box) {
      box = new Float64Array(across.length * 4);
      across.forEach((u, m) => {
        const [i, j, k] = triIdx(u);
        box!.set([Math.min(xyz[i], xyz[j], xyz[k]), Math.max(xyz[i], xyz[j], xyz[k]), Math.min(xyz[i + 1], xyz[j + 1], xyz[k + 1]), Math.max(xyz[i + 1], xyz[j + 1], xyz[k + 1])], m * 4);
      });
    }
    for (let m = 0; m < across.length; m++) {
      if (px < box[m * 4] || px > box[m * 4 + 1] || py < box[m * 4 + 2] || py > box[m * 4 + 3]) continue;
      const [i, j, k] = triIdx(across[m]);
      const d = (xyz[j + 1] - xyz[k + 1]) * (xyz[i] - xyz[k]) + (xyz[k] - xyz[j]) * (xyz[i + 1] - xyz[k + 1]);
      if (Math.abs(d) < 1e-12) continue;
      const l1 = ((xyz[j + 1] - xyz[k + 1]) * (px - xyz[k]) + (xyz[k] - xyz[j]) * (py - xyz[k + 1])) / d;
      const l2 = ((xyz[k + 1] - xyz[i + 1]) * (px - xyz[k]) + (xyz[i] - xyz[k]) * (py - xyz[k + 1])) / d;
      if (l1 >= 0 && l2 >= 0 && l1 + l2 <= 1 && l1 * xyz[i + 2] + l2 * xyz[j + 2] + (1 - l1 - l2) * xyz[k + 2] > pz + 0.05) return true;
    }
    return false;
  };
  const place = (k: number) => k - (((k % 65536) + 65536) % 65536) + 32768;
  const isFoot = (k: number) => { const at = place(k), z = k - at; return low.get(at) === z && high.get(at)! - z >= WALL_OVER * 10; };
  const out = new Set<number>(), roofed = new Set<number>();
  for (const { corners, t } of flat) {
    if (corners.length === 3 && corners.every(isFoot) && covered(t)) continue;
    for (const k of corners) roofed.add(k);
  }
  for (const [at, z] of low) if (isFoot(at + z) && !roofed.has(at + z)) out.add(at + z);
  return out;
}

function footPoints(xyz: Float64Array, b: Building): number[] {
  const best = WAYS.map(() => -1), far = WAYS.map(() => -Infinity);
  for (const i of b.ids) {
    if (xyz[i * 3 + 2] > b.minH + FOOT_ABOVE) continue;
    const x = xyz[i * 3], y = xyz[i * 3 + 1];
    WAYS.forEach(([dx, dy], k) => { const d = x * dx + y * dy; if (d > far[k]) { far[k] = d; best[k] = i; } });
  }
  const out: number[] = [];
  for (const i of best) {
    const x = xyz[i * 3], y = xyz[i * 3 + 1];
    if (out.some((_, k) => k % 2 === 0 && out[k] === x && out[k + 1] === y)) out.push(out[0], out[1]);
    else out.push(x, y);
  }
  return out;
}

export function footGround(lowest: ArrayLike<number>, b: number, ground: (x: number, y: number) => number): number {
  const at = b * FOOT_POINTS * 2, x0 = lowest[at], y0 = lowest[at + 1];
  let low = ground(x0, y0);
  for (let k = 2; k < FOOT_POINTS * 2; k += 2) {
    const x = lowest[at + k], y = lowest[at + k + 1];
    if (x !== x0 || y !== y0) low = Math.min(low, ground(x, y));
  }
  return low;
}

function feet(batch: Record<string, unknown[]>, buildings: Map<number, Building>): (id: number) => number {
  const attr = (name: string, id: number) => { const v = Number(batch[name]?.[id] ?? NaN); return Number.isFinite(v) && v > 0 ? v : null; };
  const grounds = [...buildings].map(([id, b]) => ({ b, ground: attr('GELAENDEPUNKT', id) })).filter((g) => g.ground !== null);
  return (id) => {
    const b = buildings.get(id)!, top = attr('DACH_MAX', id);
    let ground = attr('GELAENDEPUNKT', id);
    if (ground === null) {
      let best = Infinity;
      for (const g of grounds) {
        const d = Math.hypot(g.b.x / g.b.ids.length - b.x / b.ids.length, g.b.y / g.b.ids.length - b.y / b.ids.length);
        if (d < best) { best = d; ground = g.ground; }
      }
    }
    if (top === null || ground === null) return b.minH;
    const clearance = top - (b.maxH - b.minH) - ground;
    return clearance > FOOT_ABOVE ? b.minH - Math.min(clearance, 40) : b.minH;
  };
}

export const tileBytes = (t: BuildingTile) => t.parts.reduce((n, p) => n + p.positions.byteLength + p.indices.byteLength, 0);
