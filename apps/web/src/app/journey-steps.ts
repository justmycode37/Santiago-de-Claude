import { journeyRules as timelineRules } from '../plan-flow.ts';
import * as Follow from '../follow-wire.ts';
import { AIMED, hasForecast, kDur, kDurExact, type ChangeSpare, type StopTime } from './journey-notes.ts';
import { cumKm, distKm, pointAtKm, splitAtKm, lngLat } from '../geo.ts';
import type { RoutedWalk } from './routing.ts';
import { journey, tracking, type JourneyDest } from './state.ts';
import { SETTINGS } from '../settings.ts';
import { viasOf, type JourneyVia } from '../shared-journey.ts';
import { KANTE, type KanteFloorChange, type KanteWalkDir } from '../engine.ts';
import { categoryMode as modeOf, routeColors } from '../line-colors.ts';
import { lineColor, lineLabel, lineVars, type LineLike, type LineMode } from './line-ui.ts';
export { lineColor, lineLabel, lineVars, type LineLike, type LineMode };
import { lookIs13 } from '../shell/look.ts';
import {
  KanteJourney,
  walkLeg,
  type Journey,
  type JourneyPart,
  type JourneyPlatformAt,
  type JourneyRide,
} from '../engine-journey.ts';
import { routed, walkParts } from '../engine-walk.ts';
import { ll, lls, type StopCall, type Walk } from '../kante-api.ts';
import { engineNow, nowMs } from '../now.ts';
import { delayMinutes, swissDayLabel, swissHm } from '../swiss-time.ts';
import { toldOf } from '../told.ts';

export const nounOf = (mode: LineMode) =>
  mode === 'train' || mode === 'cable' ? 'Platform' : mode === 'boat' ? 'Pier' : 'Bay';
export const platformWord = (j: LineLike) => nounOf(modeOf(j.category));
const platformOf = (stop: StopCall) => (stop.quay?.label || '') + (stop.quay?.sectors || '') || '–';
const levelShort = (l: number) => (l < 0 ? `−${-l}` : String(l));
/** How far along the ride's line each stop is. Without a known way the line has one point for each stop. */
export function stopKms(st: JourneyRideStep): number[] {
  if (st._kmFor !== st.path) {
    const cum = cumKm(st.path);
    st._kmFor = st.path;
    st._kms = st.stops.map((_, k) => cum[st.pathIdx?.[k] ?? k] ?? cum.at(-1) ?? 0);
  }
  return st._kms!;
}

export { hasForecast, kDur, kDurExact, modeOf, type StopTime };
export interface JourneyDirection {
  kind: KanteWalkDir['kind'] | 'arrive';
  connector?: string;
  text: string;
  name?: string;
  coords?: LngLat[] | null;
  from?: number;
  to?: number;
}
export interface WalkedPiece {
  coords: LngLat[];
  guess: boolean;
  levels?: number[];
}
type Without<K extends string> = { [P in K]?: undefined };
type FootKeys = 'lines' | 'walks' | 'floors' | 'walkS' | 'engineWalks' | 'walked' | 'reroute';
type WalkKeys = 'min' | 'toName' | 'final' | 'via' | 'board' | 'alight';
type ChangeKeys = 'prev' | 'walkMin' | 'points';
type RideKeys = 's' | 'path' | 'stops' | 'depLL' | 'arrLL' | 'depAt' | 'arrAt';
type ArriveKeys = 'destTitle' | 'time' | 'end';
interface JourneyStepBase {
  /** All that the rules say of it. What follows are the same things as the page shows them. */
  laid: Follow.Stage;
  prevRide?: JourneyRideStep;
  nextRide?: JourneyRideStep;
  _line?: LngLat[];
  _lv?: number;
  _dirs?: JourneyDirection[];
  _dirsV?: number;
  /** The line that is drawn, as it came. */
  _lies?: string;
  _by?: StepWay;
}
interface JourneyFootStep extends JourneyStepBase {
  t0: number | null;
  t1: number | null;
  lines: LngLat[][];
  walks?: RoutedWalk[];
  floors?: KanteFloorChange[] | null;
  walkS?: number;
  walkEst?: boolean;
  /** A platform changed: the way between the two is another one than planned. */
  newWay?: boolean;
  engineWalks?: Walk[];
  toLL?: LngLat;
  walked?: WalkedPiece[];
  reroute?: { eta: number; sPerM: number };
  /** Where it led (`laid.ends`) when its way was asked for last. */
  asked?: string;
}
export interface JourneyWalkStep extends JourneyFootStep, Without<ChangeKeys | RideKeys | ArriveKeys> {
  type: 'walk';
  via?: 'to' | 'from';
  min: number;
  toName: string;
  final?: boolean;
  next?: JourneyRide;
  board?: LngLat | null;
  from?: JourneyRide | null;
  alight?: LngLat | null;
}
export interface JourneyChangeStep extends JourneyFootStep, Without<WalkKeys | 'from' | RideKeys | ArriveKeys> {
  type: 'change';
  prev: JourneyRide;
  next: JourneyRide;
  walkMin: number;
  points: [off: LngLat | null, on: LngLat | null];
}
export interface JourneyRideStep
  extends JourneyStepBase,
    Without<WalkKeys | 'from' | 'next' | ChangeKeys | FootKeys | ArriveKeys> {
  type: 'ride';
  t0: number | null;
  t1: number | null;
  s: JourneyRide;
  path: LngLat[];
  stops: LngLat[];
  depLL: LngLat | null;
  arrLL: LngLat | null;
  depAt: JourneyPlatformAt;
  arrAt: JourneyPlatformAt;
  _kms?: number[];
  _kmFor?: LngLat[];
  /** The place of each stop in the line. */
  pathIdx?: number[];
}
export interface JourneyArriveStep
  extends JourneyStepBase,
    Without<'t0' | 't1' | WalkKeys | 'prev' | 'next' | ChangeKeys | FootKeys | RideKeys> {
  type: 'arrive';
  destTitle: string;
  time: number | null | undefined;
  from: JourneyRide | null;
  end: LngLat | null;
}
export type JourneyStep = JourneyWalkStep | JourneyChangeStep | JourneyRideStep | JourneyArriveStep;

