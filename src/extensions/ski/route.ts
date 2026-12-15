// The ski add-on's router (docs/ski.md): the quickest way from one point of a ski area to another, down its pistes
// and up its lifts, for the skier's speed and the hardest runs they take. No DOM, so tools/test_ski.mts imports it.
//
// The graph: every vertex of a piste (pistes are drawn downhill, so they are one-way unless the data says both) and
// the two ends of a lift (no getting on or off halfway; gondolas and cable cars also ride down). Pistes and lifts in
// OpenStreetMap often do not share a node where you go from one to the other, so vertices of different runs and lifts
// within JOIN_M of each other are joined by a short walk (sidestepping, skating). The start and the end are joined to
// every vertex within REACH_M, on foot.
import type { StopCall } from '../../kante-api.ts';
import { categoryMode } from '../../line-colors.ts';
import { WalkKind } from '../../gen/kante/v1/engine_api.js';
import { fromSwiss, swissParts } from '../../swiss-time.ts';

/** [lon, lat] */
export type LngLat = [number, number];
export type Difficulty = 'novice' | 'easy' | 'intermediate' | 'advanced' | 'expert' | 'freeride';
/** `j`: it goes on from a piece of the same lift drawn apart (tools/build_ski.py chain_lifts): ridden on, no wait. */
export interface Lift { n?: string; k: string; c: LngLat[]; s?: number; j?: 1 }
export interface Piste { n?: string; r?: string; d?: Difficulty; c: LngLat[]; w?: 1 }
export interface Place { n: string; k: string; c: LngLat }
/** One file of ski/ (tools/build_ski.py). */
export interface SkiArea { n: string; b: [number, number, number, number]; lifts: Lift[]; pistes: Piste[]; places: Place[] }
export interface Prefs {
  /** The skier's speed on an easy run, stops included. */
  kmh: number;
  /** The hardest runs they take. */
  max: Difficulty;
  /** Each lift's wait, s, by its index (Infinity: closed); without one, LIFT_WAIT_S (the Lift busyness switch). */
  waits?: number[];
  /** Down on skis only: no lift ridden down (Ski down, index.ts: riding down is what the journeys do already). */
  skisDown?: boolean;
}
export interface Leg {
  kind: 'piste' | 'lift' | 'walk';
  /** The lift's or the run's name, or its number. */
  name: string;
  /** The run's difficulty; the lift's kind (chair_lift…). */
  what?: string;
  m: number;
  s: number;
  c: LngLat[];
}
export interface Route {
  s: number;
  m: number;
  legs: Leg[];
  /** The hardest run it takes (no run: easy). */
  hardest: Difficulty;
}

export const DIFFICULTIES: Difficulty[] = ['novice', 'easy', 'intermediate', 'advanced', 'expert', 'freeride'];
export const DEFAULT_PREFS: Prefs = { kmh: 25, max: 'advanced' };
// slower on harder runs: shorter turns, more stops
export const PACE: Record<Difficulty, number> = { novice: 1, easy: 1, intermediate: .9, advanced: .75, expert: .65, freeride: .6 };
/** Line speeds, m/s, where the data has no ride time (aerialway:duration). */
const LIFT_MS: Record<string, number> = {
  chair_lift: 4, gondola: 5.5, cable_car: 8, mixed_lift: 5, funicular: 6,
  drag_lift: 2.8, 't-bar': 2.8, 'j-bar': 2.8, platter: 2.8, rope_tow: 2, magic_carpet: .6,
};
export const RIDE_DOWN = new Set(['gondola', 'cable_car', 'mixed_lift', 'funicular']);
const LIFT_WAIT_S = 120;
const WALK_MS = 1;
export const JOIN_M = 40;
export const REACH_M = 300;

export function distM(a: LngLat, b: LngLat): number {
  const k = Math.cos(((a[1] + b[1]) / 2) * Math.PI / 180);
  return Math.hypot((a[0] - b[0]) * k, a[1] - b[1]) * 111_195;
}
const lengthM = (c: LngLat[]) => c.reduce((s, p, i) => (i ? s + distM(c[i - 1], p) : 0), 0);

