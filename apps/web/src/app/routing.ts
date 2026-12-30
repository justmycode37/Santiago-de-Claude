import { rulesNow } from '../rules.ts';
import { foregroundPlan, journeyRules } from '../plan-flow.ts';
import { sparesData } from '../util.ts';
import { dropPadding } from './map.ts';
import { lineDrawn } from './quick-line.ts';
import { refreshOverlays } from './overlays.ts';
import { destMarker, startMarker } from './search.ts';
import { clearPlacePins, render } from './search-pins.ts';
import {
  blurSearch,
  closeTimeSheet,
  setField,
  setFollowing,
  setPlanOpen,
  setVia,
  updateWhenChip,
} from './trip-ends.ts';
import { armPin, pinMenu } from './pins.ts';
import { jBody, jFoot, jHead, setRoute } from './journey-map.ts';
import {
  applyLiveTimes,
  buildSteps,
  changeRoomS,
  type JourneyChangeStep,
  type JourneyStep,
  type JourneyWalkStep,
  wayKnown,
} from './journey-steps.ts';
import { nowMarker, placeUserDot, vehMarker } from './tracking.ts';
import { distKm, lengthKm } from '../geo.ts';
import { vehUpdate } from './live-vehicles.ts';
import { queueSheet, refreshList } from './sheet-content.ts';
import { cancelSheetDrag, dismissSheet, sheetOverSearch } from './sheet.ts';
import { s3Plan, s3Prefs } from './station-walk.ts';
import { updateProgress } from './pill.ts';
import { homeView, journey, searchState, sheet, tracking } from './state.ts';
import { Station3D, stationRouter, type Station3DEndpoint } from '../station3d.ts';
import type { StationRouteResult } from '../station-route.ts';
import { KANTE, type KanteFloorChange, type KanteWalkDir } from '../engine.ts';
import { SLOTS } from '../extensions/slots.ts';
import { KanteJourney, timelinePlatform, timelinePoint, walkQuay, type Journey } from '../engine-journey.ts';
import * as Timeline from '../timeline-wire.ts';
import { coord } from '../kante-api.ts';
import { isGuessed } from './journey-notes.ts';
import { rerouteAsk, rerouteTimes } from './walk-reroute.ts';
import { planClosed } from './journey-nav.ts';
import type { Station3DTrain } from '../train-formation.ts';
import type { WalkFacts } from './journey-actions.ts';
import { hasWorkedOut } from '../said.ts';

export interface RoutedWalk {
  /** Out of the station's own model. */
  inStation?: true;
  levels?: (number | null)[];
  /** The station whose model `levels` are numbered by (its key); none: they are OpenStreetMap's. */
  levelsOf?: string;
  coords: LngLat[];
  steps: null;
  dist: number | null;
  dirs?: KanteWalkDir[];
  net?: boolean;
  approx?: boolean;
  noPath?: boolean;
  approxTo?: number | null;
  approxFrom?: number | null;
  covered?: { kind: string; from?: number; to?: number; coords: LngLat[] }[];
  door?: { ll: LngLat; type: string; addr: string } | null;
  floors?: KanteFloorChange[];
  walkS?: number;
  climb?: number;
  facts?: WalkFacts;
}
export interface WalkEnd {
  gps?: boolean;
  platform?: boolean;
  level?: number | null;
  ref?: string | null;
  quay?: string;
  exact?: boolean;
}
export interface StationWalkPlan {
  key: string;
  from: Station3DEndpoint;
  to: Station3DEndpoint;
  board?: Station3DTrain | null;
  alight?: Station3DTrain | null;
}
type StationWalkParts = { lines: LngLat[][]; walks: RoutedWalk[]; floors: KanteFloorChange[] | null; street?: boolean };
type FootStep = JourneyWalkStep | JourneyChangeStep;
type WalkTask = <T>(promise: Promise<T>, apply: (res: T) => void) => void;
const stationWalks = new Map<string, Promise<StationWalkParts | null>>(),
  rowsOf = new WeakMap<Journey, JourneyStep[]>();
