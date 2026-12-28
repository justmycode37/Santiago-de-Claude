// Shared PP-OCR reader: runs ppocr-worker.ts off the main thread, falling back to the page thread.
import {
  PPOCR_CACHE,
  fetchModels,
  openModels,
  readRegion,
  type OcrFrame,
  type OcrImage,
  type OcrLimits,
  type OcrRuntime,
  type OcrWord,
} from './ppocr.ts';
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
const STUCK_MS = 60_000,
  abortErr = () => new DOMException('The reading was given up', 'AbortError');
function mkReader(
  where: OcrReader['where'],
  isBroken: () => boolean,
  run: OcrReader['read'],
  onRelease: () => void,
): OcrReader {
  let released = false;
  return {
    where,
    get broken() {
      return isBroken();
    },
    read: (img, frame, limits, signal) =>
      released || isBroken()
        ? Promise.reject(new Error(released ? 'reader released' : 'reader broken'))
        : signal?.aborted
          ? Promise.reject(abortErr())
          : run(img, frame, limits, signal),
    release: () => {
      if (!released && (released = true)) onRelease();
    },
  };
}
export async function openOcrReader(
  pageRuntime: () => Promise<OcrRuntime>,
  opening: (on: boolean) => void = () => {},
): Promise<OcrReader> {
  const cache = typeof caches !== 'undefined' ? await caches.open(PPOCR_CACHE).catch(() => null) : null,
    bytes = await fetchModels(undefined, cache);
  opening(true);
  try {
    if (typeof __PPOCR_WORKER__ === 'string' && typeof Worker === 'function')
      try {
        return await workerReader(bytes);
      } catch (err) {
        console.warn('PP-OCR: no worker, reading on the page', err);
      }
    const m = await openModels(await pageRuntime(), bytes.det.byteLength ? bytes : await fetchModels(undefined, cache));
    return mkReader(
      'page',
      () => false,
      (img, frame, limits) => readRegion(m, img, frame, limits),
      () => ([m.det, m.rec] as Array<{ release?: () => Promise<void> }>).forEach((s) => s.release?.().catch(() => {})),
    );
  } finally {
    opening(false);
  }
}
const workerReader = (bytes: { det: ArrayBuffer; rec: ArrayBuffer }) =>
  new Promise<OcrReader>((resolve, reject) => {
    const worker = new Worker(new URL(__PPOCR_WORKER__!, document.baseURI)),
      waiting = new Map<number, (err: Error | null, w?: OcrWord[]) => void>();
    const ask = (a: PpocrAsk, transfer: Transferable[] = []) => worker.postMessage(a, transfer);
    let nextId = 0,
      broken = false;
    const fail = (e: Error) => {
      clearTimeout(starting);
      broken = true;
      worker.terminate();
      waiting.forEach((done) => done(e));
      waiting.clear();
      reject(e);
    };
    const starting = setTimeout(() => fail(new Error('PP-OCR worker did not start')), STUCK_MS);
    const reader = mkReader(
      'worker',
      () => broken,
      (img, frame, limits, signal) =>
        new Promise<OcrWord[]>((res, rej) => {
          const id = ++nextId,
            d = img.data,
            rgba = (
              d.byteOffset === 0 && d.byteLength === d.buffer.byteLength ? d.buffer : d.slice().buffer
            ) as ArrayBuffer;
          const timer = setTimeout(() => waiting.has(id) && fail(new Error('PP-OCR worker stuck')), STUCK_MS);
          const finish = (err: Error | null, w?: OcrWord[]) => {
            clearTimeout(timer);
            signal?.removeEventListener('abort', onAbort);
            err ? rej(err) : res(w!);
          };
          const onAbort = () => {
            if (!waiting.delete(id)) return;
            ask({ type: 'cancel', id });
            finish(abortErr());
          };
          waiting.set(id, finish);
          signal?.addEventListener('abort', onAbort);
          ask({ type: 'read', id, rgba, width: img.width, height: img.height, frame, limits }, [rgba]);
        }),
      () => fail(new Error('reader released')),
    );
    worker.onmessage = ({ data: a }: MessageEvent<PpocrAnswer>) => {
      if (a.type === 'ready') {
        clearTimeout(starting);
        return resolve(reader);
      }
      if (a.id == null) return void (a.type === 'error' && fail(new Error(a.message)));
      const done = waiting.get(a.id);
      if (done && waiting.delete(a.id))
        done(
          a.type === 'words' ? null : a.type === 'skipped' ? abortErr() : new Error(a.message),
          a.type === 'words' ? a.words : undefined,
        );
    };
    worker.onerror = (e) => {
      e.preventDefault();
      fail(new Error(e.message || 'PP-OCR worker failed'));
    };
    ask(
      {
        type: 'init',
        ortDist: ortDist(),
        threads: self.crossOriginIsolated ? Math.min(4, navigator.hardwareConcurrency || 2) : 1,
        ...bytes,
      },
      [bytes.det, bytes.rec],
    );
  });
export { pictureTime } from './ppocr.ts';
