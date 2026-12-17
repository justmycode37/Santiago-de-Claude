import { destMarker } from './search.ts';
import { kDur, kDurExact } from './journey-notes.ts';
import { platformKey } from './platforms.ts';
import { journeyProgress, stopKms } from './tracking.ts';
import { levelShort, platformOf, platformWord, splitPlatform } from './live-vehicles.ts';
import { cumKm, distKm, lengthKm, pointAtKm, splitAtKm } from '../geo.ts';
import type { RoutedWalk, WalkEnd } from './routing.ts';
import { journey, searchState } from './state.ts';
import { SETTINGS } from '../settings.ts';
import { KANTE, type KanteFloorChange, type KanteWalkDir } from '../engine.ts';
import { categoryMode as modeOf, lineColorOf, type LineColor } from '../line-colors.ts';
import { KanteJourney, type Journey, type JourneyPart, type JourneyPlatformAt, type JourneyRide, type JourneyWalk } from '../engine-journey.ts';
import { ll, type Quay, type StopCall } from '../kante-api.ts';
import type { RouteFeature, RouteFeatureProps } from './journey-map.ts';
import { nowMs } from '../now.ts';
import { swissDayLabel, swissHm } from '../swiss-time.ts';

export type LineMode = 'train' | 'tram' | 'bus' | 'boat' | 'cable';
export interface LineLike { category?: string | null; number?: string | null; operator?: string | null; to?: string | null }
export interface JourneyDirection { kind: KanteWalkDir['kind'] | 'arrive'; connector?: string; text: string; coords?: LngLat[] | null; from?: number; to?: number }
interface JourneyLevelChange { from: number; to: number; at: LngLat | null | undefined; text: string }
export interface WalkedPiece { coords: LngLat[]; guess: boolean }
type Without<K extends string> = { [P in K]?: undefined };
type FootKeys = 'lines' | 'walks' | 'floors' | 'walkS' | 'kanteWalk' | 'engineWalks' | 'walked' | 'reroute';
type WalkKeys = 'min' | 'start' | 'toName' | 'final' | 'board' | 'alight';
type ChangeKeys = 'prev' | 'walkMin' | 'points';
type RideKeys = 's' | 'path' | 'stops' | 'stopIdx' | 'depLL' | 'arrLL' | 'depAt' | 'arrAt';
type ArriveKeys = 'destTitle' | 'time' | 'end';
interface JourneyStepBase { prevRide?: JourneyRideStep; nextRide?: JourneyRideStep; _line?: LngLat[]; _lv?: number; _dirs?: JourneyDirection[]; _dirsV?: number }
interface JourneyFootStep extends JourneyStepBase {
  t0: number | null; t1: number | null; lines: LngLat[][]; walks?: RoutedWalk[]; floors?: KanteFloorChange[] | null;
  walkS?: number; walkEst?: boolean; kanteWalk?: boolean; engineWalks?: JourneyWalk[]; ends?: [WalkEnd, WalkEnd][]; walkRev?: number;
  _netFor?: LngLat[][]; _netSig?: string; _netEnds?: string; _modelDrawn?: boolean; _askFor?: LngLat[][]; _askSig?: string; _rowTimed?: boolean;
  toLL?: LngLat; walked?: WalkedPiece[]; reroute?: { eta: number; sPerM: number };
}
export interface JourneyWalkStep extends JourneyFootStep, Without<ChangeKeys | RideKeys | ArriveKeys> {
  type: 'walk'; min: number; start: number | null; toName: string; final?: boolean; next?: JourneyRide; board?: LngLat | null; from?: JourneyRide | null; alight?: LngLat | null;
}
export interface JourneyChangeStep extends JourneyFootStep, Without<WalkKeys | 'from' | RideKeys | ArriveKeys> {
  type: 'change'; prev: JourneyRide; next: JourneyRide; walkMin: number; points: [off: LngLat | null, on: LngLat | null];
}
export interface JourneyRideStep extends JourneyStepBase, Without<WalkKeys | 'from' | 'next' | ChangeKeys | FootKeys | ArriveKeys> {
  type: 'ride'; t0: number | null; t1: number | null; s: JourneyRide; path: LngLat[]; stops: LngLat[]; stopIdx: number[];
  depLL: LngLat | null; arrLL: LngLat | null; depAt: JourneyPlatformAt; arrAt: JourneyPlatformAt; _kms?: number[]; _kmFor?: LngLat[]; pathIdx?: number[];
}
export interface JourneyArriveStep extends JourneyStepBase, Without<'t0' | 't1' | WalkKeys | 'prev' | 'next' | ChangeKeys | FootKeys | RideKeys> {
  type: 'arrive'; destTitle: string; time: number | null | undefined; from: JourneyRide | null; end: LngLat | null;
}
export type JourneyStep = JourneyWalkStep | JourneyChangeStep | JourneyRideStep | JourneyArriveStep;

