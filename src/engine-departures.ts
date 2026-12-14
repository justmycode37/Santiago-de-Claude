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
import { engineIdsOf } from './station-id.ts';
import type { ShownLine } from './engine-journey.ts';
import { nowMs, nowS } from './now.ts';
import { Mode, QuayPrecision, engineLineColor, ll, type Departure, type DeparturesResponse, type Quay } from './kante-api.ts';
import { QuayNoun } from './gen/kante/v1/engine_api.js';
import { modeOf } from './platform-tile.ts';
import { lineParts } from './shown-line.ts';
import type { PlatformStationMode } from './platform-source.ts';

// ---------------------------------------------------------------- KANTE_BOARD (src/engine-departures.ts): departure boards

/** What a board needs of a stop: an entry of PLATFORMS (src/app/platforms.ts), or a station of the engine's platform
 *  tiles. `key`: the edge's comparable name; `id`: the engine's id of the boarding point, where the edge has one (a
 *  tile's: src/platform-source.ts SourceEdge). */
interface KanteBoardStop { name: string; edges: { key: string; ll: LngLat; id?: string; ref?: string; ids?: string[] }[] }
/** A stop as the engine's own answer describes it, for one the app has no platforms of (a station outside Switzerland
 *  on an engine without platform tiles; a stop opened by its id alone): its name, how it is served, where it is. It has
 *  no edges: what the engine says of its boarding points is on each departure (its platform's name), and nothing is
 *  put on the map that the app was not given a place for. */
export interface EngineStop { name: string; mode: PlatformStationMode; ll: LngLat; edges: [] }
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
  /** What that boarding point is (its `Quay.noun`: src/platform-word.ts); UNSPECIFIED when the engine does not say. */
  noun: QuayNoun;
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
  const edges = st.edges.map((e, i) => ({ i, key: e.key, ll: e.ll, id: e.id }));
  // The edges of a station of the engine's tiles are its own boarding points (they carry its ids): a quay is the
  // edge that stands for it (a track's sector part: the track's one dot), else the edge named exactly as it is. The
  // timetable's names are compared as they are: "41/42" has the key of a "41" (docs/dach/tiles.md).
  const own = st.edges.some((e) => e.id) ? st.edges.map((e, i) => ({ i, ref: (e.ref || '').trim(), ids: e.ids || (e.id ? [e.id] : []) })) : null;
  const exact = (q: Quay) => q.precision === QuayPrecision.EDGE; // the quay has a position of its own
  const named = new Map<string, Quay[]>(); // edge name → the quays that carry it
  const loose: Quay[] = [];        // quays without a name, or with one the map does not have
  for (const q of quays) {
    // the timetable only names the stop: which edge is not known
    if (q.precision === QuayPrecision.STATION) { out.set(q.id, []); continue; }
    if (own) {
      const label = (q.label || '').trim();
      let mine = own.filter((e) => e.ids.includes(q.id));
      if (!mine.length && label) mine = own.filter((e) => e.ref === label);
      if (mine.length) { out.set(q.id, mine.map((e) => e.i)); continue; }
    }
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
    // (an edge that is this very boarding point, by the engine's id: a tile's)
    const mine = edges.filter((e) => e.id && e.id === q.id);
    if (mine.length) { out.set(q.id, mine.map((e) => e.i)); continue; }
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
  const quays = new Map((data.quays || []).map((q) => [q.id, q]));
  const real = (d: Departure) => d.dep;
  return (data.departures || [])
    .sort((a, b) => real(a) - real(b))
    .map((d) => {
      const line = d.line || {} as Partial<NonNullable<Departure['line']>>;
      // "S7" → S + 7 and "IC1" → IC + 1 (src/shown-line.ts); a train without a line number goes by its train number
      // ("IC 1345"). Bus and tram lines keep their name ("101", "M80").
      const road = line.mode === Mode.BUS || line.mode === Mode.TRAM;
      const { category, number, label } = lineParts(line);
      const shown = { category, number: number || (road ? '' : d.number) || '', ...(label ? { label } : {}), name: d.number || '', operator: line.operator || '', to: d.headsign || '', ...engineLineColor(d.line) };
      // whole minutes late, rounded down so that planned time + delay is the time shown
      const late = d.live && d.aimedDep != null ? Math.max(0, Math.floor((d.dep - d.aimedDep) / 60)) : 0;
      return { ...d, shown, time: real(d) * 1000, late, edges: where.get(d.quayId) || [], label: quays.get(d.quayId)?.label || '', noun: quays.get(d.quayId)?.noun ?? QuayNoun.UNSPECIFIED };
    });
}

// The engine's id of a stop, once known: a Swiss stop that is no part of a larger station goes without "Parent"
// there, and some stops it does not have under their own number at all (null). Asked once, because the browser logs
// every "unknown station" answer as an error. By the first of the ids the stop may have (src/station-id.ts
// engineIdsOf(): a Swiss number's two; of any other station, the engine's own id, which is the one).
const stationOf = new Map<string, string | null>();
/** A stop's key (its UIC number, or the engine's id of a station that has none) as the ids to ask the engine by. */
const idsOf = (key: string | number) => engineIdsOf(key);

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
// (a board's edges are places in its stop's list: kept for that very stop, `st`. The same stop from the file and from a
// tile lists its edges differently.)
const recentBoards = new Map<string, { at: number; board: BoardDeparture[]; st: KanteBoardStop }>();
/** A stop's answer asked for to learn what the stop is (station()): the board that opens next takes it, once, in
 *  place of asking again. */
