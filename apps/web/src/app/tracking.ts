import { Mark } from '../map-engine/marks.ts';
import { hillOf } from './hill.ts';
import { map } from './map.ts';
import { showToast } from '../toast.ts';
import { startPin } from './journey-map.ts';
import { gpsOn, userLngLat, userMarker } from './location.ts';
import {
  hasForecast,
  icon,
  lineLabel,
  lineVars,
  liveMs,
  modeOf,
  stopKms,
  stopName,
  type JourneyRideStep,
  type JourneyStep,
} from './journey-steps.ts';
export { stopKms };
import { rideTrip } from './live-engine.ts';
import { vehUpdate } from './live-vehicles.ts';
import { developerMode, mk } from '../dom.ts';
import {
  bearingDeg,
  boxAround,
  cumKm,
  cumOf,
  distKm,
  lengthKm,
  lngLat,
  mercX,
  mercY,
  pointAtKm,
  projectOnto,
  tileKey,
} from '../geo.ts';
import type { Fix } from '../gps-filter.ts';
import { rulesNow } from '../rules.ts';
import { journeyRules } from '../plan-flow.ts';
import type { HillCue } from '../walk-start.ts';
import type { RoutedWalk } from './routing.ts';
import { journey, tracking, type JourneyOrigin } from './state.ts';
import { viasOf } from '../shared-journey.ts';
import type * as FollowWire from '../follow-wire.ts';
import { follow, lastView, trackingView } from './follow.ts';
import { KANTE_LIVE } from '../live.ts';
import { enginePosition, isLiveTrip, passings } from '../live-position.ts';
import * as LiveWire from '../live-wire.ts';
import type { JourneyRide } from '../engine-journey.ts';
import { engineNow, nowMs, toNow } from '../now.ts';
import { dotOnMap } from './own-vehicle.ts';
import { tripKey } from '../own.ts';
import { LiveState, PositionState, ll, type RideLeg, type StopCall, type Trip } from '../kante-api.ts';

/** `ended`: by its times it is over. */
export interface TimedPlace extends FollowWire.Position {
  ended?: boolean;
  walkedKmIn?: number | null;
}
const pointAlong = (cs: LngLat[], km: number): LngLat | null => (cs.length ? pointAtKm(cs, cumOf(cs), km) : null);
const activeTrack = () => (tracking.track && !tracking.track.off && gpsOn() ? tracking.track : null);
export function stepLine(st: JourneyStep): LngLat[] {
  if (st._lv === tracking.geoVersion) return st._line!;
  const cs =
    st.type === 'ride'
      ? (st.path ?? [])
      : [...(st.walked || []).flatMap((pc) => pc.coords), ...(st.lines || []).flat()];
  return Object.assign(st, {
    _lv: tracking.geoVersion,
    _line: cs.length || st.type !== 'change' ? cs || [] : ((st.points ?? []).filter(Boolean).slice(-1) as LngLat[]),
  })._line!;
}
export const stepKm = (st: JourneyStep) => lengthKm(stepLine(st));
let layCache: { v: number; steps: JourneyStep[]; lens: number[]; km0: number[]; total: number } | null = null;
export function tripLayout(): NonNullable<typeof layCache> {
  if (layCache?.v === tracking.geoVersion && layCache.steps === journey.steps) return layCache;
  const lens = journey.steps.map(stepKm),
    km0 = lens.map((_, i) => lens.slice(0, i).reduce((a, b) => a + b, 0));
  return (layCache = {
    v: tracking.geoVersion,
    steps: journey.steps,
    lens,
    km0,
    total: lens.reduce((a, b) => a + b, 0),
  });
}
export const nearestOnLine = (cs: LngLat[], p: LngLat): { d: number; km: number } =>
  ((q) => (q ? { d: q.d, km: q.km } : { d: Infinity, km: 0 }))(projectOnto(cs, cumKm(cs), p));