const ms = (t: number | null | undefined) => (t != null ? t * 1000 : null);
const MODE_ICON = {
  train:
    '<path d="M7 3h10a3 3 0 0 1 3 3v8a3 3 0 0 1-3 3H7a3 3 0 0 1-3-3V6a3 3 0 0 1 3-3zM4 10h16M8 17l-2 4M16 17l2 4M8.5 13.5h.01M15.5 13.5h.01"/>',
  tram: '<path d="M7 6h10a2 2 0 0 1 2 2v8a2 2 0 0 1-2 2H7a2 2 0 0 1-2-2V8a2 2 0 0 1 2-2zM9 2.5h6M12 2.5V6M5 12h14M8 18l-2 3M16 18l2 3"/>',
  bus: '<path d="M6 3h12a2 2 0 0 1 2 2v12H4V5a2 2 0 0 1 2-2zM4 11h16M7 17v3M17 17v3"/>',
  boat: '<path d="M3 15l2 5h14l2-5zM6 15V9h12v6M12 5v4"/>',
  cable: '<path d="M3 4l18 4M12 6v4M7 10h10v8H7zM7 14h10"/>',
  walk: '<circle cx="13" cy="4.2" r="1.9"/><path d="M10.5 21l1.5-5.5 2.5 2.5v3M8.5 12.5l2.5-4.5 3 1 2 3.5M12 15.5l-1.2-6.5"/>',
  pin: '<path d="M12 21s-6.5-6-6.5-11a6.5 6.5 0 0 1 13 0c0 5-6.5 11-6.5 11z"/><circle cx="12" cy="10" r="2.3"/>',
  change: '<path d="M4 8h14l-3.5-3.5M20 16H6l3.5 3.5"/>',
  arrow: '<path d="M5 12h14M13 6l6 6-6 6"/>',
  up: '<path d="M12 19V5M6 11l6-6 6 6"/>',
  chevron: '<path d="M9 6l6 6-6 6"/>',
  check: '<path d="M5 12.5l4.5 4.5L19 7.5"/>',
  left: '<path d="M9 14L4 9l5-5"/><path d="M4 9h10a6 6 0 0 1 6 6v5"/>',
  right: '<path d="M15 14l5-5-5-5"/><path d="M20 9H10a6 6 0 0 0-6 6v5"/>',
  straight: '<path d="M12 20V4M6 10l6-6 6 6"/>',
  stairs: '<path d="M4 20h5v-5h5v-5h5V5"/>',
};
export const icon = (name: keyof typeof MODE_ICON) =>
  `<svg viewBox="0 0 24 24" aria-hidden="true">${MODE_ICON[name]}</svg>`;
