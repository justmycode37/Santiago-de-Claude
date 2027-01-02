import { rulesNow } from '../rules.ts';
import { foregroundPlan } from '../plan-flow.ts';
import { sparesData } from '../util.ts';
import { dropRoom } from './map.ts';
import { painted } from './painted.ts';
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
  addWay,
  buildSteps,
  layAgain,
  walkEnds,
  waysOf,
  type JourneyChangeStep,
  type JourneyStep,
  type JourneyWalkStep,
  type WalkEnd,
} from './journey-steps.ts';
import { nowMarker, placeUserDot, vehMarker } from './tracking.ts';
import { latLon, lngLat } from '../geo.ts';
import { vehUpdate } from './live-vehicles.ts';
import { queueSheet, refreshList } from './sheet-content.ts';
import { cancelSheetDrag, dismissSheet, sheetOverSearch } from './sheet.ts';
import { link as stationLink } from '../station-wire.ts';
import { s3Plan, s3Prefs } from './station-walk.ts';
import { updateProgress } from './pill.ts';
import { homeView, journey, searchState, sheet } from './state.ts';
import { Station3D, stationRouter, type Station3DEndpoint } from '../station3d.ts';
import type { StationRouteResult } from '../station-route.ts';
import { KANTE, type KanteFloorChange, type KanteWalkDir } from '../engine.ts';
import { SLOTS } from '../extensions/slots.ts';
import { KanteJourney, type Journey } from '../engine-journey.ts';
import type * as Follow from '../follow-wire.ts';
import { coord, type Walk } from '../kante-api.ts';
import { walkWords } from '../told.ts';
import { follow } from './follow.ts';
import { nowMs } from '../now.ts';
import { planClosed } from './journey-nav.ts';
import type { Station3DTrain } from '../train-formation.ts';
import type { WalkFacts } from './journey-actions.ts';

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
export interface StationWalkPlan {
  key: string;
  from: Station3DEndpoint;
  to: Station3DEndpoint;
  board?: Station3DTrain | null;
  alight?: Station3DTrain | null;
}
type StationWalkParts = { walks: RoutedWalk[]; floors: KanteFloorChange[] };
type FootStep = JourneyWalkStep | JourneyChangeStep;
const stationWalks = new Map<string, Promise<StationWalkParts | null>>(),
  rowsOf = new WeakMap<Journey, JourneyStep[]>();
let rowsQueued = 0;
const answered = (w: RoutedWalk) => w.walkS != null;
export const forgetStationWalks = () => stationWalks.clear();
function cached<T>(map: Map<string, T>, max: number, key: string, make: () => T): T {
  if (map.has(key)) return map.get(key)!;
  if (map.size >= max) map.delete(map.keys().next().value!);
  return map.set(key, make()).get(key)!;
}
/** The engine's walk between two places. null: there is none, or nobody answered. */
async function askWalk(
  a: LngLat,
  b: LngLat,
  [from, to]: readonly [WalkEnd, WalkEnd],
  limitS?: number | null,
  time?: number,
): Promise<{ walk: Walk; routed: NonNullable<ReturnType<typeof KanteJourney.routed>> } | null> {
  const place = (p: LngLat, e: WalkEnd) => ({
    pos: coord(p),
    ...(e.quay && { quay: e.quay }),
    ...(e.exact && { exact: true }),
  });
  try {
    const walk = await KANTE.walk({
        from: place(a, from),
        to: place(b, to),
        options: KanteJourney.options(),
        ...(limitS != null && { limitS }),
        ...(time != null && { time }),
      }),
      routed = KanteJourney.routed(walk);
    return routed && { walk, routed };
  } catch {
    return null;
  }
}
export const routeWalk = async (a: LngLat, b: LngLat, ends?: readonly [WalkEnd, WalkEnd]): Promise<RoutedWalk> =>
  (await askWalk(a, b, ends ?? [{}, {}]))?.routed ?? { coords: [a, b], steps: null, dist: null, approx: true };
