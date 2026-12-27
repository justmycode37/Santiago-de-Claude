// Answers the engine's questions in the browser, as the server does (local-engine.ts), with the server's live data.
// Loads the timetable and pieces of the map from `/client/` of the server, and keeps them for the time without it.
import * as program from 'kante-program';
import type { EngineAsk, EngineSaid } from './engine-rpc.ts';
import { openEngine, type LocalEngine, type Program } from './local-engine.ts';

interface Release { format: number; release: string; trips: string; feed: string }

const KEPT = 'santiago-engine-', LAST = 'santiago-engine', LIVE_MS = 25e3, NO_LIVE_MS = 15e3, LIVE_WAIT_MS = 4000, FILE_WAIT_MS = 20e3, CHECK_MS = 30 * 60e3;
const MAX_FILES = 4000, SPARE_FILES = 500;
const say = (m: EngineSaid, transfer: Transferable[] = []) => (self as unknown as Worker).postMessage(m, transfer);
const asked = new Map<number, AbortController>();
let server = '', wasm = '', loaded: Promise<Program> | undefined, engine: LocalEngine | null = null, release: Release | null = null;
let live: { at: number; etag: string; ok: boolean } = { at: 0, etag: '', ok: false }, checkedAt = 0, opening: Promise<void> | null = null, refreshing: Promise<boolean> | null = null, files: Cache | null = null;

async function get(url: string, ms: number, init: RequestInit = {}, signal?: AbortSignal): Promise<Response> {
  // (AbortSignal.any() is newer than some of the browsers)
  const stop = new AbortController(), end = () => stop.abort(), timer = setTimeout(end, ms);
  if (signal?.aborted) end();
  signal?.addEventListener('abort', end, { once: true });
  try {
    const r = await fetch(url, { credentials: 'omit', ...init, signal: stop.signal }), body = r.body && r.status === 200 ? await r.arrayBuffer() : null;
    return new Response(body, { status: r.status, headers: r.headers });
  } finally {
    clearTimeout(timer);
    signal?.removeEventListener('abort', end);
  }
}
const bytes = async (r: Response) => new Uint8Array(await r.arrayBuffer());
const last = () => caches.open(LAST).catch(() => null);
const noted = async (what: string) => (await last())?.match(`/${what}`).catch(() => undefined);
const note = async (what: string, body: BodyInit) => void (await last())?.put(`/${what}`, new Response(body)).catch(() => {});

const urlOf = (name: string) => `${server}/client/${release!.release}/${name}.bin`;
/** Files that could not be read: no copy of them is good, the browser's own included. */
const bad = new Set<string>(), keeping = new Map<string, Promise<unknown>>();
async function broken(name: string): Promise<void> {
  const url = urlOf(name), of = files;
  bad.add(url);
  await keeping.get(url);
  await of?.delete(url).catch(() => {});
}
/** After a crash the program's memory is not to be relied on: this worker has done. */
function crashed(e: unknown): boolean {
  if (!(e instanceof WebAssembly.RuntimeError)) return false;
  say({ type: 'off', why: String(e) });
  self.close();
  return true;
}
async function file(name: string, signal?: AbortSignal): Promise<Uint8Array> {
  const url = urlOf(name), kept = await files?.match(url).catch(() => undefined);
  if (kept) return bytes(kept);
  const r = await get(url, FILE_WAIT_MS, bad.has(url) ? { cache: 'reload' } : {}, signal);
  if (!r.ok) throw new Error(`${name}: ${r.status}`);
  const data = await bytes(r);
  bad.delete(url);
  // (a full disk only means that it is loaded again)
  const stored = files?.put(url, new Response(data.slice())).catch(() => {}).finally(() => keeping.delete(url));
  if (stored) keeping.set(url, stored);
  return data;
}
async function liveFile(name: string, signal?: AbortSignal): Promise<Uint8Array | null> {
  if (!live.ok) return null;
  const r = await get(`${server}/live/${name}`, FILE_WAIT_MS, { cache: 'no-cache' }, signal).catch((e) => {
    if (!signal?.aborted) live.at = 0; // (whether there is any live data still is found out before the next question)
    throw e;
  });
  if (r.status === 404) return null;
  if (!r.ok) throw new Error(`${name}: ${r.status}`);
  return bytes(r);
}
/** The delays and all that, not older than half a minute. False: they cannot be had. */
function freshLive(): Promise<boolean> {
  const age = Date.now() - live.at;
  if (age >= 0 && age < (live.ok ? LIVE_MS : NO_LIVE_MS)) return Promise.resolve(live.ok);
  return refreshing ??= refresh().finally(() => { refreshing = null; });
}
async function refresh(): Promise<boolean> {
  try {
    const r = await get(`${server}/live/now`, LIVE_WAIT_MS, { cache: 'no-store', headers: live.ok && live.etag ? { 'if-none-match': live.etag } : {} });
    if (r.status !== 304) {
      if (!r.ok) throw new Error(`live: ${r.status}`);
      await engine!.setLive(await bytes(r), Date.parse(r.headers.get('date') ?? '') / 1000 || undefined);
    }
    live = { at: Date.now(), etag: r.headers.get('etag') ?? live.etag, ok: true };
  } catch (e) {
    if (crashed(e)) return false;
    if (live.ok) await engine!.setLive(null);
    live = { at: Date.now(), etag: '', ok: false };
    // Perhaps the server has another timetable by now.
    if (Date.now() - checkedAt > 60e3) reopen();
  }
  return live.ok;
}
const reopen = () => void (opening ??= start().finally(() => { opening = null; }));

