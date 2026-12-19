// ---------- Accurate route shapes ----------
// Walks are the Kante engine's (its path comes with every walk of a journey, and from PlanWalk). A walk the engine
// has no path for at all is asked of OSRM's foot profile only while the engine has no maps of the countries around
// (GetMeta "walks-abroad" not listed: an engine from before them, or one whose border maps could not be fetched), as
// before the engine routed walks (footWalk()): its line and directions, never a time (the engine's stays). With
// "walks-abroad" it stays the straight line with the engine's time. Rides are drawn along the way the engine sends
// with each of them (its shapes, kante/engine/crates/shapes); a ride it sends without one is drawn through its stops.
import { dropPadding, map } from './map.ts';
import { refreshOverlays } from './overlays.ts';
import { userLngLat } from './location.ts';
import { destMarker, startMarker } from './search.ts';
import { clearPlacePins, render } from './search-pins.ts';
import { blurSearch, setField, setFollowing, setPlanOpen, setVia } from './trip-ends.ts';
import { armPin, pinMenu } from './pins.ts';
import { jBody, jFoot, jHead, setRoute } from './journey-map.ts';
import { applyLiveTimes, buildSteps, changeRoomS, type JourneyChangeStep, type JourneyStep, type JourneyWalkStep } from './journey-steps.ts';
import { nowMarker, placeUserDot, vehMarker } from './tracking.ts';
import { fmtDist } from '../util.ts';
import { distKm, lengthKm } from '../geo.ts';
import { platformOf, vehUpdate } from './live-vehicles.ts';
import { queueSheet, refreshList } from './sheet-content.ts';
import { cancelSheetDrag, sheetOverSearch } from './sheet.ts';
import { s3Plan, s3Prefs } from './station-walk.ts';
import { updateProgress } from './pill.ts';
import { closeTimeSheet, updateWhenChip } from './time-picker.ts';
import { journey, searchState, sheet, tracking } from './state.ts';
import { stationRouter, Station3D, type Station3DEndpoint } from '../station3d.ts';
import { KANTE, type KanteFloorChange, type KanteWalkDir } from '../engine.ts';
import { SLOTS } from '../extensions/slots.ts';
import { KanteJourney, type Journey } from '../engine-journey.ts';
import { coord } from '../kante-api.ts';
import { rerouteAsk, rerouteTimes } from './walk-reroute.ts';
import { planClosed } from './journey-nav.ts';
import type { Station3DTrain } from '../train-formation.ts';
import type { WalkFacts } from './journey-notes.ts';
import { cancelReminders } from './trip-reminders.ts';

// ---------------------------------------------------------------- walks

/** A routed walk (routeWalk(), stationWalk(), and the engine's): its line, its metres (null when no router found a
 *  way and it is the straight line), and its directions written out in `dirs` (a station model's, the engine's). */
export interface RoutedWalk {
  levels?: (number | null)[];
  coords: LngLat[];
  steps: null;
  dist: number | null;
  dirs?: KanteWalkDir[];
  /** Routed on a walking network (the engine's): the blue dot may sit on it. */
  net?: boolean;
  /** A straight line, not a route (no router found a way). */
  approx?: boolean;
  /** The engine answered, but has no path for any of it (`approximate`): OSRM's foot profile is asked (footWalk(), unless the engine has "walks-abroad"). */
  noPath?: boolean;
  /** Coordinate indices: the guessed straight bits from the start (0…approxTo) and to the end (approxFrom…). */
  approxTo?: number | null;
  approxFrom?: number | null;
  /** Stretches under arcades, through passages and underpasses, indoors. */
  covered?: { kind: string; from?: number; to?: number; coords: LngLat[] }[];
  /** The door the walk ends at. */
  door?: { ll: LngLat; type: string; addr: string } | null;
  floors?: KanteFloorChange[];
  /** Its time, seconds: the engine's (or a station model's). */
  walkS?: number;
  /** Metres climbed on it (the engine's, from the terrain model). */
  climb?: number;
  /** What is on it: steps, escalators, lifts, whether it is step-free (the engine's walk; journey-notes.ts). */
  facts?: WalkFacts;
}
/** What an end of a walk is: your position (GPS), a boarding point (on its floor, by its number and the engine's
 *  `quay` id), a point taken as it is (where a station model's own paths begin), or a place (the walk ends at its door). */
