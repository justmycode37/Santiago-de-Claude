// Departure board fetching, quay-to-edge matching, per-edge top-up, and short-lived caching.
import { platformKey } from './util.ts';
import { distM } from './geo.ts';
import { KANTE, type KanteError } from './engine.ts';
import { nowMs, nowS } from './now.ts';
import { delayMinutes } from './swiss-time.ts';
import { shownCategory } from './line-colors.ts';
import { CODE, Mode, QuayPrecision, ll, type Departure, type DeparturesResponse, type Quay } from './kante-api.ts';
export interface ShownLine {
  name: string;
  category: string;
  number: string;
  operator: string;
  to?: string;
}
interface KanteBoardStop {
  name: string;
  edges: { key: string; ll: LngLat }[];
}
export interface BoardDeparture extends Departure {
  shown: ShownLine;
  time: number;
  late: number;
  edges: number[];
  label: string;
  /** By the timetable alone: there was no live data. */
  isPlanOnly?: true;
}
const LIMIT = 200,
  FEW = 6,
  ONE_DOT_M = 9,
  APART_M = 25,
  RECENT_MS = 60000;
const llOf = (q: Quay): LngLat => ll(q.pos),
  boardKey = (id: string, edge?: number | null) => `${id}|${edge ?? ''}`;
const nearest = <T>(list: T[], dist: (x: T) => number) => list.reduce((a, b) => (dist(b) < dist(a) ? b : a));
const stationOf = new Map<string, string | null>(),
  recentStops = new Map<string, { at: number; data: DeparturesResponse }>();
const recentBoards = new Map<string, { at: number; board: BoardDeparture[] }>();
const putCapped = <V>(m: Map<string, V>, k: string, v: V) => {
  if (m.size >= 50) m.delete(m.keys().next().value!);
  m.set(k, v);
};
function edgesOfQuays(st: KanteBoardStop, quays: Quay[]) {
  const out = new Map<string, number[]>(),
    edges = st.edges.map((e, i) => ({ i, key: e.key, ll: e.ll }));
  const exact = (q: Quay) => q.precision === QuayPrecision.EDGE,
    named = new Map<string, Quay[]>(),
    loose: Quay[] = [];
  for (const q of quays) {
    const key = q.precision === QuayPrecision.STATION ? '' : platformKey(q.label);
    if (q.precision === QuayPrecision.STATION) out.set(q.id, []);
    else if (key && edges.some((e) => e.key === key)) (named.get(key) ?? named.set(key, []).get(key)!).push(q);
    else loose.push(q);
  }
  for (const q of loose) {
    const pool = exact(q)
      ? edges
          .filter((e) => !e.key)
          .map((e) => ({ e, d: distM(e.ll, llOf(q)) }))
          .sort((a, b) => a.d - b.d)
      : [];
    out.set(
      q.id,
      pool.filter((p) => p.d <= ONE_DOT_M && p.d <= pool[0].d + 1.5).map((p) => p.e.i),
    );
  }
  for (const [key, qs] of named) {
    const same = edges.filter((e) => e.key === key),
      home = (q: Quay) => nearest(same, (e) => distM(e.ll, llOf(q)));
    const apart = same.length > 1 && qs.every((q) => exact(q) && distM(home(q).ll, llOf(q)) <= APART_M);
    const served = apart ? same.filter((e) => qs.some((q) => home(q) === e)) : same;
    for (const q of qs)
      out.set(
        q.id,
        (apart
          ? same.filter((e) => (served.includes(e) ? e : nearest(served, (s) => distM(s.ll, e.ll))) === home(q))
          : same
        ).map((e) => e.i),
      );
  }
  return out;
}
function toBoard(st: KanteBoardStop, data: DeparturesResponse): BoardDeparture[] {
  const where = edgesOfQuays(st, data.quays || []),
    labels = new Map((data.quays || []).map((q) => [q.id, q.label]));
  return (data.departures || [])
    .sort((a, b) => a.dep - b.dep)
    .map((d) => {
      const line = d.line || ({} as Partial<NonNullable<Departure['line']>>),
        own = line.category || '',
        cat = shownCategory(line.mode, own),
        name = line.name || '';
      const road = line.mode === Mode.BUS || line.mode === Mode.TRAM;
      const rest =
        !road && cat && cat === own && name.toUpperCase().startsWith(cat.toUpperCase())
          ? name.slice(cat.length).trim()
          : name;
      const shown = {
        category: cat,
        number: rest || (road ? '' : d.number) || '',
        name: d.number || '',
        operator: line.operator || '',
        to: d.headsign || '',
      };
      const late = d.live && d.aimedDep != null ? Math.max(0, delayMinutes(d.dep, d.aimedDep)) : 0;
      return {
        ...d,
        shown,
        time: d.dep * 1000,
        late,
        edges: where.get(d.quayId) || [],
        label: labels.get(d.quayId) || '',
        ...(data.realtime ? {} : { isPlanOnly: true as const }),
      };
    });
}
/** Those of the platform's own quays, which the engine sends along where the stop's next ones have few of them. */
function addOwn(st: KanteBoardStop, data: DeparturesResponse, edge: number) {
  const own = [...edgesOfQuays(st, data.quays || [])].filter(([, on]) => on.includes(edge)).map(([id]) => id);
  const depKey = (d: Departure) => `${d.tripId}|${d.serviceDate}|${d.seq}`,
    have = new Set(data.departures.map(depKey)),
    until = nowS() + 86400;
  for (const t of data.topUps)
    for (const d of own.includes(t.quayId) ? t.departures : []) {
      const k = depKey(d);
      if (!own.includes(d.quayId) || d.dep > until || have.has(k)) continue;
      have.add(k);
      data.departures.push(d);
    }
}
function recent(uic: string | number, st: KanteBoardStop, edge?: number | null): BoardDeparture[] | null {
  const id = KANTE?.stationIdOf(uic);
  if (!id) return null;
  const fresh = <T extends { at: number }>(k: T | undefined) => (k && Date.now() - k.at < RECENT_MS ? k : null);
  const own = fresh(recentBoards.get(boardKey(id, edge))),
    stop = own ? null : fresh(recentStops.get(id));
  const left = (own ? own.board : stop ? toBoard(st, stop.data) : null)?.filter((d) => d.time >= nowMs());
  return left?.length ? left : null;
}
/** The engine has no such station (any other refusal, a time it does not cover say, is not about the stop). */
const noStation = (e: unknown) =>
  KANTE.failure(e) === 'refused' &&
  ((e as KanteError).code === CODE.NotFound || /unknown station/.test((e as KanteError).message));
