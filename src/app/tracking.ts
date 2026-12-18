// ---------- Live tracking: where you and your vehicle are on the trip ----------
// Swiss operators publish no open live vehicle positions, so a vehicle is placed from its live (real-time)
// stop times; you are followed by GPS, snapped onto the trip's line. Without GPS, the live times place you.
import * as maplibregl from 'maplibre-gl';
import { map } from './map.ts';
import { showToast } from '../toast.ts';
import { fixAge, fixTime, gpsOn, takenFix, userAccuracy, userLngLat, userMarker } from './location.ts';
import { destMarker } from './search.ts';
import { hasForecast, icon, journeyEnd, lineLabel, lineVars, liveMs, modeOf, routedSpan, stopName, footEnd, gotAt, movedOff, viaArrival, viaAsked, viaNow, viaOnward, viaStep, STATION_WELL_KM, WELL_KM, type JourneyRideStep, type JourneyStep } from './journey-steps.ts';
import { rideTrip } from './live-engine.ts';
import { vehShowsTrip } from './live-vehicles.ts';
import { MODE_NAME } from './sheet.ts';
import { goToStep } from './pill.ts';
import { developerMode } from '../dom.ts';
import { bearingDeg, cumKm, distKm, lengthKm, pointAtKm, projectOnSeg, projectOnto, sameEnds } from '../geo.ts';
import { journey, searchState, tracking, type JourneyDest, type JourneyVia } from './state.ts';
import { noteFix } from './walk-reroute.ts';
import { KANTE_LIVE, type KanteAdvancedPosition } from '../live.ts';
import type { JourneyRide } from '../engine-journey.ts';
import { engineNow, nowMs } from '../now.ts';
import { fromSwiss, swissDate, swissHm } from '../swiss-time.ts';
import { LiveState, PositionState, type Trip } from '../kante-api.ts';

// ---------------------------------------------------------------- your place on the trip

/** A place on the trip: the step (its index in journeySteps) and how many km into that step's line. walkedKmIn: how
 *  far of it is drawn as walked, when that is less (on a walk's guessed stretch: snapToTrip()). */
interface TripPlace { i: number; kmIn: number; walkedKmIn?: number }
/** Where the live timetable says you are (timeProgress()). ended: the last timed step is over. */
export interface TimedPlace extends TripPlace { ended?: boolean }
/** A GPS position snapped onto the trip (snapToTrip()). */
export interface TripSnap extends TripPlace {
  /** What the snap was chosen by: metres off the line, plus the penalties for going backwards and boarding early. */
  cost: number;
  /** Metres off the line. */
  d: number;
  /** km into the whole trip. */
  km: number;
  /** On a guessed stretch of a walk (guessedKm()): not routed, so the blue dot is not put on it, and the walk is
   *  drawn as walked only up to where the stretch begins (walkedKmIn), until you are within 25 m of the walk's end. */
  guess?: boolean;
}
/** GPS progress (`track`): the last fix snapped onto the trip. */
export interface TrackState extends TripSnap {
  /** The geoVersion its km were measured on. */
  v: number;
  /** Fixes in a row that were off the line; two make it `off` (on coarse GPS three, over OFF_POOR_MS at least). */
  offCount: number;
  /** When the first of those was taken (ms). */
  offAt?: number;
  off: boolean;
  /** Off the route, fixes in a row back near it: one ends it (on coarse GPS, two). */
  backCount?: number;
  /** You have been on the route at some fix (a trip that starts elsewhere is not "off the route" before that). */
  onRoute?: boolean;
  /** Where the last fix within the route's reach had you on it (undefined: none yet). Off the route, or while that is
   *  being made sure of, a Replan goes by that, not by the line's nearest point to where you have wandered
   *  (live-line.ts replan()). */
  lastOn?: { i: number; kmIn: number };
  /** The ride that has left without you (missedRide()). */
  missed?: JourneyRideStep | null;
  /** Within 25 m of the trip's end along its line, or within the GPS accuracy of the destination (counted as 20 to
   *  40 m); when the trip ends on foot, only past its last ride. For good (tracking.arrivedAt) only on a fix that is
   *  itself there (trackOnce()). */
  arrived?: boolean;
}
/** The trip's steps laid end to end (tripLayout()): each step's length and where it starts, in km. */
interface TripLayout {
  /** The geoVersion and the steps it was measured for. */
  v: number;
  steps: JourneyStep[];
  lens: number[];
  km0: number[];
  total: number;
}
// ---------------------------------------------------------------- the vehicle of a ride

/** Where a ride's vehicle is along the ride's line: at a stop (its name), or between two. */
interface VehiclePlace {
  km: number;
  at?: string | null;
  from?: string | null;
  to?: string | null;
}
/** …placed by the Kante engine: its position moved on to `tNow` (the engine's clock, unix seconds), and the trip it is of. */
interface EngineVehiclePlace extends VehiclePlace { engine: KanteAdvancedPosition; tNow: number; trip: Trip }
/** …placed from the ride's live stop times. */
interface TimedVehiclePlace extends VehiclePlace { engine?: undefined; tNow?: undefined; trip?: undefined }
/** vehicleState() */
type VehicleState = EngineVehiclePlace | TimedVehiclePlace;