let rowsQueued = 0;
const answered = (w: RoutedWalk) => w.walkS != null;
const isFoot = (st: JourneyStep): st is FootStep => st.type === 'walk' || st.type === 'change';
const nonEmpty = <T>(a: T[]) => (a.length ? a : null);
export const walkGoal = (st: FootStep, end: LngLat) =>
  (st.type === 'walk' && (st.final || st.via === 'to') && st.toLL) || end;
export const forgetStationWalks = () => stationWalks.clear();
function cached<T>(map: Map<string, T>, max: number, key: string, make: () => T): T {
  if (map.has(key)) return map.get(key)!;
  if (map.size >= max) map.delete(map.keys().next().value!);
  return map.set(key, make()).get(key)!;
}
export async function routeWalk(
  a: LngLat,
  b: LngLat,
  ends?: [WalkEnd, WalkEnd],
  limitS?: number | null,
  time?: number,
  transfer = false,
): Promise<RoutedWalk> {
  const [from, to] = ends || [{}, {}],
    place = (p: LngLat, e: WalkEnd) => ({
      pos: coord(p),
      ...(e.quay && { quay: e.quay }),
      ...(e.exact && { exact: true }),
    });
  const req = {
    from: place(a, from),
    to: place(b, to),
    options: KanteJourney.options(),
    ...(limitS != null && { limitS }),
    ...(time != null && { time }),
  };
  try {
    const platforms =
      transfer &&
      !!journey.options?.request?.publicTrip &&
      !hasWorkedOut(journey.conn) &&
      !!from.quay &&
      !!to.quay &&
      !from.gps &&
      !to.gps;
    const r = KanteJourney.routed(await KANTE.walk(req, platforms));
    if (r) return r;
  } catch {
    /* straight fallback */
  }
  return { coords: [a, b], steps: null, dist: null, approx: true };
}
const walkLines = (st: FootStep, lines: LngLat[][], limit?: number | null, time?: number) =>
  Promise.all(
    lines.map((l, k) =>
      routeWalk(
        l[0],
        k === lines.length - 1 ? walkGoal(st, l.at(-1)!) : l.at(-1)!,
        st.ends?.[k],
        limit,
        time,
        st.type === 'change' && !st.walked,
      ),
    ),
  );
