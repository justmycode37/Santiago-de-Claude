import * as maplibregl from 'maplibre-gl';
import { map } from './map.ts';
import { showToast } from '../toast.ts';
import { startPin } from './journey-map.ts';
import { fixTime, gpsOn, recentFixList, takenFix, userAccuracy, userLngLat, userMarker } from './location.ts';
import { destMarker } from './search.ts';
import {
  footEnd,
  gotAt,
  hasForecast,
  icon,
  journeyEnd,
  lineLabel,
  lineVars,
  liveMs,
  modeOf,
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
  cumKm,
  cumOf,
  distKm,
  lengthKm,
  mercX,
  mercY,
  pointAtKm,
  projectOnto,
  tileKey,
} from '../geo.ts';
import type { Fix } from '../gps-filter.ts';
import { loadRules, rulesNow } from '../rules.ts';
import { journeyRules } from '../plan-flow.ts';
import { hillStart, type HillCue, type StreetSegment } from '../walk-start.ts';
import type { RoutedWalk } from './routing.ts';
import { journey, searchState, tracking, type JourneyOrigin, type JourneyVia } from './state.ts';
import { rideTrouble, ridden } from './ride-trouble.ts';
import { SETTINGS } from '../settings.ts';
import { viasOf } from '../shared-journey.ts';
import { applyWalk, resetWalk, walkInput, type WalkDecision } from './walk-reroute.ts';
import { KANTE_LIVE } from '../live.ts';
import { enginePosition, isLiveTrip, passings } from '../live-position.ts';
import * as LiveWire from '../live-wire.ts';
import type { JourneyRide } from '../engine-journey.ts';
import { engineNow, nowMs, toNow } from '../now.ts';
import { OWN, ownDot, ownMap } from './own-vehicle.ts';
import { tripKey } from '../own.ts';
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
  | { engine: LiveWire.Moved; tNow: number; trip: Trip }
  | { engine?: undefined; tNow?: undefined; trip?: undefined }
);
type MapTile = NonNullable<ReturnType<(typeof map.style.tileManagers)[string]['getTileByID']>>;
const ASK_MS = 10000;
const streetCache = new WeakMap<MapTile, StreetSegment[]>(),
  resolvedGrade = new WeakMap<RoutedWalk, HillCue | null>();