export interface WalkEnd {
  gps?: boolean;
  platform?: boolean;
  level?: number | null;
  ref?: string | null;
  quay?: string;
  exact?: boolean;
}
/** What a routed walk through a station puts on its step (stationWalk()); `floors` null: routed along the streets. */
interface StationWalkParts { lines: LngLat[][]; walks: RoutedWalk[]; floors: KanteFloorChange[] | null; /** Routed along the streets: the model had no route. */ street?: boolean }
/** A walk's place in a station with a 3D model (s3Plan() in station-walk.ts): the model and the two ends. */
/** A walk inside a modelled station; `train`: the train it leads to, when it ends at a platform to board one. */
export interface StationWalkPlan {
  key: string; from: Station3DEndpoint; to: Station3DEndpoint;
  /** The vehicle the walk leads to (board) and the one it starts from (alight), when they are trains, trams or buses. */
  board?: Station3DTrain | null; alight?: Station3DTrain | null;
}

const routeCache = new Map<string, Promise<unknown>>();
// An answer is kept for the visit; a failure (no network, a 429 or 5xx, no answer in 8 s) is not, so the walk is asked
// again the next time instead of staying unrouted
function getJSON<T>(url: string) {
  if (!routeCache.has(url)) {
    // (walks asked again from where you are add one each: the oldest goes, so a long walk does not pile them up)
    if (routeCache.size >= 100) routeCache.delete(routeCache.keys().next().value!);
    const p = fetch(url, { signal: AbortSignal.timeout(8000) }).then((r) => (r.ok ? r.json() : null)).catch(() => null);
    routeCache.set(url, p);
    p.then((d) => { if (d == null && routeCache.get(url) === p) routeCache.delete(url); });
  }
  return routeCache.get(url) as Promise<T | null>;
}
const plausible = (route: LngLat[] | false | null | undefined, straight: LngLat[]) => route && route.length > 1 && lengthKm(route) <= Math.max(lengthKm(straight) * 2.5, lengthKm(straight) + 0.4);
const ll = (c: LngLat) => `${c[0].toFixed(6)},${c[1].toFixed(6)}`;

// What the router answers, as far as it is read: OSRM (routing.openstreetmap.de; its foot profile with its
// turn-by-turn steps)
interface OsrmStep { distance?: number; name?: string; maneuver?: { type?: string; modifier?: string }; geometry?: { coordinates: LngLat[] } }
interface OsrmRoute { geometry: { coordinates: LngLat[] }; distance: number; legs?: { steps?: OsrmStep[] }[] }
interface OsrmAnswer { code: string; routes: OsrmRoute[] }
// A walk between two points, by the Kante engine (PlanWalk): its path, metres, written directions, floor changes, the
// door it ends at, its stretches under a roof and its guessed ends. ends: [from, to], what each end is (WalkEnd): a
// boarding point (by the engine's id), a point taken as it is, or a place (the walk then ends at its door). No path:
// the straight line with the engine's time for it; no answer (the engine is off or down): the straight line.
// limitS (a change): the seconds there are for it, so that the way the traveller prefers (round a hill) is taken only
// when it fits, the quickest otherwise.
// time: when it sets out (Unix seconds; ways closed then are avoided), else every way is open.
export async function routeWalk(a: LngLat, b: LngLat, ends?: [WalkEnd, WalkEnd], limitS?: number | null, time?: number): Promise<RoutedWalk> {
  const [from, to] = ends || [{}, {}];
  const place = (p: LngLat, e: WalkEnd) => ({ pos: coord(p), ...(e.quay ? { quay: e.quay } : {}), ...(e.exact ? { exact: true } : {}) });
  try {
    const r = KanteJourney.routed(await KANTE.walk({ from: place(a, from), to: place(b, to), options: KanteJourney.options(), ...(limitS != null ? { limitS } : {}), ...(time != null ? { time } : {}) }));
    if (r) return (r.noPath && (await footWalk(a, b, r))) || r;
  } catch (e) { /* the straight line */ }
  return { coords: [a, b], steps: null, dist: null, approx: true };
}

