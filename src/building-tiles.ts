// ---------- Buildings in 3D: swisstopo's swissBUILDINGS3D 3.0 as 3D Tiles (docs/map-terrain.md) ----------
// Pure, no page: the map's buildings layer (app/buildings.ts), its worker (app/buildings-worker.ts) and the tests in
// Node (tools/test_building_tiles.mts) use it.
//
// swisstopo publishes every building of Switzerland with its real roof as 3D Tiles: a root tileset names a few
// datasets (their folder carries the date of the release), each a quadtree over its region (west, south, east, north
// in radians) whose content sits only in its leaves, all of one level (2048 × 2048 cells of about 120 × 108 m for
// swissBUILDINGS3D 3.0). A leaf is <dataset>/<level>/<x>/<y>.b3dm, x counted east and y north from the region's
// south-west corner. Its address is therefore worked out from where it lies, without reading the nested tilesets
// that list the leaves (5–11 MB of JSON each). A cell without buildings has no file (the server answers 403).
// The datasets' regions overlap (Lausanne and Bern lie in both), but each place has its buildings in one of them only:
// the other's cells there answer 403.
//
// A leaf is a b3dm: a feature table (RTC_CENTER, the tile's centre in ECEF), a batch table (each building's
// attributes) and a glTF whose meshes are Draco compressed. The glTF's nodes place each mesh (y up, as glTF has it)
// round that centre. tileMesh() turns the decoded meshes into what the map draws: positions in decimetres, x east and
// y north of the cell's middle and z up from each building's foot, welded and without repeated triangles.
import { EQUATOR_M, mercX, mercY, type LngLat } from './geo.ts';

/** swisstopo's 3D Tiles of swissBUILDINGS3D. */
export const BUILDINGS_BASE = 'https://3d.geo.admin.ch/ch.swisstopo.swissbuildings3d.3d/v1/';

/** The level of the leaves of each dataset the root names, by its folder's name (it cannot be read from the small
 *  tilesets; only the nested ones, megabytes each, reach the leaves): sb3_0 is swissBUILDINGS3D 3.0 (cells of about
 *  120 × 108 m), sb2_0 the parts of the country still in the older model (cells of about 690 × 290 m). A dataset not
 *  named here is left out. */
export const LEAF_LEVEL: Record<string, number> = { sb3_0: 11, sb2_0: 9 };

/** A dataset as the map uses it: where its leaves are, its region (radians) and the level of its leaves. */
export interface Dataset { base: string; name: string; region: [w: number, s: number, e: number, n: number]; level: number }

interface TilesetJson { root: { boundingVolume?: { region?: number[]; box?: number[] }; children?: { content?: { uri?: string } }[]; content?: { uri?: string } } }

/** The datasets' tilesets the root tileset names (absolute addresses), with their names (sb3_0, …). */
export function datasetTilesets(root: TilesetJson, base = BUILDINGS_BASE): { name: string; url: string }[] {
  const out: { name: string; url: string }[] = [];
  for (const child of root.root.children ?? []) {
    const uri = child.content?.uri;
    const m = uri && /(?:^|\/)([\w-]+)\/tileset\.json$/.exec(uri);
    if (m) out.push({ name: m[1], url: new URL(uri!, base).href });
  }
  return out;
}

/** A dataset from its own small tileset (its root region), or null if its leaves' level is not known. */
export function datasetOf(name: string, url: string, tileset: TilesetJson): Dataset | null {
  const r = tileset.root.boundingVolume?.region;
  const level = LEAF_LEVEL[name];
  if (!r || r.length < 4 || level === undefined) return null;
  return { base: url.replace(/tileset\.json$/, ''), name, region: [r[0], r[1], r[2], r[3]], level };
}

// ---------------------------------------------------------------- the cells

const RAD = Math.PI / 180;

/** One leaf of a dataset. */
export interface Cell {
  /** Its address. */
  url: string;
  /** The dataset's name and the cell (sb3_0/1329/1610): it names the cell in this app. */
  key: string;
  /** Its dataset's name, and the level of its leaves (the higher, the smaller its cells). */
  dataset: string;
  level: number;
  x: number;
  y: number;
  /** Its box, degrees. */
  west: number; south: number; east: number; north: number;
  /** Its middle (the origin its buildings are given in). */
  center: LngLat;
  /** How wide it is, about (m). */
  size: number;
}

/** The cell of a dataset a point lies in, or null outside its region. */
export function cellAt(ds: Dataset, lng: number, lat: number): [x: number, y: number] | null {
  const [w, s, e, n] = ds.region, cells = 2 ** ds.level;
  const fx = (lng * RAD - w) / (e - w), fy = (lat * RAD - s) / (n - s);
  if (fx < 0 || fx >= 1 || fy < 0 || fy >= 1) return null;
  return [Math.floor(fx * cells), Math.floor(fy * cells)];
}

