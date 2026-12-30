import { splitPlatform } from '../station-identity.ts';
import {
  AIMED,
  hasForecast,
  measuredChange,
  kDur,
  kDurExact,
  type ChangeSpare,
  spareSaid,
  type StopTime,
} from './journey-notes.ts';
import { platformKey } from '../util.ts';
import { cumKm, cumOf, distKm, lengthKm, pointAtKm, projectOnSeg, rideStopLabel, splitAtKm, stopZoom } from '../geo.ts';
import type { RoutedWalk, WalkEnd } from './routing.ts';
import { journey, searchState, tracking } from './state.ts';
import { SETTINGS } from '../settings.ts';
import { viasOf, type JourneyVia } from '../shared-journey.ts';
import { KANTE, type KanteFloorChange, type KanteWalkDir } from '../engine.ts';
import { categoryMode as modeOf, contrast, lineColorOf, routeColors, type LineColor } from '../line-colors.ts';
import { lookIs13 } from '../shell/look.ts';
import {
  KanteJourney,
  type Journey,
  type JourneyPart,
  type JourneyPlatformAt,
  type JourneyRide,
  type JourneyWalk,
} from '../engine-journey.ts';
import { WalkKind, ll, type Quay, type StopCall } from '../kante-api.ts';
import { saidLeaveBy, saidWith } from '../said.ts';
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

export type LineMode = 'train' | 'tram' | 'bus' | 'boat' | 'cable';
export { hasForecast, kDur, kDurExact, modeOf, type StopTime };
export interface LineLike {
  category?: string | null;
  number?: string | null;
  operator?: string | null;
  to?: string | null;
}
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

const LONG_DISTANCE = /^(IC|ICE|ICN|EC|IR|RJ|RJX|TGV|NJ|EN|PE|GEX|BEX|VAE|EXT)$/,
  FAST_REGIONAL = /^(RE|IRE|RB|TER)$/;
const lineColors = new Map<string, LineColor>();
const ms = (t: number | null | undefined) => (t != null ? t * 1000 : null),
  footS = (st: JourneyWalkStep) => (st.walkS != null ? st.walkS : st.min * 60);
const eqPt = (a: LngLat, b: LngLat) => a[0] === b[0] && a[1] === b[1];
const sameStation = (q: Quay | null | undefined, c: StopCall | null | undefined) =>
  !!(q && c && q.stationId === c.quay?.stationId);
const atStation = (
  c: { quay?: { stationId?: string } | null; skipped?: boolean } | null | undefined,
  station: string,
) => !!c && c.quay?.stationId === station && !c.skipped;
const changeAt = (st: JourneyChangeStep, station: string) =>
  atStation(st.prev.to, station) ||
  atStation(st.next.from, station) ||
  !!st.engineWalks?.some((w) => atStation(w.to, station));
const viaOnGettingOff = (st: JourneyChangeStep, station: string) =>
  st.prev.to?.quay?.stationId === station || !st.walkMin;