const pointAlong = (cs: LngLat[], km: number): LngLat | null => (cs.length ? pointAtKm(cs, cumOf(cs), km) : null);
export const walkedPoints = (st: JourneyStep) => (st.walked || []).reduce((n, pc) => n + pc.coords.length, 0);
const activeTrack = () => (tracking.track && !tracking.track.off && gpsOn() ? tracking.track : null);
const isRoutedFoot = (st: JourneyStep | null | undefined) =>
  !!st && st.type !== 'ride' && (st.walks || []).some((w) => w?.net && !w.approx);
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
let layCache: { id?: number; v: number; steps: JourneyStep[]; lens: number[]; km0: number[]; total: number } | null =
  null;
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
const seconds = (ms: number | null | undefined) => (ms == null ? null : ms / 1000);
export function vehicleState(st: JourneyRideStep, now: number): VehicleState | null {
  const { s } = st,
    kms = stopKms(st),
    shown = st.stopIdx || [],
    at = (n: number, seq: number | undefined) => {
      const m = shown.indexOf(s.seqIdx[n].get(seq ?? -1) ?? -1);
      return m < 0 ? undefined : m;
    };
  const tNow = engineNow() + (now - nowMs()) / 1000,
    place = LiveWire.vehicle(journeyRules(), {
      now: now / 1000,
      engineNow: tNow,
      stops: shown.map((k, m) => ({
        km: kms[m],
        arr: seconds(liveMs(s.stops[k], 'arr')),
        dep: seconds(liveMs(s.stops[k], 'dep')),
        skipped: s.stops[k]?.skipped,
      })),
      legs: s.legs.map((leg, n) => {
        const { trip, at: told } = s.live[n] ?? {};
        return {
          first: at(n, leg.from?.seq),
          age: (nowMs() - (told ?? 0)) / 1000,
          live: !!trip && isLiveTrip(trip),
          position: trip?.position && enginePosition(trip.position),
          calls: trip?.position && passings(trip.calls, (seq) => at(n, seq)),
        };
      }),
    });
  if (!place) return null;
  const name = (m: number | null) => (m == null ? null : stopName(s.stops[shown[m]]));
  const { km, engine } = place,
    shownAt = { km, at: name(place.at), from: name(place.from), to: name(place.to) };
  return engine ? { ...shownAt, engine, tNow, trip: s.live[place.leg].trip! } : shownAt;
}
const timeProgress = (now = nowMs()): TimedPlace | null => trackingView(now)?.clock ?? null;
export const tripLive = (now = nowMs()) => trackingView(now)?.live === true;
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
function geometry(lay: ReturnType<typeof tripLayout>) {
  return journey.steps.map((st, i) => {
    const line = stepLine(st),
      cum = cumOf(line),
      mode = st.type === 'ride' ? modeOf(st.s.line?.category ?? '') : 'foot';
    return {
      start: lay.km0[i],
      mode: ['bus', 'tram', 'boat', 'cable'].includes(mode)
        ? 'local'
        : mode === 'train' || mode === 'foot'
          ? mode
          : 'other',
      points: line.map(([lon, lat], j) => [lat, lon, cum[j]]),
      walked: walkedPoints(st),
      guesses: guessedKm(st, cum),
      stops: st.type === 'ride' && st.stops?.length ? stopKms(st) : [],
      levels: st.walks?.flatMap((w, k) => w?.levels ?? st.lines![k].map(() => null)) ?? [],
    };
  });
}
interface Projection {
  id: number;
  best: TripSnap | null;
}
/** Asks the shared rules about the whole trip. Its geometry is sent once, then goes by its number. */
function ofTrip<T extends { id: number }>(question: 'snap' | 'follow', input: object): T | null {
  const rules = rulesNow();
  if (!rules) {
    void loadRules().catch(() => {});
    return null;
  }
  const lay = tripLayout(),
    ask = (by: object) => rules<T | null>('tracking', { [question]: { ...input, ...by } }),
    known = lay.id == null ? null : ask({ id: lay.id });
  if (known) return known;
  const out = ask({ layout: geometry(lay) });
  if (out) lay.id = out.id;
  return out;
}
function projectTrip(
  p: LngLat,
  reference: number,
  now: number,
  reach?: { lo: number; hi: number } | null,
): Projection | null {
  const off = tracking.gotOff ? journey.steps.findIndex((st) => st.type === 'ride' && st.s === tracking.gotOff) : -1;
  return ofTrip('snap', {
    point: [p[1], p[0]],
    reference,
    now,
    reach,
    first: off < journey.steps.length - 1 ? off + 1 : 0,
    departures: journey.steps.map((st) => st.t0),
  });
}
export const snapToTrip = (
  p: LngLat,
  ref: number,
  now: number,
  reach?: { lo: number; hi: number } | null,
): TripSnap | null => projectTrip(p, ref, now, reach)?.best ?? null;
export function rideGone(s: JourneyRide): 'measured' | 'unconfirmed' {
  const seq = s.legs?.[0]?.from?.seq,
    trip = rideTrip(s, 0, true),
    info = trip && KANTE_LIVE.liveInfoOf(trip);
  return info?.observedSeq != null && seq != null && (info.observedSeq > seq || KANTE_LIVE.depMeasured(info, seq))
    ? 'measured'
    : 'unconfirmed';
}
type Reading = { ll: number[]; acc: number; t: number; speed?: number | null };
const latLon = ([lon, lat]: LngLat) => [lat, lon];
const reading = (f: Fix): Reading => ({ ll: latLon(f.ll), acc: f.acc, t: toNow(f.t), speed: f.speed });
const stepIndex = (step: JourneyRideStep | null | undefined) =>
  step && journey.steps.includes(step) ? journey.steps.indexOf(step) : undefined;
