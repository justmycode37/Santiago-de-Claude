// Shared PP-OCR reader: runs ppocr-worker.ts off the main thread, falling back to the page thread.
import { PPOCR_CACHE, fetchModels, openModels, readRegion, type OcrFrame, type OcrImage, type OcrLimits, type OcrModels, type OcrRuntime, type OcrWord } from './ppocr.ts';
import { ortDist } from './util.ts';
import type { PpocrAnswer, PpocrAsk } from './ppocr-worker.ts';

export type { OcrFrame };
declare const __PPOCR_WORKER__: string | undefined;
export interface OcrReader {
  readonly where: 'worker' | 'page';
  readonly broken: boolean;
  read(img: OcrImage, frame?: OcrFrame, limits?: Partial<OcrLimits>, signal?: AbortSignal): Promise<OcrWord[]>;
  release(): void;
}
const STUCK_MS = 60_000, abortErr = () => new DOMException('The reading was given up', 'AbortError');

export async function openOcrReader(pageRuntime: () => Promise<OcrRuntime>, opening: (on: boolean) => void = () => {}): Promise<OcrReader> {
  const cache = typeof caches !== 'undefined' ? await caches.open(PPOCR_CACHE).catch(() => null) : null;
  const bytes = await fetchModels(undefined, cache);
  opening(true);
  try {
    if (typeof __PPOCR_WORKER__ === 'string' && typeof Worker === 'function') {
      try { return await workerReader(bytes); } catch (err) { console.warn('PP-OCR: no worker, reading on the page', err); }
    }
    return pageReader(await openModels(await pageRuntime(), bytes.det.byteLength ? bytes : await fetchModels(undefined, cache)));
  } finally { opening(false); }
}
function workerReader(bytes: { det: ArrayBuffer; rec: ArrayBuffer }): Promise<OcrReader> {
  const worker = new Worker(new URL(__PPOCR_WORKER__!, document.baseURI));
  const ask = (a: PpocrAsk, transfer: Transferable[] = []) => worker.postMessage(a, transfer);
  const waiting = new Map<number, (err: Error | null, w?: OcrWord[]) => void>();
  let nextId = 0, broken = false, released = false;
  const fail = (e: Error) => {
    broken = true;
    worker.terminate();
    waiting.forEach((done) => done(e));
    waiting.clear();
  };
  const reader: OcrReader = {
    where: 'worker',
    get broken() { return broken; },
    read(img, frame, limits, signal) {
      if (broken || released) return Promise.reject(new Error(released ? 'reader released' : 'reader broken'));
      if (signal?.aborted) return Promise.reject(abortErr());
      const id = ++nextId, d = img.data;
      const rgba = (d.byteOffset === 0 && d.byteLength === d.buffer.byteLength ? d.buffer : d.slice().buffer) as ArrayBuffer;
      return new Promise<OcrWord[]>((resolve, reject) => {
        const timer = setTimeout(() => waiting.has(id) && fail(new Error('PP-OCR worker stuck')), STUCK_MS);
        const finish = (err: Error | null, w?: OcrWord[]) => {
          clearTimeout(timer);
          signal?.removeEventListener('abort', onAbort);
          err ? reject(err) : resolve(w!);
        };
        const onAbort = () => {
          if (!waiting.delete(id)) return;
          ask({ type: 'cancel', id });
          finish(abortErr());
        };
        waiting.set(id, finish);
        signal?.addEventListener('abort', onAbort);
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
    const bail = (msg: string) => {
      clearTimeout(starting);
      const err = new Error(msg);
      fail(err);
      reject(err);
    };
    const starting = setTimeout(() => bail('PP-OCR worker did not start'), STUCK_MS);
    worker.onmessage = ({ data: a }: MessageEvent<PpocrAnswer>) => {
      if (a.type === 'ready') return void (clearTimeout(starting), resolve(reader));
      if (a.id == null) return void (a.type === 'error' && bail(a.message));
      const done = waiting.get(a.id);
      if (!done) return;
      waiting.delete(a.id);
      done(a.type === 'words' ? null : a.type === 'skipped' ? abortErr() : new Error(a.message), a.type === 'words' ? a.words : undefined);
    };
    worker.onerror = (e) => {
      e.preventDefault();
      bail(e.message || 'PP-OCR worker failed');
    };
    ask({ type: 'init', ortDist: ortDist(), threads: self.crossOriginIsolated ? Math.min(4, navigator.hardwareConcurrency || 2) : 1, ...bytes }, [bytes.det, bytes.rec]);
  });
}
function pageReader(m: OcrModels): OcrReader {
  let released = false;
  return {
    where: 'page', broken: false,
    async read(img, frame, limits, signal) {
      if (released) throw new Error('reader released');
      if (signal?.aborted) throw abortErr();
      return readRegion(m, img, frame, limits);
    },
    release() {
      if (released) return;
      released = true;
      ([m.det, m.rec] as Array<{ release?: () => Promise<void> }>).forEach((s) => s.release?.().catch(() => {}));
    },
  };
}
