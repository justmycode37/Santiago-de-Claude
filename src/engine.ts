// Lazy-loaded gRPC-Web client wrapper for the Kante routing/live-transit engine.
import type { CallOptions as RpcOptions, Code } from '@connectrpc/connect';
import type { DescMessage, MessageInitShape } from '@bufbuild/protobuf';
import type {
  BBox, Coord, DeparturesRequestSchema, DeparturesResponse, DueRequestSchema, DueResponse, Formation, Meta, Place,
  PlanRequestSchema, PlanResponse, SearchRequestSchema, SearchResponse, SharedJourney, SharedJourneySchema, Trip, VehiclesResponse, Walk,
  WalkRequestSchema,
} from './gen/kante/v1/engine_pb.js';
import type { EngineRpc, RpcFailure } from './engine-rpc.ts';
import { CODE, REQUEST_HEADERS } from './grpc-web.ts';
import { LoadError, load, reloadNote } from './lazy.ts';
import { CLOCK } from './now.ts';

export interface KanteWalkDir {
  kind: 'depart' | 'walk' | 'stairs-up' | 'stairs-down';
  text: string;
  coords: LngLat[];
  connector?: string;
  from?: number;
  to?: number;
}
export interface KanteFloorChange { at: LngLat; from: number; to: number; connector?: string }
export type KanteTimeQuery = { mode?: 'dep' | 'arr'; date?: string | null; time?: string | null };
export interface KanteEngineUrl { url: string | null; fromLink: boolean; ignored?: string }
export type KanteFailure = 'off' | 'down' | 'refused';
export interface KanteError extends Error { reason: KanteFailure; code?: Code }
export type KanteAsk<S extends DescMessage> = MessageInitShape<S>;

const DEFAULT_URL = 'https://kante.omniroute.app';
const RETRY_MS = 30000;
const LOAD_ANYWAY_MS = 4000;
const LOAD_MS = 5000;
const NO = new Set<Code>([CODE.InvalidArgument, CODE.NotFound, CODE.FailedPrecondition, CODE.OutOfRange]);

function originOf(u: string | null | undefined) {
  try {
    const x = new URL(String(u || '').trim());
    return /^https?:$/.test(x.protocol) ? x.origin : null;
  } catch { return null; }
}
const isLocalUrl = (u: string | null | undefined) => /^https?:\/\/(localhost|127\.\d+\.\d+\.\d+|\[::1\])(:\d+)?$/i.test(u || '');

