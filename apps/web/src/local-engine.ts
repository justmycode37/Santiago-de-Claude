// Does what goes on round the engine as its session says (engine/rust/crates/client/src/session.rs): in a worker of the page (engine-worker.ts), and in
// node for the comparisons (engine/client/).

/** What is to be done; `kind` says what the others are (`task` in engine/rust/crates/client/src/lib.rs). */
export interface Task {
  kind: string;
  id: number;
  ms?: number;
  text: string;
  etag: string;
  /**
   * Of a refusal. With `none`: `Later`, not ready yet and worth asking again; `PathsLater`, only the footpaths for few stairs and none are still to come;
   * `PathsHeld`, those are missing and are not being loaded now. With `done`: `Late` where the live data did not come in time, or the server did not answer.
   */
  code: string;
  live: boolean;
  /** Where it is closed: worth another try before long. */
  soon: boolean;
  data?: Uint8Array;
  free(): void;
}
export interface Session {
  front(on: boolean, now: number): void;
  ask(id: number, method: string, request: Uint8Array, alone: boolean, now: number): void;
  prepare(request: Uint8Array, wakes: boolean, now: number): void;
  cancel(id: number, now: number): void;
  room(memory: boolean, storage: boolean): void;
  got(id: number, status: number, data: Uint8Array, etag: string, date: number, came: number, now: number): void;
  next(now: number): Task;
}
export interface Program {
  default(from: { module_or_path: unknown }): Promise<{ memory: WebAssembly.Memory }>;
  Session: new (noted: string | undefined, again: boolean, now: number) => Session;
}
/** What came of a file: `status` 0 when nothing did. `date`: the server's clock then (unix s), `came`: this one's (`clock`). */
export interface Got {
  status: number;
  data?: Uint8Array;
  etag?: string;
  date?: number;
  came?: number;
}
export interface App {
  get(path: string, pauseMs: number, etag: string): Promise<Got>;
  /** Disk only. An absent reader or a failed read is a miss, never a reason to call get. */
  kept?(path: string): Promise<Got>;
  /** Everything else that a `Task` may say: answers, what is to be kept, whether it is open. */
  told(task: Task): void;
  /** What went wrong is of the program: it is not to be used any more. */
  crashed(e: unknown): void;
  clock?: () => number;
  timers?: Pick<typeof globalThis, 'setTimeout' | 'clearTimeout'>;
}

/** Goes on while the device sleeps, as performance.now() may not, and never back, as Date.now() may. */
export const steadyClock = () => {
  let [at, date, ms] = [Date.now(), Date.now(), performance.now()];
  return () => {
    const [d, m] = [Date.now(), performance.now()];
    at += Math.max(d - date, m - ms);
    [date, ms] = [d, m];
    return Math.round(at);
  };
};

export function runEngine(
  session: Session,
  { get, kept, told, crashed, clock = steadyClock(), timers = globalThis }: App,
) {
  let timer: ReturnType<typeof setTimeout> | undefined,
    isGoing = false,
    isOver = false;
  /** After what the worker is told meanwhile. (A timer would wait for 4 ms.) */
  const later = new MessageChannel();
  later.port1.onmessage = () => ((isGoing = false), say(() => {}));
  const goOn = () => isGoing || ((isGoing = true), later.port2.postMessage(0));
  async function read(kind: 'kept' | 'get', path: string, ms: number | undefined, etag: string): Promise<Got> {
    if (kind === 'kept') return kept ? kept(path) : { status: 0 };
    return get(path, ms!, etag);
  }
  function go() {
    timers.clearTimeout(timer);
    while (!isOver) {
      const task = session.next(clock());
      const { kind, id, ms, text, etag } = task;
      if (kind === 'more') goOn();
      else if (kind === 'wait') {
        if (ms != null) timer = timers.setTimeout(say, ms - clock(), () => {});
      } else if (kind === 'room') session.room(true, true);
      else if (kind === 'get' || kind === 'kept')
        void read(kind, text, ms, etag)
          .catch((): Got => ({ status: 0 }))
          .then(({ status, data = new Uint8Array(), etag = '', date = 0, came = clock() }) =>
            say(() => session.got(id, status, data, etag, date, came, clock())),
          );
      else told(task);
      task.free();
      if (kind === 'more' || kind === 'wait') return;
    }
  }
  /** Tells it something, and does what follows from that. */
  function say(what: () => void) {
    if (isOver) return;
    try {
      what();
      if (!isGoing) go();
    } catch (e) {
      close();
      crashed(e);
    }
  }
  function close() {
    isOver = true;
    timers.clearTimeout(timer);
    later.port1.close();
  }
  return { say, close, clock };
}