export const fmtTime = (iso: string | number | null | undefined, t = iso ? new Date(iso).getTime() : NaN) =>
  Number.isFinite(t) ? swissHm(t) : '--:--';
export const dayLabel = (iso: string | number) => swissDayLabel(new Date(iso).getTime(), nowMs());
export const stopName = (c: StopCall) => c.quay?.stationName || '',
  stopUic = (c: StopCall) => KANTE?.uicOf(c.quay?.stationId, c.quay?.sloid, c.quay?.id) || c.quay?.stationId || '';
export const planMs = (c: StopCall | null | undefined, which: StopTime) => ms(c ? (c[AIMED[which]] ?? c[which]) : null);
export const liveMs = (c: StopCall | null | undefined, which: StopTime) => ms(c?.[which]);
export const lateMin = (c: StopCall | null | undefined, which: StopTime) =>
  c && hasForecast(c, which) ? delayMinutes(c[which]!, c[AIMED[which]]!) : 0;
export const isRide = (p: JourneyPart | null | undefined): p is JourneyRide => p?.type === 'ride';
/** When one of its trains gets there: with a train change one sits through, each ends where the next begins. */
export const legEnd = (s: JourneyRide, n: number) => {
  const to = s.legs[n].to!,
    known = s.live?.[n]?.trip?.calls?.find((c) => c.seq === to.seq);
  return n === s.legs.length - 1 ? liveMs(s.to, 'arr') || 0 : (known?.arr ?? to.arr ?? 0) * 1000;
};
/** Planned from on board: it starts on the vehicle you are on. */
export const isOnboard = (conn: Journey | null | undefined) => !!conn?.parts.find(isRide)?.legs[0].onboard;
/** The trip's vias at this step. */
export const viasAt = (st: JourneyStep): JourneyVia[] => {
  const vias = viasOf(journey.via);
  return st.laid.vias.length ? st.laid.vias.flatMap(({ n }) => vias.at(-n) ?? []) : vias.slice(0, 1);
};
export const endOfTrip = (d: Pick<JourneyDest, 'title' | 'lngLat' | 'kanteId'>) => ({
  title: d.title,
  id: d.kanteId,
  point: d.lngLat && { lat: d.lngLat[1], lon: d.lngLat[0] },
});

export interface WalkEnd {
  gps?: boolean;
  platform?: boolean;
  level?: number | null;
  ref?: string | null;
  quay?: string;
  exact?: boolean;
}
const quayOf = (c: StopCall | undefined): WalkEnd => (c?.quay?.id ? { quay: c.quay.id } : {});
/** The platforms that the walk of a step leads from and to. */
export const walkEnds = (st: JourneyStep): [WalkEnd, WalkEnd] => [
  st.walked ? {} : quayOf(st.prevRide?.s.to),
  quayOf(st.nextRide?.s.from),
];

// MARK: The steps as the rules lay them out

/** A way of a step that was asked for after the plan was made: as the rules are told of it, and with what the page says of it. */
export interface StepWay {
  told: Follow.WayTold;
  walks: RoutedWalk[];
  floors: KanteFloorChange[] | null;
}
interface Plan {
  conn: Journey;
  title: string;
  vias: JourneyVia[];
  wishes: Follow.Wish[];
  ways: StepWay[];
  told?: Follow.Told;
  /** Counts what `told` has been. */
  version: number;
  /** What the lines are of. */
  drawn?: Follow.Told;
  laid: Follow.Laid;
}
const PLANS = new WeakMap<readonly JourneyStep[], Plan>();
export const laidOf = (steps: readonly JourneyStep[]) => PLANS.get(steps)?.laid;
export const waysOf = (steps: readonly JourneyStep[]) => PLANS.get(steps)?.ways ?? [];

type Parts = Record<string, unknown>;
const isSame = (a: unknown, b: unknown, depth: number): boolean =>
  a === b ||
  (!!depth &&
    !!a &&
    !!b &&
    typeof a === 'object' &&
    typeof b === 'object' &&
    Object.keys(a).length === Object.keys(b).length &&
    Object.entries(a).every(([k, v]) => isSame(v, (b as Parts)[k], depth - 1)));
