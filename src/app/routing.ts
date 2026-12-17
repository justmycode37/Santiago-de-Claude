import { dropPadding, map } from './map.ts';
import { refreshOverlays } from './overlays.ts';
import { userLngLat } from './location.ts';
import { destMarker, startMarker } from './search.ts';
import { clearPlacePins, render } from './search-pins.ts';
import { blurSearch, setField, setFollowing, setPlanOpen } from './trip-ends.ts';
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
import { Station3D, stationRouter, type Station3DEndpoint } from '../station3d.ts';
import { KANTE, type KanteFloorChange, type KanteWalkDir } from '../engine.ts';
import { SLOTS } from '../extensions/slots.ts';
import { KanteJourney, type Journey } from '../engine-journey.ts';
import { coord } from '../kante-api.ts';
import { rerouteAsk, rerouteTimes } from './walk-reroute.ts';
import { planClosed } from './journey-nav.ts';
import type { Station3DTrain } from '../train-formation.ts';
import type { WalkFacts } from './journey-notes.ts';
import { cancelReminders } from './trip-reminders.ts';

export interface RoutedWalk {
  levels?: (number | null)[]; coords: LngLat[]; steps: null; dist: number | null; dirs?: KanteWalkDir[];
  net?: boolean; approx?: boolean; noPath?: boolean; approxTo?: number | null; approxFrom?: number | null;
  covered?: { kind: string; from?: number; to?: number; coords: LngLat[] }[];
  door?: { ll: LngLat; type: string; addr: string } | null; floors?: KanteFloorChange[];
  walkS?: number; climb?: number; facts?: WalkFacts;
}
export interface WalkEnd { gps?: boolean; platform?: boolean; level?: number | null; ref?: string | null; quay?: string; exact?: boolean }
interface StationWalkParts { lines: LngLat[][]; walks: RoutedWalk[]; floors: KanteFloorChange[] | null; street?: boolean }
export interface StationWalkPlan { key: string; from: Station3DEndpoint; to: Station3DEndpoint; board?: Station3DTrain | null; alight?: Station3DTrain | null }
interface OsrmStep { distance?: number; name?: string; maneuver?: { type?: string; modifier?: string }; geometry?: { coordinates: LngLat[] } }
interface OsrmAnswer { code: string; routes: { geometry: { coordinates: LngLat[] }; distance: number; legs?: { steps?: OsrmStep[] }[] }[] }
type WalkTask = <T>(promise: Promise<T>, apply: (res: T) => void) => void;

const TURN: Record<string, string> = { left: 'Turn left', right: 'Turn right', 'slight left': 'Bear left', 'slight right': 'Bear right',
  'sharp left': 'Turn sharp left', 'sharp right': 'Turn sharp right', straight: 'Continue straight', uturn: 'Turn around' };
const DETOUR = 1.35;
const routeCache = new Map<string, Promise<unknown>>();
const stationWalks = new Map<string, Promise<StationWalkParts | null>>();
const rowsOf = new WeakMap<Journey, JourneyStep[]>();
let rowsQueued = 0;

const answered = (w: RoutedWalk) => w.walkS != null;
const plausible = (route: LngLat[] | false | null | undefined, straight: LngLat[]) => route && route.length > 1 && lengthKm(route) <= Math.max(lengthKm(straight) * 2.5, lengthKm(straight) + 0.4);
const llStr = (c: LngLat) => `${c[0].toFixed(6)},${c[1].toFixed(6)}`;
export const walkGoal = (st: JourneyWalkStep | JourneyChangeStep, end: LngLat) => (st.type === 'walk' && st.final && st.toLL) || end;
export const forgetStationWalks = () => stationWalks.clear();

function getJSON<T>(url: string) {
  if (!routeCache.has(url)) {
    if (routeCache.size >= 100) routeCache.delete(routeCache.keys().next().value!);
    routeCache.set(url, fetch(url).then((r) => (r.ok ? r.json() : null)).catch(() => null));
  }
  return routeCache.get(url) as Promise<T | null>;
}