const walkPlaces = (st: FootStep) => [lngLat(st.laid.start!), lngLat(st.laid.goal!)] as const;
export function stationWalk(st: FootStep, plan: StationWalkPlan): Promise<StationWalkParts | null> {
  const key = JSON.stringify([
    plan.key,
    plan.from,
    plan.to,
    s3Prefs(st),
    st.type,
    st.type === 'walk' && !!st.final,
    walkPlaces(st),
    walkEnds(st),
  ]);
  return cached(stationWalks, 60, key, () => {
    const q = routeStationWalk(st, plan);
    q.then(
      (r) => r && !r.walks.every(answered) && stationWalks.delete(key),
      () => stationWalks.delete(key),
    );
    return q;
  });
}
/** The way of a step through a station by its own model. null: that knows none. */
async function routeStationWalk(st: FootStep, plan: StationWalkPlan): Promise<StationWalkParts | null> {
  const options = journey.options,
    places = walkPlaces(st),
    ends = walkEnds(st),
    model = await Station3D.loadData(plan.key).catch(() => null);
  if (model) await painted();
  if (model)
    await new Promise((done) =>
      document.hidden ? setTimeout(done, 0) : requestAnimationFrame(() => setTimeout(done, 0)),
    );
  // A late model must never route the old transfer under a new journey.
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
  if (!route || choice === 'closed' || choice === 'warning' || choice === 'empty') return null;
  const walks: RoutedWalk[] = [];
  const join = async (before: boolean) => {
    const point = places[before ? 0 : 1],
      edge = stationRouter()!.toLngLat(model!, before ? route.points[0] : route.points.at(-1)!),
      toPlace = !before && st.type === 'walk' && (!!st.final || st.via === 'to'),
      fromPlace = before && (!st.prevRide || st.via === 'from'),
      ride = (before ? plan.from : plan.to)?.ll,
      end = ends[before ? 0 : 1];
    const link = stationLink(rules, {
      before,
      platform: !!(before ? route.fromStop : route.toStop),
      place: before ? fromPlace : toPlace,
      engine: latLon(point),
      edge: latLon(edge),
      ride: latLon(ride),
    });
    if (!link.join) return;
    const outer: LngLat = [link.outer.lon, link.outer.lat],
      ref = link.exact ? { exact: true } : end;
    walks.push(
      await (before ? routeWalk(outer, edge, [ref, { exact: true }]) : routeWalk(edge, outer, [{ exact: true }, ref])),
    );
  };
  await join(true);
  if (journey.options !== options) return null;
  walks.push(insideWalk(plan.key, model!, route, !walks.length));
  await join(false);
  return { walks, floors: floorsOf(walks) };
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
async function layWalk(st: FootStep, plan: StationWalkPlan): Promise<StationWalkParts | null> {
  const { walks, lines } = st,
    at = walks?.findIndex((w) => w.inStation) ?? -1,
    prefs = s3Prefs(st);
  if (!walks || at < 0) return null;
  try {
    const model = window.STATION3D?.[plan.key];
    if (!model) return null;
    if (!window.STATION3D_SOLID?.[plan.key] && sparesData()) return null;
    const solid = await Station3D.loadSolid(plan.key);
    await stationRouter()!.shape(model, solid, plan.from, plan.to, prefs);
    const route = st.lines === lines && stationRouter()!.route(model, plan.from, plan.to, prefs);
    if (!route || !route.laid) return null;
    const within = insideWalk(plan.key, model, route, at === 0),
      laid = walks.map((w, k) => (k === at ? within : w));
    return { walks: laid, floors: floorsOf(laid) };
  } catch {
    return null;
  }
}
/** What came of asking for the way of a step (`Way`), told to the rules. */
function tellWay(steps: JourneyStep[], st: FootStep, ends: string, way: Partial<StationWalkParts> & { walk?: string }) {
  const { walk, walks, floors } = way,
    step = steps.indexOf(st),
    before = waysOf(steps).findLast((w) => w.told.step === step)?.told.walked;
  addWay(
    steps,
    {
      step,
      ends,
      walk,
      ...(!walk && walks && { station: true, lines: walks.map(ownLine) }),
      // (to another platform from where they were)
      ...(st.walked && { walked: before }),
    },
    walks,
    floors,
  );
  if (steps === journey.steps) follow();
  else layAgain(steps);
}
const ownLine = (w: RoutedWalk): Follow.OwnLine => ({
  points: w.coords.map(([lon, lat]) => [lat, lon]),
  levels: w.levels ?? [],
  metres: w.dist,
  seconds: w.walkS,
  approximate: !!w.approx,
  approxTo: w.approxTo,
  approxFrom: w.approxFrom,
  climbs: !!w.dirs?.some((d) => d.from != null),
});
/** Asks for the way of a step that the rules want another one of, or (`first`) that a station's model may know better. */
function refineStep(st: FootStep, steps: JourneyStep[], first: boolean, current: () => boolean, changed: () => void) {
  const { ends, due, room } = st.laid;
  if (ends == null || st.asked === ends || !(due || first)) return;
  const plan = st.lines.length && !st.walked ? s3Plan(st, true) : null,
    isOpen = steps === journey.steps;
  // (in the list a walk is asked for only where it may be quicker than planned)
  if (!plan && !(due && isOpen)) return;
  st.asked = ends;
  const isStill = () => current() && st.asked === ends;
  const tell = (way: Parameters<typeof tellWay>[3]) => {
    tellWay(steps, st, ends, way);
    // (without an answer it is asked for again, but not at once)
    if (!way.walks?.every(answered)) st.asked = undefined;
    else if (st.laid.due) refineStep(st, steps, false, current, changed);
    changed();
  };
  const onStreet = async () => {
    const got = await askWalk(
      ...walkPlaces(st),
      walkEnds(st),
      room,
      st.walked ? Math.floor(nowMs() / 1000) : undefined,
    );
    if (isStill()) tell(got ? { walk: walkWords(got.walk), walks: [got.routed], floors: got.routed.floors } : {});
  };
  if (!plan) return void onStreet();
  void stationWalk(st, plan).then(async (way) => {
    if (!isStill()) return;
    if (!way) return due && isOpen ? onStreet() : undefined;
    tell(way);
    if (!isOpen) return;
    const { walks } = st,
      laid = await layWalk(st, plan);
    if (laid && current() && st.walks === walks) tell(laid);
  });
}
const isFoot = (st: JourneyStep): st is FootStep => st.type === 'walk' || st.type === 'change';
function refine(id: number, first: boolean) {
  const steps = journey.steps,
    current = () => id === journey.req && steps === journey.steps;
  let scheduled = false;
  const changed = () => {
    queueSheet(true);
    if (scheduled) return;
    scheduled = true;
    requestAnimationFrame(() => {
      scheduled = false;
      if (!current()) return;
      journey.routeKey = '';
      updateProgress();
    });
  };
  for (const st of steps) {
    if (!isFoot(st)) continue;
    if (first) st.asked = undefined;
    refineStep(st, steps, first, current, changed);
  }
}
/** The walks that are other ones by what is known now. */
export const refineWalks = (id: number) => refine(id, false);
/** The steps of a journey in the list, or of the one that is open. */
export function rowSteps(conn: Journey, destTitle: string): JourneyStep[] {
  if (conn === journey.conn && journey.steps.length) return journey.steps;
  const existing = rowsOf.get(conn),
    steps = existing ?? buildSteps(conn, destTitle),
    options = journey.options;
  if (existing) layAgain(existing);
  else rowsOf.set(conn, steps);
  const current = () => {
      if (journey.options !== options) rowsOf.delete(conn); // (built anew, and timed, when shown again)
      return rowsOf.get(conn) === steps;
    },
    changed = () => {
      rowsQueued ||= requestAnimationFrame(() => {
        rowsQueued = 0;
        refreshList();
      });
    };
  for (const st of steps) if (isFoot(st)) refineStep(st, steps, !existing, current, changed);
  return steps;
}
/** The steps of a journey that is opened, by the ways that its row in the list has found. */
export const openSteps = (conn: Journey, destTitle: string) =>
  buildSteps(conn, destTitle, waysOf(rowsOf.get(conn) ?? []));
export function refineJourney(id: number) {
  SLOTS.emit('journey.planned', { req: id, steps: journey.steps });
  refine(id, true);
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
  for (const t of [journey.progressTimer, journey.mapTimer]) clearInterval(t!);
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
  follow();
  Object.assign(sheet, { focus: null, msg: '', retry: false, headKey: '', y: window.innerHeight });
  for (const m of [nowMarker, vehMarker, pinMenu]) m.remove();
  destMarker.show(null);
  if (!keep) startMarker.show(null);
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
  for (const fn of [render, dropRoom]) fn();
  if (keep) return;
  blurSearch();
  setPlanOpen(false);
  if (had) homeView.returning = true;
}
