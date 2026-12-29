// YOLOX Web Worker (classic bundle, built as dist/yolox-worker-<hash>.js): AR's vehicle detector, apart from the display reader's worker.
import { mkSession, yoloxDetectLetterboxed, type OcrRuntime, type OcrSession, type YoloxBox } from './ppocr.ts';
export type YoloxAsk = { id: number } & (
  | { type: 'runtime'; ortDist: string; threads: number }
  | { type: 'model'; model: ArrayBuffer }
  | { type: 'detect'; rgba: ArrayBuffer; r: number; width: number; height: number }
);
export type YoloxAnswer = { id: number; error?: string; found?: YoloxBox[]; ms?: number };
declare function importScripts(...urls: string[]): void;
const scope = self as unknown as {
  ort?: OcrRuntime & { env: { wasm: { wasmPaths?: string; numThreads?: number } } };
  postMessage(a: YoloxAnswer): void;
  onmessage: ((e: MessageEvent<YoloxAsk>) => void) | null;
};
let session: (OcrSession & { release?: () => Promise<void> }) | null = null,
  queue: Promise<void> = Promise.resolve();
async function answer(m: YoloxAsk): Promise<Omit<YoloxAnswer, 'id'>> {
  if (m.type === 'runtime') {
    importScripts(m.ortDist + 'ort.wasm.min.js');
    Object.assign(scope.ort!.env.wasm, { wasmPaths: m.ortDist, numThreads: m.threads });
  } else if (m.type === 'model') {
    await session?.release?.();
    session = await mkSession(scope.ort!, m.model);
  } else {
    const t0 = performance.now(),
      found = await yoloxDetectLetterboxed(scope.ort!, session!, new Uint8Array(m.rgba), m.r, m.width, m.height);
    return { found, ms: performance.now() - t0 };
  }
  return {};
}
scope.onmessage = ({ data: m }) => {
  queue = queue
    .then(() => answer(m))
    .then(
      (a) => scope.postMessage({ id: m.id, ...a }),
      (err) => scope.postMessage({ id: m.id, error: String((err as Error)?.message || err) }),
    );
};
