// Lazy-loaded gRPC-Web client wrapper for the Kante routing/live-transit engine: the server, and once it is loaded the
// one in the browser, too (engine-rpc.ts, engine-worker.ts).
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
  VehiclesResponse,
  WalkRequestSchema,
} from './gen/kante/v1/engine_pb.js';
import SERVER from '../../../shared/server.json' with { type: 'json' };
import type { EngineRpc, RpcFailure, WorkerLike } from './engine-rpc.ts';
import { CODE, NO_PATHS, REQUEST_HEADERS } from './kante-api.ts';
import { LoadError, load, reloadNote } from './lazy.ts';
import { CLOCK } from './now.ts';
import { defineKey, flagKey } from './store.ts';
import { BROWSER_ENGINE } from './storage-names.ts';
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
  navigator?: { deviceMemory?: number; connection?: { saveData?: boolean; effectiveType?: string } };
  location?: { search: string };
  APP_CONFIG?: { kanteUrl?: unknown; kanteInBrowser?: unknown };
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
const LOCAL_AFTER_MS = 5000,
  onPage = (file: string) => new URL(file, g.document!.baseURI).href;
/** The timetable of the whole country is not for a phone with little memory, nor for a connection that is paid by the byte. */
const roomForLocal = ({ deviceMemory = 8, connection: c } = g.navigator ?? {}) =>
  deviceMemory >= 4 && !c?.saveData && !/^(slow-2g|2g|3g)$/.test(c?.effectiveType ?? '');
/** How often a page ended unasked with the engine open and in sight, as on a phone without memory for it, and since when; `OPEN`: this tab's has it open. Only where the browser does not tell how much memory there is. */
const ENDED = defineKey<{ times: number; at: number }>(BROWSER_ENGINE, {
    parse: (raw) => JSON.parse(raw),
    serialize: JSON.stringify,
    default: () => ({ times: 0, at: 0 }),
  }),
  OPEN = flagKey(BROWSER_ENGINE, { area: 'session' });
const ENDED_AT_MOST = 2,
  LEFT_ALONE_MS = 7 * 86400e3;
function endedTooOften(): boolean {
  if (g.navigator?.deviceMemory != null) return false;
  let e = ENDED.get();
  if (Date.now() - e.at > LEFT_ALONE_MS) e = { times: 0, at: Date.now() };
  if (OPEN.get()) ENDED.set((e = { ...e, times: e.times + 1 })), OPEN.remove();
  return e.times >= ENDED_AT_MOST;
}
const noteOpen = () => OPEN.set(local!.on() && g.document?.visibilityState !== 'hidden');
function noteEnds() {
  noteOpen();
  g.addEventListener?.('visibilitychange', noteOpen, true);
  g.addEventListener?.('pagehide', () => OPEN.set(false));
}
/** Wherever there is room for it; `?engine=browser` and `?engine=server` decide for a visit, `kanteInBrowser: false` in config.js for all. */
const localAsked = () =>
  ((q) =>
    q === 'browser' ||
    (q !== 'server' && g.APP_CONFIG?.kanteInBrowser !== false && roomForLocal() && !endedTooOften()))(
    new URLSearchParams(g.location?.search).get('engine'),
  );