/** The cell x, y of a dataset. */
export function cell(ds: Dataset, x: number, y: number): Cell {
  const [w, s, e, n] = ds.region, cells = 2 ** ds.level;
  const dx = (e - w) / cells, dy = (n - s) / cells;
  const west = (w + x * dx) / RAD, east = (w + (x + 1) * dx) / RAD, south = (s + y * dy) / RAD, north = (s + (y + 1) * dy) / RAD;
  const center: LngLat = [(west + east) / 2, (south + north) / 2];
  const size = Math.max((east - west) * RAD * 6378137 * Math.cos(center[1] * RAD), (north - south) * RAD * 6378137);
  return { url: `${ds.base}${ds.level}/${x}/${y}.b3dm`, key: `${ds.name}/${x}/${y}`, dataset: ds.name, level: ds.level, x, y, west, south, east, north, center, size };
}

/** How far `at` is from a box (degrees) on the ground (m): 0 inside it, else to its nearest edge or corner. */
export function boxDistance(box: { west: number; south: number; east: number; north: number }, at: LngLat): number {
  const kx = 6378137 * RAD * Math.cos(at[1] * RAD), ky = 6378137 * RAD;
  return Math.hypot(Math.max(box.west - at[0], 0, at[0] - box.east) * kx, Math.max(box.south - at[1], 0, at[1] - box.north) * ky);
}

/** The cells of the datasets whose box comes within `radius` metres of `at` (each dataset's that has it). By its box,
 *  not its middle: an sb2_0 cell is 685 m wide, and the one under the middle of the map may have its middle 370 m off. */
export function cellsAround(datasets: Dataset[], at: LngLat, radius: number): Cell[] {
  const out: Cell[] = [];
  const kx = 6378137 * RAD * Math.cos(at[1] * RAD), ky = 6378137 * RAD;
  for (const ds of datasets) {
    const [w, s, e, n] = ds.region, cells = 2 ** ds.level;
    const dxDeg = (e - w) / cells / RAD, dyDeg = (n - s) / cells / RAD;
    const x0 = Math.floor((at[0] - radius / kx - w / RAD) / dxDeg), x1 = Math.floor((at[0] + radius / kx - w / RAD) / dxDeg);
    const y0 = Math.floor((at[1] - radius / ky - s / RAD) / dyDeg), y1 = Math.floor((at[1] + radius / ky - s / RAD) / dyDeg);
    for (let x = Math.max(0, x0); x <= Math.min(cells - 1, x1); x++) {
      for (let y = Math.max(0, y0); y <= Math.min(cells - 1, y1); y++) {
        const c = cell(ds, x, y);
        if (boxDistance(c, at) <= radius) out.push(c);
      }
    }
  }
  return out;
}

/** The cells of the finer datasets under the buildings a cell answered with (`middles`: each part's buildings' middles,
 *  m east and north of its middle, BuildingPart.centers), by key: a place has its buildings in one dataset only, so
 *  those cells are empty and need not be asked for. Not the other way round: a coarse cell may reach over where the
 *  datasets meet, and hold buildings on its other side. */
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

/** The cells known to hold no building (their file answers 403), by address: a view leaves them out before it counts
 *  its cells. Kept across visits (app/buildings.ts stores list() on the device): the service worker does not keep a
 *  403. An address names its release (the dataset's folder), so those of an older one are left out on load(). At most
 *  `max`, the latest learnt kept. */
export class EmptyCells {
  private urls = new Set<string>();
  readonly max: number;
  constructor(max = 10000) { this.max = max; }
  get size() { return this.urls.size; }
  has(url: string) { return this.urls.has(url); }
  /** Learns a cell is empty; false if that was known. */
  add(url: string): boolean {
    if (this.urls.has(url)) return false;
    this.urls.add(url);
    if (this.urls.size > this.max) this.urls.delete(this.urls.values().next().value!);
    return true;
  }
  /** Those kept from before, of the datasets now published. */
  load(urls: readonly string[], datasets: readonly Dataset[]) {
    for (const u of urls) if (datasets.some((d) => u.startsWith(d.base))) this.add(u);
  }
  list(): string[] { return [...this.urls]; }
}

/** How a cell is seen from the camera: whether it is on the screen, how far it is from the camera (m), and what puts
 *  it before others (the less the sooner; by default how far it is from the camera). */
export interface Seen { onScreen: boolean; eyeDist: number; rank?: number }

/** Whether a box on the land (metres east and north, at height z) is all behind a camera at `eye` (the same
 *  metres) that looks along `look` (a unit vector): its four corners behind the plane across the view through the
 *  camera. */
