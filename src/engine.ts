// Client for the Kante engine (kante/ in this repository): the team's own journey planner, with exact
// boarding points, a multi-level walking network and live data. It is hosted at kante.omniroute.app.
// Journeys, departure boards and live data all come from here; there is no other timetable behind it.
//
// This is the one place that knows where the engine is and whether it is up:
//   - The address: APP_CONFIG.kanteUrl (config.js; '' switches it off), else the hosted engine. ?kante=off or
//     ?engine=off in the page address switches it off; ?kante=<url> picks an engine on this machine (localhost,
//     127.x, [::1]) for testing. Any other ?kante=<url> is ignored: what the page sends the engine says where you
//     look and where you are going, so a link must not choose who gets it.
//   - How it is asked: the engine's API is one protobuf schema (kante/proto/kante/v1/engine.proto), served over
//     gRPC-Web; src/gen/ is the code made from it (`npm run proto`), and its messages are what every call returns.
//     The client (src/engine-rpc.ts) is loaded when it is first needed: it is Connect and protobuf's runtime, and
//     making it builds the descriptors of the whole schema (together some 140 kB and 40 ms of a slow phone's start),
//     so the page does not wait for it before its first map (src/main.ts: load()). The meta is asked for at once all
//     the same: its request is sent as the page starts, and the client's first GetMeta is given its answer (and the
//     time it came, for the clock).
//   - Whether it is up: a failed request (no answer, too slow, a failure of the engine, too busy) marks it down; any
//     answer marks it up again. Nothing is held back while it is down: every caller asks at its own pace (the live
//     trips every 30 s, the vehicles every 15 s, the meta every RETRY_MS), so each attempt is a real request.
//     Only search skips the engine while it is down (available()), and asks it again RETRY_MS after a failure.
//   - What it has: its meta (GetMeta), asked once it can be reached, lists its optional features ('due', 'stream', …).
//   - What time it is: every request made while the clock is simulated (developer mode, ?clock=; src/clock.ts) asks
//     for that time (`time` or `t`, as each call takes it; the live stream has none, so it is not offered then),
//     and every answer tells the page's clock the engine's time: its Date header, and the `t` it was worked out for
//     (Vehicles, Due, a trip's position), unless the request asked for a time of its own.
//
// Every call returns the engine's answer, or throws a KanteError: off (no engine), down (the request failed) or
// refused (the engine answered no: a gRPC status such as INVALID_ARGUMENT or NOT_FOUND, e.g. no route found or an
// unknown station). The answers are described in kante/proto/kante/v1/engine.proto and kante/docs/LIVE-API.md.
import type { CallOptions as RpcOptions, Code } from '@connectrpc/connect';
import type { DescMessage, MessageInitShape } from '@bufbuild/protobuf';
import type {
  BBox, Coord, CreateLiveShareRequestSchema, CreateLiveShareResponse, LiveShare, UpdateLiveShareRequestSchema, UpdateLiveShareResponse, DeparturesRequestSchema, DeparturesResponse, SituationsRequestSchema, SituationsResponse, DueRequestSchema, DueResponse, Formation, Meta, Place,
  PlanRequestSchema, PlanResponse, SearchRequestSchema, SearchResponse, SharedJourney, SharedJourneySchema, Trip, VehiclesResponse, Walk,
  WalkRequestSchema, WatchTripRequestSchema, WatchTripResponse,
} from './gen/kante/v1/engine_pb.js';
import type { EngineRpc, RpcFailure } from './engine-rpc.ts';
import { CODE, REQUEST_HEADERS } from './grpc-web.ts';
import { LoadError, load, reloadNote } from './lazy.ts';
import { CLOCK } from './now.ts';

/** One written direction of a walk, as walkDirections() (src/app/sheet-content.ts) lists them. */
export interface KanteWalkDir {
  kind: 'depart' | 'walk' | 'stairs-up' | 'stairs-down';
  text: string;
  coords: LngLat[];
  /** A floor change: the floors it leads from and to. */
  connector?: string;
  from?: number;
  to?: number;
}
/** Where a walk changes floor, and between which floors. */
export interface KanteFloorChange { at: LngLat; from: number; to: number; connector?: string }
/** The time picker's choice: leave at or arrive by; date "2026-11-21", time "14:05"; nothing or '' = today, now. */
export type KanteTimeQuery = { mode?: 'dep' | 'arr'; date?: string | null; time?: string | null };