async function footWalk(a: LngLat, b: LngLat, timed: RoutedWalk): Promise<RoutedWalk | null> {
  if (KANTE.has('walks-abroad') || distKm(a, b) < 0.02) return null;
  const d = await getJSON<OsrmAnswer>(`https://routing.openstreetmap.de/routed-foot/route/v1/foot/${llStr(a)};${llStr(b)}?overview=full&geometries=geojson&steps=true`);
  const r = d?.code === 'Ok' && d.routes[0];
  if (!r || !plausible(r.geometry.coordinates, [a, b])) return null;
  const dirs: KanteWalkDir[] = [];
  for (const s of r.legs?.[0]?.steps || []) {
    const m = s.maneuver || {}, dist = Math.round(s.distance || 0);
    if (m.type === 'arrive' || dist < 3) continue;
    const verb = !dirs.length ? 'Walk' : `${TURN[m.modifier!] || 'Continue'} and walk`;
    dirs.push({ kind: !dirs.length ? 'depart' : 'walk', text: `${verb} ${fmtDist(dist)}${s.name ? ` along ${s.name}` : ''}`, coords: s.geometry?.coordinates || [] });
  }
  return { coords: [a, ...r.geometry.coordinates, b], steps: null, dist: Math.round(r.distance), dirs,
    ...(timed.walkS != null ? { walkS: timed.walkS } : {}), ...(timed.facts ? { facts: timed.facts } : {}) };
}

export async function routeWalk(a: LngLat, b: LngLat, ends?: [WalkEnd, WalkEnd], limitS?: number | null, time?: number): Promise<RoutedWalk> {
  const [from, to] = ends || [{}, {}];
  const place = (p: LngLat, e: WalkEnd) => ({ pos: coord(p), ...(e.quay ? { quay: e.quay } : {}), ...(e.exact ? { exact: true } : {}) });
  try {
    const r = KanteJourney.routed(await KANTE.walk({ from: place(a, from), to: place(b, to), options: KanteJourney.options(), ...(limitS != null ? { limitS } : {}), ...(time != null ? { time } : {}) }));
    if (r) return (r.noPath && (await footWalk(a, b, r))) || r;
  } catch { /* straight fallback */ }
  return { coords: [a, b], steps: null, dist: null, approx: true };
}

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
  return p.then((r) => r && { ...r, lines: r.lines.map((l) => l.slice()), walks: r.walks.slice() });
}

