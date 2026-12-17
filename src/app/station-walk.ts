// Station 3D walk planning, train metadata extraction, and idle station model prewarming.
import { userLngLat } from './location.ts';
import { stopName, stopUic, type JourneyRideStep, type JourneyStep } from './journey-steps.ts';
import { platformOf } from './live-vehicles.ts';
import { dateValue } from './time-picker.ts';
import { bearingDeg, distKm, pathBearing } from '../geo.ts';
import { journey, searchState } from './state.ts';
import { SETTINGS } from '../settings.ts';
import { Station3D, stationRouter, type Station3DEndpoint } from '../station3d.ts';
import { PLATFORMS, platformsReady } from './platforms.ts';
import type { JourneyPlatformAt } from '../engine-journey.ts';
import type { StationRouteStopRef } from '../station-route.ts';
import type { RideEnd, Station3DTrain } from '../train-formation.ts';
import type { StationWalkPlan } from './routing.ts';
import { Mode, ll, lls, type StopCall } from '../kante-api.ts';

const S3_NEAR_KM = 0.5;
const RIDE_MODE: Partial<Record<Mode, Station3DTrain['mode']>> = { [Mode.RAIL]: 'train', [Mode.TRAM]: 'tram', [Mode.BUS]: 'bus' };

const s3Key = (stop: StopCall | null | undefined) => (Station3D && stop && Station3D.has(stopUic(stop))) || null;
const bearingOf = (a: LngLat | undefined, b: LngLat | undefined): number | null =>
  (a && b && (a[0] !== b[0] || a[1] !== b[1]) ? bearingDeg(a, b) : null);

interface S3EndParts { stop?: StationRouteStopRef; ll?: LngLat; level?: number | null }

function s3End(stop: StopCall, at: JourneyPlatformAt | null | undefined): Station3DEndpoint | null {
  const edge = at?.edge;
  const raw = platformOf(stop);
  const ref = raw !== '–' ? raw : edge?.ref || '';
  const pos = at?.ll || (stop.quay?.pos ? ll(stop.quay.pos) : null);
  const end: S3EndParts = {};
  if (ref) end.stop = { uic: stopUic(stop), ref };
  if (pos) end.ll = pos;
  if (edge?.level != null) end.level = edge.level;
  return end as Station3DEndpoint;
}

function trainChain(ride: JourneyRideStep): JourneyRideStep[] {
  const steps = journey.steps;
  const i = steps.indexOf(ride);
  const isTrain = (st: JourneyStep | undefined): st is JourneyRideStep => !!st && st.type === 'ride' && st.s.legs[0]?.line?.mode === Mode.RAIL;
  if (i < 0) return [ride];
  const out = [ride];
  for (let j = i; steps[j - 1]?.type === 'change' && isTrain(steps[j - 2]); j -= 2) out.unshift(steps[j - 2] as JourneyRideStep);
  for (let j = i; steps[j + 1]?.type === 'change' && isTrain(steps[j + 2]); j += 2) out.push(steps[j + 2] as JourneyRideStep);
  return out;
}

function crowdOfCall(c: StopCall): Station3DTrain['occupancy'] {
  const lv = (n: number | undefined) => (n === 1 || n === 2 || n === 3 ? n : null);
  const first = lv(c.occupancy?.first);
  const second = lv(c.occupancy?.second);
  return first || second ? { first, second } : null;
}

export function trainAtRide(ride: JourneyRideStep, role: 'board' | 'alight'): Station3DTrain | null {
  const legs = ride.s.legs;
  const first = legs[0];
  const last = legs.at(-1)!;
  const mode = first?.line && RIDE_MODE[first.line.mode];
  if (!first || !mode) return null;
  const bc = ride.s.stops[0];
  const ac = ride.s.stops.at(-1);
  if (!bc || !ac) return null;
  const g0 = lls(first.geometry);
  const g1 = lls(last.geometry);
  const end = (c: StopCall, pos: LngLat | null, heading: number | null): RideEnd => ({
    uic: stopUic(c), ref: c.quay?.label || '', sectors: c.quay?.sectors || '', name: stopName(c), key: null, walk: null, ll: pos, heading,
  });
  const p0 = lls(first.path);
  const p1 = last === first ? p0 : lls(last.path);
  const bh = first.straightHops.includes(0) ? null : pathBearing(p0, false);
  const ah = last.straightHops.includes(last.intermediate.length) ? null : pathBearing(p1, true);
  const rail = mode === 'train';
  const board = end(bc, ride.depLL, rail ? bh : bh ?? first.bearing ?? bearingOf(g0[0], g0[1]));
  const alight = end(ac, ride.arrLL, rail ? ah : ah ?? bearingOf(g1.at(-2), g1.at(-1)));
  const leg = role === 'board' ? first : last;
  const call = role === 'board' ? bc : ac;
  return {
    id: [first.tripId, first.serviceDate, board.uic].join('|'), mode, role, board, alight, through: legs.length === 1,
    number: leg.number || '', trip: leg.tripId || undefined, tripDate: leg.serviceDate || undefined,
    operator: leg.line?.operator || '', category: leg.line?.category || '', line: leg.line?.name || '',
    headsign: first.headsign || '', date: first.serviceDate, dep: bc.aimedDep ?? bc.dep ?? null,
    delayS: bc.live && bc.dep != null && bc.aimedDep != null ? bc.dep - bc.aimedDep : null,
    uic: stopUic(call), ref: call.quay?.label || '', sectors: call.quay?.sectors || '',
    toUic: first.to ? stopUic(first.to) : '', toName: first.to ? stopName(first.to) : '',
    occupancy: crowdOfCall(bc),
  };
}

