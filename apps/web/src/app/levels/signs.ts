// What there is to read on a level, after the iPhone's LevelSigns.swift and LevelSignPlaces.swift: its platforms' numbers and sectors, what its passages are called, its shops and its ways out,
// as the station's model has them. And what the levels are called in a list.
import type { XY } from '../../geom2d.ts';
import { distance, type Level } from './plan.ts';
import type { P } from './field.ts';

/** `island`: two platforms with one floor between their tracks, as they are written on site ("41/42"). `up`: a flight from under the street that comes out there. */
export type SignKind =
  | ('platform' | 'island' | 'sector' | 'passage' | 'shop' | 'exit' | 'up')
  | ('toilets' | 'lockers' | 'info' | 'meeting-point' | 'tickets');
export interface Sign {
  /** Which of the levels one can look at. */
  floor: number;
  kind: SignKind;
  text: string;
  xy: XY;
  /** Of a platform: the number of its stop (UIC). */
  stop?: string;
}
/** Metres from the top of a flight to the place or the way out it is called after, and between two signs with the same words. */
const BESIDE = 45,
  APART = 90,
  ONCE = new Set<SignKind>(['passage', 'up', 'exit', 'sector']);
const far = (a: P, b: P) => Math.hypot(a[0] - b[0], a[1] - b[1]),
  middle = (a: P, b: P): XY => [(a[0] + b[0]) / 2, (a[1] + b[1]) / 2],
  words = (name: string) => name.split('(')[0].trim();
type Stop = StationStop & { ref: string };
export const trainStops = (m: StationModel): Stop[] =>
  m.stops.filter((s) => s.mode === 'train' && s.ref).map((s) => ({ ...s, ref: String(s.ref) }));

/** @param floorOf which of the levels one can look at a level of the model is; -1: none */
export function signsOf(m: StationModel, s: StationSolid, floorOf: (level: number) => number): Sign[] {
  const out: Sign[] = [],
    said = new Map<string, XY[]>();
  const add = (level: number, kind: SignKind, text: string, xy: XY, stop?: string) => {
    const floor = floorOf(level);
    if (floor < 0) return;
    // (a passage of three pieces has its name three times: once is enough; and a sector is the same on both sides of an island)
    if (ONCE.has(kind)) {
      const id = `${floor} ${kind === 'sector'} ${text}`,
        known = said.get(id) ?? said.set(id, []).get(id)!;
      if (known.some((p) => far(p, xy) < (kind === 'sector' ? 15 : APART))) return;
      known.push(xy);
    }
    out.push({ floor, kind, text, xy, ...(stop ? { stop } : {}) });
  };
  const levelAt = (z: number) =>
    ((l) => (l && Math.abs(l.z - z) < 1 ? l : null))(
      s.levels.reduce<StationLevel | null>((a, b) => (a && Math.abs(a.z - z) <= Math.abs(b.z - z) ? a : b), null),
    );

  const trains = trainStops(m),
    exits = m.entrances.filter((e) => e.name).map((e) => ({ level: e.level, name: words(e.name), xy: e.xy })),
    islands = islandsOf(trains, s.slabs),
    { edges, middles } = signPlaces(
      trains.map((t, n) => ({
        level: t.level,
        xy: t.xy,
        other: islands.flatMap(([a, b]) => (a === n ? [b] : b === n ? [a] : []))[0],
      })),
      s,
    );
  trains.forEach((t, n) => add(t.level, 'platform', t.ref, edges[n], t.uic));
  for (const [a, b] of islands)
    add(trains[a].level, 'island', `${trains[a].ref}/${trains[b].ref}`, middles[a], trains[a].uic);
  for (const c of m.sectors ?? []) {
    const t = c.name && c.xy && trains.find((x) => x.ref === String(c.ref));
    if (t) add(t.level, 'sector', c.name, c.xy);
  }
  for (const e of exits) add(e.level, 'exit', e.name, e.xy);
  const places = s.labels.flatMap((l) => {
    const at = l.kind === 'place' && l.text ? levelAt(l.z) : null;
    return at ? [{ level: at.id, name: words(l.text), xy: [l.x, l.y] as XY }] : [];
  });
  for (const l of places)
    if (!exits.some((e) => e.level === l.level && e.name === l.name)) add(l.level, 'passage', l.name, l.xy);
  // (where one comes out: the nearest way out or square at the top of the flight, the best flight for each)
  const ups = new Map<string, { away: number; level: number; name: string; xy: XY }>();
  for (const c of s.connectors) {
    if (c.kind === 'elevator' || !c.pts.length) continue;
    const lo = c.pts.reduce((a, b) => (b[2] < a[2] ? b : a)),
      hi = c.pts.reduce((a, b) => (b[2] > a[2] ? b : a)),
      from = levelAt(lo[2]);
    if (!from || from.id >= 0 || levelAt(hi[2])?.id !== 0) continue;
    for (const e of [...exits, ...places]) {
      const id = `${from.id} ${e.name}`,
        away = far(e.xy, hi);
      if (e.level === 0 && away < Math.min(BESIDE, ups.get(id)?.away ?? Infinity))
        ups.set(id, { away, level: from.id, name: e.name, xy: [lo[0], lo[1]] });
    }
  }
  for (const [, u] of [...ups].sort(([a], [b]) => (a < b ? -1 : 1))) add(u.level, 'up', u.name, u.xy);
  // (a shop that stands empty has no name one looks for)
  for (const r of s.rooms)
    if (r.name && !['vacant', 'toilets', 'bahnhof'].includes(r.name.toLowerCase()) && r.ring.length > 2)
      add(r.level, 'shop', r.name, [
        r.ring.reduce((n, p) => n + p[0], 0) / r.ring.length,
        r.ring.reduce((n, p) => n + p[1], 0) / r.ring.length,
      ]);
  for (const p of m.pois) add(p.level, p.kind, p.name ?? '', p.xy);
  return out;
}

