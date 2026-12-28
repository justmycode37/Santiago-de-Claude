import { create, fromBinary, toBinary, type MessageInitShape } from '@bufbuild/protobuf';
import {
  Code,
  ConnectError,
  createClient,
  createContextKey,
  createContextValues,
  type CallOptions,
  type Client,
  type Transport,
  type UnaryResponse,
} from '@connectrpc/connect';
import { createGrpcWebTransport } from '@connectrpc/connect-web';
import { Engine, MetaSchema, PlanRequestSchema, type PlanRequest } from './gen/kante/v1/engine_pb.js';

export interface EngineRpc {
  client: Client<typeof Engine>;
  /** `getTrip` of a ride whose delay is known: that says more than the timetable, which is no answer here. */
  liveTrip: Client<typeof Engine>['getTrip'];
  /** The same of open journeys. */
  refresh: Client<typeof Engine>['refresh'];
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
  | {
      type: 'answer';
      id: number;
      done?: Uint8Array;
      code?: string;
      message?: string;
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
  const client = createClient(Engine, both?.transport ?? server);
  return {
    client,
    liveTrip: (r, o) => client.getTrip(r, liveOnly(o)),
    refresh: (r, o) => client.refresh(r, liveOnly(o)),
    local: both,
    errorOf: (e) => {
      const err = ConnectError.from(e);
      return { code: err.code, codeName: Code[err.code], rawMessage: err.rawMessage, message: err.message };
    },
  };
};

/** After this a server that has not answered yet is late: the browser may answer by the timetable. */
const LATE_MS: Record<string, number> = {
    Plan: 7000,
    PlanWalk: 3500,
    Reach: 3500,
    Departures: 3500,
    GetTrip: 3500,
    Refresh: 3500,
    Reverse: 1200,
    Search: 1800,
  },
  LATE_META_MS = 3000;
/** (a trip through several places takes long) */
const lateMs = (method: string, req: object) =>
  method === 'Plan' ? ([7000, 12e3][(req as PlanRequest).via.length] ?? 22e3) : LATE_MS[method]!;
/** Not asked here while the server answers: it knows more words, and a trip through several places takes many searches. */
const serversOwn = (method: string, req: object) =>
  method === 'Search' || (method === 'Plan' && !!(req as PlanRequest).via.length);
const LIVE_ONLY = createContextKey(false),
  liveOnly = (o?: CallOptions): CallOptions => ({ ...o, contextValues: createContextValues().set(LIVE_ONLY, true) });
/** No answer, rather than one that says no: also when it has too much to do. */
const gone = (e: unknown) =>
  ![Code.InvalidArgument, Code.NotFound, Code.FailedPrecondition, Code.OutOfRange].includes(ConnectError.from(e).code);
/** The server is there, but has been asked too much: this question the browser answers, the next one it is asked again. */
const isBusy = (e: unknown) => ConnectError.from(e).code === Code.ResourceExhausted;
/** So long the browser is asked first when the server was away or late. */
const DOWN_MS = 30e3;
/** Where it could not be opened, it is tried again with a question after this; and when it broke twice within `BREAKS_MS`. */
const SOON_AGAIN_MS = 60e3,
  AGAIN_MS = 30 * 60e3,
  BREAKS_MS = 10 * 60e3;

/** What the browser can answer itself (engine-worker.ts) it is asked at the same time as the server, and the first good answer counts. */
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
      if (offTill && performance.now() > offTill) begin();
      const there = async (stop?: AbortSignal) => {
        const a = await server.unary(method, stop, timeoutMs, header, input, context);
        downAt = -Infinity;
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
          timer = setTimeout(() => ready && meta && late.stop(), LATE_META_MS);
        try {
          const a = await there(late.signal);
          [meta, metaKept, metaAt, alone] = [toBinary(method.output, a.message), false, performance.now(), false];
          if (worker) tell({ type: 'meta', meta });
          return a;
        } catch (e) {
          if (signal?.aborted || !(late.signal.aborted || gone(e))) throw e;
          if (!isBusy(e)) downAt = performance.now();
          if (!ready || !meta) throw e;
          metaKept = alone = true;
          return answer(toBinary(MetaSchema, without(meta)));
        } finally {
          late.over();
          clearTimeout(timer);
        }
      }
      // (what only the server does; that formations are not to be had, which it fetches elsewhere, says nothing of itself)
      if (!LATE_MS[method.name]) return there(signal);
      const full = create(method.input, input),
        request = toBinary(method.input, full),
        late = lateMs(method.name, full),
        isServers = serversOwn(method.name, full),
        isLiveOnly = !!context?.get(LIVE_ONLY),
        isDown = () => performance.now() - downAt < DOWN_MS,
        enough = until(signal);
      let timer: ReturnType<typeof setTimeout> | undefined;
      try {
        return await new Promise<UnaryResponse<typeof method.input, typeof method.output>>((ok, no) => {
          let isAsked = false,
            isLate = false,
            isAtWork = false,
            hasSaidAll = isLiveOnly,
            failure: unknown,
            refusal: unknown;
          const askServer = () => {
            isAsked = true;
            there(enough.signal).then(
              (a) => {
                if (enough.signal.aborted) return look();
                alone = false;
                enough.stop();
                ok(a);
              },
              (e) => {
                failure = e;
                if (gone(e) && !isBusy(e) && !enough.signal.aborted) downAt = performance.now();
                look();
              },
            );
          };
          /** `isAlone`: without live data by the timetable. */
          const askBrowser = async (isAlone: boolean) => {
            isAtWork = true;
            // (with live data a little longer than the server has)
            const a = await askHere(method.name, request, isAlone, enough.signal, isAlone ? 60e3 : late + 1000);
            isAtWork = false;
            let said;
            try {
              said = a.done && answer(a.done);
            } catch {
              // (not to be read)
            }
            hasSaidAll ||= isAlone || !!a.done || !!a.code || !!a.elsewhere;
            if (a.code) refusal = new ConnectError(a.message ?? '', Code[a.code as keyof typeof Code]);
            if (!said || enough.signal.aborted) return look();
            const was = alone;
            // (a search has no delays: a server that is only slow with it is there)
            alone = !a.live && (method.name !== 'Search' || isDown());
            if (alone && !was) onAlone();
            enough.stop();
            ok(said);
          };
          /** After something has happened that is no answer. */
          const look = () => {
            if (enough.signal.aborted) return no(new ConnectError('stopped', Code.Canceled));
            if (!isAsked && (isLate || !isAtWork)) return askServer();
            if (isAtWork) return;
            if (failure && !gone(failure)) return no(failure);
            if (!failure && !isLate) return;
            // The server is away or late: the browser answers by the timetable, beside it.
            if (ready && !hasSaidAll) {
              if (!isServers && !isBusy(failure)) downAt = performance.now();
              void askBrowser(true);
            } else if (failure) no(refusal ?? failure);
          };
          const isSecond = ready && isDown() && !isLiveOnly;
          timer = setTimeout(() => ((isLate = true), look()), isSecond ? late / 2 : late);
          if (isSecond) return void askBrowser(true);
          askServer();
          if (ready && !isServers) void askBrowser(false);
        });
      } finally {
        clearTimeout(timer);
        enough.stop();
        enough.over();
      }
    },
  };
  const prepare: LocalSide['prepare'] = (trip) => {
    if (!ready) next = trip;
    else tell({ type: 'prepare', request: toBinary(PlanRequestSchema, create(PlanRequestSchema, trip)) });
  };
  return {
    transport,
    start,
    online: () => (downAt = -Infinity),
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
