export function platformKey(p: string | number | null | undefined) {
  const s = String(p || '').toUpperCase().replace(/^(GLEIS|GL\.|KANTE|QUAI|VOIE|BINARIO|STEG|PERRON)\s*/, '').trim();
  const digits = /^\d+/.exec(s);
  return digits ? digits[0] : s.replace(/[^0-9A-Z]/g, '');
}

export const fmtDist = (m: number) => (Math.round(m / 10) >= 100 ? `${(Math.round(m / 100) / 10).toFixed(1)} km` : `${Math.max(10, Math.round(m / 10) * 10)} m`);

declare const __ORT_DIST__: string;
export const pageBase = () => (globalThis as { document?: { baseURI: string } }).document?.baseURI;
export const ortDist = () => new URL(__ORT_DIST__, pageBase()).href;

export interface HfModel { repo: string; rev: string; file: string; sha256: string }
export const hfFile = (m: HfModel) => `models/hf/${m.repo}/${m.rev}/${m.file}`;
export const hfOldKey = (m: HfModel) => (key: string) => {
  try { const u = new URL(key); return u.hostname === 'huggingface.co' && u.pathname === `/${m.repo}/resolve/${m.rev}/${m.file}`; } catch { return false; }
};

const hex = (b: ArrayBuffer) => [...new Uint8Array(b)].map((x) => x.toString(16).padStart(2, '0')).join('');
const fetchModel = (u: string) => fetch(u).then((r) => {
  if (!r.ok) throw new Error(`${u}: HTTP ${r.status}`);
  return r.arrayBuffer();
});

export interface ModelCache {
  match(url: string): Promise<Response | undefined>;
  put(url: string, r: Response): Promise<void>;
  delete(url: string): Promise<boolean>;
  keys?(): Promise<readonly { url: string }[]>;
}

export async function modelBytes(spec: { url: string; sha256: string; old?: (key: string) => boolean }, cache: ModelCache | null,
  fetchBytes: (url: string) => Promise<ArrayBuffer> = fetchModel): Promise<ArrayBuffer> {
  const sum = async (b: ArrayBuffer) => hex(await crypto.subtle.digest('SHA-256', b));
  const keep = (b: ArrayBuffer) => cache!.put(spec.url, new Response(b.slice(0), { headers: { 'Content-Type': 'application/octet-stream' } }));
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
        if (b && await sum(b) === spec.sha256) { await keep(b).then(dropOld).catch(() => {}); return b; }
      }
    }
  } catch { /* fall back to network */ }
  const bytes = await fetchBytes(spec.url), got = await sum(bytes);
  if (got !== spec.sha256) throw new Error(`${spec.url}: SHA-256 ${got}, expected ${spec.sha256}`);
  if (cache) keep(bytes).then(dropOld).catch(() => {});
  return bytes;
}
