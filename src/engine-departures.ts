// Departure boards from the Kante engine (engine.ts), for the two places that show them: the card of a tapped
// platform / stop edge (index.html) and Scan (stopvision.ts).
//
// The engine knows the boarding point ("quay") of every departure, so the edge does not have to be guessed from
// a platform name and the direction of travel. KANTE_BOARD.load() answers with the engine's departures, each with
// `edges`: the edges of the stop (platforms.js, by index) it leaves from, [] when the engine does not place its
// boarding point on one. It throws when the engine is off or cannot be reached, so the card can say so.
import { platformKey } from './util.ts';
import { distM } from './geo.ts';
import { KANTE } from './engine.ts';
import type { ShownLine } from './engine-journey.ts';
import { nowMs, nowS } from './now.ts';
import { Mode, QuayPrecision, ll, type Departure, type DeparturesResponse, type Quay, type SituationRef } from './kante-api.ts';

// ---------------------------------------------------------------- KANTE_BOARD (src/engine-departures.ts): departure boards

/** What a board needs of a stop: an entry of PLATFORMS (src/app/platforms.ts). `key`: the edge's comparable name. */
interface KanteBoardStop { name: string; edges: { key: string; ll: LngLat }[] }
/** One departure of a stop's board: the engine's, with what the two lists that show it need. */
export interface BoardDeparture extends Departure {
  /** Its line as the badges read it: "S7" → category S, number 7; a train without a line number by its train number. */
  shown: ShownLine;
  /** When it is expected to leave, ms (its `dep`). */
  time: number;
  /** Whole minutes late, rounded down so that the planned time plus the delay is the time shown; 0 without live data. */
  late: number;
  /** The edges of the stop it leaves from (indices into the stop's edges); [] when the engine does not place its boarding point on one. */
  edges: number[];
  /** The name of the boarding point it leaves from ("12", "A"): today's, when it has changed (its `plannedLabel` then
   *  the one planned); '' when the engine names none. */
  label: string;
}

const LIMIT = 200;      // one board for the whole stop: ~80 min at Bern Bahnhof, a day at a street stop
const FEW = 6;          // an edge with fewer departures than this on the board is asked for by itself
const ONE_DOT_M = 9;    // tools/build_platforms.py draws one dot for same-named edges within 8 m (+ rounding)
const APART_M = 25;     // edges of the same name count as separate places when every quay lies this close to one

const llOf = (q: Quay): LngLat => ll(q.pos);
const nearest = <T>(list: T[], dist: (x: T) => number) => list.reduce((a, b) => (dist(b) < dist(a) ? b : a));

// Which edges of the stop is each quay? → Map: quay id → [index…] ([] = a boarding point the map has no dot for,
// or one the engine only knows as the stop)
/** Which edges of the stop each boarding point is, by its id ([] = none of them, or the engine only knows the stop). */
function edgesOfQuays(st: KanteBoardStop, quays: Quay[]) {
  const out = new Map<string, number[]>();
  const edges = st.edges.map((e, i) => ({ i, key: e.key, ll: e.ll }));
  const exact = (q: Quay) => q.precision === QuayPrecision.EDGE; // the quay has a position of its own
  const named = new Map<string, Quay[]>(); // edge name → the quays that carry it
  const loose: Quay[] = [];        // quays without a name, or with one the map does not have
  for (const q of quays) {
    // the timetable only names the stop: which edge is not known
    if (q.precision === QuayPrecision.STATION) { out.set(q.id, []); continue; }
    const key = platformKey(q.label);
    if (key && edges.some((e) => e.key === key)) {
      if (!named.has(key)) named.set(key, []);
      named.get(key)!.push(q);
    } else loose.push(q);
  }
  // Those are matched by position, with the unnamed edges. Both data sets come from the same registry, so a quay
  // sits on its edge (measured: < 1 m), or within the few metres in which platforms.js draws one dot for
  // several entries. A quay that is nowhere near is a boarding point the map has no dot for.
  for (const q of loose) {
    const pool = exact(q) ? edges.filter((e) => !e.key).map((e) => ({ e, d: distM(e.ll, llOf(q)) })).sort((a, b) => a.d - b.d) : [];
    const on = pool.filter((p) => p.d <= ONE_DOT_M && p.d <= pool[0].d + 1.5); // edges entered on one spot share it
    out.set(q.id, on.map((p) => p.e.i));
  }
  for (const [key, qs] of named) {
    const same = edges.filter((e) => e.key === key);
    const home = (q: Quay) => nearest(same, (e) => distM(e.ll, llOf(q)));
    // Several edges of one name are either separate places (a bay "A" per direction: each quay sits on its own
    // edge) or dots along one platform (Bern track 2 and its sectors: the quays are spread out), which share
    // everything. An edge without a quay of its own is taken with its nearest namesake that has one.
    const apart = same.length > 1 && qs.every((q) => exact(q) && distM(home(q).ll, llOf(q)) <= APART_M);
    const served = apart ? same.filter((e) => qs.some((q) => home(q) === e)) : same;
    for (const q of qs) {
      const mine = apart ? same.filter((e) => (served.includes(e) ? e : nearest(served, (s) => distM(s.ll, e.ll))) === home(q)) : same;
      out.set(q.id, mine.map((e) => e.i));
    }
  }
  return out;
}

