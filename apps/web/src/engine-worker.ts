// The engine in the browser: a worker that answers its questions as the server does, with the server's live data. What is to be done when is said by its
// session (local-engine.ts); here are the network, and the files that are kept for the time without it.
import * as kanteProgram from 'kante-program';
import type { EngineAsk, EngineSaid } from './engine-rpc.ts';
import { runEngine, steadyClock, type Got, type Program, type Task } from './local-engine.ts';

const KEPT = 'santiago-engine-',
  LAST = 'santiago-engine',
  /** The program's memory only ever grows: when it has grown beyond this and nothing is asked for a while, another worker takes over. */
  ANEW_BYTES = 300e6,
  /** What the session is told of a file that came but could not be kept, and the files that everybody loads for that. */
  NOT_KEPT = 507,
  SET = /^client\/[^/]+\/(footpaths|shapes)\//,
  MAX_FILES = 4000,
  SPARE_FILES = 500;
const program = kanteProgram as unknown as Program;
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
/** Deliberately separate from get and its in-flight network requests. */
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
  if (got.status !== 200) return got;
  bad.delete(url);
  const put = (kept?.put(url, new Response(got.data!.slice())) ?? Promise.reject(new Error('no storage'))).then(
    () => true,
    () => false,
  );
  puts.set(url, put);
  void put.then(() => puts.get(url) === put && puts.delete(url));
  // Those that are only to be kept came for nothing where the disk is full. (Of the others that only means that they are loaded again.)
  return SET.test(path) && !(await put) ? { ...got, status: NOT_KEPT } : got;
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
      .filter((r) => /\/(ground|near|search)\//.test(r.url))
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
  else if (kind === 'none') answer({ later: /Later$/.test(code), noPaths: /^Paths/.test(code) });
  else if (kind === 'servers') answer({ elsewhere: true });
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
  ({ memory } = await program.default({ module_or_path: wasm }));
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
      if (m.type === 'ask') asked.add(m.id), session.ask(m.id, m.method, m.request, m.alone, clock());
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
