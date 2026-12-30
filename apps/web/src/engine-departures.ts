// Departure board fetching, quay-to-edge matching, per-edge top-up, and short-lived caching.
import { stationCandidates } from './station-identity.ts';
import { platformKey } from './util.ts';
import { loadRules, rulesNow } from './rules.ts';
import { KANTE, type KanteError } from './engine.ts';
import { nowMs } from './now.ts';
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
const boardKey = (id: string, edge?: number | null) => `${id}|${edge ?? ''}`;
interface Turn {
  asks: boolean;
  recent: boolean;
  everyMs: number;
  few: number;
  limit: number;
}
function turn(hidden = false, ageMs?: number) {
  return rulesNow()?.<Turn>('board', { refresh: { hidden, ageMs } });
}
const stationOf = new Map<string, string | null>(),
  recentStops = new Map<string, { at: number; data: DeparturesResponse }>();
const recentBoards = new Map<string, { at: number; board: BoardDeparture[] }>();
const putCapped = <V>(m: Map<string, V>, k: string, v: V) => {
  if (m.size >= 50) m.delete(m.keys().next().value!);
  m.set(k, v);
};
function edgesOfQuays(st: KanteBoardStop, quays: Quay[]) {
  const points = st.edges.map(({ key, ll: [lon, lat] }) => ({ key, at: [lat, lon] }));
  const places = quays.map((q) => {
    const [lon, lat] = q.pos ? ll(q.pos) : [0, 0];
    return {
      id: q.id,
      key: platformKey(q.label),
      at: [lat, lon],
      station: q.precision === QuayPrecision.STATION,
      exact: q.precision === QuayPrecision.EDGE && !!q.pos,
    };
  });
  const edges = rulesNow()?.<Record<string, number[]>>('board', { edges: { points, quays: places } });
  return new Map(Object.entries(edges ?? {}));
}