const platformEndOf = (pa: JourneyPlatformAt | null | undefined): WalkEnd => ({
  platform: true,
  ...(pa?.edge ? { level: pa.edge.level || 0, ref: platformKey(pa.edge.ref) || null } : {}),
  ...(pa?.quay ? { quay: pa.quay } : {}),
});
export function lineColor(j: LineLike): LineColor {
  const cat = (j.category || '').toUpperCase(),
    num = String(j.number || ''),
    key = `${j.operator || ''}|${cat}|${num}|${j.to || ''}`;
  const train = modeOf(cat) === 'train',
    numbered = /[A-Za-z0-9]/.test(num),
    long = train && LONG_DISTANCE.test(cat);
  return (
    lineColors.get(key) ??
    lineColors
      .set(
        key,
        lineColorOf(
          j.operator,
          long || !numbered ? [] : [cat + num, num],
          lookIs13() ? 'calm' : long || (train && (FAST_REGIONAL.test(cat) || !numbered)) ? 'sbb' : 'plain',
          j.to,
        ),
      )
      .get(key)!
  );
}
export function lineVars<E extends HTMLElement>(el: E, j: LineLike, c = lineColor(j)) {
  (
    [
      ['--lc', c.bg],
      ['--lf', c.fg],
      ['--ll', c.line],
      ['--ldl', c.dline],
      ['--le', c.edge],
      ['--lde', c.dedge],
    ] as const
  ).forEach(([k, v]) => (v ? el.style.setProperty(k, v) : el.style.removeProperty(k)));
  return el;
}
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
export const lineLabel = (
  j: LineLike,
  c = (j.category || '').toUpperCase(),
  n = /[A-Za-z0-9]/.test(j.number || '') ? String(j.number).replace(/^0+(?=\d)/, '') : '',
) =>
  !n || (lookIs13() && n.toUpperCase() === c)
    ? c
    : /^(S|SN)$/.test(c)
      ? c + n
      : /^(R|RE|IR|IC|EC|ICE)$/.test(c)
        ? `${c} ${n}`
        : /^(B|T|BUS|TRAM)$/.test(c)
          ? n
          : `${c} ${n}`.trim();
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
export const viaStayAt = (st: JourneyChangeStep) =>
  viasAt(st).reduce((sum, v) => sum + (v.kanteId && changeAt(st, v.kanteId) ? v.stayS : 0), 0);
/** The part of it where you get off, before the walk to another via at this change. */
const stayBefore = (st: JourneyChangeStep) =>
  !st.vias ? 0 : viasAt(st).reduce((sum, v) => sum + (v.kanteId && viaOnGettingOff(st, v.kanteId) ? v.stayS : 0), 0);
/** At the via this change walks to: `end`, but not before the stay where you got off (at `arr`) and the walk. */
const walkedTo = (st: JourneyChangeStep, arr: number, end: number, stayS = stayBefore(st)) =>
  stayS && !st.got ? Math.max(end, arr + (stayS + (st.walkS ?? (st.walkMin || 0) * 60)) * 1000) : end;
/** The stay of the vias at the ride's stop `k`, in a journey through several. */
const stayAtStop = (st: JourneyRideStep, k: number) =>
  (st.vias || []).reduce((sum, x) => sum + (x.k === k ? viasOf(journey.via).at(-x.n)?.stayS || 0 : 0), 0);