/** Platforms one after the other whose people stand on the same floor: by the ways to them, in a plan (it has none) by the floor itself.
 *  @returns the two of each, by their places in `trains` */
function islandsOf(trains: Stop[], slabs: StationSolidSlab[]): [number, number][] {
  return trains.flatMap((a, i): [number, number][] => {
    if (!/^\d+$/.test(a.ref)) return [];
    const next = String(+a.ref + 1),
      k = trains.findIndex((b) => b.ref === next && b.level === a.level && b.uic === a.uic);
    if (k < 0) return [];
    const b = trains[k];
    if (!a.nodes?.length && !b.nodes?.length)
      return slabs.some((s) => s.level === a.level && isOn(s, a.xy) && isOn(s, b.xy)) ? [[i, k]] : [];
    const [own, others] = [new Set(a.nodes), new Set(b.nodes)],
      both = [...own].filter((n) => others.has(n)).length;
    return both > 0 && both * 2 >= Math.min(own.size, others.size) ? [[i, k]] : [];
  });
}
/** On it, or at its edge, where a platform's own place is. */
function isOn({ rings: [r] }: StationSolidSlab, p: P): boolean {
  if (!r || r.length < 3) return false;
  let isIn = false;
  for (let i = 0; i < r.length; i++) {
    const [a, b] = [r[i], r[(i + 1) % r.length]];
    if (distance(p, a, b) < 2) return true;
    if (a[1] > p[1] !== b[1] > p[1] && p[0] < a[0] + ((p[1] - a[1]) / (b[1] - a[1])) * (b[0] - a[0])) isIn = !isIn;
  }
  return isIn;
}

/** Metres one goes to either side of its middle, and how far from the others it has to be then; how far the two numbers at an island's edges go apart. */
const ASIDE = 45,
  ROOM = 45,
  SPREAD = 6;
/** Where the numbers of a level's platforms stand: each platform's own, and that of its island (its own, where it is none). A platform has its place in its middle, and side by side they are a few metres
 *  apart: from a little further off one number would lie on the next. So every other one goes along its platform until it has room beside the next. */