/** A run the skier takes: missing difficulties count as intermediate, connections (no difficulty, both ways) as easy. */
export const takes = (p: Piste, max: Difficulty) =>
  DIFFICULTIES.indexOf(p.d || (p.w ? 'easy' : 'intermediate')) <= DIFFICULTIES.indexOf(max);

interface Edge { to: number; s: number; m: number; f: number; c: LngLat[] }

/** The area's runs and lifts as a graph for these prefs, the end `to` (vertex n + 1) joined to it; the start (n) is
 *  joined by the caller (within()). */
function graph(area: SkiArea, to: LngLat, prefs: Prefs) {
  const pts: LngLat[] = [];
  const ids = new Map<string, number>();
  const out: Edge[][] = [];
  const vertex = (p: LngLat) => {
    const k = p[0] + ',' + p[1];
    let i = ids.get(k);
    if (i === undefined) { ids.set(k, (i = pts.length)); pts.push(p); out.push([]); }
    return i;
  };
  // features: lifts first, then pistes (f indexes both; -1 is a walk)
  const nl = area.lifts.length;
  const owner: number[] = [];
  const own = (i: number, f: number) => { if (owner[i] === undefined) owner[i] = f; else if (owner[i] !== f) owner[i] = -2; };
  // riding down, the wait is where a piece another goes on from is boarded: at its top only when none goes on from it
  const goneOn = new Set(area.lifts.filter((l) => l.j).map((l) => [l.n, l.k, l.c[0]].join()));
  area.lifts.forEach((l, f) => {
    const wait = prefs.waits?.[f] ?? LIFT_WAIT_S;
    if (l.c.length < 2 || wait === Infinity) return;
    const a = vertex(l.c[0]), b = vertex(l.c[l.c.length - 1]);
    own(a, f); own(b, f);
    const m = lengthM(l.c);
    const ride = l.s || m / (LIFT_MS[l.k] || 4);
    out[a].push({ to: b, s: ride + (l.j ? 0 : wait), m, f, c: l.c });
    if (RIDE_DOWN.has(l.k) && !prefs.skisDown) out[b].push({ to: a, s: ride + (goneOn.has([l.n, l.k, l.c.at(-1)].join()) ? 0 : wait), m, f, c: [...l.c].reverse() });
  });
  area.pistes.forEach((p, j) => {
    if (!takes(p, prefs.max)) return;
    const f = nl + j, ms = (prefs.kmh / 3.6) * PACE[p.d || (p.w ? 'easy' : 'intermediate')];
    for (let i = 1; i < p.c.length; i++) {
      const a = vertex(p.c[i - 1]), b = vertex(p.c[i]), m = distM(p.c[i - 1], p.c[i]);
      own(a, f); own(b, f);
      out[a].push({ to: b, s: m / ms, m, f, c: [p.c[i - 1], p.c[i]] });
      if (p.w) out[b].push({ to: a, s: m / ms, m, f, c: [p.c[i], p.c[i - 1]] });
    }
  });
  const n = pts.length;
  // a grid of ~JOIN_M cells over the vertices, for the joins and for reaching the start and the end
  const cell = JOIN_M / 111_195;
  const grid = new Map<string, number[]>();
  const key = (p: LngLat, dx = 0, dy = 0) => (Math.floor(p[0] / cell) + dx) + ':' + (Math.floor(p[1] / cell) + dy);
  pts.forEach((p, i) => { const k = key(p); const g = grid.get(k); if (g) g.push(i); else grid.set(k, [i]); });
  const within = (p: LngLat, r: number, fn: (i: number, m: number) => void) => {
    const span = Math.ceil(r / JOIN_M / Math.cos(p[1] * Math.PI / 180));
    for (let dx = -span; dx <= span; dx++) {
      for (let dy = -span; dy <= span; dy++) {
        for (const i of grid.get(key(p, dx, dy)) || []) {
          const m = distM(p, pts[i]);
          if (m <= r) fn(i, m);
        }
      }
    }
  };
  // a join leads to the vertex's copy n + 2 + j, which has no joins: one walk at a time, so no walking on from
  // vertex to vertex of a run not taken (stepping stones) or along one
  const S = n, T = n + 1, FOOT = n + 2;
  for (let i = 0; i < n; i++) {
    within(pts[i], JOIN_M, (j, m) => {
      if (j !== i && (owner[i] !== owner[j] || owner[i] === -2)) out[i].push({ to: FOOT + j, s: m / WALK_MS, m, f: -1, c: [pts[i], pts[j]] });
    });
  }
  // the start (n: its walks are the caller's) and the end (n + 1)
  out.push([], []);
  within(to, REACH_M, (i, m) => out[i].push({ to: T, s: m / WALK_MS, m, f: -1, c: [pts[i], to] }));
  for (let i = 0; i < n; i++) out.push(out[i].filter((e) => e.f >= 0 || e.to === T));
  return { pts, out, nl, S, T, within };
}

