// The engine in the browser (kante/engine/crates/client): loads what a question needs, and asks again until nothing is
// missing. Runs in a worker (engine-worker.ts), and in node for the comparisons (kante/client/).
export interface Program {
  new (base: Uint8Array): {
    ask(method: string, request: Uint8Array): { done?: Uint8Array; wants?: string[]; code?: string; message?: string; free(): void };
    add(name: string, data?: Uint8Array): void; live(data?: Uint8Array, now?: number): void; giveUp(): void;
    feed(): string; trips(): string; free(): void;
  };
  format(): number;
}
export interface Sources {
  /** The bytes of a file of the release. */
  file: (name: string, signal?: AbortSignal) => Promise<Uint8Array>;
  /** Of one of the server's live files (`profiles`, `occupancy/<day>`); null: there is none. */
  live: (name: string, signal?: AbortSignal) => Promise<Uint8Array | null>;
  /** This one could not be read: not to be kept. */
  broken?: (name: string) => void;
}
export interface Told { engine: number; load: number; rounds: number; files: number }
/** The response, or a refusal, or `elsewhere`: only the server can answer this. */
export type Answer = { t: Told } & ({ done: Uint8Array } | { code: string; message: string } | { elsewhere: true });
export type LocalEngine = ReturnType<typeof openEngine>;
const AT_ONCE = 24, ROUNDS = 40;

export function openEngine(Kante: Program, base: Uint8Array, { file, live, broken }: Sources) {
  const kante = new Kante(base), stats = { asked: 0, rounds: 0, files: 0, bytes: 0 };
  let turn: Promise<unknown> = Promise.resolve();
  /** One at a time: the engine has one set of loaded pieces. */
  const inTurn = <T>(f: () => T | Promise<T>): Promise<T> => {
    const mine = turn.then(f);
    turn = mine.catch(() => {});
    return mine;
  };
  async function load(names: string[], signal: AbortSignal | undefined): Promise<void> {
    const queue = [...names], got = new Map<string, Uint8Array | null>();
    await Promise.all(Array.from({ length: Math.min(AT_ONCE, names.length) }, async () => {
      for (let name; (name = queue.pop()); ) {
        signal?.throwIfAborted();
        const ofNow = /^(live|occupancy)\//.test(name), data = await (ofNow ? live(name.replace('live/', ''), signal) : file(name, signal));
        [stats.files, stats.bytes] = [stats.files + 1, stats.bytes + (data?.length ?? 0)];
        got.set(name, data);
      }
    }));
    for (const name of names) try { kante.add(name, got.get(name) ?? undefined); } catch (e) { throw (broken?.(name), e); }
  }
  async function one(method: string, request: Uint8Array, signal?: AbortSignal, loading = signal): Promise<Answer> {
    const t: Told = { engine: 0, load: 0, rounds: 0, files: 0 };
    stats.asked++;
    try {
      while (t.rounds < ROUNDS) {
        signal?.throwIfAborted();
        const t0 = performance.now(), reply = kante.ask(method, request), { done, wants, code, message } = reply, t1 = performance.now();
        reply.free();
        [t.engine, t.rounds, stats.rounds] = [t.engine + t1 - t0, t.rounds + 1, stats.rounds + 1];
        if (done) return { done, t };
        if (code) return { code, message: message ?? '', t };
        if (!wants || wants.includes('server')) return (kante.giveUp(), { elsewhere: true, t });
        t.files += wants.length;
        await load(wants, loading);
        t.load += performance.now() - t1;
      }
      throw new Error('too many rounds');
    } catch (e) {
      kante.giveUp();
      throw e;
    }
  }
  return {
    stats, feed: kante.feed(), trips: kante.trips(),
    /** Live data from the server, and its clock, in seconds. Null: from here on the timetable alone. Rejects if it is of another timetable. */
    setLive: (data: Uint8Array | null, now?: number) => inTurn(() => kante.live(data ?? undefined, now)),
    ask: (method: string, request: Uint8Array, signal?: AbortSignal) => inTurn(() => one(method, request, signal)),
    /** Loads and works out ahead what a trip from or to the places of a `PlanRequest` needs. Stopped between two steps only: what is on its way is of use to the question it makes room for. */
    prepare: (request: Uint8Array, signal?: AbortSignal) => inTurn(async () => void (!signal?.aborted && await one('Prepare', request, signal, undefined))),
    close: () => inTurn(() => kante.free()),
  };
}
