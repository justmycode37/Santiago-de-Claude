// ---- The hiking add-on's arithmetic: reading a GPX file, a hike's length, climb and walking time, and swisstopo's
//      LV95 grid (its elevation profile takes nothing else). No page, no map: the tests import it as it is. ----
import { lengthKm, type LngLat } from '../../geo.ts';

/** A point of a hike: longitude, latitude and, when known, the height in metres. */
export type HikePoint = [lng: number, lat: number, ele?: number];

const ENTITIES: Record<string, string> = { amp: '&', lt: '<', gt: '>', quot: '"', apos: "'" };
const unescapeXml = (s: string) => s.replace(/&(#x[0-9a-f]+|#\d+|\w+);/gi, (m, e: string) => {
  if (e[0] !== '#') return Object.hasOwn(ENTITIES, e) ? ENTITIES[e] : m;
  const cp = /^#x/i.test(e) ? parseInt(e.slice(2), 16) : parseInt(e.slice(1), 10);
  return cp >= 0 && cp <= 0x10ffff ? String.fromCodePoint(cp) : m;
});
const attr = (tag: string, name: string) => {
  const m = tag.match(new RegExp(`\\s${name}\\s*=\\s*["']\\s*([-+\\d.eE]+)\\s*["']`));
  return m ? Number(m[1]) : NaN;
};

/** A GPX file's name and its points: the track's (all its segments, in order), else the route's. Null: no points. */
export function parseGpx(xml: string): { name: string; points: HikePoint[] } | null {
  // (by pattern, not DOMParser: the same code runs in the tests; GPX is flat enough for that). A point's content
  // stops at the next point's tag, so a file with points left open is still read in one pass, never to its end each.
  const read = (kind: 'trkpt' | 'rtept') => {
    const out: HikePoint[] = [];
    const re = new RegExp(`<${kind}\\b([^>]*?)(?:/>|>((?:[^<]|<(?!/?${kind}\\b))*)</${kind}>)`, 'g');
    for (const m of xml.matchAll(re)) {
      const lat = attr(m[1], 'lat'), lon = attr(m[1], 'lon');
      if (!Number.isFinite(lat) || !Number.isFinite(lon) || Math.abs(lat) > 90 || Math.abs(lon) > 180) continue;
      const ele = Number((m[2] || '').match(/<ele>\s*([-\d.eE+]+)\s*<\/ele>/)?.[1]);
      out.push(Number.isFinite(ele) ? [lon, lat, ele] : [lon, lat]);
    }
    return out;
  };
  let points = read('trkpt');
  if (points.length < 2) points = read('rtept');
  if (points.length < 2) return null;
  // the track's or route's own name (before its first point, not a point's), else the file's, else none
  const nameIn = (tag: string, stops: string[]) => {
    const i = xml.search(new RegExp(`<${tag}\\b`));
    if (i < 0) return '';
    const end = Math.min(...stops.map((t) => { const j = xml.indexOf(t, i + 1); return j < 0 ? xml.length : j; }));
    const m = xml.slice(i, end).match(/<name>([\s\S]*?)<\/name>/);
    return m ? unescapeXml(m[1].replace(/<!\[CDATA\[([\s\S]*?)\]\]>/, '$1')).trim() : '';
  };
  const name = nameIn('trk', ['<trkseg', '<trkpt', '</trk>']) || nameIn('rte', ['<rtept', '</rte>']) || nameIn('metadata', ['</metadata>']);
  return { name, points };
}

/** SchweizMobil's "Name (From - To)" as the name and its stretch ("From – To"); a title without one is all name. */
export function splitTitle(label: string): { name: string; stretch: string } {
  const t = label.trim();
  if (!t.endsWith(')')) return { name: t, stretch: '' };
  let depth = 0;
  for (let i = t.length - 1; i >= 0; i--) {
    if (t[i] === ')') depth++;
    else if (t[i] === '(' && --depth === 0) {
      const name = t.slice(0, i).trim();
      return name ? { name, stretch: t.slice(i + 1, -1).replace(/\s+-\s+/g, ' – ') } : { name: t, stretch: '' };
    }
  }
  return { name: t, stretch: '' };
}

/** At most `max` points, evenly picked, the first and the last always kept. */
export function thin<T>(pts: readonly T[], max: number): T[] {
  if (pts.length <= max) return pts.slice();
  const out: T[] = [];
  for (let i = 0; i < max; i++) out.push(pts[Math.round(i * (pts.length - 1) / (max - 1))]);
  return out;
}

/** The parts of a route (a MultiLineString) as one line, in any order they come: from the first, the part with an end
 *  nearest to either end of the line so far is joined on there, turned round where needed. */
export function joinParts(parts: readonly (readonly LngLat[])[]): LngLat[] {
  const left = parts.filter((p) => p.length);
  if (!left.length) return [];
  const out: LngLat[] = [...left.shift()!];
  const d2 = (a: LngLat, b: LngLat) => (a[0] - b[0]) ** 2 + (a[1] - b[1]) ** 2;
  while (left.length) {
    let best = Infinity, pick = 0, how = 0;
    left.forEach((p, i) => {
      const head = out[0], tail = out[out.length - 1], a = p[0], b = p[p.length - 1];
      [d2(tail, a), d2(tail, b), d2(head, b), d2(head, a)].forEach((d, k) => { if (d < best) { best = d; pick = i; how = k; } });
    });
    const [p] = left.splice(pick, 1);
    if (how === 0) out.push(...p);
    else if (how === 1) out.push(...[...p].reverse());
    else if (how === 2) out.unshift(...p);
    else out.unshift(...[...p].reverse());
  }
  return out;
}

/** Metres climbed and descended along heights, ignoring wobbles under `noise` metres (GPS and model jitter). */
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

/** Walking time in minutes, the way Swiss trail signs reckon it (DIN 33466): 4 km/h on the flat, 300 m an hour up,
 *  500 m an hour down; the longer of the flat and the climbing time and half the shorter. */
export function hikeMinutes(km: number, up: number, down: number): number {
  const flat = km / 4 * 60, steep = (up / 300 + down / 500) * 60;
  return Math.round(Math.max(flat, steep) + Math.min(flat, steep) / 2);
}

/** "4 h 35 min", "50 min" (rounded to 5 minutes, as trail signs do). */
export function formatDuration(min: number): string {
  const m = Math.max(5, Math.round(min / 5) * 5), h = Math.floor(m / 60), r = m % 60;
  return h ? (r ? `${h} h ${r} min` : `${h} h`) : `${r} min`;
}

/** Length of a hike's line in km. */
export const hikeKm = (pts: readonly HikePoint[]): number => lengthKm(pts);

/** WGS84 → swisstopo's LV95 (E, N in metres), by swisstopo's approximate formulas (about 1 m in Switzerland). */
export function toLv95(lng: number, lat: number): [e: number, n: number] {
  const p = (lat * 3600 - 169028.66) / 10000, l = (lng * 3600 - 26782.5) / 10000;
  const e = 2600072.37 + 211455.93 * l - 10938.51 * l * p - 0.36 * l * p * p - 44.54 * l ** 3;
  const n = 1200147.07 + 308807.95 * p + 3745.25 * l * l + 76.63 * p * p - 194.56 * l * l * p + 119.79 * p ** 3;
  return [Math.round(e * 10) / 10, Math.round(n * 10) / 10];
}