/** Which engine the page uses: `url` null = none; `ignored`: a ?kante= address in the link that was not followed. */
export interface KanteEngineUrl { url: string | null; fromLink: boolean; ignored?: string }
/** Why a call failed. off: the page has no engine (config.js, ?engine=off, ?kante=off); down: the request failed
 *  (no answer, too slow, a failure of the engine, too busy); refused: the engine said no to this request (`code`:
 *  INVALID_ARGUMENT, NOT_FOUND, FAILED_PRECONDITION …: no route found, an unknown station), and is up. */
export type KanteFailure = 'off' | 'down' | 'refused';
/** `code`: the gRPC status the engine answered with (none: no answer). */
export interface KanteError extends Error { reason: KanteFailure; code?: Code }

/** A request to the engine as a plain object: the fields of its message (engine.proto), every one optional. */
export type KanteAsk<S extends DescMessage> = MessageInitShape<S>;

const DEFAULT_URL = 'https://kante.omniroute.app';
const RETRY_MS = 30000;
// ms after the page starts when the client is loaded if nothing has asked for it (a page without the map)
const LOAD_ANYWAY_MS = 4000;
// ms a call waits for the client's module beyond its own timeout (a slow download: the call fails, the engine is not
// marked down, and the module goes on loading for the next call)
const LOAD_MS = 5000;

// A URL's origin (scheme, host, port), or null when it is not an http(s) URL
function originOf(u: string | null | undefined) {
  try {
    const x = new URL(String(u || '').trim());
    return /^https?:$/.test(x.protocol) ? x.origin : null;
  } catch (e) {
    return null;
  }
}
const isLocalUrl = (u: string | null | undefined) => /^https?:\/\/(localhost|127\.\d+\.\d+\.\d+|\[::1\])(:\d+)?$/i.test(u || '');

