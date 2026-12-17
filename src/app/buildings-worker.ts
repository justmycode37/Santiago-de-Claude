// ---- The tilted map's buildings in 3D, fetched and decoded off the page's own thread (app/buildings.ts starts it; the
//      build makes it dist/buildings-worker-<hash>.js): the cells of swisstopo's buildings in 3D (building-tiles.ts).
//      Their meshes are Draco compressed, and Google's Draco decoder (WebAssembly, the draco3d package, published by
//      the build as draco-decoder-<hash>.js and .wasm) is loaded only here, before the first cell is fetched. The
//      meshes go back to the page without being copied (their buffers move). ----
import { dracoPrimitives, parseB3dm, tileMesh, type BuildingTile, type DecodedMesh } from '../building-tiles.ts';

/** What the page asks of the buildings in 3D (buildings.ts): Draco's decoder loaded (before any cell), a cell, or to
 *  give one up that it no longer wants. */
export interface BuildingsDecoderAsk { type: 'buildings-decoder'; id: number; draco: { js: string; wasm: string } }
export interface BuildingsAsk { type: 'buildings'; id: number; url: string; origin: [number, number]; draco: { js: string; wasm: string } }
export interface BuildingsAbort { type: 'buildings-abort'; id: number }
/** What it answers (`tile` null: there is no such cell, its place has no building, or the decoder has loaded;
 *  `decoder`: Draco's decoder did not load, and the cell was not fetched). */
export type BuildingsAnswer = { id: number; tile: BuildingTile | null; bytes: number } | { id: number; error: string; decoder?: boolean };

const post = (a: BuildingsAnswer, transfer: Transferable[] = []) => (self as unknown as Worker).postMessage(a, transfer);

self.onmessage = (e: MessageEvent<BuildingsDecoderAsk | BuildingsAsk | BuildingsAbort>) => {
  const ask = e.data;
  if (ask.type === 'buildings-abort') { fetching.get(ask.id)?.abort(); return; }
  if (ask.type === 'buildings-decoder') {
    draco(ask.draco).then(() => post({ id: ask.id, tile: null, bytes: 0 }), (err: unknown) => post({ id: ask.id, error: String(err), decoder: true }));
    return;
  }
  buildings(ask).then(({ tile, bytes }) => post({ id: ask.id, tile, bytes }, tile ? tile.parts.flatMap((p) => [p.positions.buffer, p.indices.buffer, p.centers.buffer, p.lowest.buffer, p.heights.buffer, p.keys.buffer]) : []),
    (err: unknown) => post({ id: ask.id, error: String(err), ...(err instanceof DecoderError ? { decoder: true } : {}) }));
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
/** How long (ms) Draco's WebAssembly may take to come: one stalled held every cell back for the visit. */
const DRACO_TIMEOUT = 30000;
/** Draco's decoder: its script (which defines DracoDecoderModule) and its WebAssembly, loaded once. */
function draco(urls: { js: string; wasm: string }): Promise<Draco> {
  dracoP ||= (async () => {
    const stop = new AbortController(), timer = setTimeout(() => stop.abort(new Error(`Draco: no answer in ${DRACO_TIMEOUT / 1000} s`)), DRACO_TIMEOUT);
    const wasm = await fetch(urls.wasm, { signal: stop.signal }).then((r) => { if (!r.ok) throw new Error(`Draco: ${r.status}`); return r.arrayBuffer(); })
      .finally(() => clearTimeout(timer));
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

/** Draco's decoder did not load. */
class DecoderError extends Error {}
/** How long a cell may take to come (ms): a request stalled (a train in a tunnel) gives its place to another. */
const CELL_TIMEOUT = 20000;
/** The cells being fetched, by the page's ask: it may give one up (BuildingsAbort). */
const fetching = new Map<number, AbortController>();
/** A cell fetched (through the service worker, which keeps it), decoded and made what the map draws. No file (403,
 *  404: a cell without buildings): null. The decoder first: without it, the cell is not even fetched. */
async function buildings(ask: BuildingsAsk): Promise<{ tile: BuildingTile | null; bytes: number }> {
  const d = await draco(ask.draco).catch((e: unknown) => { throw new DecoderError(String(e)); });
  const stop = new AbortController(), timer = setTimeout(() => stop.abort(new Error(`${ask.url}: no answer in ${CELL_TIMEOUT / 1000} s`)), CELL_TIMEOUT);
  fetching.set(ask.id, stop);
  try {
    const res = await fetch(ask.url, { credentials: 'omit', signal: stop.signal });
    if (res.status === 403 || res.status === 404) return { tile: null, bytes: 0 };
    if (!res.ok) throw new Error(`${ask.url}: ${res.status}`);
    const data = await res.arrayBuffer();
    const tile = parseB3dm(data), prims = dracoPrimitives(tile);
    return { tile: tileMesh(tile, prims, prims.map((p) => decode(d, p.data, p.position, p.batchId)), ask.origin), bytes: data.byteLength };
  } finally {
    clearTimeout(timer);
    fetching.delete(ask.id);
  }
}
