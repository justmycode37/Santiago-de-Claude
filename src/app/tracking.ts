import * as maplibregl from 'maplibre-gl';
import { map } from './map.ts';
import { showToast } from '../toast.ts';
import { fixAge, fixTime, gpsOn, takenFix, userAccuracy, userLngLat, userMarker } from './location.ts';
import { destMarker } from './search.ts';
import { hasForecast, icon, journeyEnd, lineLabel, lineVars, liveMs, modeOf, routedSpan, stopName, type JourneyRideStep, type JourneyStep } from './journey-steps.ts';
import { rideTrip } from './live-engine.ts';
import { vehShowsTrip } from './live-vehicles.ts';
import { MODE_NAME } from './sheet.ts';
import { goToStep } from './pill.ts';
import { developerMode } from '../dom.ts';
import { bearingDeg, cumKm, distKm, lengthKm, pointAtKm, projectOnSeg, projectOnto } from '../geo.ts';
import { journey, searchState, tracking } from './state.ts';
import { noteFix } from './walk-reroute.ts';
import { KANTE_LIVE, type KanteAdvancedPosition } from '../live.ts';
import type { JourneyRide } from '../engine-journey.ts';
import { engineNow, nowMs } from '../now.ts';
import { LiveState, PositionState, type Trip } from '../kante-api.ts';

interface TripPlace { i: number; kmIn: number; walkedKmIn?: number }
export interface TimedPlace extends TripPlace { ended?: boolean }
export interface TripSnap extends TripPlace { cost: number; d: number; km: number; guess?: boolean }
export interface TrackState extends TripSnap {
  v: number; offCount: number; offAt?: number; off: boolean; backCount?: number;
  onRoute?: boolean; missed?: JourneyRideStep | null; arrived?: boolean;
}
interface TripLayout { v: number; steps: JourneyStep[]; lens: number[]; km0: number[]; total: number }
interface VehiclePlace { km: number; at?: string | null; from?: string | null; to?: string | null }
interface EngineVehiclePlace extends VehiclePlace { engine: KanteAdvancedPosition; tNow: number; trip: Trip }
interface TimedVehiclePlace extends VehiclePlace { engine?: undefined; tNow?: undefined; trip?: undefined }
type VehicleState = EngineVehiclePlace | TimedVehiclePlace;
interface Reach { lo: number; hi: number }

const POOR_ACC = 50, OFF_POOR_MS = 8000, AT_STOP_KM = 0.05, BOARDED_KM = 0.3, RIDE_STALE_MS = 15000;
const MISSED_MS = { measured: 90000, forecast: 3 * 60000, timetable: 8 * 60000 };
const offWeight = (acc: number) => Math.min(1, Math.max(0.3, 30 / Math.max(1, acc)));
const cumOf = new WeakMap<LngLat[], number[]>();
const lineCum = (cs: LngLat[]) => { let c = cumOf.get(cs); if (!c) cumOf.set(cs, c = cumKm(cs)); return c; };
const pointAlong = (cs: LngLat[], km: number): LngLat | null => (cs.length ? pointAtKm(cs, lineCum(cs), km) : null);
const walkedPoints = (st: JourneyStep) => (st.walked || []).reduce((n, pc) => n + pc.coords.length, 0);

function stepLine(st: JourneyStep): LngLat[] {
  if (st._lv === tracking.geoVersion) return st._line!;
  let cs = st.type === 'ride' ? st.path : [...(st.walked || []).flatMap((pc) => pc.coords), ...(st.lines || []).flat()];
  if (!cs.length && st.type === 'change') cs = st.points.filter(Boolean).slice(-1) as LngLat[];
  st._lv = tracking.geoVersion;
  return st._line = cs || [];
}

let layCache: TripLayout | null = null;
export function tripLayout(): TripLayout {
  if (layCache && layCache.v === tracking.geoVersion && layCache.steps === journey.steps) return layCache;
  const lens: number[] = [], km0: number[] = [];
  let total = 0;
  for (const st of journey.steps) { km0.push(total); const l = lengthKm(stepLine(st)); lens.push(l); total += l; }
  return layCache = { v: tracking.geoVersion, steps: journey.steps, lens, km0, total };
}