export function behindEye(x0: number, y0: number, x1: number, y1: number, z: number, eye: readonly [number, number, number], look: readonly [number, number, number]): boolean {
  for (let i = 0; i < 4; i++) {
    const x = i & 1 ? x1 : x0, y = i & 2 ? y1 : y0;
    if ((x - eye[0]) * look[0] + (y - eye[1]) * look[1] + (z - eye[2]) * look[2] > 0) return false;
  }
  return true;
}

/** The cells to draw: those on the screen that are big enough there (a cell `size` metres wide at `eyeDist` is
 *  size × focalPx / eyeDist pixels: at least minPx, the screen error a cell may have to be left out), the nearest
 *  to the camera first (or by their rank), at most maxCells. */
export function pickCells<T extends { size: number }>(cells: T[], seen: (c: T) => Seen, opts: { focalPx: number; minPx: number; maxCells: number }): (T & { eyeDist: number })[] {
  const out: (T & { eyeDist: number; rank: number })[] = [];
  for (const c of cells) {
    const s = seen(c);
    if (!s.onScreen || c.size * opts.focalPx / Math.max(1, s.eyeDist) < opts.minPx) continue;
    out.push({ ...c, eyeDist: s.eyeDist, rank: s.rank ?? s.eyeDist });
  }
  return out.sort((a, b) => a.rank - b.rank).slice(0, opts.maxCells);
}

// ---------------------------------------------------------------- a b3dm and its glTF

export interface Gltf {
  nodes?: { mesh?: number; children?: number[]; matrix?: number[]; translation?: number[]; rotation?: number[]; scale?: number[] }[];
  meshes?: { primitives: { mode?: number; extensions?: { KHR_draco_mesh_compression?: { bufferView: number; attributes: Record<string, number> } } }[] }[];
  bufferViews?: { byteOffset?: number; byteLength: number }[];
  scenes?: { nodes: number[] }[];
  scene?: number;
}
export interface B3dm {
  /** The tile's centre in ECEF (m), round which its glTF is placed. */
  rtc: [number, number, number];
  batchLength: number;
  /** The batch table: each building's attributes, by name, in batch id order. */
  batch: Record<string, unknown[]>;
  gltf: Gltf;
  /** The glTF's binary chunk. */
  bin: Uint8Array;
}

const utf8 = new TextDecoder();
const json = (bytes: Uint8Array) => JSON.parse(utf8.decode(bytes).replace(/[\0 ]+$/, '')) as unknown;

/** Reads a b3dm (version 1, its glTF binary). Throws on anything else. */
export function parseB3dm(buffer: ArrayBuffer): B3dm {
  const v = new DataView(buffer), bytes = new Uint8Array(buffer);
  if (buffer.byteLength < 28 || utf8.decode(bytes.subarray(0, 4)) !== 'b3dm') throw new Error('not a b3dm');
  const [ftJson, ftBin, btJson, btBin] = [12, 16, 20, 24].map((o) => v.getUint32(o, true));
  let at = 28;
  const ft = (ftJson ? json(bytes.subarray(at, at + ftJson)) : {}) as { BATCH_LENGTH?: number; RTC_CENTER?: number[] };
  at += ftJson + ftBin;
  const batch = (btJson ? json(bytes.subarray(at, at + btJson)) : {}) as Record<string, unknown[]>;
  at += btJson + btBin;
  const glb = new DataView(buffer, at);
  if (glb.getUint32(0, true) !== 0x46546c67) throw new Error('no glTF binary in the b3dm');
  const jsonLength = glb.getUint32(12, true);
  const gltf = json(bytes.subarray(at + 20, at + 20 + jsonLength)) as Gltf;
  let bin = new Uint8Array(0);
  const binAt = at + 20 + jsonLength;
  if (binAt + 8 <= buffer.byteLength && glb.getUint32(20 + jsonLength + 4, true) === 0x004e4942) {
    bin = bytes.subarray(binAt + 8, binAt + 8 + glb.getUint32(20 + jsonLength, true));
  }
  const rtc = ft.RTC_CENTER ?? [0, 0, 0];
  return { rtc: [rtc[0], rtc[1], rtc[2]], batchLength: ft.BATCH_LENGTH ?? 0, batch, gltf, bin };
}

/** A column-major 4×4 matrix (double precision). */
export type Mat4 = Float64Array;
const identity = (): Mat4 => new Float64Array([1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1]);
function mul(a: Mat4, b: Mat4): Mat4 {
  const o = new Float64Array(16);
  for (let c = 0; c < 4; c++) for (let r = 0; r < 4; r++) o[c * 4 + r] = a[r] * b[c * 4] + a[4 + r] * b[c * 4 + 1] + a[8 + r] * b[c * 4 + 2] + a[12 + r] * b[c * 4 + 3];
  return o;
}
/** A glTF node's own transform: its matrix, or translation × rotation × scale. */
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