function liveStep(st: JourneyStep, now: number, i: number) {
  const base = { t0: st.t0, t1: st.t1, seen: st.seen, got: gotAt(st) != null };
  if (st.type === 'ride') {
    const s = st.s,
      trouble = rideTrouble(s);
    return {
      ...base,
      t1: liveMs(s.to, 'arr') ?? st.t1,
      cancelled: trouble === 'cancelled',
      skipFrom: trouble === 'from',
      skipTo: trouble === 'to',
      vehicleKm: st.stops?.length ? vehicleState(st, now)?.km : undefined,
      measured: rideGone(s) === 'measured',
      forecast: !!hasForecast(s.from, 'dep') && !!rideTrip(s, 0),
      onboard: !!s.legs?.[0]?.onboard,
      key: `${i}|${s.from?.quay?.id ?? ''}|${s.from?.quay?.label ?? ''}`,
      departureKey: s.from?.quay?.id || undefined,
      arrivalKey: s.to?.quay?.id || undefined,
      from: st.depLL && latLon(st.depLL),
      to: st.arrLL && latLon(st.arrLL),
      sequences: (s.seqIdx ?? []).map((seq) =>
        [...seq].flatMap(([n, k]) => {
          const index = st.stopIdx.indexOf(k);
          return index < 0 ? [] : [[n, index]];
        }),
      ),
      calls: (st.stopIdx ?? []).map((k) => {
        const c = s.stops[k];
        return { at: liveMs(c, 'arr') ?? liveMs(c, 'dep'), dep: liveMs(c, 'dep'), skipped: !!c?.skipped };
      }),
    };
  }
  if (st.type === 'arrive') return base;
  const end = footEnd(st);
  return {
    ...base,
    walkMs: st.type === 'change' ? st.walkMin * 60000 : null,
    change: st.type === 'change',
    finalWalk: st.type === 'walk' && !!st.final,
    routed: isRoutedFoot(st),
    indoor: !!st._modelDrawn,
    climbs:
      !!st.floors?.length ||
      !!st.walks?.some(
        (w) => w?.facts && w.facts.stairsDown + w.facts.stairsUp + w.facts.lifts + w.facts.escalators > 0,
      ),
    locked: !!st._modelDrawn || !!(st.lines && st._askFor === st.lines && st._netFor !== st.lines),
    next: stepIndex(st.nextRide),
    via: stepIndex(viaOnward(journey.steps, i)),
    to: end && latLon(end),
    rate: st.reroute?.sPerM,
    eta: st.reroute?.eta,
  };
}