const timeProgress = (now = nowMs()): TimedPlace | null => {
  const view = trackingView(now);
  return view?.progress ? { ...view.progress, ended: view.ended } : null;
};
export const tripLive = (now = nowMs()) => trackingView(now)?.live === true;
export function rideGone(s: JourneyRide): 'measured' | 'unconfirmed' {
  const seq = s.legs?.[0]?.from?.seq,
    trip = rideTrip(s, 0, true),
    info = trip && KANTE_LIVE.liveInfoOf(trip);
  return info?.observedSeq != null && seq != null && (info.observedSeq > seq || KANTE_LIVE.depMeasured(info, seq))
    ? 'measured'
    : 'unconfirmed';
}
export function placeUserDot() {
  if (!userLngLat) return;
  const dot = lastView()?.dot;
  userMarker.move(dotOnMap() ?? (dot ? lngLat(dot) : userLngLat));
  startPin(userLngLat);
}
// (in its vehicle, or while the map goes along with it, the dot moves with the map)
map.hear('drawn', () => {
  const at = userMarker.isOn && dotOnMap();
  if (at) userMarker.move(at);
});
export function trackJourney() {
  follow();
  placeUserDot();
}
export function journeyProgress(): TimedPlace | null {
  if (journey.list || !journey.steps.length) return null;
  const t = activeTrack();
  if (!t) return timeProgress();
  const p = trackingView()?.progress;
  return p ? { ...t, ...p } : null;
}
export interface Aboard {
  leg: RideLeg;
  last: StopCall;
  lastSeq: number;
  nextSeq: number;
}
export function aboardNow(now = nowMs(), continuing = false): Aboard | null {
  const view = trackingView(now),
    x = view?.onward.aboard;
  if (
    !x ||
    (continuing && view.onward.start !== 'vehicle') ||
    (!view.gps && !document.body.classList.contains('following'))
  )
    return null;
  const st = journey.steps[x.step] as JourneyRideStep;
  return {
    leg: st.s.legs.find((leg) => tripKey(leg) === x.key)!,
    last: st.s.stops[x.stop],
    lastSeq: x.lastSeq,
    nextSeq: x.nextSeq,
  };
}
export const strayed = () => lastView()?.onward.strayed ?? null;
export const fromStop = (stop: StopCall): JourneyOrigin => ({ ll: ll(stop.quay?.pos), label: stopName(stop) });
/** Where another way begins when neither a vehicle nor a position now says: at a stop of the trip, or where a position last had you on it. */
export function startAgain(now = nowMs()): JourneyOrigin | null {
  const { start, last, restart: at } = trackingView(now)?.onward ?? {};
  if (start === 'stop' && last) {
    const st = journey.steps[last.step] as JourneyRideStep;
    return fromStop(last.call == null ? st.s.to : st.s.stops[last.call]);
  }
  return start === 'restart' && at
    ? { ll: lngLat(at.ll), label: 'Your location', you: true, at: at.t - toNow(0) }
    : null;
}
let asked: number | null = null;
/** Whether they have been at a via, which only they know. No answer is no. */
export function askVia(q: FollowWire.ViaAsked | null) {
  const via = q && viasOf(journey.via)[q.via];
  if (asked === (q?.id ?? null)) return;
  asked = q?.id ?? null;
  if (!q || !via) return;
  const say = (yes: boolean) => void follow({ been: { id: q.id, yes } });
  showToast(
    ['Have you been to', { asIs: `${via.title}?` }],
    10000,
    [
      { label: 'Yes', run: () => say(true) },
      { label: 'No', run: () => say(false) },
    ],
    () => say(false),
  );
}
export const sayViaLeftOut = () =>
  void (
    journey.via &&
    showToast(
      [
        { asIs: journey.via.title },
        'is too close to the start or destination to route through it. Planned without it this time.',
      ],
      6000,
    )
  );
export const gpsPlace = () => {
  const t = userLngLat && gpsOn() ? tracking.track : null;
  return { t, p: t && t.sure, here: t ? userLngLat : null };
};
if (tracking?.hooks) Object.assign(tracking.hooks, { gpsPlace, journeyProgress });
export function progressTime() {
  const t = activeTrack(),
    st = t && !t.arrived ? journey.steps[t.i] : null,
    len = t ? tripLayout().lens[t.i] : 0;
  if (!t || (st && (st.t0 == null || st.t1 == null))) return { t: nowMs(), gps: false };
  return {
    t: t.arrived
      ? Infinity
      : st!.t0! + (st!.t1! - st!.t0!) * (len ? Math.min(1, (journeyProgress()?.kmIn ?? t.kmIn) / len) : 1),
    gps: true,
  };
}
const mkMarker = (cls: string, k: string, v: string, el = mk('div', cls)) => (
  el.setAttribute(k, v), [el, new Mark(el)] as const
);
const nowEl = mk('div', 'route-now');
nowEl.setAttribute('aria-hidden', 'true');
export const nowMarker = new Mark(nowEl);
/** Where they are by the times, while no position says it and the map does not have the vehicle they ride. */
export function updateNowMarker() {
  const now = nowMs(),
    place = journey.list || gpsOn() ? null : timeProgress(now),
    step = place && journey.steps[place.i],
    isDrawn = step?.type === 'ride' && step.s.legs.some((leg) => map.hit(`vehicles.${tripKey(leg)}`, 0, 0)),
    at = step && !place.ended && !isDrawn ? pointAlong(stepLine(step), place.kmIn) : null;
  map.tellLive({ mine: ((leg) => leg && tripKey(leg))(aboardNow(now)?.leg) ?? null });
  vehUpdate(); // (another ride may be under way by now)
  nowEl.title = developerMode() ? 'Estimated from the live timetable (no GPS)' : 'Estimated position';
  if (at) nowMarker.show(map, at);
  else nowMarker.remove();
}
export function walkingGrade(path: RoutedWalk, fix: Fix | null, now: number, metres: number): HillCue | null {
  const origin = path.coords[0],
    ask = rulesNow();
  if (!origin || !fix || !ask) return null;
  const isThere = ask<boolean>('slope', { at: { origin, p: fix.ll, acc: fix.acc, age: now - fix.t, metres } });
  return isThere ? hillOf(path) : null;
}