/** A Draco compressed triangle mesh of the glTF, with the transform that places it (in the glTF's y-up frame). */
export interface DracoPrimitive { data: Uint8Array; position: number; batchId: number | undefined; matrix: Mat4 }

/** The glTF's Draco compressed triangle meshes, each with its node's transform (through the scene's hierarchy). */
export function dracoPrimitives(tile: B3dm): DracoPrimitive[] {
  const { gltf, bin } = tile, out: DracoPrimitive[] = [];
  const nodes = gltf.nodes ?? [];
  const visit = (i: number, parent: Mat4) => {
    const node = nodes[i];
    if (!node) return;
    const m = mul(parent, nodeMatrix(node));
    for (const prim of node.mesh !== undefined ? gltf.meshes?.[node.mesh]?.primitives ?? [] : []) {
      const draco = prim.extensions?.KHR_draco_mesh_compression;
      if (!draco || (prim.mode ?? 4) !== 4 || draco.attributes.POSITION === undefined) continue;
      const view = gltf.bufferViews?.[draco.bufferView];
      if (!view) continue;
      const from = view.byteOffset ?? 0;
      out.push({ data: bin.subarray(from, from + view.byteLength), position: draco.attributes.POSITION, batchId: draco.attributes._BATCHID, matrix: m });
    }
    for (const c of node.children ?? []) visit(c, m);
  };
  const scene = gltf.scenes?.[gltf.scene ?? 0];
  const roots = scene ? scene.nodes : nodes.map((_, i) => i).filter((i) => !nodes.some((n) => n.children?.includes(i)));
  for (const r of roots) visit(r, identity());
  return out;
}

/** What a Draco mesh decodes to: positions (x, y, z), triangles (three corners each) and each corner's batch id. */
export interface DecodedMesh { positions: Float32Array; indices: Uint32Array; batchIds: Float32Array | null }

// ---------------------------------------------------------------- ECEF and the cell's own frame

const A = 6378137, F = 1 / 298.257223563, E2 = F * (2 - F);

/** A point on the WGS84 ellipsoid (degrees, height in m) in ECEF. */
export function toEcef(lng: number, lat: number, h = 0): [number, number, number] {
  const l = lng * RAD, p = lat * RAD, n = A / Math.sqrt(1 - E2 * Math.sin(p) ** 2);
  return [(n + h) * Math.cos(p) * Math.cos(l), (n + h) * Math.cos(p) * Math.sin(l), (n * (1 - E2) + h) * Math.sin(p)];
}

/** The frame of a cell: from ECEF to x east, y north, as the map's Mercator measures them round `origin` (in its
 *  metres there: what meterInMercatorCoordinateUnits scales), and z up (m) from the ellipsoid. The map's Mercator is
 *  of a sphere: its metres east and north at 47° are 0.18 % shorter and 0.14 % longer than the ellipsoid's (11 cm and
 *  8 cm across half a cell), so true metres are scaled to them. Over a cell (a few hundred metres) the plane departs
 *  from the Earth's curve by millimetres (tileMesh() takes that out of z). */
export function enuFrame(origin: LngLat): (x: number, y: number, z: number, out: Float64Array, at: number) => void {
  const l = origin[0] * RAD, p = origin[1] * RAD;
  const [ox, oy, oz] = toEcef(origin[0], origin[1], 0);
  const sl = Math.sin(l), cl = Math.cos(l), sp = Math.sin(p), cp = Math.cos(p);
  // the sphere's radius over the ellipsoid's radii of curvature there: across (N) and along the meridian (M)
  const w = 1 - E2 * sp * sp, kx = Math.sqrt(w), ky = w * Math.sqrt(w) / (1 - E2);
  return (x, y, z, out, at) => {
    const dx = x - ox, dy = y - oy, dz = z - oz;
    out[at] = (-sl * dx + cl * dy) * kx;
    out[at + 1] = (-sp * cl * dx - sp * sl * dy + cp * dz) * ky;
    out[at + 2] = cp * cl * dx + cp * sl * dy + sp * dz;
  };
}

/** Where a point lies from `origin` in the map's Mercator, in metres there (x east, y north): what the buildings layer's
 *  matrix takes. */
export function mercatorMetres(origin: LngLat, p: LngLat): [number, number] {
  const m = EQUATOR_M * Math.cos(origin[1] * RAD);
  return [(mercX(p[0]) - mercX(origin[0])) * m, -(mercY(p[1]) - mercY(origin[1])) * m];
}
/** The point `x`, `y` metres east and north of `origin` in the map's Mercator (mercatorMetres() undone). */
export function mercatorLngLat(origin: LngLat, x: number, y: number): LngLat {
  const m = EQUATOR_M * Math.cos(origin[1] * RAD), my = mercY(origin[1]) - y / m;
  return [(mercX(origin[0]) + x / m) * 360 - 180, Math.atan(Math.sinh(Math.PI * (1 - 2 * my))) / RAD];
}

