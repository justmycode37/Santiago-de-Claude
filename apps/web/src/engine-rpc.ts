import { create, fromBinary, toBinary, type MessageInitShape } from '@bufbuild/protobuf';
import { Code, ConnectError, createClient, type Client, type Transport, type UnaryResponse } from '@connectrpc/connect';
import { createGrpcWebTransport } from '@connectrpc/connect-web';
import { Engine, MetaSchema, PlanRequestSchema, type PlanRequest } from './gen/kante/v1/engine_pb.js';

export interface EngineRpc {
  client: Client<typeof Engine>;
  errorOf: (e: unknown) => RpcFailure;
  local: LocalSide | null;
}
export interface RpcFailure {
  code: Code;
  codeName: string;
  rawMessage: string;
  message: string;
}
/** `alone`: the last answer was made here without the server: by the timetable, without delays. */
export interface LocalSide {
  /** `on`: it is there or being got ready. */
  on: () => boolean;
  ready: () => boolean;
  alone: () => boolean;
  start: () => void;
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
  /** `alone`: the server does not answer. */
  | { type: 'ask'; id: number; method: string; request: Uint8Array; alone: boolean }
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
  /** `noLive`: only by the timetable (`alone`), there is no live data. */
  | {
      type: 'answer';
      id: number;
      done?: Uint8Array;
      code?: string;
      message?: string;
      noLive?: boolean;
      /** Only the server can answer this. */
      elsewhere?: boolean;
      live: boolean;
    };
export interface WorkerLike {
  postMessage(m: EngineAsk): void;
  onmessage: ((e: { data: EngineSaid }) => void) | null;
  onerror: ((e: never) => void) | null;
}

export const engineRpc = (
  baseUrl: string,
  fetch: typeof globalThis.fetch,
  worker?: (() => WorkerLike | null) | null,
  wasm = '',
  onAlone = () => {},
  onReady = () => {},
  onOnOff = () => {},
): EngineRpc => {
  const server = createGrpcWebTransport({ baseUrl, useBinaryFormat: true, fetch }),
    both = worker ? withLocal(server, baseUrl, worker, wasm, onAlone, onReady, onOnOff) : null;
  return {
    client: createClient(Engine, both?.transport ?? server),
    local: both,
    errorOf: (e) => {
      const err = ConnectError.from(e);
      return { code: err.code, codeName: Code[err.code], rawMessage: err.rawMessage, message: err.message };
    },
  };
};

/** How long the browser on its own, and the server while the browser could answer instead, are waited for: together less than `call()` (engine.ts) waits. */
const WAIT_MS: Record<string, [here: number, server: number]> = {
  Plan: [6000, 7000],
  PlanWalk: [3500, 3500],
  Reach: [3500, 3500],
  Departures: [3500, 3500],
  GetTrip: [3500, 3500],
  Reverse: [1400, 1200],
  Search: [0, 1800],
  GetMeta: [0, 3000],
};
/** After this the server is asked as well, and the first answer counts. */
const SOON_MS: Record<string, number> = { Plan: 900, Reverse: 300 },
  SOON_ELSE_MS = 500;
/** A trip through several places takes the server long, too. */
const serverMs = (method: string, req: object) =>
  method === 'Plan' ? ([7000, 12e3][(req as PlanRequest).via.length] ?? 22e3) : WAIT_MS[method]?.[1];
/** Better on the server while it answers: it knows more words, and a trip through several places takes many searches. */
const serversOwn = (method: string, req: object) =>
  method === 'Search' || (method === 'Plan' && !!(req as PlanRequest).via.length);
/** No answer, rather than one that says no: also when it has too much to do. */
const gone = (e: unknown) =>
  [Code.Unavailable, Code.Unknown, Code.DeadlineExceeded, Code.Internal, Code.ResourceExhausted].includes(
    ConnectError.from(e).code,
  );
/** So often in a row the server was quicker: then the browser is not asked for a while. */
const DOWN_MS = 30e3,
  TOO_SLOW = 3,
  REST_MS = 5 * 60e3;
/** Where it could not be opened, it is tried again with a question after this; and when it broke twice within `BREAKS_MS`. */
const SOON_AGAIN_MS = 60e3,
  AGAIN_MS = 30 * 60e3,
  BREAKS_MS = 10 * 60e3;

/** Questions the browser can answer itself (engine-worker.ts) are answered there; whenever it cannot, by the server, and the other way round. */
function withLocal(
  server: Transport,
  base: string,
  open: () => WorkerLike | null,
  wasm: string,
  onAlone: () => void,
  onReady: () => void,
  onOnOff: () => void,
): LocalSide & { transport: Transport } {
  let worker: WorkerLike | null = null,
    started = false,
    ready = false,
    offTill = 0,
    brokeAt = -Infinity,
    alone = false,
    downAt = -Infinity,
    slow = 0,
    restsTill = -Infinity,
    ids = 0,
    metaKept = false,
    metaAt = -Infinity,
    isChanging = false,
    meta: Uint8Array | undefined,
    next: Parameters<LocalSide['prepare']>[0] | undefined;
  const waiting = new Map<number, { ask: EngineAsk; done: (a: EngineSaid & { type: 'answer' }) => void }>();
  const none = (id: number) => ({ type: 'answer', id, live: false }) as const;
  const noAnswers = () => {
    // (not of the next one what this one ended over)
    for (const [id, { done }] of [...waiting]) done({ ...none(id), elsewhere: true });
  };
  const over = (ms: number) => {
    [ready, worker, offTill] = [false, null, performance.now() + ms];
    noAnswers();
    onOnOff();
  };
  const tell = (m: EngineAsk) => worker!.postMessage(m);
  const start = () => {
    if (started) return;
    started = true;
    begin();
  };
  const begin = (again = false) => {
    if (worker) worker.onmessage = worker.onerror = null; // (whatever it still says)
    [isChanging, offTill] = [again, 0];
    try {
      worker = open();
    } catch {
      worker = null;
    }
    if (!worker) return over(Infinity);
    onOnOff();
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
        over(m.isSoon ? SOON_AGAIN_MS : AGAIN_MS), console.info('Engine in the browser: not used;', m.why);
      else {
        [ready, isChanging, meta] = [true, false, meta ?? m.meta];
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
  const askHere = (
    method: string,
    request: Uint8Array,
    isAlone: boolean,
    signal: AbortSignal | undefined,
    ms: number,
  ) =>
    new Promise<EngineSaid & { type: 'answer' }>((ok) => {
      const id = ++ids,
        stop = () => (tell({ type: 'abort', id }), done(none(id)));
      const timer = setTimeout(stop, ms);
      const done = (a: EngineSaid & { type: 'answer' }) => (
        clearTimeout(timer), signal?.removeEventListener('abort', stop), waiting.delete(id), ok(a)
      );
      const ask: EngineAsk = { type: 'ask', id, method, request, alone: isAlone };
      waiting.set(id, { ask, done });
      if (signal?.aborted) return stop();
      signal?.addEventListener('abort', stop, { once: true });
      tell(ask);
    });
  const transport: Transport = {
    stream: (...a) => server.stream(...a),
    async unary(method, signal, timeoutMs, header, input, context) {
      type Said = UnaryResponse<typeof method.input, typeof method.output>;
      const [hereMs, thereMs] = WAIT_MS[method.name] ?? [0, 0];
      if (offTill && performance.now() > offTill) begin();
      const there = async (stop?: AbortSignal) => {
        const a = await server.unary(method, stop, timeoutMs, header, input, context);
        [downAt, alone] = [-Infinity, false];
        return a;
      };
      const answer = (message: Uint8Array) => ({
        stream: false as const,
        service: method.parent,
        method,
        header: new Headers(),
        trailer: new Headers(),
        message: fromBinary(method.output, message),
      });
      if (method.name === 'GetMeta') {
        const late = until(signal),
          timer = ready && meta ? setTimeout(late.stop, thereMs) : undefined;
        try {
          const a = await there(late.signal);
          [meta, metaKept, metaAt] = [toBinary(method.output, a.message), false, performance.now()];
          if (worker) tell({ type: 'meta', meta });
          return a;
        } catch (e) {
          if (signal?.aborted || !ready || !(late.signal.aborted || gone(e))) throw e;
          downAt = performance.now();
          if (!meta) throw e;
          metaKept = true;
          return answer(toBinary(MetaSchema, without(meta)));
        } finally {
          late.over();
          clearTimeout(timer);
        }
      }
      // (what only the server does; that formations are not to be had, which it fetches elsewhere, says nothing of itself)
      if (!thereMs) return there(signal);
      const full = create(method.input, input),
        request = toBinary(method.input, full);
      /** What the browser says; without a message: whether only the server can say it. */
      const local = async (isAlone: boolean, ms: number, stop?: AbortSignal) => {
        const a = await askHere(method.name, request, isAlone, stop, ms);
        if (stop?.aborted) throw new ConnectError('stopped', Code.Canceled);
        // (a ride or a stop that came with the server's newest live data, perhaps)
        if (a.code === 'NotFound' && !isAlone) return {};
        if (a.done) {
          const was = alone;
          alone = !a.live;
          if (alone && !was) onAlone();
        }
        if (a.code) throw new ConnectError(a.message ?? '', Code[a.code as keyof typeof Code]);
        return { said: a.done && answer(a.done), isServers: a.elsewhere };
      };
      if (ready && performance.now() - downAt < DOWN_MS)
        return (await local(true, hereMs + thereMs, signal)).said ?? there(signal);
      const enough = until(signal),
        timers: ReturnType<typeof setTimeout>[] = [];
      try {
        return await new Promise<Said>((ok, no) => {
          const soonMs = SOON_MS[method.name] ?? SOON_ELSE_MS,
            lateMs = serverMs(method.name, full)!,
            asksHere = ready && !(performance.now() < restsTill) && !serversOwn(method.name, full);
          let isAsked = false,
            isAtWork = false,
            isAlone = false,
            isServers = false,
            isLate = false,
            failure: unknown;
          const askServer = () => {
            isAsked = true;
            timers.push(setTimeout(() => ((isLate = true), look()), lateMs));
            there(enough.signal).then(
              (a) => {
                if (isAtWork && !isAlone && !isChanging && ++slow >= TOO_SLOW)
                  [slow, restsTill] = [0, performance.now() + REST_MS];
                ok(a);
              },
              (e) => ((failure = e), look()),
            );
          };
          const askBrowser = () => {
            isAtWork = true;
            // (as long as the server beside it has, and a little more)
            local(isAlone, isAlone ? 60e3 : soonMs + lateMs + 1000, enough.signal).then(
              (a) => {
                isAtWork = false;
                if (a.said) return ((slow = 0), ok(a.said));
                isServers ||= !!a.isServers;
                if (!isAsked) askServer();
                look();
              },
              (e) => {
                if (!enough.signal.aborted) slow = 0;
                no(e);
              },
            );
          };
          /** After something has happened. (That the server says no is not the end while the browser may still answer.) */
          const look = () => {
            if (isAtWork || enough.signal.aborted) return failure && !isAtWork && no(failure);
            if (failure && !gone(failure)) return no(failure);
            if (!failure && !isLate) return;
            // The server is away or late: the browser answers by the timetable, beside it. The first answer counts.
            const goesAlone = ready && !isAlone && !isServers;
            if (ready && (failure || goesAlone)) downAt = performance.now();
            if (goesAlone) (isAlone = true), askBrowser();
            else if (failure) no(failure);
          };
          if (asksHere) askBrowser(), timers.push(setTimeout(() => isAsked || askServer(), soonMs));
          else askServer();
        });
      } finally {
        timers.forEach(clearTimeout);
        enough.stop();
        enough.over();
      }
    },
  };
  const prepare: LocalSide['prepare'] = (trip) => {
    if (!ready) next = trip;
    else if (!(performance.now() < restsTill))
      tell({ type: 'prepare', request: toBinary(PlanRequestSchema, create(PlanRequestSchema, trip)) });
  };
  return {
    transport,
    start,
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
/** Features that are the server's alone. */
const SERVERS = new Set(['stream', 'due', 'match', 'identify', 'formation', 'formation-stops', 'search-tags']);
/** What the server said of itself last, less what only it can do. */
function without(meta: Uint8Array) {
  const m = fromBinary(MetaSchema, meta);
  return Object.assign(m, { features: m.features.filter((f) => !SERVERS.has(f)), realtime: undefined });
}
