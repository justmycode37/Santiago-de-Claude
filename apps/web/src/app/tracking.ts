import * as maplibregl from 'maplibre-gl';
import { map } from './map.ts';
import { showToast } from '../toast.ts';
import { startPin } from './journey-map.ts';
import { fixAge, fixTime, gpsOn, recentFixList, takenFix, userAccuracy, userLngLat, userMarker } from './location.ts';
import { destMarker } from './search.ts';
import {
  AT_STOP_KM,
  footEnd,
  gotAt,
  hasForecast,
  icon,
  journeyEnd,
  lineLabel,
  lineVars,
  liveMs,
  modeOf,
  movedOff,
  platformKm,
  rolling,
  routedSpan,
  stopKms,
  stopName,
  viaNow,
  viaOnward,
  type JourneyRideStep,
  type JourneyStep,
} from './journey-steps.ts';
export { stopKms };
import { rideTrip } from './live-engine.ts';
import { vehShowsTrip } from './live-vehicles.ts';
import { MODE_NAME } from './sheet.ts';
import { goToStep } from './pill.ts';
import { developerMode, mk } from '../dom.ts';
import {
  bearingDeg,
  boxAround,
  boxesOf,
  cumKm,
  cumOf,
  distKm,
  distM,
  kxAt,
  lengthKm,
  mercX,
  mercY,
  pointAtKm,
  projectOnSeg,
  projectOnto,
  tileKey,
} from '../geo.ts';
import type { Fix } from '../gps-filter.ts';
import { rulesNow } from '../rules.ts';
import { hillStart, type HillCue, type StreetSegment } from '../walk-start.ts';
import type { RoutedWalk } from './routing.ts';
import { journey, searchState, tracking, type JourneyOrigin, type JourneyVia } from './state.ts';
import { rideTrouble } from './ride-trouble.ts';
import { SETTINGS } from '../settings.ts';
import { viasOf } from '../shared-journey.ts';
import { noteFix } from './walk-reroute.ts';
import { noteArrival, onArrivalPlatform } from './arrival-platform.ts';
import { KANTE_LIVE, type KanteAdvancedPosition } from '../live.ts';
import type { JourneyRide } from '../engine-journey.ts';
import { engineNow, nowMs, toNow } from '../now.ts';
import { ownDot, ownMap } from './own-vehicle.ts';
import { LiveState, PositionState, ll, type RideLeg, type StopCall, type Trip } from '../kante-api.ts';

interface TripPlace {
  i: number;
  kmIn: number;
  walkedKmIn?: number;
}
export interface TimedPlace extends TripPlace {
  ended?: boolean;
}
export interface TripSnap extends TripPlace {
  cost: number;
  d: number;
  km: number;
  guess?: boolean;
}
export interface TrackState extends TripSnap {
  v: number;
  offCount: number;
  offAt?: number;
  off: boolean;
  backCount?: number;
  onRoute?: boolean;
  lastOn?: { i: number; kmIn: number };
  missed?: JourneyRideStep | null;
  arrived?: boolean;
  /** Metres along the platform you got off at to your walk (`onArrivalPlatform`). */
  aside?: number;
}
type VehicleState = { km: number; at?: string | null; from?: string | null; to?: string | null } & (
  | { engine: KanteAdvancedPosition; tNow: number; trip: Trip }
  | { engine?: undefined; tNow?: undefined; trip?: undefined }
);
type MapTile = NonNullable<ReturnType<(typeof map.style.tileManagers)[string]['getTileByID']>>;
const POOR_ACC = 50,
  OFF_ACC = 150,
  OFF_POOR_MS = 8000,
  BOARDED_KM = 0.3,
  RIDE_STALE_MS = 15000,
  ASK_MS = 10000;
/** How late you may be at a stop you walk to, and still get on (s): nobody walks to the second. */
const CATCH_S = 60;
const ROLLING = { ms: 8000, windowMs: 20000, speed: 6, maxAcc: 30, maxAccMoving: 60, jump: 0.7 };
const MISSED_MS = { measured: 90000, forecast: 3 * 60000, timetable: 8 * 60000 };
const streetCache = new WeakMap<MapTile, StreetSegment[]>(),
  resolvedGrade = new WeakMap<RoutedWalk, HillCue | null>();
const offWeight = (acc: number) => Math.min(1, Math.max(0.3, 30 / Math.max(1, acc)));
const pointAlong = (cs: LngLat[], km: number): LngLat | null => (cs.length ? pointAtKm(cs, cumOf(cs), km) : null);
export const walkedPoints = (st: JourneyStep) => (st.walked || []).reduce((n, pc) => n + pc.coords.length, 0);
const activeTrack = () => (tracking.track && !tracking.track.off && gpsOn() ? tracking.track : null);
const isRoutedFoot = (st: JourneyStep | null | undefined) =>
  !!st && st.type !== 'ride' && (st.walks || []).some((w) => w?.net && !w.approx);
const tripEndPoint = () =>
  journey.steps
    .map(stepLine)
    .filter((cs) => cs.length)
    .at(-1)
    ?.at(-1) ?? null;
