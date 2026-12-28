// PP-OCR Web Worker (classic bundle, built as dist/ppocr-worker-<hash>.js).
import {
  openModels,
  readRegion,
  type OcrFrame,
  type OcrLimits,
  type OcrModels,
  type OcrRuntime,
  type OcrWord,
} from './ppocr.ts';
export type PpocrAsk =
  | { type: 'init'; ortDist: string; threads: number; det: ArrayBuffer; rec: ArrayBuffer }
  | { type: 'cancel'; id: number }
  | {
      type: 'read';
      id: number;
      rgba: ArrayBuffer;
      width: number;
      height: number;
      frame?: OcrFrame;
      limits?: Partial<OcrLimits>;
    };
export type PpocrAnswer =
  | { type: 'ready' }
  | { type: 'skipped'; id: number }
  | { type: 'words'; id: number; words: OcrWord[]; ms: number }
  | { type: 'error'; id: number | null; message: string };
declare function importScripts(...urls: string[]): void;
const scope = self as unknown as {
  ort?: OcrRuntime & { env: { logLevel?: string; wasm: { wasmPaths?: string; numThreads?: number } } };
  postMessage(a: PpocrAnswer): void;
  onmessage: ((e: MessageEvent<PpocrAsk>) => void) | null;
};
let models: OcrModels | null = null,
  queue: Promise<void> = Promise.resolve();
const cancelled = new Set<number>(),
  send = (a: PpocrAnswer) => scope.postMessage(a);
scope.onmessage = ({ data: m }) => {
  if (m.type === 'cancel') return void cancelled.add(m.id);
  queue = queue
    .then(async () => {
      if (m.type === 'init') {
        importScripts(m.ortDist + 'ort.wasm.min.js');
        Object.assign(scope.ort!.env.wasm, { wasmPaths: m.ortDist, numThreads: m.threads });
        scope.ort!.env.logLevel = 'error';
        models = await openModels(scope.ort!, m);
        return send({ type: 'ready' });
      }
      const skip = cancelled.delete(m.id);
      cancelled.forEach((id) => id < m.id && cancelled.delete(id));
      if (skip) return send({ type: 'skipped', id: m.id });
      const t0 = performance.now(),
        words = await readRegion(
          models!,
          { data: new Uint8ClampedArray(m.rgba), width: m.width, height: m.height },
          m.frame,
          m.limits,
        );
      send({ type: 'words', id: m.id, words, ms: performance.now() - t0 });
    })
    .catch((err) =>
      send({ type: 'error', id: m.type === 'read' ? m.id : null, message: String((err as Error)?.message || err) }),
    );
};
