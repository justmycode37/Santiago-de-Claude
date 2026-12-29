// AR's vehicle detector (YOLOX): in a worker of its own (yolox-worker.ts), on the page where no worker can run it.
import { mkSession, yoloxDetectLetterboxed, type OcrRuntime, type OcrSession, type YoloxBox } from './ppocr.ts';
import { ortDist } from './util.ts';
import type { YoloxAnswer, YoloxAsk } from './yolox-worker.ts';
export { YOLOX_MODELS, YOLOX_SIDE, checkYolox } from './ppocr.ts';
declare const __YOLOX_WORKER__: string | undefined;
export interface YoloxHost {
  readonly where: 'worker' | 'page';
  readonly broken: boolean;
  open(model: ArrayBuffer): Promise<void>; // from now on instead of the model before
  detect(rgba: Uint8ClampedArray, r: number, width: number, height: number): Promise<{ found: YoloxBox[]; ms: number }>; // rgba is handed over; ms: the detection alone
  release(): void;
}
type Ask<A = YoloxAsk> = A extends YoloxAsk ? Omit<A, 'id'> : never;
function pageHost(rt: OcrRuntime): YoloxHost {
  let session: (OcrSession & { release?: () => Promise<void> }) | null = null;
  const release = () => void session?.release?.().catch(() => {});
  return {
    where: 'page',
    broken: false,
    release,
    async open(model) {
      release();
      session = await mkSession(rt, model);
    },
    async detect(rgba, r, width, height) {
      const t0 = performance.now(),
        found = await yoloxDetectLetterboxed(rt, session!, rgba, r, width, height);
      return { found, ms: performance.now() - t0 };
    },
  };
}
async function workerHost(): Promise<YoloxHost> {
  const worker = new Worker(new URL(__YOLOX_WORKER__!, document.baseURI)),
    waiting = new Map<number, (a: YoloxAnswer) => void>();
  let nextId = 0,
    broken = '';
  const fail = (why: string) => {
    broken ||= why;
    worker.terminate();
    waiting.forEach((done, id) => done({ id, error: broken }));
  };
  const ask = (a: Ask, seconds = 60, transfer: Transferable[] = []) =>
    new Promise<YoloxAnswer>((resolve, reject) => {
      if (broken) return reject(new Error(broken));
      const id = ++nextId;
      worker.postMessage({ ...a, id }, transfer);
      // Seconds counted, not one timeout: after a phone's sleep that one is over before the worker can answer.
      const timer = setInterval(() => --seconds || fail('YOLOX worker stuck'), 1000);
      waiting.set(id, (m) => {
        clearInterval(timer);
        waiting.delete(id);
        m.error ? reject(new Error(m.error)) : resolve(m);
      });
    });
  worker.onmessage = ({ data: a }: MessageEvent<YoloxAnswer>) => waiting.get(a.id)?.(a);
  worker.onerror = (e) => {
    e.preventDefault();
    fail(e.message || 'YOLOX worker failed');
  };
  const orFail = (e: unknown) => (fail(String(e)), Promise.reject(e));
  await ask({
    type: 'runtime',
    ortDist: ortDist(),
    threads: self.crossOriginIsolated ? Math.min(4, navigator.hardwareConcurrency || 2) : 1,
  }).catch(orFail);
  return {
    where: 'worker',
    get broken() {
      return !!broken;
    },
    release: () => fail('YOLOX worker released'),
    open: async (model) => void (await ask({ type: 'model', model })),
    detect: async (rgba, r, width, height) => {
      const a = await ask({ type: 'detect', rgba: rgba.buffer as ArrayBuffer, r, width, height }, 10, [
        rgba.buffer,
      ]).catch(orFail);
      return { found: a.found!, ms: a.ms! };
    },
  };
}
export async function openYoloxHost(pageRuntime: () => Promise<OcrRuntime>, inWorker = true): Promise<YoloxHost> {
  const onPage = async (why?: unknown) => {
    if (why) console.warn('YOLOX: no worker, detecting on the page', why);
    return pageHost(await pageRuntime());
  };
  let host = await (inWorker && typeof __YOLOX_WORKER__ === 'string' && typeof Worker === 'function'
    ? workerHost().catch(onPage)
    : onPage());
  return {
    get where() {
      return host.where;
    },
    get broken() {
      return host.broken;
    },
    release: () => host.release(),
    detect: (...a) => host.detect(...a),
    async open(model) {
      try {
        return await host.open(model);
      } catch (err) {
        if (host.where === 'page') throw err;
        host.release();
        host = await onPage(err);
        return host.open(model);
      }
    },
  };
}
