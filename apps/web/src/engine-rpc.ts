import { startupSessions } from './startup-policy.ts';
import { LOCAL_PLAN_MS, LOCAL_QUERY_MS, OPENING_MS, REOPEN_PLAN_MS } from './engine-policy.ts';
import { create, fromBinary, toBinary, type MessageInitShape } from '@bufbuild/protobuf';
import { base64Decode, base64Encode } from '@bufbuild/protobuf/wire';
import {
  Code,
  ConnectError,
  createClient,
  createContextKey,
  createContextValues,
  type CallOptions,
  type Client,
} from '@connectrpc/connect';
import { createGrpcWebTransport } from '@connectrpc/connect-web';
import {
  AroundRequestSchema,
  Engine,
  LocalEngine,
  MetaSchema,
  PlanRequestSchema,
  VehiclesRequestSchema,
} from './gen/kante/v1/engine_pb.js';
type SessionClient = Client<typeof LocalEngine>;
export interface EngineRpc {
  client: Client<typeof Engine> & SessionClient;
  liveTrip: SessionClient['getTrip'];
  /** What only the shared rules read, as it comes (base64). The question for live times is theirs too. */
  refresh: (question: string, o?: CallOptions) => Promise<string>;
  around: (q: MessageInitShape<typeof AroundRequestSchema>, o?: CallOptions) => Promise<string>;
  /** What only the map reads: the question is its own, but for the time. */
  vehiclesOf: (question: Uint8Array, t?: number, o?: CallOptions) => Promise<Uint8Array>;
  errorOf: (e: unknown) => RpcFailure;
  local: LocalSide | null;
}
export interface RpcFailure {
  code: Code;
  codeName: string;
  rawMessage: string;
  message: string;
}
/** `alone`: the last answer used the timetable without live delays. */
export interface LocalSide {
  /** `on`: it is there or being got ready. */
  on: () => boolean;
  ready: () => boolean;
  alone: () => boolean;
  start: () => void;
  /** The device has a connection again. */
  online: () => void;
  /** What the engine said of itself is what it said another time: the server did not answer. */
  metaKept: () => boolean;
  /** A trip from or to these places is likely to be asked for next: what it needs is loaded. */
  prepare: (trip: MessageInitShape<typeof PlanRequestSchema>) => void;
}
/** What the worker (engine-worker.ts) is asked, and what it says. */
export type EngineAsk =
  /** `again`: in the place of another one, with the files that one kept. */
  | { type: 'start'; server: string; wasm: string; again?: boolean }
  | { type: 'meta'; meta: Uint8Array }
  | { type: 'ask'; id: number; method: string; request: Uint8Array }
  | { type: 'prepare'; request: Uint8Array }
  | { type: 'abort'; id: number };
export type EngineSaid =
  | { type: 'ready'; meta?: Uint8Array }
  /** It has ended; `isSoon`: worth another try before long. */
  | { type: 'off'; why: string; isSoon: boolean }
  /** The program crashed: another one is to be started, but not asked the same. */
  | { type: 'broke' }
  /** It has done: another one is to be started in its place, and asked what this one has not answered. */
  | { type: 'anew' }
  | {
      type: 'answer';
      id: number;
      done?: Uint8Array;
      code?: string;
      message?: string;
      /** Not ready yet: the timetable is still to come. */
      later?: boolean;
      live: boolean;
    };
export interface WorkerLike {
  postMessage(m: EngineAsk): void;
  onmessage: ((e: { data: EngineSaid }) => void) | null;
  onerror: ((e: never) => void) | null;
}

function bytesOf(reply: EngineSaid & { type: 'answer' }, signal: AbortSignal | undefined, liveOnly: boolean) {
  if (signal?.aborted) throw new ConnectError('stopped', Code.Canceled);
  if (reply.later) throw notReady();
  if (reply.code) throw new ConnectError(reply.message ?? '', Code[reply.code as keyof typeof Code]);
  if (!reply.done || (!reply.live && liveOnly)) throw new ConnectError('No local answer', Code.Unavailable);
  return reply.done;
}

