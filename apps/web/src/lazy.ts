export type LoadFailure = 'offline' | 'updated' | 'stuck';
export class LoadError extends Error {
  failure: LoadFailure;
  files?: string[];
  constructor(message: string, failure: LoadFailure, files?: string[]) {
    super(message);
    this.failure = failure;
    if (files) this.files = files;
  }
}
export const reloadNote = (e: unknown, action: string): string | null =>
  !(e instanceof LoadError) || e.failure === 'offline'
    ? null
    : `${e.failure === 'updated' ? 'The app has been updated' : 'It could not be loaded'}. Reload the page ${action}.`;
const graph = new Map<string, string[]>(),
  loaded = new Set<string>(),
  parts = new Map<string, Promise<unknown>>(),
  stuck = new Set<string>();
const inFlight = new Map<string, Promise<boolean>>();
type LinkLike = {
  rel: string;
  href: string;
  fetchPriority?: string;
  relList?: { supports?(v: string): boolean };
  addEventListener(type: string, fn: () => void, opts?: { once?: boolean }): void;
  remove(): void;
};
type DocLike = {
  baseURI: string;
  head?: { append(n: unknown): void } | null;
  getElementById?(id: string): { textContent: string | null } | null;
  querySelectorAll?(s: string): Iterable<{ getAttribute(n: string): string | null }>;
  createElement?(tag: string): LinkLike;
};
const doc = (globalThis as { document?: DocLike }).document;
const canModulePreload = (() => {
  try {
    return !!doc?.head && !!doc.createElement?.('link')?.relList?.supports?.('modulepreload');
  } catch {
    return false;
  }
})();
if (doc) {
  const at = (file: string) => new URL(file, doc.baseURI).href,
    data = doc.getElementById?.('bundle-files');
  if (data?.textContent) {
    const raw = JSON.parse(data.textContent) as { f?: string[]; e?: number[][] } | Record<string, string[]>;
    if (Array.isArray(raw.f) && Array.isArray(raw.e)) {
      const urls = (raw.f as string[]).map(at);
      for (const [node, ...deps] of raw.e as number[][])
        graph.set(
          urls[node],
          deps.map((i) => urls[i]),
        );
    } else {
      for (const [file, imports] of Object.entries(raw as Record<string, string[]>))
        graph.set(at(file), imports.map(at));
    }
  }
  for (const el of doc.querySelectorAll?.('link[rel="modulepreload"], script[type="module"][src]') ?? []) {
    const file = at(el.getAttribute('href') || el.getAttribute('src')!);
    // Asked for by src/inline/look.ts and still on its way: it may yet fail
    if (canModulePreload && el.getAttribute('data-ahead') === '')
      inFlight.set(file, arrives(file, el as unknown as LinkLike));
    else loaded.add(file);
  }
}
function filesOf(url: string): string[] {
  const out = new Set([url]);
  for (const f of out) for (const g of graph.get(f) || []) out.add(g);
  return [...out];
}
const statusOf = (f: string, r: Response) =>
  r.ok && /\.m?js$/.test(new URL(f).pathname) && /^text\/html/i.test(r.headers.get('content-type') || '')
    ? 404
    : r.status;
async function check(files: string[], fresh: boolean): Promise<void> {
  const ans = await Promise.all(
    files.map((f) =>
      fetch(f, fresh ? { cache: 'no-store' } : { credentials: 'omit' }).then(
        async (r) => {
          const s = statusOf(f, r);
          if (!fresh && s >= 200 && s <= 299) await r.arrayBuffer().catch(() => {});
          return s;
        },
        () => 0,
      ),
    ),
  );
  const bad = files.filter((_, i) => ans[i] < 200 || ans[i] > 299);
  if (bad.length)
    throw new LoadError(
      'Could not load ' + bad.join(', '),
      ans.some((s) => s === 404 || s === 410) ? 'updated' : 'offline',
      bad,
    );
}
/** Whether a file that was asked for has come; one that has not is taken out of the page, to be asked for again. */
function arrives(f: string, link: LinkLike): Promise<boolean> {
  return new Promise((resolve) => {
    const done = (ok: boolean) => {
      if (ok) loaded.add(f);
      else link.remove();
      inFlight.delete(f);
      resolve(ok);
    };
    link.addEventListener('load', () => done(true), { once: true });
    link.addEventListener('error', () => done(false), { once: true });
  });
}
function preloadOne(f: string, priority?: 'low'): Promise<boolean> {
  if (loaded.has(f)) return Promise.resolve(true);
  let p = inFlight.get(f);
  if (!p) {
    const link = doc!.createElement!('link');
    link.rel = 'modulepreload';
    if (priority) link.fetchPriority = priority;
    link.href = f;
    inFlight.set(f, (p = arrives(f, link)));
    doc!.head!.append(link);
  }
  return p;
}
async function ensure(files: string[]): Promise<void> {
  if (!files.length) return;
  if (canModulePreload) {
    const ok = await Promise.all(files.map((f) => preloadOne(f)));
    const bad = files.filter((_, i) => !ok[i]);
    if (bad.length) await check(bad, true);
    return;
  }
  await check(files, false);
}
/** Downloads a part, after what is more urgent, without running it: load() then finds it there. */
export function fetchAhead(base: string, part: () => Promise<unknown>): void {
  const spec = /^\(\)\s*=>\s*import\("([^"]+)"\)$/.exec(String(part).trim()),
    url = spec && /^https?:/.test(base) && new URL(spec[1], base).href;
  if (url && graph.has(url) && canModulePreload) filesOf(url).forEach((f) => void preloadOne(f, 'low'));
}
export function load<T>(base: string, part: () => Promise<T>): Promise<T> {
  if (!/^https?:/.test(base)) return part();
  const spec = /^\(\)\s*=>\s*import\("([^"]+)"\)$/.exec(String(part).trim()),
    url = spec && new URL(spec[1], base).href;
  if (!url || !graph.has(url))
    return Promise.reject(new LoadError('Not a part of the bundle: ' + String(part), 'stuck'));
  if (!parts.has(url)) {
    const p = (async () => {
      if (stuck.has(url)) throw new LoadError('A failed download of ' + url + ' is kept by the browser', 'stuck');
      const files = filesOf(url).filter((f) => !loaded.has(f));
      await ensure(files);
      try {
        const mod = await part();
        files.forEach((f) => loaded.add(f));
        return mod;
      } catch {
        stuck.add(url);
        await check(filesOf(url), true);
        throw new LoadError('Could not load ' + url, 'stuck', [url]);
      }
    })();
    parts.set(url, p);
    p.catch(() => parts.delete(url));
  }
  return parts.get(url) as Promise<T>;
}
/** For a part one can do without: where only a reload would bring it, `say` so and go on with null. Without a connection it may still come. */
export const orWithout = <T>(part: Promise<T>, say: (e: LoadError) => void): Promise<T | null> =>
  part.catch((e: unknown) => {
    if (!(e instanceof LoadError) || e.failure === 'offline') throw e;
    say(e);
    return null;
  });
