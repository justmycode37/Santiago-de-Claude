import { KANTE_LIVE } from './live.ts';
import { distKm, cumKm, pointAtKm } from './geo.ts';
import { Mode, PositionState, ll, lls, sameCoord, type Coord, type Line, type Trip, type Vehicle } from './kante-api.ts';

interface LineQuery { mode: 'tram' | 'bus' | 'rail' | 'boat' | null; cat: string; num: string }
export interface LineGroup<V extends Vehicle = Vehicle> { key: string; line: Line; vehicles: V[]; headsigns: string[]; nearestKm: number }

const fold = (s: string) => s.toLowerCase().normalize('NFD').replace(/[\u0300-\u036f]/g, '');
const plain = (s: string | null | undefined) => fold(String(s || '')).replace(/[^a-z0-9]/g, '');
const noZeros = (s: string) => s.replace(/^0+(?=\d)/, '');
const MODE_WORDS: [RegExp, LineQuery['mode']][] = [
  [/^(tram|tramway|strassenbahn|trambahn)$/, 'tram'],
  [/^(bus|autobus|postauto|car|postbus)$/, 'bus'],
  [/^(train|zug|s-?bahn|bahn|treno)$/, 'rail'],
  [/^(boat|ship|schiff|bateau|battello)$/, 'boat'],
  [/^(line|linie|ligne|linea|nr|no|number|nummer)$/, null],
];
const MODE_LETTERS: Record<string, LineQuery['mode']> = { t: 'tram', b: 'bus' };
const PLAIN_CATS = new Set(['', 'b', 't', 'bus', 'tram', 'nfb', 'nft']);
const QUERY_MODE: Partial<Record<Mode, LineQuery['mode']>> = {
  [Mode.TRAM]: 'tram', [Mode.METRO]: 'tram', [Mode.BUS]: 'bus', [Mode.ON_DEMAND]: 'bus', [Mode.RAIL]: 'rail', [Mode.BOAT]: 'boat',
};

export function lineQuery(text: string): LineQuery | null {
  const m = /^(?:([a-z-]+)\.?\s+)?([a-z-]*?)\s*-?\s*(\d{1,4}[a-z]?)$/.exec(fold(text).trim().replace(/\s+/g, ' '));
  if (!m) return null;
  let mode: LineQuery['mode'] = null, cat = m[2];
  const w1 = m[1] ? MODE_WORDS.find(([re]) => re.test(m[1])) : undefined;
  if (w1) mode = w1[1];
  else if (m[1] && !cat && /^[a-z]{1,4}$/.test(m[1])) cat = m[1];
  else if (m[1]) return null;
  const glued = !m[1] && cat ? MODE_WORDS.find(([re]) => re.test(cat)) : undefined;
  if (glued) { mode = glued[1]; cat = ''; }
  else if (cat && !/^[a-z]{0,4}$/.test(cat)) return null;
  if (MODE_LETTERS[cat] && (!mode || mode === MODE_LETTERS[cat])) { mode = MODE_LETTERS[cat]; cat = ''; }
  return !cat && !mode && m[3].length > 3 ? null : { mode, cat, num: noZeros(m[3]) };
}

export function lineMatches(q: LineQuery, line: Line): boolean {
  if (q.mode && QUERY_MODE[line.mode] !== q.mode) return false;
  const j = KANTE_LIVE.journeyLike(line), cat = plain(j.category), num = noZeros(plain(j.number)), name = plain(j.name);
  return !q.cat ? num === q.num && (name === q.num || PLAIN_CATS.has(cat) || !!q.mode) : (cat === q.cat && num === q.num) || name === q.cat + q.num;
}

export const lineKey = (line: Partial<Line>) => [line.mode || '', plain(line.category), plain(line.name), line.operator || ''].join('|');
const at = (v: Vehicle): LngLat => ll(v.point || v.from);

export function groupLines<V extends Vehicle>(q: LineQuery, vehicles: V[], from: LngLat): LineGroup<V>[] {
  const groups = new Map<string, LineGroup<V>>();
  for (const v of vehicles) {
    if (!v?.line || !lineMatches(q, v.line)) continue;
    const k = lineKey(v.line);
    (groups.get(k) || groups.set(k, { key: k, line: v.line, vehicles: [], headsigns: [], nearestKm: Infinity }).get(k)!).vehicles.push(v);
  }
  return [...groups.values()].map((g) => {
    const scored = g.vehicles.map((v) => [distKm(from, at(v)), v] as const).sort((a, b) => a[0] - b[0]);
    g.vehicles = scored.map((x) => x[1]);
    g.nearestKm = scored[0][0];
    const counts = new Map<string, number>();
    for (const v of g.vehicles) if (v.headsign) counts.set(v.headsign, (counts.get(v.headsign) || 0) + 1);
    g.headsigns = [...counts.entries()].sort((a, b) => b[1] - a[1]).slice(0, 2).map(([h]) => h);
    return g;
  }).sort((a, b) => a.nearestKm - b.nearestKm);
}

export function nearestVehicle<V extends Vehicle>(vehicles: V[], you: LngLat, youKnown: boolean): { v: V; coming: boolean } | null {
  if (!vehicles.length) return null;
  const byDist = [...vehicles].sort((a, b) => distKm(you, at(a)) - distKm(you, at(b)));
  const coming = youKnown && byDist.find((v) => {
    const dTo = distKm(you, ll(sameCoord(v.from, v.to) && v.onward ? v.onward.to : v.to));
    return dTo < distKm(you, ll(v.from)) - 0.02 && dTo < 2;
  });
  return coming ? { v: coming, coming: true } : { v: byDist[0], coming: false };
}

let decoded: { path: string; pts: LngLat[] } | null = null;
export function tripPoint(trip: Partial<Pick<Trip, 'path' | 'pathAt'>> & Pick<Trip, 'calls'>,
  p: { state: PositionState; seq: number; nextSeq?: number; frac: number; from?: Coord; to?: Coord } | null): LngLat | null {
  if (!p || (p.state !== PositionState.AT && p.state !== PositionState.BETWEEN)) return null;
  const path = trip.path ? (decoded?.path === trip.path ? decoded : (decoded = { path: trip.path, pts: lls(trip.path) })).pts : [];
  const idx = (seq: number | undefined) => (seq == null ? -1 : trip.calls.findIndex((c) => c.seq === seq));
  const quay = (k: number): LngLat | null => (trip.calls[k]?.quay?.pos ? ll(trip.calls[k].quay!.pos) : null);
  const i = idx(p.seq), pa = trip.pathAt || [], pFrom = p.from ? ll(p.from) : null;
  if (p.state === PositionState.AT) return (path[pa[i]] ? [...path[pa[i]]] as LngLat : null) || (trip.calls[i] ? quay(i) : pFrom);
  const j = idx(p.nextSeq), f = Math.min(1, Math.max(0, Number(p.frac) || 0));
  if (path.length && i >= 0 && j > i && pa[i] != null && pa[j] != null && pa[j] > pa[i]) {
    const pts = path.slice(pa[i], pa[j] + 1), cum = cumKm(pts);
    return pointAtKm(pts, cum, cum[cum.length - 1] * f);
  }
  const a = pFrom || quay(i), b = (p.to ? ll(p.to) : null) || quay(j);
  return a && b ? [a[0] + (b[0] - a[0]) * f, a[1] + (b[1] - a[1]) * f] : a;
}

export function legNow(starts: (number | null)[], now: number): number {
  let n = 0;
  for (let x = 1; x < starts.length; x++) if (starts[x] != null && now >= starts[x]!) n = x;
  return n;
}
