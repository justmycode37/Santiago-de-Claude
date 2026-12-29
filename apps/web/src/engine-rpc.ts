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
import { NO_PATHS } from './kante-api.ts';
import { loadRules, rulesNow } from './rules.ts';

export interface EngineRpc {
  client: Client<typeof Engine>;
  /** The open Rust session only. No server race, retries, or fetch on a cache miss. */
  cached: Pick<
    Client<typeof Engine>,
    'plan' | 'planWalk' | 'vehicles' | 'due' | 'reverse' | 'refresh' | 'identify' | 'getTrip' | 'departures'
  > & { liveTrip: Client<typeof Engine>['getTrip'] };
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
      /** Not ready yet: what everybody loads is still to come. */
      later?: boolean;
      /** All that is missing are the footpaths for few stairs and none. (With `later` they are on their way.) */
      noPaths?: boolean;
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
  const client = createClient(Engine, both?.transport ?? server),
    cached = createClient(Engine, {
      stream() {
        throw new ConnectError('No local streams', Code.Unimplemented);
      },
      async unary(method, signal, timeoutMs, _header, input, context) {
        const name = cachedMethod.get(method.name);
        if (!name || !both) throw new ConnectError('Local engine unavailable', Code.Unavailable);
        const bytes = toBinary(method.input, create(method.input, input)),
          reply = await both.askCached(name, bytes, signal, timeoutMs ?? 15000);
        if (signal?.aborted) throw new ConnectError('stopped', Code.Canceled);
        if (reply.later) throw notReady(reply.noPaths);
        if (reply.noPaths) throw new ConnectError(NO_PATHS, Code.Unavailable);
        if (reply.code) throw new ConnectError(reply.message ?? '', Code[reply.code as keyof typeof Code]);
        if (!reply.done || (!reply.live && (method.name === 'Refresh' || context?.get(LIVE_ONLY))))
          throw new ConnectError('No local answer', Code.Unavailable);
        return {
          stream: false,
          service: method.parent,
          method,
          header: new Headers(),
          trailer: new Headers(),
          message: fromBinary(method.output, reply.done),
        };
      },
    });
  return {
    client,
    cached: { ...cached, liveTrip: (r, o) => cached.getTrip(r, liveOnly(o)) },
    liveTrip: (r, o) => client.getTrip(r, liveOnly(o)),
    refresh: (r, o) => client.refresh(r, liveOnly(o)),
    local: both,
    errorOf: (e) => {
      const err = ConnectError.from(e);
      return { code: err.code, codeName: Code[err.code], rawMessage: err.rawMessage, message: err.message };
    },
  };
};

/** A private question that is worth asking again: nothing is missing that would not come. */
const notReady = (noPaths = false) => new ConnectError(noPaths ? NO_PATHS : 'not ready yet', Code.Aborted);
// These session methods refuse missing data without fetching geographic files.
const cachedMethod = new Map([
  ['Plan', 'CachedPlan'],
  ['PlanWalk', 'CachedWalk'],
  ['Vehicles', 'CachedVehicles'],
  ['GetTrip', 'CachedGetTrip'],
  ['Departures', 'CachedDepartures'],
  ['Due', 'CachedDue'],
  ['Identify', 'CachedIdentify'],
  ['Reverse', 'CachedReverse'],
  ['Refresh', 'CachedRefresh'],
]);

/** engine/rust/crates/rules/src/sides.rs. Only the rules read the state they return. */
type SideEvent =
  | 'start'
  | 'timer'
  | 'server'
  | 'down'
  | 'busy'
  | 'rejected'
  | 'live'
  | 'timetable'
  | 'miss'
  | 'unavailable'
  | 'refused';
interface Decision {
  state: object;
  server: boolean;
  withinMs: number | null;
  timetable: boolean;
  afterMs: number | null;
  online: boolean | null;
  finish: 'direct' | 'server' | 'local' | 'failure' | 'refusal' | null;
  alone: boolean;
}
const LATE_META_MS = 3000,
  OPENING_MS = 15000,
  /** A trip waits longer for the timetable: 14 MB, once. */
  TRIP_OPENING_MS = 60000,
  /** A private question tries sooner than `SOON_AGAIN_MS` where the server only did not answer. */
  RETRY_OPEN_MS = 5000;