// The one walk router besides the engine: OSRM's foot profile (routing.openstreetmap.de), asked as the site asked it
// before the engine routed walks, only for a walk the engine has no path for at all (outside its map: abroad, past
// the border). Its line, metres and street-by-street directions; the time stays the engine's (`timed`: the engine's
// straight line for this walk), as main kept the engine's times for every walk OSRM drew. null: no way found.
const TURN: Record<string, string> = { left: 'Turn left', right: 'Turn right', 'slight left': 'Bear left', 'slight right': 'Bear right',
  'sharp left': 'Turn sharp left', 'sharp right': 'Turn sharp right', straight: 'Continue straight', uturn: 'Turn around' };
async function footWalk(a: LngLat, b: LngLat, timed: RoutedWalk): Promise<RoutedWalk | null> {
  if (KANTE.has('walks-abroad') || distKm(a, b) < 0.02) return null;
  const d = await getJSON<OsrmAnswer>(`https://routing.openstreetmap.de/routed-foot/route/v1/foot/${ll(a)};${ll(b)}?overview=full&geometries=geojson&steps=true`);
  const r = d && d.code === 'Ok' && d.routes[0];
  if (!r || !plausible(r.geometry.coordinates, [a, b])) return null;
  const dirs: KanteWalkDir[] = [];
  ((r.legs && r.legs[0] && r.legs[0].steps) || []).forEach((s) => {
    const m = s.maneuver || {}, dist = Math.round(s.distance || 0);
    if (m.type === 'arrive' || dist < 3) return;
    const along = s.name ? ` along ${s.name}` : '';
    const verb = !dirs.length ? 'Walk' : `${TURN[m.modifier!] || 'Continue'} and walk`;
    dirs.push({ kind: !dirs.length ? 'depart' : 'walk', text: `${verb} ${fmtDist(dist)}${along}`, coords: (s.geometry && s.geometry.coordinates) || [] });
  });
  const dist = Math.round(r.distance);
  return { coords: [a, ...r.geometry.coordinates, b], steps: null, dist, dirs, ...(timed.walkS != null ? { walkS: timed.walkS } : {}), ...(timed.facts ? { facts: timed.facts } : {}) };
}