// → { url (null = off), fromLink, ignored (a ?kante= link that was not followed) }
// A link may only switch the engine off, or point it at one on this machine (or the configured one): the engine
// learns where you are looking and where you are going, so a link must not pick someone else's.
function engineUrl(search?: string | null, config?: { kanteUrl?: unknown } | null): KanteEngineUrl {
  const sp = new URLSearchParams(search || '');
  if (sp.get('engine') === 'off') return { url: null, fromLink: true };
  const c = config && config.kanteUrl;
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

// The meta's request, sent as the page starts (as the client sends it: src/engine-rpc.ts), and the client's fetch,
// which gives its answer to the first GetMeta (that call's signal aborts it). A request that fails is not given, nor
// one sent RETRY_MS ago or more: that GetMeta is sent again (the page may have started offline).
const META_URL = BASE + '/kante.v1.Engine/GetMeta';
const cameAt = new WeakMap<Headers, number>(); // (when it came: performance.now())
let early: { res: Promise<Response>; ctl: AbortController; at: number } | null = null;
if (BASE) {
  const ctl = new AbortController();
  const res = fetch(META_URL, {
    redirect: 'error', method: 'POST', headers: REQUEST_HEADERS, body: new Uint8Array(5), signal: ctl.signal,
  }).then((r) => { cameAt.set(r.headers, performance.now()); return r; }, (e) => {
    if (early?.res === res) early = null;
    throw e;
  });
  res.catch(() => {}); // (a failure after it is given is the call's)
  early = { res, ctl, at: Date.now() };
}
const send: typeof fetch = (input, init) => {
  if (!early || String(input) !== META_URL) return fetch(input, init);
  const { res, ctl, at } = early, signal = init?.signal;
  early = null;
  const age = Date.now() - at;
  if (age < 0 || age >= RETRY_MS) { ctl.abort(); return fetch(input, init); }
  if (signal?.aborted) ctl.abort(signal.reason);
  else signal?.addEventListener('abort', () => ctl.abort(signal.reason), { once: true });
  return res;
};
// The engine's API over gRPC-Web (binary): one client for every call, once it is wanted (now: client(), and every
// call but the meta asked as the page starts; load() once the map has drawn; LOAD_ANYWAY_MS after the start)
let rpcP: Promise<EngineRpc> | null = null, want!: () => void;
const wanted = new Promise<void>((r) => { want = r; });
function client(now = true): Promise<EngineRpc> {
  if (now) want();
  return rpcP ??= wanted.then(() => load(import.meta.url, () => import('./engine-rpc.ts'))).then(
    (m) => m.engineRpc(BASE || 'http://localhost', send),
    (e) => { rpcP = null; throw e; }, // (asked again by the next call)
  );
}
if (BASE) setTimeout(() => client().catch(() => {}), LOAD_ANYWAY_MS);
/** The client, or why a call has none: offline (its module could not be fetched), slow (not there within `ms`),
 *  gone (the site has been updated since the page loaded, or the browser keeps a failed download: src/lazy.ts),
 *  aborted (`signal`). now = false: the meta asked as the page starts, which waits until the client is wanted. */
type Got = { rpc: EngineRpc } | { failure: 'offline' | 'slow' | 'gone' | 'aborted'; error?: unknown };
async function clientWithin(now: boolean, ms: number, signal?: AbortSignal): Promise<Got> {
  if (!now) await wanted;
  let timer: ReturnType<typeof setTimeout> | undefined, onAbort = () => {};
  try {
    return await new Promise<Got>((done) => {
      timer = setTimeout(() => done({ failure: 'slow' }), ms);
      onAbort = () => done({ failure: 'aborted' });
      if (signal?.aborted) onAbort();
      signal?.addEventListener('abort', onAbort, { once: true });
      client().then((rpc) => done({ rpc }),
        (error) => done({ failure: error instanceof LoadError && error.failure === 'offline' ? 'offline' : 'gone', error }));
    });
  } finally {
    clearTimeout(timer);
    signal?.removeEventListener('abort', onAbort);
  }
}
/** A call that has no client: only offline marks the engine down (`mark`), as a request that cannot reach it does;
 *  otherwise the retry is given back. Gone: only a reload helps, which scriptFailed (src/inline/updated.ts) makes
 *  once if the site has been updated. */
let updateChecked = false;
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
// when the last request failed (null: it did not); downGen counts the changes to it
let downAt: number | null = null, downGen = 0;
const setDown = (at: number | null) => { downAt = at; downGen++; };
// The phone back online: a failure while it was offline says nothing about the engine, so it is asked at once (search
// waits RETRY_MS for a down engine: the list refilled as the connection comes would have no stops). Registered as the
// page starts, before any search's own 'online' handler (search-places.ts), so it runs first.
globalThis.addEventListener?.('online', () => { if (downAt != null) setDown(null); });
let meta: Meta | null = null, metaP: Promise<Meta | null> | null = null, metaBusy = false, features = new Set<string>();
// called whenever the meta answers (the add-ons that need one of its features wait for it: src/extensions/host.ts)
const metaListeners = new Set<(meta: Meta) => void>();

// A down engine counts as available again RETRY_MS after the failure (wall clock: it runs on while the phone sleeps;
// a clock set back ends the wait), until the next request is sent: that one is the retry, and while it is on its
// way the callers that wait for the engine (search) wait RETRY_MS more
const waited = () => { const dt = downAt == null ? NaN : Date.now() - downAt; return dt < 0 || dt >= RETRY_MS; };
const available = () => !!BASE && (downAt == null || waited());
// A request starts: if it is the retry, the wait starts again; the function returned gives the retry back, for a
// request that ends saying nothing about the engine (never sent, aborted), unless something has changed it since
function retrying(): () => void {
  if (!waited()) return () => {};
  const prev = downAt;
  setDown(Date.now());
  const gen = downGen;
  return () => { if (downGen === gen) setDown(prev); };
}
const fail = (reason: KanteFailure, message: string, code?: Code): KanteError => Object.assign(new Error(message), { reason, code });
// The statuses the engine says no to a request with (it is up: kante/proto's conventions); any other failure is a
// failed request: UNAVAILABLE, DEADLINE_EXCEEDED, RESOURCE_EXHAUSTED (too busy), INTERNAL, UNKNOWN (no answer, or not
// the API's), UNIMPLEMENTED (an engine without this call), and PERMISSION_DENIED / UNAUTHENTICATED, which Connect makes
// of an HTTP 403 / 401 from something in between (a proxy, Cloudflare blocking the request), never of the engine
const NO = new Set<Code>([CODE.InvalidArgument, CODE.NotFound, CODE.FailedPrecondition, CODE.OutOfRange]);
// A request that could not be put into protobuf (a NaN where the schema has an integer: coord() of no position) never
// left the page: refused as the engine would refuse it, not a sign that the engine is down
const unsent = (err: RpcFailure) => err.code === CODE.Internal && err.rawMessage.startsWith('serialize binary');
const notSent = (err: RpcFailure) => fail('refused', 'engine: the request could not be sent: ' + err.rawMessage, CODE.InvalidArgument);
// The engine answered (a refusal included): it is up, and its features are asked for if they are not known yet
function answered() {
  setDown(null);
  if (!meta && !metaBusy) setTimeout(ready, 0);
}

/** timeout: ms for the whole answer. pinned: the request asks for a time of its own (not now, nor the simulated
 *  clock's): its answer's `t` is that time, not the engine's now, so the clock does not learn from it. quiet: a
 *  failure says nothing about the engine (it asks another service for this: the train formation), so it is not
 *  marked down. */
interface CallOptions { timeout?: number; pinned?: boolean; quiet?: boolean; early?: boolean }
/** The time an answer was worked out for, where it says (unix s). */
const tOf = (a: object): number | undefined => ('t' in a && typeof a.t === 'number' ? a.t
  : 'position' in a && a.position && typeof a.position === 'object' && 't' in a.position && typeof a.position.t === 'number' ? a.position.t : undefined);

/** Every call to the engine goes through here: `ask` makes it with the client, the signal and the header callback
 *  given. The timeout starts once the client is there, which is waited for LOAD_MS longer at most; early: the meta
 *  asked as the page starts, which does not load the client (it waits until something else wants it). */
async function call<T extends object>(ask: (rpc: EngineRpc['client'], o: RpcOptions) => Promise<T>,
  { timeout = 8000, pinned = false, quiet = false, early = false }: CallOptions = {}): Promise<T> {
  if (!BASE) throw fail('off', 'engine switched off');
  const giveBack = quiet ? () => {} : retrying(); // (a quiet call is not the retry: it says nothing about the engine)
  const era = CLOCK.era();
  const got = await clientWithin(!early, timeout + LOAD_MS);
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
      throw fail('down', 'engine: ' + (err.rawMessage || err.codeName || 'no answer'), err.code); // offline, failed, too busy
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

// The meta, once it has answered (null while the engine is off or can't be reached). Asked again by whoever
// calls this while it is not known (src/app/live-engine.ts: every RETRY_MS); force: also when it is known; early: the
// page has just started (it is not what loads the client).
function ready(force?: boolean, early = false): Promise<Meta | null> {
  if (!BASE) return Promise.resolve(null);
  if (meta && !force) return Promise.resolve(meta);
  if (metaBusy) {
    if (force) client().catch(() => {}); // (wanted now: the meta asked as the page started is read without waiting)
    return metaP!;
  }
  metaBusy = true;
  metaP = call((rpc, o) => rpc.getMeta({}, o), { timeout: 4000, early }).then((m) => {
    meta = m;
    features = new Set(m.features);
    for (const fn of [...metaListeners]) { try { fn(m); } catch (e) { console.error(e); } }
    return meta;
  }, () => meta).finally(() => { metaBusy = false; });
  return metaP;
}

/** The live vehicles in `bbox` as they move (StreamVehicles): an answer like Vehicles' every few seconds, until
 *  `signal` aborts or the stream ends. Throws a KanteError as a call does (when it cannot start, or breaks off). */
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
    giveBack(); // (ended before any answer)
  } catch (e) {
    if (signal.aborted) { giveBack(); return; }
    const err = rpc.errorOf(e);
    if (unsent(err)) { giveBack(); throw notSent(err); }
    // (too many streams open: the engine is up and says no to this one stream, as the old event stream's 503 did)
    if (NO.has(err.code) || err.code === CODE.ResourceExhausted) { answered(); throw fail('refused', 'engine: ' + err.message, err.code); }
    setDown(Date.now());
    throw fail('down', 'engine: ' + (err.rawMessage || err.codeName || 'no answer'), err.code);
  }
}