export const engineRpc = (
  baseUrl: string,
  fetch: typeof globalThis.fetch,
  worker?: (() => WorkerLike | null) | null,
  wasm = '',
  onAlone = () => {},
  onReady = () => {},
): EngineRpc => {
  // Only the remote service descriptor can issue HTTP requests. Session queries never
  // pass through that transport, even while opening, after a crash or without rules.
  const remote = createClient(Engine, createGrpcWebTransport({ baseUrl, useBinaryFormat: true, fetch }));
  const local = worker ? session(baseUrl, worker, wasm, onAlone, onReady) : null;
  async function sent(name: string, bytes: Uint8Array, signal?: AbortSignal, timeoutMs?: number, needsLive = false) {
    if (!local) throw new ConnectError('Local engine unavailable', Code.Unavailable);
    const reply = await local.ask(name, bytes, signal, timeoutMs ?? (name === 'Plan' ? LOCAL_PLAN_MS : LOCAL_QUERY_MS));
    const answer = bytesOf(reply, signal, !!startupSessions.get(name)?.live || needsLive);
    if (name !== 'Search') local.live(reply.live);
    return answer;
  }
  const queries = createClient(LocalEngine, {
    stream() {
      throw new ConnectError('Unsupported operation', Code.Unimplemented);
    },
    async unary(method, signal, timeoutMs, _header, input, context) {
      const bytes = toBinary(method.input, create(method.input, input));
      const answer = await sent(method.name, bytes, signal, timeoutMs, !!context?.get(LIVE_ONLY));
      const message = fromBinary(method.output, answer);
      return {
        stream: false,
        service: method.parent,
        method,
        header: new Headers(),
        trailer: new Headers(),
        message,
      };
    },
  });
  return {
    client: {
      ...queries,
      ...remote,
      getMeta: (r, o) => (local ? local.metadata(remote, r, o) : remote.getMeta(r, o)),
    },
    liveTrip: (r, o) => queries.getTrip(r, liveOnly(o)),
    refresh: async (question, o) =>
      base64Encode(await sent('Refresh', base64Decode(question), o?.signal, o?.timeoutMs)),
    around: async (q, o) => {
      const question = toBinary(AroundRequestSchema, create(AroundRequestSchema, q));
      return base64Encode(await sent('Around', question, o?.signal, o?.timeoutMs));
    },
    vehiclesOf: (question, t, o) => {
      const q = Object.assign(fromBinary(VehiclesRequestSchema, question), { t });
      return sent('Vehicles', toBinary(VehiclesRequestSchema, q), o?.signal, o?.timeoutMs);
    },
    local,
    errorOf: (e) => {
      const err = ConnectError.from(e);
      return { code: err.code, codeName: Code[err.code], rawMessage: err.rawMessage, message: err.message };
    },
  };
};

/** A request can be retried once the data finish loading. */
const notReady = () => new ConnectError('not ready yet', Code.Aborted);
const LATE_META_MS = 3000,
  /** Retry a temporary failure when a new request arrives. */
  RETRY_OPEN_MS = 5000;
const LIVE_ONLY = createContextKey(false),
  liveOnly = (o?: CallOptions): CallOptions => ({ ...o, contextValues: createContextValues().set(LIVE_ONLY, true) });
/** No answer, rather than one that says no: also when it has too much to do. */
const gone = (e: unknown) =>
  ![Code.InvalidArgument, Code.NotFound, Code.FailedPrecondition, Code.OutOfRange].includes(ConnectError.from(e).code);
/** Where it could not be opened, it is tried again with a question after this; and when it broke twice within `BREAKS_MS`. */
const SOON_AGAIN_MS = 60e3,
  AGAIN_MS = 30 * 60e3,
  BREAKS_MS = 10 * 60e3;

