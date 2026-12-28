// Answers the engine's questions in the browser, as the server does (local-engine.ts), with the server's live data.
// Loads the timetable and pieces of the map from `/client/` of the server, and keeps them for the time without it.
import * as program from 'kante-program';
import type { EngineAsk, EngineSaid } from './engine-rpc.ts';
import { openEngine, type LocalEngine, type Program } from './local-engine.ts';

interface Release {
  format: number;
  release: string;
  trips: string;
  feed: string;
}
/** A release's files and what is kept of them; a question keeps to those it began with. */
interface Shelf {
  base: string;
  kept: Cache | null;
}
interface Open {
  release: string;
  engine: LocalEngine;
}

const KEPT = 'santiago-engine-',
  LAST = 'santiago-engine',
  LIVE_MS = 25e3,
  LIVE_OLD_MS = 60e3,
  NO_LIVE_MS = 15e3,
  LIVE_WAIT_MS = 4000,
  FILE_WAIT_MS = 20e3,
  CHECK_MS = 30 * 60e3,
  REST_MS = 5e3,
  /** The program's memory only ever grows: when it has grown beyond this and nothing is asked for so long, another worker takes over. */
  ANEW_MS = 60e3,
  ANEW_BYTES = 300e6;
const MAX_FILES = 4000,
  SPARE_FILES = 500;
const say = (m: EngineSaid, transfer: Transferable[] = []) => (self as unknown as Worker).postMessage(m, transfer);
const asked = new Map<number, AbortController>();
let server = '',
  wasm = '',
  again = false,
  loaded: Promise<Program> | undefined,
  memory: WebAssembly.Memory | undefined,
  now: Open | null = null;
let preparing: AbortController | null = null;
let live: { at: number; etag: string; ok: boolean } = { at: 0, etag: '', ok: false },
  checkedAt = 0,
  opening: Promise<void> | null = null,
  refreshing: Promise<boolean> | null = null;

async function get(url: string, ms: number, init: RequestInit = {}, signal?: AbortSignal): Promise<Response> {
  // (AbortSignal.any() is newer than some of the browsers)
  const stop = new AbortController(),
    end = () => stop.abort(),
    timer = setTimeout(end, ms);
  if (signal?.aborted) end();
  signal?.addEventListener('abort', end, { once: true });
  try {
    const r = await fetch(url, { credentials: 'omit', redirect: 'error', ...init, signal: stop.signal }),
      body = r.body && r.status === 200 ? await r.arrayBuffer() : null;
    return new Response(body, { status: r.status, headers: r.headers });
  } finally {
    clearTimeout(timer);
    signal?.removeEventListener('abort', end);
  }
}
const bytes = async (r: Response) => new Uint8Array(await r.arrayBuffer());
const last = () => caches.open(LAST).catch(() => null);
const noted = async (what: string) => (await last())?.match(`/${what}`).catch(() => undefined);
const note = async (what: string, body: BodyInit) =>
  void (await last())?.put(`/${what}`, new Response(body)).catch(() => {});

/** Files that could not be read: no copy of them is good, the browser's own included. */
const bad = new Set<string>(),
  keeping = new Map<string, Promise<unknown>>();
