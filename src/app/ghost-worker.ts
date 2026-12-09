// ---- The tilted map's glass stations, built off the page's own thread (src/app/ghost-build.ts starts it; the build
//      makes it dist/ghost-worker-<hash>.js): a station's glass from its data (ghost-geometry.ts stationGhost), and the
//      base map's buildings over it (stationExtras). Building a big station takes a few hundred milliseconds; here it
//      never holds up the map's frames. The meshes go back to the page without being copied (their buffers move). ----
// A second one of it (app/buildings.ts starts it) fetches and decodes the cells of swisstopo's buildings in 3D
// (building-tiles.ts): their meshes are Draco compressed, and Google's Draco decoder (WebAssembly, the draco3d package,
// published by the build as draco-decoder-<hash>.js and .wasm) is loaded only there, with the first cell.
import { stationExtras, stationGhost, type GhostMesh, type MapBuilding, type StationGhostOptions } from '../ghost-geometry.ts';
import { dracoPrimitives, parseB3dm, tileMesh, type BuildingTile, type DecodedMesh } from '../building-tiles.ts';

/** What the page asks of the stations (ghost-build.ts). */
export type StationAsk =
  | { type: 'station'; id: number; solid: StationSolid; opts: StationGhostOptions }
  | { type: 'extras'; id: number; buildings: MapBuilding[]; floors: XY[][]; outside: XY[][] };
/** What it answers (`error`: it could not be built). */
export type StationAnswer =
  | { id: number; mesh: GhostMesh; floors?: XY[][]; outside?: XY[][] }
  | { id: number; error: string };
/** What the page asks of a cell of the buildings in 3D (buildings.ts). */
export interface BuildingsAsk { type: 'buildings'; id: number; url: string; origin: [number, number]; draco: { js: string; wasm: string } }
/** What it answers (`tile` null: there is no such cell, its place has no building). */
export type BuildingsAnswer = { id: number; tile: BuildingTile | null; bytes: number } | { id: number; error: string };
export type GhostAsk = StationAsk | BuildingsAsk;
type GhostAnswer = StationAnswer | BuildingsAnswer;

const buffers = (m: GhostMesh) => [m.lines.buffer, m.fills.buffer, m.veil.buffer] as ArrayBuffer[];
const post = (a: GhostAnswer, transfer: Transferable[] = []) => (self as unknown as Worker).postMessage(a, transfer);

self.onmessage = (e: MessageEvent<GhostAsk>) => {
  const ask = e.data;
  if (ask.type === 'buildings') {
    buildings(ask).then(({ tile, bytes }) => post({ id: ask.id, tile, bytes }, tile ? tile.parts.flatMap((p) => [p.positions.buffer, p.indices.buffer, p.centers.buffer, p.lowest.buffer, p.heights.buffer]) : []),
      (err: unknown) => post({ id: ask.id, error: String(err) }));
    return;
  }
  try {
    if (ask.type === 'station') {
      const { mesh, floors, outside } = stationGhost(ask.solid, ask.opts);
      post({ id: ask.id, mesh, floors, outside }, buffers(mesh));
    } else {
      const mesh = stationExtras(ask.buildings, ask.floors, ask.outside);
      post({ id: ask.id, mesh }, buffers(mesh));
    }
  } catch (err) {
    post({ id: ask.id, error: String(err) });
  }
};

// ---- A cell of the buildings in 3D ----
/** The part of Draco's decoder (draco3d) used here. */
interface Draco {
  Decoder: new () => { DecodeBufferToMesh(b: unknown, m: unknown): { ok(): boolean; error_msg(): string }; GetAttributeByUniqueId(m: unknown, id: number): { num_components(): number };
    GetAttributeDataArrayForAllPoints(m: unknown, a: unknown, type: number, bytes: number, ptr: number): boolean; GetTrianglesUInt32Array(m: unknown, bytes: number, ptr: number): boolean };
  DecoderBuffer: new () => { Init(data: Int8Array, length: number): void };
  Mesh: new () => { num_points(): number; num_faces(): number };
  DT_FLOAT32: number;
  HEAPF32: Float32Array; HEAPU32: Uint32Array;
  _malloc(bytes: number): number; _free(ptr: number): void; destroy(o: unknown): void;
}
let dracoP: Promise<Draco> | null = null;
/** Draco's decoder: its script (which defines DracoDecoderModule) and its WebAssembly, loaded once. */
function draco(urls: { js: string; wasm: string }): Promise<Draco> {
  dracoP ||= (async () => {
    const wasm = await fetch(urls.wasm).then((r) => { if (!r.ok) throw new Error(`Draco: ${r.status}`); return r.arrayBuffer(); });
    const scope = self as unknown as { importScripts(url: string): void; DracoDecoderModule?: (o: { wasmBinary: ArrayBuffer }) => Promise<Draco> };
    scope.importScripts(urls.js);
    return scope.DracoDecoderModule!({ wasmBinary: wasm });
  })().catch((e: unknown) => { dracoP = null; throw e; });
  return dracoP;
}

/** A Draco mesh decoded: its positions, triangles and batch ids (each corner's building). */
function decode(d: Draco, data: Uint8Array, position: number, batch: number | undefined): DecodedMesh {
  const decoder = new d.Decoder(), buffer = new d.DecoderBuffer(), mesh = new d.Mesh();
  try {
    buffer.Init(new Int8Array(data.buffer, data.byteOffset, data.byteLength), data.byteLength);
    const status = decoder.DecodeBufferToMesh(buffer, mesh);
    if (!status.ok()) throw new Error('Draco: ' + status.error_msg());
    const n = mesh.num_points(), faces = mesh.num_faces();
    const attribute = (id: number) => {
      const a = decoder.GetAttributeByUniqueId(mesh, id), size = n * a.num_components() * 4, ptr = d._malloc(size);
      try {
        decoder.GetAttributeDataArrayForAllPoints(mesh, a, d.DT_FLOAT32, size, ptr);
        return new Float32Array(d.HEAPF32.buffer, ptr, size / 4).slice();
      } finally { d._free(ptr); }
    };
    const positions = attribute(position), batchIds = batch === undefined ? null : attribute(batch);
    const size = faces * 12, ptr = d._malloc(size);
    try {
      decoder.GetTrianglesUInt32Array(mesh, size, ptr);
      return { positions, indices: new Uint32Array(d.HEAPU32.buffer, ptr, faces * 3).slice(), batchIds };
    } finally { d._free(ptr); }
  } finally { d.destroy(mesh); d.destroy(buffer); d.destroy(decoder); }
}

/** A cell fetched (through the service worker, which keeps it), decoded and made what the map draws. No file (403,
 *  404: a cell without buildings): null. */
async function buildings(ask: BuildingsAsk): Promise<{ tile: BuildingTile | null; bytes: number }> {
  const [res, d] = await Promise.all([fetch(ask.url, { credentials: 'omit' }), draco(ask.draco)]);
  if (res.status === 403 || res.status === 404) return { tile: null, bytes: 0 };
  if (!res.ok) throw new Error(`${ask.url}: ${res.status}`);
  const data = await res.arrayBuffer();
  const tile = parseB3dm(data), prims = dracoPrimitives(tile);
  return { tile: tileMesh(tile, prims, prims.map((p) => decode(d, p.data, p.position, p.batchId)), ask.origin), bytes: data.byteLength };
}
