import { create, fromBinary, toBinary } from '@bufbuild/protobuf';
import { Code, ConnectError, createClient, type Client, type Transport } from '@connectrpc/connect';
import { createGrpcWebTransport } from '@connectrpc/connect-web';
import { Engine, MetaSchema, type PlanRequest } from './gen/kante/v1/engine_pb.js';

export interface EngineRpc { client: Client<typeof Engine>; errorOf: (e: unknown) => RpcFailure; local: LocalSide | null }
export interface RpcFailure { code: Code; codeName: string; rawMessage: string; message: string }
/** `alone`: the last answer was made here without the server: by the timetable, without delays. */
export interface LocalSide { ready: () => boolean; alone: () => boolean; start: () => void }
/** What the worker (engine-worker.ts) is asked, and what it says. */
export type EngineAsk =
  | { type: 'start'; server: string; wasm: string }
  | { type: 'meta'; meta: Uint8Array }
  /** `alone`: the server does not answer. */
  | { type: 'ask'; id: number; method: string; request: Uint8Array; alone: boolean }
  | { type: 'abort'; id: number };
export type EngineSaid =
  | { type: 'ready'; feed: string; meta?: Uint8Array } | { type: 'off'; why: string }
  | { type: 'answer'; id: number; done?: Uint8Array; code?: string; message?: string; live: boolean; ms: number };
export interface WorkerLike { postMessage(m: EngineAsk): void; onmessage: ((e: { data: EngineSaid }) => void) | null; onerror: ((e: never) => void) | null }

export const engineRpc = (baseUrl: string, fetch: typeof globalThis.fetch, worker?: (() => WorkerLike | null) | null, wasm = '', onAlone = () => {}, onReady = () => {}): EngineRpc => {
  const server = createGrpcWebTransport({ baseUrl, useBinaryFormat: true, fetch }), both = worker ? withLocal(server, baseUrl, worker, wasm, onAlone, onReady) : null;
  return {
    client: createClient(Engine, both?.transport ?? server), local: both,
    errorOf: (e) => {
      const err = ConnectError.from(e);
      return { code: err.code, codeName: Code[err.code], rawMessage: err.rawMessage, message: err.message };
    },
  };
};

/** How long the browser, then the server is waited for while the other could answer instead: together less than `call()` (engine.ts) waits. */
const WAIT_MS: Record<string, [here: number, server: number]> = {
  Plan: [6000, 7000], PlanWalk: [3500, 3500], Reach: [3500, 3500], Departures: [3500, 3500], GetTrip: [3500, 3500], Reverse: [1400, 1200], Search: [0, 1800], GetMeta: [0, 3000],
};
/** A trip through several places takes the server long, too. */
const serverMs = (method: string, req: object) => (method === 'Plan' ? [7000, 12e3][(req as PlanRequest).via.length] ?? 22e3 : WAIT_MS[method]?.[1]);
/** Better on the server while it answers: it knows more words, and a trip through several places takes many searches. */
const serversOwn = (method: string, req: object) => method === 'Search' || (method === 'Plan' && !!(req as PlanRequest).via.length);
/** No answer, rather than one that says no. */
const gone = (e: unknown) => [Code.Unavailable, Code.Unknown, Code.DeadlineExceeded, Code.Internal].includes(ConnectError.from(e).code);
const DOWN_MS = 30e3, TOO_SLOW = 2;

