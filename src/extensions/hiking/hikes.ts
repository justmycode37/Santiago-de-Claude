import { lengthKm, type LngLat } from '../../geo.ts';

export type HikePoint = [lng: number, lat: number, ele?: number];

const ENTITIES: Record<string, string> = { amp: '&', lt: '<', gt: '>', quot: '"', apos: "'" };
const unescapeXml = (s: string) => s.replace(/&(#x[0-9a-f]+|#\d+|\w+);/gi, (m, e: string) => {
  if (e[0] !== '#') return Object.hasOwn(ENTITIES, e) ? ENTITIES[e] : m;
  const cp = /^#x/i.test(e) ? parseInt(e.slice(2), 16) : parseInt(e.slice(1), 10);
  return cp >= 0 && cp <= 0x10ffff ? String.fromCodePoint(cp) : m;
});
const attr = (tag: string, name: string) => Number(tag.match(new RegExp(`\\s${name}\\s*=\\s*["']\\s*([-+\\d.eE]+)\\s*["']`))?.[1] ?? NaN);

export function decodeGpx(bytes: Uint8Array): string {
  if (bytes[0] === 0xff && bytes[1] === 0xfe) return new TextDecoder('utf-16le').decode(bytes);
  if (bytes[0] === 0xfe && bytes[1] === 0xff) return new TextDecoder('utf-16be').decode(bytes);
  try { return new TextDecoder('utf-8', { fatal: true }).decode(bytes); } catch { /* not UTF-8 */ }
  const declared = String.fromCharCode(...bytes.subarray(0, 200)).match(/^<\?xml[^>]*\bencoding\s*=\s*["']([\w.:-]+)["']/)?.[1];
  try { if (declared && !/^utf-?16/i.test(declared)) return new TextDecoder(declared).decode(bytes); } catch { /* unknown */ }
  return new TextDecoder('windows-1252').decode(bytes);
}

function stripComments(s: string): string {
  let out = '', i = 0, a = -2, c = -2;
  for (;;) {
    if (a !== -1 && a < i) a = s.indexOf('<!--', i);
    if (c !== -1 && c < i) c = s.indexOf('<![CDATA[', i);
    if (c >= 0 && (a < 0 || c < a)) {
      const e = s.indexOf(']]>', c + 9);
      if (e < 0) return out + s.slice(i);
      out += s.slice(i, e + 3); i = e + 3; continue;
    }
    if (a < 0) return out + s.slice(i);
    out += s.slice(i, a);
    const b = s.indexOf('-->', a + 4);
    if (b < 0) return out;
    i = b + 3;
  }
}

export function parseGpx(text: string): { name: string; points: HikePoint[] } | null {
  const xml = stripComments(text)
    .replace(/<!\[CDATA\[([\s\S]*?)(?:\]\]>|$)/g, (_, t: string) => t.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;'))
    .replace(/<(\/?)[\w.-]+:(gpx|metadata|wpt|trk|trkseg|trkpt|rte|rtept|name|ele|author|link|extensions|copyright)(?=[\s/>])/g, '<$1$2');
  const read = (kind: 'trkpt' | 'rtept') => {
    const out: HikePoint[] = [], re = new RegExp(`<${kind}\\b([^<>]*?)(?:/>|>((?:[^<]|<(?!/?${kind}\\b))*)</${kind}\\s*>)`, 'g');
    for (const m of xml.matchAll(re)) {
      const lat = attr(m[1], 'lat'), lon = attr(m[1], 'lon');
      if (!Number.isFinite(lat) || !Number.isFinite(lon) || Math.abs(lat) > 90 || Math.abs(lon) > 180 || (lat === 0 && lon === 0)) continue;
      const ele = Number((m[2] || '').match(/<ele(?:\s[^<>]*)?>\s*([-\d.,eE+]+)\s*<\/ele\s*>/)?.[1].replace(',', '.'));
      out.push(Number.isFinite(ele) ? [lon, lat, ele] : [lon, lat]);
    }
    return out;
  };
  let kind: 'trk' | 'rte' = 'trk', points = read('trkpt');
  if (points.length < 2) { kind = 'rte'; points = read('rtept'); }
  if (points.length < 2) return null;
  const nameIn = (tag: string, stops: string[]) => {
    const i = xml.search(new RegExp(`<${tag}(?=[\\s/>])`));
    if (i < 0) return '';
    const end = Math.min(i + 20000, ...stops.map((t) => { const j = xml.indexOf(t, i + 1); return j < 0 ? xml.length : j; }));
    const raw = xml.slice(i, end).replace(/<(author|link|extensions|copyright)(?=[\s/>])(?:[^<>]*\/>|[\s\S]*?<\/\1\s*>)/g, '')
      .match(/<name(?=[\s/>])[^<>]*>([\s\S]*?)<\/name\s*>/)?.[1];
    return raw == null ? '' : unescapeXml(raw).trim();
  };
  const own = kind === 'trk' ? nameIn('trk', ['<trkseg', '<trkpt', '</trk']) : nameIn('rte', ['<rtept', '</rte']);
  const name = own || nameIn('metadata', ['</metadata', '<wpt', '<rte', '<trk']) || nameIn('gpx', ['<metadata', '<wpt', '<rte', '<trk']);
  return { name, points };
}

export function splitTitle(label: string): { name: string; stretch: string } {
  const t = label.trim();
  if (!t.endsWith(')')) return { name: t, stretch: '' };
  let depth = 0;
  for (let i = t.length - 1; i >= 0; i--) {
    if (t[i] === ')') depth++;
    else if (t[i] === '(' && --depth === 0) {
      const name = t.slice(0, i).trim(), inside = t.slice(i + 1, -1);
      return name && /\s-\s/.test(inside) ? { name, stretch: inside.replace(/\s+-\s+/g, ' – ') } : { name: t, stretch: '' };
    }
  }
  return { name: t, stretch: '' };
}

export function routeSign(id: string): { n: number; kind: 'National' | 'Regional' | 'Local' } | null {
  const n = Number(id.match(/^s:(\d+)\./)?.[1]);
  return n > 0 ? { n, kind: n < 10 ? 'National' : n < 100 ? 'Regional' : 'Local' } : null;
}

export function thin<T>(pts: readonly T[], max: number): T[] {
  if (pts.length <= max) return pts.slice();
  return Array.from({ length: max }, (_, i) => pts[Math.round(i * (pts.length - 1) / (max - 1))]);
}

export function thinHike(pts: readonly HikePoint[], max: number): HikePoint[] {
  if (pts.length <= max) return pts.slice();
  if (max <= 1) return pts.slice(0, Math.max(max, 0));
  const step = (pts.length - 1) / (max - 1), reach = Math.ceil(step / 2);
  return Array.from({ length: max }, (_, i): HikePoint => {
    const j = Math.round(i * step);
    let ele: number | undefined;
    for (let d = 0; d <= reach && ele == null; d++) ele = pts[j - d]?.[2] ?? pts[j + d]?.[2];
    return ele == null ? [pts[j][0], pts[j][1]] : [pts[j][0], pts[j][1], ele];
  });
}

export const ownHeights = (pts: readonly HikePoint[], max = 300): number[] =>
  thin(pts.map((p) => p[2] ?? NaN).filter(Number.isFinite), max);

export function joinParts(parts: readonly (readonly LngLat[])[]): LngLat[] {
  const left = parts.filter((p) => p.length);
  if (!left.length) return [];
  const out: LngLat[] = [...left.shift()!];
  const d2 = (a: LngLat, b: LngLat) => (a[0] - b[0]) ** 2 + (a[1] - b[1]) ** 2;
  while (left.length) {
    let best = Infinity, pick = 0, how = 0;
    left.forEach((p, i) => {
      const head = out[0], tail = out.at(-1)!, a = p[0], b = p.at(-1)!;
      [d2(tail, a), d2(tail, b), d2(head, b), d2(head, a)].forEach((d, k) => { if (d < best) { best = d; pick = i; how = k; } });
    });
    const [p] = left.splice(pick, 1), seg = how & 1 ? [...p].reverse() : p;
    if (how < 2) out.push(...seg); else out.unshift(...seg);
  }
  return out;
}

export function climb(heights: readonly number[], noise = 3): { up: number; down: number } {
  let up = 0, down = 0, ref = NaN;
  for (const h of heights) {
    if (!Number.isFinite(h)) continue;
    if (!Number.isFinite(ref)) { ref = h; continue; }
    const d = h - ref;
    if (d >= noise) { up += d; ref = h; } else if (d <= -noise) { down -= d; ref = h; }
  }
  return { up: Math.round(up), down: Math.round(down) };
}

export function hikeMinutes(km: number, up: number, down: number): number {
  const flat = km / 4 * 60, steep = (up / 300 + down / 500) * 60;
  return Math.round(Math.max(flat, steep) + Math.min(flat, steep) / 2);
}

export function formatDuration(min: number): string {
  const m = Math.max(5, Math.round(min / 5) * 5), h = Math.floor(m / 60), r = m % 60;
  return h ? (r ? `${h} h ${r} min` : `${h} h`) : `${r} min`;
}

export const hikeKm = (pts: readonly HikePoint[]): number => lengthKm(pts);

export function toLv95(lng: number, lat: number): [e: number, n: number] {
  const p = (lat * 3600 - 169028.66) / 10000, l = (lng * 3600 - 26782.5) / 10000;
  const e = 2600072.37 + 211455.93 * l - 10938.51 * l * p - 0.36 * l * p * p - 44.54 * l ** 3;
  const n = 1200147.07 + 308807.95 * p + 3745.25 * l * l + 76.63 * p * p - 194.56 * l * l * p + 119.79 * p ** 3;
  return [Math.round(e * 10) / 10, Math.round(n * 10) / 10];
}