const primed = new Map<string, { at: number; data: DeparturesResponse }>();
const PRIMED_MS = 5000;
const boardKey = (id: string, edge?: number | null) => `${id}|${edge ?? ''}`;
/** The board of a stop (or edge) as loaded in the last minute, else null: to show while load() asks afresh. */
function recent(uic: string | number, st: KanteBoardStop, edge?: number | null): BoardDeparture[] | null {
  const id = KANTE ? idsOf(uic)[0] : null;
  if (!id) return null;
  const fresh = <T extends { at: number }>(k: T | undefined) => (k && Date.now() - k.at < RECENT_MS ? k : null);
  const kept = fresh(recentBoards.get(boardKey(id, edge)));
  const own = kept && kept.st === st ? kept : null;
  const stop = own ? null : fresh(recentStops.get(id));
  const board = own ? own.board : stop ? toBoard(st, stop.data) : null;
  // (not the departures gone meanwhile; none left: "Loading…" rather than an empty board)
  const left = board?.filter((d) => d.time >= nowMs());
  return left?.length ? left : null;
}

/** The next departures of a stop, soonest first ([] when the engine has none for it). uic: the stop's key (its UIC
 *  number; the engine's id of a station outside Switzerland: src/station-id.ts stopKeyOf());
 *  st: its entry in PLATFORMS; edge: the edge the board is for (index; left out: the stop as a whole), which gets
 *  more departures of its own when the stop's board has few. Throws a KanteError when the engine is off or down. */
async function load(uic: string | number, st: KanteBoardStop, edge?: number | null) {
  const K = KANTE;
  if (!K) throw Object.assign(new Error('engine.js not loaded'), { reason: 'off' });
  const ids = idsOf(uic), id = ids[0];
  if (!id || stationOf.get(id) === null) return [];
  // an edge's board: its quays' own departures in the same answer, where the engine can (addOwn())
  const topUp = edge != null && K.has('departures-top-up') ? { topUp: FEW } : {};
  // (the stop's answer of a moment ago, asked for to learn what the stop is: station())
  const had = edge == null ? primed.get(id) : undefined;
  primed.delete(id);
  const data = had && Date.now() - had.at < PRIMED_MS ? had.data : await ask(K, ids, topUp);
  if (!data) return [];
  if (recentStops.size >= 50) recentStops.delete(recentStops.keys().next().value!);
  recentStops.set(id, { at: Date.now(), data: { ...data, departures: [...data.departures] } }); // (before addOwn() adds to it)
  // (cancelled ones do not count: they are listed, but nobody leaves by them; the engine counts so too)
  if (edge != null && toBoard(st, data).filter((d) => !d.cancelled && d.edges.includes(edge)).length < FEW) await addOwn(K, st, data, edge);
  const board = toBoard(st, data);
  if (recentBoards.size >= 50) recentBoards.delete(recentBoards.keys().next().value!);
  recentBoards.set(boardKey(id, edge), { at: Date.now(), board, st });
  return board;
}
/** The engine's answer for a stop, by the first of its ids the engine knows (remembered: stationOf); null when it
 *  knows none of them. */
async function ask(K: NonNullable<typeof KANTE>, ids: string[], extra: { topUp?: number }): Promise<DeparturesResponse | null> {
  const id = ids[0];
  for (const station of stationOf.has(id) ? [stationOf.get(id)!] : ids) {
    try {
      const data = await K.departures({ at: { case: 'station', value: station }, limit: LIMIT, ...extra });
      stationOf.set(id, station);
      return data;
    } catch (e) {
      if (K.failure(e) !== 'refused') throw e; // INVALID_ARGUMENT: no station of that id
    }
  }
  stationOf.set(id, null);
  return null;
}

/** A stop the app has no platforms of, as the engine's answer for it describes it (its boarding points say the
 *  station's name, what stops there and where it is); null for one the engine does not have. The answer is the
 *  stop's board too: load() takes it when the board opens next. Throws a KanteError when the engine is off or down. */
async function station(key: string | number): Promise<EngineStop | null> {
  const K = KANTE;
  if (!K) throw Object.assign(new Error('engine.js not loaded'), { reason: 'off' });
  const ids = idsOf(key), id = ids[0];
  if (!id || stationOf.get(id) === null) return null;
  const data = await ask(K, ids, {});
  const quays = data?.quays || [], said = data?.station;
  if (!data || (!quays.length && !said?.pos)) return null;
  if (primed.size >= 20) primed.delete(primed.keys().next().value!);
  primed.set(id, { at: Date.now(), data });
  // where it is: as the answer says of the station; else its own stop's place; else the middle of its boarding points
  const own = quays.find((q) => q.precision === QuayPrecision.STATION && q.pos) ?? null;
  const placed = quays.filter((q) => q.pos);
  if (!said?.pos && !own && !placed.length) return null;
  const at: LngLat = said?.pos ? ll(said.pos) : own ? llOf(own) : placed.map(llOf).reduce<LngLat>((s, p) => [s[0] + p[0] / placed.length, s[1] + p[1] / placed.length], [0, 0]);
  return { name: said?.name || quays.find((q) => q.stationName)?.stationName || '', mode: modeOf(said?.modes.length ? said.modes : quays.flatMap((q) => q.modes)), ll: at, edges: [] };
}

/** The engine's id of a stop as its board was last asked for (with "Parent" or without: load()), for the Android
 *  app's departures widget, which asks the engine itself; null for a stop the engine has no id for. */
function stationId(uic: string | number): string | null {
  const id = KANTE ? idsOf(uic)[0] : null;
  if (!id) return null;
  const known = stationOf.get(id);
  return known === undefined ? id : known;
}

export const KANTE_BOARD = { load, recent, toBoard, edgesOfQuays, stationId, station };