/** Dijkstra from `src` (until `stop`, if given), with a binary heap of [seconds, vertex]. */
function dijkstra(out: Edge[][], src: number, stop = -1) {
  const best = new Float64Array(out.length).fill(Infinity);
  const via: (Edge & { from: number })[] = new Array(out.length);
  const heap: [number, number][] = [];
  const push = (x: [number, number]) => {
    heap.push(x);
    for (let i = heap.length - 1; i > 0;) {
      const p = (i - 1) >> 1;
      if (heap[p][0] <= heap[i][0]) break;
      [heap[p], heap[i]] = [heap[i], heap[p]]; i = p;
    }
  };
  const pop = () => {
    const top = heap[0], last = heap.pop()!;
    if (heap.length) {
      heap[0] = last;
      for (let i = 0; ;) {
        const l = 2 * i + 1, r = l + 1;
        let m = i;
        if (l < heap.length && heap[l][0] < heap[m][0]) m = l;
        if (r < heap.length && heap[r][0] < heap[m][0]) m = r;
        if (m === i) break;
        [heap[m], heap[i]] = [heap[i], heap[m]]; i = m;
      }
    }
    return top;
  };
  best[src] = 0;
  push([0, src]);
  while (heap.length) {
    const [s, v] = pop();
    if (s > best[v]) continue;
    if (v === stop) break;
    for (const e of out[v]) {
      const t = s + e.s;
      if (t < best[e.to]) { best[e.to] = t; via[e.to] = { ...e, from: v }; push([t, e.to]); }
    }
  }
  return { best, via };
}

/** The quickest route from `from` to `to` in `area`, or null when either is not near a run or a lift, or the runs
 *  the skier takes do not lead there. */
export function skiRoute(area: SkiArea, from: LngLat, to: LngLat, prefs: Prefs): Route | null {
  const { pts, out, nl, S, T, within } = graph(area, to, prefs);
  within(from, REACH_M, (i, m) => out[S].push({ to: i, s: m / WALK_MS, m, f: -1, c: [from, pts[i]] }));
  const direct = distM(from, to);
  if (direct <= REACH_M) out[S].push({ to: T, s: direct / WALK_MS, m: direct, f: -1, c: [from, to] });
  if (!out[S].length) return null;
  const { best, via } = dijkstra(out, S, T);
  if (best[T] === Infinity) return null;

  // the edges back from the end, then joined into legs: one a run, a lift or a walk
  const edges: Edge[] = [];
  for (let v = T; v !== S; v = via[v].from) edges.unshift(via[v]);
  const legs: Leg[] = [];
  const rank = (d: Difficulty) => DIFFICULTIES.indexOf(d);
  let lastF = NaN, hardest: Difficulty = 'easy';
  for (const e of edges) {
    const leg = legs[legs.length - 1];
    if (leg && e.f === lastF) {
      leg.m += e.m; leg.s += e.s; leg.c.push(...e.c.slice(1));
      continue;
    }
    lastF = e.f;
    if (e.f < 0) legs.push({ kind: 'walk', name: '', m: e.m, s: e.s, c: [...e.c] });
    else if (e.f < nl) { const l = area.lifts[e.f]; legs.push({ kind: 'lift', name: l.n || '', what: l.k, m: e.m, s: e.s, c: [...e.c] }); }
    else {
      const p = area.pistes[e.f - nl], d = p.d || (p.w ? 'easy' : 'intermediate');
      if (rank(d) > rank(hardest)) hardest = d;
      legs.push({ kind: 'piste', name: p.n || p.r || '', what: p.d, m: e.m, s: e.s, c: [...e.c] });
    }
  }
  // a run's or a lift's name on two in a row (one cut into ways) is one
  const merged: Leg[] = [];
  for (const l of legs) {
    const prev = merged[merged.length - 1];
    if (prev && l.kind !== 'walk' && l.kind === prev.kind && l.name && l.name === prev.name && l.what === prev.what) {
      prev.m += l.m; prev.s += l.s; prev.c.push(...l.c.slice(1));
    } else merged.push(l);
  }
  return { s: best[T], m: merged.reduce((a, l) => a + l.m, 0), legs: merged, hardest };
}

