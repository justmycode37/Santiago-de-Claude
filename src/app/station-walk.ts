// ---- A walk or change inside a station that has a 3D model (stations3d/): where it starts and ends in the model, and
//      the vehicles at either end. The map draws such a walk along the model's own paths (routing.ts stationWalk), and
//      the 3D station view (the station-3d add-on, src/extensions/station-3d/) opens on the same plan. Core: the 2D
//      walk needs it whether the add-on is installed or not. ----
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
const S3_NEAR_KM = 0.5; // a station model reaches about this far around its platforms
const s3Key = (stop: StopCall | null | undefined) => (Station3D && stop && Station3D.has(stopUic(stop))) || null;
// A ride's boarding / alighting point for the station router: the platform, with its position as a fallback
/** What s3End() fills in: the platform, its position, or both. */
interface S3EndParts { stop?: StationRouteStopRef; ll?: LngLat; level?: number | null }
function s3End(stop: StopCall, at: JourneyPlatformAt | null | undefined): Station3DEndpoint | null {
  const edge = at && at.edge, raw = platformOf(stop);
  const ref = raw !== '–' ? raw : (edge && edge.ref) || '';
  const pos = (at && at.ll) || (stop.quay?.pos ? ll(stop.quay.pos) : null);
  const end: S3EndParts = {};
  if (ref) end.stop = { uic: stopUic(stop), ref };
  if (pos) end.ll = pos;
  if (edge && edge.level != null) end.level = edge.level;
  return end as Station3DEndpoint;
}
// Compass direction from a to b (degrees, 0 = north), or null when they are the same point
const bearingOf = (a: LngLat | undefined, b: LngLat | undefined): number | null =>
  a && b && (a[0] !== b[0] || a[1] !== b[1]) ? bearingDeg(a, b) : null;
