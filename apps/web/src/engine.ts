import { stationIdOf, uicOf } from './station-identity.ts';
import { LOCAL_PLAN_MS, LOCAL_QUERY_MS, META_MS, LOCAL_RETRY_MS, RPC_MS } from './engine-policy.ts';
// The worker answers every transit and search query. Only metadata and formations use RPC.
import type { CallOptions as RpcOptions, Code } from '@connectrpc/connect';
import type { DescMessage, MessageInitShape } from '@bufbuild/protobuf';
import type {
  BBox,
  Coord,
  DeparturesRequestSchema,
  DueRequestSchema,
  Meta,
  PlanRequestSchema,
  RefreshRequestSchema,
  SearchRequestSchema,
  WalkRequestSchema,
} from './gen/kante/v1/engine_pb.js';
import SERVER from '../../../shared/server.json' with { type: 'json' };
import type { EngineRpc, RpcFailure, WorkerLike } from './engine-rpc.ts';
import { CODE, NO_PATHS, REQUEST_HEADERS } from './kante-api.ts';
import { LoadError, load, reloadNote } from './lazy.ts';
import { CLOCK } from './now.ts';
import { publicPlan, publicStation } from './public-points.ts';
export interface KanteWalkDir {
  kind: 'depart' | 'walk' | 'stairs-up' | 'stairs-down';
  text: string;
  coords: LngLat[];
  connector?: string;
  from?: number;
  to?: number;
}
export interface KanteFloorChange {
  at: LngLat;
  from: number;
  to: number;
  connector?: string;
}
export type KanteTimeQuery = { mode?: 'dep' | 'arr'; date?: string | null; time?: string | null };
export interface KanteEngineUrl {
  url: string | null;
  fromLink: boolean;
  ignored?: string;
}
export type KanteFailure = 'off' | 'down' | 'refused' | 'private';
export interface KanteError extends Error {
  reason: KanteFailure;
  /** Of 'private': not ready yet, so it is worth asking again. */
  isSoon?: boolean;
  noPaths?: boolean;
  code?: Code;
}
export type KanteAsk<S extends DescMessage> = MessageInitShape<S>;
const RETRY_MS = 30000,
  LOAD_ANYWAY_MS = 4000,
  LOAD_MS = 5000,
  LATE_MS = 100,
  UNREAD_MS = 1000;
const NO = new Set<Code>([CODE.InvalidArgument, CODE.NotFound, CODE.FailedPrecondition, CODE.OutOfRange]);
const isLocalUrl = (u: string | null | undefined) =>
  /^https?:\/\/(localhost|127\.\d+\.\d+\.\d+|\[::1\])(:\d+)?$/i.test(u || '');
