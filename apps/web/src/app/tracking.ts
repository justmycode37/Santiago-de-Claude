import * as maplibregl from 'maplibre-gl';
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
  locate,
  modeOf,
  stopKms,
  stopName,
  type JourneyRideStep,
  type JourneyStep,
} from './journey-steps.ts';
export { stopKms };
import { rideTrip } from './live-engine.ts';
import { vehShowsTrip } from './live-vehicles.ts';
import { MODE_NAME } from './sheet.ts';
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
import { rulesNow } from '../rules.ts';
import { journeyRules } from '../plan-flow.ts';
import { hillStart, type HillCue, type StreetSegment } from '../walk-start.ts';
import type { RoutedWalk } from './routing.ts';
import { journey, tracking, type JourneyOrigin, type JourneyVia } from './state.ts';
import { viasOf } from '../shared-journey.ts';
import type * as FollowWire from '../follow-wire.ts';
import { follow, lastView, trackingView } from './follow.ts';
import { KANTE_LIVE } from '../live.ts';
import { enginePosition, isLiveTrip, passings } from '../live-position.ts';
import * as LiveWire from '../live-wire.ts';
import type { JourneyRide } from '../engine-journey.ts';
import { engineNow, nowMs, toNow } from '../now.ts';
import { ownDot, ownMap } from './own-vehicle.ts';
import { lngLat, tripKey } from '../own.ts';
import { LiveState, PositionState, ll, type RideLeg, type StopCall, type Trip } from '../kante-api.ts';

/** `ended`: by its times it is over. */
export interface TimedPlace extends FollowWire.Position {
  ended?: boolean;
  walkedKmIn?: number | null;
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
  userMarker.setLngLat(ownDot() || (dot ? lngLat(dot) : userLngLat));
  startPin(userLngLat);
}
let hereFor: {
  t: NonNullable<typeof tracking.track>;
  v: number;
  here: { onRide: boolean; bearing: number | null };
} | null = null;
export function tripHere(): { onRide: boolean; bearing: number | null } | null {
  const t = activeTrack();
  if (!t || t.arrived) return null;
  if (hereFor?.t === t && hereFor.v === tracking.geoVersion) return hereFor.here;
  const st = journey.steps[t.i],
    cs = t.walkedKmIn != null ? [] : stepLine(st),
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
    last: st.s.stops[st.stopIdx[x.stop]],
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
    return fromStop(last.call == null ? st.s.to : st.s.stops[st.stopIdx[last.call]]);
  }
  return start === 'restart' && at
    ? { ll: lngLat(at.ll), label: 'Your location', you: true, at: at.t - toNow(0) }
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
/** Whether to ask if you have been to a via, before a new plan leaves it out. `nth`: of several, from the first. */
export function viaDone(onBoard = false, nth = 0, fromHere = false): boolean {
  const v = viasOf(journey.via)[nth],
    { t, p, here } = gpsPlace();
  if (!v || !t) return false;
  const n = viasOf(v).length;
  return !!locate(journey.steps, v.kanteId, { n, stayS: v.stayS, p, here, asking: { onBoard, fromHere } })?.ask;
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
/** Asks about each via you look done with, from the first, up to one you have not been to; `then` gets how many you have. `fromHere`: also about one you are at. */
export function askViasDone(
  onBoard: boolean,
  still: () => boolean,
  then: (been: number) => void,
  fromHere = false,
  been = 0,
): void {
  if (!viaDone(onBoard, been, fromHere)) return then(been);
  askViaDone(viasOf(journey.via)[been], still, (gone) =>
    gone ? askViasDone(onBoard, still, then, fromHere, been + 1) : then(been),
  );
}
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