const RIDE_MODE: Partial<Record<Mode, Station3DTrain['mode']>> = { [Mode.RAIL]: 'train', [Mode.TRAM]: 'tram', [Mode.BUS]: 'bus' };
// The trains in a row with this ride: the rides before and after it reached by a change (not a walk) from train to
// train, in order. Their coaches are chosen together (coach-plan.ts).
function trainChain(ride: JourneyRideStep): JourneyRideStep[] {
  const steps = journey.steps, i = steps.indexOf(ride);
  const isTrain = (st: JourneyStep | undefined): st is JourneyRideStep => !!st && st.type === 'ride' && !!st.s.legs[0] && st.s.legs[0].line?.mode === Mode.RAIL;
  if (i < 0) return [ride];
  const out = [ride];
  for (let j = i; steps[j - 1] && steps[j - 1].type === 'change' && isTrain(steps[j - 2]); j -= 2) out.unshift(steps[j - 2] as JourneyRideStep);
  for (let j = i; steps[j + 1] && steps[j + 1].type === 'change' && isTrain(steps[j + 2]); j += 2) out.push(steps[j + 2] as JourneyRideStep);
  return out;
}
/** Timetable data used by both the boarding strip and the station view, including at unmodelled stops. */
export function trainAtRide(ride: JourneyRideStep, role: 'board' | 'alight'): Station3DTrain | null {
  const legs = ride.s.legs, first = legs[0], last = legs[legs.length - 1];
  const mode = first && first.line && RIDE_MODE[first.line.mode];
  if (!first || !mode) return null;
  const bc = ride.s.stops[0], ac = ride.s.stops[ride.s.stops.length - 1];
  if (!bc || !ac) return null;
  const g0 = lls(first.geometry), g1 = lls(last.geometry);
  const end = (c: StopCall, ll: LngLat | null, heading: number | null): RideEnd => ({
    uic: stopUic(c), ref: c.quay?.label || '', sectors: c.quay?.sectors || '', name: stopName(c), key: null, walk: null, ll, heading,
  });
  // the way it goes at the platform from its own rails or road; a straight hop is the line to the next stop, which at a
  // terminus can run off backwards: a train then has none (no chevron), a tram or bus (not drawn without one) takes it
  const p0 = lls(first.path), p1 = last === first ? p0 : lls(last.path);
  const bh = first.straightHops.includes(0) ? null : pathBearing(p0, false);
  const ah = last.straightHops.includes(last.intermediate.length) ? null : pathBearing(p1, true);
  const rail = mode === 'train';
  const board = end(bc, ride.depLL, rail ? bh : bh ?? first.bearing ?? bearingOf(g0[0], g0[1]));
  const alight = end(ac, ride.arrLL, rail ? ah : ah ?? bearingOf(g1[g1.length - 2], g1[g1.length - 1]));
  const leg = role === 'board' ? first : last, call = role === 'board' ? bc : ac;
  return {
    id: [first.tripId, first.serviceDate, board.uic].join('|'), mode, role, board, alight, through: legs.length === 1,
    number: leg.number || '', trip: leg.tripId || undefined, tripDate: leg.serviceDate || undefined, operator: leg.line?.operator || '', category: leg.line?.category || '', line: leg.line?.name || '',
    headsign: first.headsign || '', date: first.serviceDate, dep: bc.aimedDep ?? bc.dep ?? null,
    delayS: bc.live && bc.dep != null && bc.aimedDep != null ? bc.dep - bc.aimedDep : null,
    uic: stopUic(call), ref: call.quay?.label || '', sectors: call.quay?.sectors || '',
    // where you get off: the end of its first trip (you stay seated on any after it, in the same coaches)
    toUic: first.to ? stopUic(first.to) : '', toName: first.to ? stopName(first.to) : '',
    occupancy: crowdOfCall(bc),
  };
}
// The engine's forecast from the boarding call on (OccupancyLevel 1–3 are TrainCrowd's own levels; 0: not known)
function crowdOfCall(c: StopCall): Station3DTrain['occupancy'] {
  const o = c.occupancy, lv = (n: number | undefined) => (n === 1 || n === 2 || n === 3 ? n : null);
  const first = lv(o?.first), second = lv(o?.second);
  return first || second ? { first, second } : null;
}
// Add the station walks and connecting rides used to choose a coach in the station view.
function s3Ride(ride: JourneyRideStep | null | undefined, role: 'board' | 'alight', inChain = false): Station3DTrain | null {
  if (!ride) return null;
  const train = trainAtRide(ride, role);
  if (!train || (train.mode === 'train' && !train.ref)) return null;
  const { board, alight, mode } = train;
  const steps = journey.steps, i = steps.indexOf(ride);
  const before = i > 0 ? steps[i - 1] : null, after = i >= 0 && i + 1 < steps.length ? steps[i + 1] : null;
  const kb = s3Key(ride.s.from), ka = s3Key(ride.s.to);
  const wb = before && before.type !== 'ride' ? s3Core(before, true) : null, wa = after && after.type !== 'ride' ? s3Core(after, true) : null;
  board.key = kb;
  alight.key = ka;
  board.walk = wb && wb.key === kb ? wb.from : null;
  alight.walk = wa && wa.key === ka ? wa.to : null;
  // a change from another train: the walk to this one starts at the door of the coach you arrive in
  if (role === 'board' && before && before.type === 'change' && before.prevRide && !inChain) board.via = s3Ride(before.prevRide, 'alight', true);
  // trains in a row: each at its boarding end, without chains of their own
  const chain = !inChain && mode === 'train' ? trainChain(ride).map((r) => (r === ride ? null : s3Ride(r, 'board', true))) : null;
  if (chain) chain[chain.indexOf(null)] = s3Ride(ride, 'board', true);
  train.chain = chain && chain.length > 1 && chain.every(Boolean) ? chain as Station3DTrain[] : null;
  return train;
}
// Where a step's walk starts and ends inside the modelled station (with the vehicles at either end: the one you
// get off, the one you get on), or null when it is not in one
export function s3Plan(st: JourneyStep): StationWalkPlan | null {
  const core = s3Core(st);
  if (!core) return null;
  const { key } = core;
  let board: Station3DTrain | null = null, alight: Station3DTrain | null = null;
  if (st.type === 'walk' && st.next) board = s3Ride(st.nextRide, 'board');
  else if (st.type === 'walk') alight = s3Ride(st.prevRide, 'alight');
  else if (st.type === 'change') {
    if (s3Key(st.next.from) === key) board = s3Ride(st.nextRide, 'board');
    if (s3Key(st.prev.to) === key) alight = s3Ride(st.prevRide, 'alight');
  }
  return { ...core, board, alight };
}
// planned: the walk as planned, from where the trip starts (not from where you are now): the coach for a ride is
// chosen from it, the same whenever it is asked for
function s3Core(st: JourneyStep, planned = false): StationWalkPlan | null {
  let key = null, from = null, to = null;
  if (st.type === 'walk' && st.next) {
    key = s3Key(st.next.from);
    // a trip from somewhere else starts there, not where you are; the walk on from a via place, at that place
    const here = searchState.tripStart || planned || st.via ? null : userLngLat;
    const start = here || (st.lines[0] && st.lines[0][0]);
    to = s3End(st.next.from, st.nextRide && st.nextRide.depAt);
    // from further away the model only shows the last stretch: where the walk comes in, not where you are
    const far = start && to && to.ll && distKm(start, to.ll) > S3_NEAR_KM;
    from = start ? (far ? { ll: start, label: 'the way in' } : here ? { ll: start } : { ll: start, label: st.via ? journey.via?.title || 'Via' : 'the start' }) : null;
  } else if (st.type === 'walk') {
    key = st.from ? s3Key(st.from.to) : null;
    from = key && s3End(st.from!.to, st.prevRide && st.prevRide.arrAt);
    // (to a via place: that place, not the destination; else where the walk ends)
    const last = st.lines[st.lines.length - 1];
    const end = (st.via === 'to' ? journey.via?.lngLat || st.toLL : journey.dest?.lngLat) || (last ? last[last.length - 1] : null);
    const far = end && from && from.ll && distKm(from.ll, end) > S3_NEAR_KM;
    to = end ? { ll: end, label: far ? `the way to ${st.toName}` : st.toName } : null;
  } else if (st.type === 'change') {
    const ka = s3Key(st.prev.to), kb = s3Key(st.next.from);
    key = kb || ka;
    from = ka === key ? s3End(st.prev.to, st.prevRide && st.prevRide.arrAt)
      : st.points[0] ? { ll: st.points[0], label: stopName(st.prev.to) } : null;
    to = kb === key ? s3End(st.next.from, st.nextRide && st.nextRide.depAt)
      : st.points[1] ? { ll: st.points[1], label: stopName(st.next.from) } : null;
  }
  return key && from && to ? { key, from, to } : null;
}
// The journey options for the station router, for the day of that step (closures in the model have dates)
export const s3Prefs = (st: JourneyStep | null | undefined) => ({ ...SETTINGS.journey(), date: st && st.t0 ? dateValue(st.t0) : undefined });

/**
 * While the engine plans a trip: the station models within reach of where it starts and ends (S3_NEAR_KM of one of
 * their stops), loaded with the router and made ready for their first route once the page is idle, so that the walks
 * through them (routing.ts stationWalk) do not do that when the journeys have come.
 */
export function warmStations(points: LngLat[], date?: string) {
  const index = window.STATION3D_INDEX;
  if (!index || !Station3D) return;
  // the data saver on, or a slow connection (as the browser tells): nothing fetched ahead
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
    // at idle; without requestIdleCallback (Safari) a little later, not during the map's move to the trip
    const idle = (f: () => void) => (typeof requestIdleCallback === 'function' ? requestIdleCallback(f, { timeout: 2000 }) : setTimeout(f, 200));
    // a model that cannot be made ready is left as it is: its walk then goes as when its route fails (routing.ts
    // stationWalk), not with an error on the page
    const warm = (model: StationModel) => { try { stationRouter()?.warm(model, prefs); } catch (e) { /* as said */ } };
    for (const key of keys) {
      Station3D.loadData(key, true).then((model) => { if (model) idle(() => warm(model)); });
    }
  });
}