function told(plan: Plan): Follow.Told {
  const now = {
    ...toldOf(plan.conn),
    ways: plan.ways.map((w) => w.told),
    vias: plan.wishes,
    marginS: (SETTINGS.prefs?.().extraChangeMin || 0) * 60,
    pace: KanteJourney.options().walkSpeed,
    origin: journey.from,
    destination: plan.title,
  };
  if (!isSame(plan.told, now, 3)) [plan.told, plan.version] = [now, plan.version + 1];
  return plan.told!;
}
/** What the rules are told of these steps, and a number that is another one once that is something else. */
export function toldSteps(steps: readonly JourneyStep[]) {
  const plan = PLANS.get(steps);
  return plan ? { trip: told(plan), version: plan.version } : null;
}
const lay = (plan: Plan, bare: boolean) =>
  Follow.lay(timelineRules(), { trip: told(plan), now: nowMs() / 1000, engineNow: engineNow(), bare });
/** The steps as they are by now, where nobody follows them. */
export function layAgain(steps: JourneyStep[]) {
  const plan = PLANS.get(steps),
    laid = plan && lay(plan, told(plan) === plan.drawn);
  if (laid) takeLaid(steps, laid);
}
/** Shows the steps as they are laid out now. Whether one of them lies elsewhere than before. */
export function takeLaid(steps: JourneyStep[], laid: Follow.Laid): boolean {
  const plan = PLANS.get(steps)!,
    lines = plan.drawn === plan.told ? null : (laid.lines ?? lay(plan, false)?.lines);
  let moved = false;
  plan.laid = laid;
  steps.forEach((st, i) => (st.laid = laid.steps[i]));
  if (lines) {
    steps.forEach((st, i) => {
      const line = lines[i],
        { way, lost } = st.laid,
        by = way == null ? undefined : plan.ways[way],
        lies = JSON.stringify([line, lost, st.type === 'ride' && [st.s.from.quay, st.s.to.quay]]);
      if (lies === st._lies && by === st._by) return;
      [st._lies, st._by] = [lies, by];
      if (st.type === 'ride') drawRide(st, line);
      else if (st.type !== 'arrive')
        drawWalk(st, line, by, by ?? plan.ways.findLast((w) => w.told.step === i && w.told.walked));
      moved = true;
    });
    for (const st of steps) st.type !== 'ride' && join(st, steps);
    plan.drawn = plan.told;
  }
  for (const st of steps) time(st);
  return moved;
}
function drawRide(st: JourneyRideStep, { path: way, stopAt, hasWay }: Follow.Shape) {
  const { s } = st,
    path = lls(way);
  Object.assign(st, {
    path,
    pathIdx: stopAt,
    // (its stops are beside the way of the vehicle)
    stops: hasWay ? s.stops.map((c, k) => (c.quay?.pos ? ll(c.quay.pos) : path[stopAt[k]])) : path,
    depLL: path[0] ?? null,
    arrLL: path.at(-1) ?? null,
    depAt: KanteJourney.at(s, 0),
    arrAt: KanteJourney.at(s, s.stops.length - 1),
  });
}
/** `by`: the way that it goes by, if it is another one than planned. `from`: the one that began where they were. */
function drawWalk(st: JourneyWalkStep | JourneyChangeStep, line: Follow.Shape, by?: StepWay, from?: StepWay) {
  const all = lls(line.path),
    lines = line.breaks.map((a, k) => all.slice(a, line.breaks[k + 1]));
  const planned = (w: Walk, k: number): RoutedWalk => {
    const of = routed(w);
    if (of && !of.approx) return walkParts(w).walks[0];
    return of
      ? { ...of, coords: lines[k] }
      : { coords: lines[k], steps: null, dist: w.distanceM, approx: true, walkS: w.durationS };
  };
  const walks = by ? by.walks : st.laid.lost || !st.engineWalks?.length ? undefined : st.engineWalks.map(planned);
  Object.assign(st, {
    // (the points of what the page says of a way are those of its line)
    lines: walks?.map((w) => w.coords) ?? lines,
    walks,
    floors: by ? by.floors : walks && st.laid.routed ? st.engineWalks!.flatMap((w) => walkParts(w).floors) : undefined,
    walked: from?.told.walked?.map(({ points, ...pc }) => ({ ...pc, coords: points.map(lngLat) })),
    toLL: st.laid.goal && lngLat(st.laid.goal),
  });
}
/** Where the rides before and after it are boarded and left. */
function join(st: Exclude<JourneyStep, JourneyRideStep>, steps: readonly JourneyStep[]) {
  const at = (ride: JourneyRide | null | undefined) =>
    steps.find((x): x is JourneyRideStep => x.type === 'ride' && x.s === ride);
  if (st.type === 'change') st.points = [at(st.prev)?.arrLL ?? null, at(st.next)?.depLL ?? null];
  else if (st.type === 'arrive') st.end = at(st.from)?.arrLL ?? null;
  else if (st.next) st.board = at(st.next)?.depLL ?? null;
  else st.alight = at(st.from)?.arrLL ?? null;
}
function time(st: JourneyStep) {
  const { t0, t1, walkS, minutes, estimated, newWay, eta, rate } = st.laid;
  if (st.type === 'arrive') return void (st.time = ms(t1));
  Object.assign(st, { t0: ms(t0), t1: ms(t1) });
  if (st.type === 'ride') return;
  Object.assign(st, st.type === 'change' ? { walkMin: minutes } : { min: minutes }, {
    walkS: walkS ?? undefined,
    walkEst: estimated || newWay,
    newWay,
    reroute: eta != null && rate != null ? { eta: eta * 1000, sPerM: rate } : undefined,
  });
}
/** `ways`: what was asked for since the plan was made, where the same journey was shown before. */
export function buildSteps(conn: Journey, destTitle: string, ways: readonly StepWay[] = []): JourneyStep[] {
  const vias = viasOf(journey.options?.via ?? journey.via),
    wishes = vias.map((v) => ({ place: endOfTrip(v), stayS: v.stayS })),
    plan = { conn, title: destTitle, vias, wishes, ways: [...ways], version: 0 } as unknown as Plan,
    laid = lay(plan, false);
  if (!laid) return [];
  const all = conn.parts.filter(isRide),
    rides = all.map((s) => ({ type: 'ride', s }) as JourneyRideStep),
    ride = (n: number | null) => (n == null ? null : all[n]);
  const steps = laid.steps.map((row): JourneyStep => {
    const base = {
      ...{ laid: row, prevRide: rides[row.prevRide ?? -1], nextRide: rides[row.nextRide ?? -1] },
      ...(row.legs.length && row.ride == null && { engineWalks: row.legs.map((k) => walkLeg(conn.legs[k])!) }),
    };
    switch (row.kind) {
      case 'ride':
        return Object.assign(rides[row.ride!], base);
      case 'arrive':
        return { ...base, type: 'arrive', destTitle, from: ride(row.from) } as JourneyArriveStep;
      case 'change':
        return { ...base, type: 'change', prev: ride(row.from), next: ride(row.next) } as JourneyChangeStep;
      case 'walk': {
        const next = ride(row.next),
          n = row.vias[0]?.n ?? 1,
          via = row.via === 'to' && (viasOf(journey.via).at(-n) ?? vias.at(-n));
        return {
          ...base,
          type: 'walk',
          toName:
            row.via === 'to'
              ? (via && via.title) || base.engineWalks?.at(-1)?.to?.name || 'Via'
              : next
                ? stopName(next.from)
                : destTitle,
          ...(row.via && { via: row.via }),
          ...(row.finalWalk && { final: true }),
          ...(next ? { next } : { from: ride(row.from) }),
        } as JourneyWalkStep;
      }
    }
  });
  PLANS.set(steps, plan);
  takeLaid(steps, laid);
  return steps;
}
/** What came of asking for the way of step `i` once more: a way in place of those it had, or none (`walks`). */
export function addWay(
  steps: readonly JourneyStep[],
  told: Follow.WayTold,
  walks?: RoutedWalk[],
  floors?: KanteFloorChange[],
) {
  const plan = PLANS.get(steps);
  if (!plan) return;
  const isFailed = (w: StepWay) => !w.walks.length;
  plan.ways = plan.ways.filter((w) => w.told.step !== told.step || (!walks && !isFailed(w)));
  plan.ways.push({ told, walks: walks ?? [], floors: floors?.length ? floors : null });
}