/** The routes to offer, easiest first: the quickest on blue runs only, then with red, black, expert runs, ski routes,
 *  each only when it is at least a minute quicker than the one before (else the easier one is as good). */
export function skiRouteOptions(area: SkiArea, from: LngLat, to: LngLat, kmh: number, waits?: number[], skisDown?: boolean): Route[] {
  const out: Route[] = [];
  for (const max of ['easy', 'intermediate', 'advanced', 'expert', 'freeride'] as Difficulty[]) {
    const r = skiRoute(area, from, to, { kmh, max, waits, skisDown });
    const last = out[out.length - 1];
    // (one as hard as the one before is quicker only by walking a little more to or from a harder run)
    if (r && (!last || (r.s < last.s - 60 && r.hardest !== last.hardest))) out.push(r);
  }
  return out;
}

/** The quickest time from each of `froms` to `to`, s (Infinity: no way), as skiRoute() finds it: one search back from
 *  the end for them all (a skiRoute() for each of an area's top stations is too slow for a drawing of the list). */
export function skiTimes(area: SkiArea, froms: LngLat[], to: LngLat, prefs: Prefs): number[] {
  const { out, T, within } = graph(area, to, prefs);
  const back: Edge[][] = out.map(() => []);
  out.forEach((es, v) => { for (const e of es) back[e.to].push({ ...e, to: v }); });
  const { best } = dijkstra(back, T);
  return froms.map((from) => {
    const direct = distM(from, to);
    let s = direct <= REACH_M ? direct / WALK_MS : Infinity;
    within(from, REACH_M, (i, m) => { s = Math.min(s, m / WALK_MS + best[i]); });
    return s;
  });
}

type Box = [number, number, number, number];
/** In box b widened by m, in degrees of latitude (metres / 111 195): east and west, as many metres. */
export const inBox = (ll: LngLat, b: Box, m = 0) => {
  const mx = m / Math.cos(ll[1] * Math.PI / 180);
  return ll[0] >= b[0] - mx && ll[0] <= b[2] + mx && ll[1] >= b[1] - m && ll[1] <= b[3] + m;
};

/** The ski areas whose boxes, widened by m (degrees), have a point, best first: the one whose runs and lifts are
 *  nearest, of those loaded (boxes overlap: a smaller box can lie inside a neighbour's runs); then a box that has it
 *  without the margin; then the smallest. */
export function areasAt<A extends { id: string; b: Box }>(list: A[], loaded: Map<string, SkiArea>, ll: LngLat, m = 0): A[] {
  const k = Math.cos(ll[1] * Math.PI / 180), near = new Map<A, number>();
  for (const a of list) {
    if (!inBox(ll, a.b, m)) continue;
    const d = loaded.get(a.id);
    let best = Infinity;
    for (const w of d ? [...d.lifts, ...d.pistes] : []) {
      for (const c of w.c) best = Math.min(best, ((c[0] - ll[0]) * k) ** 2 + (c[1] - ll[1]) ** 2);
    }
    near.set(a, best);
  }
  const size = (a: A) => (a.b[2] - a.b[0]) * (a.b[3] - a.b[1]);
  return [...near.keys()].sort((x, y) => near.get(x)! - near.get(y)! || +inBox(ll, y.b) - +inBox(ll, x.b) || size(x) - size(y));
}