function signPlaces(all: { level: number; xy: XY; other?: number }[], s: StationSolid): { edges: XY[]; middles: XY[] } {
  const middles = all.map((p) => (p.other === undefined ? p.xy : middle(p.xy, all[p.other].xy))),
    edges = all.map((p) => p.xy);
  for (const level of new Set(all.map((p) => p.level))) {
    const z = s.levels.find((l) => l.id === level)?.z;
    if (z === undefined) continue;
    const tracks = s.tracks
        .filter((t) => t.kind !== 'tram' && t.line.length > 1 && Math.abs(t.z + 0.5 - z) < 1.6)
        .map((t) => t.line),
      slabs = s.slabs.filter((b) => b.level === level);
    // (an island once, by the lower of its two)
    const mine = [...all.keys()].filter((n) => all[n].level === level && n < (all[n].other ?? Infinity)),
      along = mine.length ? wayAt(middles[mine[0]], tracks) : null;
    if (!along) continue;
    // (from one side of the station to the other)
    const across = (p: P) => -along[1] * p[0] + along[0] * p[1],
      row = mine.sort((a, b) => across(middles[a]) - across(middles[b])),
      moved = (p: XY, by: number) => movedAlong(p, by, along, tracks, slabs);
    row.forEach((n, k) => {
      // (the first stays in the middle, the next goes to one side, the one after that to the other)
      const room = (by: number) => {
        const p = moved(middles[n], by);
        return Math.min(...row.slice(0, k).map((m) => far(middles[m], p)));
      };
      const ways = [0, 1, -1, 0.5, -0.5, 1.5, -1.5].map((f) => f * ASIDE),
        by = ways.find((w) => room(w) >= ROOM) ?? ways.reduce((a, b) => (room(b) > room(a) ? b : a));
      middles[n] = moved(middles[n], by);
      const other = all[n].other;
      if (other === undefined) return void (edges[n] = middles[n]);
      const isAhead = (edges[other][0] - edges[n][0]) * along[0] + (edges[other][1] - edges[n][1]) * along[1] < 0;
      edges[n] = moved(edges[n], by + (isAhead ? SPREAD : -SPREAD));
      edges[other] = moved(edges[other], by + (isAhead ? -SPREAD : SPREAD));
      middles[other] = middles[n];
    });
  }
  return { edges, middles };
}
/** The way the nearest track goes there. */
function wayAt(p: P, tracks: XY[][]): XY | null {
  let best = Infinity,
    way: XY | null = null;
  for (const t of tracks)
    for (let k = 1; k < t.length; k++) {
      const [a, b] = [t[k - 1], t[k]],
        l = far(a, b),
        d = l > 0 ? distance(p, a, b) : Infinity;
      if (d < best) [best, way] = [d, [(b[0] - a[0]) / l, (b[1] - a[1]) / l]];
    }
  return way;
}
/** Along the nearest track, as far beside it as it was; less far where its platform ends before that. */
function movedAlong(p: XY, by: number, along: XY, tracks: XY[][], slabs: StationSolidSlab[]): XY {
  if (!by) return p;
  const gone = (d: number): XY => {
    let q = p;
    // (a few metres at a time: platforms are bent)
    for (let n = 0; n < 10; n++) {
      const w = wayAt(q, tracks);
      if (!w) return p;
      const k = ((w[0] * along[0] + w[1] * along[1] < 0 ? -1 : 1) * d) / 10;
      q = [q[0] + w[0] * k, q[1] + w[1] * k];
    }
    return q;
  };
  const own = slabs.filter((s) => isOn(s, p));
  for (const share of [1, 0.6, 0.3]) {
    const q = gone(by * share);
    if (!own.length || own.some((s) => isOn(s, q))) return q;
  }
  return p;
}

// What a level is called

/** "1", "−1", "0". */
export const signed = (l: number) => ((r) => (r < 0 ? '−' : '') + Math.abs(r))(Math.round(l * 10) / 10);
/** "3–18", "1–13, 49–50": numbers far apart are two groups. */
export function range(refs: Iterable<string>): string {
  const n = [...new Set([...refs].map((r) => parseInt(r)).filter((r) => r >= 0))].sort((a, b) => a - b),
    out: [number, number][] = [];
  for (const k of n) {
    const last = out.at(-1);
    if (last && k - last[1] <= 9) last[1] = k;
    else out.push([k, k]);
  }
  return out.map(([a, b]) => (a === b ? `${a}` : `${a}–${b}`)).join(', ');
}
/** By its platforms, which is what one looks for; else as the station calls it. */
export function levelName(l: Level, m: StationModel): string {
  const own = new Set(trainStops(m).flatMap((s) => (s.level === l.id ? [s.ref] : [])));
  if (own.size === 1) return `Platform ${[...own][0]}`;
  if (own.size) return `Platforms ${range(own)}`;
  return l.name || `Level ${signed(l.number)}`;
}