// The engine's answer → its departures, soonest first, each with its line as the badges read it and its edges
/** The engine's answer as a board. A cancelled departure is on it (`cancelled`): the stop's card says so, rather than
 *  leave out the train you were waiting for; Scan leaves it out (stopvision.ts). */
function toBoard(st: KanteBoardStop, data: DeparturesResponse): BoardDeparture[] {
  const where = edgesOfQuays(st, data.quays || []);
  const labels = new Map((data.quays || []).map((q) => [q.id, q.label]));
  const real = (d: Departure) => d.dep;
  return (data.departures || [])
    .sort((a, b) => real(a) - real(b))
    .map((d) => {
      const line = d.line || {} as Partial<NonNullable<Departure['line']>>;
      const cat = line.category || '', name = line.name || '';
      // "S7" → S + 7 and "IC1" → IC + 1; a train without a line number goes by its train number ("IC 1345").
      // Bus and tram lines keep their name ("101", "M80").
      const road = line.mode === Mode.BUS || line.mode === Mode.TRAM;
      const rest = !road && cat && name.toUpperCase().startsWith(cat.toUpperCase()) ? name.slice(cat.length).trim() : name;
      const shown = { category: cat, number: rest || (road ? '' : d.number) || '', name: d.number || '', operator: line.operator || '', to: d.headsign || '' };
      // whole minutes late, rounded down so that planned time + delay is the time shown
      const late = d.live && d.aimedDep != null ? Math.max(0, Math.floor((d.dep - d.aimedDep) / 60)) : 0;
      return { ...d, shown, time: real(d) * 1000, late, edges: where.get(d.quayId) || [], label: labels.get(d.quayId) || '' };
    });
}

// The engine's id of a stop, once known: a stop that is no part of a larger station goes without "Parent" there,
// and some stops it does not have under their own number at all (null). Asked once, because the browser logs
// every "unknown station" answer as an error.
const stationOf = new Map<string, string | null>();

// More departures of one edge than the stop's board holds (a bay served twice an hour at a busy station, or
// only at night): the next ones of its own quays, within a day, added to `data`. An engine with the feature
// "departures-top-up" gave them in the board's answer (`topUps`: each quay with fewer than FEW departures on it, as
// asked by itself); a quay it did not is asked by itself.
async function addOwn(K: typeof KANTE, st: KanteBoardStop, data: DeparturesResponse, edge: number) {
  const own: string[] = [];
  for (const [id, on] of edgesOfQuays(st, data.quays || [])) if (on.includes(edge)) own.push(id);
  const have = new Set(data.departures.map((d) => d.tripId + '|' + d.serviceDate + '|' + d.seq));
  const until = nowS() + 86400;
  const given = new Map((data.topUps || []).map((t) => [t.quayId, t]));
  const more = await Promise.all(own.slice(0, 4).map((quay) => given.get(quay) ?? K.departures({ at: { case: 'quay', value: quay }, limit: FEW }).catch(() => null)));
  for (const m of more) {
    for (const d of (m && m.departures) || []) {
      // asked by planned quay: one that now leaves from elsewhere is not ours
      if (!own.includes(d.quayId) || d.dep > until || have.has(d.tripId + '|' + d.serviceDate + '|' + d.seq)) continue;
      have.add(d.tripId + '|' + d.serviceDate + '|' + d.seq);
      data.departures.push(d);
    }
  }
}