interface View {
  watch: boolean;
  gps: boolean;
  live: boolean;
  cameraAboard: boolean;
  clock: TimedPlace | null;
  i: number;
  arrived: boolean;
  ended: boolean;
  missed: number | null;
  onward: {
    start: 'vehicle' | 'position' | 'stop' | 'restart' | null;
    aboard: { step: number; leg: number; stop: number; lastSeq: number; nextSeq: number; runs: boolean } | null;
    last: [number, number | null] | null;
    restart: Reading | null;
    strayed: Reading | null;
    sure: TripPlace | null;
  };
  exits: {
    i: number;
    arrives: number;
    isAhead: boolean;
    wasOn: boolean;
    isFar: boolean;
    isThere: boolean;
    prompt: boolean;
    atEnd: boolean;
  }[];
  progress: TripPlace | null;
  dot: [number, number] | null;
  boarded: boolean;
  waiting: number | null;
  ahead: [number, number][];
  keptMissed: number | null;
}
interface FollowResult {
  id: number;
  state: string;
  track: (Omit<TrackState, 'missed' | 'v'> & { snap: TripSnap; missed: number | null; version: number }) | null;
  permanent: boolean;
  rolling: number[];
  riding: number[];
  early: number | null;
  gone: number | null;
  passed: number | null;
  effects: {
    seenFrom: number | null;
    reached: [number, number][];
    walk: WalkDecision | null;
    eta: { step: number; at: number } | null;
  };
  view: View;
}
/** What is known of the rides whatever the clock says. */
type Known = { arrived: boolean; riding: number[]; early: number | null; gone: number | null; passed: number | null };
interface Session {
  state?: string;
  known: Known;
  track: TrackState | null;
  view: View;
}
const sessions = new WeakMap<JourneyStep[], Session>();
const session = () => sessions.get(journey.steps);
function transition(now: number, probe?: TripPlace): FollowResult | null {
  if (!journey.steps.length) return null;
  const last = session(),
    seen = takenFix();
  const raw =
    seen ??
    (userLngLat && Number.isFinite(userAccuracy) && fixTime()
      ? { ll: userLngLat, t: fixTime(), acc: userAccuracy }
      : null);
  const fix =
    userLngLat && raw && Number.isFinite(userAccuracy)
      ? { point: latLon(userLngLat), acc: userAccuracy, raw: reading(raw) }
      : null;
  const off = journey.steps.findIndex((st) => st.type === 'ride' && st.s === tracking.gotOff);
  const got = off >= 0 ? journey.steps[off].got : null;
  return ofTrip('follow', {
    now,
    version: tracking.geoVersion,
    state: last?.state,
    restore: last && !last.state ? last.known : undefined,
    steps: journey.steps.map((st, i) => liveStep(st, now, i)),
    planned: journey.conn?.t0,
    end: journey.conn ? journeyEnd() : undefined,
    startsElsewhere: !!(searchState.tripStart || journey.origin?.query),
    destination: destMarker.at && latLon(destMarker.at),
    pace: (SETTINGS.prefs().walkKmh || 4.7) / 3.6,
    fix,
    recent: recentFixList().map(reading),
    vehicle: {
      gotOff: off >= 0 ? off : null,
      offAt: got?.at,
      offPlace: got?.ll && latLon(got.ll),
      ...OWN.following(stepIn),
    },
    anchor:
      tracking.track && tracking.track !== last?.track && tracking.track.v === tracking.geoVersion
        ? { i: tracking.track.i, kmIn: tracking.track.kmIn }
        : null,
    reroute: walkInput(),
    probe,
  });
}
/** The step whose ride is in this vehicle (`tripId|serviceDate`), and ends at the stop `to` if that is given. */
function stepIn(id: string, to?: number): number | null {
  const i = journey.steps.findIndex(
    (st) => st.type === 'ride' && st.s.legs.some((leg) => tripKey(leg) === id) && (to == null || st.s.to?.seq === to),
  );
  return i < 0 ? null : i;
}
const rideAt = (i: number | null) => (i == null ? null : (journey.steps[i] as JourneyRideStep));
export function missedRide(t: TripPlace, now: number): JourneyRideStep | null {
  return rideAt(transition(now, t)?.track?.missed ?? null);
}
export const notOnItYet = () => !!(searchState.tripStart || journey.origin?.query) && !tracking.track?.onRoute;
export const trackingView = (now = nowMs()) => {
  return transition(now)?.view;
};
export const boarded = (t: TrackState, now: number): boolean => t === tracking.track && !!trackingView(now)?.boarded;
export function placeUserDot() {
  if (!userLngLat) return;
  const dot = session()?.view.dot;
  userMarker.setLngLat(ownDot() || (dot ? [dot[1], dot[0]] : userLngLat));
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
/** The clock was put right by `by` ms: the moments kept move with it, and the fixes are judged afresh. */
export function clockMoved(by: number) {
  const last = session();
  if (last) sessions.set(journey.steps, { ...last, state: undefined });
  for (const st of journey.steps) {
    if (st.seen != null) st.seen += by;
    if (st.got) st.got.at += by;
    if (st.type !== 'ride' && st.reroute) st.reroute.eta += by;
  }
  resetWalk();
}
/** The step of the last ride they have got off from, also once nothing more is known of where that was (-1: none). */
export const passedAt = () => session()?.known.passed ?? -1;
/** Where they were counts no more: the journey goes by its times until there is another fix. That they are off the route goes too. What has come of its rides (been on, missed, got off) has no place in it and stays, so that nobody is told to get off a ride they have left; that of a simulation goes. */
export function forgetTrack(switched: boolean) {
  const last = session();
  tracking.track = null;
  if (!last) return;
  if (!switched)
    return void sessions.set(journey.steps, {
      ...last,
      state: undefined,
      track: null,
      known: { ...last.known, early: null },
    });
  sessions.delete(journey.steps);
  tracking.arrivedAt = null;
  for (const st of journey.steps) if (st.type === 'ride') ridden.delete(st.s), rolling.delete(st.s);
}
export function trackJourney() {
  trackOnce();
  placeUserDot();
}
function trackOnce() {
  const now = nowMs(),
    result = transition(now);
  if (!result) return void (tracking.track = null);
  const { track, effects: e, view, state } = result;
  if (track) {
    const { snap, version, missed, ...base } = track;
    tracking.track = { ...base, ...snap, v: version, missed: rideAt(missed) };
  } else tracking.track = null;
  const { permanent: arrived, riding, early, gone, passed } = result;
  sessions.set(journey.steps, { view, state, track: tracking.track, known: { arrived, riding, early, gone, passed } });
  if (result.permanent) tracking.arrivedAt = journey.steps;
  for (const i of result.rolling) rolling.add((journey.steps[i] as JourneyRideStep).s);
  for (const i of result.riding) ridden.add((journey.steps[i] as JourneyRideStep).s);
  for (const [i, at] of e.reached) {
    const st = journey.steps[i],
      end = st.type === 'ride' ? st.arrLL : footEnd(st);
    if (end) st.got = { at, ll: end };
  }
  if (e.seenFrom != null) for (const st of journey.steps.slice(e.seenFrom)) if (gotAt(st) == null) st.seen = now;
  applyWalk(e.walk, e.eta, tracking.track);
  if (tracking.track && !tracking.track.off && !tracking.track.missed && tracking.track.i !== tracking.autoStep) {
    tracking.autoStep = tracking.track.i;
    if (now - tracking.userPickedAt > 20000 && !journey.list) goToStep(tracking.track.i, true);
  }
}
export function journeyProgress(): TripPlace | null {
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
  return { leg: st.s.legs[x.leg], last: st.s.stops[st.stopIdx[x.stop]], lastSeq: x.lastSeq, nextSeq: x.nextSeq };
}
export const strayed = () => session()?.view.onward.strayed ?? null;
/** The rides a good position has shown you on, or past. */
const wasOn = (st: JourneyRideStep) => ridden.has(st.s) || st.s.legs[0].onboard;
export const wasOnRide = wasOn;
export const fromStop = (stop: StopCall): JourneyOrigin => ({ ll: ll(stop.quay?.pos), label: stopName(stop) });
/** Where another way begins when neither a vehicle nor a position now says: at a stop of the trip, or where a position last had you on it. */
export function startAgain(now = nowMs()): JourneyOrigin | null {
  const { start, last, restart: at } = trackingView(now)?.onward ?? {};
  if (start === 'stop' && last) {
    const st = journey.steps[last[0]] as JourneyRideStep;
    return fromStop(last[1] == null ? st.s.to : st.s.stops[st.stopIdx[last[1]]]);
  }
  return start === 'restart' && at
    ? { ll: [at.ll[1], at.ll[0]], label: 'Your location', you: true, at: at.t - toNow(0) }
    : null;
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
    // A newly anchored walk can already have a track before the next transition.
    p: !t
      ? null
      : session()?.track === t
        ? session()!.view.onward.sure
        : t.off || t.offCount
          ? (t.lastOn ?? { i: 0, kmIn: 0 })
          : t,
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
      : st!.t0! + (st!.t1! - st!.t0!) * (len ? Math.min(1, (journeyProgress()?.kmIn ?? t.kmIn) / len) : 1),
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
        basis: v.trip.position?.basis,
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