// A walk that passes through a station with a 3D model: the model's route for the part inside it, the street
// router for what lies before and after. When the model has no route (or does not load): the street router alone
// (`street` set), or, for a walk as the plan came with the engine's path (`asPlanned`), nothing (null: keep that).
// The same walk asked for again (a row of the list, then the journey opened from it: rowSteps()) has the same answer,
// so that the row and the sheet time it alike: kept while every part of it was answered (else asked again).
const stationWalks = new Map<string, Promise<StationWalkParts | null>>();
/** The trip closed: its walks are not asked for again. */
export const forgetStationWalks = () => stationWalks.clear();
export function stationWalk(st: JourneyWalkStep | JourneyChangeStep, plan: StationWalkPlan, asPlanned?: boolean): Promise<StationWalkParts | null> {
  const key = JSON.stringify([plan.key, plan.from, plan.to, s3Prefs(st), st.type, st.type === 'walk' && !!st.final, walkGoal(st, [0, 0]),
    st.lines, st.ends, !!asPlanned, !!st.kanteWalk, st.type === 'change' ? changeRoomS(st) : null]);
  let p = stationWalks.get(key);
  if (!p) {
    if (stationWalks.size >= 60) stationWalks.delete(stationWalks.keys().next().value!);
    p = routeStationWalk(st, plan, asPlanned);
    stationWalks.set(key, p);
    p.then((r) => { if (r && !r.walks.every(answered)) stationWalks.delete(key); }, () => stationWalks.delete(key));
  }
  // (each its own lines and list of walks: a step's are replaced, never changed in place, but not shared either)
  return p.then((r) => r && { ...r, lines: r.lines.map((l) => l.slice()), walks: r.walks.slice() });
}
async function routeStationWalk(st: JourneyWalkStep | JourneyChangeStep, plan: StationWalkPlan, asPlanned?: boolean): Promise<StationWalkParts | null> {
  const lines = st.lines.map((l) => l.slice());
  const a = lines[0][0], last = lines[lines.length - 1], b = last[last.length - 1];
  const ends = st.ends || [];
  const street = async (): Promise<StationWalkParts> => {
    // a change of one stretch: within the time there is for it, as refineWalk() asks
    const limit = st.type === 'change' && lines.length === 1 ? changeRoomS(st) : null;
    const walks = await Promise.all(lines.map((l, k) => routeWalk(l[0], k === lines.length - 1 ? walkGoal(st, l[l.length - 1]) : l[l.length - 1], ends[k], limit)));
    const floors = walks.flatMap((w) => w.floors || []);
    return { lines: walks.map((w) => w.coords), walks, floors: floors.length ? floors : null, street: true };
  };
  let model = null, route = null;
  try {
    model = await Station3D.loadData(plan.key);
    // after the next frame (in a hidden tab, where no frame comes, after a turn): the journeys and the route as
    // planned are drawn first, with the engine's time for the walk, which the model's route then replaces (the model
    // has often been loaded, and made ready, while the engine planned: station-walk.ts warmStations())
    await new Promise((done) => (document.hidden ? setTimeout(done, 0) : requestAnimationFrame(() => setTimeout(done, 0))));
    route = model && stationRouter()!.route(model, plan.from, plan.to, s3Prefs(st));
  } catch (e) { route = null; }
  // no path in the model: the street router, or for a walk as planned that the engine has routed, the engine's own path
  if (!route || route.points.length < 2 || route.same) return asPlanned && st.kanteWalk ? null : street();
  const inside = route.points.map((p) => stationRouter()!.toLngLat(model!, p));
  const parts: LngLat[][] = [], walks: RoutedWalk[] = [];
  // the stretch between the walk's end and where the model's paths begin: left out under 2 m, except to the
  // destination (place), however near, so that the engine leads to the door it picks
  const join = async (p: LngLat, q: LngLat, end: [WalkEnd, WalkEnd], place?: boolean) => {
    if (!place && distKm(p, q) < 0.002) return;
    const w = await routeWalk(p, q, end);
    parts.push(w.coords);
    walks.push(w);
  };
  // only for free positions: a route from a platform starts wherever it is best to leave that platform
  if (!route.fromStop) await join(a, inside[0], [(ends[0] || [])[0] || {}, { exact: true }]);
  // the station's own written directions, in the shape walkDirections() lists them
  const dirs = route.steps.filter((s) => s.kind !== 'arrive').map((s, k) => {
    const change = s.kind !== 'walk' && s.toLevel !== s.level;
    const d: KanteWalkDir = { kind: change ? (s.toLevel < s.level ? 'stairs-down' : 'stairs-up') : k === 0 && !parts.length ? 'depart' : 'walk',
      text: s.text, coords: inside.slice(s.from, s.to + 1) };
    if (change) { d.connector = s.kind === 'elevator' ? 'lift' : s.kind; d.from = s.level; d.to = s.toLevel; }
    return d;
  });
  parts.push(inside);
  walks.push({ levels: route.points.map((p) => p[2]), coords: inside, steps: null, dist: route.length, dirs, walkS: route.seconds });
  // to the destination: to the place itself, so that the engine picks its door
  if (!route.toStop) await join(inside[inside.length - 1], walkGoal(st, b), [{ exact: true }, (ends[ends.length - 1] || [])[1] || {}], st.type === 'walk' && (!!st.final || st.via === 'to'));
  // the model's floor changes, and any on the street parts before and after it
  const floors = dirs.filter((d) => d.from != null).map<KanteFloorChange>((d) => ({ at: d.coords[0], from: d.from!, to: d.to!, connector: d.connector }))
    .concat(walks.flatMap((w) => w.floors || []));
  return { lines: parts, walks, floors };
}