export function nearestOnLine(cs: LngLat[], p: LngLat): { d: number; km: number } {
  const q = projectOnto(cs, cumKm(cs), p);
  return q ? { d: q.d, km: q.km } : { d: Infinity, km: 0 };
}

export function stopKms(st: JourneyRideStep): number[] {
  if (st._kmFor === st.path) return st._kms!;
  const cs = st.path, cum = cumKm(cs);
  if (st.pathIdx?.length === st.stops.length && st.pathIdx.every((i) => i < cs.length)) {
    st._kmFor = cs;
    return st._kms = st.pathIdx.map((i) => cum[i]);
  }
  let j0 = 0;
  st._kmFor = cs;
  return st._kms = st.stops.map((p) => {
    let best: { d: number; j: number; km: number } | null = null;
    for (let j = j0; j < cs.length - 1; j++) {
      const q = projectOnSeg(p, cs[j], cs[j + 1]);
      if (!best || q.d < best.d) best = { d: q.d, j, km: cum[j] + q.t * (cum[j + 1] - cum[j]) };
      if (q.d < 40) break;
    }
    if (!best) return cum[cum.length - 1];
    j0 = best.j;
    return best.km;
  });
}

function engineVehicle(st: JourneyRideStep, now: number): EngineVehiclePlace | null {
  const s = st.s;
  let n = 0;
  for (let x = 1; x < s.legs.length; x++) {
    const k = s.seqIdx[x].get(s.legs[x].from?.seq ?? -1), t = k == null ? null : liveMs(s.stops[k], 'dep');
    if (t != null && now >= t) n = x;
  }
  const trip = rideTrip(s, n), pos = trip?.position;
  if (!trip || !pos) return null;
  const tNow = engineNow() + (now - nowMs()) / 1000;
  const p = KANTE_LIVE.advance(pos, trip.calls, tNow);
  const r = KANTE_LIVE.rideKm(p, s.seqIdx[n], stopKms(st), st.stopIdx || []);
  if (!r) return null;
  const name = (x: number) => s.stops[x] && stopName(s.stops[x]);
  return r.at != null ? { km: r.km, at: name(r.at), engine: p!, tNow, trip } : { km: r.km, from: name(r.from), to: name(r.to), engine: p!, tNow, trip };
}

function timedVehicle(st: JourneyRideStep, now: number): TimedVehiclePlace | null {
  const list = st.s.stops, kms = stopKms(st);
  const pts = (st.stopIdx || []).map((k, m) => {
    const stop = list[k], a = liveMs(stop, 'arr'), d = liveMs(stop, 'dep');
    return { km: kms[m], a: a ?? d, d: d ?? a, name: stopName(stop) };
  }).filter((x): x is { km: number; a: number; d: number; name: string } => x.a != null && x.km != null);
  if (pts.length < 2 || now < pts[0].d || now > pts[pts.length - 1].a) return null;
  for (let n = 0; n < pts.length - 1; n++) {
    const p = pts[n], q = pts[n + 1];
    if (now <= p.d) return { km: p.km, at: p.name };
    if (now < q.a) return { km: p.km + (q.km - p.km) * ((now - p.d) / Math.max(1, q.a - p.d)), from: p.name, to: q.name };
  }
  const z = pts[pts.length - 1];
  return { km: z.km, at: z.name };
}

export function vehicleState(st: JourneyRideStep, now: number): VehicleState | null { return engineVehicle(st, now) || timedVehicle(st, now); }

function timeProgress(now = nowMs()): TimedPlace | null {
  let last: TimedPlace | null = null;
  for (let i = 0; i < journey.steps.length; i++) {
    const st = journey.steps[i];
    if (st.t0 == null || st.t1 == null) continue;
    if (now < st.t0) return last;
    const len = tripLayout().lens[i];
    if (now >= st.t1) { last = { i, kmIn: len }; continue; }
    let k: number | null = st.type === 'ride' ? vehicleState(st, now)?.km ?? null
      : st.type === 'change' && st.walkMin > 0 ? Math.min(1, (now - st.t0) / (st.walkMin * 60000)) * len : null;
    if (k == null) k = ((now - st.t0) / Math.max(1, st.t1 - st.t0)) * len;
    return { i, kmIn: k };
  }
  return last && { ...last, ended: true };
}