/** The newest release there is, or the one of last time if the server does not answer. */
async function newest(): Promise<Release | null> {
  try {
    const r = await get(`${server}/client/release.json`, 6000, { cache: 'no-store' });
    if (r.ok) return await r.json() as Release;
    if (r.status === 404) return null;
  } catch { /* the one of last time */ }
  return (await noted('release'))?.json().catch(() => null) ?? null;
}
async function start(): Promise<void> {
  checkedAt = Date.now();
  try {
    const Kante = await (loaded ??= program.default({ module_or_path: wasm }).then(() => program.Kante as Program)), next = await newest();
    if (!next || next.format !== Kante.format()) return void say({ type: 'off', why: next ? 'files for another version' : 'no files' });
    if (engine && next.release === release?.release) return;
    if (engine) await engine.close();
    [engine, release, live] = [null, next, { at: 0, etag: '', ok: false }];
    files = await caches.open(KEPT + next.release).catch(() => null);
    const base = await file('base');
    try { engine = openEngine(Kante, base, { file, live: liveFile, broken: (name) => void broken(name) }); } catch (e) { throw (void broken('base'), e); }
    await note('release', JSON.stringify(next));
    for (const k of await caches.keys().catch(() => [])) if (k.startsWith(KEPT) && k !== KEPT + next.release) await caches.delete(k);
    // Of the oldest pieces some go once there are very many (the timetable, asked for first, stays).
    const all = await files?.keys().catch(() => []) ?? [];
    if (all.length > MAX_FILES) for (const k of all.filter((r) => /\/(ground|near|search)\//.test(r.url)).slice(0, all.length - MAX_FILES + SPARE_FILES)) await files!.delete(k);
    const meta = await noted('meta');
    say({ type: 'ready', feed: engine.feed, meta: meta && await bytes(meta) });
  } catch (e) {
    if (crashed(e)) return;
    loaded = engine ? loaded : undefined;
    say({ type: 'off', why: String(e) });
  }
}
async function answer({ id, method, request, alone }: EngineAsk & { type: 'ask' }): Promise<void> {
  const stop = new AbortController(), t0 = performance.now();
  asked.set(id, stop);
  const tell = (m: { done?: Uint8Array; code?: string; message?: string }) =>
    say({ type: 'answer', id, live: live.ok, ms: performance.now() - t0, ...m }, m.done ? [m.done.buffer as ArrayBuffer] : []);
  try {
    if (Date.now() - checkedAt > CHECK_MS) reopen();
    if (!engine || (!(await freshLive()) && !alone)) return tell({});
    const a = await engine.ask(method, request, stop.signal);
    tell('elsewhere' in a ? {} : 'done' in a ? { done: a.done } : { code: a.code, message: a.message });
  } catch (e) {
    if (!crashed(e)) tell({});
  } finally { asked.delete(id); }
}
self.onmessage = ({ data: m }: MessageEvent<EngineAsk>) => {
  if (m.type === 'start') {
    [server, wasm] = [m.server, m.wasm];
    reopen();
  } else if (m.type === 'meta') void note('meta', m.meta as BodyInit);
  else if (m.type === 'abort') asked.get(m.id)?.abort();
  else void answer(m);
};