async function routeStationWalk(st: JourneyWalkStep | JourneyChangeStep, plan: StationWalkPlan, asPlanned?: boolean): Promise<StationWalkParts | null> {
  const lines = st.lines.map((l) => l.slice()), a = lines[0][0], last = lines[lines.length - 1], b = last[last.length - 1], ends = st.ends || [];
  const street = async (): Promise<StationWalkParts> => {
    const limit = st.type === 'change' && lines.length === 1 ? changeRoomS(st) : null;
    const walks = await Promise.all(lines.map((l, k) => routeWalk(l[0], k === lines.length - 1 ? walkGoal(st, l[l.length - 1]) : l[l.length - 1], ends[k], limit)));
    const floors = walks.flatMap((w) => w.floors || []);
    return { lines: walks.map((w) => w.coords), walks, floors: floors.length ? floors : null, street: true };
  };
  let model = null, route = null;
  try {
    model = await Station3D.loadData(plan.key);
    await new Promise((done) => (document.hidden ? setTimeout(done, 0) : requestAnimationFrame(() => setTimeout(done, 0))));
    route = model && stationRouter()!.route(model, plan.from, plan.to, s3Prefs(st));
  } catch { route = null; }
  if (!route || route.points.length < 2 || route.same) return asPlanned && st.kanteWalk ? null : street();
  const inside = route.points.map((p) => stationRouter()!.toLngLat(model!, p)), parts: LngLat[][] = [], walks: RoutedWalk[] = [];
  const join = async (p: LngLat, q: LngLat, end: [WalkEnd, WalkEnd], place?: boolean) => {
    if (!place && distKm(p, q) < 0.002) return;
    const w = await routeWalk(p, q, end);
    parts.push(w.coords); walks.push(w);
  };
  if (!route.fromStop) await join(a, inside[0], [ends[0]?.[0] || {}, { exact: true }]);
  const dirs = route.steps.filter((s) => s.kind !== 'arrive').map((s, k) => {
    const change = s.kind !== 'walk' && s.toLevel !== s.level;
    const d: KanteWalkDir = { kind: change ? (s.toLevel < s.level ? 'stairs-down' : 'stairs-up') : k === 0 && !parts.length ? 'depart' : 'walk',
      text: s.text, coords: inside.slice(s.from, s.to + 1) };
    if (change) { d.connector = s.kind === 'elevator' ? 'lift' : s.kind; d.from = s.level; d.to = s.toLevel; }
    return d;
  });
  parts.push(inside);
  walks.push({ levels: route.points.map((p) => p[2]), coords: inside, steps: null, dist: route.length, dirs, walkS: route.seconds });
  if (!route.toStop) await join(inside[inside.length - 1], walkGoal(st, b), [{ exact: true }, ends[ends.length - 1]?.[1] || {}], st.type === 'walk' && !!st.final);
  const floors = dirs.filter((d) => d.from != null).map<KanteFloorChange>((d) => ({ at: d.coords[0], from: d.from!, to: d.to!, connector: d.connector }))
    .concat(walks.flatMap((w) => w.floors || []));
  return { lines: parts, walks, floors };
}

const walkEnds = (st: JourneyWalkStep | JourneyChangeStep) => {
  const stops = st.type === 'change' ? [st.prev.to, st.next.from] : [st.from?.to, st.next?.from], ends = st.ends || [];
  return JSON.stringify([ends.length ? [ends[0][0], ends[ends.length - 1][1]] : [], stops.map((s) => (s ? platformOf(s) : ''))]);
};
const walkTimeKey = (st: JourneyWalkStep | JourneyChangeStep) => {
  if (st.walked) return null;
  const room = st.type === 'change' && !st._modelDrawn ? changeRoomS(st) : null;
  return room == null ? null : Math.round(room);
};
const walkSig = (st: JourneyWalkStep | JourneyChangeStep) => JSON.stringify([walkEnds(st), walkTimeKey(st)]);

export function newWalkRev(st: JourneyWalkStep | JourneyChangeStep) {
  const rev = (st.walkRev = (st.walkRev || 0) + 1), sig = walkSig(st);
  st._askFor = st.lines; st._askSig = sig;
  const current = () => st.walkRev === rev && walkSig(st) === sig && journey.steps.includes(st);
  const done = () => { st._netFor = st.lines; st._netSig = walkSig(st); st._netEnds = walkEnds(st); };
  const retry = () => { st._askFor = undefined; st._askSig = undefined; };
  return Object.assign(current, { done, retry });
}

function walkTask(id: number): WalkTask {
  let scheduled = false;
  const redraw = () => {
    if (scheduled) return;
    scheduled = true;
    requestAnimationFrame(() => { scheduled = false; if (id === journey.req) { journey.routeKey = ''; updateProgress(); } });
  };
  return (promise, apply) => { promise.then((res) => { if (id !== journey.req) return; apply(res); tracking.geoVersion++; redraw(); }); };
}