const originOf = (u: string | null | undefined) => {
  try {
    return ((x) => (/^https?:$/.test(x.protocol) ? x.origin : null))(new URL(String(u || '').trim()));
  } catch {
    return null;
  }
};
function engineUrl(search?: string | null, config?: { kanteUrl?: unknown } | null): KanteEngineUrl {
  const sp = new URLSearchParams(search || ''),
    c = config?.kanteUrl,
    q = sp.get('kante');
  if (sp.get('engine') === 'off') return { url: null, fromLink: true };
  const configured =
    c === '' || c === false || c === null
      ? null
      : (typeof c === 'string' && /^https?:\/\//i.test(c) ? c.trim() : SERVER.engine).replace(/\/+$/, '');
  if (q == null) return { url: configured, fromLink: false };
  if (/^(|off|none|0)$/i.test(q.trim())) return { url: null, fromLink: true };
  const o = originOf(q);
  if (o && isLocalUrl(o)) return { url: o, fromLink: true };
  return o && configured && o === originOf(configured)
    ? { url: configured, fromLink: false }
    : { url: configured, fromLink: false, ignored: q };
}
const g = globalThis as {
  Worker?: new (url: string) => WorkerLike;
  caches?: unknown;
  WebAssembly?: unknown;
  document?: { baseURI: string; visibilityState?: string };
  location?: { search: string };
  APP_CONFIG?: { kanteUrl?: unknown };
  scriptFailed?: (url: string) => void;
  addEventListener?: (type: string, fn: () => void, capture?: boolean) => void;
};
const { url, fromLink, ignored } = g.location
  ? engineUrl(g.location.search, g.APP_CONFIG)
  : { url: null, fromLink: false, ignored: undefined };
const BASE = url || '',
  META_URL = BASE + '/kante.v1.Engine/GetMeta',
  cameAt = new WeakMap<Headers, number>();
if (ignored) console.warn('Kante engine: ?kante= only accepts an engine on this machine; ignored', ignored);
let early: { res: Promise<Response>; ctl: AbortController; at: number } | null = null;
if (BASE) {
  const ctl = new AbortController();
  const res = fetch(META_URL, {
    redirect: 'error',
    method: 'POST',
    headers: REQUEST_HEADERS,
    body: new Uint8Array(5),
    signal: ctl.signal,
  }).then(
    (r) => (cameAt.set(r.headers, performance.now()), r),
    (e) => {
      if (early?.res === res) early = null;
      throw e;
    },
  );
  res.catch(() => {});
  early = { res, ctl, at: Date.now() };
}
const send: typeof fetch = (input, init) => {
  if (!early || String(input) !== META_URL) return fetch(input, init);
  const { res, ctl, at } = early,
    signal = init?.signal,
    age = Date.now() - at;
  early = null;
  if (age < 0 || age >= RETRY_MS) return (ctl.abort(), fetch(input, init));
  signal?.aborted
    ? ctl.abort(signal.reason)
    : signal?.addEventListener('abort', () => ctl.abort(signal.reason), { once: true });
  return res;
};
declare const __ENGINE_WORKER__: string | undefined;
declare const __KANTE_WASM__: string | undefined;
/** What was to be got ready before there was anybody to do it. */
let likely: KanteAsk<typeof PlanRequestSchema> | null = null;
let rpcP: Promise<EngineRpc> | null = null,
  local: EngineRpc['local'] = null,
  want!: () => void;
const onPage = (file: string) => new URL(file, g.document!.baseURI).href;
const localWorker = () =>
  typeof __ENGINE_WORKER__ === 'string' &&
  typeof __KANTE_WASM__ === 'string' &&
  __KANTE_WASM__ &&
  g.Worker &&
  g.caches &&
  g.WebAssembly
    ? () => new g.Worker!(onPage(__ENGINE_WORKER__!))
    : null;
const wanted = new Promise<void>((r) => {
  want = r;
});
function client(now = true): Promise<EngineRpc> {
  if (now) want();
  return (rpcP ??= wanted
    .then(() => load(import.meta.url, () => import('./engine-rpc.ts')))
    .then(
      (m) => {
        const open = localWorker(),
          rpc = m.engineRpc(
            BASE || 'http://localhost',
            send,
            open,
            open ? onPage(__KANTE_WASM__!) : '',
            () => aloneListeners.forEach((f) => f()),
            () => void (meta || ready()),
          );
        if ((local = rpc.local)) {
          g.addEventListener?.('online', local.online);
          if (likely) KANTE.prepare(likely);
          local.start();
        }
        return rpc;
      },
      (e) => {
        rpcP = null;
        throw e;
      },
    ));
}
if (BASE) setTimeout(() => client().catch(() => {}), LOAD_ANYWAY_MS);
/** Calls `up` after `ms`; returns what stops it. Fired late, the page had stood still, and an answer that came meanwhile is not read yet: it gets a moment. */
function limit(ms: number, up: () => void): () => void {
  const due = performance.now() + ms;
  let timer = setTimeout(() => {
    if (performance.now() - due > LATE_MS) timer = setTimeout(up, UNREAD_MS);
    else up();
  }, ms);
  return () => clearTimeout(timer);
}
type Got = { rpc: EngineRpc } | { failure: 'offline' | 'slow' | 'gone'; error?: unknown };
async function clientWithin(now: boolean, ms: number): Promise<Got> {
  if (!now) await wanted;
  let stop = () => {};
  try {
    return await new Promise<Got>((done) => {
      stop = limit(ms, () => done({ failure: 'slow' }));
      client().then(
        (rpc) => done({ rpc }),
        (error) =>
          done({ failure: error instanceof LoadError && error.failure === 'offline' ? 'offline' : 'gone', error }),
      );
    });
  } finally {
    stop();
  }
}
let updateChecked = false,
  metaBusy = false,
  meta: Meta | null = null,
  metaP: Promise<Meta | null> | null = null;
const metaListeners = new Set<(meta: Meta) => void>(),
  aloneListeners = new Set<() => void>();
const fail = (reason: KanteFailure, message: string, code?: Code): KanteError =>
  Object.assign(new Error(message), { reason, code });
const available = () => !!BASE && !!localWorker();
const unsent = (err: RpcFailure) => err.code === CODE.Internal && err.rawMessage.startsWith('serialize binary');
function noClient(got: Exclude<Got, { rpc: EngineRpc }>): KanteError {
  if (got.failure === 'gone' && !updateChecked && typeof g.scriptFailed === 'function') {
    updateChecked = true;
    g.scriptFailed(import.meta.url);
  }
  const why =
    got.failure === 'slow'
      ? 'its client is still loading'
      : got.failure === 'gone'
        ? reloadNote(got.error, 'to reach the engine') || 'its client could not be loaded'
        : 'its client did not load';
  return fail('down', 'engine: ' + why, CODE.Unavailable);
}
function mapError(rpc: EngineRpc, e: unknown): KanteError {
  const err = rpc.errorOf(e);
  if (unsent(err)) return fail('refused', 'engine: invalid request: ' + err.rawMessage, CODE.InvalidArgument);
  if (NO.has(err.code)) return fail('refused', 'engine: ' + err.message, err.code);
  return fail('down', 'engine: ' + (err.rawMessage || err.codeName || 'no answer'), err.code);
}
async function call<T>(
  ask: (client: EngineRpc['client'], o: RpcOptions, rpc: EngineRpc) => Promise<T>,
  {
    early = false,
    remote = false,
    timeout = remote ? RPC_MS : LOCAL_QUERY_MS,
  }: { early?: boolean; remote?: boolean; timeout?: number } = {},
): Promise<T> {
  if (!BASE) throw fail('off', 'engine switched off');
  const era = CLOCK.era(),
    got = await clientWithin(!early, timeout + LOAD_MS);
  if (!('rpc' in got)) throw noClient(got);
  const { rpc } = got;
  // Worker deadlines start after opening. Only remote responses carry a clock sample.
  const ctl = remote ? new AbortController() : null;
  const stop = ctl && limit(timeout, () => ctl.abort());
  try {
    const opts = ctl
      ? {
          signal: ctl.signal,
          onHeader: (h: Headers) => CLOCK.noteDate(h.get('date'), cameAt.get(h) ?? performance.now(), era),
        }
      : { timeoutMs: timeout };
    const data = await ask(rpc.client, opts, rpc);
    if (!remote && (!meta || (local?.metaKept() && !local.alone())) && !metaBusy) setTimeout(ready, 0, true);
    return data;
  } catch (e) {
    throw ctl?.signal.aborted ? fail('down', 'engine: too slow', CODE.DeadlineExceeded) : mapError(rpc, e);
  } finally {
    stop?.();
  }
}
/** A missing local answer says nothing about the server or its clock. `waits`: where the timetable is not here yet it is asked again, for a minute. */
async function cached<T>(
  ask: (here: EngineRpc['cached'], opts: RpcOptions) => Promise<T>,
  timeoutMs = LOCAL_QUERY_MS,
  waits = false,
  signal?: AbortSignal,
) {
  if (!BASE) throw fail('off', 'engine switched off');
  const till = performance.now() + (waits ? LOCAL_PLAN_MS : 0);
  let isSoon = false,
    noPaths = false;
  do {
    signal?.throwIfAborted();
    if (isSoon) await new Promise((go) => setTimeout(go, LOCAL_RETRY_MS));
    signal?.throwIfAborted();
    const got = await clientWithin(true, LOAD_MS);
    signal?.throwIfAborted();
    isSoon = 'failure' in got && got.failure === 'slow';
    if ('rpc' in got) {
      try {
        return await ask(got.rpc.cached, { timeoutMs, signal });
      } catch (e) {
        signal?.throwIfAborted();
        const err = got.rpc.errorOf(e);
        if (NO.has(err.code)) throw fail('refused', err.message, err.code);
        isSoon = err.code === CODE.Aborted;
        noPaths = err.rawMessage === NO_PATHS;
      }
    }
  } while (isSoon && performance.now() + LOCAL_RETRY_MS < till);
  throw Object.assign(
    fail(
      'private',
      isSoon
        ? 'The timetable is still loading on this device.'
        : 'This trip needs data that is not available on this device.',
    ),
    { isSoon, noPaths },
  );
}
function ready(force?: boolean, isEarly = false): Promise<Meta | null> {
  if (!BASE || (meta && !force)) return Promise.resolve(BASE ? meta : null);
  if (metaBusy) {
    if (force) client().catch(() => {});
    return metaP!;
  }
  metaBusy = true;
  return (metaP = call((rpc, o) => rpc.getMeta({}, o), { timeout: META_MS, early: isEarly, remote: true })
    .then(
      (m) => {
        meta = m;
        for (const fn of [...metaListeners])
          try {
            fn(m);
          } catch (e) {
            console.error(e);
          }
        return meta;
      },
      () => meta,
    )
    .finally(() => {
      metaBusy = false;
    }));
}
export const KANTE = {
  base: BASE,
  fromLink,
  ignored,
  RETRY_MS,
  available,
  uicOf,
  stationIdOf,
  /** The latest local result used the timetable without live delays. */
  timetableOnly: () => !!local?.alone(),
  onTimetableOnly: (fn: () => void) => void aloneListeners.add(fn),
  ok: () => !!meta,
  ready: (force?: boolean) => ready(force),
  load: () => {
    if (BASE) client().catch(() => {});
  },
  onMeta: (fn: (meta: Meta) => void): (() => void) => (metaListeners.add(fn), () => metaListeners.delete(fn)),
  failure: (e: unknown): KanteFailure | null =>
    e && typeof e === 'object' && 'reason' in e ? (e as KanteError).reason : null,
  /** Of a private question without an answer: the timetable is still on its way. */
  isSoon: (e: unknown) => !!(e as KanteError | null)?.isSoon,
  /** All that it lacks are the footpaths for few stairs and none. */
  noPaths: (e: unknown) => !!(e as KanteError | null)?.noPaths,
  meta: () => call((rpc, o) => rpc.getMeta({}, o), { remote: true }),
  search: (req: KanteAsk<typeof SearchRequestSchema>) => call((rpc, o) => rpc.search(req, o)),
  /** Only public stations can request additional data files. */
  reverse: async (at: Coord | string) => {
    const body = typeof at === 'string' ? { station: at } : { pos: at };
    return typeof at === 'string' && (await publicStation(at))
      ? call((rpc, o) => rpc.reverse(body, o))
      : cached((rpc, o) => rpc.reverse(body, o));
  },
  departures: (req: KanteAsk<typeof DeparturesRequestSchema>, signal?: AbortSignal) =>
    call((rpc, o) => rpc.departures({ ...req, time: req.time ?? CLOCK.simS() }, { ...o, signal })),
  /** `id`: a trip's, with its day, or a ride's name (`ridesOf`) alone. */
  trip: (id: string, date = '') => call((rpc, o) => rpc.getTrip({ id, date, t: CLOCK.simS() }, o)),
  /** Of a ride whose delay is known: not by the timetable alone. */
  liveTrip: (id: string, date: string) => call((_, o, rpc) => rpc.liveTrip({ id, date, t: CLOCK.simS() }, o)),
  /** A station or vehicle chosen by proximity can reveal the traveller's location. */
  cached: {
    departures: (req: KanteAsk<typeof DeparturesRequestSchema>, signal?: AbortSignal) =>
      cached((rpc, o) => rpc.departures({ ...req, time: req.time ?? CLOCK.simS() }, o), LOCAL_QUERY_MS, false, signal),
    trip: (id: string, date: string) => cached((rpc, o) => rpc.getTrip({ id, date, t: CLOCK.simS() }, o)),
    liveTrip: (id: string, date: string) => cached((rpc, o) => rpc.liveTrip({ id, date, t: CLOCK.simS() }, o)),
  },
  refresh: (journeys: KanteAsk<typeof RefreshRequestSchema>['journeys'], publicTrip = false, signal?: AbortSignal) =>
    publicTrip
      ? call((rpc, o) => rpc.refresh({ journeys, t: CLOCK.simS() }, { ...o, signal }))
      : cached((rpc, o) => rpc.refresh({ journeys, t: CLOCK.simS() }, o), LOCAL_QUERY_MS, false, signal),
  vehicles: (bbox: BBox, t?: number, publicView = false) =>
    publicView
      ? call((rpc, o) => rpc.vehicles({ bbox, t: t ?? CLOCK.simS() }, o))
      : cached((rpc, o) => rpc.vehicles({ bbox, t: t ?? CLOCK.simS() }, o)),
  due: (req: KanteAsk<typeof DueRequestSchema>, ms?: number) =>
    cached((rpc, o) => rpc.due({ ...req, t: req.t ?? CLOCK.simS() }, o), ms),
  plan: async (
    req: KanteAsk<typeof PlanRequestSchema>,
    publicTrip = false,
    restrict?: () => void,
    signal?: AbortSignal,
  ) => {
    const body = req.time != null || req.page ? req : { ...req, time: CLOCK.simS() },
      approved = publicTrip && (await publicPlan(body));
    signal?.throwIfAborted();
    if (approved) return call((rpc, o) => rpc.plan(approved, { ...o, signal }), { timeout: LOCAL_PLAN_MS });
    // A denied request stays private even after dropping a via, paging or refreshing the result.
    if (publicTrip) restrict?.();
    return cached((rpc, o) => rpc.plan(body, o), LOCAL_PLAN_MS, true, signal);
  },
  /** Let the local engine prepare likely public journeys. */
  prepare: (req: KanteAsk<typeof PlanRequestSchema>) =>
    local ? local.prepare(req.time != null ? req : { ...req, time: CLOCK.simS() }) : void (likely = req),
  walk: (req: KanteAsk<typeof WalkRequestSchema>, publicWalk = false) => {
    const body = req.time != null ? req : { ...req, time: CLOCK.simS() };
    return publicWalk ? call((rpc, o) => rpc.planWalk(body, o)) : cached((rpc, o) => rpc.planWalk(body, o));
  },
  formation: (evu: string, date: string, train: string) =>
    call((rpc, o) => rpc.getFormation({ evu, date, train }, o), { remote: true }),
};
ready(false, true);