// Walks only, again (after a live platform change): every walk whose line is no longer the one its last answer drew
export function refineWalks(id: number, onlyMoved?: boolean) {
  const task = walkTask(id);
  journey.steps.forEach((st) => {
    if (st.type !== 'walk' && st.type !== 'change') return;
    const sig = walkSig(st);
    if (onlyMoved) {
      // asked for these lines, ends and platforms, and the answer on its way (or in)
      if (st._askFor === st.lines && st._askSig === sig) return;
      // routed for them already (it was moved away and back before an answer came): what is drawn stays, and an
      // answer still on its way for the other ends is dropped, by a new revision
      if (st._netFor === st.lines && st._netSig === sig) { newWalkRev(st).done(); return; }
    }
    // no walk any more (both rides at the same point now): an answer still on its way must not bring it back
    if (!(st.lines || []).length) { newWalkRev(st); return; }
    const plan = st.walked ? null : s3Plan(st); // (rerouted from where you were: along the streets from there)
    if (plan) refineStationWalk(st, plan, task); else refineWalk(st, task);
  });
}
type WalkTask = <T>(promise: Promise<T>, apply: (res: T) => void) => void;
// An answer applied while its journey (id) is still the one asked for; the route drawn again then, once a frame
function walkTask(id: number): WalkTask {
  let scheduled = false;
  const redraw = () => {
    if (scheduled) return;
    scheduled = true;
    requestAnimationFrame(() => { scheduled = false; if (id === journey.req) { journey.routeKey = ''; updateProgress(); } });
  };
  return (promise, apply) => { promise.then((res) => { if (id !== journey.req) return; apply(res); tracking.geoVersion++; redraw(); }); };
}
// What a walk was routed for besides its line: what its two ends are and the platforms it leaves from and goes to (a
// platform can change without its point moving, and a station model routes to the platform by its name), and for a
// change the time there is for it: the engine chooses its way by that (round a hill only when there is time, the
// quickest when even the usual way is too long) and times it as it planned it (a minimum change time included), so a
// delay that changes it asks again, and an answer asked for another time is dropped. Where its lines meet inside it
// (syncEnds()) is not: that follows from how it is drawn.
const walkSig = (st: JourneyWalkStep | JourneyChangeStep) => JSON.stringify([walkEnds(st), walkTimeKey(st)]);
const walkEnds = (st: JourneyWalkStep | JourneyChangeStep) => {
  const stops = st.type === 'change' ? [st.prev.to, st.next.from] : [st.from && st.from.to, st.next && st.next.from];
  const ends = st.ends || [];
  return JSON.stringify([ends.length ? [ends[0][0], ends[ends.length - 1][1]] : [], stops.map((s) => (s ? platformOf(s) : ''))]);
};
// A change: the time there is for it, to the second (what it is asked within, limitS); not one a station model draws
// (its way, and the street stretches to it, do not depend on the time: the street way in its place does)
// (nor one rerouted from where you were: asked within the time there was then, it is not asked again for the time alone)
function walkTimeKey(st: JourneyWalkStep | JourneyChangeStep) {
  if (st.walked) return null;
  const room = st.type === 'change' && !st._modelDrawn ? changeRoomS(st) : null;
  return room == null ? null : Math.round(room);
}
// A new revision of a walk's route: answers for older ones (it has been moved or rerouted since), and answers for
// ends and platforms the walk no longer has, are dropped
export function newWalkRev(st: JourneyWalkStep | JourneyChangeStep) {
  const rev = (st.walkRev = (st.walkRev || 0) + 1), sig = walkSig(st);
  st._askFor = st.lines;
  st._askSig = sig;
  const current = () => st.walkRev === rev && walkSig(st) === sig && journey.steps.includes(st);
  // the answer is in: this line, for these ends and platforms, has its route
  // (as it is now: drawn by a station model, it no longer depends on the time there is)
  const done = () => { st._netFor = st.lines; st._netSig = walkSig(st); st._netEnds = walkEnds(st); };
  // no answer (the engine is down or cannot be reached): nothing is on its way any more, so it is asked again
  const retry = () => { st._askFor = undefined; st._askSig = undefined; };
  return Object.assign(current, { done, retry });
}
// Through a station with a 3D model: its own paths (right underpass, stairs, lifts), not the street router or the
// engine's path, so the map shows the same way as the 3D view; and the time of the way it draws
function refineStationWalk(st: JourneyWalkStep | JourneyChangeStep, plan: StationWalkPlan, task: WalkTask) {
  const first = st.walkRev == null;
  // until the answer says the model drew it, the change may be drawn on the street within its time: keyed by it, so a
  // delay meanwhile drops the answer and asks again
  st._modelDrawn = false;
  const current = newWalkRev(st);
  const asked = st.lines;
  task(stationWalk(st, plan, first), (res) => {
    if (!current()) return;
    if (!res) { current.done(); return; } // as planned, and the model has no way: the engine's walk stays, with its time
    // no answer for a walk whose ends have not moved (asked again for its time alone): the way it has stays
    if (!res.walks.every(answered) && asked === st._netFor && walkEnds(st) === st._netEnds) { current.retry(); return; }
    st.lines = res.lines;
    st.walks = res.walks;
    st.floors = res.floors;
    st._modelDrawn = !res.street;
    if (res.street) st.kanteWalk = res.walks.every((w) => !w.approx);
    walkTime(st, res.walks);
    if (res.walks.every(answered)) current.done(); else current.retry();
  });
}
// One walk (or change). As planned it has the engine's walk already; moved since, or at another platform at the same
// point (a live platform change), the engine is asked again between its ends. Each request carries the walk's revision:
// an answer for an older revision (the walk has been moved or rerouted since) is dropped.
function refineWalk(st: JourneyWalkStep | JourneyChangeStep, task: WalkTask) {
  const first = st.walkRev == null;
  st._modelDrawn = false; // routed on the street: it follows the time there is
  const current = newWalkRev(st);
  const lines = st.lines || [];
  const goal = (line: LngLat[], k: number) => (k === lines.length - 1 ? walkGoal(st, line[line.length - 1]) : line[line.length - 1]);
  if (first) { // the engine's walk as the plan came
    current.done();
    // one it has no path for at all: OSRM's foot profile draws it and gives its directions (else it stays the
    // straight line). Either way its times stay the engine's, so the journey opened keeps the times of its row
    const w = st.walks && st.walks[0];
    if (lines.length !== 1 || !w || !w.noPath) return;
    task(footWalk(lines[0][0], goal(lines[0], 0), w), (res) => {
      if (!res || !current()) return;
      Object.assign(st, { lines: [res.coords], walks: [res], floors: null });
      current.done();
      queueSheet(); // its line, metres and directions
    });
    return;
  }
  // a change of one stretch: within the time there is for it (a walk through a station model has its own way); a walk
  // rerouted from where you were: as it was asked then, from now (walk-reroute.ts)
  const re = st.walked ? rerouteAsk(st) : null;
  const limit = re ? re.limitS : st.type === 'change' && lines.length === 1 ? changeRoomS(st) : null;
  const asked = st.lines;
  task(Promise.all(lines.map((line, k) => routeWalk(line[0], goal(line, k), st.ends && st.ends[k], limit, re ? re.time : undefined))), (res) => {
    if (!current()) return;
    // no answer for a walk whose ends have not moved (asked again for its time alone): the way it has stays, and it
    // is asked again on a later poll
    if (!res.every(answered) && asked === st._netFor && walkEnds(st) === st._netEnds) { current.retry(); return; }
    st.lines = res.map((w) => w.coords);
    st.walks = res;
    st.kanteWalk = res.every((w) => !w.approx);
    // floor changes where the walk actually takes them (else the platform levels imply one)
    const floors = res.flatMap((w) => w.floors || []);
    st.floors = floors.length ? floors : null;
    walkTime(st, res);
    if (res.every(answered)) current.done(); else current.retry();
  });
}