function timeWalk(st: JourneyWalkStep | JourneyChangeStep, walks: RoutedWalk[], steps: JourneyStep[]) {
  const pace = KanteJourney.options().walkSpeed, metres = (w: RoutedWalk) => w.dist ?? lengthKm(w.coords) * 1000 * DETOUR;
  const s = Math.round(walks.reduce((sum, w) => sum + (answered(w) ? w.walkS! : metres(w) / pace), 0));
  const dist = walks.reduce((sum, w) => sum + metres(w), 0);
  st.walkS = s; st.walkEst = !walks.every(answered);
  const min = Math.round(KanteJourney.walkSecs({ distanceM: dist, durationS: s }) / 60);
  if (st.type === 'change') st.walkMin = min; else st.min = min;
  if (st.type === 'walk' && !st.final && st.t1 != null) st.t0 = st.t1 - s * 1000;
  applyLiveTimes(steps);
}

function walkTime(st: JourneyWalkStep | JourneyChangeStep, walks: RoutedWalk[]) {
  if (st.walked) { rerouteTimes(st); queueSheet(true); return; }
  timeWalk(st, walks, journey.steps);
  queueSheet(true);
}

function refineStationWalk(st: JourneyWalkStep | JourneyChangeStep, plan: StationWalkPlan, task: WalkTask) {
  const first = st.walkRev == null;
  st._modelDrawn = false;
  const current = newWalkRev(st), asked = st.lines;
  task(stationWalk(st, plan, first), (res) => {
    if (!current()) return;
    if (!res) { current.done(); return; }
    if (!res.walks.every(answered) && asked === st._netFor && walkEnds(st) === st._netEnds) { current.retry(); return; }
    st.lines = res.lines; st.walks = res.walks; st.floors = res.floors; st._modelDrawn = !res.street;
    if (res.street) st.kanteWalk = res.walks.every((w) => !w.approx);
    walkTime(st, res.walks);
    if (res.walks.every(answered)) current.done(); else current.retry();
  });
}

function refineWalk(st: JourneyWalkStep | JourneyChangeStep, task: WalkTask) {
  const first = st.walkRev == null;
  st._modelDrawn = false;
  const current = newWalkRev(st), lines = st.lines || [];
  const goal = (line: LngLat[], k: number) => (k === lines.length - 1 ? walkGoal(st, line[line.length - 1]) : line[line.length - 1]);
  if (first) {
    current.done();
    const w = st.walks?.[0];
    if (lines.length !== 1 || !w?.noPath) return;
    task(footWalk(lines[0][0], goal(lines[0], 0), w), (res) => {
      if (!res || !current()) return;
      Object.assign(st, { lines: [res.coords], walks: [res], floors: null });
      current.done();
      queueSheet();
    });
    return;
  }
  const re = st.walked ? rerouteAsk(st) : null, limit = re ? re.limitS : st.type === 'change' && lines.length === 1 ? changeRoomS(st) : null, asked = st.lines;
  task(Promise.all(lines.map((line, k) => routeWalk(line[0], goal(line, k), st.ends?.[k], limit, re?.time))), (res) => {
    if (!current()) return;
    if (!res.every(answered) && asked === st._netFor && walkEnds(st) === st._netEnds) { current.retry(); return; }
    st.lines = res.map((w) => w.coords); st.walks = res; st.kanteWalk = res.every((w) => !w.approx);
    const floors = res.flatMap((w) => w.floors || []);
    st.floors = floors.length ? floors : null;
    walkTime(st, res);
    if (res.every(answered)) current.done(); else current.retry();
  });
}

export function refineWalks(id: number, onlyMoved?: boolean) {
  const task = walkTask(id);
  for (const st of journey.steps) {
    if (st.type !== 'walk' && st.type !== 'change') continue;
    const sig = walkSig(st);
    if (onlyMoved) {
      if (st._askFor === st.lines && st._askSig === sig) continue;
      if (st._netFor === st.lines && st._netSig === sig) { newWalkRev(st).done(); continue; }
    }
    if (!st.lines?.length) { newWalkRev(st); continue; }
    const plan = st.walked ? null : s3Plan(st);
    if (plan) refineStationWalk(st, plan, task); else refineWalk(st, task);
  }
}

