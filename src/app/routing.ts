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
  door?: { ll: LngLat; type: string; addr: string } | null; floors?: KanteFloorChange[]; walkS?: number; climb?: number; facts?: WalkFacts;
}
export interface WalkEnd { gps?: boolean; platform?: boolean; level?: number | null; ref?: string | null; quay?: string; exact?: boolean }
interface StationWalkParts { lines: LngLat[][]; walks: RoutedWalk[]; floors: KanteFloorChange[] | null; street?: boolean }
export interface StationWalkPlan { key: string; from: Station3DEndpoint; to: Station3DEndpoint; board?: Station3DTrain | null; alight?: Station3DTrain | null }
interface OsrmStep { distance?: number; name?: string; maneuver?: { type?: string; modifier?: string }; geometry?: { coordinates: LngLat[] } }
interface OsrmAnswer { code: string; routes: { geometry: { coordinates: LngLat[] }; distance: number; legs?: { steps?: OsrmStep[] }[] }[] }
type FootStep = JourneyWalkStep | JourneyChangeStep;
type WalkTask = <T>(promise: Promise<T>, apply: (res: T) => void) => void;

const TURN: Record<string, string> = {
  left: 'Turn left', right: 'Turn right', 'slight left': 'Bear left', 'slight right': 'Bear right',
  'sharp left': 'Turn sharp left', 'sharp right': 'Turn sharp right', straight: 'Continue straight', uturn: 'Turn around',
};
const routeCache = new Map<string, Promise<unknown>>(), stationWalks = new Map<string, Promise<StationWalkParts | null>>();
const rowsOf = new WeakMap<Journey, JourneyStep[]>();
let rowsQueued = 0;
const answered = (w: RoutedWalk) => w.walkS != null;
const plausible = (route: LngLat[] | false | null | undefined, straight: LngLat[]) =>
  route && route.length > 1 && lengthKm(route) <= Math.max(lengthKm(straight) * 2.5, lengthKm(straight) + 0.4);
const llStr = (c: LngLat) => `${c[0].toFixed(6)},${c[1].toFixed(6)}`;
export const walkGoal = (st: FootStep, end: LngLat) => (st.type === 'walk' && st.final && st.toLL) || end;
export const forgetStationWalks = () => stationWalks.clear();

function cached<T>(map: Map<string, T>, max: number, key: string, make: () => T): T {
  let v = map.get(key);
  if (v === undefined) {
    if (map.size >= max) map.delete(map.keys().next().value!);
    map.set(key, (v = make()));
  }
  return v;
}
async function footWalk(a: LngLat, b: LngLat, timed: RoutedWalk): Promise<RoutedWalk | null> {
  if (KANTE.has('walks-abroad') || distKm(a, b) < 0.02) return null;
  const url = `https://routing.openstreetmap.de/routed-foot/route/v1/foot/${llStr(a)};${llStr(b)}?overview=full&geometries=geojson&steps=true`;
  const d = await (cached(routeCache, 100, url, () => fetch(url).then((r) => (r.ok ? r.json() : null)).catch(() => null)) as Promise<OsrmAnswer | null>);
  const r = d?.code === 'Ok' && d.routes[0];
  if (!r || !plausible(r.geometry.coordinates, [a, b])) return null;
  const dirs: KanteWalkDir[] = [];
  for (const s of r.legs?.[0]?.steps || []) {
    const m = s.maneuver || {}, dist = Math.round(s.distance || 0);
    if (m.type === 'arrive' || dist < 3) continue;
    const verb = !dirs.length ? 'Walk' : `${TURN[m.modifier!] || 'Continue'} and walk`;
    dirs.push({ kind: !dirs.length ? 'depart' : 'walk', text: `${verb} ${fmtDist(dist)}${s.name ? ` along ${s.name}` : ''}`, coords: s.geometry?.coordinates || [] });
  }
  return {
    coords: [a, ...r.geometry.coordinates, b], steps: null, dist: Math.round(r.distance), dirs,
    ...(timed.walkS != null ? { walkS: timed.walkS } : {}), ...(timed.facts ? { facts: timed.facts } : {}),
  };
}
export async function routeWalk(a: LngLat, b: LngLat, ends?: [WalkEnd, WalkEnd], limitS?: number | null, time?: number): Promise<RoutedWalk> {
  const [from, to] = ends || [{}, {}];
  const place = (p: LngLat, e: WalkEnd) => ({ pos: coord(p), ...(e.quay ? { quay: e.quay } : {}), ...(e.exact ? { exact: true } : {}) });
  try {
    const r = KanteJourney.routed(await KANTE.walk({
      from: place(a, from), to: place(b, to), options: KanteJourney.options(), ...(limitS != null ? { limitS } : {}), ...(time != null ? { time } : {}),
    }));
    if (r) return (r.noPath && (await footWalk(a, b, r))) || r;
  } catch { /* straight fallback */ }
  return { coords: [a, b], steps: null, dist: null, approx: true };
}
export function stationWalk(st: FootStep, plan: StationWalkPlan, asPlanned?: boolean): Promise<StationWalkParts | null> {
  const key = JSON.stringify([plan.key, plan.from, plan.to, s3Prefs(st), st.type, st.type === 'walk' && !!st.final, walkGoal(st, [0, 0]),
    st.lines, st.ends, !!asPlanned, !!st.kanteWalk, st.type === 'change' ? changeRoomS(st) : null]);
  const p = cached(stationWalks, 60, key, () => {
    const q = routeStationWalk(st, plan, asPlanned);
    q.then((r) => { if (r && !r.walks.every(answered)) stationWalks.delete(key); }, () => stationWalks.delete(key));
    return q;
  });
  return p.then((r) => r && { ...r, lines: r.lines.map((l) => l.slice()), walks: r.walks.slice() });
}