// ---- Skiing down, then on by public transport; by it to a lift's top, then skiing there (index.ts, the journey list's
//      "Ski down" and "Ski there") ----

/** A journey as valleyStop() reads it (engine-journey.ts Journey: not imported, it needs the page). */
type Rides = { parts: ({ type: 'walk' } | { type: 'ride'; line: { category: string }; to: StopCall })[] };
/** Where the journeys ride down to the valley: the stop the first of them that starts with a lift (a cable car, a
 *  gondola, a funicular: the timetable's 'cable' rides) gets off it, after any more lifts straight after it (a cable
 *  car, then a gondola: one way down). The one shown first is looked at first. null: none starts with a lift. */
export function valleyStop(o: { best: Rides; list: Rides[] }): StopCall | null {
  for (const j of [o.best, ...o.list]) {
    let down: StopCall | null = null;
    for (const p of j.parts) {
      if (p.type !== 'ride') continue;
      if (categoryMode(p.line.category) !== 'cable') break;
      down = p.to;
    }
    if (down) return down;
  }
  return null;
}

/** Whether the trip's via (journey.via: `kanteId`, its station, if one) is on the lifts down of the first of the
 *  journeys that starts with them (valleyStop()): a stop of theirs before the valley stop, or a place walked to
 *  between them. Skiing or riding down to the valley stop passes it by (and the journeys on from there would ride back
 *  up to it): no Ski down, Ride down then. */
export function viaOnLifts(o: { best: ViaRides; list: ViaRides[] }, via: { kanteId?: string } | null): boolean {
  if (!via) return false;
  for (const j of [o.best, ...o.list]) {
    let end = -1;
    for (const [i, p] of j.parts.entries()) {
      if (p.type !== 'ride') continue;
      if (categoryMode(p.line.category) !== 'cable') break;
      end = i;
    }
    if (end < 0) continue;
    return j.parts.slice(0, end + 1).some((p, i) => (p.type === 'walk' ? p.kind === WalkKind.TO_VIA
      : !!via.kanteId && p.stops.slice(0, i === end ? -1 : undefined).some((s) => s.quay?.stationId === via.kanteId)));
  }
  return false;
}
type ViaRides = { parts: ({ type: 'walk'; kind?: number } | { type: 'ride'; line: { category: string }; stops: StopCall[] })[] };

/** Top stations this close are one (two lifts that meet there): the journeys to either get off at the same stop. */
const STATION_M = 100;
/** Where to leave the journeys to a place on the slopes (Ski there, index.ts): the top stations of the lifts the
 *  timetable runs (those that also ride down: cable cars, gondolas, funiculars; a lift drawn in pieces, each piece's
 *  top too, its mid stations; not one closed), the `n` quickest to `to` on skis, a station once. */
export function skiStations(area: SkiArea, to: LngLat, prefs: Prefs, n = 3): { ll: LngLat; s: number }[] {
  const tops = area.lifts.filter((l, f) => RIDE_DOWN.has(l.k) && l.c.length > 1 && prefs.waits?.[f] !== Infinity).map((l) => l.c[l.c.length - 1]);
  const s = skiTimes(area, tops, to, prefs), out: { ll: LngLat; s: number }[] = [];
  for (const i of tops.map((_, i) => i).sort((a, b) => s[a] - s[b])) {
    if (out.length < n && s[i] < Infinity && !out.some((x) => distM(x.ll, tops[i]) < STATION_M)) out.push({ ll: tops[i], s: s[i] });
  }
  return out;
}

/** The time asked, ms: now, or a later one (a Swiss date and time as the time picker writes them, empty for now). */
export function askedAt(q: { date: string; time: string }, now: number): number {
  const p = swissParts(now), asked = q.date || q.time ? fromSwiss(q.date || p.date, q.time || p.time) : now;
  return Math.max(now, Number.isFinite(asked) ? asked : now);
}
/** When the skier is down, ms: `s` seconds after the time asked (askedAt()), to the next whole minute (the
 *  timetable's). */
export const downAt = (q: { date: string; time: string }, now: number, s: number): number =>
  Math.ceil((askedAt(q, now) + s * 1000) / 60_000) * 60_000;