export const startOf = (steps: readonly JourneyStep[], conn: Journey) => ms(laidOf(steps)?.start) ?? conn.t0;
export const endOf = (steps: readonly JourneyStep[], conn: Journey) => ms(laidOf(steps)?.end) ?? conn.t1;
/** How many minutes later than in the timetable it arrives: its last ride, only by a forecast. Not against `conn.t1`: that is the engine's time, and
 *  the walk to the door is measured again on our own paths; a delay known when it was planned is in it already. */
export const arrivesLate = (steps: readonly JourneyStep[]) =>
  Math.max(0, lateMin(steps.findLast((st): st is JourneyRideStep => st.type === 'ride')?.s.to, 'arr'));
export const journeyStart = () => startOf(journey.steps, journey.conn!),
  journeyEnd = () => endOf(journey.steps, journey.conn!);
function spareFrom(s: number, est: boolean, asPlanned: boolean, level: ChangeSpare['level']) {
  const extra = SETTINGS.prefs?.().extraChangeMin || 0,
    short = extra > 0 && s < extra * 60;
  const text =
    s < 0 && asPlanned
      ? 'Tight connection'
      : !est
        ? `${kDurExact(s)} to spare`
        : s < 60
          ? 'Less than a minute to spare'
          : `About ${kDur(Math.floor(s / 60) * 60)} to spare`;
  return { s, level, extra, short, est, easy: level === 'ok' && !short && !est, text };
}
const levelOf = (m: Follow.Margin | null) => (m?.level || null) as ChangeSpare['level'];
export function spareOf(st: JourneyChangeStep) {
  const { spare: m } = st.laid,
    s = m?.spare ?? null;
  return spareFrom(s ?? 0, !!st.walkEst || s == null, !!m?.stands, levelOf(m));
}
/** What is left at the ride that a walk to or from a via leads to. */
export function viaSpareOf(st: JourneyStep) {
  const { spare: m } = st.laid;
  return st.type !== 'walk' || m?.spare == null ? null : spareFrom(m.spare, !!st.walkEst, false, levelOf(m));
}
export const stepCoords = (st: JourneyStep) => [
  ...(st.lines || []).flat(),
  ...(st.path || []),
  ...((st.points?.filter(Boolean) as LngLat[]) || []),
  ...(st.board ? [st.board] : []),
  ...(st.alight ? [st.alight] : []),
  ...(st.type === 'arrive'
    ? [...((c) => (c ? [c] : []))(tracking.hooks?.destCoord?.() ?? null), ...(st.end ? [st.end] : [])]
    : []),
];
export const splitLine = (
  cs: LngLat[],
  frac: number,
  cum = cumKm(cs),
  total = cum.at(-1)!,
): [LngLat[], LngLat[], LngLat] =>
  cs.length < 2 || !(frac * total <= total) ? [cs, [cs.at(-1)!], cs.at(-1)!] : splitAtKm(cs, cum, frac * total);