function s3Ride(ride: JourneyRideStep | null | undefined, role: 'board' | 'alight', inChain = false): Station3DTrain | null {
  if (!ride) return null;
  const train = trainAtRide(ride, role);
  if (!train || (train.mode === 'train' && !train.ref)) return null;
  const { board, alight, mode } = train;
  const steps = journey.steps;
  const i = steps.indexOf(ride);
  const before = i > 0 ? steps[i - 1] : null;
  const after = i >= 0 && i + 1 < steps.length ? steps[i + 1] : null;
  const kb = s3Key(ride.s.from);
  const ka = s3Key(ride.s.to);
  const wb = before && before.type !== 'ride' ? s3Core(before, true) : null;
  const wa = after && after.type !== 'ride' ? s3Core(after, true) : null;
  board.key = kb;
  alight.key = ka;
  board.walk = wb?.key === kb ? wb.from : null;
  alight.walk = wa?.key === ka ? wa.to : null;
  if (role === 'board' && before?.type === 'change' && before.prevRide && !inChain) board.via = s3Ride(before.prevRide, 'alight', true);
  const chain = !inChain && mode === 'train' ? trainChain(ride).map((r) => (r === ride ? null : s3Ride(r, 'board', true))) : null;
  if (chain) chain[chain.indexOf(null)] = s3Ride(ride, 'board', true);
  train.chain = chain && chain.length > 1 && chain.every(Boolean) ? (chain as Station3DTrain[]) : null;
  return train;
}

export function s3Plan(st: JourneyStep): StationWalkPlan | null {
  const core = s3Core(st);
  if (!core) return null;
  let board: Station3DTrain | null = null;
  let alight: Station3DTrain | null = null;
  if (st.type === 'walk' && st.next) board = s3Ride(st.nextRide, 'board');
  else if (st.type === 'walk') alight = s3Ride(st.prevRide, 'alight');
  else if (st.type === 'change') {
    if (s3Key(st.next.from) === core.key) board = s3Ride(st.nextRide, 'board');
    if (s3Key(st.prev.to) === core.key) alight = s3Ride(st.prevRide, 'alight');
  }
  return { ...core, board, alight };
}

function s3Core(st: JourneyStep, planned = false): StationWalkPlan | null {
  let key: string | null = null;
  let from: Station3DEndpoint | null = null;
  let to: Station3DEndpoint | null = null;
  if (st.type === 'walk' && st.next) {
    key = s3Key(st.next.from);
    const here = searchState.tripStart || planned ? null : userLngLat;
    const start = here || st.lines[0]?.[0];
    to = s3End(st.next.from, st.nextRide?.depAt);
    const far = start && to?.ll && distKm(start, to.ll) > S3_NEAR_KM;
    from = start ? (far ? { ll: start, label: 'the way in' } : here ? { ll: start } : { ll: start, label: 'the start' }) : null;
  } else if (st.type === 'walk') {
    key = st.from ? s3Key(st.from.to) : null;
    from = key ? s3End(st.from!.to, st.prevRide?.arrAt) : null;
    const end = journey.dest?.lngLat || (st.lines.length ? st.lines.at(-1)![1] : null);
    const far = end && from?.ll && distKm(from.ll, end) > S3_NEAR_KM;
    to = end ? { ll: end, label: far ? `the way to ${st.toName}` : st.toName } : null;
  } else if (st.type === 'change') {
    const ka = s3Key(st.prev.to);
    const kb = s3Key(st.next.from);
    key = kb || ka;
    from = ka === key ? s3End(st.prev.to, st.prevRide?.arrAt) : st.points[0] ? { ll: st.points[0], label: stopName(st.prev.to) } : null;
    to = kb === key ? s3End(st.next.from, st.nextRide?.depAt) : st.points[1] ? { ll: st.points[1], label: stopName(st.next.from) } : null;
  }
  return key && from && to ? { key, from, to } : null;
}

export const s3Prefs = (st: JourneyStep | null | undefined) => ({ ...SETTINGS.journey(), date: st?.t0 ? dateValue(st.t0) : undefined });

export function warmStations(points: LngLat[], date?: string) {
  const index = window.STATION3D_INDEX;
  if (!index || !Station3D) return;
  const net = (navigator as { connection?: { saveData?: boolean; effectiveType?: string } }).connection;
  if (net && (net.saveData || /^(slow-2g|2g|3g)$/.test(net.effectiveType || ''))) return;
  platformsReady.then(() => {
    const keys = new Set<string>();
    for (const [uic, key] of Object.entries(index)) {
      if (keys.has(key)) continue;
      const stop = PLATFORMS.get(uic);
      if (stop && points.some((p) => stop.edges.some((e) => distKm(p, e.ll) <= S3_NEAR_KM))) keys.add(key);
    }
    const prefs = { ...SETTINGS.journey(), date: date || undefined };
    const idle = (f: () => void) => (typeof requestIdleCallback === 'function' ? requestIdleCallback(f, { timeout: 2000 }) : setTimeout(f, 200));
    const warm = (model: StationModel) => { try { stationRouter()?.warm(model, prefs); } catch { /* fallback handled at route time */ } };
    for (const key of keys) {
      Station3D.loadData(key, true).then((model) => { if (model) idle(() => warm(model)); });
    }
  });
}