const localWorker = () =>
  typeof __ENGINE_WORKER__ === 'string' &&
  typeof __KANTE_WASM__ === 'string' &&
  __KANTE_WASM__ &&
  g.Worker &&
  g.caches &&
  g.WebAssembly &&
  localAsked()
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
            noteOpen,
          );
        // Not before the page has what it starts with
        if ((local = rpc.local)) {
          g.addEventListener?.('online', local.online);
          if (likely) KANTE.prepare(likely);
          setTimeout(() => (local!.start(), noteEnds()), LOCAL_AFTER_MS);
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
type Got = { rpc: EngineRpc } | { failure: 'offline' | 'slow' | 'gone' | 'aborted'; error?: unknown };
async function clientWithin(now: boolean, ms: number, signal?: AbortSignal): Promise<Got> {
  if (!now) await wanted;
  let stop = () => {},
    onAbort = () => {};
  try {
    return await new Promise<Got>((done) => {
      stop = limit(ms, () => done({ failure: 'slow' }));
      onAbort = () => done({ failure: 'aborted' });
      if (signal?.aborted) onAbort();
      signal?.addEventListener('abort', onAbort, { once: true });
      client().then(
        (rpc) => done({ rpc }),
        (error) =>
          done({ failure: error instanceof LoadError && error.failure === 'offline' ? 'offline' : 'gone', error }),
      );
    });
  } finally {
    stop();
    signal?.removeEventListener('abort', onAbort);
  }
}
let updateChecked = false,
  downAt: number | null = null,
  downGen = 0,
  metaBusy = false,
  meta: Meta | null = null,
  metaP: Promise<Meta | null> | null = null;
const metaListeners = new Set<(meta: Meta) => void>(),
  aloneListeners = new Set<() => void>();
const setDown = (at: number | null) => ((downAt = at), ++downGen);
g.addEventListener?.('online', () => {
  if (downAt != null) setDown(null);
});
const fail = (reason: KanteFailure, message: string, code?: Code): KanteError =>
  Object.assign(new Error(message), { reason, code });
const waited = () => downAt != null && (Date.now() - downAt < 0 || Date.now() - downAt >= RETRY_MS);
const available = () => !!BASE && (downAt == null || waited() || !!local?.ready());
const unsent = (err: RpcFailure) => err.code === CODE.Internal && err.rawMessage.startsWith('serialize binary');
function retrying(): () => void {
  if (!waited()) return () => {};
  const prev = downAt,
    gen = setDown(Date.now());
  return () => {
    if (downGen === gen) setDown(prev);
  };
}
const finishErr = (e: unknown, quiet: boolean, giveBack: () => void) =>
  (e as KanteError).reason === 'down' && (e as KanteError).code !== CODE.ResourceExhausted && !quiet
    ? setDown(Date.now())
    : giveBack();
function noClient(got: Exclude<Got, { rpc: EngineRpc }>, mark: boolean, giveBack: () => void): KanteError {
  got.failure === 'offline' && mark ? setDown(Date.now()) : giveBack();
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
/** (what the engine said another time is asked for again once it answers) */
const answered = () => (
  setDown(null), void ((!meta || (local?.metaKept() && !local.alone())) && !metaBusy && setTimeout(ready, 0, true))
);
function mapError(rpc: EngineRpc, e: unknown, extraRefused?: Code): KanteError {
  const err = rpc.errorOf(e);
  if (unsent(err))
    return fail('refused', 'engine: the request could not be sent: ' + err.rawMessage, CODE.InvalidArgument);
  if (NO.has(err.code) || (extraRefused != null && err.code === extraRefused))
    return (answered(), fail('refused', 'engine: ' + err.message, err.code));
  return fail('down', 'engine: ' + (err.rawMessage || err.codeName || 'no answer'), err.code);
}
async function openRpc(now: boolean, ms: number, quiet: boolean, signal?: AbortSignal) {
  if (!BASE) throw fail('off', 'engine switched off');
  const giveBack = quiet ? () => {} : retrying(),
    era = CLOCK.era(),
    got = await clientWithin(now, ms, signal);
  if (!('rpc' in got)) {
    if (got.failure === 'aborted') return (giveBack(), null);
    throw noClient(got, !quiet, giveBack);
  }
  return { rpc: got.rpc, giveBack, era };
}
interface CallOptions {
  timeout?: number;
  pinned?: boolean;
  quiet?: boolean;
  early?: boolean;
}
const tOf = (a: object): number | undefined =>
  't' in a && typeof a.t === 'number'
    ? a.t
    : 'position' in a &&
        a.position &&
        typeof a.position === 'object' &&
        't' in a.position &&
        typeof a.position.t === 'number'
      ? a.position.t
      : undefined;
async function call<T extends object>(
  ask: (client: EngineRpc['client'], o: RpcOptions, rpc: EngineRpc) => Promise<T>,
  { timeout = 8000, pinned = false, quiet = false, early: isEarly = false }: CallOptions = {},
): Promise<T> {
  const { rpc, giveBack, era } = (await openRpc(!isEarly, timeout + LOAD_MS, quiet))!;
  const ctl = new AbortController(),
    stop = limit(timeout, () => ctl.abort());
  let came = NaN;
  try {
    let data: T;
    try {
      const onHeader = (h: Headers) => CLOCK.noteDate(h.get('date'), (came = cameAt.get(h) ?? performance.now()), era);
      data = await ask(rpc.client, { signal: ctl.signal, onHeader }, rpc);
    } catch (e) {
      throw ctl.signal.aborted ? fail('down', 'engine: too slow', CODE.DeadlineExceeded) : mapError(rpc, e);
    }
    if (!pinned) CLOCK.noteT(tOf(data), Number.isFinite(came) ? came : performance.now(), era);
    answered();
    return data;
  } catch (e) {
    finishErr(e, quiet, giveBack);
    throw e;
  } finally {
    stop();
  }
}
const NOT_READY_MS = 60000,
  ASK_AGAIN_MS = 3000;
/** A missing local answer says nothing about the server or its clock. `waits`: where the timetable is not here yet it is asked again, for a minute. */
async function cached<T>(
  ask: (here: EngineRpc['cached'], opts: RpcOptions) => Promise<T>,
  timeoutMs = 8000,
  waits = false,
) {
  if (!BASE) throw fail('off', 'engine switched off');
  const till = performance.now() + (waits ? NOT_READY_MS : 0);
  let isSoon = false,
    noPaths = false;
  do {
    if (isSoon) await new Promise((go) => setTimeout(go, ASK_AGAIN_MS));
    const got = await clientWithin(true, LOAD_MS);
    isSoon = 'failure' in got && got.failure === 'slow';
    if ('rpc' in got) {
      try {
        return await ask(got.rpc.cached, { timeoutMs });
      } catch (e) {
        const err = got.rpc.errorOf(e);
        if (NO.has(err.code)) throw fail('refused', err.message, err.code);
        isSoon = err.code === CODE.Aborted;
        noPaths = err.rawMessage === NO_PATHS;
      }
    }
  } while (isSoon && performance.now() + ASK_AGAIN_MS < till);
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
  return (metaP = call((rpc, o) => rpc.getMeta({}, o), { timeout: 4000, early: isEarly })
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
async function* streamVehicles(bbox: BBox, signal: AbortSignal, publicView = false): AsyncGenerator<VehiclesResponse> {
  if (!publicView) throw fail('private', 'Live streams require a public map view.');
  const opened = await openRpc(true, 8000 + LOAD_MS, false, signal);
  if (!opened) return;
  const { rpc, giveBack, era } = opened;
  try {
    for await (const res of rpc.client.streamVehicles(
      { bbox },
      { signal, onHeader: (h) => CLOCK.noteDate(h.get('date'), performance.now(), era) },
    )) {
      CLOCK.noteT(res.t, performance.now(), era);
      answered();
      yield res;
    }
    giveBack();
  } catch (e) {
    if (signal.aborted) return giveBack();
    const err = mapError(rpc, e, CODE.ResourceExhausted);
    finishErr(err, false, giveBack);
    throw err;
  }
}
const uicOf = (id: string | null | undefined) =>
  id && /^st:Parentch:1:sloid:(\d{1,5})$/.test(id) ? String(8500000 + +id.slice(20)) : null;
const stationIdOf = (uic: string | number) =>
  +uic > 8500000 && +uic < 8600000 ? 'st:Parentch:1:sloid:' + (+uic - 8500000) : null;
export const KANTE = {
  base: BASE,
  fromLink,
  ignored,
  RETRY_MS,
  available,
  uicOf,
  stationIdOf,
  streamVehicles,
  /** The server does not answer: what is shown is made here, by the timetable, without delays. */
  timetableOnly: () => !!local?.alone(),
  onTimetableOnly: (fn: () => void) => void aloneListeners.add(fn),
  ok: () => !!meta,
  /** What must not leave this device can be answered: the timetable is open here. */
  isHere: () => !!local?.on(),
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
  meta: () => call((rpc, o) => rpc.getMeta({}, o)),
  search: (req: KanteAsk<typeof SearchRequestSchema>, { quiet = false } = {}) =>
    call((rpc, o) => rpc.search(req, o), { timeout: 3000, quiet }),
  /** A public station ID can use either engine. A position stays in the browser. */
  reverse: (at: Coord | string) =>
    typeof at === 'string'
      ? call((rpc, o) => rpc.reverse({ station: at }, o), { timeout: 12_000 })
      : cached((rpc, o) => rpc.reverse({ pos: at }, o), 3000),
  departures: (req: KanteAsk<typeof DeparturesRequestSchema>) =>
    call((rpc, o) => rpc.departures({ ...req, time: req.time ?? CLOCK.simS() }, o)),
  /** `id`: a trip's, with its day, or a ride's name (`ridesOf`) alone. */
  trip: (id: string, date = '') => call((rpc, o) => rpc.getTrip({ id, date, t: CLOCK.simS() }, o)),
  /** Of a ride whose delay is known: not by the timetable alone. */
  liveTrip: (id: string, date: string) => call((_, o, rpc) => rpc.liveTrip({ id, date, t: CLOCK.simS() }, o)),
  /** A station or vehicle chosen by proximity can reveal the traveller's location. */
  cached: {
    departures: (req: KanteAsk<typeof DeparturesRequestSchema>) =>
      cached((rpc, o) => rpc.departures({ ...req, time: req.time ?? CLOCK.simS() }, o)),
    trip: (id: string, date: string) => cached((rpc, o) => rpc.getTrip({ id, date, t: CLOCK.simS() }, o)),
    liveTrip: (id: string, date: string) => cached((rpc, o) => rpc.liveTrip({ id, date, t: CLOCK.simS() }, o)),
  },
  refresh: (journeys: KanteAsk<typeof RefreshRequestSchema>['journeys'], publicTrip = false) =>
    publicTrip
      ? call((_, o, rpc) => rpc.refresh({ journeys, t: CLOCK.simS() }, o))
      : cached((rpc, o) => rpc.refresh({ journeys, t: CLOCK.simS() }, o)),
  vehicles: (bbox: BBox, t?: number, publicView = false) =>
    publicView
      ? call((rpc, o) => rpc.vehicles({ bbox, t: t ?? CLOCK.simS() }, o), { pinned: t != null })
      : cached((rpc, o) => rpc.vehicles({ bbox, t: t ?? CLOCK.simS() }, o)),
  due: (req: KanteAsk<typeof DueRequestSchema>, ms?: number) =>
    cached((rpc, o) => rpc.due({ ...req, t: req.t ?? CLOCK.simS() }, o), ms || 6000),
  plan: (req: KanteAsk<typeof PlanRequestSchema>, publicTrip = false) => {
    const body = req.time != null || req.page ? req : { ...req, time: CLOCK.simS() },
      timeout = (req.via?.length ?? 0) > 1 ? 30000 : 15000;
    return publicTrip
      ? call((rpc, o) => rpc.plan(body, o), { timeout })
      : cached((rpc, o) => rpc.plan(body, o), NOT_READY_MS, true); // (it may wait for files that are on their way, and says itself when not)
  },
  /** Only of use to the engine in the browser; nothing is asked of the server. */
  prepare: (req: KanteAsk<typeof PlanRequestSchema>) =>
    local ? local.prepare(req.time != null ? req : { ...req, time: CLOCK.simS() }) : void (likely = req),
  walk: (req: KanteAsk<typeof WalkRequestSchema>, publicWalk = false) => {
    const body = req.time != null ? req : { ...req, time: CLOCK.simS() };
    return publicWalk ? call((rpc, o) => rpc.planWalk(body, o)) : cached((rpc, o) => rpc.planWalk(body, o));
  },
  formation: (evu: string, date: string, train: string) =>
    call((rpc, o) => rpc.getFormation({ evu, date, train }, o), { quiet: true }),
};
ready(false, true);