export function stationWalk(
  st: FootStep,
  plan: StationWalkPlan,
  asPlanned?: boolean,
): Promise<StationWalkParts | null> {
  const key = JSON.stringify([
    plan.key,
    !!journey.options?.request?.publicTrip,
    plan.from,
    plan.to,
    s3Prefs(st),
    st.type,
    st.type === 'walk' && !!st.final,
    walkGoal(st, [0, 0]),
    st.lines,
    st.ends,
    !!asPlanned,
    !!st.kanteWalk,
    st.type === 'change' ? changeRoomS(st) : null,
  ]);
  return cached(stationWalks, 60, key, () => {
    const q = routeStationWalk(st, plan, asPlanned);
    q.then(
      (r) => r && !r.walks.every(answered) && stationWalks.delete(key),
      () => stationWalks.delete(key),
    );
    return q;
  }).then((r) => r && { ...r, lines: r.lines.map((l) => l.slice()), walks: r.walks.slice() });
}
async function routeStationWalk(
  st: FootStep,
  plan: StationWalkPlan,
  asPlanned?: boolean,
): Promise<StationWalkParts | null> {
  const options = journey.options,
    lines = st.lines.map((l) => l.slice()),
    ends = st.ends || [],
    model = options?.request?.publicTrip
      ? await Station3D.loadData(plan.key).catch(() => null)
      : window.STATION3D?.[plan.key];
  if (model) await lineDrawn();
  if (model)
    await new Promise((done) =>
      document.hidden ? setTimeout(done, 0) : requestAnimationFrame(() => setTimeout(done, 0)),
    );
  // A late model must never route the old transfer under a new journey's permissions.
  if (journey.options !== options) return null;
  let route = null;
  if (model)
    try {
      route = stationRouter()!.route(model, plan.from, plan.to, s3Prefs(st));
    } catch {
      route = null;
    }
  const rules = rulesNow();
  if (!rules) return null;
  const choice = rules<string>('ways', {
    path: {
      blocked: !!route?.blocked,
      same: !!route?.same,
      points: route?.points.length ?? 0,
      relaxed: !!route?.relaxed?.length,
      withNotice: false,
    },
  });
  if (choice === 'closed' || choice === 'warning') return null;
  if (!route || choice === 'empty') {
    if (asPlanned && st.kanteWalk) return null;
    const walks = await walkLines(st, lines, st.type === 'change' && lines.length === 1 ? changeRoomS(st) : null);
    return {
      lines: walks.map((w) => w.coords),
      walks,
      floors: nonEmpty(walks.flatMap((w) => w.floors || [])),
      street: true,
    };
  }
  const walks: RoutedWalk[] = [];
  const join = async (before: boolean) => {
    const point = before ? lines[0][0] : walkGoal(st, lines.at(-1)!.at(-1)!),
      edge = stationRouter()!.toLngLat(model!, before ? route.points[0] : route.points.at(-1)!),
      toPlace = !before && st.type === 'walk' && (!!st.final || st.via === 'to'),
      fromPlace = before && (!st.prevRide || st.via === 'from'),
      ride = toPlace || fromPlace ? undefined : (before ? plan.from : plan.to)?.ll,
      end = (before ? ends[0]?.[0] : ends.at(-1)?.[1]) || {};
    const link = rules<{ join: boolean; exact: boolean }>('ways', {
      street: {
        platform: !!(before ? route.fromStop : route.toStop),
        gapM: distKm(point, edge) * 1000,
        toPlace,
        offsetM: ride && distKm(point, ride) * 1000,
        rideGapM: ride && distKm(ride, edge) * 1000,
      },
    });
    if (!link.join) return;
    const outer = link.exact && ride ? ride : point,
      ref = link.exact ? { exact: true } : end;
    walks.push(
      await (before ? routeWalk(outer, edge, [ref, { exact: true }]) : routeWalk(edge, outer, [{ exact: true }, ref])),
    );
  };
  await join(true);
  if (journey.options !== options) return null;
  walks.push(insideWalk(plan.key, model!, route, !walks.length));
  await join(false);
  return { lines: walks.map((w) => w.coords), walks, floors: floorsOf(walks) };
}
const floorsOf = (walks: RoutedWalk[]) =>
  walks
    .flatMap((w) => (w.inStation ? w.dirs! : []))
    .filter((d) => d.from != null)
    .map<KanteFloorChange>((d) => ({ at: d.coords[0], from: d.from!, to: d.to!, connector: d.connector }))
    .concat(walks.flatMap((w) => w.floors || []));
/** The part of a walk that the station's own model knows. */
function insideWalk(key: string, model: StationModel, route: StationRouteResult, first: boolean): RoutedWalk {
  const coords = route.points.map((p) => stationRouter()!.toLngLat(model, p)),
    dirs = route.steps
      .filter((s) => s.kind !== 'arrive')
      .map((s, k): KanteWalkDir => {
        const change = s.kind !== 'walk' && s.toLevel !== s.level;
        return {
          kind: change ? (s.toLevel < s.level ? 'stairs-down' : 'stairs-up') : k === 0 && first ? 'depart' : 'walk',
          text: s.text,
          coords: coords.slice(s.from, s.to + 1),
          ...(change && { connector: s.kind === 'elevator' ? 'lift' : s.kind, from: s.level, to: s.toLevel }),
        };
      });
  return {
    inStation: true,
    levels: route.points.map((p) => p[2]),
    levelsOf: key,
    coords,
    steps: null,
    dist: route.length,
    dirs,
    walkS: route.seconds,
  };
}
/** The walk of an open journey over the station's floors instead of from corner to corner. Only the line is another one; the floors are fetched only now. */
async function layWalk(
  st: FootStep,
  plan: StationWalkPlan,
): Promise<Pick<StationWalkParts, 'lines' | 'walks' | 'floors'> | null> {
  const { walks, lines } = st,
    at = walks?.findIndex((w) => w.inStation) ?? -1,
    prefs = s3Prefs(st);
  if (!walks || at < 0) return null;
  try {
    const model = window.STATION3D?.[plan.key];
    if (!model) return null;
    if (!window.STATION3D_SOLID?.[plan.key] && (!journey.options?.request?.publicTrip || sparesData())) return null;
    const solid = await Station3D.loadSolid(plan.key);
    await stationRouter()!.shape(model, solid, plan.from, plan.to, prefs);
    const route = st.lines === lines && stationRouter()!.route(model, plan.from, plan.to, prefs);
    if (!route || !route.laid) return null;
    const within = insideWalk(plan.key, model, route, at === 0),
      laid = walks.map((w, k) => (k === at ? within : w));
    return { lines: laid.map((w) => w.coords), walks: laid, floors: floorsOf(laid) };
  } catch {
    return null;
  }
}
const walkQuays = (st: FootStep) =>
  (st.type === 'change' ? [st.prev.to, st.next.from] : [st.from?.to, st.next?.from]).map((s) =>
    s ? walkQuay(s) : undefined,
  );
