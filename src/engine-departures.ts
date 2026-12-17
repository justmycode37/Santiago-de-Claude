// Departure board fetching, quay-to-edge matching, per-edge top-up, and short-lived caching.
import { platformKey } from './util.ts';
import { distM } from './geo.ts';
import { KANTE } from './engine.ts';
import type { ShownLine } from './engine-journey.ts';
import { nowMs, nowS } from './now.ts';
import { Mode, QuayPrecision, ll, type Departure, type DeparturesResponse, type Quay } from './kante-api.ts';

interface KanteBoardStop { name: string; edges: { key: string; ll: LngLat }[] }
export interface BoardDeparture extends Departure {
  shown: ShownLine;
  time: number;
  late: number;
  edges: number[];
  label: string;
}

const LIMIT = 200;
const FEW = 6;
const ONE_DOT_M = 9;
const APART_M = 25;
const RECENT_MS = 60000;

const llOf = (q: Quay): LngLat => ll(q.pos);
const nearest = <T>(list: T[], dist: (x: T) => number) => list.reduce((a, b) => (dist(b) < dist(a) ? b : a));
const boardKey = (id: string, edge?: number | null) => `${id}|${edge ?? ''}`;

function edgesOfQuays(st: KanteBoardStop, quays: Quay[]) {
  const out = new Map<string, number[]>();
  const edges = st.edges.map((e, i) => ({ i, key: e.key, ll: e.ll }));
  const exact = (q: Quay) => q.precision === QuayPrecision.EDGE;
  const named = new Map<string, Quay[]>();
  const loose: Quay[] = [];
  for (const q of quays) {
    if (q.precision === QuayPrecision.STATION) { out.set(q.id, []); continue; }
    const key = platformKey(q.label);
    if (key && edges.some((e) => e.key === key)) {
      if (!named.has(key)) named.set(key, []);
      named.get(key)!.push(q);
    } else {
      loose.push(q);
    }
  }
  for (const q of loose) {
    const pool = exact(q) ? edges.filter((e) => !e.key).map((e) => ({ e, d: distM(e.ll, llOf(q)) })).sort((a, b) => a.d - b.d) : [];
    const on = pool.filter((p) => p.d <= ONE_DOT_M && p.d <= pool[0].d + 1.5);
    out.set(q.id, on.map((p) => p.e.i));
  }
  for (const [key, qs] of named) {
    const same = edges.filter((e) => e.key === key);
    const home = (q: Quay) => nearest(same, (e) => distM(e.ll, llOf(q)));
    const apart = same.length > 1 && qs.every((q) => exact(q) && distM(home(q).ll, llOf(q)) <= APART_M);
    const served = apart ? same.filter((e) => qs.some((q) => home(q) === e)) : same;
    for (const q of qs) {
      const mine = apart ? same.filter((e) => (served.includes(e) ? e : nearest(served, (s) => distM(s.ll, e.ll))) === home(q)) : same;
      out.set(q.id, mine.map((e) => e.i));
    }
  }
  return out;
}

function toBoard(st: KanteBoardStop, data: DeparturesResponse): BoardDeparture[] {
  const where = edgesOfQuays(st, data.quays || []);
  const labels = new Map((data.quays || []).map((q) => [q.id, q.label]));
  return (data.departures || [])
    .sort((a, b) => a.dep - b.dep)
    .map((d) => {
      const line = d.line || ({} as Partial<NonNullable<Departure['line']>>);
      const cat = line.category || '';
      const name = line.name || '';
      const road = line.mode === Mode.BUS || line.mode === Mode.TRAM;
      const rest = !road && cat && name.toUpperCase().startsWith(cat.toUpperCase()) ? name.slice(cat.length).trim() : name;
      const shown = { category: cat, number: rest || (road ? '' : d.number) || '', name: d.number || '', operator: line.operator || '', to: d.headsign || '' };
      const late = d.live && d.aimedDep != null ? Math.max(0, Math.floor((d.dep - d.aimedDep) / 60)) : 0;
      return { ...d, shown, time: d.dep * 1000, late, edges: where.get(d.quayId) || [], label: labels.get(d.quayId) || '' };
    });
}

const stationOf = new Map<string, string | null>();
const recentStops = new Map<string, { at: number; data: DeparturesResponse }>();
const recentBoards = new Map<string, { at: number; board: BoardDeparture[] }>();

async function addOwn(K: typeof KANTE, st: KanteBoardStop, data: DeparturesResponse, edge: number) {
  const own: string[] = [];
  for (const [id, on] of edgesOfQuays(st, data.quays || [])) if (on.includes(edge)) own.push(id);
  const depKey = (d: Departure) => `${d.tripId}|${d.serviceDate}|${d.seq}`;
  const have = new Set(data.departures.map(depKey));
  const until = nowS() + 86400;
  const given = new Map((data.topUps || []).map((t) => [t.quayId, t]));
  const more = await Promise.all(own.slice(0, 4).map((quay) => given.get(quay) ?? K.departures({ at: { case: 'quay', value: quay }, limit: FEW }).catch(() => null)));
  for (const m of more) {
    for (const d of m?.departures || []) {
      const k = depKey(d);
      if (!own.includes(d.quayId) || d.dep > until || have.has(k)) continue;
      have.add(k);
      data.departures.push(d);
    }
  }
}

function recent(uic: string | number, st: KanteBoardStop, edge?: number | null): BoardDeparture[] | null {
  const id = KANTE?.stationIdOf(uic);
  if (!id) return null;
  const fresh = <T extends { at: number }>(k: T | undefined) => (k && Date.now() - k.at < RECENT_MS ? k : null);
  const own = fresh(recentBoards.get(boardKey(id, edge)));
  const stop = own ? null : fresh(recentStops.get(id));
  const board = own ? own.board : stop ? toBoard(st, stop.data) : null;
  const left = board?.filter((d) => d.time >= nowMs());
  return left?.length ? left : null;
}

async function load(uic: string | number, st: KanteBoardStop, edge?: number | null) {
  if (!KANTE) throw Object.assign(new Error('engine.js not loaded'), { reason: 'off' });
  const id = KANTE.stationIdOf(uic);
  if (!id || stationOf.get(id) === null) return [];
  let data: DeparturesResponse | null = null;
  const topUp = edge != null && KANTE.has('departures-top-up') ? { topUp: FEW } : {};
  for (const station of stationOf.has(id) ? [stationOf.get(id)!] : [id, id.replace('Parent', '')]) {
    try {
      data = await KANTE.departures({ at: { case: 'station', value: station }, limit: LIMIT, ...topUp });
      stationOf.set(id, station);
      break;
    } catch (e) {
      if (KANTE.failure(e) !== 'refused') throw e;
    }
  }
  if (!data) { stationOf.set(id, null); return []; }
  if (recentStops.size >= 50) recentStops.delete(recentStops.keys().next().value!);
  recentStops.set(id, { at: Date.now(), data: { ...data, departures: [...data.departures] } });
  if (edge != null && toBoard(st, data).filter((d) => !d.cancelled && d.edges.includes(edge)).length < FEW) await addOwn(KANTE, st, data, edge);
  const board = toBoard(st, data);
  if (recentBoards.size >= 50) recentBoards.delete(recentBoards.keys().next().value!);
  recentBoards.set(boardKey(id, edge), { at: Date.now(), board });
  return board;
}

function stationId(uic: string | number): string | null {
  const id = KANTE?.stationIdOf(uic);
  if (!id) return null;
  const known = stationOf.get(id);
  return known === undefined ? id : known;
}

export const KANTE_BOARD = { load, recent, toBoard, edgesOfQuays, stationId };
