// The page's PP-OCR reader: the models of ppocr.ts in a worker (src/ppocr-worker.ts), so reading a picture never holds
// up the page's thread (the camera view, the map). One reader serves the AR camera's displays and Scan's signs: one
// copy of the models, one reading at a time, in the order asked. The page fetches the models (Cache Storage
// PPOCR_CACHE, checked against their SHA-256: fetchModels()) and hands their bytes over. Without a worker (it cannot
// be made, or onnxruntime cannot start in it) the models open on the page instead: the same readings, less smooth.
import { PPOCR_CACHE, fetchModels, openModels, readRegion, type OcrImage, type OcrLimits, type OcrModels, type OcrRuntime, type OcrWord } from './ppocr.ts';
import { ortDist } from './util.ts';
import type { PpocrAnswer, PpocrAsk } from './ppocr-worker.ts';

/** The worker's file (dist/ppocr-worker-<hash>.js, scripts/build.mts); undefined where there is no build (Node). */
declare const __PPOCR_WORKER__: string | undefined;

/** Where the reading region sits in the whole camera picture (readRegion()'s `frame`). */
export type OcrFrame = { width: number; height: number; x: number; y: number };
export interface OcrReader {
  /** 'worker', or 'page' when no worker could run them. */
  readonly where: 'worker' | 'page';
  /** The reader stopped working (its worker failed, or a reading took over a minute): open another. */
  readonly broken: boolean;
  /** Read the text in `img` (readRegion()). Its pixels move to the worker: `img.data` is empty afterwards. `signal`:
   *  given up on, the promise rejects at once (AbortError) and the reading is skipped if it has not started. */
  read(img: OcrImage, frame?: OcrFrame, limits?: Partial<OcrLimits>, signal?: AbortSignal): Promise<OcrWord[]>;
  /** Free the models (the worker ends). Readings still waiting reject. */
  release(): void;
}

/** A reading that has not answered after this long means the worker is stuck: it ends, and the reader is broken. */
const STUCK_MS = 60_000;

/**
 * Open a reader. `pageRuntime`: onnxruntime-web on the page (window.ort), only asked for when the worker cannot run.
 * `opening`: told when the models start and finish opening (the AR camera does not time its detector meanwhile).
 * Rejects when the models cannot be fetched or opened anywhere.
 */
export async function openOcrReader(pageRuntime: () => Promise<OcrRuntime>, opening: (on: boolean) => void = () => {}): Promise<OcrReader> {
  let cache: Cache | null = null;
  try { cache = await caches.open(PPOCR_CACHE); } catch (e) { /* no Cache Storage */ }
  const bytes = await fetchModels(undefined, cache);
  opening(true);
  try {
    if (typeof __PPOCR_WORKER__ === 'string' && typeof Worker === 'function') {
      try { return await workerReader(bytes); } catch (err) { console.warn('PP-OCR: no worker, reading on the page', err); }
    }
    // (the bytes moved to the worker: fetched again, from the cache)
    const m = await openModels(await pageRuntime(), bytes.det.byteLength ? bytes : await fetchModels(undefined, cache));
    return pageReader(m);
  } finally { opening(false); }
}

const abortError = () => new DOMException('The reading was given up', 'AbortError');

function workerReader(bytes: { det: ArrayBuffer; rec: ArrayBuffer }): Promise<OcrReader> {
  const worker = new Worker(new URL(__PPOCR_WORKER__!, document.baseURI));
  const ask = (a: PpocrAsk, transfer: Transferable[] = []) => worker.postMessage(a, transfer);
  const waiting = new Map<number, { resolve(w: OcrWord[]): void; reject(e: Error): void }>();
  let nextId = 0, broken = false, released = false;
  const fail = (e: Error) => {
    broken = true;
    worker.terminate();
    for (const p of waiting.values()) p.reject(e);
    waiting.clear();
  };
  const reader: OcrReader = {
    where: 'worker',
    get broken() { return broken; },
    read(img, frame, limits, signal) {
      if (broken || released) return Promise.reject(new Error(released ? 'reader released' : 'reader broken'));
      if (signal?.aborted) return Promise.reject(abortError());
      const id = ++nextId;
      return new Promise<OcrWord[]>((resolve, reject) => {
        const timer = setTimeout(() => { if (waiting.has(id)) fail(new Error('PP-OCR worker stuck')); }, STUCK_MS);
        const onAbort = () => { if (waiting.delete(id)) { clearTimeout(timer); ask({ type: 'cancel', id }); reject(abortError()); } };
        const done = () => { clearTimeout(timer); signal?.removeEventListener('abort', onAbort); };
        waiting.set(id, { resolve: (w) => { done(); resolve(w); }, reject: (e) => { done(); reject(e); } });
        signal?.addEventListener('abort', onAbort);
        // the pixels move (no copy); a view on part of a buffer is copied first
        const d = img.data;
        const rgba = d.byteOffset === 0 && d.byteLength === d.buffer.byteLength ? d.buffer as ArrayBuffer : d.slice().buffer as ArrayBuffer;
        ask({ type: 'read', id, rgba, width: img.width, height: img.height, frame, limits }, [rgba]);
      });
    },
    release() {
      if (released) return;
      released = true;
      fail(new Error('reader released'));
    },
  };
  return new Promise<OcrReader>((resolve, reject) => {
    // a worker that never says it is ready (onnxruntime or a model hanging as it opens): ended, and the page reads
    const starting = setTimeout(() => { const err = new Error('PP-OCR worker did not start'); fail(err); reject(err); }, STUCK_MS);
    worker.onmessage = (e: MessageEvent<PpocrAnswer>) => {
      const a = e.data;
      if (a.type === 'ready') { clearTimeout(starting); resolve(reader); return; }
      if (a.type === 'error' && a.id == null) { clearTimeout(starting); worker.terminate(); reject(new Error(a.message)); return; }
      if (a.id == null) return;
      const p = waiting.get(a.id);
      if (!p) return; // given up on meanwhile
      waiting.delete(a.id);
      if (a.type === 'words') p.resolve(a.words);
      else if (a.type === 'skipped') p.reject(abortError());
      else p.reject(new Error(a.message));
    };
    // before it is ready: no worker (a blocked script, no WebAssembly in workers); after: it crashed
    worker.onerror = (e) => { e.preventDefault(); clearTimeout(starting); const err = new Error(e.message || 'PP-OCR worker failed'); fail(err); reject(err); };
    const threads = self.crossOriginIsolated ? Math.min(4, navigator.hardwareConcurrency || 2) : 1;
    ask({ type: 'init', ortDist: ortDist(), threads, det: bytes.det, rec: bytes.rec }, [bytes.det, bytes.rec]);
  });
}

function pageReader(m: OcrModels): OcrReader {
  let released = false;
  return {
    where: 'page',
    broken: false,
    async read(img, frame, limits, signal) {
      if (released) throw new Error('reader released');
      if (signal?.aborted) throw abortError();
      return readRegion(m, img, frame, limits);
    },
    release() {
      if (released) return;
      released = true;
      for (const s of [m.det, m.rec] as Array<{ release?: () => Promise<void> }>) if (s.release) s.release().catch(() => {});
    },
  };
}