// A part of a walk that has its time: the engine answered (with a path, or with the straight line it found no path
// for), or it is a station model's
const answered = (w: RoutedWalk) => w.walkS != null;
// How the engine times a walk it finds no path for (plan.rs): its straight line, a third longer, at the walking pace
const DETOUR = 1.35;
// The time of a walk as it is now drawn: the engine's for each part of it (a station model's for its part), its
// minutes, and for the walk to the first ride when to leave (so as to be at the stop at the same time); a change's
// end, the last walk's and the journey's arrival follow it. A part without an answer is timed as the engine times
// a straight line, and the walk's time is marked as an estimate.
function walkTime(st: JourneyWalkStep | JourneyChangeStep, walks: RoutedWalk[]) {
  // rerouted from where you were (its lines are the way from there): timed from there, its start left as it was
  if (st.walked) { rerouteTimes(st); queueSheet(true); return; }
  timeWalk(st, walks, journey.steps);
  queueSheet(true); // the card (its minutes, metres and directions), and the journey's times in the header and the pill
}
// …for any journey's steps (the one on show, or a row's: rowSteps())
function timeWalk(st: JourneyWalkStep | JourneyChangeStep, walks: RoutedWalk[], steps: JourneyStep[]) {
  const pace = KanteJourney.options().walkSpeed; // m/s
  const metres = (w: RoutedWalk) => (w.dist != null ? w.dist : lengthKm(w.coords) * 1000 * DETOUR);
  const s = Math.round(walks.reduce((sum, w) => sum + (answered(w) ? w.walkS! : metres(w) / pace), 0));
  const dist = walks.reduce((sum, w) => sum + metres(w), 0);
  st.walkS = s;
  st.walkEst = !walks.every(answered);
  const min = Math.round(KanteJourney.walkSecs({ distanceM: dist, durationS: s }) / 60);
  if (st.type === 'change') st.walkMin = min; else st.min = min;
  if (st.type === 'walk' && !st.final && st.t1 != null) st.t0 = st.t1 - s * 1000;
  applyLiveTimes(steps);
}