async function routeStationWalk(st: FootStep, plan: StationWalkPlan, asPlanned?: boolean): Promise<StationWalkParts | null> {
  const lines = st.lines.map((l) => l.slice()), ends = st.ends || [];
  let model = null, route = null;
  try {
    model = await Station3D.loadData(plan.key);
    await new Promise((done) => (document.hidden ? setTimeout(done, 0) : requestAnimationFrame(() => setTimeout(done, 0))));
    route = model && stationRouter()!.route(model, plan.from, plan.to, s3Prefs(st));
  } catch { route = null; }
  if (!route || route.points.length < 2 || route.same) {
    if (asPlanned && st.kanteWalk) return null;
    const limit = st.type === 'change' && lines.length === 1 ? changeRoomS(st) : null;
    const walks = await Promise.all(lines.map((l, k) => routeWalk(l[0], k === lines.length - 1 ? walkGoal(st, l.at(-1)!) : l.at(-1)!, ends[k], limit)));
    const floors = walks.flatMap((w) => w.floors || []);
    return { lines: walks.map((w) => w.coords), walks, floors: floors.length ? floors : null, street: true };
  }
  const inside = route.points.map((p) => stationRouter()!.toLngLat(model!, p)), parts: LngLat[][] = [], walks: RoutedWalk[] = [];
  const join = async (p: LngLat, q: LngLat, end: [WalkEnd, WalkEnd], place?: boolean) => {
    if (!place && distKm(p, q) < 0.002) return;
    const w = await routeWalk(p, q, end);
    parts.push(w.coords);
    walks.push(w);
  };
  if (!route.fromStop) await join(lines[0][0], inside[0], [ends[0]?.[0] || {}, { exact: true }]);
  const dirs = route.steps.filter((s) => s.kind !== 'arrive').map((s, k): KanteWalkDir => {
    const change = s.kind !== 'walk' && s.toLevel !== s.level;
    return {
      kind: change ? (s.toLevel < s.level ? 'stairs-down' : 'stairs-up') : k === 0 && !parts.length ? 'depart' : 'walk',
      text: s.text, coords: inside.slice(s.from, s.to + 1),
      ...(change ? { connector: s.kind === 'elevator' ? 'lift' : s.kind, from: s.level, to: s.toLevel } : {}),
    };
  });
  parts.push(inside);
  walks.push({ levels: route.points.map((p) => p[2]), coords: inside, steps: null, dist: route.length, dirs, walkS: route.seconds });
  if (!route.toStop) await join(inside.at(-1)!, walkGoal(st, lines.at(-1)!.at(-1)!), [{ exact: true }, ends.at(-1)?.[1] || {}], st.type === 'walk' && !!st.final);
  const floors = dirs.filter((d) => d.from != null).map<KanteFloorChange>((d) => ({ at: d.coords[0], from: d.from!, to: d.to!, connector: d.connector }))
    .concat(walks.flatMap((w) => w.floors || []));
  return { lines: parts, walks, floors };
}

