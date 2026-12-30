import { journeyRules as timelineRules } from '../plan-flow.ts';
import * as Timeline from '../timeline-wire.ts';
import { splitPlatform } from '../station-identity.ts';
import {
  AIMED,
  hasForecast,
  measuredChange,
  kDur,
  kDurExact,
  type ChangeSpare,
  type StopTime,
} from './journey-notes.ts';
import { platformKey } from '../util.ts';
import { cumKm, cumOf, distKm, lengthKm, pointAtKm, projectOnSeg, rideStopLabel, splitAtKm, stopZoom } from '../geo.ts';
import type { RoutedWalk, WalkEnd } from './routing.ts';
import { journey, searchState, tracking, type JourneyDest } from './state.ts';
import { SETTINGS } from '../settings.ts';
import { viasOf, type JourneyVia } from '../shared-journey.ts';
import { KANTE, type KanteFloorChange, type KanteWalkDir } from '../engine.ts';
import { categoryMode as modeOf, routeColors } from '../line-colors.ts';
import { lineColor, lineLabel, lineVars, type LineLike, type LineMode } from './line-ui.ts';
export { lineColor, lineLabel, lineVars, type LineLike, type LineMode };
import { lookIs13 } from '../shell/look.ts';
import {
  KanteJourney,
  stationOf,
  walkInput,
  type Journey,
  type JourneyPart,
  type JourneyPlatformAt,
  type JourneyRide,
  type JourneyWalk,
} from '../engine-journey.ts';
import { WalkKind, ll, type Quay, type StopCall } from '../kante-api.ts';
import { saidChange, saidLeaveBy, saidWith } from '../said.ts';
import { tunnelPieces } from '../live-lines.ts';
import type { RouteFeature, RouteFeatureProps } from './journey-map.ts';
import { nowMs } from '../now.ts';
import { delayMinutes, swissDayLabel, swissHm } from '../swiss-time.ts';

export const nounOf = (mode: LineMode) =>
  mode === 'train' || mode === 'cable' ? 'Platform' : mode === 'boat' ? 'Pier' : 'Bay';