// ---------------------------------------------------------------- what the map draws of a cell

/** The buildings of a part go into a uniform array of the layer's shader (their foot's height on the map), four to
 *  a vec4: at most this many to a part. */
export const PART_BUILDINGS = 960;
/** A corner's 4th number: its building's index in the part, plus this when it is the foot of a wall: drawn at the
 *  building's foot, sunk into the ground there (the layer's SKIRT), whatever its own height, so that no wall floats
 *  over the drawn ground (wallFeet()). */
export const FOOT = 1024;
/** Corners of a wall this close above the building's foot (m) are its foot. */
const FOOT_ABOVE = 0.3;
/** A face this close to upright (the up part of its normal, 0–1) is a wall. */
const UPRIGHT = 0.2;
/** A wall's foot higher than the building's has at least this much wall over it (m): a fascia under eaves has less. */
const WALL_OVER = 2.5;
/** Buildings whose walls stand where they are (OBJEKTART): canopies and open buildings stand on pillars or none, and a
 *  bridge between buildings or a covered bridge spans the ground. */
const NOT_ON_GROUND = new Set(['Offenes Gebaeude', 'Flugdach', 'Verbindungsbrücke', 'Verbindungsbruecke', 'Bruecke gedeckt', 'Brücke gedeckt']);
/** Points a building's foot is put on the ground by (BuildingPart.lowest): its lowest corners furthest out in eight
 *  ways (east, north-east, …), so that one of them is its downhill corner whichever way the land falls. */
export const FOOT_POINTS = 8;
const WAYS = [[1, 0], [1, 1], [0, 1], [-1, 1], [-1, 0], [-1, -1], [0, -1], [1, -1]];

/** A piece of a cell the layer draws in one call: at most PART_BUILDINGS buildings, fewer than 65 536 corners. */
export interface BuildingPart {
  /** Four int16 a corner: x, y (dm from the cell's middle, east and north), z (dm up from its building's foot), and
   *  the building's index in the part (+ FOOT at the foot of a wall). */
  positions: Int16Array;
  /** Three corners a triangle. */
  indices: Uint16Array;
  /** Each building's middle (m from the cell's middle, x then y), for cellsUnder(). */
  centers: Float32Array;
  /** Each building's lowest corners, FOOT_POINTS of them (m from the cell's middle, x then y; the same point again
   *  where there are fewer): its foot is put on the ground where that is lowest under them (footGround()). Where its
   *  walls follow the slope, they lie at its downhill side; its other walls stand as much higher as the data has them
   *  (on a steep street in Lausanne, one building in five has walls whose foot is 9–30 m over its lowest corner).
   *  Where its floor is flat (most of sb2_0, and many houses of sb3_0), they lie round all of it, and its downhill
   *  corner is among them: one corner of it alone was as likely its uphill one (7.3 m in the air downhill). */
  lowest: Float32Array;
  /** Each building's height (m from its foot to its top). */
  heights: Float32Array;
  /** Each building's key (buildingKey()), to find the stations' buildings (data/station-buildings.json). */
  keys: Float64Array;
}
/** What the map draws of a cell. */
export interface BuildingTile { parts: BuildingPart[]; buildings: number; triangles: number; top: number }

/** A building of a cell: its corners, its lowest and highest, and the sum of its corners' x and y (their mean is about
 *  its middle). */
interface Building { ids: number[]; minH: number; maxH: number; x: number; y: number }

/** A building's key: the first 48 bits of its swisstopo id (`gml:id`, "ID_213EE396-847F-…", some "ID_{213EE396-…}"),
 *  0 for one without (48 bits, so that by chance no other building in the country shares a station building's key). */