function engineUrl(search?: string | null, config?: { kanteUrl?: unknown } | null): KanteEngineUrl {
  const sp = new URLSearchParams(search || '');
  if (sp.get('engine') === 'off') return { url: null, fromLink: true };
  const c = config?.kanteUrl;
  const configured = c === '' || c === false || c === null ? null
    : (typeof c === 'string' && /^https?:\/\//i.test(c) ? c.trim() : DEFAULT_URL).replace(/\/+$/, '');
  const q = sp.get('kante');
  if (q != null) {
    if (/^(|off|none|0)$/i.test(q.trim())) return { url: null, fromLink: true };
    const o = originOf(q);
    if (o && isLocalUrl(o)) return { url: o, fromLink: true };
    if (o && configured && o === originOf(configured)) return { url: configured, fromLink: false };
    return { url: configured, fromLink: false, ignored: q };
  }
  return { url: configured, fromLink: false };
}

const { url, fromLink, ignored } = engineUrl(location.search, window.APP_CONFIG);
const BASE = url || '';
if (ignored) console.warn('Kante engine: ?kante= only accepts an engine on this machine; ignored', ignored);

const META_URL = BASE + '/kante.v1.Engine/GetMeta';
const cameAt = new WeakMap<Headers, number>();
let early: { res: Promise<Response>; ctl: AbortController; at: number } | null = null;
if (BASE) {
  const ctl = new AbortController();
  const res = fetch(META_URL, {
    redirect: 'error', method: 'POST', headers: REQUEST_HEADERS, body: new Uint8Array(5), signal: ctl.signal,
  }).then((r) => { cameAt.set(r.headers, performance.now()); return r; }, (e) => {
    if (early?.res === res) early = null;
    throw e;
  });
  res.catch(() => {});
  early = { res, ctl, at: Date.now() };
}

const send: typeof fetch = (input, init) => {
  if (!early || String(input) !== META_URL) return fetch(input, init);
  const { res, ctl, at } = early;
  const signal = init?.signal;
  early = null;
  const age = Date.now() - at;
  if (age < 0 || age >= RETRY_MS) { ctl.abort(); return fetch(input, init); }
  if (signal?.aborted) ctl.abort(signal.reason);
  else signal?.addEventListener('abort', () => ctl.abort(signal.reason), { once: true });
  return res;
};

let rpcP: Promise<EngineRpc> | null = null;
let want!: () => void;
const wanted = new Promise<void>((r) => { want = r; });

function client(now = true): Promise<EngineRpc> {
  if (now) want();
  return rpcP ??= wanted.then(() => load(import.meta.url, () => import('./engine-rpc.ts'))).then(
    (m) => m.engineRpc(BASE || 'http://localhost', send),
    (e) => { rpcP = null; throw e; },
  );
}
if (BASE) setTimeout(() => client().catch(() => {}), LOAD_ANYWAY_MS);

type Got = { rpc: EngineRpc } | { failure: 'offline' | 'slow' | 'gone' | 'aborted'; error?: unknown };

async function clientWithin(now: boolean, ms: number, signal?: AbortSignal): Promise<Got> {
  if (!now) await wanted;
  let timer: ReturnType<typeof setTimeout> | undefined;
  let onAbort = () => {};
  try {
    return await new Promise<Got>((done) => {
      timer = setTimeout(() => done({ failure: 'slow' }), ms);
      onAbort = () => done({ failure: 'aborted' });
      if (signal?.aborted) onAbort();
      signal?.addEventListener('abort', onAbort, { once: true });
      client().then(
        (rpc) => done({ rpc }),
        (error) => done({ failure: error instanceof LoadError && error.failure === 'offline' ? 'offline' : 'gone', error }),
      );
    });
  } finally {
    clearTimeout(timer);
    signal?.removeEventListener('abort', onAbort);
  }
}

let updateChecked = false;
let downAt: number | null = null;
let downGen = 0;
let meta: Meta | null = null;
let metaP: Promise<Meta | null> | null = null;
let metaBusy = false;
let features = new Set<string>();
const metaListeners = new Set<(meta: Meta) => void>();

const setDown = (at: number | null) => { downAt = at; downGen++; };
globalThis.addEventListener?.('online', () => { if (downAt != null) setDown(null); });

const fail = (reason: KanteFailure, message: string, code?: Code): KanteError => Object.assign(new Error(message), { reason, code });
const waited = () => { const dt = downAt == null ? NaN : Date.now() - downAt; return dt < 0 || dt >= RETRY_MS; };
const available = () => !!BASE && (downAt == null || waited());
const unsent = (err: RpcFailure) => err.code === CODE.Internal && err.rawMessage.startsWith('serialize binary');
const notSent = (err: RpcFailure) => fail('refused', 'engine: the request could not be sent: ' + err.rawMessage, CODE.InvalidArgument);

function retrying(): () => void {
  if (!waited()) return () => {};
  const prev = downAt;
  setDown(Date.now());
  const gen = downGen;
  return () => { if (downGen === gen) setDown(prev); };
}

function noClient(got: Exclude<Got, { rpc: EngineRpc }>, mark: boolean, giveBack: () => void): KanteError {
  if (got.failure === 'offline' && mark) setDown(Date.now());
  else giveBack();
  if (got.failure === 'gone' && !updateChecked && typeof scriptFailed === 'function') {
    updateChecked = true;
    scriptFailed(import.meta.url);
  }
  const why = got.failure === 'slow' ? 'its client is still loading'
    : got.failure === 'gone' ? reloadNote(got.error, 'to reach the engine') || 'its client could not be loaded' : 'its client did not load';
  return fail('down', 'engine: ' + why, CODE.Unavailable);
}

function answered() {
  setDown(null);
  if (!meta && !metaBusy) setTimeout(ready, 0);
}

interface CallOptions { timeout?: number; pinned?: boolean; quiet?: boolean; early?: boolean }
const tOf = (a: object): number | undefined => ('t' in a && typeof a.t === 'number' ? a.t
  : 'position' in a && a.position && typeof a.position === 'object' && 't' in a.position && typeof a.position.t === 'number' ? a.position.t : undefined);

async function call<T extends object>(
  ask: (rpc: EngineRpc['client'], o: RpcOptions) => Promise<T>,
  { timeout = 8000, pinned = false, quiet = false, early: isEarly = false }: CallOptions = {},
): Promise<T> {
  if (!BASE) throw fail('off', 'engine switched off');
  const giveBack = quiet ? () => {} : retrying();
  const era = CLOCK.era();
  const got = await clientWithin(!isEarly, timeout + LOAD_MS);
  if (!('rpc' in got)) throw noClient(got, !quiet, giveBack);
  const { rpc } = got;
  const ctl = new AbortController();
  const timer = setTimeout(() => ctl.abort(), timeout);
  let came = NaN;
  try {
    let data: T;
    try {
      data = await ask(rpc.client, {
        signal: ctl.signal,
        onHeader: (h) => { came = cameAt.get(h) ?? performance.now(); CLOCK.noteDate(h.get('date'), came, era); },
      });
    } catch (e) {
      const err = rpc.errorOf(e);
      if (ctl.signal.aborted) throw fail('down', 'engine: too slow', CODE.DeadlineExceeded);
      if (unsent(err)) throw notSent(err);
      if (NO.has(err.code)) { answered(); throw fail('refused', 'engine: ' + err.message, err.code); }
      throw fail('down', 'engine: ' + (err.rawMessage || err.codeName || 'no answer'), err.code);
    }
    if (!Number.isFinite(came)) came = performance.now();
    if (!pinned) CLOCK.noteT(tOf(data), came, era);
    answered();
    return data;
  } catch (e) {
    if ((e as KanteError).reason === 'down' && !quiet) setDown(Date.now());
    else giveBack();
    throw e;
  } finally {
    clearTimeout(timer);
  }
}

function ready(force?: boolean, isEarly = false): Promise<Meta | null> {
  if (!BASE) return Promise.resolve(null);
  if (meta && !force) return Promise.resolve(meta);
  if (metaBusy) {
    if (force) client().catch(() => {});
    return metaP!;
  }
  metaBusy = true;
  metaP = call((rpc, o) => rpc.getMeta({}, o), { timeout: 4000, early: isEarly }).then((m) => {
    meta = m;
    features = new Set(m.features);
    for (const fn of [...metaListeners]) { try { fn(m); } catch (e) { console.error(e); } }
    return meta;
  }, () => meta).finally(() => { metaBusy = false; });
  return metaP;
}

async function* streamVehicles(bbox: BBox, signal: AbortSignal): AsyncGenerator<VehiclesResponse> {
  if (!BASE) throw fail('off', 'engine switched off');
  const giveBack = retrying();
  const era = CLOCK.era();
  const got = await clientWithin(true, 8000 + LOAD_MS, signal);
  if (!('rpc' in got)) {
    if (got.failure === 'aborted') { giveBack(); return; }
    throw noClient(got, true, giveBack);
  }
  const { rpc } = got;
  const stream = rpc.client.streamVehicles({ bbox }, {
    signal,
    onHeader: (h) => { CLOCK.noteDate(h.get('date'), performance.now(), era); },
  });
  try {
    for await (const res of stream) {
      CLOCK.noteT(res.t, performance.now(), era);
      answered();
      yield res;
    }
    giveBack();
  } catch (e) {
    if (signal.aborted) { giveBack(); return; }
    const err = rpc.errorOf(e);
    if (unsent(err)) { giveBack(); throw notSent(err); }
    if (NO.has(err.code) || err.code === CODE.ResourceExhausted) { answered(); throw fail('refused', 'engine: ' + err.message, err.code); }
    setDown(Date.now());
    throw fail('down', 'engine: ' + (err.rawMessage || err.codeName || 'no answer'), err.code);
  }
}

const uicOf = (stationId: string | null | undefined) => {
  const m = /^st:Parentch:1:sloid:(\d{1,5})$/.exec(stationId || '');
  return m ? String(8500000 + Number(m[1])) : null;
};
const stationIdOf = (uic: string | number) => {
  const n = Number(uic);
  return n > 8500000 && n < 8600000 ? 'st:Parentch:1:sloid:' + (n - 8500000) : null;
};

export const KANTE = {
  base: BASE,
  fromLink,
  ignored,
  RETRY_MS,
  available,
  ok: (): boolean => !!meta,
  ready: (force?: boolean): Promise<Meta | null> => ready(force),
  load: (): void => { if (BASE) client().catch(() => {}); },
  has: (f: string): boolean => features.has(f) && !(f === 'stream' && CLOCK.simulated()),
  onMeta: (fn: (meta: Meta) => void): (() => void) => { metaListeners.add(fn); return () => metaListeners.delete(fn); },
  failure: (e: unknown): KanteFailure | null => (e && typeof e === 'object' && 'reason' in e ? (e as KanteError).reason : null),
  uicOf,
  stationIdOf,
  meta: (): Promise<Meta> => call((rpc, o) => rpc.getMeta({}, o)),
  search: (req: KanteAsk<typeof SearchRequestSchema>, { quiet = false } = {}): Promise<SearchResponse> =>
    call((rpc, o) => rpc.search(req, o), { timeout: 3000, quiet }),
  reverse: (pos: Coord): Promise<Place> => call((rpc, o) => rpc.reverse({ pos }, o), { timeout: 3000 }),
  departures: (req: KanteAsk<typeof DeparturesRequestSchema>): Promise<DeparturesResponse> =>
    call((rpc, o) => rpc.departures({ ...req, time: req.time ?? CLOCK.simS() }, o)),
  trip: (id: string, date: string): Promise<Trip> => call((rpc, o) => rpc.getTrip({ id, date, t: CLOCK.simS() }, o)),
  vehicles: (bbox: BBox, t?: number): Promise<VehiclesResponse> =>
    call((rpc, o) => rpc.vehicles({ bbox, t: t ?? CLOCK.simS() }, o), { pinned: t != null }),
  streamVehicles,
  due: (req: KanteAsk<typeof DueRequestSchema>, ms?: number): Promise<DueResponse> =>
    call((rpc, o) => rpc.due({ ...req, t: req.t ?? CLOCK.simS() }, o), { timeout: ms || 6000, pinned: req.t != null }),
  plan: (req: KanteAsk<typeof PlanRequestSchema>): Promise<PlanResponse> =>
    call((rpc, o) => rpc.plan(req.time != null || req.page ? req : { ...req, time: CLOCK.simS() }, o), { timeout: 15000 }),
  walk: (req: KanteAsk<typeof WalkRequestSchema>): Promise<Walk> =>
    call((rpc, o) => rpc.planWalk(req.time != null ? req : { ...req, time: CLOCK.simS() }, o)),
  formation: (evu: string, date: string, train: string): Promise<Formation> =>
    call((rpc, o) => rpc.getFormation({ evu, date, train }, o), { quiet: true }),
  shareSave: (journey: KanteAsk<typeof SharedJourneySchema>): Promise<{ id: string; app: string }> =>
    call((rpc, o) => rpc.saveShare(journey, o), { timeout: 2500 }),
  shareGet: (id: string): Promise<SharedJourney> => call((rpc, o) => rpc.getShare({ id }, o)),
};
ready(false, true);