const LONG_DISTANCE = /^(IC|ICE|ICN|EC|IR|RJ|RJX|TGV|NJ|EN|PE|GEX|BEX|VAE|EXT)$/, FAST_REGIONAL = /^(RE|IRE|RB|TER)$/;
const lineColors = new Map<string, LineColor>();

export function lineColor(j: LineLike): LineColor {
  const cat = (j.category || '').toUpperCase(), num = String(j.number || ''), key = `${j.operator || ''}|${cat}|${num}|${j.to || ''}`;
  let c = lineColors.get(key);
  if (!c) {
    const train = modeOf(cat) === 'train', numbered = /[A-Za-z0-9]/.test(num), long = train && LONG_DISTANCE.test(cat);
    c = lineColorOf(j.operator, long || !numbered ? [] : [cat + num, num], long || (train && (FAST_REGIONAL.test(cat) || !numbered)) ? 'sbb' : 'plain', j.to);
    lineColors.set(key, c);
  }
  return c;
}
export function lineVars<E extends HTMLElement>(el: E, j: LineLike) {
  const c = lineColor(j);
  for (const [k, v] of [['--lc', c.bg], ['--lf', c.fg], ['--ll', c.line], ['--ldl', c.dline], ['--le', c.edge], ['--lde', c.dedge]] as const) {
    if (v) el.style.setProperty(k, v);
    else el.style.removeProperty(k);
  }
  return el;
}

