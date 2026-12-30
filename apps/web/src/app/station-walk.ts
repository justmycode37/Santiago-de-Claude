import { rulesNow } from '../rules.ts';
import { sparesData } from '../util.ts';
import { trainSplit } from '../train-split.ts';
import { userLngLat } from './location.ts';
import { lineDrawn } from './quick-line.ts';
import { stopName, stopUic, viasAt, type JourneyRideStep, type JourneyStep } from './journey-steps.ts';
import { platformOf } from './live-vehicles.ts';
import { dateValue } from './trip-ends.ts';
import { bearingDeg, distKm, pathBearing } from '../geo.ts';
import { journey, searchState } from './state.ts';
import { SETTINGS } from '../settings.ts';
import { Station3D, stationRouter, type Station3DEndpoint } from '../station3d.ts';
import { PLATFORMS, startPlatforms } from './platforms.ts';
import type { JourneyPlatformAt } from '../engine-journey.ts';
import type { RideEnd, Station3DTrain } from '../train-formation.ts';
import type { StationWalkPlan } from './routing.ts';
import { Mode, QuayPrecision, ll, lls, type StopCall } from '../kante-api.ts';

const S3_NEAR_KM = 0.5,
  RIDE_MODE: Partial<Record<Mode, Station3DTrain['mode']>> = {
    [Mode.RAIL]: 'train',
    [Mode.TRAM]: 'tram',
    [Mode.BUS]: 'bus',
  };
const s3Key = (stop: StopCall | null | undefined) => (Station3D && stop && Station3D.has(stopUic(stop))) || null;
const bearingOf = (a: LngLat | undefined, b: LngLat | undefined) =>
  a && b && (a[0] !== b[0] || a[1] !== b[1]) ? bearingDeg(a, b) : null;
const occ = (n?: number) => (n === 1 || n === 2 || n === 3 ? n : null);
const s3End = (
  stop: StopCall,
  at: JourneyPlatformAt | null | undefined,
  edge = at?.edge,
  raw = platformOf(stop),
  ref = raw !== '–' ? raw : edge?.ref || '',
  pos = at?.ll || (stop.quay?.pos ? ll(stop.quay.pos) : null),
) =>
  ({
    ...(ref ? { stop: { uic: stopUic(stop), ref } } : {}),
    ...(pos ? { ll: pos } : {}),
    ...(edge?.level != null ? { level: edge.level } : {}),
  }) as Station3DEndpoint;