export function tripLive(now = nowMs()) {
  const first = journey.steps.find((st) => st.t0 != null);
  return !!first && now >= first.t0! - 30 * 60000 && now <= journeyEnd() + 30 * 60000;
}

function guessedKm(st: JourneyStep, cum: number[]): [number, number][] {
  if (st.type === 'ride') return [];
  const out: [number, number][] = [];
  let o = walkedPoints(st);
  (st.lines || []).forEach((l, k) => {
    const w = st.walks?.[k], z = o + l.length - 1;
    if (l.length > 1 && (!w || w.approx)) out.push([cum[o], cum[z]]);
    else if (w && l.length > 1 && (w.approxTo != null || w.approxFrom != null)) {
      const [a, b] = routedSpan(w, l.length);
      if (a > 0) out.push([cum[o], cum[o + a]]);
      if (b < l.length - 1) out.push([cum[o + b], cum[z]]);
    }
    o += l.length;
  });
  return out;
}

function snapBoth(p: LngLat, ref: number, now: number, reach?: Reach | null, dw = 1): { best: TripSnap | null; free: TripSnap | null } {
  const lay = tripLayout();
  let best: TripSnap | null = null, free: TripSnap | null = null;
  journey.steps.forEach((st, i) => {
    const cs = stepLine(st);
    if (!cs.length) return;
    const early = st.type === 'ride' && st.t0 != null && now < st.t0 - 60000 ? 150 : 0;
    const consider = (d: number, kmIn: number, walkedKmIn?: number, reachOnly?: boolean) => {
      const km = lay.km0[i] + kmIn, cost = d * dw + early + (km < ref ? (ref - km) * 500 : (km - ref) * 20);
      const out = reach ? Math.max(0, reach.lo - km, km - reach.hi) : 0;
      const c = cost + (out > 0 ? 1000 + out * 2000 : 0), near = d + early + Math.abs(km - ref) * 2;
      const snap = (x: number): TripSnap => (walkedKmIn == null ? { cost: x, d, i, kmIn, km } : { cost: x, d, i, kmIn, km, walkedKmIn, guess: true });
      if (!best || c < best.cost) best = snap(c);
      if (!reachOnly && (!free || near < free.cost)) free = snap(near);
    };
    if (cs.length === 1) { consider(distKm(p, cs[0]) * 1000, 0); return; }
    const cum = lineCum(cs), guesses = guessedKm(st, cum), k0 = cum[walkedPoints(st)] || 0;
    const nearEnd = distKm(p, cs[cs.length - 1]) < 0.025;
    const guessAt = (k: number) => { const g = guesses.find(([a, b]) => k >= a && k <= b && (k > a || a === k0)); return g ? (nearEnd ? k : g[0]) : undefined; };
    for (let j = walkedPoints(st); j < cs.length - 1; j++) {
      const q = projectOnSeg(p, cs[j], cs[j + 1]), k = cum[j] + q.t * (cum[j + 1] - cum[j]);
      consider(q.d, k, guessAt(k));
      if (reach) {
        const s0 = lay.km0[i] + cum[j], s1 = lay.km0[i] + cum[j + 1], kk = lay.km0[i] + k;
        const lo = Math.max(s0, reach.lo), hi = Math.min(s1, reach.hi);
        if (lo <= hi && (kk < lo || kk > hi) && s1 > s0) {
          const kc = Math.min(hi, Math.max(lo, kk)), t = (kc - s0) / (s1 - s0);
          const pt: LngLat = [cs[j][0] + (cs[j + 1][0] - cs[j][0]) * t, cs[j][1] + (cs[j + 1][1] - cs[j][1]) * t];
          const kin = kc === s0 ? cum[j] : kc - lay.km0[i];
          consider(distKm(p, pt) * 1000, kin, guessAt(kin), true);
        }
      }
    }
  });
  return { best, free };
}
export function snapToTrip(p: LngLat, ref: number, now: number, reach?: Reach | null): TripSnap | null { return snapBoth(p, ref, now, reach).best; }

