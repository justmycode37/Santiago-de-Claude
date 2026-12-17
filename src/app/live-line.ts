import { gpsOn, userLngLat } from './location.ts';
import { setRoute } from './journey-map.ts';
import { fmtTime, hasForecast, lateMin, liveMs, spareOf, stepFeatures, stopName, type JourneyChangeStep, type JourneyRideStep } from './journey-steps.ts';
import { journeyProgress, rideGone, stopKms, tripLayout } from './tracking.ts';
import { rideTrip } from './live-engine.ts';
import { fmtDist } from '../util.ts';
import { platformOf, platformWord, splitPlatform } from './live-vehicles.ts';
import { h, kBadge, kDelay, quayOf } from './sheet.ts';
import { renderHead } from './sheet-content.ts';
import { startJourney, updateProgress } from './pill.ts';
import { journey, searchState, tracking } from './state.ts';
import { setField } from './trip-ends.ts';
import { startMarker } from './search.ts';
import { KANTE_LIVE, type KanteRunOrWait } from '../live.ts';
import { SETTINGS } from '../settings.ts';
import type { JourneyRide } from '../engine-journey.ts';

type LiveLinePart = string | HTMLElement | null;
interface LiveLine {
  kind: 'off' | 'gps' | 'est'; parts: LiveLinePart[]; replan?: boolean;
  rest?: string; restLevel?: KanteRunOrWait['level'] | null; alight?: boolean; alightKey?: string;
}

const off = (...parts: LiveLinePart[]): LiveLine => ({ kind: 'off', parts, replan: true });
const boardName = (r: JourneyRideStep) => {
  const raw = platformOf(r.s.from), num = splitPlatform(raw === '–' ? '' : raw).num || r.depAt?.edge?.ref || '';
  return num ? `${platformWord(r.s.line)} ${num}` : stopName(r.s.from);
};
const leaves = (t: number, now: number, r?: JourneyRide) => {
  const m = Math.round((t - now) / 60000);
  if (m < 0 && r && rideGone(r) !== 'measured') return `due ${fmtTime(t)} · no departure reported yet`;
  return m > 0 ? `in ${m} min` : m === 0 ? 'leaving now' : `left ${-m} min ago`;
};
const lateTag = (m: number) => (m > 0 ? kDelay(m) : '');
const depTail = (r: JourneyRideStep): LiveLinePart[] => {
  const q = quayOf(r, 'dep');
  return [lateTag(lateMin(r.s.from, 'dep')), q?.planned ? h('b', 'plat-move', ` · ${q.word} ${q.planned} → ${q.label}`) : null];
};
function onBoard(kind: 'gps' | 'est', st: JourneyRideStep, idx: number, n: number): LiveLine {
  const j = st.s.line, name = stopName(st.s.to), to = h('b', 'stop-name', name);
  return n <= 1
    ? { kind, alight: true, alightKey: `${idx}|${j.name}|${name}`, parts: [kBadge(j), n === 1 ? ' Next stop: ' : ' Get off at ', to, ...(n === 1 ? [' · get off'] : [])] }
    : { kind, parts: [kBadge(j), ' Get off at ', to, ` · ${n} stops · ${fmtTime(liveMs(st.s.to, 'arr'))}`, lateTag(lateMin(st.s.to, 'arr'))] };
}