// A step's line in travel order (a change without a walk is just the platform); a walk rerouted from where you were
// begins with the part already walked (walkedPoints() of it)
function stepLine(st: JourneyStep): LngLat[] {
  if (st._lv === tracking.geoVersion) return st._line!;
  let cs = st.type === 'ride' ? st.path : [...(st.walked || []).flatMap((pc) => pc.coords), ...(st.lines || []).flat()];
  if (!cs.length && st.type === 'change') cs = st.points.filter(Boolean).slice(-1) as LngLat[];
  st._lv = tracking.geoVersion;
  st._line = cs || [];
  return st._line;
}
/** A step's length, km (along stepLine()). */
export const stepKm = (st: JourneyStep) => lengthKm(stepLine(st));
let layCache: TripLayout | null = null;
export function tripLayout(): TripLayout {
  if (layCache && layCache.v === tracking.geoVersion && layCache.steps === journey.steps) return layCache;
  const lens: number[] = [], km0: number[] = [];
  let total = 0;
  journey.steps.forEach((st) => { km0.push(total); const l = stepKm(st); lens.push(l); total += l; });
  layCache = { v: tracking.geoVersion, steps: journey.steps, lens, km0, total };
  return layCache;
}
/** How many of stepLine()'s points are of the part already walked (a rerouted walk): GPS is not snapped onto it. */
const walkedPoints = (st: JourneyStep) => (st.walked || []).reduce((n, pc) => n + pc.coords.length, 0);
/** The nearest point of a line to p: metres away, and km along the line. */
export function nearestOnLine(cs: LngLat[], p: LngLat): { d: number; km: number } {
  const q = projectOnto(cs, cumKm(cs), p);
  return q ? { d: q.d, km: q.km } : { d: Infinity, km: 0 };
}
// A line's cumulative lengths, kept per line array (a line is a new array whenever it changes): every GPS fix snaps
// onto every step's line
const cumOf = new WeakMap<LngLat[], number[]>();
const lineCum = (cs: LngLat[]) => { let cum = cumOf.get(cs); if (!cum) cumOf.set(cs, cum = cumKm(cs)); return cum; };
// The point km along a line (clamped to it)
const pointAlong = (cs: LngLat[], km: number): LngLat | null => (cs.length ? pointAtKm(cs, lineCum(cs), km) : null);
// How far along a ride's line (km) each of its stops is. Where the engine laid the ride onto the rails and roads, each
// stop is a vertex of the line (pathIdx): exact, also where the line passes the same place twice (a loop, a terminus
// it goes round). Else each stop is projected onto the line drawn through them.
export function stopKms(st: JourneyRideStep): number[] {
  if (st._kmFor === st.path) return st._kms!;
  const cs = st.path, cum = cumKm(cs);
  if (st.pathIdx && st.pathIdx.length === st.stops.length && st.pathIdx.every((i) => i < cs.length)) {
    st._kms = st.pathIdx.map((i) => cum[i]);
    st._kmFor = cs;
    return st._kms;
  }
  let j0 = 0;
  st._kms = st.stops.map((p) => {
    let best: { d: number; j: number; km: number } | null = null;
    for (let j = j0; j < cs.length - 1; j++) {
      const q = projectOnSeg(p, cs[j], cs[j + 1]);
      if (!best || q.d < best.d) best = { d: q.d, j, km: cum[j] + q.t * (cum[j + 1] - cum[j]) };
      if (q.d < 40) break; // the line runs through every stop: take the first pass, not a later one nearby
    }
    if (!best) return cum[cum.length - 1];
    j0 = best.j;
    return best.km;
  });
  st._kmFor = cs;
  return st._kms;
}

// Where a ride's vehicle is now → { km, at } or { km, from, to } (+ engine: the Kante engine's position, when it
// placed it), or null when it is not on this part of its route
export function vehicleState(st: JourneyRideStep, now: number): VehicleState | null { return engineVehicle(st, now) || timedVehicle(st, now); }
// The engine's position (timed from measured stops, forecasts or on-board reports), laid onto the drawn ride: of the
// trip the ride is on now. A ride you stay seated on over several trips is on the last one that has left the stop
// where it begins (by the live times): an older answer for the trip before must not place the vehicle there.
function engineVehicle(st: JourneyRideStep, now: number): EngineVehiclePlace | null {
  const s = st.s;
  let n = 0;
  for (let x = 1; x < s.legs.length; x++) {
    const k = s.seqIdx[x].get(s.legs[x].from?.seq ?? -1), t = k == null ? null : liveMs(s.stops[k], 'dep');
    if (t != null && now >= t) n = x;
  }
  const trip = rideTrip(s, n), pos = trip && trip.position;
  if (!pos) return null;
  // moved on by the engine's clock (src/clock.ts: as its answers tell it, so a wrong phone clock doesn't matter); a
  // `now` other than the present (a second on, for the vehicle's speed) by as much
  const tNow = engineNow() + (now - nowMs()) / 1000;
  const p = KANTE_LIVE.advance(pos, trip!.calls, tNow);
  // the trip's stops laid onto the ride's by seq; a position elsewhere leaves the timetable placing below
  const r = KANTE_LIVE.rideKm(p, s.seqIdx[n], stopKms(st), st.stopIdx || []);
  if (!r) return null;
  const name = (x: number) => st.s.stops[x] && stopName(st.s.stops[x]);
  return r.at != null ? { km: r.km, at: name(r.at), engine: p!, tNow, trip: trip! } : { km: r.km, from: name(r.from), to: name(r.to), engine: p!, tNow, trip: trip! };
}
// From its live stop times: at a stop while it is due there, else between two stops in proportion to time
function timedVehicle(st: JourneyRideStep, now: number): TimedVehiclePlace | null {
  interface TimedStop { km: number; a: number; d: number; name: string }
  const list = st.s.stops, kms = stopKms(st);
  const pts = (st.stopIdx || []).map((k, m) => {
    const stop = list[k];
    const a = liveMs(stop, 'arr'), d = liveMs(stop, 'dep');
    return { km: kms[m], a: a != null ? a : d, d: d != null ? d : a, name: stopName(stop) };
  }).filter((x): x is TimedStop => x.a != null && x.km != null);
  if (pts.length < 2 || now < pts[0].d || now > pts[pts.length - 1].a) return null;
  for (let n = 0; n < pts.length - 1; n++) {
    const p = pts[n], q = pts[n + 1];
    if (now <= p.d) return { km: p.km, at: p.name };
    if (now < q.a) return { km: p.km + (q.km - p.km) * ((now - p.d) / Math.max(1, q.a - p.d)), from: p.name, to: q.name };
  }
  const z = pts[pts.length - 1];
  return { km: z.km, at: z.name };
}

// Where the live timetable says you are → { i, kmIn, ended }, or null before the trip starts
function timeProgress(now = nowMs()): TimedPlace | null {
  let last: TimedPlace | null = null;
  for (let i = 0; i < journey.steps.length; i++) {
    const st = journey.steps[i];
    if (st.t0 == null || st.t1 == null) continue;
    if (now < st.t0) return last; // between steps: waiting where the last one ended
    const len = tripLayout().lens[i];
    if (now >= st.t1) { last = { i, kmIn: len }; continue; }
    let k = null;
    if (st.type === 'ride') { const v = vehicleState(st, now); k = v && v.km; }
    else if (st.type === 'change' && st.walkMin > 0) k = Math.min(1, (now - st.t0) / (st.walkMin * 60000)) * len;
    if (k == null) k = ((now - st.t0) / Math.max(1, st.t1 - st.t0)) * len;
    return { i, kmIn: k };
  }
  return last && { ...last, ended: true };
}

// The trip is under way (or about to be): only then does GPS move you along it, so a trip planned for later is left alone
export function tripLive(now = nowMs()) {
  const first = journey.steps.find((st) => st.t0 != null);
  return !!first && now >= first.t0! - 30 * 60000 && now <= journeyEnd() + 30 * 60000;
}