const walkEnds = (st: FootStep) => {
  const stops = st.type === 'change' ? [st.prev.to, st.next.from] : [st.from?.to, st.next?.from], ends = st.ends || [];
  return JSON.stringify([ends.length ? [ends[0][0], ends.at(-1)![1]] : [], stops.map((s) => (s ? platformOf(s) : ''))]);
};
const walkSig = (st: FootStep) => {
  const room = !st.walked && st.type === 'change' && !st._modelDrawn ? changeRoomS(st) : null;
  return JSON.stringify([walkEnds(st), room == null ? null : Math.round(room)]);
};
export function newWalkRev(st: FootStep) {
  const rev = (st.walkRev = (st.walkRev || 0) + 1), sig = walkSig(st);
  Object.assign(st, { _askFor: st.lines, _askSig: sig });
  const current = () => st.walkRev === rev && walkSig(st) === sig && journey.steps.includes(st);
  return Object.assign(current, {
    done: () => Object.assign(st, { _netFor: st.lines, _netSig: walkSig(st), _netEnds: walkEnds(st) }),
    retry: () => Object.assign(st, { _askFor: undefined, _askSig: undefined }),
  });
}
function walkTask(id: number): WalkTask {
  let scheduled = false;
  return (promise, apply) => {
    promise.then((res) => {
      if (id !== journey.req) return;
      apply(res);
      tracking.geoVersion++;
      if (scheduled) return;
      scheduled = true;
      requestAnimationFrame(() => {
        scheduled = false;
        if (id === journey.req) {
          journey.routeKey = '';
          updateProgress();
        }
      });
    });
  };
}
function timeWalk(st: FootStep, walks: RoutedWalk[], steps: JourneyStep[]) {
  const pace = KanteJourney.options().walkSpeed, metres = (w: RoutedWalk) => w.dist ?? lengthKm(w.coords) * 1000 * 1.35;
  const s = Math.round(walks.reduce((sum, w) => sum + (answered(w) ? w.walkS! : metres(w) / pace), 0));
  const dist = walks.reduce((sum, w) => sum + metres(w), 0);
  Object.assign(st, { walkS: s, walkEst: !walks.every(answered) });
  const min = Math.round(KanteJourney.walkSecs({ distanceM: dist, durationS: s }) / 60);
  if (st.type === 'change') st.walkMin = min;
  else st.min = min;
  if (st.type === 'walk' && !st.final && st.t1 != null) st.t0 = st.t1 - s * 1000;
  applyLiveTimes(steps);
}

function refineStep(st: FootStep, plan: StationWalkPlan | null, task: WalkTask) {
  const first = st.walkRev == null;
  st._modelDrawn = false;
  const current = newWalkRev(st), asked = st.lines, lines = st.lines || [];
  const commit = (nextLines: LngLat[][], walks: RoutedWalk[], floors: KanteFloorChange[] | null, modelDrawn: boolean, setKante: boolean) => {
    if (!walks.every(answered) && asked === st._netFor && walkEnds(st) === st._netEnds) return void current.retry();
    Object.assign(st, { lines: nextLines, walks, floors, _modelDrawn: modelDrawn, ...(setKante ? { kanteWalk: walks.every((w) => !w.approx) } : {}) });
    if (st.walked) rerouteTimes(st);
    else timeWalk(st, walks, journey.steps);
    queueSheet(true);
    if (walks.every(answered)) current.done();
    else current.retry();
  };
  if (plan) {
    return task(stationWalk(st, plan, first), (res) => {
      if (!current()) return;
      if (!res) return void current.done();
      commit(res.lines, res.walks, res.floors, !res.street, !!res.street);
    });
  }
  const goal = (line: LngLat[], k: number) => (k === lines.length - 1 ? walkGoal(st, line.at(-1)!) : line.at(-1)!);
  if (first) {
    current.done();
    const w = st.walks?.[0];
    if (lines.length !== 1 || !w?.noPath) return;
    return task(footWalk(lines[0][0], goal(lines[0], 0), w), (res) => {
      if (!res || !current()) return;
      Object.assign(st, { lines: [res.coords], walks: [res], floors: null });
      current.done();
      queueSheet();
    });
  }
  const re = st.walked ? rerouteAsk(st) : null, limit = re ? re.limitS : st.type === 'change' && lines.length === 1 ? changeRoomS(st) : null;
  task(Promise.all(lines.map((line, k) => routeWalk(line[0], goal(line, k), st.ends?.[k], limit, re?.time))), (res) => {
    if (!current()) return;
    const floors = res.flatMap((w) => w.floors || []);
    commit(res.map((w) => w.coords), res, floors.length ? floors : null, false, true);
  });
}

