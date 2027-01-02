// Rust computes every query. The worker loads session files and keeps them for offline use.
import * as kanteProgram from 'kante-program';
import type { EngineAsk, EngineSaid } from './engine-rpc.ts';
import { runEngine, steadyClock, type Got, type Program, type Task } from './local-engine.ts';

const KEPT = 'santiago-engine-',
  LAST = 'santiago-engine',
  /** The program's memory only ever grows: when it has grown beyond this and nothing is asked for a while, another worker takes over. */
  ANEW_BYTES = 300e6,
  MAX_FILES = 4000,
  SPARE_FILES = 500;
declare const __KANTE_THREADS__: string;
async function loadProgram(wasm: string): Promise<{ program: Program; memory: WebAssembly.Memory }> {
  if (self.crossOriginIsolated && typeof Worker === 'function') {
    try {
      const dir = new URL(__KANTE_THREADS__, self.location.href);
      const [pool, module] = await Promise.all([
        import(new URL('pool.mjs', dir).href),
        WebAssembly.compileStreaming(fetch(new URL('kante_client_bg.wasm', dir))),
      ]);
      return await pool.start(2, module);
    } catch {
      // The pool may be unavailable offline or nested workers may be blocked.
    }
  }
  const program = kanteProgram as unknown as Program;
  return { program, memory: (await program.default({ module_or_path: wasm })).memory };
}
const say = (m: EngineSaid, transfer: Transferable[] = []) => (self as unknown as Worker).postMessage(m, transfer);
const none = () => undefined;
const clock = steadyClock();
let server = '',
  memory: WebAssembly.Memory,
  engine: ReturnType<typeof runEngine> | undefined,
  why = '',
  noted = '';
/** What the page asked before the engine was there; the questions without an answer yet. */
const early: EngineAsk[] = [],
  asked = new Set<number>();

const last = () => caches.open(LAST).catch(none);
const read = async (what: string) => (await last())?.match(`/${what}`).catch(none);
const note = async (what: string, body: BodyInit) =>
  void (await last())?.put(`/${what}`, new Response(body)).catch(none);
/** This worker has done, and its memory is free again. `isSoon`: worth another try before long. */
function off(isSoon: boolean): void {
  say({ type: 'off', why, isSoon });
  self.close();
}

/** Files that could not be read: no copy of them is good, the browser's own included. */
const bad = new Set<string>();
async function fetched(path: string, pauseMs: number, cache: RequestCache): Promise<Got> {
  const stop = new AbortController();
  let timer = setTimeout(() => stop.abort(), pauseMs);
  try {
    const r = await fetch(`${server}/${path}`, { credentials: 'omit', redirect: 'error', cache, signal: stop.signal }),
      came = clock(),
      parts: BlobPart[] = [],
      body = r.status === 200 ? r.body?.getReader() : undefined;
    for (let part; body && !(part = await body.read()).done; parts.push(part.value as BlobPart)) {
      clearTimeout(timer);
      timer = setTimeout(() => stop.abort(), pauseMs);
    }
    return {
      status: r.status,
      data: new Uint8Array(await new Blob(parts).arrayBuffer()),
      etag: r.headers.get('etag') ?? '',
      date: Date.parse(r.headers.get('date') ?? '') / 1000 || 0,
      came,
    };
  } finally {
    clearTimeout(timer);
  }
}
/** Of the files of a release: `client/<release>/…`. */
let shelf = { release: '', kept: Promise.resolve<Cache | undefined>(undefined) };
function keptFor(path: string): Promise<Cache | undefined> {
  const release = path.split('/')[1]!;
  if (shelf.release !== release) shelf = { release, kept: caches.open(KEPT + release).catch(none) };
  return shelf.kept;
}
async function get(path: string, pauseMs: number, etag: string): Promise<Got> {
  if (path.startsWith('live/')) {
    const got = await fetched(path, pauseMs, 'no-cache');
    // (the browser has asked for a newer one itself, and says 200 either way)
    return etag && got.status === 200 && got.etag === etag ? { ...got, status: 304 } : got;
  }
  if (path === 'client/release.json') return fetched(path, pauseMs, 'no-store');
  const it = coming.get(path) ?? piece(path, pauseMs).finally(() => coming.delete(path));
  coming.set(path, it);
  return it;
}
const coming = new Map<string, Promise<Got>>(),
  /** What is still being kept. */
  puts = new Map<string, Promise<unknown>>();
