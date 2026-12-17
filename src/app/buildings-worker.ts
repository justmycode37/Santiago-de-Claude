// Web Worker for fetching and Draco-decoding swissBUILDINGS3D b3dm tiles.
import { dracoPrimitives, parseB3dm, tileMesh, type BuildingTile, type DecodedMesh } from '../building-tiles.ts';

export interface BuildingsDecoderAsk { type: 'buildings-decoder'; id: number; draco: { js: string; wasm: string } }
export interface BuildingsAsk { type: 'buildings'; id: number; url: string; origin: [number, number]; draco: { js: string; wasm: string } }
export interface BuildingsAbort { type: 'buildings-abort'; id: number }
export type BuildingsAnswer = { id: number; tile: BuildingTile | null; bytes: number } | { id: number; error: string; decoder?: boolean };

interface Draco {
  Decoder: new () => { DecodeBufferToMesh(b: unknown, m: unknown): { ok(): boolean; error_msg(): string }; GetAttributeByUniqueId(m: unknown, id: number): { num_components(): number };
    GetAttributeDataArrayForAllPoints(m: unknown, a: unknown, type: number, bytes: number, ptr: number): boolean; GetTrianglesUInt32Array(m: unknown, bytes: number, ptr: number): boolean };
  DecoderBuffer: new () => { Init(data: Int8Array, length: number): void };
  Mesh: new () => { num_points(): number; num_faces(): number };
  DT_FLOAT32: number; HEAPF32: Float32Array; HEAPU32: Uint32Array;
  _malloc(bytes: number): number; _free(ptr: number): void; destroy(o: unknown): void;
}

class DecoderError extends Error {}
const fetching = new Map<number, AbortController>();
let dracoP: Promise<Draco> | null = null;
const post = (a: BuildingsAnswer, transfer: Transferable[] = []) => (self as unknown as Worker).postMessage(a, transfer);

async function fetchTimed(url: string, ms: number, label: string, init?: RequestInit, askId?: number): Promise<Response> {
  const stop = new AbortController();
  const timer = setTimeout(() => stop.abort(new Error(`${label}: no answer in ${ms / 1000} s`)), ms);
  if (askId !== undefined) fetching.set(askId, stop);
  try {
    return await fetch(url, { ...init, signal: stop.signal });
  } finally {
    clearTimeout(timer);
    if (askId !== undefined) fetching.delete(askId);
  }
}

self.onmessage = (e: MessageEvent<BuildingsDecoderAsk | BuildingsAsk | BuildingsAbort>) => {
  const ask = e.data;
  if (ask.type === 'buildings-abort') { fetching.get(ask.id)?.abort(); return; }
  if (ask.type === 'buildings-decoder') {
    draco(ask.draco).then(() => post({ id: ask.id, tile: null, bytes: 0 }), (err: unknown) => post({ id: ask.id, error: String(err), decoder: true }));
    return;
  }
  buildings(ask).then(
    ({ tile, bytes }) => post({ id: ask.id, tile, bytes }, tile ? tile.parts.flatMap((p) => [p.positions.buffer, p.indices.buffer, p.centers.buffer, p.lowest.buffer, p.heights.buffer, p.keys.buffer]) : []),
    (err: unknown) => post({ id: ask.id, error: String(err), ...(err instanceof DecoderError ? { decoder: true } : {}) }),
  );
};

function draco(urls: { js: string; wasm: string }): Promise<Draco> {
  return dracoP ||= (async () => {
    const r = await fetchTimed(urls.wasm, 30000, 'Draco');
    if (!r.ok) throw new Error(`Draco: ${r.status}`);
    const scope = self as unknown as { importScripts(url: string): void; DracoDecoderModule?: (o: { wasmBinary: ArrayBuffer }) => Promise<Draco> };
    scope.importScripts(urls.js);
    return scope.DracoDecoderModule!({ wasmBinary: await r.arrayBuffer() });
  })().catch((e: unknown) => { dracoP = null; throw e; });
}

function decode(d: Draco, data: Uint8Array, position: number, batch: number | undefined): DecodedMesh {
  const decoder = new d.Decoder(), buffer = new d.DecoderBuffer(), mesh = new d.Mesh();
  try {
    buffer.Init(new Int8Array(data.buffer, data.byteOffset, data.byteLength), data.byteLength);
    const status = decoder.DecodeBufferToMesh(buffer, mesh);
    if (!status.ok()) throw new Error('Draco: ' + status.error_msg());
    const n = mesh.num_points(), faces = mesh.num_faces();
    const attr = (id: number) => {
      const a = decoder.GetAttributeByUniqueId(mesh, id), size = n * a.num_components() * 4, ptr = d._malloc(size);
      try { decoder.GetAttributeDataArrayForAllPoints(mesh, a, d.DT_FLOAT32, size, ptr); return new Float32Array(d.HEAPF32.buffer, ptr, size / 4).slice(); }
      finally { d._free(ptr); }
    };
    const positions = attr(position), batchIds = batch === undefined ? null : attr(batch);
    const size = faces * 12, ptr = d._malloc(size);
    try { decoder.GetTrianglesUInt32Array(mesh, size, ptr); return { positions, indices: new Uint32Array(d.HEAPU32.buffer, ptr, faces * 3).slice(), batchIds }; }
    finally { d._free(ptr); }
  } finally { d.destroy(mesh); d.destroy(buffer); d.destroy(decoder); }
}

async function buildings(ask: BuildingsAsk): Promise<{ tile: BuildingTile | null; bytes: number }> {
  const d = await draco(ask.draco).catch((e: unknown) => { throw new DecoderError(String(e)); });
  const res = await fetchTimed(ask.url, 20000, ask.url, { credentials: 'omit' }, ask.id);
  if (res.status === 403 || res.status === 404) return { tile: null, bytes: 0 };
  if (!res.ok) throw new Error(`${ask.url}: ${res.status}`);
  const data = await res.arrayBuffer(), tile = parseB3dm(data), prims = dracoPrimitives(tile);
  return { tile: tileMesh(tile, prims, prims.map((p) => decode(d, p.data, p.position, p.batchId)), ask.origin), bytes: data.byteLength };
}