export function stepLine(st: JourneyStep): LngLat[] {
  if (st._lv === tracking.geoVersion) return st._line!;
  const cs =
    st.type === 'ride' ? st.path : [...(st.walked || []).flatMap((pc) => pc.coords), ...(st.lines || []).flat()];
  return Object.assign(st, {
    _lv: tracking.geoVersion,
    _line: cs.length || st.type !== 'change' ? cs || [] : (st.points.filter(Boolean).slice(-1) as LngLat[]),
  })._line!;
}
export const stepKm = (st: JourneyStep) => lengthKm(stepLine(st));
let layCache: { v: number; steps: JourneyStep[]; lens: number[]; km0: number[]; total: number } | null = null;
export function tripLayout() {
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
function engineVehicle(st: JourneyRideStep, now: number): VehicleState | null {
  const { s } = st,
    name = (x: number) => s.stops[x] && stopName(s.stops[x]);
  const n = s.legs.reduce(
    (cur, leg, x) =>
      x && (liveMs(s.stops[s.seqIdx[x].get(leg.from?.seq ?? -1) ?? -1], 'dep') ?? Infinity) <= now ? x : cur,
    0,
  );
  const trip = rideTrip(s, n),
    tNow = engineNow() + (now - nowMs()) / 1000;
  const p = trip?.position ? KANTE_LIVE.advance(trip.position, trip.calls, tNow) : null;
  const r = p ? KANTE_LIVE.rideKm(p, s.seqIdx[n], stopKms(st), st.stopIdx || []) : null;
  return r
    ? {
        km: r.km,
        ...(r.at != null ? { at: name(r.at) } : { from: name(r.from), to: name(r.to) }),
        engine: p!,
        tNow,
        trip: trip!,
      }
    : null;
}
function timedVehicle(st: JourneyRideStep, now: number): VehicleState | null {
  const kms = stopKms(st),
    pts = (st.stopIdx || []).flatMap((k, m) => {
      const stop = st.s.stops[k],
        a = liveMs(stop, 'arr'),
        d = liveMs(stop, 'dep');
      return (a ?? d) != null && kms[m] != null
        ? [{ km: kms[m], a: (a ?? d)!, d: (d ?? a)!, name: stopName(stop) }]
        : [];
    });
  if (pts.length < 2 || now < pts[0].d || now > pts.at(-1)!.a) return null;
  for (let n = 0; n < pts.length - 1; n++) {
    const p = pts[n],
      q = pts[n + 1];
    if (now <= p.d) return { km: p.km, at: p.name };
    if (now < q.a)
      return { km: p.km + (q.km - p.km) * ((now - p.d) / Math.max(1, q.a - p.d)), from: p.name, to: q.name };
  }
  return { km: pts.at(-1)!.km, at: pts.at(-1)!.name };
}
export const vehicleState = (st: JourneyRideStep, now: number): VehicleState | null =>
  engineVehicle(st, now) || timedVehicle(st, now);
function timeProgress(now = nowMs()): TimedPlace | null {
  let last: TimedPlace | null = null;
  for (const [i, st] of journey.steps.entries()) {
    if (st.t0 == null || st.t1 == null) continue;
    if (now < st.t0) return last;
    const len = tripLayout().lens[i];
    if (now < st.t1)
      return {
        i,
        kmIn:
          (st.type === 'ride'
            ? vehicleState(st, now)?.km
            : st.type === 'change' && st.walkMin > 0
              ? Math.min(1, (now - st.t0) / (st.walkMin * 60000)) * len
              : null) ?? ((now - st.t0) / Math.max(1, st.t1 - st.t0)) * len,
      };
    last = { i, kmIn: len };
  }
  return last && { ...last, ended: true };
}
// (from the earlier of its start as planned and as it now stands: a big delay does not switch the live times off)
export const tripLive = (now = nowMs()) =>
  ((t0) => t0 != null && now >= Math.min(t0, journey.conn?.t0 ?? t0) - 30 * 60000 && now <= journeyEnd() + 30 * 60000)(
    journey.steps.find((st) => st.t0 != null)?.t0,
  );
function guessedKm(st: JourneyStep, cum: number[]): [number, number][] {
  if (st.type === 'ride') return [];
  let o = walkedPoints(st);
  return (st.lines || []).flatMap((l, k) => {
    const w = st.walks?.[k],
      base = o,
      z = (o += l.length) - 1;
    if (l.length <= 1) return [];
    if (!w || w.approx) return [[cum[base], cum[z]] as [number, number]];
    if (w.approxTo == null && w.approxFrom == null) return [];
    const [a, b] = routedSpan(w, l.length);
    return [
      ...(a > 0 ? [[cum[base], cum[base + a]] as [number, number]] : []),
      ...(b < l.length - 1 ? [[cum[base + b], cum[z]] as [number, number]] : []),
    ];
  });
}
function snapBoth(
  p: LngLat,
  ref: number,
  now: number,
  reach?: { lo: number; hi: number } | null,
  dw = 1,
): { best: TripSnap | null; free: TripSnap | null } {
  const lay = tripLayout(),
    kx = kxAt(p[1]);
  let best: TripSnap | null = null,
    free: TripSnap | null = null;
  // (who has got off is on the way from there, however near the line is)
  const off = tracking.gotOff ? journey.steps.findIndex((st) => st.type === 'ride' && st.s === tracking.gotOff) : -1;
  journey.steps.forEach((st, i) => {
    const cs = stepLine(st);
    if (!cs.length || (i <= off && off < journey.steps.length - 1)) return;
    const early = st.type === 'ride' && st.t0 != null && now < st.t0 - 60000 ? 150 : 0;
    const consider = (d: number, kmIn: number, guessAt?: (k: number) => number | undefined, reachOnly?: boolean) => {
      const km = lay.km0[i] + kmIn,
        out = reach ? Math.max(0, reach.lo - km, km - reach.hi) : 0;
      const c = d * dw + early + (km < ref ? (ref - km) * 500 : (km - ref) * 20) + (out > 0 ? 1000 + out * 2000 : 0),
        near = d + early + Math.abs(km - ref) * 2;
      const nearer = !best || c < best.cost,
        freer = !reachOnly && (!free || near < free.cost);
      if (!nearer && !freer) return;
      const walkedKmIn = guessAt?.(kmIn);
      const snap = (cost: number): TripSnap => ({
        cost,
        d,
        i,
        kmIn,
        km,
        ...(walkedKmIn != null && { walkedKmIn, guess: true }),
      });
      if (nearer) best = snap(c);
      if (freer) free = snap(near);
    };
    if (cs.length === 1) return consider(distKm(p, cs[0]) * 1000, 0);
    const wp = walkedPoints(st),
      cum = cumOf(cs),
      guesses = guessedKm(st, cum),
      k0 = cum[wp] || 0,
      nearEnd = distKm(p, cs.at(-1)!) < 0.025;
    const guessAt = (k: number) =>
      guesses.filter(([a, b]) => k >= a && k <= b && (k > a || a === k0)).map((g) => (nearEnd ? k : g[0]))[0];
    for (let j = wp; j < cs.length - 1; j++) {
      const q = projectOnSeg(p, cs[j], cs[j + 1], kx),
        k = cum[j] + q.t * (cum[j + 1] - cum[j]);
      consider(q.d, k, guessAt);
      if (!reach) continue;
      const s0 = lay.km0[i] + cum[j],
        s1 = lay.km0[i] + cum[j + 1],
        kk = lay.km0[i] + k,
        lo = Math.max(s0, reach.lo),
        hi = Math.min(s1, reach.hi);
      if (lo > hi || (kk >= lo && kk <= hi) || s1 <= s0) continue;
      const kc = Math.min(hi, Math.max(lo, kk)),
        t = (kc - s0) / (s1 - s0),
        kin = kc === s0 ? cum[j] : kc - lay.km0[i];
      consider(
        distKm(p, [cs[j][0] + (cs[j + 1][0] - cs[j][0]) * t, cs[j][1] + (cs[j + 1][1] - cs[j][1]) * t]) * 1000,
        kin,
        guessAt,
        true,
      );
    }
  });
  return { best, free };
}
export const snapToTrip = (
  p: LngLat,
  ref: number,
  now: number,
  reach?: { lo: number; hi: number } | null,
): TripSnap | null => snapBoth(p, ref, now, reach).best;
const topSpeed = (st: JourneyStep) =>
  st.type !== 'ride'
    ? 7
    : modeOf(st.s.line.category) === 'train'
      ? 70
      : ['bus', 'tram', 'boat', 'cable'].includes(modeOf(st.s.line.category))
        ? 28
        : 40;
export function rideGone(s: JourneyRide): 'measured' | 'unconfirmed' {
  const seq = s.legs[0]?.from?.seq,
    trip = rideTrip(s, 0, true),
    info = trip && KANTE_LIVE.liveInfoOf(trip);
  return info?.observedSeq != null && seq != null && (info.observedSeq > seq || KANTE_LIVE.depMeasured(info, seq))
    ? 'measured'
    : 'unconfirmed';
}
export function missedRide(t: TripPlace, now: number): JourneyRideStep | null {
  if (fixAge() > 20000) return null;
  const st = journey.steps[t.i],
    atStop = st.type === 'ride' ? st : (st.nextRide ?? viaOnward(journey.steps, t.i)),
    r = atStop ?? viaOnward(journey.steps, t.i + 1);
  if (!r || r.t0 == null || now < r.t0 + MISSED_MS.measured || (st === r && movedOff(r, t.kmIn))) return null;
  if (rideGone(r.s) === 'measured') return r;
  if (
    st === r ||
    (atStop && tripLayout().lens[t.i] - t.kmIn <= AT_STOP_KM) ||
    (vehicleState(r, now)?.km ?? Infinity) <= 0.4
  )
    return null;
  return now >= r.t0 + (hasForecast(r.s.from, 'dep') && rideTrip(r.s, 0) ? MISSED_MS.forecast : MISSED_MS.timetable)
    ? r
    : null;
}
/** Metres to the platform of the ride ahead, from the end of the walk to it: waiting further along it is not off the route. */
function toPlatform(s: TripSnap): number {
  const st = journey.steps[s.i],
    r = journey.steps[s.i + 1];
  if (st.type === 'ride' || r?.type !== 'ride' || tripLayout().lens[s.i] - s.kmIn > AT_STOP_KM) return Infinity;
  const far = platformKm(r),
    cum = cumOf(r.path),
    end = cum.findIndex((km) => km >= far),
    q = nearestOnLine(end < 0 ? r.path : r.path.slice(0, end + 1), userLngLat!);
  return q.km <= far ? q.d : Infinity;
}
/** Notes the ride as rolling: since a minute before its time the fixes went along its line faster than anyone runs, and not in one jump of GPS.
 *  Indoors a position drifts as fast: only good fixes count, or coarser ones when the phone measures that speed too; none when it measures you standing. */
function noteRolling(st: JourneyRideStep, kmIn: number) {
  if (kmIn <= AT_STOP_KM || movedOff(st, kmIn)) return;
  const fixes = recentFixList(),
    last = fixes.at(-1)?.t ?? 0,
    v = fixes.at(-1)?.speed,
    cum = cumOf(st.path);
  if (v != null && v < ROLLING.speed / 2) return;
  const maxAcc = v != null && v >= ROLLING.speed ? ROLLING.maxAccMoving : ROLLING.maxAcc;
  const on = fixes
    .filter((f) => f.t > last - ROLLING.windowMs && f.acc <= maxAcc && toNow(f.t) >= (st.t0 ?? 0) - 60000)
    .flatMap((f) => {
      const q = projectOnto(st.path, cum, f.ll, undefined, boxesOf(st.path));
      return q && q.d <= Math.max(30, f.acc) + 10 ? [{ t: f.t, acc: f.acc, m: q.km * 1000 }] : [];
    });
  const z = on.at(-1),
    k = z ? on.findLastIndex((f) => z.t - f.t >= ROLLING.ms) : -1;
  if (!z || z.t !== last || k < 0) return;
  const a = on[k],
    gone = z.m - a.m,
    hop = Math.max(...on.slice(k + 1).map((f, n) => f.m - on[k + n].m));
  if (gone >= (ROLLING.speed * (z.t - a.t)) / 1000 && gone >= Math.max(a.acc, z.acc) + 20 && hop <= ROLLING.jump * gone)
    rolling.add(st.s);
}
/** A start picked elsewhere, or found another way (Ski down): the trip leaves you alone until you are on its route. */
export const notOnItYet = () => !!(searchState.tripStart || journey.origin?.query) && !tracking.track?.onRoute;
export const boarded = (t: TrackState, now: number): boolean =>
  ((st) =>
    st?.type === 'ride' && !t.off && !t.missed && !t.arrived && t.kmIn >= BOARDED_KM && st.t0 != null && now >= st.t0)(
    journey.steps[t.i],
  );
let rodeTo: { t: TrackState; kmIn: number } | null = null;
function ridingPlace(t: TrackState, now: number): TripPlace {
  if (fixAge() <= RIDE_STALE_MS || !boarded(t, now)) return t;
  const st = journey.steps[t.i] as JourneyRideStep,
    v = vehicleState(st, now),
    len = tripLayout().lens[t.i];
  const past = st.t1 != null && now >= st.t1 ? len : t.kmIn;
  const km = Math.max(rodeTo?.t === t ? rodeTo.kmIn : 0, Math.min(Math.max(v ? v.km : past, past), len));
  rodeTo = { t, kmIn: km };
  return km > t.kmIn ? { i: t.i, kmIn: km } : t;
}
export function placeUserDot() {
  if (!userLngLat) return;
  const t = tracking.track,
    st = t && !t.off && !t.arrived ? journey.steps[t.i] : null,
    now = nowMs();
  const snap =
    isRoutedFoot(st) && t && !t.guess && t.d <= Math.max(12, Math.min(userAccuracy, 50))
      ? pointAlong(stepLine(st!), t.kmIn)
      : t && boarded(t, now) && t.d <= Math.max(30, Math.min(1.5 * userAccuracy, 120))
        ? ((p) => pointAlong(stepLine(journey.steps[p.i]), p.kmIn))(ridingPlace(t, now))
        : null;
  userMarker.setLngLat(ownDot() || snap || userLngLat);
  startPin(userLngLat);
}
let hereFor: { t: TrackState; v: number; here: { onRide: boolean; bearing: number | null } } | null = null;
export function tripHere(): { onRide: boolean; bearing: number | null } | null {
  const t = activeTrack();
  if (!t || t.arrived) return null;
  if (hereFor?.t === t && hereFor.v === tracking.geoVersion) return hereFor.here;
  const st = journey.steps[t.i],
    cs = t.guess ? [] : stepLine(st),
    a = pointAlong(cs, t.kmIn),
    b = pointAlong(cs, t.kmIn + 0.025);
  const here = {
    onRide: st.type === 'ride' && !t.missed && t.kmIn > 0,
    bearing: a && b && distKm(a, b) > 0.008 ? bearingDeg(a, b) : null,
  };
  return (hereFor = { t, v: tracking.geoVersion, here }).here;
}
// (the dot goes with the vehicle, frame by frame)
ownMap.dot = () => (userMarker._map ? (userMarker.getLngLat().toArray() as LngLat) : null);
ownMap.moved = (at) => userMarker._map && void userMarker.setLngLat(at);
export function trackJourney() {
  trackOnce();
  placeUserDot();
}
function trackOnce() {
  if (!journey.steps.length || !gpsOn() || !tripLive()) return void (tracking.track = null);
  const now = nowMs(),
    lay = tripLayout(),
    tp = timeProgress(now),
    fixAt = fixTime(),
    fresh = fixAt > tracking.fixAt;
  const prev =
    tracking.track && !tracking.track.off && tracking.track.v === tracking.geoVersion ? tracking.track : null;
  const ref = prev ? prev.km : tp ? lay.km0[tp.i] + tp.kmIn : 0,
    acc = Math.min(Math.max(userAccuracy, 10), 150);
  const spanKm = (v: number, dt: number) => ((v * Math.max(0, dt)) / 1000 + 2 * acc + 100) / 1000;
  const vmax = prev ? Math.max(...journey.steps.slice(prev.i, prev.i + 3).map(topSpeed)) : 0;
  const reach =
    prev && prev.i < journey.steps.length
      ? { lo: -Infinity, hi: prev.km + (fresh ? spanKm(vmax, fixAt - tracking.fixAt) : 0) }
      : null;
  if (!reach) tracking.jump = null;
  const seen = takenFix(),
    rawAcc = seen?.acc ?? userAccuracy,
    poor = rawAcc > POOR_ACC;
  const { best, free } = snapBoth(userLngLat!, ref, now, reach, prev ? offWeight(userAccuracy) : 1);
  if (!best) return void (tracking.track = null);
  let s = best;
  if (reach && free && Math.abs(free.km - s.km) > 0.2 && free.d + Math.max(25, acc / 2) < s.d) {
    const j = tracking.jump,
      n = !j
        ? 1
        : fixAt === j.at
          ? j.n
          : Math.abs(free.km - j.km) <= spanKm(topSpeed(journey.steps[free.i]), fixAt - j.at)
            ? j.n + 1
            : 1;
    tracking.jump = n >= 3 ? null : { km: free.km, at: fixAt, n };
    if (n >= 3) s = free;
  } else tracking.jump = null;
  tracking.fixAt = fixAt;
  const arrive = ({ walkedKmIn: _, guess: __, ...rest }: TripSnap, extra?: Partial<TrackState>): TrackState => ({
    ...rest,
    i: journey.steps.length - 1,
    kmIn: 0,
    km: lay.total,
    v: tracking.geoVersion,
    offCount: 0,
    off: false,
    onRoute: true,
    arrived: true,
    missed: null,
    ...extra,
  });
  if (tracking.arrivedAt === journey.steps) return void (tracking.track = arrive(s));
  const tolAcc = Math.min(Math.max(userAccuracy, rawAcc), OFF_ACC),
    alight = onArrivalPlatform(s, userLngLat!, Math.max(25, tolAcc) + 20, now);
  if (alight?.snap) s = alight.snap;
  const here = journey.steps[s.i];
  const tol = isRoutedFoot(here) && !s.guess ? Math.max(25, tolAcc) + 20 : Math.max(35, tolAcc) + 30;
  const plat = s.d > 30 ? toPlatform(s) : Infinity,
    boarding = plat <= tol || !!alight?.same,
    onPlat = boarding || !!alight,
    near = Math.min(s.d, free ? free.d : Infinity, plat, alight?.d ?? Infinity),
    onRoute = !!tracking.track?.onRoute || near <= tol;
  if (notOnItYet() && !onRoute) return void (tracking.track = null);
  const was = tracking.track,
    wasOff = !!was?.off,
    inc = fresh ? 1 : 0,
    backCount = wasOff && near <= tol ? (was!.backCount || 0) + inc : 0;
  const offCount = near > tol ? (was?.offCount || 0) + inc : wasOff && backCount < (poor ? 2 : 1) ? was!.offCount : 0;
  const offAt = near > tol ? (was?.offCount && was.offAt) || fixAt : undefined,
    hold = onRoute && !boarding && noteFix(s, fresh, fixAt, tol);
  const off =
    ((poor ? offCount >= 3 && fixAt - (offAt ?? fixAt) >= OFF_POOR_MS : offCount >= 2) || (wasOff && offCount > 0)) &&
    !hold;
  const lastOn = s.d <= tol || onPlat ? { i: s.i, kmIn: s.kmIn } : was?.lastOn;
  // (nothing to walk back where the next train leaves from this platform too)
  const aside = alight?.snap && s.d > 30 && !(boarding && alight.flat) ? s.d : 0;
  tracking.track = {
    ...s,
    v: tracking.geoVersion,
    offCount,
    offAt: offAt ?? (wasOff ? was!.offAt : undefined),
    backCount,
    off,
    onRoute,
    lastOn,
    ...(aside && { aside }),
  };
  const sure = rawAcc <= OFF_ACC,
    noteSure = (astray: boolean) => {
      tracking.sure = { steps: journey.steps, ll: seen?.ll ?? userLngLat!, acc: rawAcc, t: fixAt, astray };
    };
  if (off) {
    if (fresh && sure) noteSure(true);
    return void (fresh && seenFrom(lastOn?.i ?? 0, now));
  }
  if (fresh && here.type === 'ride') noteRolling(here, s.kmIn);
  if (fresh && s.d <= tol && !alight) noteArrival(s, now);
  if (fresh) gotAndSeen(s, now, s.d <= tol || onPlat);
  const dest = destMarker._map && destMarker.getLngLat().toArray(),
    pastRides = journey.steps.slice(s.i).every((st) => st.type !== 'ride');
  const fixLL = seen?.ll ?? userLngLat!,
    radius = Math.min(0.04, Math.max(0.02, rawAcc / 1000)),
    end = tripEndPoint();
  const there = (!!dest && distKm(fixLL, dest) < radius) || (!!end && distKm(fixLL, end) < Math.max(0.025, radius));
  const lastRide = journey.steps.filter((st): st is JourneyRideStep => st.type === 'ride').pop();
  const ridden =
    pastRides ||
    (!!lastRide?.t1 &&
      (now >= lastRide.t1 || (now >= lastRide.t1 - 60000 && !(here === lastRide && lay.lens[s.i] - s.kmIn < 0.025))));
  if (
    ((pastRides || !journey.steps.some((st) => st.type === 'walk' && st.final)) &&
      lay.total - s.km + aside / 1000 < 0.025) ||
    (there && ridden)
  ) {
    tracking.track = arrive(s, { offCount: tracking.track.offCount, onRoute });
    if (there) tracking.arrivedAt = journey.steps;
  }
  tracking.track.missed = tracking.track.arrived ? null : missedRide(tracking.track, now);
  if (sure && (fresh || tracking.track.missed)) noteSure(!!tracking.track.missed);
  if (sure && fresh)
    journey.steps.forEach((st, i) => {
      if (st.type === 'ride' && now >= (st.t0 ?? 0) && (i < s.i || (i === s.i && movedOff(st, s.kmIn)))) rode.add(st.s);
    });
  if (!tracking.track.missed && tracking.track.i !== tracking.autoStep) {
    tracking.autoStep = tracking.track.i;
    if (now - tracking.userPickedAt > 20000 && !journey.list) goToStep(tracking.track.i, true);
  }
}
const seenFrom = (i: number, now: number) =>
  journey.steps.slice(i).forEach((st) => {
    if (gotAt(st) == null) st.seen = now;
  });
function gotAndSeen(s: TripSnap, now: number, onIt: boolean) {
  const steps = journey.steps,
    k = steps[s.i].type === 'ride' ? s.i : s.i - 1,
    rode = steps[k];
  const at = (st: JourneyStep) => Math.min(now, Math.max(st.t1 ?? now, st.seen ?? -Infinity));
  const r =
    rode?.type !== 'ride'
      ? 0
      : rode.t1 == null || now < rode.t1 - 60000
        ? 0.03
        : modeOf(rode.s.line.category) === 'train'
          ? 0.2
          : 0.05;
  if (
    rode?.type === 'ride' &&
    !rode.got &&
    rode.arrLL &&
    (k === s.i ? tripLayout().lens[k] - s.kmIn : s.kmIn) < r &&
    distKm(userLngLat!, rode.arrLL) < r
  )
    rode.got = { at: at(rode), ll: rode.arrLL };
  const end = onIt && rode && rode.type !== 'ride' && k < s.i && gotAt(rode) == null ? footEnd(rode) : undefined;
  if (end) rode!.got = { at: at(rode!), ll: end };
  seenFrom(s.i, now);
}
export function journeyProgress(): TripPlace | null {
  if (journey.list) return null;
  const t = activeTrack(),
    p = t && ridingPlace(t, nowMs());
  return t ? (p === t ? p : { ...t, ...p }) : journey.steps.length ? timeProgress() : null;
}
export interface Aboard {
  leg: RideLeg;
  last: StopCall;
  lastSeq: number;
  nextSeq: number;
}
/** The vehicle you are on, and the stops around you: by GPS, or without any good enough (a tunnel) by the live times of the trip you follow, where you
 *  may be on it (`mayRide`). */
export function aboardNow(now = nowMs()): Aboard | null {
  const t = activeTrack(),
    coarse = (takenFix()?.acc ?? 0) > OFF_ACC,
    blind = !gpsOn() || (coarse && !notOnItYet());
  const p = t || (blind && document.body.classList.contains('following')) ? journeyProgress() : null,
    st = p && journey.steps[p.i];
  if (st?.type !== 'ride' || gotAt(st) != null || t?.missed || t?.arrived || ((!t || coarse) && !mayRide(p!.i)))
    return null;
  if (t ? !st.s.legs[0].onboard && !movedOff(st, t.kmIn) : now >= st.t1!) return null;
  const { s } = st,
    k =
      st.stopIdx[
        Math.max(
          0,
          stopKms(st).findLastIndex((km) => km <= p!.kmIn + 0.03),
        )
      ];
  const n = Math.max(
      0,
      s.seqIdx.findLastIndex((m) => Math.min(...m.values()) <= k),
    ),
    calls = [...s.seqIdx[n]];
  const next = calls.find(([, x]) => x > k && !s.stops[x].skipped);
  return next
    ? { leg: s.legs[n], last: s.stops[k], lastSeq: calls.findLast(([, x]) => x <= k)![0], nextSeq: next[0] }
    : null; // (null: as good as where you get off)
}
const lastSure = () => (tracking.sure?.steps === journey.steps ? tracking.sure : null);
export const strayed = () => ((at) => (at?.astray ? at : null))(lastSure());
/** The rides a good position has shown you on, or past. */
const rode = new WeakSet<JourneyRide>(),
  wasOn = (st: JourneyRideStep) => rode.has(st.s) || st.s.legs[0].onboard;
export const wasOnRide = wasOn;
/** Without GPS good enough to tell: whether you may be on the ride of step `i`, or have been. It runs, and so did those before it, or you were seen on them. After a good
 *  position had you off the way, or left behind, one of them left later than that, by its live time, and can be walked to from there in time. */
function mayRide(i: number): boolean {
  const at = strayed(),
    pace = (SETTINGS.prefs().walkKmh || 4.7) / 3.6;
  // (as it was last heard of: underground nothing newer comes)
  const runs = (st: JourneyRideStep) => !['cancelled', 'from'].includes(rideTrouble(st.s) ?? '');
  const reached = (st: JourneyRideStep) =>
    ((left) => left > 0 && !!st.depLL && distM(at!.ll, st.depLL) <= at!.acc + pace * (left + CATCH_S))(
      ((st.t0 ?? 0) - toNow(at!.t)) / 1000,
    );
  const rides = journey.steps.slice(0, i + 1).filter((st): st is JourneyRideStep => st.type === 'ride'),
    stuck = rides.findLastIndex((st) => !runs(st) && !wasOn(st));
  return runs(rides.at(-1)!) && (at ? rides.slice(stuck + 1).some((st) => runs(st) && reached(st)) : stuck < 0);
}
/** Without GPS, not on a vehicle: the stop where you got off last by the live times (or are about to), or the last one before it where that is left out. None where you
 *  were seen on a ride cancelled since: it ended somewhere on its way. */
function gotOffAt(now: number): StopCall | null {
  const i = gpsOn()
    ? -1
    : journey.steps.findLastIndex(
        (st, k) => st.type === 'ride' && st.t0 != null && st.t0 <= now && (mayRide(k) || wasOn(st)),
      );
  return i >= 0 && mayRide(i)
    ? ((s) => s.stops.findLast((c) => !c.skipped) ?? s.to)((journey.steps[i] as JourneyRideStep).s)
    : null;
}
export const fromStop = (stop: StopCall): JourneyOrigin => ({ ll: ll(stop.quay?.pos), label: stopName(stop) });
/** Where another way begins without GPS: at that stop, else where a good position last had you on this trip. */
export function startAgain(now = nowMs()): JourneyOrigin | null {
  const stop = gotOffAt(now),
    at = gpsOn() ? null : lastSure();
  return stop ? fromStop(stop) : at && { ll: at.ll, label: 'Your location', you: true, at: at.t };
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
/** `nth`: of several vias, from the first. */
export function viaDone(onBoard = false, nth = 0): boolean {
  const v = viasOf(journey.via)[nth],
    { t, p, here } = gpsPlace(),
    s = v && t ? viaNow(journey.steps, v.kanteId, v.stayS, p, nowMs(), here, viasOf(v).length) : null;
  return !!s && (s.behind || (onBoard && !v!.kanteId?.startsWith('st:') && s.at != null));
}
function askViaDone(via: JourneyVia, still: () => boolean, then: (gone: boolean | null) => void) {
  const id = ++tracking.viaAsk,
    say = (gone: boolean | null) => {
      if (id !== tracking.viaAsk) return;
      tracking.viaAsk++;
      if (still()) then(gone);
    };
  showToast(
    ['Have you been to', { asIs: `${via.title}?` }],
    ASK_MS,
    [
      { label: 'Yes', run: () => say(true) },
      { label: 'No', run: () => say(false) },
    ],
    () => say(null),
  );
}
/** At one of several vias, a place: the engine plans nothing from so near through it. */
const atVia = (v: JourneyVia | undefined) =>
  !!v &&
  !!journey.via?.next &&
  !v.kanteId?.startsWith('st:') &&
  !!userLngLat &&
  gpsOn() &&
  distKm(userLngLat, v.lngLat) < 0.03;
/** Asks about each via you look done with, from the first, up to one you have not been to; `then` gets how many you have. `at`: also about one you are at. */
export function askViasDone(
  onBoard: boolean,
  still: () => boolean,
  then: (been: number) => void,
  at = false,
  been = 0,
): void {
  if (!viaDone(onBoard, been) && !(at && atVia(viasOf(journey.via)[been]))) return then(been);
  askViaDone(viasOf(journey.via)[been], still, (gone) =>
    gone ? askViasDone(onBoard, still, then, at, been + 1) : then(been),
  );
}
export const gpsPlace = () =>
  ((t) => ({
    t,
    p: !t ? null : t.off || t.offCount ? (t.lastOn ?? { i: 0, kmIn: 0 }) : t,
    here: t ? userLngLat : null,
  }))(userLngLat && gpsOn() ? tracking.track : null);
if (tracking?.hooks) Object.assign(tracking.hooks, { gpsPlace, journeyProgress });
export function progressTime() {
  const t = activeTrack(),
    st = t && !t.arrived ? journey.steps[t.i] : null,
    len = t ? tripLayout().lens[t.i] : 0;
  if (!t || (st && (st.t0 == null || st.t1 == null))) return { t: nowMs(), gps: false };
  return {
    t: t.arrived
      ? Infinity
      : st!.t0! + (st!.t1! - st!.t0!) * (len ? Math.min(1, ridingPlace(t, nowMs()).kmIn / len) : 1),
    gps: true,
  };
}
const mkMarker = (cls: string, k: string, v: string, el = mk('div', cls)) => (
  el.setAttribute(k, v), [el, new maplibregl.Marker({ element: el })] as const
);
const [nowEl, nowMarker] = mkMarker('route-now', 'aria-hidden', 'true'),
  [vehEl, vehMarker] = mkMarker('route-veh', 'role', 'img');
export { nowMarker, vehMarker };
vehEl.addEventListener('click', () => vehEl.title && showToast(vehEl.title, 5000));
function vehicleHonesty(st: JourneyRideStep, v: VehicleState) {
  const { s } = st,
    n = Math.max(
      0,
      s.legs.findIndex((_, x) => !!rideTrip(s, x, true)),
    );
  const trip = v.trip || rideTrip(s, n, true),
    info = trip && KANTE_LIVE.liveInfoOf(trip),
    dev = developerMode();
  if (!trip && s.live.some((k) => k.trip && k.fails >= 2))
    return KANTE_LIVE.liveText({ state: LiveState.STALE }, null, dev);
  if (v.engine) {
    const p = v.engine,
      calls = new Map((v.trip.calls || []).map((c) => [c.seq, c]));
    const dep =
      p.state === PositionState.BETWEEN && !p.stepped && KANTE_LIVE.depMeasured(info, p.seq)
        ? (p.dep ?? KANTE_LIVE.liveDep(calls.get(p.seq)))
        : null;
    const obs = info?.observedSeq != null ? calls.get(info.observedSeq) : null;
    return KANTE_LIVE.liveText(
      info,
      {
        basis: p.basis,
        from: v.from,
        leftS: dep != null ? Math.max(0, v.tNow - dep) : null,
        observedAt: obs?.quay?.stationName,
      },
      dev,
    );
  }
  if (info?.state === LiveState.STALE) return KANTE_LIVE.liveText(info, null, dev);
  return s.stops.some((x) => hasForecast(x, 'dep') || hasForecast(x, 'arr'))
    ? { text: dev ? 'Estimated from forecasts' : '', dim: false }
    : KANTE_LIVE.liveText({ state: LiveState.TIMETABLE }, null, dev);
}
let vehShown: { st: JourneyRideStep; path: LngLat[]; km: number; at: number } | null = null,
  vehAnim = 0,
  vehAnimAt = 0,
  vehDrawnKm = NaN;
export const vehMarkerShows = (ride: JourneyRide) => !!vehMarker._map && vehShown?.st.s === ride;
function moveVehMarker(st: JourneyRideStep, km: number, now: number) {
  const s = vehShown?.st === st && vehShown.path === st.path ? vehShown : null;
  const ahead = vehicleState(st, now + 1000),
    rate = ahead ? Math.max(0, ahead.km - km) : 0;
  const k = s ? KANTE_LIVE.glide(s.km, km, rate, (now - s.at) / 1000, Math.max(0.5, 60 * rate)) : km;
  vehShown = { st, path: st.path, km: k, at: now };
  if (Math.abs(k - vehDrawnKm) < 0.0005 && vehMarker._map) return;
  vehDrawnKm = k;
  vehMarker.setLngLat(pointAlong(st.path, k)!);
}
function animateVehMarker(t: number) {
  vehAnim = 0;
  if (!vehMarker._map || !vehShown || document.hidden) return;
  vehAnim = requestAnimationFrame(animateVehMarker);
  if (t - vehAnimAt < 50) return;
  vehAnimAt = t;
  const now = nowMs(),
    v = vehicleState(vehShown.st, now);
  if (v) moveVehMarker(vehShown.st, v.km, now);
}
export function updateNowMarker() {
  const now = nowMs(),
    t = activeTrack();
  const ride = journey.list
    ? undefined
    : journey.steps.find(
        (st): st is JourneyRideStep => st.type === 'ride' && st.t0 != null && now >= st.t0 && now <= st.t1!,
      );
  const drawn = !!ride && ride.s.legs.some((l) => vehShowsTrip(l.tripId, l.serviceDate));
  const v = ride && !drawn && !(t && journey.steps[t.i] === ride && !t.missed) ? vehicleState(ride, now) : null;
  if (v && ride!.path.length > 1) {
    const j = ride!.s.line,
      key = [lineLabel(j), j.category, j.operator, j.to].join('|'),
      how = vehicleHonesty(ride!, v);
    if (vehEl.dataset.key !== key) {
      Object.assign(vehEl, { innerHTML: icon(modeOf(j.category)) }).dataset.key = key;
      lineVars(vehEl, j).appendChild(document.createTextNode(lineLabel(j)));
    }
    vehEl.title = how.text;
    vehEl.setAttribute(
      'aria-label',
      `${MODE_NAME[modeOf(j.category)] || 'Vehicle'} ${lineLabel(j)}${how.text ? `: ${how.text}` : ''}`,
    );
    vehEl.classList.toggle('dim', how.dim);
    moveVehMarker(ride!, v.km, now);
    if (!vehMarker._map) vehMarker.addTo(map);
    vehAnim ||= requestAnimationFrame(animateVehMarker);
  } else {
    vehMarker.remove();
    vehShown = null;
  }
  const tp = !journey.list && !gpsOn() && !ride ? timeProgress(now) : null;
  const pos = tp && !tp.ended ? pointAlong(stepLine(journey.steps[tp.i]), tp.kmIn) : null;
  if (!journey.list)
    nowEl.title = developerMode() ? 'Estimated from the live timetable (no GPS)' : 'Estimated position';
  if (pos && !nowMarker.setLngLat(pos)._map) nowMarker.addTo(map);
  else if (!pos) nowMarker.remove();
}
function streets(tile: MapTile): StreetSegment[] {
  if (streetCache.has(tile)) return streetCache.get(tile)!;
  const features: maplibregl.GeoJSONFeature[] = [];
  tile.querySourceFeatures(features, {
    sourceLayer: 'transportation',
    worldCoordinateHelper: map.style.projection!.worldCoordinateHelper,
  });
  const result = features.flatMap(({ geometry: g, properties: p }) =>
    p.class === 'rail' || p.class === 'transit'
      ? []
      : (g.type === 'LineString' ? [g.coordinates] : g.type === 'MultiLineString' ? g.coordinates : []).flatMap(
          (line) =>
            line.slice(1).map((b, i) => ({
              a: line[i] as LngLat,
              b: b as LngLat,
              separated: !!p.brunnel || p.subclass === 'steps' || !!Number(p.layer),
            })),
        ),
  );
  return streetCache.set(tile, result).get(tile)!;
}
/** (`minZ`: the zoom it was made for; one of the last zoom the source has serves every zoom above it too) */
const loadedAt = (src: string, origin: LngLat, minZ: number) =>
  map.style?.tileManagers[src]
    ?.getRenderableIds()
    .map((id) => map.style.tileManagers[src].getTileByID(id))
    .find(
      (t) =>
        !!t &&
        t.tileID.overscaledZ >= minZ &&
        Math.floor(mercX(origin[0]) * 2 ** t.tileID.canonical.z) === t.tileID.canonical.x &&
        Math.floor(mercY(origin[1]) * 2 ** t.tileID.canonical.z) === t.tileID.canonical.y,
    );
export function walkingGrade(path: RoutedWalk, fix: Fix | null, now: number, metres: number): HillCue | null {
  const origin = path.coords[0],
    ask = rulesNow();
  if (!origin || !fix || !ask) return null;
  try {
    if (!ask<boolean>('slope', { at: { origin, p: fix.ll, acc: fix.acc, age: now - fix.t, metres } })) return null;
    return gradeAt(path, origin);
  } catch {
    // Missing or unreadable map data must leave the rest of the directions usable.
    return null;
  }
}
function gradeAt(path: RoutedWalk, origin: LngLat): HillCue | null {
  if (resolvedGrade.has(path)) return resolvedGrade.get(path)!;
  const terrain = loadedAt('terrain-dem', origin, 13),
    base = loadedAt('base_v1.0.0', origin, 16);
  if (!terrain?.dem || !base || !map.style.projection) return null;
  const [w, s, e, n] = boxAround(origin, 42),
    zoom = base.tileID.canonical.z,
    { x, y, z } = terrain.tileID.canonical,
    dem = terrain.dem;
  if (tileKey([w, s], zoom) !== tileKey([e, n], zoom)) return null;
  const height = (
    [lng, lat]: LngLat,
    u = (mercX(lng) * 2 ** z - x) * dem.dim - 0.5,
    v = (mercY(lat) * 2 ** z - y) * dem.dim - 0.5,
  ) => (u >= 0 && v >= 0 && u < dem.dim - 1 && v < dem.dim - 1 ? dem.sampleBilinear(u, v) : NaN);
  return resolvedGrade
    .set(
      path,
      hillStart(path, height, () => streets(base)),
    )
    .get(path)!;
}