// Station ids: the engine uses "st:Parentch:1:sloid:7000", the rest of the app the UIC number 8507000.
// Swiss stations only; anything else gives null.
const uicOf = (stationId: string | null | undefined) => {
  const m = /^st:Parentch:1:sloid:(\d{1,5})$/.exec(stationId || '');
  return m ? String(8500000 + Number(m[1])) : null;
};
// The language the engine's service alerts are asked in (their texts come in German, French, Italian and English):
// the app's, else English, which the page's translation then turns into the app's (src/app/disruptions-ui.ts).
// (APP_LANG read as loosely as this: the tools that check this module without the page's translate.ts know no APP_LANG)
const sxLang = () => (globalThis as { APP_LANG?: { pick(l: string[]): string } }).APP_LANG?.pick(['de', 'fr', 'it', 'en']) || 'en';
const stationIdOf = (uic: string | number) => {
  const n = Number(uic);
  return n > 8500000 && n < 8600000 ? 'st:Parentch:1:sloid:' + (n - 8500000) : null;
};

export const KANTE = {
  /** The engine's address without a trailing slash; '' when it is switched off. */
  base: BASE,
  /** The address came from the page's link (?kante=, ?engine=off). */
  fromLink,
  /** A ?kante= address in the link that was not followed (only an engine on this machine is). */
  ignored,
  /** ms between two tries of the meta while it cannot be reached (src/app/live-engine.ts). */
  RETRY_MS,
  /** Switched on, and its last request did not fail (or failed RETRY_MS ago or more, and no request has been sent since). */
  available,
  /** The meta has answered once (its features are known). */
  ok: (): boolean => !!meta,
  /** The engine's meta: asked when it is not known yet (or with force), else the one it gave. null: off, or not reachable. */
  ready: (force?: boolean): Promise<Meta | null> => ready(force),
  /** Loads the client now if it is not yet (src/main.ts, once the map has drawn: the meta asked as the page started
   *  is answered then, unless a call has loaded it before). */
  load: (): void => { if (BASE) client().catch(() => {}); },
  /** Whether the engine has an optional part ('due', 'stream', …), by its meta. */
  // (the live stream is of now only: not while the clock is simulated, when the vehicles are polled at that time)
  has: (f: string): boolean => features.has(f) && !(f === 'stream' && CLOCK.simulated()),
  /** `fn` is called every time the meta answers (the features may have changed); returns its remover. */
  onMeta: (fn: (meta: Meta) => void): (() => void) => { metaListeners.add(fn); return () => metaListeners.delete(fn); },
  /** Why a call threw: one of KanteFailure, or null for an error that did not come from a call. */
  failure: (e: unknown): KanteFailure | null => (e && typeof e === 'object' && 'reason' in e ? (e as KanteError).reason : null),
  /** "st:Parentch:1:sloid:7000" → "8507000"; null for anything but a Swiss station. */
  uicOf,
  /** 8507000 → "st:Parentch:1:sloid:7000"; null for anything but a Swiss UIC number. */
  stationIdOf,
  meta: (): Promise<Meta> => call((rpc, o) => rpc.getMeta({}, o)),
  /** The engine's type-ahead search: stations, addresses and places, nearest to `near` first among equals. quiet: a
   *  failure does not mark the engine down (a request made ahead, while you type: search-places.ts typeAhead()). */
  search: (req: KanteAsk<typeof SearchRequestSchema>, { quiet = false } = {}): Promise<SearchResponse> =>
    call((rpc, o) => rpc.search(req, o), { timeout: 3000, quiet }),
  /** What is at a point, for a dropped pin: with the "reverse-poi" feature, a named place within 30 m first, and
   *  `distM` from the point to it (src/places.ts reverse()). */
  reverse: (pos: Coord): Promise<Place> => call((rpc, o) => rpc.reverse({ pos }, o), { timeout: 3000 }),
  /** A station's or a boarding point's departures (`at`), from `time` (default now). */
  departures: (req: KanteAsk<typeof DeparturesRequestSchema>): Promise<DeparturesResponse> =>
    call((rpc, o) => rpc.departures({ lang: sxLang(), ...req, time: req.time ?? CLOCK.simS() }, o)),
  /** date: the trip's operating day, "2026-11-21". */
  trip: (id: string, date: string): Promise<Trip> => call((rpc, o) => rpc.getTrip({ id, date, t: CLOCK.simS() }, o)),
  /** The vehicles in `bbox` at `t` (default now). */
  vehicles: (bbox: BBox, t?: number): Promise<VehiclesResponse> =>
    call((rpc, o) => rpc.vehicles({ bbox, t: t ?? CLOCK.simS() }, o), { pinned: t != null }),
  /** The live vehicles in `bbox` as they move: see streamVehicles(). Only while has('stream'). */
  streamVehicles,
  /** What is about to stop at a place (kante/docs/LIVE-API.md); ms: the timeout. */
  due: (req: KanteAsk<typeof DueRequestSchema>, ms?: number): Promise<DueResponse> =>
    call((rpc, o) => rpc.due({ ...req, t: req.t ?? CLOCK.simS() }, o), { timeout: ms || 6000, pinned: req.t != null }),
  // (a page of more journeys has its time in its cursor)
  plan: (req: KanteAsk<typeof PlanRequestSchema>): Promise<PlanResponse> =>
    call((rpc, o) => rpc.plan(req.time != null || req.page ? { lang: sxLang(), ...req } : { lang: sxLang(), ...req, time: CLOCK.simS() }, o), { timeout: 15000 }),
  walk: (req: KanteAsk<typeof WalkRequestSchema>): Promise<Walk> =>
    call((rpc, o) => rpc.planWalk(req.time != null ? req : { ...req, time: CLOCK.simS() }, o)),
  /** A train's formation (the Train Formation Service, through the engine's key): evu "SBBP", date "2026-11-24",
   *  train "1083". Refused with FAILED_PRECONDITION when the engine has no key, NOT_FOUND when there is none. */
  formation: (evu: string, date: string, train: string): Promise<Formation> =>
    call((rpc, o) => rpc.getFormation({ evu, date, train }, o), { quiet: true }),
  /** Keeps a shared journey (src/shared-journey.ts) → its id, and the app its /s/<id> page leads to. Quick: the Share
   *  button waits for it. */
  shareSave: (journey: KanteAsk<typeof SharedJourneySchema>): Promise<{ id: string; app: string }> =>
    call((rpc, o) => rpc.saveShare(journey, o), { timeout: 2500 }),
  /** The service alerts (SIRI-SX) valid now (or from `from` to `to`) of some stations, lines or a box: only while
   *  has('situations'); `available` false when the engine has none (no feed), which is not "none". Quiet: a failure
   *  does not mark the engine down (src/app/disruptions-ui.ts asks it beside the boards and journeys). */
  situations: (req: KanteAsk<typeof SituationsRequestSchema>): Promise<SituationsResponse> =>
    call((rpc, o) => rpc.situations({ lang: sxLang(), from: CLOCK.simS(), ...req }, o), { quiet: true, pinned: true }),
  /** The language the alerts are asked in: 'de', 'fr', 'it' or 'en'. */
  sxLang,
  /** A kept shared journey, as it was sent. */
  shareGet: (id: string): Promise<SharedJourney> => call((rpc, o) => rpc.getShare({ id }, o)),
  /** Web Push (has('push'), docs/notifications.md): the engine's VAPID public key, which browsers subscribe with;
   *  null when it sends no push messages. */
  pushKey: (): string | null => (features.has('push') && meta?.pushKey) || null,
  /** The engine watches a trip for this browser's push subscription and sends its notifications (one trip a
   *  subscription: another replaces it). Quiet: a refusal says nothing about the rest of the engine. */
  watchTrip: (req: KanteAsk<typeof WatchTripRequestSchema>): Promise<WatchTripResponse> =>
    call((rpc, o) => rpc.watchTrip(req, o), { timeout: 5000, quiet: true, pinned: true }),
  /** The subscription's watch taken back (none: nothing). */
  unwatchTrip: (endpoint: string): Promise<unknown> =>
    call((rpc, o) => rpc.unwatchTrip({ endpoint }, o), { timeout: 5000, quiet: true, pinned: true }),
  // ---- live trip sharing (src/live-share.ts, docs/live-share.md). Quiet: they do not mark the engine down (the
  //      traveller's updates go on in the background, and the one following asks every 20 s).
  /** Starts sharing the trip live → its id, the token that updates and ends it, the app its link leads to. */
  liveCreate: (req: KanteAsk<typeof CreateLiveShareRequestSchema>): Promise<CreateLiveShareResponse> =>
    call((rpc, o) => rpc.createLiveShare(req, o), { timeout: 4000, quiet: true }), // ("too many" is no sign the engine is down)
  /** Where the traveller is now → when the share ends by itself. */
  liveUpdate: (req: KanteAsk<typeof UpdateLiveShareRequestSchema>): Promise<UpdateLiveShareResponse> =>
    call((rpc, o) => rpc.updateLiveShare(req, o), { quiet: true }),
  /** Stops sharing. */
  liveEnd: (id: string, token: string): Promise<unknown> => call((rpc, o) => rpc.endLiveShare({ id, token }, o), { quiet: true }),
  /** A live share as its link shows it. */
  liveGet: (id: string): Promise<LiveShare> => call((rpc, o) => rpc.getLiveShare({ id }, o), { quiet: true }),
};
ready(false, true);