async function onDisk(path: string): Promise<Got> {
  const url = `${server}/${path}`,
    kept = await keptFor(path),
    there = bad.has(url) ? undefined : await kept?.match(url).catch(none);
  return there?.status === 200 ? { status: 200, data: new Uint8Array(await there.arrayBuffer()) } : { status: 0 };
}
async function piece(path: string, pauseMs: number): Promise<Got> {
  const there = await onDisk(path);
  if (there.status === 200) return there;
  const url = `${server}/${path}`,
    kept = await keptFor(path);
  const got = await fetched(path, pauseMs, bad.has(url) ? 'reload' : 'default');
  // (a full disk only means that it is loaded again)
  if (got.status === 200 && kept) {
    bad.delete(url);
    const put = kept.put(url, new Response(got.data!.slice())).catch(none);
    puts.set(url, put);
    void put.then(() => puts.get(url) === put && puts.delete(url));
  }
  return got;
}
async function drop(path: string): Promise<void> {
  const url = `${server}/${path}`;
  bad.add(url);
  await puts.get(url);
  await (await keptFor(path))?.delete(url).catch(none);
}
async function tidy(release: string): Promise<void> {
  for (const k of await caches.keys().catch(() => []))
    if (k.startsWith(KEPT) && k !== KEPT + release) await caches.delete(k);
  // Of the oldest pieces some go once there are very many. (When one was used last, the browser does not say.)
  const kept = await caches.open(KEPT + release).catch(none),
    all = (await kept?.keys().catch(() => [])) ?? [];
  if (all.length > MAX_FILES)
    for (const k of all
      .filter((r) => /\/(ground|detail|near|search)\//.test(r.url))
      .slice(0, all.length - MAX_FILES + SPARE_FILES))
      await kept!.delete(k);
}
/** Only where the next one finds the timetable without the server. */
async function anew(): Promise<void> {
  if (memory.buffer.byteLength <= ANEW_BYTES) return;
  const { release } = JSON.parse(noted) as { release: string },
    path = `client/${release}/base.bin`;
  if (!(await (await keptFor(path))?.match(`${server}/${path}`).catch(none))) return;
  if ((await (await read('release'))?.text().catch(none)) !== noted || asked.size) return;
  say({ type: 'anew' });
  self.close();
}

function told({ kind, id, text, code, live, soon, data }: Task): void {
  const answer = (m: Partial<EngineSaid & { type: 'answer' }>, transfer?: Transferable[]) =>
    asked.delete(id) && say({ type: 'answer', id, live, ...m }, transfer);
  if (kind === 'done') answer({ done: data! }, [data!.buffer as ArrayBuffer]);
  else if (kind === 'refused') answer({ code, message: text });
  else if (kind === 'none') answer({ later: code === 'Later' });
  else if (kind === 'open')
    void read('meta')
      .then((r) => r?.arrayBuffer())
      .catch(none)
      .then((m) => say({ type: 'ready', meta: m && new Uint8Array(m) }));
  else if (kind === 'closed') off(soon);
  else if (kind === 'note') void note('release', (noted = text));
  else if (kind === 'drop') void drop(text);
  else if (kind === 'tidy') void tidy(text);
  else if (kind === 'quiet') void anew();
  else if (kind === 'log') why = text;
}

async function start(wasm: string, again: boolean): Promise<void> {
  noted = (await (await read('release'))?.text().catch(none)) ?? '';
  // Whether the server has anything for it at all is found out before the program is loaded.
  let first = again && noted ? undefined : await get('client/release.json', 6000, '').catch((): Got => ({ status: 0 }));
  if (first && first.status !== 200 && (first.status === 404 || !noted)) {
    const isNone = first.status === 404;
    why = isNone ? 'the server has no files for it' : 'the server does not answer';
    return off(!isNone);
  }
  const { program, memory: programMemory } = await loadProgram(wasm);
  memory = programMemory;
  const session = new program.Session(noted || undefined, again, clock());
  engine = runEngine(session, {
    clock,
    told,
    kept: onDisk,
    get: (...a) => {
      const it = a[0] === 'client/release.json' && first;
      first = undefined;
      return it ? Promise.resolve(it) : get(...a);
    },
    crashed: (e) => ((why = String(e)), say({ type: 'broke' }), self.close()),
  });
  engine.say(() => session.front(true, clock()));
  hear = (m) =>
    engine!.say(() => {
      if (m.type === 'ask') asked.add(m.id), session.ask(m.id, m.method, m.request, true, clock());
      else if (m.type === 'prepare') session.prepare(m.request, true, clock());
      else if (m.type === 'abort') asked.delete(m.id), session.cancel(m.id, clock());
    });
  for (const m of early.splice(0)) hear(m);
}
let hear = (m: EngineAsk): void => void early.push(m);
self.onmessage = ({ data: m }: MessageEvent<EngineAsk>) => {
  if (m.type === 'start') {
    ({ server } = m);
    start(m.wasm, !!m.again).catch((e) => ((why = String(e)), off(false)));
  } else if (m.type === 'meta') void note('meta', m.meta as BodyInit);
  else hear(m);
};