export function buildingKey(gmlId: unknown): number {
  const m = typeof gmlId === 'string' ? /^(?:ID_)?\{?([0-9A-Fa-f]{8})-([0-9A-Fa-f]{4})/.exec(gmlId) : null;
  return m ? parseInt(m[1] + m[2], 16) : 0;
}

/** The buildings of a cell, from its b3dm and its meshes decoded (`decoded`, in the order of dracoPrimitives()),
 *  in the cell's own frame round `origin` (Cell.center). */
export function tileMesh(tile: B3dm, prims: DracoPrimitive[], decoded: DecodedMesh[], origin: LngLat): BuildingTile {
  const enu = enuFrame(origin);
  // every corner in the cell's frame (m, double), with its building's batch id
  let count = 0;
  for (const d of decoded) count += d.positions.length / 3;
  const xyz = new Float64Array(count * 3), batchOf = new Int32Array(count);
  const tris: number[] = [];
  let base = 0;
  const [rx, ry, rz] = tile.rtc;
  prims.forEach((prim, k) => {
    const { positions, indices, batchIds } = decoded[k], m = prim.matrix, n = positions.length / 3;
    for (let i = 0; i < n; i++) {
      const x = positions[i * 3], y = positions[i * 3 + 1], z = positions[i * 3 + 2];
      // the node's transform (glTF, y up), then the tile's frame (z up: x, −z, y), round its centre
      const gx = m[0] * x + m[4] * y + m[8] * z + m[12], gy = m[1] * x + m[5] * y + m[9] * z + m[13], gz = m[2] * x + m[6] * y + m[10] * z + m[14];
      const at = (base + i) * 3;
      enu(gx + rx, -gz + ry, gy + rz, xyz, at);
      // (up from the Earth's curve, not from the plane at the cell's middle, which falls away from it by x² + y² over
      // twice its radius: under a millimetre over a cell, but it made the corner of a flat floor furthest from the
      // middle its lowest)
      xyz[at + 2] += (xyz[at] * xyz[at] + xyz[at + 1] * xyz[at + 1]) / (2 * A);
      batchOf[base + i] = batchIds ? Math.round(batchIds[i]) : 0;
    }
    for (let i = 0; i < indices.length; i++) tris.push(indices[i] + base);
    base += n;
  });
  // each building: its corners, its lowest and highest, and where it is
  const buildings = new Map<number, Building>();
  for (let i = 0; i < count; i++) {
    let b = buildings.get(batchOf[i]);
    if (!b) buildings.set(batchOf[i], b = { ids: [], minH: Infinity, maxH: -Infinity, x: 0, y: 0 });
    b.ids.push(i);
    b.x += xyz[i * 3]; b.y += xyz[i * 3 + 1];
    b.minH = Math.min(b.minH, xyz[i * 3 + 2]);
    b.maxH = Math.max(b.maxH, xyz[i * 3 + 2]);
  }
  const footOf = feet(tile.batch, buildings);

  // the parts: buildings in batch id order, as many to a part as fit
  const order = [...buildings.keys()].sort((a, b) => a - b);
  const triOf = new Map<number, number[]>();
  for (let t = 0; t < tris.length; t += 3) {
    const id = batchOf[tris[t]];
    let list = triOf.get(id);
    if (!list) triOf.set(id, list = []);
    list.push(tris[t], tris[t + 1], tris[t + 2]);
  }
  const parts: BuildingPart[] = [];
  let triangles = 0, top = 0;
  let pos: number[] = [], idx: number[] = [], centers: number[] = [], lowest: number[] = [], heights: number[] = [], keys: number[] = [];
  let weld = new Map<number, number>();
  const flush = () => {
    if (idx.length) {
      parts.push({ positions: new Int16Array(pos), indices: new Uint16Array(idx), centers: new Float32Array(centers),
        lowest: new Float32Array(lowest), heights: new Float32Array(heights), keys: new Float64Array(keys) });
    }
    pos = []; idx = []; centers = []; lowest = []; heights = []; keys = []; weld = new Map();
  };
  const q = (v: number) => Math.max(-32767, Math.min(32767, Math.round(v * 10)));
  for (const id of order) {
    const b = buildings.get(id)!, list = triOf.get(id);
    if (!list?.length || b.ids.length >= 65536) continue; // (none is so big: a part's corners are counted in 16 bits)
    if (centers.length / 2 >= PART_BUILDINGS || pos.length / 4 + b.ids.length >= 65536) flush();
    const index = centers.length / 2, foot = footOf(id);
    let x0 = Infinity, y0 = Infinity, x1 = -Infinity, y1 = -Infinity, h = 0;
    for (const i of b.ids) {
      x0 = Math.min(x0, xyz[i * 3]); x1 = Math.max(x1, xyz[i * 3]);
      y0 = Math.min(y0, xyz[i * 3 + 1]); y1 = Math.max(y1, xyz[i * 3 + 1]);
      h = Math.max(h, xyz[i * 3 + 2] - foot);
    }
    // (nor do those standing clear of their ground, feet(): on pillars, over the tracks)
    const feetOf = NOT_ON_GROUND.has(tile.batch.OBJEKTART?.[id] as string) || foot < b.minH - 0.01 ? null : wallFeet(list, xyz, foot, q);
    centers.push((x0 + x1) / 2, (y0 + y1) / 2);
    lowest.push(...footPoints(xyz, b));
    heights.push(h);
    keys.push(buildingKey(tile.batch['gml:id']?.[id]));
    top = Math.max(top, h);
    // the corners welded (the data gives each face its own, for its normals: the layer finds a face's own way)
    const corner = (i: number) => {
      const x = q(xyz[i * 3]), y = q(xyz[i * 3 + 1]), z = q(xyz[i * 3 + 2] - foot);
      const w = index + (z <= FOOT_ABOVE * 10 || feetOf?.has(cornerKey(x, y, z)) ? FOOT : 0);
      // (a key of 53 bits: x and y within ±409.6 m, z 16 bits, w 11 bits; anything further is not welded)
      const ok = Math.abs(x) < 4096 && Math.abs(y) < 4096;
      const key = ok ? (((x + 4096) * 8192 + (y + 4096)) * 65536 + (z + 32768)) * 2048 + w : -1 - i;
      let at = weld.get(key);
      if (at === undefined) {
        at = pos.length / 4;
        pos.push(x, y, z, w);
        weld.set(key, at);
      }
      return at;
    };
    // triangles once (a face given on both of its sides is one), none of no area
    const seen = new Set<number>();
    for (let t = 0; t < list.length; t += 3) {
      const a = corner(list[t]), c = corner(list[t + 1]), d = corner(list[t + 2]);
      if (a === c || c === d || a === d) continue;
      const [l, m, n] = [a, c, d].sort((u, v) => u - v);
      const key = (l * 65536 + m) * 65536 + n;
      if (seen.has(key)) continue;
      seen.add(key);
      idx.push(a, c, d);
      triangles++;
    }
  }
  flush();
  return { parts, buildings: order.length, triangles, top };
}

/** A corner's place (dm, as stored) as one number, -1 beyond ±409.6 m. */
const cornerKey = (x: number, y: number, z: number) =>
  Math.abs(x) < 4096 && Math.abs(y) < 4096 ? ((x + 4096) * 8192 + (y + 4096)) * 65536 + (z + 32768) : -1;
/**
 * The feet of a building's walls above its own foot (cornerKey()s): the lowest corners of the building where they
 * stand, with at least WALL_OVER of wall over them, met by no face but walls and floors. On a slope its uphill walls
 * are sunk into the land anyway; but a building on a terrace the terrain does not have (swissALTI3D is the bare
 * ground: the ETH's west wings stand on the Polyterrasse, 12–19 m over the street) stood on air, the low land showing
 * under it. A floor is a face whose corners are all such feet (the data has one only under such a part: none on the
 * ground) with the building over it (a line up from it meets its roof; how many of its faces it goes through says
 * nothing: the data has roofs of two faces 20 cm apart, and faces twice over). A roof is not one: a step of the roofs
 * has walls under its outer corners, eaves have no wall over them, and a roof within taller parts (a court roofed over
 * low down) has the sky over it.
 */
function wallFeet(list: number[], xyz: Float64Array, foot: number, q: (v: number) => number): Set<number> {
  const low = new Map<number, number>(), high = new Map<number, number>(), flat: { corners: number[]; t: number }[] = [];
  // the faces a line straight up can go through
  const across: number[] = [];
  for (let t = 0; t < list.length; t += 3) {
    const a = list[t] * 3, b = list[t + 1] * 3, c = list[t + 2] * 3;
    const ux = xyz[b] - xyz[a], uy = xyz[b + 1] - xyz[a + 1], uz = xyz[b + 2] - xyz[a + 2];
    const vx = xyz[c] - xyz[a], vy = xyz[c + 1] - xyz[a + 1], vz = xyz[c + 2] - xyz[a + 2];
    const nx = uy * vz - uz * vy, ny = uz * vx - ux * vz, nz = ux * vy - uy * vx, l = Math.hypot(nx, ny, nz);
    if (l < 1e-9) continue;
    const corners: number[] = [];
    for (const i of [a, b, c]) {
      const x = q(xyz[i]), y = q(xyz[i + 1]), z = q(xyz[i + 2] - foot), at = cornerKey(x, y, 0);
      if (at < 0) continue;
      corners.push(at + z);
      low.set(at, Math.min(low.get(at) ?? Infinity, z));
      high.set(at, Math.max(high.get(at) ?? -Infinity, z));
    }
    if (Math.abs(nz) / l >= UPRIGHT) flat.push({ corners, t });
    if (Math.abs(nz) / l > 0.01) across.push(t);
  }
  // their boxes across (x0, x1, y0, y1), made when a floor is first looked for (few buildings have one)
  let box: Float64Array | null = null;
  // whether a line straight up from a point inside face t (off its middle: not along an edge) meets any of them
  const covered = (t: number) => {
    const [a, b, c] = [list[t] * 3, list[t + 1] * 3, list[t + 2] * 3];
    const w = [0.3141, 0.3359, 0.35], px = w[0] * xyz[a] + w[1] * xyz[b] + w[2] * xyz[c];
    const py = w[0] * xyz[a + 1] + w[1] * xyz[b + 1] + w[2] * xyz[c + 1], pz = w[0] * xyz[a + 2] + w[1] * xyz[b + 2] + w[2] * xyz[c + 2];
    if (!box) {
      box = new Float64Array(across.length * 4);
      across.forEach((u, m) => {
        const [i, j, k] = [list[u] * 3, list[u + 1] * 3, list[u + 2] * 3];
        box!.set([Math.min(xyz[i], xyz[j], xyz[k]), Math.max(xyz[i], xyz[j], xyz[k]), Math.min(xyz[i + 1], xyz[j + 1], xyz[k + 1]), Math.max(xyz[i + 1], xyz[j + 1], xyz[k + 1])], m * 4);
      });
    }
    for (let m = 0; m < across.length; m++) {
      if (px < box[m * 4] || px > box[m * 4 + 1] || py < box[m * 4 + 2] || py > box[m * 4 + 3]) continue;
      const u = across[m], [i, j, k] = [list[u] * 3, list[u + 1] * 3, list[u + 2] * 3];
      const d = (xyz[j + 1] - xyz[k + 1]) * (xyz[i] - xyz[k]) + (xyz[k] - xyz[j]) * (xyz[i + 1] - xyz[k + 1]);
      if (Math.abs(d) < 1e-12) continue;
      const l1 = ((xyz[j + 1] - xyz[k + 1]) * (px - xyz[k]) + (xyz[k] - xyz[j]) * (py - xyz[k + 1])) / d;
      const l2 = ((xyz[k + 1] - xyz[i + 1]) * (px - xyz[k]) + (xyz[i] - xyz[k]) * (py - xyz[k + 1])) / d, l3 = 1 - l1 - l2;
      if (l1 < 0 || l2 < 0 || l3 < 0) continue;
      if (l1 * xyz[i + 2] + l2 * xyz[j + 2] + l3 * xyz[k + 2] > pz + 0.05) return true;
    }
    return false;
  };
  // (a corner's key less its z is its place: cornerKey(x, y, 0); z is −32768…32767 dm round it)
  const place = (k: number) => k - (((k % 65536) + 65536) % 65536) + 32768;
  const isFoot = (k: number) => {
    const at = place(k), z = k - at;
    return low.get(at) === z && high.get(at)! - z >= WALL_OVER * 10;
  };
  const out = new Set<number>(), roofed = new Set<number>();
  for (const { corners, t } of flat) {
    if (corners.length === 3 && corners.every(isFoot) && covered(t)) continue; // (a floor)
    for (const k of corners) roofed.add(k);
  }
  for (const [at, z] of low) if (isFoot(at + z) && !roofed.has(at + z)) out.add(at + z);
  return out;
}

/** A building's lowest corners (those within FOOT_ABOVE of its lowest) furthest out each of the WAYS: FOOT_POINTS
 *  points, x then y (the first again in place of one already there). */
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

/** The height a building's foot stands at: the lowest of the ground (`ground(x, y)`, x and y m from the cell's middle)
 *  under its lowest corners (BuildingPart.lowest, building `b` of the part). */
export function footGround(lowest: ArrayLike<number>, b: number, ground: (x: number, y: number) => number): number {
  const at = b * FOOT_POINTS * 2, x0 = lowest[at], y0 = lowest[at + 1];
  let low = ground(x0, y0);
  for (let k = 2; k < FOOT_POINTS * 2; k += 2) {
    const x = lowest[at + k], y = lowest[at + k + 1];
    if (x !== x0 || y !== y0) low = Math.min(low, ground(x, y));
  }
  return low;
}

/** Where each building's foot is (its z in the cell's frame): its lowest corner, where its walls meet the ground. A
 *  structure that does not reach the ground (an open roof, a canopy) stands as high over it as the data says: its
 *  roof's top (DACH_MAX, above the sea) less its own height is its underside, and the ground under it is its
 *  GELAENDEPUNKT (a point of the ground at it, above the sea), else that of the nearest building of the cell that has
 *  one. (Heights above the sea are not those above the ellipsoid, the mesh's: only their differences are used.) */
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
    // (a building on a slope reaches below its ground point: its walls go down to where the ground is lowest)
    const clearance = top - (b.maxH - b.minH) - ground;
    return clearance > FOOT_ABOVE ? b.minH - Math.min(clearance, 40) : b.minH;
  };
}

/** Bytes a tile takes on the GPU. */
export const tileBytes = (t: BuildingTile) => t.parts.reduce((n, p) => n + p.positions.byteLength + p.indices.byteLength, 0);
