// Web Worker for fetching and Draco-decoding swissBUILDINGS3D b3dm tiles.
import { dracoPrimitives, parseB3dm, tileMesh, type BuildingTile, type DecodedMesh } from '../building-tiles.ts';
import { openRules } from '../rules-door.ts';
type DracoUrls = { js: string; wasm: string; rules: string };
export interface BuildingsDecoderAsk {
  type: 'buildings-decoder';
  id: number;
  draco: DracoUrls;
}
export interface BuildingsAsk {
  type: 'buildings';
  id: number;
  url: string;
  origin: [number, number];
  draco: DracoUrls;
}
export interface BuildingsAbort {
  type: 'buildings-abort';
  id: number;
}
export type BuildingsAnswer =
  { id: number; tile: BuildingTile | null; bytes: number } | { id: number; error: string; decoder?: boolean };
interface Draco {
  Decoder: new () => Record<string, (...a: unknown[]) => unknown>;
  DecoderBuffer: new () => { Init(data: Int8Array, length: number): void };
  Mesh: new () => { num_points(): number; num_faces(): number };
  DT_FLOAT32: number;
  HEAPF32: Float32Array;
  HEAPU32: Uint32Array;
  _malloc(bytes: number): number;
  _free(ptr: number): void;
  destroy(o: unknown): void;
}
class DecoderError extends Error {}
const fetching = new Map<number, AbortController>();
let dracoP: Promise<Draco> | null = null;
const post = (a: BuildingsAnswer, transfer: Transferable[] = []) =>
  (self as unknown as Worker).postMessage(a, transfer);
async function fetchTimed(
  url: string,
  ms: number,
  label: string,
  init?: RequestInit,
  askId?: number,
): Promise<Response> {
  const stop = new AbortController(),
    timer = setTimeout(() => stop.abort(new Error(`${label}: no answer in ${ms / 1000} s`)), ms);
  if (askId !== undefined) fetching.set(askId, stop);
  try {
    return await fetch(url, { ...init, signal: stop.signal });
  } finally {
    clearTimeout(timer);
    if (askId !== undefined) fetching.delete(askId);
  }
}
self.onmessage = ({ data: ask }: MessageEvent<BuildingsDecoderAsk | BuildingsAsk | BuildingsAbort>) => {
  if (ask.type === 'buildings-abort') return void fetching.get(ask.id)?.abort();
  const task =
    ask.type === 'buildings-decoder'
      ? draco(ask.draco).then(() => ({ tile: null as BuildingTile | null, bytes: 0 }))
      : buildings(ask);
  task.then(
    ({ tile, bytes }) =>
      post(
        { id: ask.id, tile, bytes },
        tile
          ? tile.parts.flatMap((p) =>
              [p.positions, p.indices, p.centers, p.lowest, p.heights, p.keys].map((a) => a.buffer),
            )
          : [],
      ),
    (err: unknown) =>
      post({
        id: ask.id,
        error: String(err),
        ...(ask.type === 'buildings-decoder' || err instanceof DecoderError ? { decoder: true } : {}),
      }),
  );
};
const draco = (urls: DracoUrls): Promise<Draco> =>
  (dracoP ||= (async () => {
    const [r] = await Promise.all([fetchTimed(urls.wasm, 30000, 'Draco'), openRules(urls.rules)]);
    if (!r.ok) throw new Error(`Draco: ${r.status}`);
    const scope = self as unknown as {
      importScripts(u: string): void;
      DracoDecoderModule?: (o: { wasmBinary: ArrayBuffer }) => Promise<Draco>;
    };
    scope.importScripts(urls.js);
    return scope.DracoDecoderModule!({ wasmBinary: await r.arrayBuffer() });
  })().catch((e: unknown) => {
    dracoP = null;
    throw e;
  }));
function decode(d: Draco, data: Uint8Array, position: number, batch: number | undefined): DecodedMesh {
  const decoder = new d.Decoder(),
    buffer = new d.DecoderBuffer(),
    mesh = new d.Mesh();
  const read = <T>(size: number, fn: (ptr: number) => T) => {
    const ptr = d._malloc(size);
    try {
      return fn(ptr);
    } finally {
      d._free(ptr);
    }
  };
  try {
    buffer.Init(new Int8Array(data.buffer, data.byteOffset, data.byteLength), data.byteLength);
    const status = decoder.DecodeBufferToMesh(buffer, mesh) as { ok(): boolean; error_msg(): string };
    if (!status.ok()) throw new Error('Draco: ' + status.error_msg());
    const n = mesh.num_points(),
      faces = mesh.num_faces();
    const attr = (id: number) => {
      const a = decoder.GetAttributeByUniqueId(mesh, id) as { num_components(): number },
        size = n * a.num_components() * 4;
      return read(size, (ptr) => {
        decoder.GetAttributeDataArrayForAllPoints(mesh, a, d.DT_FLOAT32, size, ptr);
        return new Float32Array(d.HEAPF32.buffer, ptr, size / 4).slice();
      });
    };
    const indices = read(faces * 12, (ptr) => {
      decoder.GetTrianglesUInt32Array(mesh, faces * 12, ptr);
      return new Uint32Array(d.HEAPU32.buffer, ptr, faces * 3).slice();
    });
    return { positions: attr(position), indices, batchIds: batch === undefined ? null : attr(batch) };
  } finally {
    for (const o of [mesh, buffer, decoder]) d.destroy(o);
  }
}
async function buildings(ask: BuildingsAsk): Promise<{ tile: BuildingTile | null; bytes: number }> {
  const d = await draco(ask.draco).catch((e: unknown) => {
    throw new DecoderError(String(e));
  });
  const res = await fetchTimed(ask.url, 20000, ask.url, { credentials: 'omit' }, ask.id);
  if (res.status === 403 || res.status === 404) return { tile: null, bytes: 0 };
  if (!res.ok) throw new Error(`${ask.url}: ${res.status}`);
  const data = await res.arrayBuffer(),
    tile = parseB3dm(data),
    prims = dracoPrimitives(tile);
  return {
    tile: tileMesh(
      tile,
      prims,
      prims.map((p) => decode(d, p.data, p.position, p.batchId)),
      ask.origin,
    ),
    bytes: data.byteLength,
  };
}
