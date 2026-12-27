// Scheduled journeys and places use the local worker. Live and shared data still use gRPC-Web.
import type { CallOptions as RpcOptions, Code } from '@connectrpc/connect';
import type { DescMessage, MessageInitShape } from '@bufbuild/protobuf';
import type {
  BBox, Coord, DeparturesRequestSchema, DueRequestSchema, Meta, PlanRequestSchema,
  SearchRequestSchema, SharedJourneySchema, VehiclesResponse, WalkRequestSchema,
} from './gen/kante/v1/engine_pb.js';
import type { EngineRpc, RpcFailure } from './engine-rpc.ts';
import { CODE, REQUEST_HEADERS } from './kante-api.ts';
import { LoadError, load, reloadNote } from './lazy.ts';
import { CLOCK } from './now.ts';
export interface KanteWalkDir { kind: 'depart' | 'walk' | 'stairs-up' | 'stairs-down'; text: string; coords: LngLat[]; connector?: string; from?: number; to?: number }
export interface KanteFloorChange { at: LngLat; from: number; to: number; connector?: string }
export type KanteTimeQuery = { mode?: 'dep' | 'arr'; date?: string | null; time?: string | null };
export interface KanteEngineUrl { url: string | null; fromLink: boolean; ignored?: string }
export type KanteFailure = 'off' | 'down' | 'refused';
export interface KanteError extends Error { reason: KanteFailure; code?: Code }
export type KanteAsk<S extends DescMessage> = MessageInitShape<S>;
const DEFAULT_URL = 'https://kante.omniroute.app', RETRY_MS = 30000, LOAD_ANYWAY_MS = 4000, LOAD_MS = 5000, LATE_MS = 100, UNREAD_MS = 1000;
const NO = new Set<Code>([CODE.InvalidArgument, CODE.NotFound, CODE.FailedPrecondition, CODE.OutOfRange]);
const isLocalUrl = (u: string | null | undefined) => /^https?:\/\/(localhost|127\.\d+\.\d+\.\d+|\[::1\])(:\d+)?$/i.test(u || '');
const originOf = (u: string | null | undefined) => {
  try { return ((x) => (/^https?:$/.test(x.protocol) ? x.origin : null))(new URL(String(u || '').trim())); } catch { return null; }
};
function engineUrl(search?: string | null, config?: { kanteUrl?: unknown } | null): KanteEngineUrl {
  const sp = new URLSearchParams(search || ''), c = config?.kanteUrl, q = sp.get('kante');
  if (sp.get('engine') === 'off') return { url: null, fromLink: true };
  const configured = c === '' || c === false || c === null ? null : (typeof c === 'string' && /^https?:\/\//i.test(c) ? c.trim() : DEFAULT_URL).replace(/\/+$/, '');
  if (q == null) return { url: configured, fromLink: false };
  if (/^(|off|none|0)$/i.test(q.trim())) return { url: null, fromLink: true };
  const o = originOf(q);
  if (o && isLocalUrl(o)) return { url: o, fromLink: true };
  return o && configured && o === originOf(configured) ? { url: configured, fromLink: false } : { url: configured, fromLink: false, ignored: q };
}
const g = globalThis as {
  location?: { search: string }; APP_CONFIG?: { kanteUrl?: unknown };
  scriptFailed?: (url: string) => void; addEventListener?: (type: string, fn: () => void) => void;
};
const { url, fromLink, ignored } = g.location ? engineUrl(g.location.search, g.APP_CONFIG) : { url: null, fromLink: false, ignored: undefined };
const BASE = url || '', META_URL = BASE + '/kante.v1.Engine/GetMeta', cameAt = new WeakMap<Headers, number>();
if (ignored) console.warn('Kante engine: ?kante= only accepts an engine on this machine; ignored', ignored);
let early: { res: Promise<Response>; ctl: AbortController; at: number } | null = null;
if (BASE) {
  const ctl = new AbortController();
  const res = fetch(META_URL, { redirect: 'error', method: 'POST', headers: REQUEST_HEADERS, body: new Uint8Array(5), signal: ctl.signal }).then(
    (r) => (cameAt.set(r.headers, performance.now()), r),
    (e) => {
      if (early?.res === res) early = null;
      throw e;
    });
  res.catch(() => {});
  early = { res, ctl, at: Date.now() };
}
const send: typeof fetch = (input, init) => {
  if (!early || String(input) !== META_URL) return fetch(input, init);
  const { res, ctl, at } = early, signal = init?.signal, age = Date.now() - at;
  early = null;
  if (age < 0 || age >= RETRY_MS) return (ctl.abort(), fetch(input, init));
  signal?.aborted ? ctl.abort(signal.reason) : signal?.addEventListener('abort', () => ctl.abort(signal.reason), { once: true });
  return res;
};
let rpcP: Promise<EngineRpc> | null = null, want!: () => void;
const wanted = new Promise<void>((r) => { want = r; });
function client(now = true): Promise<EngineRpc> {
  if (now) want();
  return rpcP ??= wanted.then(() => load(import.meta.url, () => import('./engine-rpc.ts'))).then(
    (m) => m.engineRpc(BASE || 'http://localhost', send),
    (e) => {
      rpcP = null;
      throw e;
    });
}
if (BASE) setTimeout(() => client().catch(() => {}), LOAD_ANYWAY_MS);
/** Calls `up` after `ms`; returns what stops it. Fired late, the page had stood still, and an answer that came meanwhile is not read yet: it gets a moment. */
function limit(ms: number, up: () => void): () => void {
  const due = performance.now() + ms;
  let timer = setTimeout(() => { if (performance.now() - due > LATE_MS) timer = setTimeout(up, UNREAD_MS); else up(); }, ms);
  return () => clearTimeout(timer);
}
type Got = { rpc: EngineRpc } | { failure: 'offline' | 'slow' | 'gone' | 'aborted'; error?: unknown };
async function clientWithin(now: boolean, ms: number, signal?: AbortSignal): Promise<Got> {
  if (!now) await wanted;
  let stop = () => {}, onAbort = () => {};
  try {
    return await new Promise<Got>((done) => {
      stop = limit(ms, () => done({ failure: 'slow' }));
      onAbort = () => done({ failure: 'aborted' });
      if (signal?.aborted) onAbort();
      signal?.addEventListener('abort', onAbort, { once: true });
      client().then((rpc) => done({ rpc }), (error) => done({ failure: error instanceof LoadError && error.failure === 'offline' ? 'offline' : 'gone', error }));
    });
  } finally {
    stop();
    signal?.removeEventListener('abort', onAbort);
  }
}
let updateChecked = false, downAt: number | null = null, downGen = 0, metaBusy = false, meta: Meta | null = null, metaP: Promise<Meta | null> | null = null;
let features = new Set<string>();
const metaListeners = new Set<(meta: Meta) => void>();
const setDown = (at: number | null) => ((downAt = at), ++downGen);
g.addEventListener?.('online', () => { if (downAt != null) setDown(null); });
const fail = (reason: KanteFailure, message: string, code?: Code): KanteError => Object.assign(new Error(message), { reason, code });
const waited = () => downAt != null && (Date.now() - downAt < 0 || Date.now() - downAt >= RETRY_MS);
const available = () => !!BASE && (downAt == null || waited());
const unsent = (err: RpcFailure) => err.code === CODE.Internal && err.rawMessage.startsWith('serialize binary');
function retrying(): () => void {
  if (!waited()) return () => {};
  const prev = downAt, gen = setDown(Date.now());
  return () => { if (downGen === gen) setDown(prev); };
}
const finishErr = (e: unknown, quiet: boolean, giveBack: () => void) =>
  ((e as KanteError).reason === 'down' && !quiet ? setDown(Date.now()) : giveBack());
function noClient(got: Exclude<Got, { rpc: EngineRpc }>, mark: boolean, giveBack: () => void): KanteError {
  got.failure === 'offline' && mark ? setDown(Date.now()) : giveBack();
  if (got.failure === 'gone' && !updateChecked && typeof g.scriptFailed === 'function') {
    updateChecked = true;
    g.scriptFailed(import.meta.url);
  }
  const why = got.failure === 'slow' ? 'its client is still loading'
    : got.failure === 'gone' ? reloadNote(got.error, 'to reach the engine') || 'its client could not be loaded' : 'its client did not load';
  return fail('down', 'engine: ' + why, CODE.Unavailable);
}
const answered = () => (setDown(null), void (!meta && !metaBusy && setTimeout(ready, 0)));
function mapError(rpc: EngineRpc, e: unknown, extraRefused?: Code): KanteError {
  const err = rpc.errorOf(e);
  if (unsent(err)) return fail('refused', 'engine: the request could not be sent: ' + err.rawMessage, CODE.InvalidArgument);
  if (NO.has(err.code) || (extraRefused != null && err.code === extraRefused)) return (answered(), fail('refused', 'engine: ' + err.message, err.code));
  return fail('down', 'engine: ' + (err.rawMessage || err.codeName || 'no answer'), err.code);
}
async function openRpc(now: boolean, ms: number, quiet: boolean, signal?: AbortSignal) {
  if (!BASE) throw fail('off', 'engine switched off');
  const giveBack = quiet ? () => {} : retrying(), era = CLOCK.era(), got = await clientWithin(now, ms, signal);
  if (!('rpc' in got)) {
    if (got.failure === 'aborted') return (giveBack(), null);
    throw noClient(got, !quiet, giveBack);
  }
  return { rpc: got.rpc, giveBack, era };
}
interface CallOptions { timeout?: number; pinned?: boolean; quiet?: boolean; early?: boolean }
const tOf = (a: object): number | undefined => ('t' in a && typeof a.t === 'number' ? a.t
  : 'position' in a && a.position && typeof a.position === 'object' && 't' in a.position && typeof a.position.t === 'number' ? a.position.t : undefined);
async function call<T extends object>(
  ask: (rpc: EngineRpc['client'], o: RpcOptions) => Promise<T>,
  { timeout = 8000, pinned = false, quiet = false, early: isEarly = false }: CallOptions = {},
): Promise<T> {
  const { rpc, giveBack, era } = (await openRpc(!isEarly, timeout + LOAD_MS, quiet))!;
  const ctl = new AbortController(), stop = limit(timeout, () => ctl.abort());
  let came = NaN;
  try {
    let data: T;
    try { data = await ask(rpc.client, { signal: ctl.signal, onHeader: (h) => CLOCK.noteDate(h.get('date'), (came = cameAt.get(h) ?? performance.now()), era) }); }
    catch (e) { throw ctl.signal.aborted ? fail('down', 'engine: too slow', CODE.DeadlineExceeded) : mapError(rpc, e); }
    if (!pinned) CLOCK.noteT(tOf(data), Number.isFinite(came) ? came : performance.now(), era);
    answered();
    return data;
  } catch (e) {
    finishErr(e, quiet, giveBack);
    throw e;
  } finally { stop(); }
}
function ready(force?: boolean, isEarly = false): Promise<Meta | null> {
  if (!BASE || (meta && !force)) return Promise.resolve(BASE ? meta : null);
  if (metaBusy) {
    if (force) client().catch(() => {});
    return metaP!;
  }
  metaBusy = true;
  return (metaP = call((rpc, o) => rpc.getMeta({}, o), { timeout: 4000, early: isEarly }).then((m) => {
    [meta, features] = [m, new Set(m.features)];
    for (const fn of [...metaListeners]) try { fn(m); } catch (e) { console.error(e); }
    return meta;
  }, () => meta).finally(() => { metaBusy = false; }));
}
async function* streamVehicles(bbox: BBox, signal: AbortSignal): AsyncGenerator<VehiclesResponse> {
  const opened = await openRpc(true, 8000 + LOAD_MS, false, signal);
  if (!opened) return;
  const { rpc, giveBack, era } = opened;
  try {
    for await (const res of rpc.client.streamVehicles({ bbox }, { signal, onHeader: (h) => CLOCK.noteDate(h.get('date'), performance.now(), era) })) {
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
const uicOf = (id: string | null | undefined) => (id && /^st:Parentch:1:sloid:(\d{1,5})$/.test(id) ? String(8500000 + +id.slice(20)) : null);
const stationIdOf = (uic: string | number) => (+uic > 8500000 && +uic < 8600000 ? 'st:Parentch:1:sloid:' + (+uic - 8500000) : null);
const local = () => load(import.meta.url, () => import('./local-engine.ts'));
let dates: Promise<Pick<Meta, 'validFrom' | 'validTo'> | null> | undefined;
function timetable() {
  return dates ??= fetch('kante-local/meta.json').then(async r => {
    if (!r.ok) throw new Error('No local timetable');
    return await r.json() as Pick<Meta, 'validFrom' | 'validTo'>;
  }).catch(() => { dates = undefined; return null; });
}
export const KANTE = {
  timetable,
  base: BASE, fromLink, ignored, RETRY_MS, available, uicOf, stationIdOf, streamVehicles,
  ok: () => !!meta, ready: (force?: boolean) => ready(force), load: () => { if (BASE) client().catch(() => {}); },
  has: (f: string) => ['via', 'via_place', 'search-tags', 'search-register', 'search-names', 'reverse-poi'].includes(f)
    || f !== 'departures-top-up' && features.has(f) && !(f === 'stream' && CLOCK.simulated()),
  onMeta: (fn: (meta: Meta) => void): (() => void) => (metaListeners.add(fn), () => metaListeners.delete(fn)),
  failure: (e: unknown): KanteFailure | null => (e && typeof e === 'object' && 'reason' in e ? (e as KanteError).reason : null),
  meta: () => call((rpc, o) => rpc.getMeta({}, o)),
  search: (req: KanteAsk<typeof SearchRequestSchema>, _options?: { quiet?: boolean }) => local().then(m => m.search(req)),
  reverse: (pos: Coord) => local().then(m => m.reverse(pos)),
  departures: (req: KanteAsk<typeof DeparturesRequestSchema>) => local().then(m => m.departures(req)),
  trip: (id: string, date: string) => local().then(m => m.trip(id, date)),
  vehicles: (bbox: BBox, t?: number) => call((rpc, o) => rpc.vehicles({ bbox, t: t ?? CLOCK.simS() }, o), { pinned: t != null }),
  due: (req: KanteAsk<typeof DueRequestSchema>, ms?: number) => call((rpc, o) => rpc.due({ ...req, t: req.t ?? CLOCK.simS() }, o), { timeout: ms || 6000, pinned: req.t != null }),
  plan: (req: KanteAsk<typeof PlanRequestSchema>) => local().then(m => m.plan(req)),
  walk: (req: KanteAsk<typeof WalkRequestSchema>) => local().then(m => m.walk(req)),
  formation: (evu: string, date: string, train: string) => call((rpc, o) => rpc.getFormation({ evu, date, train }, o), { quiet: true }),
  shareSave: (journey: KanteAsk<typeof SharedJourneySchema>) => call((rpc, o) => rpc.saveShare(journey, o), { timeout: 2500 }),
  shareGet: (id: string) => call((rpc, o) => rpc.getShare({ id }, o)),
};
ready(false, true);
