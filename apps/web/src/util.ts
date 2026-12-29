export function platformKey(p: string | number | null | undefined) {
  const s = String(p || '')
    .toUpperCase()
    .replace(/^(GLEIS|GL\.|KANTE|QUAI|VOIE|BINARIO|STEG|PERRON)\s*/, '')
    .trim();
  return /^\d+/.exec(s)?.[0] ?? s.replace(/[^0-9A-Z]/g, '');
}
export const fmtDist = (m: number) =>
  Math.round(m / 10) >= 100
    ? `${(Math.round(m / 100) / 10).toFixed(1)} km`
    : `${Math.max(10, Math.round(m / 10) * 10)} m`;
export type Detent = 'low' | 'mid' | 'full';
export type Positions = Record<Detent, number>;
export function snapTo(pos: Positions, current: Detent, y: number, speed: number): Detent {
  const order: Detent[] = pos.mid > pos.full && pos.mid < pos.low ? ['full', 'mid', 'low'] : ['full', 'low'];
  const nearest = order.reduce((a, b) => (Math.abs(pos[b] - y) < Math.abs(pos[a] - y) ? b : a));
  return Math.abs(speed) <= 0.5 || nearest !== current
    ? nearest
    : order[order.indexOf(current) + Math.sign(speed)] || nearest;
}
declare const __ORT_DIST__: string;
export const pageBase = () => (globalThis as { document?: { baseURI: string } }).document?.baseURI;
export const ortDist = () => new URL(__ORT_DIST__, pageBase()).href;
export interface HfModel {
  repo: string;
  rev: string;
  file: string;
  sha256: string;
}
export const hfFile = (m: HfModel) => `models/hf/${m.repo}/${m.rev}/${m.file}`;
export const hfOldKey = (m: HfModel) => (key: string) => {
  try {
    const u = new URL(key);
    return u.hostname === 'huggingface.co' && u.pathname === `/${m.repo}/resolve/${m.rev}/${m.file}`;
  } catch {
    return false;
  }
};
export interface ModelCache {
  match(url: string): Promise<Response | undefined>;
  put(url: string, r: Response): Promise<void>;
  delete(url: string): Promise<boolean>;
  keys?(): Promise<readonly { url: string }[]>;
}
const hex = (b: ArrayBuffer) => [...new Uint8Array(b)].map((x) => x.toString(16).padStart(2, '0')).join('');
const fetchModel = (u: string) =>
  fetch(u).then((r) => (r.ok ? r.arrayBuffer() : Promise.reject(new Error(`${u}: HTTP ${r.status}`))));
export async function modelBytes(
  spec: { url: string; sha256: string; old?: (key: string) => boolean },
  cache: ModelCache | null,
  fetchBytes: (url: string) => Promise<ArrayBuffer> = fetchModel,
): Promise<ArrayBuffer> {
  const sum = async (b: ArrayBuffer) => hex(await crypto.subtle.digest('SHA-256', b));
  const keep = (b: ArrayBuffer) =>
    cache!.put(spec.url, new Response(b.slice(0), { headers: { 'Content-Type': 'application/octet-stream' } }));
  const dropOld = async () => {
    if (cache?.keys && spec.old) for (const k of await cache.keys()) if (spec.old(k.url)) await cache.delete(k.url);
  };
  try {
    const hit = await cache?.match(spec.url);
    if (hit) {
      const b = await hit.arrayBuffer();
      if ((await sum(b)) === spec.sha256) return b;
      await cache!.delete(spec.url);
    }
    if (cache?.keys && spec.old)
      for (const k of await cache.keys()) {
        const b = spec.old(k.url) ? await (await cache.match(k.url))?.arrayBuffer() : null;
        if (b && (await sum(b)) === spec.sha256) {
          await keep(b)
            .then(dropOld)
            .catch(() => {});
          return b;
        }
      }
  } catch {}
  const bytes = await fetchBytes(spec.url),
    got = await sum(bytes);
  if (got !== spec.sha256) throw new Error(`${spec.url}: SHA-256 ${got}, expected ${spec.sha256}`);
  if (cache)
    keep(bytes)
      .then(dropOld)
      .catch(() => {});
  return bytes;
}
/** The seconds from one time to another (ms) as their clocks show them, so that a length beside two times adds up: 08:00 – 08:23 is 23 min, whatever
 *  their seconds (JourneyTime.swift: shortDuration(from:to:)). */
export const shownSpan = (t0: number, t1: number) =>
  ((m) => (m > 0 ? m * 60 : Math.min(59, Math.max(0, Math.ceil((t1 - t0) / 1000)))))(
    Math.floor(t1 / 60000) - Math.floor(t0 / 60000),
  );
export const kDur = (s: number) =>
  s > 0 && s < 60
    ? '< 1 min'
    : ((m) =>
        m < 60 ? `${m} min` : `${Math.floor(m / 60)} h${m % 60 ? ` ${String(m % 60).padStart(2, '0')} min` : ''}`)(
        Math.max(0, Math.round(s / 60)),
      );
/** A slow line, or one where data is to be saved: only what was asked for is loaded. */
export const sparesData = () =>
  ((c) => !!c && (!!c.saveData || /^(slow-2g|2g|3g)$/.test(c.effectiveType ?? '')))(
    (globalThis.navigator as { connection?: { saveData?: boolean; effectiveType?: string } } | undefined)?.connection,
  );