const pointAlong = (cs: LngLat[], km: number, cum = cs.length > 1 ? cumKm(cs) : null): LngLat | undefined =>
  !cum
    ? cs?.[0]
    : pointAtKm(cs, cum, km >= 0 ? Math.min(km, cum.at(-1)! / 2) : Math.max(cum.at(-1)! / 2, cum.at(-1)! + km));
export function levelChange(
  st: JourneyStep,
): { from: number; to: number; at: LngLat | null | undefined; text: string } | null {
  if (st.type !== 'walk' && st.type !== 'change') return null;
  const walk = (st.lines || []).flat(),
    toRide = st.type === 'walk' && !st.final && st.via !== 'to';
  const from = toRide || st.walked ? 0 : (st.prevRide?.arrAt?.edge?.level ?? 0),
    to = st.type === 'walk' && !toRide ? 0 : (st.nextRide?.depAt?.edge?.level ?? 0);
  const at =
    st.type === 'change'
      ? walk.length > 1
        ? splitLine(walk, 0.5)[2]
        : st.points[1]
      : pointAlong(walk, toRide ? -0.03 : 0.03);
  return from === to
    ? null
    : {
        from,
        to,
        at,
        text: `Go ${to < from ? 'down' : 'up'} to ${to === 0 ? 'street level' : 'level ' + levelShort(to)}`,
      };
}
export const colorsOnMap = (color: string) => routeColors(color, lookIs13());
/** A word drawn on the map, where nothing translates it afterwards (the new look). */
export const inWords = (word: string) => {
  let said = word;
  if (lookIs13())
    window.APP_LANG?.say(word, (t) => {
      said = t;
    });
  return said;
};
export const routedSpan = (
  w: RoutedWalk,
  n: number,
  a = w.approxTo != null && w.approxTo < n - 1 ? w.approxTo : 0,
): [number, number] => [a, w.approxFrom != null && w.approxFrom >= a ? w.approxFrom : n - 1];
/** What the map writes beside a platform, and what a screen reader says where a walk changes its level. */
export const mapWords = () => ({
  platform: inWords('Platform'),
  bay: inWords('Bay'),
  pier: inWords('Pier'),
  stairs: inWords('Stairs'),
  escalator: inWords('Escalator'),
  lift: inWords('Lift'),
  ramp: inWords('Ramp'),
  up: '{way}, ' + inWords('up to level {a}').replace('{a}', '{level}'),
  down: '{way}, ' + inWords('down to level {a}').replace('{a}', '{level}'),
});
/** A leg of the journey for the map's engine (engine/rust/crates/map/src/transit): a ride is told as the planner's own records. */
export interface MapLeg {
  step: number;
  kind: 'walk' | 'ride' | 'friend';
  path?: LngLat[];
  [key: string]: unknown;
}
/** The journey as the map's engine takes it: it measures, cuts, colours and names the ways itself, and knows their tunnels. `storeysOf`: a station's levels and their metres over the street, where floors are drawn at their heights. */
export function routeLegs(steps: JourneyStep[], storeysOf?: (st: JourneyStep) => [level: number, z: number][]) {
  const legs: MapLeg[] = [];
  steps.forEach((st, step) => {
    for (const pc of st.walked || [])
      legs.push({ step, kind: 'walk', path: pc.coords, done: true, approx: !!pc.guess });
    const change = st.floors || st.walks?.some((w) => w?.approx) ? null : levelChange(st);
    const changes = change?.at
      ? [{ at: change.at, from: change.from, to: change.to, way: '' }]
      : st.floors?.map((m) => ({ at: m.at, from: m.from, to: m.to, way: m.connector ?? '' }));
    st.lines?.forEach((path, k) => {
      const w = st.walks?.[k];
      legs.push({
        step,
        kind: 'walk',
        path,
        approx: !w || !!w.approx,
        approxStart: w?.approxTo,
        approxEnd: w?.approxFrom,
        levels: w?.levels,
        storeys: w?.levels?.some((v) => v) ? storeysOf?.(st) : undefined,
        door: st.final ? w?.door?.ll : undefined,
        changes: k ? undefined : changes,
        covered: w?.covered?.flatMap((c) => {
          const a = c.from ?? path.indexOf(c.coords[0]);
          return a < 0 ? [] : [[a, c.to ?? a + c.coords.length - 1, c.kind === 'underpass']];
        }),
      });
    });
    if (st.type === 'ride') legs.push(rideLeg(st, step));
  });
  return legs;
}
function rideLeg(st: JourneyRideStep, step: number): MapLeg {
  const first = st.s.legs[0],
    { name, category, mode, operator } = first?.line ?? {};
  return {
    step,
    kind: 'ride',
    // (without a way of its own the engine leads it through the stops)
    path: st.path === st.stops ? undefined : st.path,
    color: lookIs13() ? undefined : parseInt(lineColor(st.s.line).bg.replace('#', ''), 16),
    ride: {
      legs: [{ line: { name, category, mode, operator }, headsign: first?.headsign, stayOnBoard: first?.stayOnBoard }],
      stops: st.stops.map(([lon, lat], i) => {
        const c = st.s.stops[i] ?? (i ? st.s.to : st.s.from);
        return {
          quay: {
            stationId: c.quay?.stationId,
            stationName: stopName(c),
            label: c.quay?.label || (!i ? st.depAt?.edge?.ref : ''),
            pos: { lonE7: Math.round(lon * 1e7), latE7: Math.round(lat * 1e7) },
          },
        };
      }),
    },
  };
}
export const footPieces = (st: JourneyStep): WalkedPiece[] =>
  (st.lines || []).flatMap((l, k) => {
    const w = st.walks?.[k];
    if (!w || w.approx) return [{ coords: l, guess: true }];
    const [a, b] = routedSpan(w, l.length);
    return (
      [
        [0, a, true],
        [a, b, false],
        [b, l.length - 1, true],
      ] as const
    )
      .filter(([x, y]) => y > x)
      .map(([x, y, guess]) => ({ coords: l.slice(x, y + 1), guess }));
  });