// ---- The rows of the list of journeys, timed as the sheet times them ----
// A row says when to leave, how long the walks are and when you arrive. The sheet of the journey on show times a walk
// through a station with a 3D model by the model's way (stationWalk()), which can differ a lot from the engine's
// (step-free: a lift at the far end of the hall). Each row has steps of its own, routed the same way in the
// background, so that it says what its journey says once opened, and never that a ride can still be caught that the
// opened journey says has gone. The journey on show is timed by its own steps.
const rowsOf = new WeakMap<Journey, JourneyStep[]>();
let rowsQueued = 0;
/** The steps a row of the list is timed by: the sheet's for the journey on show, else its own (built and routed the
 *  first time it is asked for; the live times applied each time). */
export function rowSteps(conn: Journey, destTitle: string): JourneyStep[] {
  if (conn === journey.conn && journey.steps.length) return journey.steps;
  let steps = rowsOf.get(conn);
  if (steps) { applyLiveTimes(steps); return steps; }
  const own = (steps = buildSteps(conn, destTitle));
  rowsOf.set(conn, own);
  const options = journey.options;
  own.forEach((st) => {
    if ((st.type !== 'walk' && st.type !== 'change') || !(st.lines || []).length) return;
    const plan = s3Plan(st);
    if (!plan) return;
    stationWalk(st, plan, true).then((res) => {
      if (!res || journey.options !== options) return;
      st.lines = res.lines;
      st.walks = res.walks;
      st.floors = res.floors;
      timeWalk(st, res.walks, own);
      st._rowTimed = true;
      // the list again, once a frame (only when it is on show, and only what has changed: refreshList())
      if (!rowsQueued) rowsQueued = requestAnimationFrame(() => { rowsQueued = 0; refreshList(); });
    });
  });
  return own;
}
/** A journey opened from its row: the walks' times the row has worked out already, so the sheet starts with them
 *  (refineJourney() routes the same walks again and gets the same answer: stationWalk()). */
