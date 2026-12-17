export type LoadFailure = 'offline' | 'updated' | 'stuck';

export class LoadError extends Error {
  failure: LoadFailure;
  constructor(message: string, failure: LoadFailure) {
    super(message);
    this.failure = failure;
  }
}

export function reloadNote(e: unknown, action: string): string | null {
  if (!(e instanceof LoadError) || e.failure === 'offline') return null;
  return e.failure === 'updated' ? `The app has been updated. Reload the page ${action}.` : `It could not be loaded. Reload the page ${action}.`;
}

const graph = new Map<string, string[]>();
const loaded = new Set<string>();
if (typeof document !== 'undefined') {
  const at = (file: string) => new URL(file, document.baseURI).href;
  const data = document.getElementById('bundle-files');
  if (data) for (const [file, imports] of Object.entries(JSON.parse(data.textContent!) as Record<string, string[]>)) graph.set(at(file), imports.map(at));
  for (const el of document.querySelectorAll<HTMLLinkElement | HTMLScriptElement>('link[rel="modulepreload"], script[type="module"][src]')) {
    loaded.add(at(el.getAttribute('href') || el.getAttribute('src')!));
  }
}

function filesOf(url: string): string[] {
  const out = new Set<string>();
  const add = (f: string) => { if (out.has(f)) return; out.add(f); for (const g of graph.get(f) || []) add(g); };
  add(url);
  return [...out];
}

const statusOf = (f: string, r: Response) => (r.ok && /\.m?js$/.test(new URL(f).pathname) && /^text\/html/i.test(r.headers.get('content-type') || '') ? 404 : r.status);

async function check(files: string[], fresh: boolean): Promise<void> {
  const answers = await Promise.all(files.map((f) => fetch(f, fresh ? { cache: 'no-store' } : {}).then((r) => statusOf(f, r), () => 0)));
  const bad = files.filter((_, i) => answers[i] < 200 || answers[i] > 299);
  if (!bad.length) return;
  const gone = bad.some((f) => answers[files.indexOf(f)] === 404 || answers[files.indexOf(f)] === 410);
  throw new LoadError('Could not load ' + bad.join(', '), gone ? 'updated' : 'offline');
}

const parts = new Map<string, Promise<unknown>>();
const stuck = new Set<string>();

export function load<T>(base: string, part: () => Promise<T>): Promise<T> {
  if (!/^https?:/.test(base)) return part();
  const spec = /^\(\)\s*=>\s*import\("([^"]+)"\)$/.exec(String(part).trim());
  const url = spec && new URL(spec[1], base).href;
  if (!url || !graph.has(url)) return Promise.reject(new LoadError('Not a part of the bundle: ' + String(part), 'stuck'));
  if (!parts.has(url)) {
    const p = (async () => {
      if (stuck.has(url)) throw new LoadError('A failed download of ' + url + ' is kept by the browser', 'stuck');
      const files = filesOf(url).filter((f) => !loaded.has(f));
      await check(files, false);
      try {
        const mod = await part();
        for (const f of files) loaded.add(f);
        return mod;
      } catch {
        stuck.add(url);
        await check(files, true);
        throw new LoadError('Could not load ' + url, 'stuck');
      }
    })();
    parts.set(url, p);
    p.catch(() => parts.delete(url));
  }
  return parts.get(url) as Promise<T>;
}