function trainChain(ride: JourneyRideStep): JourneyRideStep[] {
  const steps = journey.steps,
    i = steps.indexOf(ride),
    out = [ride];
  const isTrain = (st: JourneyStep | undefined): st is JourneyRideStep =>
    st?.type === 'ride' && st.s.legs[0]?.line?.mode === Mode.RAIL;
  for (let j = i; i >= 0 && steps[j - 1]?.type === 'change' && isTrain(steps[j - 2]); j -= 2)
    out.unshift(steps[j - 2] as JourneyRideStep);
  for (let j = i; i >= 0 && steps[j + 1]?.type === 'change' && isTrain(steps[j + 2]); j += 2)
    out.push(steps[j + 2] as JourneyRideStep);
  return out;
}
export function trainAtRide(ride: JourneyRideStep, role: 'board' | 'alight'): Station3DTrain | null {
  const legs = ride.s.legs,
    first = legs[0],
    last = legs.at(-1)!,
    mode = first?.line && RIDE_MODE[first.line.mode],
    bc = ride.s.stops[0],
    ac = ride.s.stops.at(-1);
  if (!first || !mode || !bc || !ac) return null;
  const g0 = lls(first.geometry),
    g1 = lls(last.geometry),
    p0 = lls(first.path),
    p1 = last === first ? p0 : lls(last.path);
  const bh = first.straightHops.includes(0) ? null : pathBearing(p0, false),
    ah = last.straightHops.includes(last.intermediate.length) ? null : pathBearing(p1, true);
  const end = (c: StopCall, pos: LngLat | null, heading: number | null): RideEnd => ({
    uic: stopUic(c),
    ref: c.quay?.label || '',
    sectors: c.quay?.sectors || '',
    name: stopName(c),
    key: null,
    walk: null,
    ll: pos,
    heading,
  });
  const board = end(bc, ride.depLL, mode === 'train' ? bh : (bh ?? first.bearing ?? bearingOf(g0[0], g0[1])));
  const alight = end(ac, ride.arrLL, mode === 'train' ? ah : (ah ?? bearingOf(g1.at(-2), g1.at(-1))));
  const leg = role === 'board' ? first : last,
    { uic, ref, sectors } = role === 'board' ? board : alight,
    o1 = occ(bc.occupancy?.first),
    o2 = occ(bc.occupancy?.second);
  const section = trainSplit(legs)?.destination;
  return {
    id: [first.tripId, first.serviceDate, board.uic, alight.uic, section].join('|'),
    publicTrip: !!journey.options?.request?.publicTrip,
    section,
    mode,
    role,
    board,
    alight,
    through: legs.length === 1,
    number: leg.number || '',
    trip: leg.tripId || undefined,
    tripDate: leg.serviceDate || undefined,
    operator: leg.line?.operator || '',
    category: leg.line?.category || '',
    line: leg.line?.name || '',
    headsign: first.headsign || '',
    date: first.serviceDate,
    dep: bc.aimedDep ?? bc.dep ?? null,
    uic,
    ref,
    sectors,
    occupancy: o1 || o2 ? { first: o1, second: o2 } : null,
    delayS: bc.live && bc.dep != null && bc.aimedDep != null ? bc.dep - bc.aimedDep : null,
    toUic: alight.uic,
    toName: alight.name,
  };
}
/** The platform as a whole, wherever along it you stand: which coach is best is asked for that. */
const anywhere = (end: Station3DEndpoint): Station3DEndpoint => (end.stop && end.spot ? { ...end, spot: false } : end);
function s3Ride(
  ride: JourneyRideStep | null | undefined,
  role: 'board' | 'alight',
  inChain = false,
): Station3DTrain | null {
  const train = ride ? trainAtRide(ride, role) : null;
  if (!train || (train.mode === 'train' && !train.ref)) return null;
  const steps = journey.steps,
    i = steps.indexOf(ride!),
    before = i > 0 ? steps[i - 1] : null,
    after = i >= 0 && i + 1 < steps.length ? steps[i + 1] : null;
  for (const [e, stop, adj, side] of [
    [train.board, ride!.s.from, before, 'from'],
    [train.alight, ride!.s.to, after, 'to'],
  ] as const)
    Object.assign(
      e,
      ((key, w) => ({ key, walk: w?.key === key ? anywhere(w[side]) : null }))(
        s3Key(stop),
        adj && adj.type !== 'ride' ? s3Core(adj, true) : null,
      ),
    );
  if (role === 'board' && before?.type === 'change' && before.prevRide && !inChain)
    train.board.via = s3Ride(before.prevRide, 'alight', true);
  const chain = !inChain && train.mode === 'train' ? trainChain(ride!).map((r) => s3Ride(r, 'board', true)) : null;
  train.chain = chain && chain.length > 1 && chain.every(Boolean) ? (chain as Station3DTrain[]) : null;
  return train;
}
type Source = 'outside' | 'position' | 'platform' | 'spot';
type Selection = { key: string; from: Source; to: Source };
type Core = StationWalkPlan & { boarding: boolean; alighting: boolean };