const walkStay = (st: JourneyStep) => viasAt(st)[0]?.stayS || 0;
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
/** Finds the vias of a journey planned through several, one after the other: a place by its walks, a station by them or where the journey stops there. */
function placeVias(steps: JourneyStep[], vias: JourneyVia[]) {
  for (const st of steps) st.vias = [];
  const isWalk = (st: JourneyStep | undefined, j: number) => {
    const legs = st?.via && st.engineWalks,
      p = legs && ll(st.via === 'to' ? legs.at(-1)?.to?.pos : legs[0]?.from?.pos),
      d = p && vias.map((v) => distKm(p, v.lngLat));
    return !!d && d[j] <= Math.min(...d);
  };
  let from = 0,
    past = -1;
  const stopOf = (v: JourneyVia): { i: number; k?: number } | null => {
    if (!v.kanteId?.startsWith('st:')) return null;
    const here = (c: { quay?: { stationId?: string } | null } | null | undefined) => c?.quay?.stationId === v.kanteId;
    for (let i = from; i < steps.length; i++) {
      const st = steps[i];
      if (st.type === 'change' && (here(st.prev.to) || here(st.next.from) || st.engineWalks?.some((x) => here(x.to))))
        return { i };
      if (st.type !== 'ride') continue;
      const k = st.s.stops.findIndex((c, x) => (i > from || x > past) && here(c)),
        last = k === st.s.stops.length - 1;
      // (ridden past, with a stay to come; or the change after this ride has it)
      if (k >= 0 && !(v.stayS && k && !last) && !(last && steps[i + 1]?.type === 'change')) return { i, k };
    }
    return null;
  };
  for (const [j, v] of vias.entries()) {
    const n = vias.length - j,
      put = (i: number, at: Omit<StepVia, 'n'>) => steps[i].vias!.push({ n, ...at });
    const w = steps.findIndex((st, i) => i >= from && isWalk(st, j)),
      stop = stopOf(v);
    if (w >= 0 && !(stop && stop.i < w - 1)) {
      // (else those are the walks of a later visit)
      put(w, { walk: steps[w].via });
      if (steps[w].via === 'to') steps[w].toName = (viasOf(journey.via).at(-n) ?? v).title; // (a pin named since)
      const on = steps[w].via === 'to' && steps[w + 1]?.via === 'from' && isWalk(steps[w + 1], j);
      if (on) put(w + 1, { walk: 'from' });
      [from, past] = [w + (on ? 2 : 1), -1];
    } else if (stop) {
      put(stop.i, stop.k != null ? { k: stop.k } : {});
      [from, past] = [stop.i, stop.k ?? -1];
    }
  }
}
/** `n`: which of several vias, from the last (viasOf(via).length). */
export function viaStep(
  steps: JourneyStep[],
  station?: string,
  n = 1,
): { i: number; k?: number; walk?: 'to' | 'from' } | null {
  if (steps[0]?.vias) {
    const i = steps.findIndex((st) => st.vias?.some((x) => x.n === n)),
      st = steps[i],
      at = st?.vias!.find((x) => x.n === n);
    if (
      !at ||
      (!at.walk && station && !(st.type === 'change' ? changeAt(st, station) : atStation(st.s?.stops[at.k!], station)))
    )
      return null; // (left out by the live data)
    return { i, ...(at.k != null && { k: at.k }), ...(at.walk && { walk: at.walk }) };
  }
  const w = (['to', 'from'] as const)
    .map((walk) => ({ i: steps.findIndex((st) => st.via === walk), walk }))
    .find((x) => x.i >= 0);
  if (w || !station?.startsWith('st:')) return w ?? null;
  const ch = steps.findIndex((st) => st.type === 'change' && changeAt(st, station));
  return ch >= 0
    ? { i: ch }
    : (steps
        .map((st, i) => ({ i, k: st.type === 'ride' ? st.s.stops.findIndex((c) => atStation(c, station)) : -1 }))
        .find((x) => x.k >= 0) ?? null);
}
export function viaMark(steps: JourneyStep[], via = journey.via) {
  const v = via ? viaStep(steps, via.kanteId, viasOf(via).length) : null,
    st = v && steps[v.i];
  const seated = !!st && st.type === 'ride' && v.k != null && v.k > 0 && v.k < st.s.stops.length - 1;
  return v && st ? { i: v.i, seated, after: seated || v.walk === 'to' || (st.type === 'ride' && v.k !== 0) } : null;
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
  const got = gotAt(st),
    k = steps.indexOf(st),
    short = st.got || (p && k >= 0 && p.i <= k) ? now : st.seen;
  return got != null || st.t1 == null ? got : short != null ? Math.max(st.t1, short) : st.t1;
}
export function viaArrival(
  steps: JourneyStep[],
  station: string | undefined,
  stayS = 0,
  p: Place | null = tracking.hooks?.gpsPlace?.()?.p ?? null,
  now = nowMs(),
  n = 1,
): { i: number; t: number; end: boolean } | null {
  const v = viaStep(steps, station, n),
    st = v && steps[v.i];
  if (!v || !st) return null;
  const done = (i: number, t: number | null | undefined, end = true) => (t != null ? { i, t, end } : null);
  const end = (x: JourneyStep) => x.got?.at ?? endAt(x, p, steps, now),
    prev = steps[v.i - 1];
  if (v.walk === 'to') return done(v.i, end(st));
  if (v.walk) return prev ? done(v.i - 1, end(prev)) : st.t0 != null ? done(v.i, st.t0 - stayS * 1000, false) : null;
  if (st.type === 'change') {
    const off = (prev && end(prev)) ?? st.t0,
      on = end(st);
    return station && viaOnGettingOff(st, station)
      ? done(v.i, off, false)
      : done(v.i, on != null && off != null ? walkedTo(st, off, on) : on);
  }
  if (st.type !== 'ride') return null;
  if (v.k === st.s.stops.length - 1) return done(v.i, end(st));
  return v.k !== 0
    ? null
    : prev?.type === 'walk'
      ? done(v.i - 1, end(prev))
      : v.i === 0 && st.t0 != null
        ? done(v.i, st.t0 - stayS * 1000, false)
        : null;
}
const rodePast = (steps: JourneyStep[], i: number, p: Place | null) =>
  !!p &&
  p.i > i &&
  (steps.slice(i + 1, p.i).some((x) => x.type === 'ride') ||
    (steps[p.i]?.type === 'ride' && movedOff(steps[p.i] as JourneyRideStep, p.kmIn)));