const rowOf = (d: Departure, topUp?: string) => ({
  dep: d.dep,
  id: d.tripId ? `${d.tripId}|${d.serviceDate}|${d.seq}` : undefined,
  quay: d.quayId,
  cancelled: !!d.cancelled,
  topUp,
});
let cancellations: { known: Record<string, number>; heard: boolean } | undefined;
function marked(data: DeparturesResponse): DeparturesResponse {
  const rows = [...(data.departures ?? []), ...(data.topUps ?? []).flatMap((t) => t.departures)].map((d) => rowOf(d));
  const answer = rulesNow()?.<{ state: typeof cancellations; marked: number[] }>('board', {
    mark: { rows, state: cancellations, live: !!data.realtime, now: nowMs() / 1000 },
  });
  if (!answer) return data;
  cancellations = answer.state;
  if (!answer.marked.length) return data;
  const ids = new Set(answer.marked);
  let index = 0;
  const mark = (d: Departure) => (ids.has(index++) ? { ...d, cancelled: true } : d);
  return {
    ...data,
    departures: data.departures.map(mark),
    topUps: (data.topUps ?? []).map((t) => ({ ...t, departures: t.departures.map(mark) })),
  };
}
function toBoard(st: KanteBoardStop, data: DeparturesResponse, edge?: number | null): BoardDeparture[] {
  const where = edgesOfQuays(st, data.quays || []),
    labels = new Map((data.quays || []).map((q) => [q.id, q.precision === QuayPrecision.STATION ? '' : q.label])),
    deps = [...(data.departures ?? [])],
    rows = deps.map((d) => rowOf(d)),
    selected = edge == null ? undefined : [...where].filter(([, points]) => points.includes(edge)).map(([id]) => id);
  if (selected) {
    for (const t of data.topUps ?? [])
      for (const d of t.departures) {
        rows.push(rowOf(d, t.quayId));
        deps.push(d);
      }
  }
  const order = rulesNow()?.<number[]>('board', { order: { rows, selected, now: nowMs() / 1000 } });
  return (order ?? []).map((i) => {
    const d = deps[i];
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
interface Page {
  rows: { index: number; repeat: number; show: boolean; changed: boolean }[];
  others: boolean;
  more: boolean;
  active: number;
}
function page(board: BoardDeparture[], now: number, edge?: { key: string; points: number[] }, limit?: number) {
  const rows = board.map((d) => ({
    dep: d.dep,
    id: d.tripId ? rowOf(d).id : JSON.stringify([d.time, d.shown, d.headsign || d.towards]),
    label: d.label,
    planned: d.plannedLabel,
    edges: d.edges,
  }));
  return rulesNow()?.<Page>('board', { list: { rows, now: now / 1000, edge, limit } });
}
function recentSnapshot(uic: string | number, st: KanteBoardStop, edge?: number | null) {
  const id = KANTE?.stationIdOf(uic);
  if (!id) return null;
  const fresh = <T extends { at: number }>(k: T | undefined) =>
    k && turn(false, Date.now() - k.at)?.recent ? k : null;
  const own = fresh(recentBoards.get(boardKey(id, edge))),
    stop = own ? null : fresh(recentStops.get(id));
  const board = own ? own.board : stop ? toBoard(st, stop.data) : null;
  if (!board) return null;
  const left = page(board, nowMs())?.rows.map(({ index }) => board[index]);
  return left?.length ? { rows: left, at: nowMs() - (Date.now() - (own ?? stop)!.at) } : null;
}
function recent(uic: string | number, st: KanteBoardStop, edge?: number | null) {
  return recentSnapshot(uic, st, edge)?.rows ?? null;
}
/** The engine has no such station (any other refusal, a time it does not cover say, is not about the stop). */
const noStation = (e: unknown) =>
  KANTE.failure(e) === 'refused' &&
  ((e as KanteError).code === CODE.NotFound || /unknown station/.test((e as KanteError).message));
async function load(
  uic: string | number,
  st: KanteBoardStop,
  edge?: number | null,
  nearby = false,
  signal?: AbortSignal,
) {
  if (!KANTE) throw Object.assign(new Error('engine.js not loaded'), { reason: 'off' });
  await loadRules();
  const id = KANTE.stationIdOf(uic),
    client = nearby ? KANTE.cached : KANTE;
  if (!id || (!nearby && stationOf.get(id) === null)) return [];
  signal?.throwIfAborted();
  const settings = turn()!;
  const known = !nearby && stationOf.get(id);
  let data: DeparturesResponse | null = null;
  for (const station of known ? [known] : stationCandidates(id)) {
    try {
      data = await client.departures(
        {
          at: { case: 'station', value: station },
          limit: settings.limit,
          ...(edge != null && { topUp: settings.few }),
        },
        signal,
      );
      signal?.throwIfAborted();
      if (!nearby) stationOf.set(id, station);
      break;
    } catch (e) {
      signal?.throwIfAborted();
      if (!noStation(e)) throw e;
    }
  }
  if (!data) {
    if (!nearby) stationOf.set(id, null);
    return [];
  }
  data = marked(data);
  putCapped(recentStops, id, { at: Date.now(), data });
  const board = toBoard(st, data, edge);
  putCapped(recentBoards, boardKey(id, edge), { at: Date.now(), board });
  return board;
}
const stationId = (uic: string | number): string | null =>
  ((id) => (id ? (stationOf.has(id) ? stationOf.get(id)! : id) : null))(KANTE?.stationIdOf(uic));
const nearby = (uic: string | number, st: KanteBoardStop, signal?: AbortSignal) => load(uic, st, null, true, signal);
export const KANTE_BOARD = { load, nearby, recent, recentSnapshot, toBoard, edgesOfQuays, stationId, page, turn };
interface Service {
  time: number;
  headsign: string;
  towards?: string;
  cancelled: boolean;
  shown: { category: string; number: string };
}
export function nearbyServices<T extends Service>(board: T[], now: number) {
  const rows = board.map((d) => ({
    dep: d.time / 1000,
    category: d.shown.category ?? '',
    number: d.shown.number ?? '',
    headsign: d.headsign || '',
    towards: d.towards || '',
    cancelled: !!d.cancelled,
  }));
  const services = rulesNow()?.<{ index: number; key: unknown[] }[]>('board', { services: { rows, now: now / 1000 } });
  return new Map((services ?? []).map(({ index, key }) => [JSON.stringify(key), board[index]]));
}
