import { rulesNow } from '../../rules.ts';
import { cumKm, distKm, lengthKm, segAt, type LngLat } from '../../geo.ts';
const ask = <T>(body: object) => rulesNow()!<T>('trails', body);
export type HikePoint = [lng: number, lat: number, ele?: number];
const ENTITIES: Record<string, string> = { amp: '&', lt: '<', gt: '>', quot: '"', apos: "'" };
const unescapeXml = (s: string) =>
  s.replace(/&(#x[0-9a-f]+|#\d+|\w+);/gi, (m, e: string) => {
    if (e[0] !== '#') return Object.hasOwn(ENTITIES, e) ? ENTITIES[e] : m;
    const cp = /^#x/i.test(e) ? parseInt(e.slice(2), 16) : parseInt(e.slice(1), 10);
    return cp >= 0 && cp <= 0x10ffff ? String.fromCodePoint(cp) : m;
  });
const attr = (tag: string, name: string) =>
  Number(tag.match(new RegExp(`\\s${name}\\s*=\\s*["']\\s*([-+\\d.eE]+)\\s*["']`))?.[1] ?? NaN);
export function decodeGpx(bytes: Uint8Array): string {
  if ((bytes[0] === 0xff && bytes[1] === 0xfe) || (bytes[0] === 0xfe && bytes[1] === 0xff)) {
    return new TextDecoder(bytes[0] === 0xff ? 'utf-16le' : 'utf-16be').decode(bytes);
  }
  try {
    return new TextDecoder('utf-8', { fatal: true }).decode(bytes);
  } catch {
    /* not UTF-8 */
  }
  const declared = String.fromCharCode(...bytes.subarray(0, 200)).match(
    /^<\?xml[^>]*\bencoding\s*=\s*["']([\w.:-]+)["']/,
  )?.[1];
  try {
    if (declared && !/^utf-?16/i.test(declared)) return new TextDecoder(declared).decode(bytes);
  } catch {
    /* unknown */
  }
  return new TextDecoder('windows-1252').decode(bytes);
}
export function parseGpx(text: string): { name: string; points: HikePoint[]; gapKm: number } | null {
  const xml = text
    .replace(/<!(?:--[\s\S]*?(?:-->|$)|\[CDATA\[([\s\S]*?)(?:\]\]>|$))/g, (_, c?: string) =>
      c == null ? '' : c.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;'),
    )
    .replace(
      /<(\/?)[\w.-]+:(gpx|metadata|wpt|trk|trkseg|trkpt|rte|rtept|name|ele|author|link|extensions|copyright)(?=[\s/>])/g,
      '<$1$2',
    );
  const read = (kind: 'trkpt' | 'rtept') => {
    let gapKm = 0,
      end = 0,
      parted = false; // the way between one track or segment and the next, which nobody recorded
    const out: HikePoint[] = [],
      re = new RegExp(`<${kind}\\b([^<>]*?)(?:/>|>((?:[^<]|<(?!/?${kind}\\b))*)</${kind}\\s*>)`, 'g');
    for (const m of xml.matchAll(re)) {
      parted ||= /<(?:trk|trkseg|rte)(?=[\s/>])/.test(xml.slice(end, m.index));
      end = m.index + m[0].length;
      const lat = attr(m[1], 'lat'),
        lon = attr(m[1], 'lon');
      if (!Number.isFinite(lat) || !Number.isFinite(lon) || Math.abs(lat) > 90 || Math.abs(lon) > 180 || (!lat && !lon))
        continue;
      const ele = Number((m[2] || '').match(/<ele(?:\s[^<>]*)?>\s*([-\d.,eE+]+)\s*<\/ele\s*>/)?.[1].replace(',', '.'));
      if (parted && out.length) gapKm += distKm(out.at(-1)!, [lon, lat]);
      parted = false;
      out.push(Number.isFinite(ele) ? [lon, lat, ele] : [lon, lat]);
    }
    return { points: out, gapKm };
  };
  const trk = read('trkpt'),
    isTrk = trk.points.length >= 2,
    { points, gapKm } = isTrk ? trk : read('rtept');
  if (points.length < 2) return null;
  const nameIn = (tag: string, stops: string[]) => {
    const i = xml.search(new RegExp(`<${tag}(?=[\\s/>])`));
    if (i < 0) return '';
    const end = Math.min(i + 20000, ...stops.map((t) => (xml.indexOf(t, i + 1) + 1 || xml.length + 1) - 1));
    const raw = xml
      .slice(i, end)
      .replace(/<(author|link|extensions|copyright)(?=[\s/>])(?:[^<>]*\/>|[\s\S]*?<\/\1\s*>)/g, '')
      .match(/<name(?=[\s/>])[^<>]*>([\s\S]*?)<\/name\s*>/)?.[1];
    return raw == null ? '' : unescapeXml(raw).trim();
  };
  const own = isTrk ? nameIn('trk', ['<trkseg', '<trkpt', '</trk']) : nameIn('rte', ['<rtept', '</rte']);
  return {
    name:
      own ||
      nameIn('metadata', ['</metadata', '<wpt', '<rte', '<trk']) ||
      nameIn('gpx', ['<metadata', '<wpt', '<rte', '<trk']),
    points,
    gapKm,
  };
}
export function splitTitle(label: string): { name: string; stretch: string } {
  return ask<{ name: string; stretch: string }>({ title: label });
}
export const routeSign = (id: string): { n: number; kind: 'National' | 'Regional' | 'Local' } | null =>
  ((n) => (n > 0 ? { n, kind: n < 10 ? 'National' : n < 100 ? 'Regional' : 'Local' } : null))(
    Number(id.match(/^s:(\d+)\./)?.[1]),
  );
const samples = (count: number, max: number, present?: string) =>
  ask<[number, number][]>({ thin: { count, max: Math.max(0, max), present } });
export const thin = <T>(pts: readonly T[], max: number): T[] =>
  pts.length <= max ? pts.slice() : samples(pts.length, max).map(([i]) => pts[i]);
export function thinHike(pts: readonly HikePoint[], max: number): HikePoint[] {
  if (pts.length <= max) return pts.slice();
  const mask = pts.map((p) => (Number.isFinite(p[2]) ? '1' : '0')).join('');
  return samples(pts.length, max, mask).map(([i, h]): HikePoint => {
    const [x, y] = pts[i],
      height = pts[h][2];
    return height == null ? [x, y] : [x, y, height];
  });
}
export const PROFILE_POINTS = 300;
/** Where along the trail (km) the points of its height profile are, measured (`dists`, m) along its thinned line, which cuts the bends. */
export function profileKms(pts: readonly HikePoint[], dists: readonly number[]): number[] {
  const at = thin(cumKm(pts), PROFILE_POINTS),
    short = cumKm(thin(pts, PROFILE_POINTS)),
    scale = short.at(-1)! / (dists.at(-1) || 1);
  return dists.map((m) => {
    const i = segAt(short, m * scale),
      span = short[i] - short[i - 1];
    return at[i - 1] + (at[i] - at[i - 1]) * (span > 0 ? Math.min(1, (m * scale - short[i - 1]) / span) : 0);
  });
}
/** Where along the trail (km) the heights of `ownHeights` are. */
export const ownKms = (pts: readonly HikePoint[]): number[] =>
  ((cum) =>
    thin(
      cum.filter((_, i) => Number.isFinite(pts[i][2])),
      PROFILE_POINTS,
    ))(cumKm(pts));
export function fileProfile(pts: readonly HikePoint[], imported: boolean, max = PROFILE_POINTS) {
  const heights = pts.map((p) => p[2] ?? NaN);
  const { usable, measure } = ask<{ usable: boolean; measure: boolean }>({ profile: { heights, imported } });
  return { hs: usable ? thin(heights.filter(Number.isFinite), max) : [], measure };
}
export const ownHeights = (pts: readonly HikePoint[], max = PROFILE_POINTS) => fileProfile(pts, true, max).hs;
export function joinParts(parts: readonly (readonly LngLat[])[]): LngLat[] {
  const lines = parts.filter((p) => p.length);
  const order = ask<{ index: number; reverse: boolean }[]>({ join: lines.map((p) => [p[0], p.at(-1)]) });
  return order.flatMap(({ index, reverse }) => (reverse ? [...lines[index]].reverse() : lines[index]));
}
export function climb(heights: readonly number[], noise = 3): { up: number; down: number } {
  const { up, down } = ask<{ up: number; down: number }>({ climb: { heights, noise } });
  return { up, down };
}
export const hikeMinutes = (km: number, up: number, down: number): number => ask({ minutes: { km, up, down } });
export const formatDuration = (min: number): string =>
  ((m) => ((h, r) => (h ? (r ? `${h} h ${r} min` : `${h} h`) : `${r} min`))(Math.floor(m / 60), m % 60))(
    Math.max(5, Math.round(min / 5) * 5),
  );
/** The gaps to take off a thinned hike, so that it stays as long as the file's own parts (thinning may drop a short one whole). */
export const keptGapKm = (pts: readonly HikePoint[], gapKm: number, kept: readonly HikePoint[]): number =>
  gapKm ? Math.max(0, lengthKm(kept) - hikeKm(pts, gapKm)) : 0;
/** The length walked: without the gaps between the parts of a file. */
export const hikeKm = (pts: readonly HikePoint[], gapKm = 0): number => Math.max(0, lengthKm(pts) - gapKm);
export function toLv95(lng: number, lat: number): [e: number, n: number] {
  const p = (lat * 3600 - 169028.66) / 10000,
    l = (lng * 3600 - 26782.5) / 10000;
  const e = 2600072.37 + 211455.93 * l - 10938.51 * l * p - 0.36 * l * p * p - 44.54 * l ** 3;
  const n = 1200147.07 + 308807.95 * p + 3745.25 * l * l + 76.63 * p * p - 194.56 * l * l * p + 119.79 * p ** 3;
  return [Math.round(e * 10) / 10, Math.round(n * 10) / 10];
}