async function broken({ base, kept }: Shelf, name: string): Promise<void> {
  const url = `${base}/${name}.bin`;
  bad.add(url);
  await keeping.get(url);
  await kept?.delete(url).catch(() => {});
}
/** This worker has done, and its memory is free again. */
function off(why: string): void {
  say({ type: 'off', why });
  self.close();
}
/** After a crash the program's memory is not to be relied on. */
const crashed = (e: unknown): boolean => e instanceof WebAssembly.RuntimeError && (off(String(e)), true);
/** On their way for what was called off since. */
const coming = new Map<string, Promise<Uint8Array>>();
function file(shelf: Shelf, name: string, signal?: AbortSignal): Promise<Uint8Array> {
  const url = `${shelf.base}/${name}.bin`,
    there = coming.get(url);
  if (there) return there;
  const p = fetched(shelf, url, name, signal).finally(() => coming.delete(url));
  coming.set(url, p);
  return p;
}
async function fetched({ kept }: Shelf, url: string, name: string, signal?: AbortSignal): Promise<Uint8Array> {
  const had = await kept?.match(url).catch(() => undefined);
  if (had) return bytes(had);
  const r = await get(url, FILE_WAIT_MS, bad.has(url) ? { cache: 'reload' } : {}, signal);
  if (!r.ok) throw new Error(`${name}: ${r.status}`);
  const data = await bytes(r);
  bad.delete(url);
  // (a full disk only means that it is loaded again)
  const stored = kept
    ?.put(url, new Response(data.slice()))
    .catch(() => {})
    .finally(() => keeping.delete(url));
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
/** The delays and all that, not older than a minute. False: they cannot be had. */
function freshLive(): Promise<boolean> {
  const age = Date.now() - live.at;
  if (age >= 0 && age < (live.ok ? LIVE_MS : NO_LIVE_MS)) return Promise.resolve(live.ok);
  const fresh = (refreshing ??= refresh().finally(() => {
    refreshing = null;
  }));
  // (not waited for while those there are hardly older)
  return live.ok && age >= 0 && age < LIVE_OLD_MS ? Promise.resolve(true) : fresh;
}
async function refresh(): Promise<boolean> {
  const { engine } = now!;
  try {
    const r = await get(`${server}/live/now`, LIVE_WAIT_MS, { cache: 'no-cache' }),
      etag = r.headers.get('etag') ?? '';
    if (!r.ok) throw new Error(`live: ${r.status}`);
    if (!live.ok || !etag || etag !== live.etag) {
      const data = await bytes(r);
      if (now?.engine !== engine) return false;
      await engine.setLive(data, Date.parse(r.headers.get('date') ?? '') / 1000 || undefined);
    }
    if (now?.engine !== engine) return false; // (another release meanwhile)
    live = { at: Date.now(), etag, ok: true };
  } catch (e) {
    if (crashed(e) || now?.engine !== engine) return false;
    if (live.ok) await engine.setLive(null);
    if (now?.engine !== engine) return false;
    live = { at: Date.now(), etag: '', ok: false };
    // Perhaps the server has another timetable by now.
    if (Date.now() - checkedAt > 60e3) reopen();
  }
  return live.ok;
}
const reopen = () =>
  void (opening ??= start().finally(() => {
    opening = null;
  }));

/** The newest release there is, or the one of last time if the server does not answer. */
async function newest(): Promise<Release | null> {
  try {
    const r = await get(`${server}/client/release.json`, 6000, { cache: 'no-store' });
    if (r.ok) return (await r.json()) as Release;
    if (r.status === 404) return null;
  } catch {
    /* the one of last time */
  }
  return (await noted('release'))?.json().catch(() => null) ?? null;
}
async function start(): Promise<void> {
  checkedAt = Date.now();
  try {
    // In another's place: with its files, at once. Whether there is a newer release is found out a minute later.
    let next: Release | null = again
      ? await noted('release').then(
          (r) => r?.json() ?? null,
          () => null,
        )
      : null;
    if (next) checkedAt -= CHECK_MS - 60e3;
    again = false;
    next ??= await newest();
    if (!next) return off('no files');
    const Kante = await (loaded ??= program.default({ module_or_path: wasm }).then((made) => {
      ({ memory } = made);
      return program.Kante as Program;
    }));
    if (next.format !== Kante.format()) return off('files for another version');
    if (next.release === now?.release) return;
    if (!/^[0-9a-f]{16}$/.test(next.release)) throw new Error('no such release');
    // The old one answers until the new timetable is here.
    const kept = await caches.open(KEPT + next.release).catch(() => null),
      shelf = { base: `${server}/client/${next.release}`, kept },
      base = await file(shelf, 'base'),
      old = now;
    [now, live] = [null, { at: 0, etag: '', ok: false }];
    await old?.engine.close();
    let engine: LocalEngine;
    try {
      engine = openEngine(Kante, base, {
        file: (name, signal) => file(shelf, name, signal),
        live: liveFile,
        broken: (name) => void broken(shelf, name),
      });
    } catch (e) {
      throw (void broken(shelf, 'base'), e);
    }
    now = { release: next.release, engine };
    await note('release', JSON.stringify(next));
    for (const k of await caches.keys().catch(() => []))
      if (k.startsWith(KEPT) && k !== KEPT + next.release) await caches.delete(k);
    // Of the oldest pieces some go once there are very many (the timetable, asked for first, stays).
    const all = (await kept?.keys().catch(() => [])) ?? [];
    if (all.length > MAX_FILES)
      for (const k of all
        .filter((r) => /\/(ground|near|search)\//.test(r.url))
        .slice(0, all.length - MAX_FILES + SPARE_FILES))
        await kept!.delete(k);
    const meta = await noted('meta');
    say({ type: 'ready', feed: engine.feed, meta: meta && (await bytes(meta)) });
  } catch (e) {
    if (crashed(e)) return;
    if (now) return; // (the old one goes on; the next check tries again)
    off(String(e));
  }
}
let pause: ReturnType<typeof setTimeout> | undefined,
  atWork = 0;
async function busy(work: () => Promise<void>): Promise<void> {
  clearTimeout(pause);
  atWork++;
  await work().finally(() => --atWork);
  if (atWork) return;
  clearTimeout(pause);
  pause = setTimeout(() => {
    void now?.engine.rest().catch(crashed);
    if ((memory?.buffer.byteLength ?? 0) > ANEW_BYTES) pause = setTimeout(() => void anew(), ANEW_MS - REST_MS);
  }, REST_MS);
}
/** Only where the next one finds the timetable without the server. */
async function anew(): Promise<void> {
  const of = now?.release,
    kept = of && (await caches.open(KEPT + of).catch(() => null)),
    base = kept && (await kept.match(`${server}/client/${of}/base.bin`).catch(() => null)),
    last = (await noted('release'))?.json().catch(() => null) as Promise<Release | null> | undefined;
  if (!base || (await last)?.release !== of || atWork || opening || now?.release !== of) return;
  say({ type: 'anew' });
  self.close();
}
async function answer({ id, method, request, alone }: EngineAsk & { type: 'ask' }): Promise<void> {
  const stop = new AbortController(),
    t0 = performance.now();
  asked.set(id, stop);
  preparing?.abort();
  const tell = (m: { done?: Uint8Array; code?: string; message?: string; noLive?: boolean; elsewhere?: boolean }) =>
    say(
      { type: 'answer', id, live: live.ok, ms: performance.now() - t0, ...m },
      m.done ? [m.done.buffer as ArrayBuffer] : [],
    );
  try {
    // (after another worker: asked before this one is open)
    if (!now) await opening;
    if (stop.signal.aborted) return tell({});
    if (Date.now() - checkedAt > CHECK_MS) reopen();
    if (now && !(await freshLive()) && !alone) return tell({ noLive: true });
    if (!now) return tell({});
    const a = await now.engine.ask(method, request, stop.signal);
    tell(
      'elsewhere' in a ? { elsewhere: true } : 'done' in a ? { done: a.done } : { code: a.code, message: a.message },
    );
  } catch (e) {
    if (!crashed(e)) tell({});
  } finally {
    asked.delete(id);
  }
}
async function prepare(request: Uint8Array): Promise<void> {
  preparing?.abort();
  const stop = (preparing = new AbortController());
  if (!now) await opening;
  if (!now || stop.signal.aborted) return;
  void freshLive();
  await now.engine.prepare(request, stop.signal).catch(crashed);
}
self.onmessage = ({ data: m }: MessageEvent<EngineAsk>) => {
  if (m.type === 'start') {
    [server, wasm, again] = [m.server, m.wasm, !!m.again];
    reopen();
  } else if (m.type === 'meta') void note('meta', m.meta as BodyInit);
  else if (m.type === 'abort') asked.get(m.id)?.abort();
  else if (m.type === 'prepare') void busy(() => prepare(m.request));
  else void busy(() => answer(m));
};