export function refineWalks(id: number, onlyMoved?: boolean) {
  const task = walkTask(id);
  for (const st of journey.steps) {
    if (st.type !== 'walk' && st.type !== 'change') continue;
    const sig = walkSig(st);
    if (onlyMoved && st._askFor === st.lines && st._askSig === sig) continue;
    if (onlyMoved && st._netFor === st.lines && st._netSig === sig) {
      newWalkRev(st).done();
      continue;
    }
    if (!st.lines?.length) newWalkRev(st);
    else refineStep(st, st.walked ? null : s3Plan(st), task);
  }
}
export function rowSteps(conn: Journey, destTitle: string): JourneyStep[] {
  if (conn === journey.conn && journey.steps.length) return journey.steps;
  let steps = rowsOf.get(conn);
  if (steps) {
    applyLiveTimes(steps);
    return steps;
  }
  const own = (steps = buildSteps(conn, destTitle)), options = journey.options;
  rowsOf.set(conn, own);
  for (const st of own) {
    const plan = (st.type === 'walk' || st.type === 'change') && st.lines?.length ? s3Plan(st) : null;
    if (!plan) continue;
    void stationWalk(st as FootStep, plan, true).then((res) => {
      if (!res || journey.options !== options) return;
      Object.assign(st, { lines: res.lines, walks: res.walks, floors: res.floors, _rowTimed: true });
      timeWalk(st as FootStep, res.walks, own);
      if (!rowsQueued) rowsQueued = requestAnimationFrame(() => {
        rowsQueued = 0;
        refreshList();
      });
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
    Object.assign(st, { walkS: r.walkS, walkEst: r.walkEst });
    if (st.type === 'change' && r.type === 'change') st.walkMin = r.walkMin;
    else if (st.type === 'walk' && r.type === 'walk') Object.assign(st, { min: r.min, ...(!st.final ? { t0: r.t0 } : {}) });
  });
  applyLiveTimes(steps);
}
export function refineJourney(id: number) {
  const task = walkTask(id);
  SLOTS.emit('journey.planned', { req: id, steps: journey.steps });
  for (const st of journey.steps) {
    if (st.type === 'walk' || st.type === 'change') refineStep(st, st.lines?.length ? s3Plan(st) : null, task);
  }
}

export function endJourney(keepPlan?: boolean) {
  const had = !!journey.dest;
  planClosed();
  journey.req++;
  forgetStationWalks();
  SLOTS.forget('journey.planned');
  document.body.classList.remove('journey-mode');
  cancelSheetDrag();
  sheetOverSearch(false);
  setFollowing(false);
  cancelReminders();
  for (const t of [journey.progressTimer, journey.liveTimer]) clearInterval(t!);
  Object.assign(journey, { conn: null, dest: null, origin: null, shared: null, sharedBySender: null, options: null, list: false, more: null, steps: [] });
  vehUpdate();
  refreshOverlays();
  tracking.track = null;
  Object.assign(sheet, { focus: null, msg: '', retry: false, headKey: '', y: window.innerHeight });
  for (const el of [jHead, jBody, jFoot]) el.replaceChildren();
  jBody.style.paddingBottom = '';
  for (const m of [nowMarker, vehMarker, destMarker, pinMenu]) m.remove();
  closeTimeSheet();
  setRoute([]);
  SLOTS.render('journey.changed', (fn) => fn());
  placeUserDot();
  clearPlacePins();
  armPin(null);
  setField('to', '');
  Object.assign(searchState, { results: [], partial: false, last: null });
  updateWhenChip();
  if (had) SLOTS.render('journey.ended', (fn) => fn());
  if (keepPlan !== true) {
    Object.assign(searchState, { tripStart: null, field: 'to' });
    startMarker.remove();
    setField('from', '');
  }
  render();
  dropPadding();
  if (keepPlan === true) return;
  blurSearch();
  setPlanOpen(false);
  if (had && userLngLat) map.flyTo({ center: userLngLat, zoom: 15, bearing: 0, pitch: 0, padding: { top: 0, bottom: 0, left: 0, right: 0 } });
}