function topSpeed(st: JourneyStep) {
  if (st.type !== 'ride') return 7;
  const m = modeOf(st.s.line.category);
  return m === 'train' ? 70 : m === 'bus' || m === 'tram' || m === 'boat' || m === 'cable' ? 28 : 40;
}

export function rideGone(s: JourneyRide): 'measured' | 'unconfirmed' {
  const trip = rideTrip(s, 0, true), seq = s.legs[0]?.from?.seq, info = trip && KANTE_LIVE.liveInfoOf(trip);
  if (!info || seq == null || info.observedSeq == null) return 'unconfirmed';
  return info.observedSeq > seq || KANTE_LIVE.depMeasured(info, seq) ? 'measured' : 'unconfirmed';
}

function missedRide(t: TripPlace, now: number): JourneyRideStep | null {
  if (fixAge() > 20000) return null;
  const st = journey.steps[t.i], r = st.type === 'ride' ? st : st.nextRide;
  if (!r || r.t0 == null || now < r.t0 + MISSED_MS.measured || (st === r && t.kmIn > 0.1)) return null;
  if (rideGone(r.s) === 'measured') return r;
  if (st === r ? t.kmIn <= AT_STOP_KM : tripLayout().lens[t.i] - t.kmIn <= AT_STOP_KM) return null;
  const v = vehicleState(r, now);
  if (v && v.km <= 0.4) return null;
  return now >= r.t0 + (hasForecast(r.s.from, 'dep') && rideTrip(r.s, 0) ? MISSED_MS.forecast : MISSED_MS.timetable) ? r : null;
}

export function boarded(t: TrackState, now: number): boolean {
  const st = journey.steps[t.i];
  return st?.type === 'ride' && !t.off && !t.missed && !t.arrived && t.kmIn >= BOARDED_KM && st.t0 != null && now >= st.t0;
}

let rodeTo: { t: TrackState; kmIn: number } | null = null;
function ridingPlace(t: TrackState, now: number): TripPlace {
  if (fixAge() <= RIDE_STALE_MS || !boarded(t, now)) return t;
  const st = journey.steps[t.i] as JourneyRideStep, v = vehicleState(st, now), len = tripLayout().lens[t.i];
  const past = st.t1 != null && now >= st.t1 ? len : t.kmIn;
  let km = Math.min(Math.max(v ? v.km : past, past), len);
  if (rodeTo?.t === t) km = Math.max(km, rodeTo.kmIn);
  rodeTo = { t, kmIn: km };
  return km > t.kmIn ? { i: t.i, kmIn: km } : t;
}

export function placeUserDot() {
  if (!userLngLat) return;
  let at: LngLat = userLngLat;
  const t = tracking.track, st = t && !t.off && !t.arrived ? journey.steps[t.i] : null;
  const routed = !!st && st.type !== 'ride' && (st.walks || []).some((w) => w?.net && !w.approx);
  if (routed && t && !t.guess && t.d <= Math.max(12, Math.min(userAccuracy, 50))) at = pointAlong(stepLine(st!), t.kmIn) || at;
  else if (t && boarded(t, nowMs()) && t.d <= Math.max(30, Math.min(1.5 * userAccuracy, 120))) {
    const p = ridingPlace(t, nowMs());
    at = pointAlong(stepLine(journey.steps[p.i]), p.kmIn) || at;
  }
  userMarker.setLngLat(at);
}

let hereFor: { t: TrackState; v: number; here: { onRide: boolean; bearing: number | null } } | null = null;
export function tripHere(): { onRide: boolean; bearing: number | null } | null {
  const t = tracking.track;
  if (!t || t.off || t.arrived || !gpsOn()) return null;
  if (hereFor?.t === t && hereFor.v === tracking.geoVersion) return hereFor.here;
  const st = journey.steps[t.i], onRide = st.type === 'ride' && !t.missed && t.kmIn > 0;
  let bearing: number | null = null;
  if (!t.guess) {
    const cs = stepLine(st), a = pointAlong(cs, t.kmIn), b = pointAlong(cs, t.kmIn + 0.025);
    if (a && b && distKm(a, b) > 0.008) bearing = bearingDeg(a, b);
  }
  return (hereFor = { t, v: tracking.geoVersion, here: { onRide, bearing } }).here;
}