export function viaNow(
  steps: JourneyStep[],
  station: string | undefined,
  stayS: number,
  p: Place | null,
  now = nowMs(),
  here: LngLat | null = null,
  n = 1,
) {
  const v = viaStep(steps, station, n),
    a = v && viaArrival(steps, station, stayS, p, now, n);
  const by = !a ? null : a.end ? steps[a.i] : a.i > 0 ? steps[a.i - 1] : null,
    at = a && a.t < now ? a.t : null;
  let behind = at != null && now >= at + stayS * 1000;
  if (v && !behind) {
    const st = steps[v.i];
    if (!v.walk && st.type === 'ride' && v.k != null && v.k > 0 && v.k < st.s.stops.length - 1) {
      const kms = stopKms(st),
        m = st.stopIdx.filter((x) => x <= v.k!).length - 1;
      behind = !!p && (p.i > v.i || (p.i === v.i && m >= 0 && !(kms[m] > p.kmIn + 0.03)));
    } else {
      const on = v.walk === 'to' ? v.i + 1 : v.walk || v.k === 0 ? v.i : v.i + 1,
        next = steps[on],
        got = by?.got?.ll ?? null;
      const well = station?.startsWith('st:') ? 0.3 : 0.1;
      behind =
        rodePast(steps, on - 1, p) ||
        (at != null &&
          !!p &&
          p.i >= on &&
          !!next &&
          next.type !== 'ride' &&
          (p.i > on || (!!here && !!got && distKm(here, got) >= well)));
    }
  }
  return { behind, at, ll: by ? (by.got?.ll ?? (by.type === 'ride' ? by.arrLL : footEnd(by)) ?? null) : null };
}
/** The first via not behind you, with what is left of its stay. */
export function viaAhead(p: Place | null, now = nowMs(), here: LngLat | null = null): JourneyVia | null {
  for (const via of viasOf(journey.via)) {
    const s = viaNow(journey.steps, via.kanteId, via.stayS, p, now, here, viasOf(via).length);
    if (s && !s.behind) return s.at == null ? via : { ...via, stayS: Math.max(0, via.stayS - (now - s.at) / 1000) };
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
  type PendingWalk = {
    min: number;
    lines: LngLat[][];
    ends: [WalkEnd, WalkEnd][];
    start: number | null;
    leg: JourneyWalk | null;
    legs: JourneyWalk[];
    via?: 'from';
  };
  const empty = (): PendingWalk => ({ min: 0, lines: [], ends: [], start: null, leg: null, legs: [] }),
    steps: JourneyStep[] = [];
  const at = new Map(conn.parts.filter(isRide).map((s) => [s, placeRide(s)]));
  let walk = empty(),
    lastRide: JourneyRide | null = null,
    atVia = false;
  const flushWalk = (w = walk) => ((walk = empty()), w);
  const pushFoot = <T extends JourneyWalkStep | JourneyChangeStep>(st: T, w: PendingWalk) => {
    if (w.leg) {
      st.engineWalks = w.legs;
      KanteJourney.setWalk(st, w.leg);
      if (st.type === 'walk' && st.t0 != null) st.t1 = st.t0 + w.leg.durationS * 1000;
    }
    steps.push(st);
  };
  const pushWalk = (
    w: PendingWalk,
    t0: number,
    extra: Pick<JourneyWalkStep, 'toName' | 'final' | 'via' | 'next' | 'board' | 'from' | 'alight' | 'toLL'>,
  ) =>
    pushFoot<JourneyWalkStep>(
      { type: 'walk', min: w.min, lines: w.lines, ends: w.ends, start: w.start, t0, t1: t0 + w.min * 60000, ...extra },
      w,
    );
  const toVia = () => {
    const w = flushWalk(),
      t0 = w.start ?? (lastRide ? planMs(lastRide.to, 'arr')! : conn.t0),
      alight = lastRide ? at.get(lastRide)!.arrLL : null;
    pushWalk(w, t0, {
      via: 'to',
      toName: journey.via?.title || w.leg?.to?.name || 'Via',
      from: lastRide,
      alight,
      toLL: w.lines.at(-1)?.at(-1),
    });
    atVia = true;
  };
  for (let idx = 0; idx < conn.parts.length; idx++) {
    const s = conn.parts[idx];
    if (s.type === 'walk') {
      if (s.kind === WalkKind.FROM_VIA) {
        if (walk.legs.length) toVia();
        walk.via = 'from';
      }
      Object.assign(walk, {
        min: walk.min + Math.round(KanteJourney.walkSecs(s) / 60),
        start: walk.start ?? s.dep * 1000,
        leg: s,
      });
      walk.legs.push(s);
      const fromRide = lastRide && sameStation(s.from?.quay, lastRide.to) ? at.get(lastRide)! : null;
      const nextRide = conn.parts.slice(idx + 1).find(isRide),
        toRide = nextRide && sameStation(s.to?.quay, nextRide.from) ? at.get(nextRide)! : null;
      walk.lines.push([fromRide ? fromRide.arrLL : ll(s.from?.pos), toRide ? toRide.depLL : ll(s.to?.pos)]);
      walk.ends.push([
        fromRide
          ? platformEndOf(fromRide.arrAt)
          : idx === 0
            ? searchState.tripStart
              ? {}
              : { gps: true }
            : s.kind === WalkKind.FROM_VIA
              ? {}
              : { platform: true },
        toRide
          ? platformEndOf(toRide.depAt)
          : idx === conn.parts.length - 1 || s.kind === WalkKind.TO_VIA
            ? {}
            : { platform: true },
      ]);
      if (s.kind === WalkKind.TO_VIA) toVia();
      continue;
    }
    const w = flushWalk(),
      here = at.get(s)!;
    if (!lastRide || atVia || w.via) {
      if (w.min > 0 || w.via)
        pushWalk(w, w.start ?? conn.t0, {
          toName: stopName(s.from),
          next: s,
          board: here.depLL,
          ...(w.via ? { via: w.via } : {}),
        });
    } else {
      const t0 = planMs(lastRide.to, 'arr')!,
        prev = at.get(lastRide)!,
        t1 = w.min > 0 ? t0 + w.min * 60000 : planMs(s.from, 'dep');
      const diff =
        distKm(prev.arrLL, here.depLL) > 0.015 || (prev.arrAt?.edge?.level || 0) !== (here.depAt?.edge?.level || 0);
      const lines = w.lines.length ? w.lines : diff ? [[prev.arrLL, here.depLL]] : [];
      const ends: [WalkEnd, WalkEnd][] = w.lines.length
        ? w.ends
        : [[platformEndOf(prev.arrAt), platformEndOf(here.depAt)]];
      pushFoot<JourneyChangeStep>(
        {
          type: 'change',
          prev: lastRide,
          next: s,
          walkMin: w.min,
          lines,
          ends,
          points: [prev.arrLL, here.depLL],
          t0,
          t1,
        },
        w,
      );
    }
    steps.push({ type: 'ride', s, ...here, t0: planMs(s.from, 'dep'), t1: planMs(s.to, 'arr') });
    [lastRide, atVia] = [s, false];
  }
  const w = flushWalk(),
    end = lastRide ? at.get(lastRide)!.arrLL : null;
  if (w.min > 0 || !lastRide || w.leg?.door || w.via || !!w.legs[0]?.waitS)
    pushWalk(w, w.start ?? (lastRide ? planMs(lastRide.to, 'arr')! : conn.t0), {
      toName: destTitle,
      final: true,
      from: w.via ? null : lastRide,
      alight: w.via ? null : end,
      toLL: w.lines.at(-1)?.at(-1),
      ...(w.via ? { via: w.via } : {}),
    });
  steps.push({ type: 'arrive', destTitle, time: conn.t1, from: lastRide, end });
  steps.forEach((st, i) =>
    Object.assign(st, {
      prevRide:
        st.via === 'from' ? undefined : steps.slice(0, i).findLast((x): x is JourneyRideStep => x.type === 'ride'),
      nextRide: st.via === 'to' ? undefined : steps.slice(i + 1).find((x): x is JourneyRideStep => x.type === 'ride'),
    }),
  );
  const planned = journey.options?.via ?? journey.via;
  if (planned?.next) placeVias(steps, viasOf(planned));
  if (steps.some((s) => s.type === 'ride' && s.s.live?.some((leg) => leg.trip)))
    KanteJourney.requay(steps, () => syncEnds(steps));
  applyLiveTimes(steps);
  return steps;
}
export function applyLiveTimes(steps: JourneyStep[]) {
  let end: number | null = null,
    there: number | null = null,
    prev: JourneyStep | null = null;
  const off = (
    st: JourneyWalkStep,
    from: JourneyRide,
    t = prev?.type === 'ride' && prev.s === from && there != null ? there : liveMs(from.to, 'arr'),
  ) =>
    t != null
      ? t +
        (st.engineWalks?.[0]?.waitS ||
          (st.via === 'to' && prev?.type === 'ride' && prev.vias ? stayAtStop(prev, prev.s.stops.length - 1) : 0)) *
          1000
      : t;
  for (const st of steps) {
    if (st.type === 'ride') Object.assign(st, { t0: liveMs(st.s.from, 'dep'), t1: (end = liveMs(st.s.to, 'arr')) });
    else if (st.type === 'change')
      Object.assign(st, {
        t0: liveMs(st.prev.to, 'arr'),
        t1: st.reroute
          ? st.reroute.eta
          : st.walkMin > 0
            ? liveMs(st.prev.to, 'arr')! + st.walkMin * 60000
            : liveMs(st.next.from, 'dep'),
      });
    else if (st.type === 'walk') {
      if (st.reroute)
        Object.assign(st, {
          ...((st.final || st.via === 'to') && st.from ? { t0: off(st, st.from) } : {}),
          t1: st.reroute.eta,
        });
      else if (st.via === 'from' && there != null) {
        const walkMs = footS(st) * 1000,
          free = there + walkStay(st) * 1000,
          legs = st.engineWalks;
        const t1 = st.final
          ? Math.round((free + walkMs) / 60000) * 60000
          : Math.max(legs?.length ? legs.at(-1)!.arr * 1000 : st.t1!, free + walkMs);
        Object.assign(st, { t0: st.final ? free : t1 - walkMs, t1 });
      } else if ((st.final || st.via === 'to') && st.from) {
        // (there later than the ride's times say, as the phone has seen it: that counts)
        const seen = prev?.type === 'ride' && prev.s === st.from && there !== liveMs(st.from.to, 'arr'),
          freeAt = st.final && !seen ? saidWith(st.from)?.freeAt : undefined,
          t0 = freeAt != null ? freeAt * 1000 : off(st, st.from),
          t1 = t0! + footS(st) * 1000;
        Object.assign(st, { t0, t1: st.final ? Math.round(t1 / 60000) * 60000 : t1 });
      } else if (!st.final && !st.via && st.next && st.t0 != null && st.t1 != null) {
        const was = st._liveShift || 0,
          shift = saidLeaveBy(st.next) ?? 0,
          by = shift - was;
        Object.assign(st, { t0: st.t0 + by, t1: st.t1 + by, _liveShift: shift });
      }
      if (st.final) end = st.t1;
    } else if (st.type === 'arrive' && end != null) st.time = end;
    [there, prev] = [endAt(st) ?? null, st];
  }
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
export const changeRoomS = (
  st: JourneyChangeStep,
  dep = liveMs(st.next.from, 'dep'),
  arr = liveMs(st.prev.to, 'arr'),
): number | null =>
  dep == null || arr == null
    ? null
    : Math.max(0, (dep - arr) / 1000 - viaStayAt(st) - (SETTINGS.prefs?.().extraChangeMin || 0) * 60);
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
  const dep = liveMs(st.next.from, 'dep')!,
    stayS = viaStayAt(st);
  const arr = (stayS && st.prevRide ? endAt(st.prevRide) : null) ?? liveMs(st.prev.to, 'arr')!,
    wait = (dep - arr) / 1000 - stayS;
  const after = !!stayS && !viaOnGettingOff(st, viasAt(st).at(-1)!.kanteId!),
    end = after ? endAt(st) : null;
  const there = end == null ? null : walkedTo(st, arr, Math.min(end, st.got?.at ?? Infinity));
  const walkS = st.walkS ?? (st.walkMin || 0) * 60,
    byTimes = !st.reroute && (!after || (end === st.t1 && there === end));
  const s = byTimes
    ? wait - walkS
    : after
      ? (dep - Math.max(there! + (stayS - stayBefore(st)) * 1000, end!)) / 1000
      : (dep - st.reroute!.eta - Math.max(0, arr + stayS * 1000 - nowMs())) / 1000;
  const said = spareSaid(st.next),
    later = (arr - liveMs(st.prev.to, 'arr')!) / 1000;
  // (the walk is the engine's own: so is all there is to say)
  const planned = byTimes && walkS === st.engineWalks?.at(-1)?.durationS;
  if (said && planned && !later) return spareFrom(said.s, !!st.walkEst, said.level !== 'missed', said.level);
  // (from where the traveller is, on another way or late at the via or on the way to it, too little time is too little)
  const seen = !!st.reroute || (!byTimes && (!!st.got || end! > st.t1!));
  const duration = planned ? (said?.walkS ?? walkS) : byTimes ? walkS : wait - s;
  const timing = measuredChange(wait, duration, seen, st.next, later, stayS);
  return spareFrom(timing.spare, !!st.walkEst, timing.stands, timing.level);
}
export const viaOnward = (
  steps: readonly JourneyStep[],
  i: number,
  st = steps[i],
  next = steps[i + 1],
): JourneyRideStep | null =>
  st?.type !== 'walk'
    ? null
    : st.via === 'from'
      ? (st.nextRide ?? null)
      : st.via === 'to' && next?.type === 'ride'
        ? next
        : null;
export function viaSpareOf(steps: readonly JourneyStep[], i: number) {
  const st = steps[i],
    r = viaOnward(steps, i),
    dep = r ? liveMs(r.s.from, 'dep') : null;
  if (st?.type !== 'walk' || dep == null) return null;
  const stayMs = walkStay(st) * 1000,
    free = (t: number) => t + stayMs;
  const ref = st.via === 'to' ? endAt(st) : steps[i - 1] && endAt(steps[i - 1]);
  if (ref == null) return null;
  const at =
    st.via === 'to'
      ? free(ref)
      : st.reroute
        ? st.reroute.eta + Math.max(0, free(ref) - nowMs())
        : free(ref) + footS(st) * 1000;
  const timing = measuredChange((dep - at) / 1000 - stayAtStop(r!, 0), 0, true);
  return spareFrom(timing.spare, !!st.walkEst, timing.stands, timing.level);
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
/** The new look outlines a ride's line only where its colour does not stand out from the map, in a deeper (dark: lighter) tone of its own (JourneyMapParts.swift). */
export const colorsOnMap = lookIs13()
  ? (color: string) => ({ color, edge: tone(color, '#FFFFFF', 3, 0.72), dedge: tone(color, '#151515', 2, 1.45) })
  : routeColors;
function tone(hex: string, ground: string, enough: number, f: number): string {
  const n = parseInt(hex.slice(1), 16),
    of = (v: number) =>
      Math.round(f <= 1 ? v * f : v + (255 - v) * (f - 1))
        .toString(16)
        .padStart(2, '0');
  return '#' + [n >> 16, (n >> 8) & 255, n & 255].map(of).join('') + (contrast(hex, ground) >= enough ? '00' : '');
}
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
