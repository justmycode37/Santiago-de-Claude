// ---- platforms.bin read off the page's own thread (src/app/platforms.ts starts it; the build makes it
//      dist/platforms-worker-<hash>.js): the zipped file comes in as the page fetched it, and goes back unzipped and
//      read (src/platform-pack.ts), its columns without being copied (their buffers move). Reading the file's ~52,000
//      edges was the longest task of the page's thread once the first map view was up. The tables besides the stops
//      (sectors, tramMarks) go as their JSON: the page reads that when it first needs them, or when it is idle. ----
import { unpackPlatforms, type PlatformPack } from '../platform-pack.ts';

/** The data read, its tables besides the stops as JSON ({ sectors, tramMarks }). */
export type PackedPlatforms = Omit<PlatformPack, 'sectors' | 'tramMarks'> & { detail: string };
/** What it answers: the data read (null: not of this format), or why it could not be unzipped. */
export type PlatformsAnswer = { pack: PackedPlatforms | null } | { error: string };

const buffers = (p: PackedPlatforms) => [p.uic.buffer, p.modes.buffer, p.nameAt.buffer, p.first.buffer, p.x.buffer, p.y.buffer, p.ref.buffer, p.bearing.buffer, p.recorded.buffer] as ArrayBuffer[];

self.onmessage = async (e: MessageEvent<ArrayBuffer>) => {
  const post = (a: PlatformsAnswer, transfer: ArrayBuffer[] = []) => (self as unknown as Worker).postMessage(a, transfer);
  try {
    const bytes = new Uint8Array(await new Response(new Response(e.data).body!.pipeThrough(new DecompressionStream('gzip'))).arrayBuffer());
    const read = unpackPlatforms(bytes);
    if (!read) return post({ pack: null });
    const { sectors, tramMarks, ...rest } = read;
    const pack = { ...rest, detail: JSON.stringify({ sectors, tramMarks }) };
    post({ pack }, buffers(pack));
  } catch (err) {
    post({ error: String(err) });
  }
};