function session(base: string, open: () => WorkerLike | null, wasm: string, onAlone: () => void, onReady: () => void) {
  let worker: WorkerLike | null = null,
    started = false,
    ready = false,
    offTill = 0,
    offAt = 0,
    isSoon = false,
    brokeAt = -Infinity,
    alone = false,
    ids = 0,
    metaKept = false,
    metaAt = -Infinity,
    meta: Uint8Array | undefined,
    next: Parameters<LocalSide['prepare']>[0] | undefined;
  const waiting = new Map<number, { ask: EngineAsk; done: (a: EngineSaid & { type: 'answer' }) => void }>();
  const opening = new Set<() => void>();
  const none = (id: number) => ({ type: 'answer', id, live: false }) as const;
  const noAnswers = () => {
    // (not of the next one what this one ended over)
    for (const [id, { done }] of [...waiting]) done(none(id));
  };
  const over = (ms: number, soon = false) => {
    if (worker) worker.onmessage = worker.onerror = null;
    [ready, worker, offTill, offAt, isSoon] = [false, null, performance.now() + ms, performance.now(), soon];
    opening.forEach((wake) => wake());
    noAnswers();
  };
  const tell = (m: EngineAsk) => {
    try {
      worker?.postMessage(m);
    } catch {
      over(AGAIN_MS);
    }
  };
  const start = () => {
    if (started) return;
    started = true;
    begin();
  };
  const begin = (again = false) => {
    if (worker) worker.onmessage = worker.onerror = null; // (whatever it still says)
    [ready, offTill] = [false, 0];
    try {
      worker = open();
    } catch {
      worker = null;
    }
    if (!worker) return over(Infinity);
    worker.onerror = () => over(AGAIN_MS);
    worker.onmessage = ({ data: m }) => {
      if (m.type === 'answer') waiting.get(m.id)?.done(m);
      else if (m.type === 'anew') begin(true);
      else if (m.type === 'broke') {
        const isAgain = performance.now() - brokeAt < BREAKS_MS;
        brokeAt = performance.now();
        noAnswers();
        isAgain ? over(AGAIN_MS) : begin(true);
      } else if (m.type === 'off')
        over(m.isSoon ? SOON_AGAIN_MS : AGAIN_MS, m.isSoon), console.info('Engine in the browser: not used;', m.why);
      else if (m.type === 'ready') {
        [ready, meta] = [true, meta ?? m.meta];
        opening.forEach((wake) => wake());
        if (next) prepare(next);
        next = undefined;
        onReady();
      }
    };
    tell({ type: 'start', server: base, wasm, again });
    // (the worker before has kept it, unless it ended just then; by now another tab may have a newer one)
    if (meta && !(again && performance.now() - metaAt > 5000)) tell({ type: 'meta', meta });
    for (const { ask } of waiting.values()) tell(ask);
  };
  const askHere = (method: string, request: Uint8Array, signal: AbortSignal | undefined, ms: number) =>
    new Promise<EngineSaid & { type: 'answer' }>((ok) => {
      const id = ++ids,
        stop = () => (tell({ type: 'abort', id }), done(none(id)));
      if (!worker) return ok(none(id));
      const timer = setTimeout(stop, ms);
      const done = (a: EngineSaid & { type: 'answer' }) => (
        clearTimeout(timer), signal?.removeEventListener('abort', stop), waiting.delete(id), ok(a)
      );
      const ask: EngineAsk = { type: 'ask', id, method, request };
      waiting.set(id, { ask, done });
      if (signal?.aborted) return stop();
      signal?.addEventListener('abort', stop, { once: true });
      tell(ask);
    });
  // Opening and answering have independent deadlines. A cancelled question never
  // gets queued for delivery to a later worker.
  async function ask(method: string, request: Uint8Array, signal: AbortSignal | undefined, ms: number) {
    if (!signal?.aborted) {
      if (offTill && performance.now() > (isSoon ? Math.min(offTill, offAt + RETRY_OPEN_MS) : offTill)) begin();
      else start();
      if (worker && !ready)
        await new Promise<void>((resolve) => {
          const wake = () => {
            clearTimeout(timer);
            signal?.removeEventListener('abort', wake);
            opening.delete(wake);
            resolve();
          };
          const timer = setTimeout(wake, method === 'Plan' ? REOPEN_PLAN_MS : OPENING_MS);
          opening.add(wake);
          signal?.addEventListener('abort', wake, { once: true });
        });
    }
    if (signal?.aborted) throw new ConnectError('stopped', Code.Canceled);
    if (worker ? !ready : isSoon) throw notReady();
    if (!worker) throw new ConnectError('Local engine unavailable', Code.Unavailable);
    return askHere(method, request, signal, ms);
  }
  function live(present: boolean) {
    const was = alone;
    alone = !present;
    if (alone && !was) onAlone();
  }
  async function metadata(
    remote: Client<typeof Engine>,
    req: Parameters<typeof remote.getMeta>[0],
    opts?: CallOptions,
  ) {
    const late = until(opts?.signal),
      timer = setTimeout(() => ready && meta && late.stop(), LATE_META_MS);
    try {
      const result = await remote.getMeta(req, { ...opts, signal: late.signal });
      [meta, metaKept, metaAt] = [toBinary(MetaSchema, result), false, performance.now()];
      if (worker) tell({ type: 'meta', meta });
      return result;
    } catch (e) {
      if (opts?.signal?.aborted || !ready || !meta || !(late.signal.aborted || gone(e))) throw e;
      metaKept = true;
      return without(meta);
    } finally {
      clearTimeout(timer);
      late.over();
    }
  }
  const prepare: LocalSide['prepare'] = (trip) => {
    if (!ready) next = trip;
    else tell({ type: 'prepare', request: toBinary(PlanRequestSchema, create(PlanRequestSchema, trip)) });
  };
  return {
    ask,
    metadata,
    live,
    start,
    online: () => {
      if (!worker && isSoon) begin();
    },
    prepare,
    on: () => started && !offTill,
    ready: () => ready,
    alone: () => ready && alone,
    metaKept: () => metaKept,
  };
}
/** A signal that stops with `signal`, or by `stop`. */
function until(signal?: AbortSignal) {
  const c = new AbortController(),
    stop = () => c.abort(signal?.reason);
  if (signal?.aborted) stop();
  signal?.addEventListener('abort', stop, { once: true });
  return { signal: c.signal, stop, over: () => signal?.removeEventListener('abort', stop) };
}
/** What the server said of itself last, less its live data. */
const without = (meta: Uint8Array) => Object.assign(fromBinary(MetaSchema, meta), { realtime: undefined });
