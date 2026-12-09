// ---- PP-OCR off the page's thread (src/ppocr-reader.ts starts it; the build makes it dist/ppocr-worker-<hash>.js, a
//      plain script with ppocr.ts written into it, so it names nothing outside itself). A full picture of Scan takes
//      ~0.6 s on a desktop and seconds on a phone: on the page that froze the camera view. A classic worker with
//      onnxruntime-web's single-threaded WebAssembly, as Scan's photo model's worker: iOS Safari has no module
//      workers before 15 and no SharedArrayBuffer without cross-origin isolation (GitHub Pages has none).
//
// It is given the models' bytes (the page fetches them and checks their SHA-256, ppocr.ts fetchModels()), then
// pictures as RGBA, one at a time in the order they come (readRegion()). A reading the page gave up on before it
// started is skipped. ----
import { openModels, readRegion, type OcrLimits, type OcrModels, type OcrRuntime, type OcrWord } from './ppocr.ts';

/** What the page sends. */
export type PpocrAsk =
  | { type: 'init'; ortDist: string; threads: number; det: ArrayBuffer; rec: ArrayBuffer }
  | { type: 'read'; id: number; rgba: ArrayBuffer; width: number; height: number;
    frame?: { width: number; height: number; x: number; y: number }; limits?: Partial<OcrLimits> }
  | { type: 'cancel'; id: number };
/** What it answers. `id` null: the init failed. */
export type PpocrAnswer =
  | { type: 'ready' }
  | { type: 'words'; id: number; words: OcrWord[]; ms: number }
  | { type: 'skipped'; id: number }
  | { type: 'error'; id: number | null; message: string };

type OrtInWorker = OcrRuntime & { env: { logLevel?: string; wasm: { wasmPaths?: string; numThreads?: number } } };
declare function importScripts(...urls: string[]): void;
const scope = self as unknown as { ort?: OrtInWorker; postMessage(a: PpocrAnswer): void; onmessage: ((e: MessageEvent<PpocrAsk>) => void) | null };

let models: OcrModels | null = null;
/** Readings the page gave up on (ids rise: one done drops the ones before it too). */
const cancelled = new Set<number>();
/** The readings, one after the other. */
let queue: Promise<void> = Promise.resolve();

scope.onmessage = async (e) => {
  const m = e.data;
  if (m.type === 'cancel') { cancelled.add(m.id); return; }
  if (m.type === 'read') {
    queue = queue.then(async () => {
      const gaveUp = cancelled.has(m.id);
      for (const id of cancelled) if (id <= m.id) cancelled.delete(id);
      if (gaveUp) { scope.postMessage({ type: 'skipped', id: m.id }); return; }
      const t0 = performance.now();
      const words = await readRegion(models!, { data: new Uint8ClampedArray(m.rgba), width: m.width, height: m.height }, m.frame, m.limits);
      scope.postMessage({ type: 'words', id: m.id, words, ms: performance.now() - t0 });
    }).catch((err) => scope.postMessage({ type: 'error', id: m.id, message: String((err as Error)?.message || err) }));
    return;
  }
  try {
    importScripts(m.ortDist + 'ort.wasm.min.js');
    const rt = scope.ort!;
    rt.env.wasm.wasmPaths = m.ortDist;
    rt.env.wasm.numThreads = m.threads;
    rt.env.logLevel = 'error'; // not the dozens of "Removing initializer" warnings PP-OCR's models give as they open
    models = await openModels(rt, { det: m.det, rec: m.rec });
    scope.postMessage({ type: 'ready' });
  } catch (err) {
    scope.postMessage({ type: 'error', id: null, message: String((err as Error)?.message || err) });
  }
};