async function load(uic: string | number, st: KanteBoardStop, edge?: number | null, nearby = false) {
  if (!KANTE) throw Object.assign(new Error('engine.js not loaded'), { reason: 'off' });
  const id = KANTE.stationIdOf(uic),
    client = nearby ? KANTE.cached : KANTE;
  // A station absent from the local timetable can still be known to the server.
  if (!id || (!nearby && stationOf.get(id) === null)) return [];
  const known = !nearby && stationOf.get(id);
  let data: DeparturesResponse | null = null;
  for (const station of known ? [known] : [id, id.replace('Parent', '')]) {
    try {
      data = await client.departures({
        at: { case: 'station', value: station },
        limit: LIMIT,
        ...(edge != null && { topUp: FEW }),
      });
      if (!nearby) stationOf.set(id, station);
      break;
    } catch (e) {
      if (!noStation(e)) throw e;
    }
  }
  if (!data) {
    if (!nearby) stationOf.set(id, null);
    return [];
  }
  putCapped(recentStops, id, { at: Date.now(), data: { ...data, departures: [...data.departures] } });
  if (edge != null && toBoard(st, data).filter((d) => !d.cancelled && d.edges.includes(edge)).length < FEW)
    addOwn(st, data, edge);
  const board = toBoard(st, data);
  putCapped(recentBoards, boardKey(id, edge), { at: Date.now(), board });
  return board;
}
const stationId = (uic: string | number): string | null =>
  ((id) => (id ? (stationOf.has(id) ? stationOf.get(id)! : id) : null))(KANTE?.stationIdOf(uic));
const nearby = (uic: string | number, st: KanteBoardStop) => load(uic, st, null, true);
export const KANTE_BOARD = { load, nearby, recent, toBoard, edgesOfQuays, stationId };
interface Service {
  time: number;
  headsign: string;
  towards?: string;
  cancelled: boolean;
  shown: { category: string; number: string };
}
export function nearbyServices<T extends Service>(board: T[], now: number) {
  const services = new Map<string, T>();
  for (const d of board) {
    if (d.time < now) continue;
    const key = JSON.stringify([d.shown.category, d.shown.number, d.headsign || d.towards, !!d.cancelled]);
    if (!services.has(key)) services.set(key, d);
    if (services.size === 4) break;
  }
  return services;
}