export function rowTimesInto(conn: Journey, steps: JourneyStep[]) {
  const row = rowsOf.get(conn);
  if (!row || row.length !== steps.length) return;
  steps.forEach((st, k) => {
    const r = row[k];
    if ((st.type !== 'walk' && st.type !== 'change') || r.type !== st.type || !r._rowTimed) return;
    st.walkS = r.walkS;
    st.walkEst = r.walkEst;
    if (st.type === 'change' && r.type === 'change') st.walkMin = r.walkMin;
    else if (st.type === 'walk' && r.type === 'walk') { st.min = r.min; if (!st.final) st.t0 = r.t0; }
  });
  applyLiveTimes(steps);
}

// Where a walk leads: for the walk to the destination (or to a via place) the place itself, not the door its last
// route ended at (which the router would take for a point on the building's wall)
export const walkGoal = (st: JourneyWalkStep | JourneyChangeStep, end: LngLat) => (st.type === 'walk' && (st.final || st.via === 'to') && st.toLL) || end;

export function refineJourney(id: number) {
  const task = walkTask(id);
  // the add-ons that want to know (the 3D view gets its stations ready in the background)
  const info = { req: id, steps: journey.steps };
  SLOTS.emit('journey.planned', info);
  journey.steps.forEach((st) => {
    const plan = (st.lines || []).length ? s3Plan(st) : null;
    if (plan) refineStationWalk(st as JourneyWalkStep | JourneyChangeStep, plan, task);
    else if (st.type === 'walk' || st.type === 'change') refineWalk(st, task);
  });
}

// keepPlan: only the destination goes (its field was cleared); the card and the start stay for another one
export function endJourney(keepPlan?: boolean) {
  const had = !!journey.dest;
  planClosed(); // its layers and their history entries go (journey-nav.ts)
  journey.req++;
  forgetStationWalks();
  SLOTS.forget('journey.planned'); // (an add-on that starts now has no journey to get ready for, nor keeps its steps)
  document.body.classList.remove('journey-mode');
  cancelSheetDrag();
  sheetOverSearch(false); // (the card back, should the sheet have covered it)
  setFollowing(false);
  cancelReminders(); // (the bell's, and your stops': trip-reminders.ts)
  clearInterval(journey.progressTimer);
  clearInterval(journey.liveTimer);
  journey.conn = null;
  journey.dest = null;
  journey.origin = null; // the next trip's map centre is read again (planOrigin())
  journey.shared = null;
  journey.sharedBySender = null;
  journey.options = null;
  journey.list = false;
  journey.more = null;
  vehUpdate(); // live vehicles come back (from zoom 14)
  refreshOverlays(); // events and places come back if they were on
  tracking.track = null;
  sheet.focus = null;
  sheet.msg = '';
  sheet.retry = false;
  sheet.headKey = '';
  jHead.replaceChildren();
  jBody.replaceChildren();
  jBody.style.paddingBottom = '';
  jFoot.replaceChildren();
  sheet.y = window.innerHeight;
  nowMarker.remove();
  vehMarker.remove();
  closeTimeSheet();
  setRoute([]);
  journey.steps = [];
  SLOTS.render('journey.changed', (fn) => fn()); // (what an add-on drew for the trip goes: the way on skis)
  placeUserDot(); // back to plain GPS
  destMarker.remove();
  clearPlacePins();
  armPin(null);
  pinMenu.remove();
  setField('to', '');
  searchState.results = [];
  searchState.partial = false;
  searchState.last = null;
  updateWhenChip();
  if (had) SLOTS.render('journey.ended', (fn) => fn()); // (the add-ons that keep something for it: the hike's trail)
  if (keepPlan !== true) {
    searchState.tripStart = null;
    startMarker.remove();
    setField('from', '');
    setVia(null, false); // (and the via station)
    // the start's field goes with the planner: the list is drawn for where to (drawn for the start, it opened by
    // itself with the start's old text, "No results", and a recent place picked from it became the start)
    searchState.field = 'to';
  }
  render();
  dropPadding(); // (the journey's fits left room for the sheet on the map)
  if (keepPlan === true) return;
  blurSearch();
  setPlanOpen(false);
  if (had && userLngLat) map.flyTo({ center: userLngLat, zoom: 15, bearing: 0, pitch: 0, padding: { top: 0, bottom: 0, left: 0, right: 0 } });
}