export function trackJourney() { trackOnce(); placeUserDot(); }

function tripEndPoint(): LngLat | null {
  for (let i = journey.steps.length - 1; i >= 0; i--) { const cs = stepLine(journey.steps[i]); if (cs.length) return cs[cs.length - 1]; }
  return null;
}

function trackOnce() {
  if (!journey.steps.length || !gpsOn() || !tripLive()) { tracking.track = null; return; }
  const now = nowMs(), lay = tripLayout(), tp = timeProgress(now);
  const prev = tracking.track && !tracking.track.off && tracking.track.v === tracking.geoVersion ? tracking.track : null;
  const ref = prev ? prev.km : tp ? lay.km0[tp.i] + tp.kmIn : 0;
  const fixAt = fixTime(), fresh = fixAt > tracking.fixAt, acc = Math.min(Math.max(userAccuracy, 10), 150);
  const vmax = prev ? Math.max(...journey.steps.slice(prev.i, prev.i + 3).map(topSpeed)) : 0;
  const reach = prev && prev.i < journey.steps.length
    ? { lo: -Infinity, hi: prev.km + (fresh ? (vmax * Math.max(0, fixAt - tracking.fixAt) / 1000 + 2 * acc + 100) / 1000 : 0) } : null;
  if (!reach) tracking.jump = null;
  const seen = takenFix(), rawAcc = seen?.acc ?? userAccuracy, poor = rawAcc > POOR_ACC;
  const both = snapBoth(userLngLat!, ref, now, reach, prev ? offWeight(userAccuracy) : 1);
  let s = both.best;
  if (!s) { tracking.track = null; return; }
  const free = both.free;
  if (reach && free && Math.abs(free.km - s.km) > 0.2 && free.d + Math.max(25, acc / 2) < s.d) {
    const j = tracking.jump, along = j ? (topSpeed(journey.steps[free.i]) * Math.max(0, fixAt - j.at) / 1000 + 2 * acc + 100) / 1000 : 0;
    const n = !j ? 1 : fixAt === j.at ? j.n : Math.abs(free.km - j.km) <= along ? j.n + 1 : 1;
    tracking.jump = { km: free.km, at: fixAt, n };
    if (n >= 3) { s = free; tracking.jump = null; }
  } else tracking.jump = null;
  tracking.fixAt = fixAt;
  const arrive = (t: TripSnap) => {
    const a: TrackState = { ...t, i: journey.steps.length - 1, kmIn: 0, km: lay.total, v: tracking.geoVersion, offCount: 0, off: false, onRoute: true, arrived: true, missed: null };
    delete a.walkedKmIn; delete a.guess;
    return a;
  };
  if (tracking.arrivedAt === journey.steps) { tracking.track = arrive(s); return; }
  const here = journey.steps[s.i], onFoot = here.type !== 'ride' && !s.guess && (here.walks || []).some((w) => w?.net && !w.approx);
  const tolAcc = Math.min(Math.max(userAccuracy, rawAcc), 150);
  const tol = onFoot ? Math.max(25, tolAcc) + 20 : Math.max(35, tolAcc) + 30;
  const near = Math.min(s.d, free ? free.d : Infinity);
  const onRoute = !!tracking.track?.onRoute || near <= tol;
  if ((searchState.tripStart || journey.origin?.query) && !onRoute) { tracking.track = null; return; }
  const was = tracking.track, wasOff = !!was?.off;
  let offCount = near > tol ? (was?.offCount || 0) + (fresh ? 1 : 0) : 0;
  const offAt = near > tol ? (was?.offCount && was.offAt) || fixAt : undefined;
  const backCount = wasOff && near <= tol ? (was!.backCount || 0) + (fresh ? 1 : 0) : 0;
  if (wasOff && near <= tol && backCount < (poor ? 2 : 1)) offCount = was!.offCount;
  const offNow = poor ? offCount >= 3 && fixAt - (offAt ?? fixAt) >= OFF_POOR_MS : offCount >= 2;
  const hold = onRoute && noteFix(s, fresh, fixAt, tol);
  tracking.track = { ...s, v: tracking.geoVersion, offCount, offAt: offAt ?? (wasOff ? was!.offAt : undefined), backCount, off: (offNow || (wasOff && offCount > 0)) && !hold, onRoute };
  if (tracking.track.off) return;
  const dest = destMarker._map && destMarker.getLngLat().toArray();
  const pastRides = journey.steps.slice(s.i).every((st) => st.type !== 'ride');
  const onFootLast = journey.steps.some((st) => st.type === 'walk' && st.final);
  const fixLL = seen?.ll ?? userLngLat!, radius = Math.min(0.04, Math.max(0.02, rawAcc / 1000)), end = tripEndPoint();
  const there = (!!dest && distKm(fixLL, dest) < radius) || (!!end && distKm(fixLL, end) < Math.max(0.025, radius));
  const lastRide = journey.steps.filter((st): st is JourneyRideStep => st.type === 'ride').pop();
  const pullingIn = here === lastRide && lay.lens[s.i] - s.kmIn < 0.025;
  const ridden = pastRides || (!!lastRide && lastRide.t1 != null && (now >= lastRide.t1 || (now >= lastRide.t1 - 60000 && !pullingIn)));
  if (((pastRides || !onFootLast) && lay.total - s.km < 0.025) || (there && ridden)) {
    tracking.track = { ...arrive(s), offCount: tracking.track.offCount, onRoute };
    if (there) tracking.arrivedAt = journey.steps;
  }
  tracking.track.missed = tracking.track.arrived ? null : missedRide(tracking.track, now);
  if (!tracking.track.missed && tracking.track.i !== tracking.autoStep) {
    tracking.autoStep = tracking.track.i;
    if (now - tracking.userPickedAt > 20000 && !journey.list) goToStep(tracking.track.i, true);
  }
}

