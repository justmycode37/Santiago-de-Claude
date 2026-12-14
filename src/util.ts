// Small helpers shared by the page, its workers, the add-ons and the tests in Node: nothing of the page (that is
// src/dom.ts), and nothing runs as it loads.

/** A platform's or stop edge's name as it compares: "7A-D" → "7", "Kante H" → "H", "Bahnsteig 5" → "5", "Bstg. 3" →
 *  "3", "Steig B" → "B", "K1" → "K1", "–" → "". */
export function platformKey(p: string | number | null | undefined) {
  const s = String(p || '').toUpperCase()
    .replace(/^(GLEIS|GL\.|KANTE|QUAI|VOIE|BINARIO|STEG|PERRON|(?:BAHNSTEIG|BSTG|BUSSTEIG|STEIG)(?![A-ZÄÖÜ])\.?)\s*/, '').trim();
  const digits = /^\d+/.exec(s);
  return digits ? digits[0] : s.replace(/[^0-9A-Z]/g, '');
}

/** "850 m", "1.2 km" (to 10 m, at least 10 m). */
export const fmtDist = (m: number) => (Math.round(m / 10) >= 100 ? `${(Math.round(m / 100) / 10).toFixed(1)} km` : `${Math.max(10, Math.round(m / 10) * 10)} m`);

// onnxruntime-web, published with the site (scripts/build.mts: ort-<hash>/, the version in package.json): one version
// for Scan's photo model (stopvision.ts) and the AR camera's display reader (ppocr.ts, loaded by
// src/extensions/ar/index.ts). The page loads ort.wasm.min.js from there; the .wasm and .mjs files beside it.
declare const __ORT_DIST__: string;
/** The page's address, to resolve the site's files against (none in Node, nor in a worker). */
export const pageBase = () => (globalThis as { document?: { baseURI: string } }).document?.baseURI;
/** onnxruntime-web's folder as a full address (a worker made from a blob: has no address of its own to resolve against). */
export const ortDist = () => new URL(__ORT_DIST__, pageBase()).href;

/** An image model of Hugging Face at a fixed revision, and its SHA-256. The site publishes it (scripts/models.mts
 *  downloads it when the site is built): the page fetches it from the site, never from Hugging Face. */
export interface HfModel { repo: string; rev: string; file: string; sha256: string }
/** Where the site publishes `m`, from its root: the revision is in the address, so it is only ever that file. */
export const hfFile = (m: HfModel) => `models/hf/${m.repo}/${m.rev}/${m.file}`;
/** A Cache Storage key under which a page before kept `m`, as downloaded from Hugging Face. */
export const hfOldKey = (m: HfModel) => (key: string) => {
  try { const u = new URL(key); return u.hostname === 'huggingface.co' && u.pathname === `/${m.repo}/resolve/${m.rev}/${m.file}`; } catch { return false; }
};

const hex = (b: ArrayBuffer) => [...new Uint8Array(b)].map((x) => x.toString(16).padStart(2, '0')).join('');
const fetchModel = (u: string) => fetch(u).then((r) => {
  if (!r.ok) throw new Error(`${u}: HTTP ${r.status}`);
  return r.arrayBuffer();
});
/** Where downloaded models are kept: the part of the browser's Cache Storage used here. */
export interface ModelCache {
  match(url: string): Promise<Response | undefined>;
  put(url: string, r: Response): Promise<void>;
  delete(url: string): Promise<boolean>;
  keys?(): Promise<readonly { url: string }[]>;
}
/**
 * A model's bytes, from `cache` when it holds a copy with the right SHA-256, else from `fetchBytes`. Only a download
 * whose SHA-256 matches is kept, and only a cached copy whose SHA-256 is wrong is dropped. Rejects on a different file.
 * `old`: the keys a page before kept the model under (its Hugging Face address): a right copy there moves to `url`
 * instead of being downloaded again, and once the model is kept under `url` the old entry goes.
 */
export async function modelBytes(spec: { url: string; sha256: string; old?: (key: string) => boolean }, cache: ModelCache | null,
  fetchBytes: (url: string) => Promise<ArrayBuffer> = fetchModel): Promise<ArrayBuffer> {
  const sum = async (b: ArrayBuffer) => hex(await crypto.subtle.digest('SHA-256', b));
  const keep = (b: ArrayBuffer) => cache!.put(spec.url, new Response(b.slice(0), { headers: { 'Content-Type': 'application/octet-stream' } }));
  // the old entries, once the model is kept under its own address
  const dropOld = async () => {
    if (!cache || !spec.old || !cache.keys) return;
    for (const k of await cache.keys()) if (spec.old(k.url)) await cache.delete(k.url);
  };
  try {
    const hit = cache && await cache.match(spec.url);
    if (hit) { const b = await hit.arrayBuffer(); if (await sum(b) === spec.sha256) return b; await cache!.delete(spec.url); }
    if (cache && spec.old && cache.keys) {
      for (const k of await cache.keys()) {
        if (!spec.old(k.url)) continue;
        const b = await (await cache.match(k.url))?.arrayBuffer();
        if (b && await sum(b) === spec.sha256) { await keep(b).then(dropOld).catch(() => {}); return b; } // a full or locked cache: the good bytes still
      }
    }
  } catch (e) { /* no usable cache: the network */ }
  const bytes = await fetchBytes(spec.url), got = await sum(bytes);
  if (got !== spec.sha256) throw new Error(`${spec.url}: SHA-256 ${got}, expected ${spec.sha256}`);
  if (cache) keep(bytes).then(dropOld).catch(() => {});
  return bytes;
}