// The boards loaded in the last minute, shown at once when the same stop is tapped again (or another edge of it)
// while it is asked afresh: by the engine's id of the stop, its answer as the engine gave it; and by the stop and
// edge, the board as load() made it (with the edge's own departures added).
const RECENT_MS = 60000;
const recentStops = new Map<string, { at: number; data: DeparturesResponse }>();
const recentBoards = new Map<string, { at: number; board: BoardDeparture[] }>();
const boardKey = (id: string, edge?: number | null) => `${id}|${edge ?? ''}`;
/** The board of a stop (or edge) as loaded in the last minute, else null: to show while load() asks afresh. */
function recent(uic: string | number, st: KanteBoardStop, edge?: number | null): BoardDeparture[] | null {
  const id = KANTE ? KANTE.stationIdOf(uic) : null;
  if (!id) return null;
  const fresh = <T extends { at: number }>(k: T | undefined) => (k && Date.now() - k.at < RECENT_MS ? k : null);
  const own = fresh(recentBoards.get(boardKey(id, edge)));
  const stop = own ? null : fresh(recentStops.get(id));
  const board = own ? own.board : stop ? toBoard(st, stop.data) : null;
  // (not the departures gone meanwhile; none left: "Loading…" rather than an empty board)
  const left = board?.filter((d) => d.time >= nowMs());
  return left?.length ? left : null;
}

/** When the board recent() gives was asked (ms), else null: for a caller that shows its age and asks again by it. */
function recentAt(uic: string | number, edge?: number | null): number | null {
  const id = KANTE ? KANTE.stationIdOf(uic) : null;
  if (!id) return null;
  const at = (recentBoards.get(boardKey(id, edge)) ?? recentStops.get(id))?.at;
  return at !== undefined && Date.now() - at < RECENT_MS ? at : null;
}

/** The next departures of a stop, soonest first ([] when the engine has none for it). uic: the stop's UIC number;
 *  st: its entry in PLATFORMS; edge: the edge the board is for (index; left out: the stop as a whole), which gets
 *  more departures of its own when the stop's board has few. Throws a KanteError when the engine is off or down. */
async function load(uic: string | number, st: KanteBoardStop, edge?: number | null) {
  const K = KANTE;
  if (!K) throw Object.assign(new Error('engine.js not loaded'), { reason: 'off' });
  const id = K.stationIdOf(uic);
  if (!id || stationOf.get(id) === null) return [];
  let data: DeparturesResponse | null = null;
  // an edge's board: its quays' own departures in the same answer, where the engine can (addOwn())
  const topUp = edge != null && K.has('departures-top-up') ? { topUp: FEW } : {};
  for (const station of stationOf.has(id) ? [stationOf.get(id)!] : [id, id.replace('Parent', '')]) {
    try {
      data = await K.departures({ at: { case: 'station', value: station }, limit: LIMIT, ...topUp });
      stationOf.set(id, station);
      break;
    } catch (e) {
      if (K.failure(e) !== 'refused') throw e; // INVALID_ARGUMENT: no station of that id
    }
  }
  if (!data) { stationOf.set(id, null); return []; }
  if (recentStops.size >= 50) recentStops.delete(recentStops.keys().next().value!);
  recentStops.set(id, { at: Date.now(), data: { ...data, departures: [...data.departures] } }); // (before addOwn() adds to it)
  // (cancelled ones do not count: they are listed, but nobody leaves by them; the engine counts so too)
  if (edge != null && toBoard(st, data).filter((d) => !d.cancelled && d.edges.includes(edge)).length < FEW) await addOwn(K, st, data, edge);
  const board = toBoard(st, data);
  if (recentBoards.size >= 50) recentBoards.delete(recentBoards.keys().next().value!);
  recentBoards.set(boardKey(id, edge), { at: Date.now(), board });
  return board;
}

/** The engine's id of a stop as its board was last asked for (with "Parent" or without: load()), for the Android
 *  app's departures widget, which asks the engine itself; null for a stop the engine has no id for. */
function stationId(uic: string | number): string | null {
  const id = KANTE ? KANTE.stationIdOf(uic) : null;
  if (!id) return null;
  const known = stationOf.get(id);
  return known === undefined ? id : known;
}

/** The operators' alerts on a stop's board as last loaded (docs/disruptions.md), and the engine's id of the stop
 *  they were asked for (to ask their whole text by: Situations); none for a board not loaded in the last minute, or
 *  from an engine without them. */
function alerts(uic: string | number): { station: string; refs: SituationRef[] } | null {
  const id = KANTE ? KANTE.stationIdOf(uic) : null;
  const got = id ? recentStops.get(id) : null;
  if (!id || !got || Date.now() - got.at >= RECENT_MS || !got.data.situations?.length) return null;
  return { station: stationOf.get(id) || id, refs: got.data.situations };
}

export const KANTE_BOARD = { load, recent, recentAt, toBoard, edgesOfQuays, stationId, alerts };