export function journeyProgress(): TripPlace | null {
  if (tracking.track && !tracking.track.off && gpsOn()) {
    const p = ridingPlace(tracking.track, nowMs());
    return p === tracking.track ? p : { ...tracking.track, ...p };
  }
  return journey.steps.length ? timeProgress() : null;
}

export function progressTime() {
  const t = tracking.track && !tracking.track.off && gpsOn() ? tracking.track : null;
  if (!t) return { t: nowMs(), gps: false };
  if (t.arrived) return { t: Infinity, gps: true };
  const st = journey.steps[t.i], len = tripLayout().lens[t.i], kmIn = ridingPlace(t, nowMs()).kmIn;
  if (st.t0 == null || st.t1 == null) return { t: nowMs(), gps: false };
  return { t: st.t0 + (st.t1 - st.t0) * (len ? Math.min(1, kmIn / len) : 1), gps: true };
}

// ---- Map markers ----
const nowEl = document.createElement('div');
nowEl.className = 'route-now';
nowEl.setAttribute('aria-hidden', 'true');
export const nowMarker = new maplibregl.Marker({ element: nowEl });

const vehEl = document.createElement('div');
vehEl.className = 'route-veh';
vehEl.setAttribute('role', 'img');
vehEl.addEventListener('click', () => { if (vehEl.title) showToast(vehEl.title, 5000); });
export const vehMarker = new maplibregl.Marker({ element: vehEl });

function vehicleHonesty(st: JourneyRideStep, v: VehicleState) {
  const s = st.s, n = Math.max(0, s.legs.findIndex((_, x) => !!rideTrip(s, x, true)));
  const trip = v.trip || rideTrip(s, n, true), info = trip && KANTE_LIVE.liveInfoOf(trip);
  if (!trip && s.live.some((k) => k.trip && k.fails >= 2)) return KANTE_LIVE.liveText({ state: LiveState.STALE }, null, developerMode());
  if (v.engine) {
    const p = v.engine, calls = new Map((v.trip.calls || []).map((c) => [c.seq, c]));
    const measuredHere = p.state === PositionState.BETWEEN && !p.stepped && KANTE_LIVE.depMeasured(info, p.seq);
    const dep = measuredHere ? (p.dep ?? KANTE_LIVE.liveDep(calls.get(p.seq))) : null;
    const obs = info?.observedSeq != null ? calls.get(info.observedSeq) : null;
    return KANTE_LIVE.liveText(info, { basis: p.basis, from: v.from, leftS: dep != null ? Math.max(0, v.tNow - dep) : null, observedAt: obs?.quay?.stationName }, developerMode());
  }
  if (info?.state === LiveState.STALE) return KANTE_LIVE.liveText(info, null, developerMode());
  const forecast = s.stops.some((x) => hasForecast(x, 'dep') || hasForecast(x, 'arr'));
  return forecast ? { text: developerMode() ? 'Estimated from forecasts' : '', dim: false } : KANTE_LIVE.liveText({ state: LiveState.TIMETABLE }, null, developerMode());
}