const MODE_ICON = {
  train: '<path d="M7 3h10a3 3 0 0 1 3 3v8a3 3 0 0 1-3 3H7a3 3 0 0 1-3-3V6a3 3 0 0 1 3-3zM4 10h16M8 17l-2 4M16 17l2 4M8.5 13.5h.01M15.5 13.5h.01"/>',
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
export const icon = (name: keyof typeof MODE_ICON) => `<svg viewBox="0 0 24 24" aria-hidden="true">${MODE_ICON[name]}</svg>`;
export { categoryMode as modeOf } from '../line-colors.ts';
export { kDur, kDurExact };

export function lineLabel(j: LineLike) {
  const c = (j.category || '').toUpperCase(), n = /[A-Za-z0-9]/.test(j.number || '') ? String(j.number).replace(/^0+(?=\d)/, '') : '';
  if (!n) return c;
  if (/^(S|SN|R|RE|IR|IC|EC|ICE)$/.test(c)) return /^(S|SN)$/.test(c) ? c + n : `${c} ${n}`;
  return /^(B|T|BUS|TRAM)$/.test(c) ? n : `${c} ${n}`.trim();
}
export function fmtTime(iso: string | number | null | undefined) {
  const t = iso ? new Date(iso).getTime() : NaN;
  return Number.isFinite(t) ? swissHm(t) : '--:--';
}
export const dayLabel = (iso: string | number) => swissDayLabel(new Date(iso).getTime(), nowMs());

export type StopTime = 'arr' | 'dep';
const AIMED = { arr: 'aimedArr', dep: 'aimedDep' } as const;
const ms = (t: number | null | undefined) => (t != null ? t * 1000 : null);
export const stopName = (c: StopCall) => c.quay?.stationName || '';
export const stopUic = (c: StopCall) => KANTE?.uicOf(c.quay?.stationId) || c.quay?.stationId || '';
export const planMs = (c: StopCall | null | undefined, which: StopTime) => ms(c ? c[AIMED[which]] ?? c[which] : null);
export const liveMs = (c: StopCall | null | undefined, which: StopTime) => ms(c?.[which]);
export const hasForecast = (c: StopCall | null | undefined, which: StopTime) => !!c && c[which] != null && c.live && c[AIMED[which]] != null;
export const lateMin = (c: StopCall | null | undefined, which: StopTime) => (c && hasForecast(c, which) ? Math.round((c[which]! - (c[AIMED[which]] ?? c[which]!)) / 60) : 0);
export const isRide = (p: JourneyPart | null | undefined): p is JourneyRide => p?.type === 'ride';
const sameStation = (q: Quay | null | undefined, c: StopCall | null | undefined) => !!(q && c && q.stationId === c.quay?.stationId);
const platformEndOf = (pa: JourneyPlatformAt | null | undefined): WalkEnd => ({
  platform: true, ...(pa?.edge ? { level: pa.edge.level || 0, ref: platformKey(pa.edge.ref) || null } : {}), ...(pa?.quay ? { quay: pa.quay } : {}),
});

function placeRide(s: JourneyRide) {
  const at = s.stops.map((_, k) => KanteJourney.at(s, k)), pts = at.map((a) => a.ll), way = KanteJourney.ridePath(s);
  return {
    path: way ? [pts[0], ...way.path, pts[pts.length - 1]] : pts, stops: pts, pathIdx: way ? way.idx.map((i) => i + 1) : undefined,
    idx: pts.map((_, k) => k), dep: pts[0], arr: pts[pts.length - 1], depAt: at[0], arrAt: at[at.length - 1],
  };
}
export function syncEnds(steps: JourneyStep[]) {
  for (const st of steps) {
    if (st.type !== 'walk' && st.type !== 'change') continue;
    const old = st.ends || [], n = Math.max(1, (st.lines || []).length);
    const from = st.walked ? {} : st.prevRide ? platformEndOf(st.prevRide.arrAt) : old[0]?.[0] || {};
    const to = st.nextRide ? platformEndOf(st.nextRide.depAt) : old[old.length - 1]?.[1] || {};
    const joint = (k: number, side: 0 | 1): WalkEnd => (old.length === n ? old[k][side] : { exact: true });
    st.ends = Array.from({ length: n }, (_, k): [WalkEnd, WalkEnd] => [k === 0 ? from : joint(k, 0), k === n - 1 ? to : joint(k, 1)]);
  }
}

export function buildSteps(conn: Journey, destTitle: string) {
  type PendingWalk = { min: number; lines: LngLat[][]; ends: [WalkEnd, WalkEnd][]; start: number | null; leg: JourneyWalk | null; legs: JourneyWalk[] };
  const empty = (): PendingWalk => ({ min: 0, lines: [], ends: [], start: null, leg: null, legs: [] }), steps: JourneyStep[] = [];
  let walk = empty(), lastRide: JourneyRide | null = null;
  const pushFoot = <T extends JourneyWalkStep | JourneyChangeStep>(st: T, w: PendingWalk) => {
    if (w.leg) {
      st.engineWalks = w.legs;
      KanteJourney.setWalk(st, w.leg);
      if (st.type === 'walk' && st.t0 != null) st.t1 = st.t0 + w.leg.durationS * 1000;
    }
    steps.push(st);
  };
  const pushWalk = (w: PendingWalk, t0: number, extra: Pick<JourneyWalkStep, 'toName' | 'final' | 'next' | 'board' | 'from' | 'alight' | 'toLL'>) =>
    pushFoot<JourneyWalkStep>({ type: 'walk', min: w.min, lines: w.lines, ends: w.ends, start: w.start, t0, t1: t0 + w.min * 60000, ...extra }, w);
  const at = new Map(conn.parts.filter(isRide).map((s) => [s, placeRide(s)]));
  for (let idx = 0; idx < conn.parts.length; idx++) {
    const s = conn.parts[idx];
    if (s.type === 'walk') {
      walk.min += Math.round(KanteJourney.walkSecs(s) / 60);
      walk.start ??= s.dep * 1000;
      walk.leg = s;
      walk.legs.push(s);
      const fromRide = lastRide && sameStation(s.from?.quay, lastRide.to) ? at.get(lastRide)! : null;
      const nextRide = conn.parts.slice(idx + 1).find(isRide);
      const toRide = nextRide && sameStation(s.to?.quay, nextRide.from) ? at.get(nextRide)! : null;
      walk.lines.push([fromRide ? fromRide.arr : ll(s.from?.pos), toRide ? toRide.dep : ll(s.to?.pos)]);
      walk.ends.push([
        fromRide ? platformEndOf(fromRide.arrAt) : idx === 0 ? (searchState.tripStart ? {} : { gps: true }) : { platform: true },
        toRide ? platformEndOf(toRide.depAt) : idx === conn.parts.length - 1 ? {} : { platform: true },
      ]);
      continue;
    }
    const w = walk, here = at.get(s)!;
    walk = empty();
    if (!lastRide) {
      if (w.min > 0) pushWalk(w, w.start ?? conn.t0, { toName: stopName(s.from), next: s, board: here.dep });
    } else {
      const t0 = planMs(lastRide.to, 'arr')!, prev = at.get(lastRide)!;
      const lines = w.lines.length ? w.lines
        : distKm(prev.arr, here.dep) > 0.015 || (prev.arrAt?.edge?.level || 0) !== (here.depAt?.edge?.level || 0) ? [[prev.arr, here.dep]] : [];
      const ends: [WalkEnd, WalkEnd][] = w.lines.length ? w.ends : [[platformEndOf(prev.arrAt), platformEndOf(here.depAt)]];
      const t1 = w.min > 0 ? t0 + w.min * 60000 : planMs(s.from, 'dep');
      pushFoot<JourneyChangeStep>({ type: 'change', prev: lastRide, next: s, walkMin: w.min, lines, ends, points: [prev.arr, here.dep], t0, t1 }, w);
    }
    steps.push({ type: 'ride', s, path: here.path, stops: here.stops, stopIdx: here.idx, pathIdx: here.pathIdx,
      depLL: here.dep, arrLL: here.arr, depAt: here.depAt, arrAt: here.arrAt, t0: planMs(s.from, 'dep'), t1: planMs(s.to, 'arr') });
    lastRide = s;
  }
  const end = lastRide ? at.get(lastRide)!.arr : null;
  if (walk.min > 0 || !lastRide || walk.leg?.door) {
    pushWalk(walk, walk.start ?? (lastRide ? planMs(lastRide.to, 'arr')! : conn.t0),
      { toName: destTitle, final: true, from: lastRide, alight: end, toLL: walk.lines.at(-1)?.at(-1) });
  }
  steps.push({ type: 'arrive', destTitle, time: conn.t1, from: lastRide, end });
  steps.forEach((st, i) => Object.assign(st, {
    prevRide: steps.slice(0, i).reverse().find((x): x is JourneyRideStep => x.type === 'ride'),
    nextRide: steps.slice(i + 1).find((x): x is JourneyRideStep => x.type === 'ride'),
  }));
  applyLiveTimes(steps);
  return steps;
}

export function applyLiveTimes(steps: JourneyStep[]) {
  let end: number | null = null;
  for (const st of steps) {
    if (st.type === 'ride') {
      st.t0 = liveMs(st.s.from, 'dep');
      end = st.t1 = liveMs(st.s.to, 'arr');
    } else if (st.type === 'change') {
      st.t0 = liveMs(st.prev.to, 'arr');
      st.t1 = st.reroute ? st.reroute.eta : st.walkMin > 0 ? st.t0! + st.walkMin * 60000 : liveMs(st.next.from, 'dep');
    } else if (st.type === 'walk' && (st.reroute || st.final)) {
      if (st.final && st.from) st.t0 = liveMs(st.from.to, 'arr');
      if (st.reroute) st.t1 = st.reroute.eta;
      else if (st.from) st.t1 = Math.round((st.t0! + (st.walkS ?? st.min * 60) * 1000) / 60000) * 60000;
      if (st.final) end = st.t1;
    } else if (st.type === 'arrive' && end != null) st.time = end;
  }
}

export const startOf = (steps: readonly JourneyStep[], conn: Journey) => (steps[0]?.type === 'walk' && steps[0].t0 != null ? steps[0].t0 : conn.t0);
export function endOf(steps: readonly JourneyStep[], conn: Journey) {
  const a = steps[steps.length - 1];
  return a?.type === 'arrive' && a.time != null ? a.time : conn.t1;
}
export const journeyStart = () => startOf(journey.steps, journey.conn!);
export const journeyEnd = () => endOf(journey.steps, journey.conn!);
export function changeRoomS(st: JourneyChangeStep): number | null {
  const dep = liveMs(st.next.from, 'dep'), arr = liveMs(st.prev.to, 'arr');
  return dep == null || arr == null ? null : Math.max(0, (dep - arr) / 1000 - (SETTINGS.prefs?.().extraChangeMin || 0) * 60);
}
export function spareOf(st: JourneyChangeStep) {
  const dep = liveMs(st.next.from, 'dep')!;
  const s = st.reroute ? (dep - st.reroute.eta) / 1000 : (dep - liveMs(st.prev.to, 'arr')!) / 1000 - (st.walkS ?? (st.walkMin || 0) * 60);
  const level = s < 0 ? 'missed' : s < 120 ? 'tight' : 'ok', extra = SETTINGS.prefs?.().extraChangeMin || 0, short = extra > 0 && s < extra * 60, est = !!st.walkEst;
  const text = !est ? `${kDurExact(s)} to spare` : s < 60 ? 'Less than a minute to spare' : `About ${kDur(Math.floor(s / 60) * 60)} to spare`;
  return { s, level, extra, short, est, easy: level === 'ok' && !short && !est, text };
}
export const stepCoords = (st: JourneyStep) => [
  ...(st.lines || []).flat(), ...(st.path || []), ...((st.points?.filter(Boolean) as LngLat[]) || []), ...(st.board ? [st.board] : []), ...(st.alight ? [st.alight] : []),
  ...(st.type === 'arrive' ? [...(destMarker._map ? [destMarker.getLngLat().toArray()] : []), ...(st.end ? [st.end] : [])] : []),
];
export function splitLine(cs: LngLat[], frac: number): [LngLat[], LngLat[], LngLat] {
  const cum = cumKm(cs), total = cum[cum.length - 1], km = frac * total;
  return cs.length < 2 || !(km <= total) ? [cs, [cs[cs.length - 1]], cs[cs.length - 1]] : splitAtKm(cs, cum, km);
}
function pointAlong(cs: LngLat[], km: number): LngLat | undefined {
  if (!cs || cs.length < 2) return cs?.[0];
  const cum = cumKm(cs), total = cum[cum.length - 1];
  return pointAtKm(cs, cum, km >= 0 ? Math.min(km, total / 2) : Math.max(total / 2, total + km));
}
export function levelChange(st: JourneyStep): JourneyLevelChange | null {
  if (st.type !== 'walk' && st.type !== 'change') return null;
  const walk = (st.lines || []).flat();
  const from = st.type === 'walk' && !st.final ? 0 : st.walked ? 0 : st.prevRide?.arrAt?.edge?.level ?? 0;
  const to = st.type === 'walk' && st.final ? 0 : st.nextRide?.depAt?.edge?.level ?? 0;
  const at = st.type === 'change' ? (walk.length > 1 ? splitLine(walk, 0.5)[2] : st.points[1]) : pointAlong(walk, st.final ? 0.03 : -0.03);
  return from === to ? null : { from, to, at, text: `Go ${to < from ? 'down' : 'up'} to ${to === 0 ? 'street level' : 'level ' + levelShort(to)}` };
}
function signId(st: JourneyRideStep) {
  const raw = platformOf(st.s.from), label = splitPlatform(raw === '–' ? '' : raw).num || st.depAt?.edge?.ref || '';
  return `sg|l|${label}|${label ? platformWord(st.s.line) : ''}`;
}
export function routedSpan(w: RoutedWalk, n: number): [number, number] {
  const a = w.approxTo != null && w.approxTo < n - 1 ? w.approxTo : 0;
  return [a, w.approxFrom != null && w.approxFrom >= a ? w.approxFrom : n - 1];
}

type RideParts = ReturnType<typeof import('../live-lines.ts').rideTunnelParts>;
export const journeyRailParts = new WeakMap<LngLat[], RideParts>();

export function stepFeatures(steps: JourneyStep[]) {
  const f: RouteFeature[] = [], p = journeyProgress();
  const doneAt = (step: number, km?: number) => !!p && (step < p.i || (km != null && step === p.i && km <= p.kmIn));
  const add = (geometry: RouteFeature['geometry'], properties: RouteFeatureProps) => f.push({ type: 'Feature', properties, geometry });
  const line = (cs: LngLat[] | undefined, kind: 'ride' | 'walk' | 'wcov' | 'depth', step: number, extra?: Partial<RouteFeatureProps>) =>
    cs && cs.length > 1 && add({ type: 'LineString', coordinates: cs }, { kind, step, ...extra });
  const pt = (c: LngLat | null | undefined, props: RouteFeatureProps) => c && add({ type: 'Point', coordinates: c }, props);
  const doneLine = (cs: LngLat[] | undefined, kind: 'ride' | 'walk' | 'wcov' | 'depth', step: number, from: number, extra?: Partial<RouteFeatureProps>) => {
    if (!cs || cs.length < 2) return;
    if (!p || step > p.i) return line(cs, kind, step, extra);
    const len = lengthKm(cs), k = (p.walkedKmIn ?? p.kmIn) - from;
    if (step < p.i || k >= len) return line(cs, kind, step, { ...extra, done: true });
    if (k <= 0) return line(cs, kind, step, extra);
    const [a, b] = splitLine(cs, k / len);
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
        const [a, b] = routedSpan(w, l.length);
        if (a) doneLine(l.slice(0, a + 1), 'walk', i, from, { approx: true });
        let at = from + lengthKm(l.slice(0, a + 1)), start = a, runAt = at, lastUnder = false, lastCovered = false;
        const covered = new Map<number, string>();
        for (const c of w.covered || []) {
          const x = c.from ?? l.indexOf(c.coords[0]), y = c.to ?? x + c.coords.length - 1;
          if (x >= 0) for (let j = x; j < y; j++) covered.set(j, c.kind);
        }
        const isLift = (q: LngLat) => st.floors?.some((m) => m.connector === 'lift' && m.at[0] === q[0] && m.at[1] === q[1]);
        const emit = (end: number) => {
          const part = l.slice(start, end + 1);
          if (isLift(part[0]) && part.every((q) => q[0] === part[0][0] && q[1] === part[0][1])) return;
          doneLine(part, 'walk', i, runAt, lastUnder ? { under: true } : undefined);
          if (lastCovered) doneLine(part, 'wcov', i, runAt);
        };
        for (let j = a; j < b; j++) {
          const h = w.levels?.[j] ?? 0, next = w.levels?.[j + 1] ?? 0;
          const under = Math.min(h, next) < 0 || covered.get(j) === 'underpass', roof = covered.has(j) && !under;
          if (j > a && (under !== lastUnder || roof !== lastCovered)) {
            emit(j);
            if (under !== lastUnder && !isLift(l[j])) pt(l[j], { kind: 'portal', step: i, img: 'portal', done: doneAt(i, at) });
            start = j;
            runAt = at;
          }
          lastUnder = under;
          lastCovered = roof;
          const len = distKm(l[j], l[j + 1]);
          if ((h || next) && len) {
            const n = Math.min(32, Math.max(1, Math.ceil(Math.abs(next - h) * 4)));
            let prev = l[j];
            for (let m = 1; m <= n; m++) {
              const frac = m / n, pos: LngLat = m === n ? l[j + 1] : [l[j][0] + (l[j + 1][0] - l[j][0]) * frac, l[j][1] + (l[j + 1][1] - l[j][1]) * frac];
              const level = h + (next - h) * ((m - 0.5) / n), band = Math.min(8, Math.round(4 * Math.log2(1 + Math.abs(level))));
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
      const c = lineColor(st.s.line), colors = { color: c.line, dcolor: c.dline };
      let km = 0;
      for (const part of journeyRailParts.get(st.path) || [{ coords: st.path, under: false, portal: false }]) {
        doneLine(part.coords, 'ride', i, km, part.under ? { ...colors, under: true } : colors);
        if (part.portal) pt(part.coords[0], { kind: 'portal', step: i, img: 'portal', done: doneAt(i, km) });
        km += lengthKm(part.coords);
      }
      const kms = p?.i === i ? stopKms(st) : null;
      st.stops.slice(1, -1).forEach((q, m) => pt(q, { kind: 'stop', step: i, end: false, done: doneAt(i, kms ? kms[m + 1] : undefined), ...colors }));
      pt(st.arrLL, { kind: 'stop', step: i, end: true, done: doneAt(i), ...colors });
      pt(st.depLL, { kind: 'sign', step: i, img: signId(st), sort: 10 });
    }
    const lvl = st.floors ? null : levelChange(st);
    const lvls = lvl?.at ? [{ at: lvl.at, from: lvl.from, to: lvl.to, connector: '' }] : st.floors || [];
    for (const m of lvls) pt(m.at, { kind: 'lvl', step: i, done: doneAt(i), img: `lv|${m.to > m.from ? 'u' : 'd'}|${levelShort(m.to)}${m.connector ? '|' + m.connector : ''}` });
  });
  const first = steps[0], start = first?.type === 'walk' ? first.walked?.[0]?.coords[0] ?? first.lines[0]?.[0] : null;
  if (start) pt(start, { kind: 'pin', step: 0, img: 'pin|from' });
  return f;
}

export function footPieces(st: JourneyStep): WalkedPiece[] {
  const out: WalkedPiece[] = [];
  (st.lines || []).forEach((l, k) => {
    const w = st.walks?.[k];
    if (!w || w.approx) return void out.push({ coords: l, guess: true });
    const [a, b] = routedSpan(w, l.length);
    for (const [x, y, guess] of [[0, a, true], [a, b, false], [b, l.length - 1, true]] as const) if (y > x) out.push({ coords: l.slice(x, y + 1), guess });
  });
  return out;
}