export function liveParts(now: number): LiveLine | null {
  const t = tracking.track && gpsOn() ? tracking.track : null, steps = journey.steps;
  if (t?.off) return off(`Off the route · ${fmtDist(t.d)} away`);
  if (t?.missed) return off('Missed ', kBadge(t.missed.s.line), `? It ${rideGone(t.missed.s) === 'measured' ? 'left' : 'was due'} at ${fmtTime(t.missed.t0)}`);
  const cancelled = steps.find(
    (st, i) => st.type === 'ride' && st.s.legs.some((_, n) => rideTrip(st.s, n, true)?.cancelled) && (!t || i >= t.i) && now < st.t1!,
  ) as JourneyRideStep | undefined;
  if (cancelled) return off(kBadge(cancelled.s.line), ' is cancelled');
  const fromIdx = t ? t.i + (!t.arrived && steps[t.i].type !== 'ride' && !steps[t.i].final ? 1 : 0) : 0;
  const broken = steps.find((st, i) => {
    if (st.type !== 'change' || i < fromIdx) return false;
    const arr = liveMs(st.prev.to, 'arr'), dep = liveMs(st.next.from, 'dep');
    return (hasForecast(st.prev.to, 'arr') || hasForecast(st.next.from, 'dep')) && arr != null && dep != null && (now < dep || now < arr) && spareOf(st).s < 0;
  }) as JourneyChangeStep | undefined;
  if (broken) {
    const dep = liveMs(broken.next.from, 'dep')!, gone = dep <= now && rideGone(broken.next) === 'measured';
    return off(`Not enough time to change at ${stopName(broken.next.from)} · `, kBadge(broken.next.line), ` ${gone ? 'left' : dep <= now ? 'was due' : 'leaves'} ${fmtTime(dep)}`);
  }
  if (t) {
    if (t.arrived) return { kind: 'gps', parts: ['You have arrived'] };
    const st = steps[t.i], left = Math.max(0, tripLayout().lens[t.i] - t.kmIn) * 1000;
    if (st.type === 'ride') {
      return t.kmIn < 0.05 && (now < st.t0! || rideGone(st.s) !== 'measured')
        ? { kind: 'gps', parts: [`At ${boardName(st)} · `, kBadge(st.s.line), ` ${leaves(st.t0!, now, st.s)}`, ...depTail(st)] }
        : onBoard('gps', st, t.i, stopKms(st).filter((k) => k > t.kmIn + 0.03).length);
    }
    const r = st.nextRide;
    if (st.final || !r) return { kind: 'gps', parts: [`${fmtDist(left)} to ${st.toName || 'your destination'}`] };
    const board = boardName(r), where = left < 30 ? `At ${board} ·` : `${fmtDist(left)} to ${board} ·`, leftS = (r.t0! - now) / 1000;
    const hr = left >= 30 && leftS > -30 && leftS <= 1200
      ? KANTE_LIVE.runOrWait(leftS, st.reroute?.sPerM != null ? left * st.reroute.sPerM : left / ((SETTINGS.prefs?.().walkKmh || 4.7) / 3.6)) : null;
    return { kind: 'gps', rest: hr?.text || '', restLevel: hr?.level, parts: [h('span', 'live-lead', where, kBadge(r.s.line)), ` ${leaves(r.t0!, now, r.s)}`, ...depTail(r)] };
  }
  const ride = steps.find((st): st is JourneyRideStep => st.type === 'ride' && st.t0 != null && now >= st.t0 && now <= st.t1!);
  if (ride) return onBoard('est', ride, steps.indexOf(ride), ride.s.stops.slice(1).filter((c) => (liveMs(c, 'arr') ?? liveMs(c, 'dep') ?? 0) > now).length);
  const r = steps.find((st): st is JourneyRideStep => st.type === 'ride' && st.t0 != null && st.t0 > now);
  return r && r.t0! - now < 3600000 ? { kind: 'est', parts: [kBadge(r.s.line), ` leaves ${boardName(r)} ${leaves(r.t0!, now)}`, ...depTail(r)] } : null;
}

export const renderLive = () => { renderHead(); };
export function replan() {
  if (!journey.dest) return;
  journey.query = { mode: 'dep', date: '', time: '' };
  if (searchState.tripStart && tracking.track && gpsOn() && userLngLat) {
    searchState.tripStart = null;
    setField('from', '');
    startMarker.remove();
  }
  startJourney(journey.dest, true);
}
let progressQueued = false;
export function scheduleProgress() {
  if (progressQueued) return;
  progressQueued = true;
  requestAnimationFrame(() => {
    progressQueued = false;
    updateProgress();
  });
}
export function redrawRoute(force?: boolean) {
  const p = journeyProgress(), key = p ? `${p.i}|${Math.round((p.walkedKmIn ?? p.kmIn) * 200)}` : '-';
  if (!force && key === journey.routeKey) return;
  journey.routeKey = key;
  setRoute(stepFeatures(journey.steps));
}