export function rowSteps(conn: Journey, destTitle: string): JourneyStep[] {
  if (conn === journey.conn && journey.steps.length) return journey.steps;
  let steps = rowsOf.get(conn);
  if (steps) { applyLiveTimes(steps); return steps; }
  const own = (steps = buildSteps(conn, destTitle)), options = journey.options;
  rowsOf.set(conn, own);
  for (const st of own) {
    if ((st.type !== 'walk' && st.type !== 'change') || !st.lines?.length) continue;
    const plan = s3Plan(st);
    if (!plan) continue;
    void stationWalk(st, plan, true).then((res) => {
      if (!res || journey.options !== options) return;
      st.lines = res.lines; st.walks = res.walks; st.floors = res.floors;
      timeWalk(st, res.walks, own);
      st._rowTimed = true;
      if (!rowsQueued) rowsQueued = requestAnimationFrame(() => { rowsQueued = 0; refreshList(); });
    });
  }
  return own;
}

export function rowTimesInto(conn: Journey, steps: JourneyStep[]) {
  const row = rowsOf.get(conn);
  if (!row || row.length !== steps.length) return;
  steps.forEach((st, k) => {
    const r = row[k];
    if ((st.type !== 'walk' && st.type !== 'change') || r.type !== st.type || !r._rowTimed) return;
    st.walkS = r.walkS; st.walkEst = r.walkEst;
    if (st.type === 'change' && r.type === 'change') st.walkMin = r.walkMin;
    else if (st.type === 'walk' && r.type === 'walk') { st.min = r.min; if (!st.final) st.t0 = r.t0; }
  });
  applyLiveTimes(steps);
}

export function refineJourney(id: number) {
  const task = walkTask(id);
  SLOTS.emit('journey.planned', { req: id, steps: journey.steps });
  for (const st of journey.steps) {
    const plan = st.lines?.length ? s3Plan(st) : null;
    if (plan) refineStationWalk(st as JourneyWalkStep | JourneyChangeStep, plan, task);
    else if (st.type === 'walk' || st.type === 'change') refineWalk(st, task);
  }
}

export function endJourney(keepPlan?: boolean) {
  const had = !!journey.dest;
  planClosed();
  journey.req++;
  forgetStationWalks();
  SLOTS.forget('journey.planned');
  document.body.classList.remove('journey-mode');
  cancelSheetDrag(); sheetOverSearch(false); setFollowing(false); cancelReminders();
  clearInterval(journey.progressTimer); clearInterval(journey.liveTimer);
  Object.assign(journey, { conn: null, dest: null, origin: null, shared: null, sharedBySender: null, options: null, list: false, more: null, steps: [] });
  vehUpdate(); refreshOverlays();
  tracking.track = null;
  Object.assign(sheet, { focus: null, msg: '', retry: false, headKey: '', y: window.innerHeight });
  jHead.replaceChildren(); jBody.replaceChildren(); jBody.style.paddingBottom = ''; jFoot.replaceChildren();
  nowMarker.remove(); vehMarker.remove(); closeTimeSheet(); setRoute([]);
  SLOTS.render('journey.changed', (fn) => fn());
  placeUserDot(); destMarker.remove(); clearPlacePins(); armPin(null); pinMenu.remove();
  setField('to', '');
  Object.assign(searchState, { results: [], partial: false, last: null });
  updateWhenChip();
  if (had) SLOTS.render('journey.ended', (fn) => fn());
  if (keepPlan !== true) { searchState.tripStart = null; startMarker.remove(); setField('from', ''); searchState.field = 'to'; }
  render(); dropPadding();
  if (keepPlan === true) return;
  blurSearch(); setPlanOpen(false);
  if (had && userLngLat) map.flyTo({ center: userLngLat, zoom: 15, bearing: 0, pitch: 0, padding: { top: 0, bottom: 0, left: 0, right: 0 } });
}
