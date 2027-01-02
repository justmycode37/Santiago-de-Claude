// Web Worker that gunzips and unpacks platforms.bin off the main thread (transferring typed-array buffers).
import { unpackPlatforms, type PlatformPack } from '../platform-pack.ts';
export type PackedPlatforms = Omit<PlatformPack, 'sectors' | 'tramMarks'>;
export type PlatformsAnswer = { pack: PackedPlatforms | null } | { error: string };
const buffers = (p: PackedPlatforms) =>
  [p.uic, p.modes, p.nameAt, p.first, p.x, p.y, p.ref, p.bearing, p.recorded].map((a) => a.buffer as ArrayBuffer);
self.onmessage = async (e: MessageEvent<ArrayBuffer>) => {
  const post = (a: PlatformsAnswer, transfer: ArrayBuffer[] = []) =>
    (self as unknown as Worker).postMessage(a, transfer);
  try {
    const bytes = new Uint8Array(
      await new Response(new Response(e.data).body!.pipeThrough(new DecompressionStream('gzip'))).arrayBuffer(),
    );
    const read = unpackPlatforms(bytes);
    if (!read) return post({ pack: null });
    // (where the sectors and the trams' marks are, only the engine asks)
    const { sectors: _, tramMarks: __, ...pack } = read;
    post({ pack }, buffers(pack));
  } catch (err) {
    post({ error: String(err) });
  }
};
