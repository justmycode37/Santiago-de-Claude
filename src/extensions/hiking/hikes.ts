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

/** The text of a GPX file's bytes: UTF-16 by its byte-order mark, else UTF-8 when the bytes are valid UTF-8 (whatever
 *  the declaration claims: .NET tools write "utf-16" over UTF-8), else the declared encoding (ISO-8859-1 from older
 *  devices), else Windows-1252. */
export function decodeGpx(bytes: Uint8Array): string {
  if (bytes[0] === 0xff && bytes[1] === 0xfe) return new TextDecoder('utf-16le').decode(bytes);
  if (bytes[0] === 0xfe && bytes[1] === 0xff) return new TextDecoder('utf-16be').decode(bytes);
  try { return new TextDecoder('utf-8', { fatal: true }).decode(bytes); } catch { /* not UTF-8 */ }
  const declared = String.fromCharCode(...bytes.subarray(0, 200)).match(/^<\?xml[^>]*\bencoding\s*=\s*["']([\w.:-]+)["']/)?.[1];
  try { if (declared && !/^utf-?16/i.test(declared)) return new TextDecoder(declared).decode(bytes); } catch { /* unknown label */ }
  return new TextDecoder('windows-1252').decode(bytes);
}

/** Without XML comments (`<!-- <trkpt …/> -->` is no point): in one pass, an unclosed comment ending the file. A
 *  CDATA section is kept whole, so a description's HTML with "<!--" in it is not a comment. */
function stripComments(s: string): string {
  let out = '', i = 0, a = -2, c = -2;
  for (;;) {
    // each looked for again only once passed (-1: none left), so a file of many comments is still one pass
    if (a !== -1 && a < i) a = s.indexOf('<!--', i);
    if (c !== -1 && c < i) c = s.indexOf('<![CDATA[', i);
    if (c >= 0 && (a < 0 || c < a)) {
      const e = s.indexOf(']]>', c + 9);
      if (e < 0) return out + s.slice(i);
      out += s.slice(i, e + 3);
      i = e + 3;
      continue;
    }
    if (a < 0) return out + s.slice(i);
    out += s.slice(i, a);
    const b = s.indexOf('-->', a + 4);
    if (b < 0) return out;
    i = b + 3;
  }
}

/** A GPX file's name and its points: the track's (all its segments, in order), else the route's. Null: no points. */
export function parseGpx(text: string): { name: string; points: HikePoint[] } | null {
  // (by pattern, not DOMParser: the same code runs in the tests; GPX is flat enough for that). A namespace prefix on
  // the tags read here is dropped (<gpx:trkpt> is a <trkpt>). A point's content stops at the next point's tag, so a
  // file with points left open is still read in one pass, never to its end each.
  // each CDATA section as the plain text it is, escaped, so no tag pattern below reads inside it (a description's HTML or
  // a pasted GPX has no points nor names of the hike's); an unclosed one runs to the end of the file
  const xml = stripComments(text).replace(/<!\[CDATA\[([\s\S]*?)(?:\]\]>|$)/g, (_, t: string) => t.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;'))
    .replace(/<(\/?)[\w.-]+:(gpx|metadata|wpt|trk|trkseg|trkpt|rte|rtept|name|ele|author|link|extensions|copyright)(?=[\s/>])/g, '<$1$2');
  const read = (kind: 'trkpt' | 'rtept') => {
    const out: HikePoint[] = [];
    const re = new RegExp(`<${kind}\\b([^<>]*?)(?:/>|>((?:[^<]|<(?!/?${kind}\\b))*)</${kind}\\s*>)`, 'g');
    for (const m of xml.matchAll(re)) {
      const lat = attr(m[1], 'lat'), lon = attr(m[1], 'lon');
      if (!Number.isFinite(lat) || !Number.isFinite(lon) || Math.abs(lat) > 90 || Math.abs(lon) > 180) continue;
      if (lat === 0 && lon === 0) continue; // a device's "no fix yet", not a place
      const ele = Number((m[2] || '').match(/<ele(?:\s[^<>]*)?>\s*([-\d.,eE+]+)\s*<\/ele\s*>/)?.[1].replace(',', '.'));
      out.push(Number.isFinite(ele) ? [lon, lat, ele] : [lon, lat]);
    }
    return out;
  };
  let kind: 'trk' | 'rte' = 'trk';
  let points = read('trkpt');
  if (points.length < 2) { kind = 'rte'; points = read('rtept'); }
  if (points.length < 2) return null;
  // the element's own <name>: before its points, and not a <name> inside its author, link or extensions (Garmin puts
  // <extensions> before the name). The first 20 000 characters bound the regex work on a file with nothing closed.
  const nameIn = (tag: string, stops: string[]) => {
    const i = xml.search(new RegExp(`<${tag}(?=[\\s/>])`));
    if (i < 0) return '';
    const end = Math.min(i + 20000, ...stops.map((t) => { const j = xml.indexOf(t, i + 1); return j < 0 ? xml.length : j; }));
    const raw = xml.slice(i, end).replace(/<(author|link|extensions|copyright)(?=[\s/>])(?:[^<>]*\/>|[\s\S]*?<\/\1\s*>)/g, '')
      .match(/<name(?=[\s/>])[^<>]*>([\s\S]*?)<\/name\s*>/)?.[1];
    return raw == null ? '' : unescapeXml(raw).trim();
  };
  // stops by prefix, so "</metadata >" stops too; a <metadata/> with nothing in it stops at what follows it
  const own = kind === 'trk' ? nameIn('trk', ['<trkseg', '<trkpt', '</trk']) : nameIn('rte', ['<rtept', '</rte']);
  // then the file's: GPX 1.1 in <metadata>, GPX 1.0 right in <gpx>
  const name = own || nameIn('metadata', ['</metadata', '<wpt', '<rte', '<trk'])
    || nameIn('gpx', ['<metadata', '<wpt', '<rte', '<trk']);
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
      const name = t.slice(0, i).trim(), inside = t.slice(i + 1, -1);
      // (only "(From - To)": a GPX name's "Säntis (2502 m)" or "Track (1)" stays whole)
      return name && /\s-\s/.test(inside) ? { name, stretch: inside.replace(/\s+-\s+/g, ' – ') } : { name: t, stretch: '' };
    }
  }
  return { name: t, stretch: '' };
}

/** A SchweizMobil route's number and kind from its id ('s:2.09': route 2, stage 9); null for a GPX hike. One digit
 *  is a national route, two a regional one, three a local one (as their signs are numbered). */
export function routeSign(id: string): { n: number; kind: 'National' | 'Regional' | 'Local' } | null {
  const n = Number(id.match(/^s:(\d+)\./)?.[1]);
  if (!(n > 0)) return null;
  return { n, kind: n < 10 ? 'National' : n < 100 ? 'Regional' : 'Local' };
}

/** At most `max` points, evenly picked, the first and the last always kept. */
export function thin<T>(pts: readonly T[], max: number): T[] {
  if (pts.length <= max) return pts.slice();
  const out: T[] = [];
  for (let i = 0; i < max; i++) out.push(pts[Math.round(i * (pts.length - 1) / (max - 1))]);
  return out;
}

/** A hike's points thinned as `thin` does, each keeping the height of the nearest point within half a step that has
 *  one: a pick that lands only on points without a height (every 6th missing, 6 points a step) drops none of the file's. */
export function thinHike(pts: readonly HikePoint[], max: number): HikePoint[] {
  if (pts.length <= max) return pts.slice();
  if (max <= 1) return pts.slice(0, Math.max(max, 0)); // (no step between one point: the walk for a height would not end)
  const step = (pts.length - 1) / (max - 1), reach = Math.ceil(step / 2);
  return Array.from({ length: max }, (_, i): HikePoint => {
    const j = Math.round(i * step);
    let ele: number | undefined;
    for (let d = 0; d <= reach && ele == null; d++) ele = pts[j - d]?.[2] ?? pts[j + d]?.[2];
    return ele == null ? [pts[j][0], pts[j][1]] : [pts[j][0], pts[j][1], ele];
  });
}

/** A hike's own heights, those it has, evened out to at most `max` (filtered first, so a pick never lands only on gaps). */
export const ownHeights = (pts: readonly HikePoint[], max = 300): number[] =>
  thin(pts.map((p) => p[2] ?? NaN).filter(Number.isFinite), max);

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

/** Walking time in minutes, a DIN 33466 estimate (not the Swiss trail signs' own reckoning): 4 km/h on the flat,
 *  300 m an hour up, 500 m an hour down; the longer of the flat and the climbing time and half the shorter. */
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