const LIVE_ONLY = createContextKey(false),
  liveOnly = (o?: CallOptions): CallOptions => ({ ...o, contextValues: createContextValues().set(LIVE_ONLY, true) });
/** No answer, rather than one that says no: also when it has too much to do. */
const gone = (e: unknown) =>
  ![Code.InvalidArgument, Code.NotFound, Code.FailedPrecondition, Code.OutOfRange].includes(ConnectError.from(e).code);
/** The server is there, but has been asked too much: this question the browser answers, the next one it is asked again. */
const isBusy = (e: unknown) => ConnectError.from(e).code === Code.ResourceExhausted;
/** Where it could not be opened, it is tried again with a question after this; and when it broke twice within `BREAKS_MS`. */
const SOON_AGAIN_MS = 60e3,
  AGAIN_MS = 30 * 60e3,
  BREAKS_MS = 10 * 60e3;

/** The rules decide when to ask the server and the browser (engine-worker.ts), and whose answer counts. */
function withLocal(
  server: Transport,
  base: string,
  open: () => WorkerLike | null,
  wasm: string,
  onAlone: () => void,
  onReady: () => void,
  onOnOff: () => void,
) {
  let worker: WorkerLike | null = null,
    started = false,
    ready = false,
    offTill = 0,
    offAt = 0,
    isSoon = false,
    brokeAt = -Infinity,
    alone = false,
    downAt: number | undefined,
    ids = 0,
    metaKept = false,
    metaAt = -Infinity,
    isChanging = false,
    meta: Uint8Array | undefined,
    next: Parameters<LocalSide['prepare']>[0] | undefined;
  const waiting = new Map<number, { ask: EngineAsk; done: (a: EngineSaid & { type: 'answer' }) => void }>();
  const opening = new Set<() => void>();
  const none = (id: number) => ({ type: 'answer', id, live: false }) as const;
  const noAnswers = () => {
    // (not of the next one what this one ended over)
    for (const [id, { done }] of [...waiting]) done({ ...none(id), elsewhere: true });
  };
  const over = (ms: number, soon = false) => {
    if (worker) worker.onmessage = worker.onerror = null;
    [ready, worker, offTill, offAt, isSoon] = [false, null, performance.now() + ms, performance.now(), soon];
    opening.forEach((wake) => wake());
    noAnswers();
    onOnOff();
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
    [isChanging, offTill] = [again, 0];
    try {
      worker = open();
    } catch {
      worker = null;
    }
    if (!worker) return over(Infinity);
    loadRules().catch(() => {});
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
        over(m.isSoon ? SOON_AGAIN_MS : AGAIN_MS, m.isSoon), console.info('Engine in the browser: not used;', m.why);
      else if (m.type === 'ready') {
        [ready, isChanging, meta] = [true, false, meta ?? m.meta];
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
      start(); // (there is no server to wait for with it)
      if (!worker) return ok({ ...none(id), elsewhere: true });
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
  // A first private trip starts the worker immediately. Keep its coordinates here
  // until the session opens, and give it its full planning time from then on.
  async function askCached(method: string, request: Uint8Array, signal: AbortSignal | undefined, ms: number) {
    if (!signal?.aborted) {
      if (offTill && performance.now() > (isSoon ? Math.min(offTill, offAt + RETRY_OPEN_MS) : offTill)) begin();
      else start();
      if (worker && (!ready || isChanging))
        await new Promise<void>((resolve) => {
          const wake = () => {
            clearTimeout(timer);
            signal?.removeEventListener('abort', wake);
            opening.delete(wake);
            resolve();
          };
          const timer = setTimeout(wake, method === 'CachedPlan' ? TRIP_OPENING_MS : OPENING_MS);
          opening.add(wake);
          signal?.addEventListener('abort', wake, { once: true });
        });
    }
    if (signal?.aborted) throw new ConnectError('stopped', Code.Canceled);
    if (worker ? !ready || isChanging : isSoon) throw notReady();
    if (!worker) throw new ConnectError('Local engine unavailable', Code.Unavailable);
    return askHere(method, request, true, signal, ms);
  }
  const transport: Transport = {
    stream: (...a) => server.stream(...a),
    async unary(method, signal, timeoutMs, header, input, context) {
      if (offTill && performance.now() > offTill) begin();
      type Reply = UnaryResponse<typeof method.input, typeof method.output>;
      let pending: Promise<Reply> | undefined;
      const send = (stop?: AbortSignal) => (pending ??= server.unary(method, stop, timeoutMs, header, input, context));
      const there = async (stop?: AbortSignal) => {
        const a = await send(stop);
        downAt = undefined;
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
      const vias = method.name === 'Plan' ? ((input as PlanRequest).via?.length ?? 0) : 0,
        liveOnly = !!context?.get(LIVE_ONLY),
        enough = until(signal);
      let timer: ReturnType<typeof setTimeout> | undefined;
      try {
        // Start a single server call while the rules load. A fast reply can finish
        // immediately. A failure or a slow reply can still get help from the worker.
        let loaded = rulesNow();
        if (!loaded) {
          const loading = loadRules().catch(() => undefined);
          const first = await Promise.race([
            loading,
            send(enough.signal).catch((e) => {
              if (enough.signal.aborted) throw e;
              return loading;
            }),
          ]);
          if (typeof first !== 'function') return await there(enough.signal);
          loaded = first;
        }
        const rules = loaded;
        return await new Promise<Reply>((ok, no) => {
          let state: object | undefined,
            request: Uint8Array | undefined,
            failure: unknown,
            refusal: ConnectError | undefined;
          const step = (event: SideEvent, reply?: Reply) => {
            if (enough.signal.aborted) return no(new ConnectError('stopped', Code.Canceled));
            const now = performance.now();
            let d: Decision;
            try {
              d = rules<Decision>('sides', {
                method: method.name,
                vias,
                liveOnly,
                ready,
                awayForMs: downAt === undefined ? undefined : Math.floor(now - downAt),
                event,
                state,
              });
            } catch (e) {
              if (event === 'start') return ok(there(signal));
              return no(e);
            }
            state = d.state;
            if (d.online !== null) downAt = d.online ? undefined : now;
            if (d.finish === 'direct') return ok(there(signal));
            if (d.finish) {
              // Stop the other side before another callback can change what we say of the answer.
              enough.stop();
              if (d.finish === 'failure') return no(failure);
              if (d.finish === 'refusal') return no(refusal);
              const was = alone;
              alone = d.alone;
              if (alone && !was) onAlone();
              return ok(reply!);
            }
            if (d.afterMs !== null) {
              clearTimeout(timer);
              timer = setTimeout(() => step('timer'), d.afterMs);
            }
            if (d.server)
              send(enough.signal).then(
                (a) => step('server', a),
                (e) => {
                  failure = e;
                  step(isBusy(e) ? 'busy' : gone(e) ? 'down' : 'rejected');
                },
              );
            if (d.withinMs !== null) {
              try {
                request ??= toBinary(method.input, create(method.input, input));
              } catch (e) {
                return no(e);
              }
              askHere(method.name, request, d.timetable, enough.signal, d.withinMs).then(here, no);
            }
          };
          const here = (a: EngineSaid & { type: 'answer' }) => {
            if (a.code) {
              refusal = new ConnectError(a.message ?? '', Code[a.code as keyof typeof Code]);
              return step('refused');
            }
            if (!a.done) return step(a.elsewhere ? 'unavailable' : 'miss');
            let reply: Reply;
            try {
              reply = answer(a.done);
            } catch {
              return step('unavailable');
            }
            step(a.live ? 'live' : 'timetable', reply);
          };
          step('start');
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
    askCached,
    start,
    online: () => (downAt = undefined),
    prepare,
    on: () => started && !offTill,
    ready: () => ready,
    alone: () => ready && alone,
    metaKept: () => metaKept,
  } satisfies LocalSide & { transport: Transport; askCached: typeof askCached };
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