const walkEnds = (st: FootStep) =>
  JSON.stringify([st.ends?.length ? [st.ends[0][0], st.ends.at(-1)![1]] : [], walkQuays(st)]);
const walkRoom = (st: FootStep) =>
  !st.walked && st.type === 'change' && !st._modelDrawn ? (changeRoomS(st) ?? null) : null;
const walkSig = (st: FootStep) =>
  ((r) => JSON.stringify([walkEnds(st), r == null ? null : Math.round(r)]))(walkRoom(st));
/** What the shared rules compare of a walk when its answer comes. */
const walkFacts = (st: FootStep) => ({
  quays: walkQuays(st).map(timelinePlatform),
  points: [st.lines?.[0]?.[0], st.lines?.at(-1)?.at(-1)].map(timelinePoint),
  room: walkRoom(st),
});
export function newWalkRev(st: FootStep) {
  const rev = (st.walkRev = (st.walkRev || 0) + 1),
    was = walkFacts(st);
  Object.assign(st, { _askFor: st.lines, _askSig: walkSig(st) });
  let again = false;
  const retry = () => Object.assign(st, { _askFor: undefined, _askSig: undefined });
  /** Is the answer still for this walk? */
  const current = () => {
    const now = walkFacts(st),
      end = (k: 0 | 1) => ({ was: was.quays[k], now: now.quays[k], wasAt: was.points[k], nowAt: now.points[k] });
    const fit = Timeline.late(journeyRules(), {
      from: end(0),
      to: end(1),
      walked: !!st.walked,
      gone: st.walkRev !== rev || !journey.steps.includes(st),
      roomWas: was.room,
      roomNow: now.room,
    });
    again = fit === 'again';
    return fit !== 'drop';
  };
  return Object.assign(current, {
    // (one that is due again is not settled, however good its answer)
    done: () =>
      again ? retry() : Object.assign(st, { _netFor: st.lines, _netSig: walkSig(st), _netEnds: walkEnds(st) }),
    retry,
  });
}
function walkTask(id: number): WalkTask {
  let scheduled = false;
  return (promise, apply) =>
    promise.then((res) => {
      if (id !== journey.req) return;
      apply(res);
      tracking.geoVersion++;
      if (scheduled) return;
      scheduled = true;
      requestAnimationFrame(() => {
        scheduled = false;
        if (id !== journey.req) return;
        journey.routeKey = '';
        updateProgress();
      });
    });
}
function timeWalk(st: FootStep, walks: RoutedWalk[], steps: JourneyStep[]) {
  const pace = KanteJourney.options().walkSpeed,
    metres = (w: RoutedWalk) => w.dist ?? lengthKm(w.coords) * 1000 * 1.35;
  const s = Math.round(walks.reduce((sum, w) => sum + (answered(w) ? w.walkS! : metres(w) / pace), 0));
  const min = Math.round(
    KanteJourney.walkSecs({ distanceM: walks.reduce((sum, w) => sum + metres(w), 0), durationS: s }) / 60,
  );
  Object.assign(
    st,
    { walkS: s, ...wayKnown(st, walks) },
    st.type === 'change' ? { walkMin: min } : { min, ...(!st.final && st.t1 != null && { t0: st.t1 - s * 1000 }) },
  );
  applyLiveTimes(steps);
}
function refineStep(st: FootStep, plan: StationWalkPlan | null, task: WalkTask) {
  const first = st.walkRev == null;
  st._modelDrawn = false;
  const current = newWalkRev(st),
    rev = st.walkRev,
    asked = st.lines,
    lines = st.lines || [];
  const commit = (
    nextLines: LngLat[][],
    walks: RoutedWalk[],
    floors: KanteFloorChange[] | null,
    modelDrawn: boolean,
    setKante: boolean,
  ) => {
    if (!walks.every(answered) && asked === st._netFor && walkEnds(st) === st._netEnds) return void current.retry();
    // (the engine's own estimate has time in hand, which a line drawn here has not)
    if (!walks.every(answered) && !st.walked && isGuessed(st)) return void current.retry();
    Object.assign(st, {
      lines: nextLines,
      walks,
      floors,
      _modelDrawn: modelDrawn,
      ...(setKante && { kanteWalk: walks.every((w) => !w.approx) }),
    });
    if (st.walked) rerouteTimes(st);
    else timeWalk(st, walks, journey.steps);
    queueSheet(true);
    (walks.every(answered) ? current.done : current.retry)();
  };
  if (plan)
    return task(stationWalk(st, plan, first), (res) => {
      if (!current()) return;
      if (!res) return void current.done();
      commit(res.lines, res.walks, res.floors, !res.street, !!res.street);
      const drawn = st.lines;
      if (!st._modelDrawn || drawn !== res.lines) return;
      task(layWalk(st, plan), (laid) => {
        if (!laid || st.walkRev !== rev || st.lines !== drawn || !journey.steps.includes(st)) return;
        Object.assign(st, laid);
        // (a part on the street without an answer is asked for again)
        (laid.walks.every(answered) ? current.done : current.retry)();
        queueSheet(true);
      });
    });
  if (first) return void current.done();
  const re = st.walked ? rerouteAsk(st) : null;
  if (st.walked && !re) return void current.retry();
  const limit = re ? re.limitS : st.type === 'change' && lines.length === 1 ? changeRoomS(st) : null;
  task(
    walkLines(st, lines, limit, re?.time),
    (res) =>
      current() &&
      commit(
        res.map((w) => w.coords),
        res,
        nonEmpty(res.flatMap((w) => w.floors || [])),
        false,
        true,
      ),
  );
}
export function refineWalks(id: number, onlyMoved?: boolean) {
  const task = walkTask(id);
  for (const st of journey.steps) {
    if (!isFoot(st)) continue;
    const sig = walkSig(st);
    if (onlyMoved && st._askFor === st.lines && st._askSig === sig) continue;
    if (onlyMoved && st._netFor === st.lines && st._netSig === sig) newWalkRev(st).done();
    else if (!st.lines?.length) newWalkRev(st);
    else refineStep(st, st.walked || st.reroute ? null : s3Plan(st, true), task);
  }
}
// A cached row must not lend a walk measured for the old platforms to a new journey.
function currentRow(conn: Journey) {
  const row = rowsOf.get(conn);
  if (row?.some((s) => s.type === 'ride' && s.s.live?.some((leg) => leg.trip)))
    KanteJourney.requay(row, () => rowsOf.delete(conn));
  return rowsOf.get(conn);
}
export function rowSteps(conn: Journey, destTitle: string): JourneyStep[] {
  if (conn === journey.conn && journey.steps.length) return journey.steps;
  const existing = currentRow(conn);
  if (existing) {
    applyLiveTimes(existing);
    return existing;
  }
  const own = rowsOf.set(conn, buildSteps(conn, destTitle)).get(conn)!,
    options = journey.options;
  for (const st of own) {
    const plan = isFoot(st) && st.lines?.length ? s3Plan(st) : null;
    if (plan)
      void stationWalk(st as FootStep, plan, true).then((res) => {
        if (!res || rowsOf.get(conn) !== own) return;
        if (journey.options !== options) return void rowsOf.delete(conn); // (built anew, and timed, when shown again)
        Object.assign(st, { lines: res.lines, walks: res.walks, floors: res.floors, _rowTimed: true });
        timeWalk(st as FootStep, res.walks, own);
        rowsQueued ||= requestAnimationFrame(() => {
          rowsQueued = 0;
          refreshList();
        });
      });
  }
  return own;
}
export function rowTimesInto(conn: Journey, steps: JourneyStep[]) {
  const row = currentRow(conn);
  if (!row || row.length !== steps.length) return;
  steps.forEach((st, k) => {
    const r = row[k],
      t0 = st.t1 != null && r.t0 != null && r.t1 != null ? st.t1 - (r.t1 - r.t0) : r.t0; // its time, not its start: the row may be moved by older live times
    if (isFoot(st) && r.type === st.type && r._rowTimed)
      Object.assign(
        st,
        { walkS: r.walkS, walkEst: r.walkEst },
        st.type === 'change' && r.type === 'change'
          ? { walkMin: r.walkMin }
          : st.type === 'walk' && r.type === 'walk'
            ? { min: r.min, ...(!st.final && { t0 }) }
            : {},
      );
  });
  applyLiveTimes(steps);
}
export function refineJourney(id: number) {
  const task = walkTask(id);
  SLOTS.emit('journey.planned', { req: id, steps: journey.steps });
  for (const st of journey.steps)
    if (isFoot(st)) refineStep(st, st.lines?.length && !st.reroute && !st.walked ? s3Plan(st, true) : null, task);
}
export function endJourney(keepPlan?: boolean) {
  const had = !!journey.dest,
    keep = keepPlan === true;
  planClosed(keep);
  foregroundPlan.cancel();
  journey.req++;
  forgetStationWalks();
  SLOTS.forget('journey.planned');
  if (document.body.classList.contains('journey-mode')) {
    dismissSheet(jHead.closest('section')!, () => {
      for (const el of [jHead, jBody]) el.replaceChildren();
      jBody.style.paddingBottom = '';
    });
    dismissSheet(jFoot, () => jFoot.replaceChildren());
    document.body.classList.remove('journey-mode');
  }
  cancelSheetDrag();
  sheetOverSearch(false);
  setFollowing(false);
  for (const t of [journey.progressTimer, journey.liveTimer]) clearInterval(t!);
  Object.assign(journey, {
    conn: null,
    dest: null,
    origin: null,
    shared: null,
    options: null,
    join: null,
    list: false,
    more: null,
    steps: [],
  });
  for (const fn of [vehUpdate, refreshOverlays]) fn();
  tracking.track = null;
  Object.assign(sheet, { focus: null, msg: '', retry: false, headKey: '', y: window.innerHeight });
  for (const m of [nowMarker, vehMarker, destMarker, pinMenu, ...(!keep ? [startMarker] : [])]) m.remove();
  closeTimeSheet();
  setRoute([]);
  SLOTS.render('journey.changed', (fn) => fn());
  for (const fn of [placeUserDot, clearPlacePins]) fn();
  armPin(null);
  setField('to', '');
  Object.assign(searchState, {
    results: [],
    partial: false,
    last: null,
    ...(!keep && { tripStart: null, field: 'to' as const }),
  });
  updateWhenChip();
  if (had) SLOTS.render('journey.ended', (fn) => fn());
  if (!keep) {
    journey.query = { mode: 'dep', date: '', time: '' };
    setField('from', '');
    setVia(null, false);
  }
  for (const fn of [render, dropPadding]) fn();
  if (keep) return;
  blurSearch();
  setPlanOpen(false);
  if (had) homeView.returning = true;
}