export function s3Plan(st: JourneyStep, planned = false): StationWalkPlan | null {
  const core = s3Core(st, planned);
  if (!core) return null;
  const { boarding, alighting, ...plan } = core;
  return {
    ...plan,
    board: boarding ? s3Ride(st.nextRide, 'board') : null,
    alight: alighting ? s3Ride(st.prevRide, 'alight') : null,
  };
}
function s3Core(st: JourneyStep, planned = false): Core | null {
  if (st.type !== 'walk' && st.type !== 'change') return null;
  const change = st.type === 'change',
    a = change ? st.prev.to : st.next ? undefined : st.from?.to,
    b = st.next?.from,
    off = a && s3End(a, st.prevRide?.arrAt),
    on = b && s3End(b, st.nextRide?.depAt),
    origin = planned && st.engineWalks?.[0]?.from?.pos,
    here = searchState.tripStart || st.via ? null : planned ? (origin ? ll(origin) : null) : userLngLat,
    start = change ? st.points[0] : here || st.lines[0]?.[0],
    goal = change
      ? st.points[1]
      : (st.via === 'to' ? viasAt(st)[0]?.lngLat || st.toLL : journey.dest?.lngLat) || st.lines.at(-1)?.at(-1);
  const facts = (call: StopCall | undefined, point: Station3DEndpoint | undefined, outside?: LngLat | null) => ({
    key: s3Key(call),
    platform: !!point?.stop,
    position: !!point?.ll,
    edge: call?.quay?.precision === QuayPrecision.EDGE,
    outside: !!outside,
  });
  const choice = rulesNow()?.<Selection | null>('ways', {
    transfer: { from: facts(a, off, start), to: facts(b, on, goal) },
  });
  if (!choice) return null;
  function selected(
    source: Source,
    point: Station3DEndpoint | undefined,
    ll: LngLat | null | undefined,
    label?: string,
  ) {
    if (source === 'outside') return ll ? { ll, ...(label && { label }) } : null;
    return source === 'spot' && point?.stop ? { ...point, spot: true } : point;
  }
  const startLabel = change
    ? stopName(st.prev.to)
    : start && on?.ll && distKm(start, on.ll) > S3_NEAR_KM
      ? 'the way in'
      : here
        ? undefined
        : st.via
          ? viasAt(st)[0]?.title || 'Via'
          : 'the start';
  const from = selected(choice.from, off, start, startLabel),
    to = selected(choice.to, on, goal, change ? stopName(st.next.from) : st.toName);
  if (!from || !to) return null;
  return { key: choice.key, from, to, boarding: choice.to !== 'outside', alighting: choice.from !== 'outside' };
}
export const s3Prefs = (st: JourneyStep | null | undefined) => ({
  ...SETTINGS.journey(),
  date: st?.t0 ? dateValue(st.t0) : undefined,
});
/** The models are fetched at once, but worked through only after `planned` and its line: each holds the page up for some 100 ms. */
export function warmStations(points: LngLat[], date?: string, planned: Promise<unknown> = Promise.resolve()) {
  const index = window.STATION3D_INDEX;
  if (!index || !Station3D || sparesData()) return;
  void startPlatforms().then(() => {
    const keys = new Set<string>(),
      prefs = { ...SETTINGS.journey(), date: date || undefined };
    const idle = (f: () => void) =>
      typeof requestIdleCallback === 'function' ? requestIdleCallback(f, { timeout: 2000 }) : setTimeout(f, 200);
    for (const [uic, key] of Object.entries(index))
      if (!keys.has(key) && PLATFORMS.get(uic)?.edges.some((e) => points.some((p) => distKm(p, e.ll) <= S3_NEAR_KM)))
        keys.add(key);
    for (const key of keys)
      Station3D.loadData(key, true).then(async (m) => {
        if (!m) return;
        await planned.catch(() => {});
        await new Promise((done) => setTimeout(done, 0)); // (the line is drawn as the plan arrives)
        await lineDrawn();
        idle(() => {
          try {
            stationRouter()?.warm(m, prefs);
          } catch {
            /* route time fallback */
          }
        });
      });
  });
}
