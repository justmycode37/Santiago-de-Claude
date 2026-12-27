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
  (!(e instanceof LoadError) || e.failure === 'offline' ? null
    : `${e.failure === 'updated' ? 'The app has been updated' : 'It could not be loaded'}. Reload the page ${action}.`);
const graph = new Map<string, string[]>(), loaded = new Set<string>(), parts = new Map<string, Promise<unknown>>(), stuck = new Set<string>();
type DocLike = {
  baseURI: string; getElementById(id: string): { textContent: string | null } | null; querySelectorAll(s: string): Iterable<{ getAttribute(n: string): string | null }>;
};
const doc = (globalThis as { document?: DocLike }).document;
if (doc) {
  const at = (file: string) => new URL(file, doc.baseURI).href, data = doc.getElementById('bundle-files');
  if (data) {
    const raw = JSON.parse(data.textContent!) as { f?: string[]; e?: number[][] } | Record<string, string[]>;
    if (Array.isArray(raw.f) && Array.isArray(raw.e)) {
      const urls = (raw.f as string[]).map(at);
      for (const [node, ...deps] of raw.e as number[][]) graph.set(urls[node], deps.map((i) => urls[i]));
    } else {
      for (const [file, imports] of Object.entries(raw as Record<string, string[]>)) graph.set(at(file), imports.map(at));
    }
  }
  for (const el of doc.querySelectorAll('link[rel="modulepreload"], script[type="module"][src]')) loaded.add(at(el.getAttribute('href') || el.getAttribute('src')!));
}
function filesOf(url: string): string[] {
  const out = new Set([url]);
  for (const f of out) for (const g of graph.get(f) || []) out.add(g);
  return [...out];
}
const statusOf = (f: string, r: Response) => (r.ok && /\.m?js$/.test(new URL(f).pathname) && /^text\/html/i.test(r.headers.get('content-type') || '') ? 404 : r.status);
async function check(files: string[], fresh: boolean): Promise<void> {
  const ans = await Promise.all(files.map((f) => fetch(f, fresh ? { cache: 'no-store' } : {}).then((r) => statusOf(f, r), () => 0)));
  const bad = files.filter((_, i) => ans[i] < 200 || ans[i] > 299);
  if (bad.length) throw new LoadError('Could not load ' + bad.join(', '), ans.some((s) => s === 404 || s === 410) ? 'updated' : 'offline', bad);
}
export function load<T>(base: string, part: () => Promise<T>): Promise<T> {
  if (!/^https?:/.test(base)) return part();
  const spec = /^\(\)\s*=>\s*import\("([^"]+)"\)$/.exec(String(part).trim()), url = spec && new URL(spec[1], base).href;
  if (!url || !graph.has(url)) return Promise.reject(new LoadError('Not a part of the bundle: ' + String(part), 'stuck'));
  if (!parts.has(url)) {
    const p = (async () => {
      if (stuck.has(url)) throw new LoadError('A failed download of ' + url + ' is kept by the browser', 'stuck');
      const files = filesOf(url).filter((f) => !loaded.has(f));
      await check(files, false);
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
export const orWithout = <T>(part: Promise<T>, say: (e: LoadError) => void): Promise<T | null> => part.catch((e: unknown) => {
  if (!(e instanceof LoadError) || e.failure === 'offline') throw e;
  say(e);
  return null;
});