let vehShown: { st: JourneyRideStep; path: LngLat[]; km: number; at: number } | null = null;
let vehAnim = 0, vehAnimAt = 0, vehDrawnKm = NaN;
export const vehMarkerShows = (ride: JourneyRide) => !!vehMarker._map && vehShown?.st.s === ride;

function shownKm(st: JourneyRideStep, km: number, now: number) {
  const s = vehShown?.st === st && vehShown.path === st.path ? vehShown : null;
  const ahead = vehicleState(st, now + 1000), rate = ahead ? Math.max(0, ahead.km - km) : 0;
  const k = s ? KANTE_LIVE.glide(s.km, km, rate, (now - s.at) / 1000, Math.max(0.5, 60 * rate)) : km;
  vehShown = { st, path: st.path, km: k, at: now };
  return k;
}

function placeVehMarker(st: JourneyRideStep, km: number) {
  if (Math.abs(km - vehDrawnKm) < 0.0005 && vehMarker._map) return;
  vehDrawnKm = km;
  vehMarker.setLngLat(pointAlong(st.path, km)!);
}

function animateVehMarker(t: number) {
  vehAnim = 0;
  if (!vehMarker._map || !vehShown || document.hidden) return;
  vehAnim = requestAnimationFrame(animateVehMarker);
  if (t - vehAnimAt < 50) return;
  vehAnimAt = t;
  const now = nowMs(), st = vehShown.st, v = vehicleState(st, now);
  if (v) placeVehMarker(st, shownKm(st, v.km, now));
}

export function updateNowMarker() {
  const now = nowMs();
  const ride = journey.steps.find((st): st is JourneyRideStep => st.type === 'ride' && st.t0 != null && now >= st.t0 && now <= st.t1!);
  const gps = !!tracking.track && !tracking.track.off && gpsOn();
  const drawn = !!ride && ride.s.legs.some((l) => vehShowsTrip(l.tripId, l.serviceDate));
  const v = ride && !drawn && !(gps && journey.steps[tracking.track!.i] === ride && !tracking.track!.missed) ? vehicleState(ride, now) : null;
  if (v && ride!.path.length > 1) {
    const j = ride!.s.line, key = lineLabel(j) + '|' + j.category;
    if (vehEl.dataset.key !== key) {
      vehEl.dataset.key = key;
      vehEl.innerHTML = icon(modeOf(j.category));
      vehEl.appendChild(document.createTextNode(lineLabel(j)));
      lineVars(vehEl, j);
    }
    const how = vehicleHonesty(ride!, v);
    vehEl.title = how.text;
    vehEl.setAttribute('aria-label', `${MODE_NAME[modeOf(j.category)] || 'Vehicle'} ${lineLabel(j)}${how.text ? `: ${how.text}` : ''}`);
    vehEl.classList.toggle('dim', how.dim);
    const km = shownKm(ride!, v.km, now);
    if (!vehMarker._map) { vehDrawnKm = NaN; placeVehMarker(ride!, km); vehMarker.addTo(map); } else placeVehMarker(ride!, km);
    if (!vehAnim) vehAnim = requestAnimationFrame(animateVehMarker);
  } else { vehMarker.remove(); vehShown = null; }
  const tp = !gpsOn() && !ride ? timeProgress(now) : null;
  const pos = tp && !tp.ended ? pointAlong(stepLine(journey.steps[tp.i]), tp.kmIn) : null;
  nowEl.title = developerMode() ? 'Estimated from the live timetable (no GPS)' : 'Estimated position';
  if (pos) { nowMarker.setLngLat(pos); if (!nowMarker._map) nowMarker.addTo(map); }
  else nowMarker.remove();
}