// A walk's guessed stretches (the engine's approxStart / approxEnd, kept as approxTo / approxFrom; all of a line
// that is all a guess: no path found, or not routed yet), as km ranges along its step's line (stepLine()): what
// journey-steps.ts draws dashed.
function guessedKm(st: JourneyStep, cum: number[]): [number, number][] {
  if (st.type === 'ride') return [];
  const out: [number, number][] = [];
  let o = walkedPoints(st); // where line k begins in stepLine()
  (st.lines || []).forEach((l, k) => {
    const w = st.walks && st.walks[k], z = o + l.length - 1;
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
/** GPS coarser than this (m, as the phone gives it) is "coarse": more fixes, and longer, before it says much. */
const POOR_ACC = 50;
/** On coarse GPS, "Off the route" only after the first fix off it is this old (ms). */
const OFF_POOR_MS = 8000;
/** How much the metres off the line count in the snap within reach: all of them on precise GPS, less as it gets
 *  coarser (down to 0.3 at 100 m), so that keeping on along the trip decides where a coarse fix puts you. */
const offWeight = (acc: number) => Math.min(1, Math.max(0.3, 30 / Math.max(1, acc)));
/** Where you can have got to since the last fix: km into the trip. */
interface Reach { lo: number; hi: number }
// Snap a GPS position onto the trip. Ties go to the earlier step (waiting at the stop, not yet riding);
// going backwards and boarding before the vehicle has left are penalised, so loops and parallel lines stay right.
// On a walk's guessed stretch (guessedKm()) you are where you are, as on any line (how far you are from it, where along
// it, so the next fix, the distance left, the bar and arrival go by that); only the walk drawn as walked stops where
// the stretch begins (walkedKmIn: on the guessed start, or a walk all guessed, not at all; on the guessed end, up to
// where the routed part ends), until you are within 25 m of the walk's end. The blue dot is not put on it
// (placeUserDot()), there too.
export function snapToTrip(p: LngLat, ref: number, now: number, reach?: Reach | null): TripSnap | null {
  return snapBoth(p, ref, now, reach).best;
}
// The snap within `reach` (best), and the best anywhere on the trip (free): a place outside reach is not taken from one
// fix (it costs a kilometre and more), however near the line it is.
// dw: how much the metres off the line count in the snap within reach (offWeight()); the free one counts them all
function snapBoth(p: LngLat, ref: number, now: number, reach?: Reach | null, dw = 1): { best: TripSnap | null; free: TripSnap | null } {
  const lay = tripLayout();
  let best: TripSnap | null = null, free: TripSnap | null = null;
  journey.steps.forEach((st, i) => {
    const cs = stepLine(st);
    if (!cs.length) return;
    const early = st.type === 'ride' && st.t0 != null && now < st.t0 - 60000 ? 150 : 0;
    // walkedKmIn: on a guessed stretch, how far it is drawn as walked; reachOnly: a place only for the snap within reach
    const consider = (d: number, kmIn: number, walkedKmIn?: number, reachOnly?: boolean) => {
      const km = lay.km0[i] + kmIn;
      const cost = d * dw + early + (km < ref ? (ref - km) * 500 : (km - ref) * 20);
      const out = reach ? Math.max(0, reach.lo - km, km - reach.hi) : 0;
      const c = cost + (out > 0 ? 1000 + out * 2000 : 0);
      // free: where the fix is nearest the line, wherever that is (ties to the nearer to where you were)
      const near = d + early + Math.abs(km - ref) * 2;
      const snap = (x: number): TripSnap => walkedKmIn == null ? { cost: x, d, i, kmIn, km } : { cost: x, d, i, kmIn, km, walkedKmIn, guess: true };
      if (!best || c < best.cost) best = snap(c);
      if (!reachOnly && (!free || near < free.cost)) free = snap(near);
    };
    if (cs.length === 1) { consider(distKm(p, cs[0]) * 1000, 0); return; }
    const cum = lineCum(cs), guesses = guessedKm(st, cum), k0 = cum[walkedPoints(st)] || 0; // (where the way on begins)
    const nearEnd = distKm(p, cs[cs.length - 1]) < 0.025; // within 25 m of the walk's end: drawn as walked up to you
    // (a rerouted walk: only onto the way from where it was rerouted, not back onto the part already walked)
    for (let j = walkedPoints(st); j < cs.length - 1; j++) {
      const q = projectOnSeg(p, cs[j], cs[j + 1]), k = cum[j] + q.t * (cum[j + 1] - cum[j]);
      // on a guess: past where it begins (where a routed part ends is on that part), or anywhere on a guess the walk starts with
      const g = guesses.find(([a, b]) => k >= a && k <= b && (k > a || a === k0));
      consider(q.d, k, g ? (nearEnd ? k : g[0]) : undefined);
      // the fix's foot on the segment is out of reach, but some of the segment is not: its nearest place within reach
      // (a long straight stretch must not let one fix carry you to its far end)
      if (reach) {
        const s0 = lay.km0[i] + cum[j], s1 = lay.km0[i] + cum[j + 1], kk = lay.km0[i] + k; // (the segment, km into the trip)
        const lo = Math.max(s0, reach.lo), hi = Math.min(s1, reach.hi);
        if (lo <= hi && (kk < lo || kk > hi) && s1 > s0) {
          const kc = Math.min(hi, Math.max(lo, kk)), t = (kc - s0) / (s1 - s0);
          const pt: LngLat = [cs[j][0] + (cs[j + 1][0] - cs[j][0]) * t, cs[j][1] + (cs[j + 1][1] - cs[j][1]) * t];
          // (cum[j] exactly at the segment's start, where a guess may begin: kc - km0[i] can miss it by a rounding)
          const kin = kc === s0 ? cum[j] : kc - lay.km0[i], gc = guesses.find(([a, b]) => kin >= a && kin <= b && (kin > a || a === k0));
          consider(distKm(p, pt) * 1000, kin, gc ? (nearEnd ? kin : gc[0]) : undefined, true);
        }
      }
    }
  });
  return { best, free };
}

// The fastest you can move on a step, m/s: on foot (running for it), or on board (the line's mode)
function topSpeed(st: JourneyStep) {
  if (st.type !== 'ride') return 7;
  const m = modeOf(st.s.line.category);
  return m === 'train' ? 70 : m === 'bus' || m === 'tram' || m === 'boat' || m === 'cable' ? 28 : 40;
}

/** When a ride counts as gone without you, from when it was due to leave (its live time, ms): measured leaving (or
 *  measured further on) after `measured`. Nothing measured (trains and buses run late without the live data saying
 *  so yet): while you are at its stop, never (you are waiting for it, and see it come or go); on the way there, after
 *  `forecast` when the engine has a forecast for it, `timetable` when it has only the timetable (rideGone()). */
const MISSED_MS = { measured: 90000, forecast: 3 * 60000, timetable: 8 * 60000 };
/** Has a ride left where you board it, by the live data? 'measured': its departure there was measured, or the vehicle
 *  was measured at a stop after it; 'unconfirmed': nothing measured says so (its time may simply have passed: a late
 *  train the live data does not know is late yet). */
export function rideGone(s: JourneyRide): 'measured' | 'unconfirmed' {
  const trip = rideTrip(s, 0, true), seq = s.legs[0] && s.legs[0].from?.seq;
  const info = trip && KANTE_LIVE.liveInfoOf(trip);
  if (!info || seq == null || info.observedSeq == null) return 'unconfirmed';
  return info.observedSeq > seq || KANTE_LIVE.depMeasured(info, seq) ? 'measured' : 'unconfirmed';
}
/** At a ride's stop: within this (km) of where it starts, or of the end of the walk to it. */
const AT_STOP_KM = 0.05;
// Still at (or on the way to) the stop of a ride that has left without you? Not as soon as its time has passed: only
// once it was measured leaving, or, on the way there, after long enough that it is not just late (MISSED_MS).
export function missedRide(t: TripPlace, now: number): JourneyRideStep | null {
  if (fixAge() > 20000) return null;
  const st = journey.steps[t.i];
  // (walked to a via place boarded at; else at a via place with a walk on from it, that walk's ride)
  const atStop = st.type === 'ride' ? st : st.nextRide ?? viaOnward(journey.steps, t.i), r = atStop ?? viaOnward(journey.steps, t.i + 1);
  if (!r || r.t0 == null || now < r.t0 + MISSED_MS.measured) return null;
  if (st === r && movedOff(r, t.kmIn)) return null; // moving along it: on board (a via left on it: behind, journey-steps.ts viaNow())
  if (rideGone(r.s) === 'measured') return r;
  // (not measured: at its stop you are waiting for it; on the way, its vehicle placed by its times still about the stop)
  if (st === r ? t.kmIn <= AT_STOP_KM : atStop && tripLayout().lens[t.i] - t.kmIn <= AT_STOP_KM) return null;
  const v = vehicleState(r, now);
  if (v && v.km <= 0.4) return null;
  return now >= r.t0 + (hasForecast(r.s.from, 'dep') && rideTrip(r.s, 0) ? MISSED_MS.forecast : MISSED_MS.timetable) ? r : null;
}

// On a walk, the blue dot sits on the walking route while GPS puts you within its accuracy of it (the halo stays
// where GPS says), so it does not wander through walls; on a ride, or away from the route, it shows GPS as it is.
export function placeUserDot() {
  if (!userLngLat) return;
  let at: LngLat = userLngLat;
  const t = tracking.track, st = t && !t.off && !t.arrived ? journey.steps[t.i] : null;
  const routed = !!st && st.type !== 'ride' && (st.walks || []).some((w) => w && w.net && !w.approx); // only onto real paths, never a straight guess
  if (routed && t && !t.guess && t.d <= Math.max(12, Math.min(userAccuracy, 50))) at = pointAlong(stepLine(st!), t.kmIn) || at;
  // on board (well along the ride: boarded()), on its line: GPS inside a vehicle wanders off its rails and roads
  else if (t && boarded(t, nowMs()) && t.d <= Math.max(30, Math.min(1.5 * userAccuracy, 120))) {
    const p = ridingPlace(t, nowMs());
    at = pointAlong(stepLine(journey.steps[p.i]), p.kmIn) || at;
  }
  userMarker.setLngLat(at);
}
/** On board for sure: GPS has you well along a ride (BOARDED_KM on from where it starts), after it has left, not off
 *  the route nor left behind. Only then does the ride's vehicle say anything about where you are. */
const BOARDED_KM = 0.3;
export function boarded(t: TrackState, now: number): boolean {
  const st = journey.steps[t.i];
  return st?.type === 'ride' && !t.off && !t.missed && !t.arrived && t.kmIn >= BOARDED_KM && st.t0 != null && now >= st.t0;
}
/** No fix for this long (ms) on board (a tunnel, GPS lost in the train): your place follows the vehicle meanwhile. */
const RIDE_STALE_MS = 15000;
// Where you are on board: where the last fix put you, or once that is RIDE_STALE_MS old, where the vehicle is by its
// live times when that is further on (no further than the ride's end). Only shown (the bar, the live line, the dot),
// never taken as where GPS put you: it cannot tell boarding, getting off or arrival.
// The vehicle's place goes no further back than shown before for the same fix (its times end at its last stop: on to
// there).
let rodeTo: { t: TrackState; kmIn: number } | null = null;
function ridingPlace(t: TrackState, now: number): TripPlace {
  if (fixAge() <= RIDE_STALE_MS || !boarded(t, now)) return t;
  const st = journey.steps[t.i] as JourneyRideStep, v = vehicleState(st, now), len = tripLayout().lens[t.i];
  const past = st.t1 != null && now >= st.t1 ? len : t.kmIn;
  let km = Math.min(Math.max(v ? v.km : past, past), len);
  if (rodeTo && rodeTo.t === t) km = Math.max(km, rodeTo.kmIn);
  rodeTo = { t, kmIn: km };
  return km > t.kmIn ? { i: t.i, kmIn: km } : t;
}
/** Where you are on the trip, for the follow camera (follow-cam.ts): on a ride or not, and which way the trip's line
 *  goes there (deg; looking 25 m on, so a bend of the path or track does not swing it), null when GPS does not put you
 *  on a known stretch of it (off the route, on a walk's guessed stretch, arrived, the last metres of a step). */
let hereFor: { t: TrackState; v: number; here: { onRide: boolean; bearing: number | null } } | null = null;
export function tripHere(): { onRide: boolean; bearing: number | null } | null {
  const t = tracking.track;
  if (!t || t.off || t.arrived || !gpsOn()) return null;
  // (asked a few times a second: measured again only for a new fix or new lines)
  if (hereFor && hereFor.t === t && hereFor.v === tracking.geoVersion) return hereFor.here;
  const st = journey.steps[t.i];
  const onRide = st.type === 'ride' && !t.missed && t.kmIn > 0;
  let bearing: number | null = null;
  if (!t.guess) {
    const cs = stepLine(st), a = pointAlong(cs, t.kmIn), b = pointAlong(cs, t.kmIn + 0.025);
    if (a && b && distKm(a, b) > 0.008) bearing = bearingDeg(a, b);
  }
  hereFor = { t, v: tracking.geoVersion, here: { onRide, bearing } };
  return hereFor.here;
}
export function trackJourney() {
  trackOnce();
  placeUserDot();
}
// Where the trip's line ends: the door or the place of its last walk, else where its last ride ends
function tripEndPoint(): LngLat | null {
  for (let i = journey.steps.length - 1; i >= 0; i--) {
    const cs = stepLine(journey.steps[i]);
    if (cs.length) return cs[cs.length - 1];
  }
  return null;
}
function trackOnce() {
  if (!journey.steps.length || !gpsOn() || !tripLive()) { tracking.track = null; return; }
  const now = nowMs(), lay = tripLayout(), tp = timeProgress(now);
  // where you were at the last fix (measured on today's lines), else where the timetable puts you
  const prev = tracking.track && !tracking.track.off && tracking.track.v === tracking.geoVersion ? tracking.track : null;
  const ref = prev ? prev.km : tp ? lay.km0[tp.i] + tp.kmIn : 0;
  // From a place on the trip you can only have got so far since that fix (at the top speed of the step you were on):
  // on a line that passes the same place twice (a loop, the way out and back beside it, a walk beside the ride), or
  // past a stray fix, you stay where you were going. The fix's own time: the same fix followed again (the page does
  // every few seconds) gets you no further, and does not count again towards being off the route or towards a jump.
  const fixAt = fixTime(), fresh = fixAt > tracking.fixAt;
  const acc = Math.min(Math.max(userAccuracy, 10), 150);
  // (back along the trip is only dear, as it was: a fix that put you on too far is undone by the next one)
  // (at the top speed of the step you were on or the next ones: from the platform onto a train between two fixes)
  const vmax = prev ? Math.max(...journey.steps.slice(prev.i, prev.i + 3).map(topSpeed)) : 0;
  const reach = prev && prev.i < journey.steps.length
    ? { lo: -Infinity, hi: prev.km + (fresh ? (vmax * Math.max(0, fixAt - tracking.fixAt) / 1000 + 2 * acc + 100) / 1000 : 0) }
    : null;
  if (!reach) tracking.jump = null; // nothing to jump from (a trip just opened, or you were off it)
  // (coarse GPS: keeping on along the trip weighs more than which line a fix is nearest, from a place on it only)
  // (the fix behind where you are, as the phone gave it: a fix left out since says nothing of this one)
  const seen = takenFix(), rawAcc = seen?.acc ?? userAccuracy, poor = rawAcc > POOR_ACC;
  const both = snapBoth(userLngLat!, ref, now, reach, prev ? offWeight(userAccuracy) : 1);
  let s = both.best;
  if (!s) { tracking.track = null; return; }
  // Somewhere else on the trip, much nearer the fix than the place within reach (on, out of reach; or back, further
  // than going back is believed from one fix), is believed when three fixes in a row (each taken later than the one
  // before) agree on it: the line really does go on there (you got on a vehicle the timetable did not expect, GPS was
  // lost for a while), or you were put on the wrong pass of a line that passes the same place twice
  const free = both.free;
  if (reach && free && Math.abs(free.km - s.km) > 0.2 && free.d + Math.max(25, acc / 2) < s.d) {
    const j = tracking.jump;
    const along = j ? (topSpeed(journey.steps[free.i]) * Math.max(0, fixAt - j.at) / 1000 + 2 * acc + 100) / 1000 : 0;
    const n = !j ? 1 : fixAt === j.at ? j.n : Math.abs(free.km - j.km) <= along ? j.n + 1 : 1;
    tracking.jump = { km: free.km, at: fixAt, n };
    if (n >= 3) { s = free; tracking.jump = null; }
  } else tracking.jump = null;
  tracking.fixAt = fixAt;
  const arrive = (t: TripSnap) => {
    const a: TrackState = { ...t, i: journey.steps.length - 1, kmIn: 0, km: lay.total, v: tracking.geoVersion, offCount: 0, off: false, onRoute: true, arrived: true, missed: null };
    delete a.walkedKmIn;
    delete a.guess;
    return a;
  };
  // Arrived for good: you stay arrived (walking on into the building, GPS straying there or lost for a while do not
  // undo it) until another trip is opened, whose steps are new ones
  if (tracking.arrivedAt === journey.steps) { tracking.track = arrive(s); return; }
  // walks follow exact footpaths now, so leaving one shows sooner than leaving a ride's line
  const here = journey.steps[s.i];
  const onFoot = here.type !== 'ride' && !s.guess && (here.walks || []).some((w) => w && w.net && !w.approx);
  // (by the fix's own accuracy: the steadied position can look surer than the street it is in)
  const tolAcc = Math.min(Math.max(userAccuracy, rawAcc), 150);
  const tol = onFoot ? Math.max(25, tolAcc) + 20 : Math.max(35, tolAcc) + 30;
  // A trip that starts somewhere else: you are not "off the route" before you have been on it
  // (once you have been on it, leaving it again is "off the route", however long that lasts)
  // near some part of the trip is not off it, also while a jump there is not believed yet
  const near = Math.min(s.d, free ? free.d : Infinity);
  const onRoute = !!(tracking.track && tracking.track.onRoute) || near <= tol;
  // (a start reached first some other way, Ski down's valley stop, too: you are on the slopes)
  if ((searchState.tripStart || journey.origin?.query) && !onRoute) { tracking.track = null; return; }
  // Off the route: two fixes in a row beyond the tolerance, so one stray fix doesn't count; on coarse GPS three, the
  // first of them OFF_POOR_MS old at least (a coarse fix strays further, and for longer). Back on it: one fix near it,
  // on coarse GPS two in a row (a coarse fix that happens to fall near the route says little).
  const was = tracking.track, wasOff = !!was && was.off;
  let offCount = near > tol ? ((was && was.offCount) || 0) + (fresh ? 1 : 0) : 0;
  const offAt = near > tol ? (was && was.offCount && was.offAt) || fixAt : undefined;
  const backCount = wasOff && near <= tol ? ((was!.backCount || 0) + (fresh ? 1 : 0)) : 0;
  if (wasOff && near <= tol && backCount < (poor ? 2 : 1)) offCount = was!.offCount; // (still off until that is sure)
  const offNow = poor ? offCount >= 3 && fixAt - (offAt ?? fixAt) >= OFF_POOR_MS : offCount >= 2;
  // on another way to where the walk leads, the walk is rerouted from where you are (walk-reroute.ts): while that is
  // being made sure of or asked for, you are not told you are off the route (it is said at once when it fails)
  const hold = onRoute && noteFix(s, fresh, fixAt, tol);
  const off = (offNow || (wasOff && offCount > 0)) && !hold;
  const lastOn = s.d <= tol ? { i: s.i, kmIn: s.kmIn } : was?.lastOn;
  tracking.track = { ...s, v: tracking.geoVersion, offCount, offAt: offAt ?? (wasOff ? was!.offAt : undefined), backCount, off, onRoute, lastOn };
  // (off the route: short of every end from where GPS last had you on it, as gpsPlace() places you)
  if (tracking.track.off) { if (fresh) seenFrom(lastOn?.i ?? 0, now); return; }
  if (fresh) gotAndSeen(s, now);
  // Arrived: within 25 m of the trip's end along its line (a trip that ends on foot only past its last ride: not on
  // a bus 10 m before the stop a short walk leads on from), or with the fix itself at the end: within the GPS
  // accuracy (counted as 20 to 40 m) of the destination, or of where the trip's line ends (at least 25 m). That one
  // counts past the last ride, or from a minute before the last ride gets to its stop (live) on: the last walk can
  // double back beside the ride, so a fix there snaps onto the ride. Before then a ride passing the destination is
  // just passing, and in that minute a fix on the ride within 25 m of its stop is the vehicle pulling in.
  const dest = destMarker._map && destMarker.getLngLat().toArray();
  const pastRides = journey.steps.slice(s.i).every((st) => st.type !== 'ride');
  const onFootLast = journey.steps.some((st) => st.type === 'walk' && st.final);
  // (by the fix itself, as accurate as it says: a steadied position between two fixes either side of the destination
  // can be right at it while neither fix is)
  const fixLL = seen?.ll ?? userLngLat!, radius = Math.min(0.04, Math.max(0.02, rawAcc / 1000)); // km
  const end = tripEndPoint();
  const there = (!!dest && distKm(fixLL, dest) < radius) || (!!end && distKm(fixLL, end) < Math.max(0.025, radius));
  const lastRide = journey.steps.filter((st): st is JourneyRideStep => st.type === 'ride').pop();
  const pullingIn = here === lastRide && lay.lens[s.i] - s.kmIn < 0.025;
  const ridden = pastRides || (!!lastRide && lastRide.t1 != null && (now >= lastRide.t1 || (now >= lastRide.t1 - 60000 && !pullingIn)));
  if (((pastRides || !onFootLast) && lay.total - s.km < 0.025) || (there && ridden)) {
    tracking.track = { ...arrive(s), offCount: tracking.track.offCount, onRoute };
    // for good only on a fix that is itself there (not one that is only snapped onto the trip's end from far off:
    // a stray fix)
    if (there) tracking.arrivedAt = journey.steps;
  }
  tracking.track.missed = tracking.track.arrived ? null : missedRide(tracking.track, now);
  // move the cards along with you, unless you have just picked a step yourself
  if (!tracking.track.missed && tracking.track.i !== tracking.autoStep) {
    tracking.autoStep = tracking.track.i;
    if (now - tracking.userPickedAt > 20000 && !journey.list) goToStep(tracking.track.i, true);
  }
}

/** How near a ride's end (km, along it and as the crow flies) a fix is at it: 30 m; once it is due (a minute before
 *  its time on), a vehicle's length: a train stops with you anywhere along the platform, GPS under a roof strays. */
const rideEndKm = (st: JourneyRideStep, now: number) =>
  st.t1 == null || now < st.t1 - 60000 ? 0.03 : modeOf(st.s.line.category) === 'train' ? 0.2 : 0.05;
/** With a fix on the trip (snapped at `s`): at a ride's end (on it, or the step after it just begun), the vehicle got
 *  there (`got`; walks: walk-reroute.ts there()): when, its live time, no sooner than the fix before, nor later than
 *  now; then every end still ahead has GPS short of it now (`seen`: not got to before then, journey-steps.ts endAt()). */
function gotAndSeen(s: TripSnap, now: number) {
  const steps = journey.steps, here = steps[s.i], k = here.type === 'ride' ? s.i : s.i - 1, rode = steps[k];
  const at = (st: JourneyStep) => Math.min(now, Math.max(st.t1 ?? now, st.seen ?? -Infinity));
  if (rode?.type === 'ride' && !rode.got && rode.arrLL) {
    const r = rideEndKm(rode, now);
    if ((k === s.i ? tripLayout().lens[k] - s.kmIn : s.kmIn) < r && distKm(userLngLat!, rode.arrLL) < r) rode.got = { at: at(rode), ll: rode.arrLL };
  }
  // (on the walk on from a walk's end, a via place, no fix having had you at it: gone past it, a guess, not an arrival:
  // a street beside it snapped onto the walk on is no stay there. Its question may come, never its stay less. A fix
  // within VIA_END_KM of it is there: an arrival, a guess before then too)
  const end = rode && rode.type !== 'ride' && k < s.i ? footEnd(rode) : undefined, at12 = !!end && distKm(userLngLat!, end) < VIA_END_KM;
  if (end && (gotAt(rode) == null || (rode!.got!.guess && at12))) rode!.got = { at: at(rode!), ll: end, ...(at12 ? {} : { guess: true as const }) };
  seenFrom(s.i, now);
  keepVia(now);
}
/** When the via's stay counts from, kept with it once GPS has had you there (journey.via.at: viaNow() `sure`), and
 *  then it stands: a reload, Earlier / Later, another journey through it go on from there (pill.ts writes it to the
 *  plan's history entry). A new via, not the one changed: the history entries keep theirs as they were written. */
function keepVia(now: number) {
  const v = journey.via;
  if (!v || v.at != null) return;
  const g = gpsPlace(), s = viaNow(journey.steps, v.kanteId, v.stayS, g.p, now, g.here, null);
  if (s.sure && s.at != null) journey.via = stampVia({ ...v, at: s.at });
}
/** The via with the trip (its own destination) its arrival kept, or `since`, is for: `d`'s, unless it has one. */
export function stampVia(v: JourneyVia, d: JourneyDest | null = journey.dest): JourneyVia {
  const e = d && (d.own ?? d);
  return v.to || (v.at == null && v.since == null) || !e ? v : { ...v, to: { title: e.title, lngLat: e.lngLat, ...(e.kanteId ? { kanteId: e.kanteId } : {}) } };
}
function seenFrom(i: number, now: number) {
  for (let j = i; j < journey.steps.length; j++) if (gotAt(journey.steps[j]) == null) journey.steps[j].seen = now;
}
// Your place on the trip: GPS when it is following you, else the live timetable
export function journeyProgress(): TripPlace | null {
  if (tracking.track && !tracking.track.off && gpsOn()) {
    const p = ridingPlace(tracking.track, nowMs());
    return p === tracking.track ? p : { ...tracking.track, ...p };
  }
  return journey.steps.length ? timeProgress() : null;
}
/** Nearer the via place than this (km), a trip planned from you would start at it: the engine takes no via at an end
 *  (kante plan.rs: a place under 10 m from it). */
const VIA_END_KM = 0.012;
/** The via a trip planned again from where you are goes through (a Replan: live-line.ts replan(); a journey from on
 *  board: pill.ts), by journey-steps.ts viaNow() from where a fix that is not stale has you on the trip (off the
 *  route, or maybe off it: where a fix within its reach last had you), never the timetable's guess; no such fix (GPS
 *  gone, a picked start not left): by the signs of getting there kept from before.
 *  - keep: journey.via as it is to be: its whole stay, and when it counts from (`at`: GPS had you there, viaNow()
 *    `sure`; never the timetable's guess), kept with it so that a trip planned again, a reload, counts on from then,
 *    not from now.
 *  - via: as the trip asks for it: the stay left from then (viaAsked()).
 *  - done: GPS has you done with it (behind it; on board, a via place got to). It goes only once the rider says so
 *    (askViaDone()); `keep` is what is kept else: the stay left from a sign of getting there (viaNow() `sure`), else
 *    all of it (not been there, they say: the timetable's guess goes).
 *  - reached: a trip from here cannot go through it, its stay over is the time to leave (pill.ts startJourney()): at a
 *    via place (not a station) GPS had you get to, a fix on the trip having you at it still (within 30 m); or a few
 *    metres from it (VIA_END_KM: GPS gone too, where it last had you), its stay from getting there, else all of it
 *    from once the walk there is over (`since`, kept: planned again, it is not all of it from then again).
 *  `onBoard`: a journey from on board (viaOnBoard()). */
type ViaAnswer = { via: JourneyVia | null; keep: JourneyVia | null };
export function viaForReplan(onBoard = false): ViaAnswer & { reached: boolean; done: boolean; no: ViaAnswer | null } {
  const v = journey.via;
  if (!v) return { via: null, keep: null, reached: false, done: false, no: null };
  const { t, p, here: fix } = gpsPlace();
  const as = (keep: JourneyVia, reached = false, done = false, no?: JourneyVia) =>
    ({ via: viaAsked(keep), keep, reached, done, no: no ? { via: viaAsked(no), keep: no } : null });
  // (planned again from a start picked and not left, GPS not following you on the trip: the trip from there, the via
  // ahead with all of its stay)
  if (!t && searchState.tripStart) return as(v);
  const here = userLngLat;
  const now = nowMs(), s = viaNow(journey.steps, v.kanteId, v.stayS, p, now, fix, v.at);
  const keep = s.sure && s.at != null && s.at !== v.at ? stampVia({ ...v, at: s.at }) : v;
  const place = !v.kanteId?.startsWith('st:');
  // ("No", done with it by GPS: the stay left from a sign of getting there; none, or none left, all of it, as not been
  // there. Unanswered: as it is, an arrival GPS had kept)
  const notDone = s.sure && s.stayS > 0 ? keep : unkept(v);
  // (planned from there without it, a Replan at it, or once planned from a few metres of it (`since`): no step of the
  // trip goes to it, gone from it as far as from where GPS has you on the way on from it, viaNow())
  const left = s.at ?? (v.since != null && v.since <= now ? v.since : null);
  const away = left != null && !viaStep(journey.steps, v.kanteId) && !!fix && distKm(fix, v.lngLat) >= (place ? WELL_KM : STATION_WELL_KM);
  if (s.behind || away) return as(keep, false, true, notDone);
  // (on board you have left a via place you got to; a station's stay over is behind you already, viaNow())
  if (onBoard) return place && s.at != null ? as(keep, false, true, notDone) : as(keep);
  if (!place) return as(keep);
  // (GPS had you get there, and a fix on the trip has you at it still: within 30 m of it, or of where the walk there ends)
  if (s.sure && t && !t.off && !!fix && nearVia(v, fix, s.ll)) return as(keep, true);
  if (here && distKm(here, v.lngLat) < VIA_END_KM) {
    if (s.sure || v.since != null) return as(keep, true);
    // (no sign of getting there: all of its stay, from once the walk there is over, as across a fence the way round is
    // still to walk: by the live times, and late on it, what is left of it at its pace (rerouted, the new way's) from
    // where GPS has you on it; a ride there, none: you are here)
    const a = viaArrival(journey.steps, v.kanteId, v.stayS, p, now, null), w = a && a.end ? journey.steps[a.i] : null;
    let walkMs = w && w.type !== 'ride' ? Math.max(0, a!.t - now) : 0;
    const len = w && p && p.i === a!.i && w.type !== 'ride' ? tripLayout().lens[a!.i] : 0;
    const msPerKm = !w || w.type === 'ride' ? null : w.reroute ? w.reroute.sPerM * 1e6 : w.t0 != null && w.t1 != null && len > 0 ? (w.t1 - w.t0) / len : null;
    if (len > 0 && msPerKm != null) walkMs = Math.max(walkMs, Math.max(0, len - p!.kmIn) * msPerKm);
    return as(stampVia({ ...v, since: now + Math.ceil(walkMs / 1000) * 1000 }), true);
  }
  return as(keep);
}
/** What a Replan or a journey from on board goes on with, done with the via by GPS (viaForReplan() `done`), once the
 *  rider has answered (askViaDone()): Yes, without it; No, `no` (not been there: all of its stay, unless GPS had you
 *  there with some of it left); unanswered, as it is, with an arrival GPS has had you at meanwhile. */
export function viaAnswered(r: ViaAnswer & { no: ViaAnswer | null }, answer: boolean | null): ViaAnswer {
  if (answer) return { via: null, keep: null };
  if (answer === false) return r.no ?? r;
  const v = journey.via, k = r.keep && r.keep.at == null && v?.at != null && sameEnds(v, r.keep) ? { ...r.keep, at: v.at, to: v.to } : r.keep;
  return { via: viaAsked(k), keep: k };
}
/** The via without an arrival kept (not been there, the rider says; another trip's). */
const unkept = (v: JourneyVia): JourneyVia => (v.at == null && v.since == null && !v.to ? v : (({ at: _a, since: _s, to: _t, ...o }) => o)(v));
const nearVia = (v: JourneyVia, ll: LngLat, end: LngLat | null) => [v.lngLat, end].some((x) => !!x && distKm(ll, x) < 0.03);
/** Where the trip on show gets to the via (the walk there's end, the ride's): null, none. */
export const viaEndLL = () => { const v = journey.via; return v ? viaNow(journey.steps, v.kanteId, v.stayS, null, nowMs(), null, v.at).ll : null; };
/** A trip planned from `from` that starts at the via place (pill.ts startJourney()): a few metres from it (the engine
 *  takes no via there: kante plan.rs); or, its stay running, within 30 m of it, or of where the walk there ends (`end`:
 *  viaEndLL(), of the trip before), once GPS had you get there (journey.via.at); or within 30 m of it, once a trip
 *  was planned from it already (`since`: a few metres from it, a link's journey that starts there). Planned from
 *  there without it, leaving once its stay is over: when, ms, its earliest departure. The whole stay from getting there, else from when such a plan
 *  first counted it (`since`), else from now. null: it goes through the via, as asked (viaAsked()). */
export function viaAtStart(from: LngLat, end = viaEndLL()): number | null {
  const v = journey.via;
  if (!v || v.kanteId?.startsWith('st:')) return null;
  const t = v.at ?? v.since, staying = t != null && t + v.stayS * 1000 > nowMs();
  return distKm(from, v.lngLat) < VIA_END_KM || (staying && nearVia(v, from, v.at != null ? end : null)) ? (t ?? nowMs()) + v.stayS * 1000 : null;
}
export { viaAsked };
/** A kept arrival this long past its stay is another trip's (a plan opened again another day). */
const KEPT_MS = 3 * 3600000;
/** A trip to `dest` is about to be planned, at journey.query's time (trip-ends.ts showDestinationJourney(), before
 *  it is the trip's destination; pill.ts startJourney()): when the via's stay counts from goes if it is not this
 *  trip's: kept for another destination, or for a trip asked for another day, or after KEPT_MS. */
export function forgetVia(dest: JourneyDest) {
  const v = journey.via, from = v && (v.at ?? v.since);
  if (!v || from == null) return;
  const q = journey.query, now = nowMs(), end = (d: JourneyDest) => d.own ?? d; // (an add-on's stand-in stop: its own destination's trip)
  // (a time asked for on another day is another trip; leaving now, past midnight, the same: forgotten, the whole stay)
  const t = q.date || q.time ? fromSwiss(q.date || swissDate(now), q.time || swissHm(now), q.at) : null;
  const mine = v.to ?? journey.dest; // (the trip it is for, not whatever is on show: a place card opened first)
  if ((mine && !sameEnds(end(dest), end(mine))) || (t != null && swissDate(t) !== swissDate(from)) || Math.max(now, t ?? now) > from + v.stayS * 1000 + KEPT_MS) {
    journey.via = unkept(v);
  }
}
/** Done with the via by GPS (viaForReplan() `done`): whether it goes is the rider's to say, never the app's. Asked in
 *  the toast, Yes or No; unanswered (it fades, not while the pointer is over it or a button has the focus; another
 *  message takes its place) it is kept. `then(gone)`, while `still()`: the trip it was asked on is still the one
 *  (not another, nor the list again, nor ended). One question at a time: asked again, the one before goes, never
 *  answered. */
const ASK_MS = 10000;
export function askViaDone(via: JourneyVia, still: () => boolean, then: (gone: boolean | null) => void) {
  const id = ++tracking.viaAsk;
  const say = (gone: boolean | null) => { if (id === tracking.viaAsk) { tracking.viaAsk++; if (still()) then(gone); } };
  showToast(['Have you been to', { asIs: `${via.title}?` }], ASK_MS,
    [{ label: 'Yes', run: () => say(true) }, { label: 'No', run: () => say(false) }], () => say(null));
}
/** Where a fix that is not stale has you: `t` the track following you on the trip, `p` your place on it for the via
 *  (off the route, or maybe off it: where a fix within its reach last had you, never on it: before its start; not
 *  journeyProgress(), whose place on board follows the vehicle once GPS is lost), `here` the fix. Nothing with GPS
 *  gone. */
export function gpsPlace() {
  const t = userLngLat && gpsOn() ? tracking.track : null;
  return { t, p: !t ? null : t.off || t.offCount ? t.lastOn ?? { i: 0, kmIn: 0 } : t, here: t ? userLngLat : null };
}
/** The via of a journey from on board (pill.ts: the one offered, and the one asked again on "Update route"): as a
 *  Replan has it (viaForReplan()); `done`: GPS has you done with it (a via place got to, once on board; a station
 *  once its stay is over), for the rider to say whether it goes. */
export const viaOnBoard = () => { const v = viaForReplan(true); return { via: v.via, keep: v.keep, done: v.done, no: v.no }; };
// …as a moment of the trip, for the bar at the top
export function progressTime() {
  const t = tracking.track && !tracking.track.off && gpsOn() ? tracking.track : null;
  if (!t) return { t: nowMs(), gps: false };
  if (t.arrived) return { t: Infinity, gps: true };
  const st = journey.steps[t.i], len = tripLayout().lens[t.i], kmIn = ridingPlace(t, nowMs()).kmIn;
  if (st.t0 == null || st.t1 == null) return { t: nowMs(), gps: false };
  return { t: st.t0 + (st.t1 - st.t0) * (len ? Math.min(1, kmIn / len) : 1), gps: true };
}

// Map markers: the vehicle of the ride under way, and (without GPS) where the timetable says you are
const nowEl = document.createElement('div');
nowEl.className = 'route-now';
nowEl.setAttribute('aria-hidden', 'true'); // (the sheet says where you are on the trip)

export const nowMarker = new maplibregl.Marker({ element: nowEl });
const vehEl = document.createElement('div');
vehEl.className = 'route-veh';
vehEl.setAttribute('role', 'img');

vehEl.addEventListener('click', () => { if (vehEl.title) showToast(vehEl.title, 5000); }); // phones have no hover: a tap says how it was placed
export const vehMarker = new maplibregl.Marker({ element: vehEl });
// How the vehicle was placed, honestly: measured, forecast or timetable → { text, dim }
function vehicleHonesty(st: JourneyRideStep, v: VehicleState) {
  const s = st.s, n = Math.max(0, s.legs.findIndex((_, x) => !!rideTrip(s, x, true)));
  const trip = v.trip || rideTrip(s, n, true), info = trip && KANTE_LIVE.liveInfoOf(trip);
  // the engine had this ride but has stopped answering
  if (!trip && s.live.some((k) => k.trip && k.fails >= 2)) return KANTE_LIVE.liveText({ state: LiveState.STALE }, null, developerMode());
  if (v.engine) {
    const p = v.engine, calls = new Map((v.trip.calls || []).map((c) => [c.seq, c]));
    // "Left Zytglogge 1 min ago (measured)" only when that departure itself was measured: not when the vehicle was
    // only moved on from a stop because its departure time had passed (p.stepped)
    const measuredHere = p.state === PositionState.BETWEEN && !p.stepped && KANTE_LIVE.depMeasured(info, p.seq);
    const dep = measuredHere ? (p.dep != null ? p.dep : KANTE_LIVE.liveDep(calls.get(p.seq))) : null;
    const obs = info && info.observedSeq != null ? calls.get(info.observedSeq) : null;
    return KANTE_LIVE.liveText(info, { basis: p.basis, from: v.from,
      leftS: dep != null ? Math.max(0, v.tNow - dep) : null, observedAt: obs && obs.quay && obs.quay.stationName }, developerMode());
  }
  if (info && info.state === LiveState.STALE) return KANTE_LIVE.liveText(info, null, developerMode());
  const forecast = s.stops.some((x) => hasForecast(x, 'dep') || hasForecast(x, 'arr'));
  return forecast ? { text: developerMode() ? 'Estimated from forecasts' : '', dim: false } : KANTE_LIVE.liveText({ state: LiveState.TIMETABLE }, null, developerMode());
}
// The ride's vehicle as shown: glided along the ride's line (km) towards where the live data puts it, about 20 times
// a second between the page's updates (KANTE_LIVE.glide: never backwards, catching up at up to twice its pace)
let vehShown: { st: JourneyRideStep; path: LngLat[]; km: number; at: number } | null = null;
/** The ride under way's marker shows this ride's vehicle (vehicle-follow.ts then needs no marker of its own). */
export const vehMarkerShows = (ride: JourneyRide) => !!vehMarker._map && !!vehShown && vehShown.st.s === ride;
let vehAnim = 0, vehAnimAt = 0;
function shownKm(st: JourneyRideStep, km: number, now: number) {
  const s = vehShown && vehShown.st === st && vehShown.path === st.path ? vehShown : null;
  const ahead = vehicleState(st, now + 1000), rate = ahead ? Math.max(0, ahead.km - km) : 0; // km a second
  const k = s ? KANTE_LIVE.glide(s.km, km, rate, (now - s.at) / 1000, Math.max(0.5, 60 * rate)) : km;
  vehShown = { st, path: st.path, km: k, at: now };
  return k;
}
let vehDrawnKm = NaN;
function placeVehMarker(st: JourneyRideStep, km: number) {
  if (Math.abs(km - vehDrawnKm) < 0.0005 && vehMarker._map) return; // under half a metre: as it is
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
  // once GPS shows you on board, your blue dot is the vehicle
  // (the live layer draws the ride's vehicle itself where it has it: live-vehicles.ts)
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