/** Questions the browser can answer itself (engine-worker.ts) are answered there; whenever it cannot, by the server, and the other way round. */
function withLocal(server: Transport, base: string, open: () => WorkerLike | null, wasm: string, onAlone: () => void, onReady: () => void): LocalSide & { transport: Transport } {
  let worker: WorkerLike | null = null, started = false, ready = false, alone = false, downAt = -Infinity, slow = 0, ids = 0, meta: Uint8Array | undefined;
  const waiting = new Map<number, (a: EngineSaid & { type: 'answer' }) => void>();
  const none = (id: number) => ({ type: 'answer', id, live: false, ms: 0 }) as const;
  const over = () => {
    ready = false;
    for (const [id, done] of [...waiting]) done(none(id));
  };
  const tell = (m: EngineAsk) => worker!.postMessage(m);
  const start = () => {
    if (started) return;
    started = true;
    try { worker = open(); } catch { worker = null; }
    if (!worker) return;
    worker.onerror = over;
    worker.onmessage = ({ data: m }) => {
      if (m.type === 'answer') waiting.get(m.id)?.(m);
      else if (m.type === 'off') (over(), console.info('Engine in the browser: not used;', m.why));
      else {
        [ready, meta] = [true, meta ?? m.meta];
        onReady();
      }
    };
    tell({ type: 'start', server: base, wasm });
  };
  const askHere = (method: string, request: Uint8Array, isAlone: boolean, signal: AbortSignal | undefined, ms: number) =>
    new Promise<EngineSaid & { type: 'answer' }>((ok) => {
      const id = ++ids, stop = () => (tell({ type: 'abort', id }), done(none(id)));
      const timer = setTimeout(() => (slow++, stop()), ms);
      const done = (a: EngineSaid & { type: 'answer' }) => (clearTimeout(timer), signal?.removeEventListener('abort', stop), waiting.delete(id), ok(a));
      waiting.set(id, done);
      if (signal?.aborted) return stop();
      signal?.addEventListener('abort', stop, { once: true });
      tell({ type: 'ask', id, method, request, alone: isAlone });
    });
  const transport: Transport = {
    stream: (...a) => server.stream(...a),
    async unary(method, signal, timeoutMs, header, input, context) {
      const down = () => performance.now() - downAt < DOWN_MS, [hereMs, thereMs] = WAIT_MS[method.name] ?? [0, 0], here = !!thereMs && method.name !== 'GetMeta', full = create(method.input, input), request = here ? toBinary(method.input, full) : null;
      const answer = (message: Uint8Array) => ({ stream: false as const, service: method.parent, method, header: new Headers(), trailer: new Headers(), message: fromBinary(method.output, message) });
      const local = async (isAlone: boolean, ms: number) => {
        const a = await askHere(method.name, request!, isAlone, signal, ms);
        if (signal?.aborted) throw new ConnectError('stopped', Code.Canceled);
        if (a.done || a.code) {
          const was = alone;
          alone = !a.live;
          if (alone && !was) onAlone();
        }
        if (a.code) throw new ConnectError(a.message ?? '', Code[a.code as keyof typeof Code]);
        return a.done ? answer(a.done) : null;
      };
      if (here && ready && (down() || (slow < TOO_SLOW && !serversOwn(method.name, full)))) {
        const a = await local(down(), down() ? hereMs + thereMs : hereMs);
        if (a) return a;
      }
      // While the browser could answer instead, the server is not waited for as long.
      const late = new AbortController(), giveUp = () => late.abort(signal?.reason), timer = ready && (here || (thereMs && meta)) ? setTimeout(giveUp, serverMs(method.name, full)) : undefined;
      if (signal?.aborted) giveUp();
      signal?.addEventListener('abort', giveUp, { once: true });
      try {
        const a = await server.unary(method, late.signal, timeoutMs, header, input, context);
        [downAt, alone] = [-Infinity, false];
        if (method.name === 'GetMeta' && worker) tell({ type: 'meta', meta: meta = toBinary(method.output, a.message) });
        return a;
      } catch (e) {
        if (signal?.aborted || !ready || !(late.signal.aborted || gone(e))) throw e;
        // (formations are fetched elsewhere by the server: that they are not to be had says nothing of itself)
        if (thereMs) downAt = performance.now();
        const a = here ? await local(true, 60e3) : null;
        if (a) return a;
        if (method.name === 'GetMeta' && meta) return answer(toBinary(MetaSchema, without(meta)));
        throw e;
      } finally {
        clearTimeout(timer);
        signal?.removeEventListener('abort', giveUp);
      }
    },
  };
  return { transport, start, ready: () => ready, alone: () => ready && alone };
}
/** Features that are the server's alone. */
const SERVERS = new Set(['stream', 'due', 'match', 'identify', 'formation', 'formation-stops', 'search-tags']);
/** What the server said of itself last, less what only it can do. */
function without(meta: Uint8Array) {
  const m = fromBinary(MetaSchema, meta);
  return Object.assign(m, { features: m.features.filter((f) => !SERVERS.has(f)), realtime: undefined });
}