export const platformWord = (j: LineLike) => nounOf(modeOf(j.category));
const platformOf = (stop: StopCall) => (stop.quay?.label || '') + (stop.quay?.sectors || '') || '–';
const levelShort = (l: number) => (l < 0 ? `−${-l}` : String(l));
export function stopKms(st: JourneyRideStep): number[] {
  if (st._kmFor === st.path) return st._kms!;
  const cs = st.path,
    cum = cumKm(cs);
  st._kmFor = cs;
  if (st.pathIdx?.length === st.stops.length && st.pathIdx.every((i) => i < cs.length))
    return (st._kms = st.pathIdx.map((i) => cum[i]));
  let j0 = 0;
  return (st._kms = st.stops.map((p) => {
    let best: { d: number; j: number; km: number } | null = null;
    for (let j = j0; j < cs.length - 1; j++) {
      const q = projectOnSeg(p, cs[j], cs[j + 1]);
      if (!best || q.d < best.d) best = { d: q.d, j, km: cum[j] + q.t * (cum[j + 1] - cum[j]) };
      if (q.d < 40) break;
    }
    if (best) j0 = best.j;
    return best ? best.km : cum.at(-1)!;
  }));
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
}
type Without<K extends string> = { [P in K]?: undefined };
type FootKeys = 'lines' | 'walks' | 'floors' | 'walkS' | 'kanteWalk' | 'engineWalks' | 'walked' | 'reroute';
type WalkKeys = 'min' | 'start' | 'toName' | 'final' | 'via' | 'board' | 'alight';
type ChangeKeys = 'prev' | 'walkMin' | 'points';
type RideKeys = 's' | 'path' | 'stops' | 'stopIdx' | 'depLL' | 'arrLL' | 'depAt' | 'arrAt';
type ArriveKeys = 'destTitle' | 'time' | 'end';
/** `n`: which via, counted from the last one (those behind you are dropped from the front). */
interface StepVia {
  n: number;
  k?: number;
  walk?: 'to' | 'from';
}
interface JourneyStepBase {
  /** The vias this step is at, in a journey planned through several of them; not set with one, which viaStep() looks for. */
  vias?: StepVia[];
  prevRide?: JourneyRideStep;
  nextRide?: JourneyRideStep;
  _line?: LngLat[];
  _lv?: number;
  _dirs?: JourneyDirection[];
  _dirsV?: number;
  got?: { at: number; ll: LngLat };
  seen?: number;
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
  kanteWalk?: boolean;
  engineWalks?: JourneyWalk[];
  ends?: [WalkEnd, WalkEnd][];
  walkRev?: number;
  _netFor?: LngLat[][];
  _netSig?: string;
  _netEnds?: string;
  _modelDrawn?: boolean;
  _askFor?: LngLat[][];
  _askSig?: string;
  _rowTimed?: boolean;
  toLL?: LngLat;
  walked?: WalkedPiece[];
  reroute?: { eta: number; sPerM: number };
}
export interface JourneyWalkStep extends JourneyFootStep, Without<ChangeKeys | RideKeys | ArriveKeys> {
  type: 'walk';
  via?: 'to' | 'from';
  min: number;
  start: number | null;
  toName: string;
  final?: boolean;
  next?: JourneyRide;
  board?: LngLat | null;
  from?: JourneyRide | null;
  alight?: LngLat | null;
  _liveShift?: number;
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
  stopIdx: number[];
  depLL: LngLat | null;
  arrLL: LngLat | null;
  depAt: JourneyPlatformAt;
  arrAt: JourneyPlatformAt;
  _kms?: number[];
  _kmFor?: LngLat[];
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
const eqPt = (a: LngLat, b: LngLat) => a[0] === b[0] && a[1] === b[1];
const sameStation = (q: Quay | null | undefined, c: StopCall | null | undefined) =>
  !!(q && c && q.stationId === c.quay?.stationId);
const platformEndOf = (pa: JourneyPlatformAt | null | undefined): WalkEnd => ({
  platform: true,
  ...(pa?.edge ? { level: pa.edge.level || 0, ref: platformKey(pa.edge.ref) || null } : {}),
  ...(pa?.quay ? { quay: pa.quay } : {}),
});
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
/** Planned from on board: it starts on the vehicle you are on. */
export const isOnboard = (conn: Journey | null | undefined) => !!conn?.parts.find(isRide)?.legs[0].onboard;
/** The trip's vias at this step (with one via: that one, wherever it is). */
export const viasAt = (st: JourneyStep): JourneyVia[] =>
  !st.vias ? viasOf(journey.via).slice(0, 1) : st.vias.flatMap(({ n }) => viasOf(journey.via).at(-n) ?? []);
export const viaStayAt = (st: JourneyChangeStep) => connection(st).stayS;
export const footEnd = (st: JourneyStep): LngLat | undefined => st.lines?.[st.lines.length - 1]?.at(-1);
export const AT_STOP_KM = 0.05,
  PLATFORM_KM = { train: 0.3, other: 0.1 };
/** Rides whose fixes went off along the line like a vehicle, still beside their first stop (`noteRolling()` in tracking.ts). */
export const rolling = new WeakSet<JourneyRide>();
/** How far along a ride's line its first stop goes: a train's platform is long. At most half way to the next stop. */
export function platformKm(st: JourneyRideStep, kms = stopKms(st), k0 = kms[0] || 0) {
  const long = modeOf(st.s.line.category) === 'train' ? PLATFORM_KM.train : PLATFORM_KM.other;
  return k0 + Math.max(AT_STOP_KM, Math.min(long, ((kms[1] ?? Infinity) - k0) / 2));
}
/** On its way with you: past its first stop, or seen rolling there. Beside the line along the platform you may still be waiting for it. */
export const movedOff = (st: JourneyRideStep, kmIn: number) =>
  kmIn > (rolling.has(st.s) || st.s.legs[0]?.onboard ? (stopKms(st)[0] || 0) + AT_STOP_KM : platformKm(st));
const seconds = (t?: number | null) => (t == null ? null : t / 1000);
const viaInputs = (via = journey.via) =>
  viasOf(via).map((v) => ({
    station: v.kanteId,
    stayS: v.stayS,
    point: v.lngLat && { lat: v.lngLat[1], lon: v.lngLat[0] },
  }));
function frame(s: JourneyStep): Timeline.Frame {
  const from = s.type === 'change' ? s.prev : s.type === 'walk' ? s.from : null,
    next = s.next,
    ride = s.s;
  return {
    kind: s.type,
    via: s.via,
    stops: ride?.stops?.map(stationOf),
    off: stationOf(from?.to),
    on: stationOf(next?.from),
    stations: s.engineWalks?.map((w) => w.to?.quay?.stationId ?? ''),
    anchors: s.vias?.map((a) => ({ n: a.n, stop: a.k ?? null, walk: a.walk ?? null })),
    arrival: (ride ?? from)?.to?.arr,
    departure: (ride ?? next)?.from?.dep,
    t0: seconds(s.t0),
    t1: seconds(s.time ?? s.t1),
    minutes: s.walkMin ?? s.min,
    walkS: s.walkS,
    waitS: s.engineWalks?.[0]?.waitS,
    plannedEnd: s.engineWalks?.at(-1)?.arr,
    finalWalk: s.final,
    freeAt: saidWith(from)?.freeAt,
    shift: next ? (saidLeaveBy(next) || 0) / 1000 : 0,
    previousShift: s.type === 'walk' ? (s._liveShift ?? 0) / 1000 : 0,
    eta: seconds(s.reroute?.eta),
    got: seconds(s.got?.at),
    moved: !!s.got && gotAt(s) == null,
    seen: seconds(s.seen),
  };
}
interface Visit {
  /** Which via, counted from the last one. */
  n?: number;
  stayS?: number;
  p?: Place | null;
  now?: number;
  here?: LngLat | null;
  /** The via itself, to find whose row says it, among the trip's ends by their names. */
  about?: JourneyDest;
  origin?: string;
  destination?: string;
}
export const endOfTrip = (d: Pick<JourneyDest, 'title' | 'lngLat' | 'kanteId'>): Timeline.End => ({
  title: d.title,
  id: d.kanteId,
  point: d.lngLat && { lat: d.lngLat[1], lon: d.lngLat[0] },
});
/** Where a via is in the journey, when it is reached and whether it is behind you. */
export function locate(
  steps: JourneyStep[],
  station: string | undefined,
  { n = 1, stayS = 0, p = null, now = nowMs(), here, about, origin, destination }: Visit = {},
) {
  const frames = steps.map(frame),
    current = p && steps[p.i];
  if (p && current?.type === 'ride') {
    const kms = stopKms(current);
    frames[p.i].stopKm = current.s.stops.map(
      (_, k) => kms[current.stopIdx.filter((x) => x <= k).length - 1] ?? Number.MAX_VALUE,
    );
  }
  if (here)
    steps.forEach((s, i) => {
      if (s.got?.ll) frames[i].point = { lat: s.got.ll[1], lon: s.got.ll[0] };
    });
  if (about) {
    const end = (c: StopCall | undefined) =>
      c?.quay && endOfTrip({ title: stopName(c), lngLat: ll(c.quay.pos), kanteId: c.quay.stationId });
    steps.forEach((s, i) => {
      if (s.type === 'ride') Object.assign(frames[i], { board: end(s.s.from), alight: end(s.s.to) });
    });
  }
  return Timeline.locate(timelineRules(), {
    about: about && endOfTrip(about),
    origin,
    destination,
    steps: frames,
    station,
    n,
    stayS,
    place: p?.i,
    now: now / 1000,
    vias: viaInputs(),
    here: here && { lat: here[1], lon: here[0] },
    kmIn: p && !Number.isFinite(p.kmIn) ? Number.MAX_VALUE : p?.kmIn,
    movedOff: !!p && current?.type === 'ride' && movedOff(current, p.kmIn),
  });
}
export function viaStep(steps: JourneyStep[], station?: string, n = 1) {
  const v = locate(steps, station, { n });
  return v ? { i: v.i, ...(v.stop != null && { k: v.stop }), ...(v.walk && { walk: v.walk }) } : null;
}
export function viaMark(steps: JourneyStep[], via = journey.via) {
  const v = via && locate(steps, via.kanteId, { n: viasOf(via).length });
  return v ? { i: v.i, seated: v.seated, after: v.after } : null;
}
type Place = { i: number; kmIn: number };
export const gotAt = (
  st: JourneyStep | undefined,
  g = st?.got,
  end = g && st && st.type !== 'ride' ? footEnd(st) : null,
): number | null => (!g || !st ? null : st.type === 'ride' || (end && distKm(g.ll, end) < 0.001) ? g.at : null);
export function endAt(
  st: JourneyStep,
  p: Place | null = tracking.hooks?.gpsPlace?.()?.p ?? null,
  steps: JourneyStep[] = journey.steps,
  now = nowMs(),
): number | null {
  const i = steps.indexOf(st);
  return ms(
    Timeline.observed(timelineRules(), {
      got: seconds(st.got?.at),
      moved: !!st.got && gotAt(st) == null,
      now: now / 1000,
      place: p?.i,
      seen: seconds(st.seen),
      step: i < 0 ? null : i,
      t1: seconds(st.t1),
    }),
  );
}
export function viaArrival(
  steps: JourneyStep[],
  station: string | undefined,
  stayS = 0,
  p: Place | null = tracking.hooks?.gpsPlace?.()?.p ?? null,
  now = nowMs(),
  n = 1,
): { i: number; t: number; end: boolean } | null {
  const v = locate(steps, station, { n, stayS, p, now });
  return v?.arrival == null ? null : { i: v.step, t: v.arrival * 1000, end: v.ends };
}
export function viaNow(
  steps: JourneyStep[],
  station: string | undefined,
  stayS: number,
  p: Place | null,
  now = nowMs(),
  here: LngLat | null = null,
  n = 1,
) {
  const v = locate(steps, station, { n, stayS, p, now, here });
  const by = v?.by == null ? null : steps[v.by];
  return {
    behind: v?.behind ?? false,
    at: ms(v?.since),
    ll: by ? (by.got?.ll ?? (by.type === 'ride' ? by.arrLL : footEnd(by)) ?? null) : null,
  };
}
/** The first via not behind you, with what is left of its stay. */
export function viaAhead(p: Place | null, now = nowMs(), here: LngLat | null = null): JourneyVia | null {
  for (const via of viasOf(journey.via)) {
    const s = locate(journey.steps, via.kanteId, { n: viasOf(via).length, stayS: via.stayS, p, now, here });
    if (!s?.behind) return s?.since == null ? via : { ...via, stayS: s.remaining };
  }
  return null;
}
function placeRide(s: JourneyRide) {
  // A new row can be built *after* a live update. Its walk still came
  // from the original legs. Replay the same endpoint comparison as a
  // journey which was open when the platform moved.
  const from = s.legs[0]?.from,
    to = s.legs.at(-1)?.to;
  const original =
    from?.quay && to?.quay && s.live?.some((leg) => leg.trip)
      ? { ...s, stops: [from, ...s.stops.slice(1, -1), to] }
      : s;
  const at = s.stops.map((_, k) => KanteJourney.at(original, k)),
    pts = at.map((a) => a.ll),
    way = KanteJourney.ridePath(s);
  return {
    path: way ? [pts[0], ...way.path, pts.at(-1)!] : pts,
    stops: pts,
    pathIdx: way ? way.idx.map((i) => i + 1) : undefined,
    stopIdx: pts.map((_, k) => k),
    depLL: pts[0],
    arrLL: pts.at(-1)!,
    depAt: at[0],
    arrAt: at.at(-1)!,
  };
}
export function syncEnds(steps: JourneyStep[]) {
  for (const st of steps) {
    if (st.type !== 'walk' && st.type !== 'change') continue;
    const old = st.ends || [],
      n = Math.max(1, (st.lines || []).length);
    const from = st.walked ? {} : st.prevRide ? platformEndOf(st.prevRide.arrAt) : old[0]?.[0] || {};
    const to = st.nextRide ? platformEndOf(st.nextRide.depAt) : old.at(-1)?.[1] || {};
    const joint = (k: number, side: 0 | 1): WalkEnd => (old.length === n ? old[k][side] : { exact: true });
    st.ends = Array.from({ length: n }, (_, k): [WalkEnd, WalkEnd] => [
      k === 0 ? from : joint(k, 0),
      k === n - 1 ? to : joint(k, 1),
    ]);
  }
}
export function buildSteps(conn: Journey, destTitle: string) {
  const rides = conn.parts
    .filter(isRide)
    .map((s) => ({ type: 'ride' as const, s, ...placeRide(s), t0: planMs(s.from, 'dep'), t1: planMs(s.to, 'arr') }));
  const planned = journey.options?.via ?? journey.via;
  const vias = viaInputs(planned);
  const layout = Timeline.layout(timelineRules(), {
    vias,
    parts: conn.parts.map((p) =>
      p.type === 'ride' ? { stops: p.stops.map(stationOf) } : { walk: { ...walkInput(p), waitS: p.waitS } },
    ),
  });
  const steps = layout.map<JourneyStep>((row) => {
    const from = row.from == null ? null : rides[row.from],
      next = row.next == null ? null : rides[row.next];
    const base: JourneyStepBase = {
      prevRide: row.prevRide == null ? undefined : rides[row.prevRide],
      nextRide: row.nextRide == null ? undefined : rides[row.nextRide],
    };
    if (vias.length > 1)
      base.vias = row.vias.map(({ n, stop, walk }) => {
        if (stop == null || row.ride == null) return { n, ...(walk && { walk }) };
        const ride = rides[row.ride].s,
          call = ride.stops[stop];
        return {
          n,
          // (none: the vehicle they are on now does not stop there)
          get k() {
            const at = ride.stops.indexOf(call);
            return at < 0 ? undefined : at;
          },
        };
      });
    if (row.kind === 'ride') return Object.assign(rides[row.ride!], base);
    if (row.kind === 'arrive')
      return { ...base, type: 'arrive', destTitle, time: conn.t1, from: from?.s ?? null, end: from?.arrLL ?? null };
    const lines: LngLat[][] = [],
      ends: [WalkEnd, WalkEnd][] = [];
    const legs = row.walks.map((idx) => {
      const w = conn.parts[idx] as JourneyWalk;
      const a = base.prevRide && sameStation(w.from?.quay, base.prevRide.s.to) ? base.prevRide : null;
      const b = base.nextRide && sameStation(w.to?.quay, base.nextRide.s.from) ? base.nextRide : null;
      lines.push([a ? a.arrLL! : ll(w.from?.pos), b ? b.depLL! : ll(w.to?.pos)]);
      ends.push([
        a
          ? platformEndOf(a.arrAt)
          : idx === 0
            ? searchState.tripStart
              ? {}
              : { gps: true }
            : w.kind === WalkKind.FROM_VIA
              ? {}
              : { platform: true },
        b
          ? platformEndOf(b.depAt)
          : idx === conn.parts.length - 1 || w.kind === WalkKind.TO_VIA
            ? {}
            : { platform: true },
      ]);
      return w;
    });
    const leg = legs.at(-1);
    let st: JourneyWalkStep | JourneyChangeStep;
    if (row.kind === 'change') {
      const a = from!,
        b = next!;
      if (!lines.length) {
        if (distKm(a.arrLL, b.depLL) > 0.015 || (a.arrAt.edge?.level || 0) !== (b.depAt.edge?.level || 0))
          lines.push([a.arrLL, b.depLL]);
        ends.push([platformEndOf(a.arrAt), platformEndOf(b.depAt)]);
      }
      st = {
        ...base,
        type: 'change',
        prev: a.s,
        next: b.s,
        walkMin: row.minutes,
        lines,
        ends,
        points: [a.arrLL, b.depLL],
        t0: null,
        t1: null,
      };
    } else {
      const start = ms(legs[0]?.dep),
        t0 = start ?? conn.t0;
      const name =
        row.via === 'to'
          ? viasOf(journey.via).at(-(row.vias[0]?.n ?? 1))?.title ||
            viasOf(planned).at(-(row.vias[0]?.n ?? 1))?.title ||
            leg?.to?.name ||
            'Via'
          : next
            ? stopName(next.s.from)
            : destTitle;
      st = {
        ...base,
        type: 'walk',
        min: row.minutes,
        lines,
        ends,
        start,
        t0,
        t1: t0 + (leg?.durationS ?? 0) * 1000,
        toName: name,
        ...(row.via && { via: row.via }),
        ...(row.finalWalk && { final: true }),
        ...(next
          ? { next: next.s, board: next.depLL }
          : { from: from?.s ?? null, alight: from?.arrLL ?? null, toLL: lines.at(-1)?.at(-1) }),
      };
    }
    if (leg) {
      st.engineWalks = legs;
      KanteJourney.setWalk(st, leg);
    }
    return st;
  });
  if (steps.some((s) => s.type === 'ride' && s.s.live?.some((leg) => leg.trip)))
    KanteJourney.requay(steps, () => syncEnds(steps));
  applyLiveTimes(steps);
  return steps;
}
function times(steps: readonly JourneyStep[]) {
  return Timeline.retime(timelineRules(), {
    steps: steps.map(frame),
    now: nowMs() / 1000,
    place: tracking.hooks?.gpsPlace?.()?.p?.i,
    vias: viaInputs(),
  });
}
export function applyLiveTimes(steps: JourneyStep[]) {
  times(steps).forEach((t, i) => {
    const st = steps[i];
    if (st.type === 'arrive') st.time = ms(t.t1);
    else {
      st.t0 = ms(t.t0);
      st.t1 = st.reroute?.eta ?? ms(t.t1);
      if (st.type === 'walk') st._liveShift = t.shift * 1000;
    }
  });
}
export const startOf = (steps: readonly JourneyStep[], conn: Journey) => {
  const st = steps[0];
  if (st?.type === 'walk') return st.t0 ?? conn.t0;
  return conn.t0 + ((st?.type === 'ride' && saidLeaveBy(st.s)) || 0);
};
export const endOf = (steps: readonly JourneyStep[], conn: Journey) =>
  steps.at(-1)?.type === 'arrive' && steps.at(-1)!.time != null ? steps.at(-1)!.time! : conn.t1;
/** How many minutes later than in the timetable it arrives: its last ride, only by a forecast. Not against `conn.t1`: that is the engine's time, and
 *  the walk to the door is measured again on our own paths; a delay known when it was planned is in it already. */
export const arrivesLate = (steps: readonly JourneyStep[]) =>
  Math.max(0, lateMin(steps.findLast((st): st is JourneyRideStep => st.type === 'ride')?.s.to, 'arr'));
export const journeyStart = () => startOf(journey.steps, journey.conn!),
  journeyEnd = () => endOf(journey.steps, journey.conn!);
function connection(st: JourneyChangeStep, dep = liveMs(st.next.from, 'dep'), arr = liveMs(st.prev.to, 'arr')) {
  const c = saidChange(st.next);
  return Timeline.connection(timelineRules(), {
    step: { ...frame(st), arrival: seconds(arr), departure: seconds(dep) },
    vias: viaInputs(),
    now: nowMs() / 1000,
    previousEnd: seconds(st.prevRide && endAt(st.prevRide)),
    end: seconds(endAt(st)),
    engineS: st.engineWalks?.at(-1)?.durationS,
    extraS: (SETTINGS.prefs?.().extraChangeMin || 0) * 60,
    said: c && {
      level: c.level,
      spareS: c.spareS,
      tightOverS: c.tightOverS,
      missedOverS: c.missedOverS,
      stationWalk: c.stationWalk?.durationS,
      stationSpare: c.stationWalk?.spareS,
    },
  })!;
}
export const changeRoomS = (st: JourneyChangeStep, dep?: number | null, arr?: number | null) =>
  connection(st, dep, arr).room;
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
export function spareOf(st: JourneyChangeStep) {
  const t = connection(st);
  return spareFrom(t.spare ?? 0, !!st.walkEst || t.spare == null, t.stands, (t.level || null) as ChangeSpare['level']);
}
export function viaOnward(steps: readonly JourneyStep[], i: number): JourneyRideStep | null {
  const j = times(steps)[i]?.onward;
  return j == null ? null : (steps[j] as JourneyRideStep);
}
export function viaSpareOf(steps: readonly JourneyStep[], i: number) {
  const spare = times(steps)[i]?.viaSpare;
  if (spare == null || steps[i].type !== 'walk') return null;
  const timing = measuredChange(spare, 0, true);
  return spareFrom(timing.spare, !!steps[i].walkEst, timing.stands, timing.level);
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
const inWords = (word: string) => {
  let said = word;
  if (lookIs13())
    window.APP_LANG?.say(word, (t) => {
      said = t;
    });
  return said;
};
const signId = (
  st: JourneyRideStep,
  raw = platformOf(st.s.from),
  label = splitPlatform(raw === '–' ? '' : raw).num || st.depAt?.edge?.ref || '',
) => `sg|l|${label}|${label ? inWords(platformWord(st.s.line)) : ''}`;
export const routedSpan = (
  w: RoutedWalk,
  n: number,
  a = w.approxTo != null && w.approxTo < n - 1 ? w.approxTo : 0,
): [number, number] => [a, w.approxFrom != null && w.approxFrom >= a ? w.approxFrom : n - 1];
type RideParts = ReturnType<typeof import('../live-lines.ts').rideTunnelParts>;
export const journeyRailParts = new WeakMap<LngLat[], RideParts>();
/** Of a line cut in two where you are: the first part gives the whole line, the second none (what does not mind where you are stays as it is). */
export const uncut = new WeakMap<LngLat[], LngLat[]>();
export function stepFeatures(steps: JourneyStep[], showTunnels: boolean) {
  const f: RouteFeature[] = [],
    p = tracking.hooks?.journeyProgress?.() ?? null;
  let previous: JourneyRideStep | undefined,
    previousDone = false;
  const doneAt = (step: number, km?: number) => !!p && (step < p.i || (km != null && step === p.i && km <= p.kmIn));
  const add = (geometry: RouteFeature['geometry'], properties: RouteFeatureProps) =>
    f.push({ type: 'Feature', properties, geometry });
  const line = (
    cs: LngLat[] | undefined,
    kind: 'ride' | 'walk' | 'wcov' | 'depth',
    step: number,
    extra?: Partial<RouteFeatureProps>,
  ) => cs && cs.length > 1 && add({ type: 'LineString', coordinates: cs }, { kind, step, ...extra });
  const pt = (c: LngLat | null | undefined, props: RouteFeatureProps) =>
    c && add({ type: 'Point', coordinates: c }, props);
  const doneLine = (
    cs: LngLat[] | undefined,
    kind: 'ride' | 'walk' | 'wcov' | 'depth',
    step: number,
    from: number,
    extra?: Partial<RouteFeatureProps>,
  ) => {
    if (!cs || cs.length < 2) return;
    if (!p || step > p.i) return line(cs, kind, step, extra);
    const cum = kind === 'ride' ? cumOf(cs) : cumKm(cs),
      len = cum.at(-1)!,
      k = (p.walkedKmIn ?? p.kmIn) - from;
    if (step < p.i || k >= len || k <= 0)
      return line(cs, kind, step, step < p.i || k >= len ? { ...extra, done: true } : extra);
    const [a, b] = splitLine(cs, k / len, cum);
    uncut.set(a, cs).set(b, []);
    line(a, kind, step, { ...extra, done: true });
    line(b, kind, step, extra);
  };
  steps.forEach((st, i) => {
    let from = 0;
    for (const pc of st.walked || []) {
      line(pc.coords, 'walk', i, { done: true, ...(pc.guess ? { approx: true } : {}) });
      from += lengthKm(pc.coords);
    }
    (st.lines || []).forEach((l, k) => {
      const w = st.walks?.[k];
      if (!w || w.approx) doneLine(l, 'walk', i, from, { approx: true });
      else {
        const [a, b] = routedSpan(w, l.length),
          covered = new Map<number, string>();
        if (a) doneLine(l.slice(0, a + 1), 'walk', i, from, { approx: true });
        for (const c of w.covered || []) {
          const x = c.from ?? l.indexOf(c.coords[0]),
            y = c.to ?? x + c.coords.length - 1;
          for (let j = x; x >= 0 && j < y; j++) covered.set(j, c.kind);
        }
        let at = from + lengthKm(l.slice(0, a + 1)),
          start = a,
          runAt = at,
          lastUnder = false,
          lastCovered = false;
        const isLift = (q: LngLat) => st.floors?.some((m) => m.connector === 'lift' && eqPt(m.at, q));
        const emit = (end: number) => {
          const part = l.slice(start, end + 1);
          if (isLift(part[0]) && part.every((q) => eqPt(q, part[0]))) return;
          doneLine(part, 'walk', i, runAt, lastUnder ? { under: true } : undefined);
          if (lastCovered) doneLine(part, 'wcov', i, runAt);
        };
        for (let j = a; j < b; j++) {
          const h = w.levels?.[j] ?? 0,
            next = w.levels?.[j + 1] ?? 0,
            len = distKm(l[j], l[j + 1]);
          const under = Math.min(h, next) < 0 || covered.get(j) === 'underpass',
            roof = covered.has(j) && !under;
          if (j > a && (under !== lastUnder || roof !== lastCovered)) {
            emit(j);
            [start, runAt] = [j, at];
          }
          [lastUnder, lastCovered] = [under, roof];
          if ((h || next) && len) {
            const n = Math.min(32, Math.max(1, Math.ceil(Math.abs(next - h) * 4)));
            for (let m = 1, prev = l[j]; m <= n; m++) {
              const frac = m / n,
                pos: LngLat =
                  m === n
                    ? l[j + 1]
                    : [l[j][0] + (l[j + 1][0] - l[j][0]) * frac, l[j][1] + (l[j + 1][1] - l[j][1]) * frac];
              const level = h + (next - h) * ((m - 0.5) / n),
                band = Math.min(8, Math.round(4 * Math.log2(1 + Math.abs(level))));
              if (band) doneLine([prev, pos], 'depth', i, at + (len * (m - 1)) / n, { band, under: level < 0 });
              prev = pos;
            }
          }
          at += len;
        }
        if (b > a) emit(b);
        if (b < l.length - 1) doneLine(l.slice(b), 'walk', i, at, { approx: true });
      }
      from += lengthKm(l);
      if (w?.door && st.final) pt(w.door.ll, { kind: 'door', step: i, done: doneAt(i) });
    });
    if (st.type === 'ride') {
      const colors = colorsOnMap(lineColor(st.s.line).bg),
        tunnels = showTunnels && journeyRailParts.get(st.path);
      if (tunnels)
        tunnels.reduce((km, part, k) => {
          if (part.under) {
            let at = km;
            // (only a portal that was found is one: next to it the tracks may just not be known)
            for (const { coords, deep, tier } of tunnelPieces(part.coords, part.portal, !!tunnels[k + 1]?.portal)) {
              doneLine(coords, 'ride', i, at, { ...colors, under: true, deep, ...(tier && { tier }) });
              if (tier !== 'far') at += cumOf(coords).at(-1)!;
            }
          } else doneLine(part.coords, 'ride', i, km, colors);
          return km + cumOf(part.coords).at(-1)!;
        }, 0);
      else doneLine(st.path, 'ride', i, 0, colors);
      const kms = p?.i === i ? stopKms(st) : null,
        passed = (m: number) => !!p && (i < p.i || (!!kms && p.kmIn > 0 && kms[m] <= p.kmIn + 0.03));
      const next = kms && p && p.kmIn > 0 ? kms.findIndex((km) => km > p.kmIn + 0.03) : -1;
      const fromName = stopName(st.s.from),
        toName = stopName(st.s.to),
        label = (name: string) => rideStopLabel(fromName, toName, name);
      const transfer =
          !!previous && previous.s.to.quay?.stationId === st.s.from.quay?.stationId && !!st.s.from.quay?.stationId,
        showAt = stopZoom(st.stops, 0);
      const stopPt = (
        c: LngLat | null,
        end: boolean,
        atZoom: number,
        done: boolean,
        extra?: Partial<RouteFeatureProps>,
      ) => pt(c, { kind: 'stop', step: i, end, showAt: atZoom, done, ...colors, ...extra });
      st.stops.slice(1, -1).forEach((q, m) =>
        ((call, isNext) =>
          stopPt(q, false, stopZoom(st.stops, m + 1), passed(m + 1), {
            next: isNext,
            ...(call && (next < 0 || isNext) ? { name: label(stopName(call)) } : {}),
          }))(st.s.stops[st.stopIdx[m + 1]], next === m + 1),
      );
      stopPt(st.depLL, true, showAt, passed(0), {
        ...(!transfer || previousDone ? { name: label(fromName) } : {}),
        transfer: transfer && !passed(0),
      });
      stopPt(st.arrLL, true, showAt, !!p && i < p.i, {
        name: label(toName),
        alighting: next >= 0,
        next: next === st.stops.length - 1,
      });
      [previous, previousDone] = [st, !!p && i < p.i];
      if (!passed(0)) pt(st.depLL, { kind: 'sign', step: i, img: signId(st), sort: 10 });
    }
    // (where an estimated walk goes up or down is not known)
    const lvl = st.floors || st.walks?.some((w) => w?.approx) ? null : levelChange(st),
      lvls = lvl?.at ? [{ at: lvl.at, from: lvl.from, to: lvl.to, connector: '' }] : st.floors || [];
    for (const m of lvls)
      pt(m.at, {
        kind: 'lvl',
        step: i,
        done: doneAt(i),
        img: `lv|${m.to > m.from ? 'u' : 'd'}|${levelShort(m.to)}${m.connector ? '|' + m.connector : ''}`,
      });
  });
  const first = steps[0],
    start = first?.type === 'walk' ? (first.walked?.[0]?.coords[0] ?? first.lines[0]?.[0]) : null;
  if (start) pt(start, { kind: 'pin', step: 0, img: 'pin|from' });
  return f;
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
/** What is known of the time of these ways. To a platform that changed, a guessed way has a time too, and is still not the way: said until there is a real one. */
export function wayKnown(st: JourneyWalkStep | JourneyChangeStep, walks: readonly (RoutedWalk | null | undefined)[]) {
  const walkEst = walks.some((w) => w?.walkS == null || (!!st.newWay && (!!w.approx || !!w.noPath)));
  return { walkEst, ...(st.newWay && !walkEst && { newWay: false }) };
}
