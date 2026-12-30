import { MAP_BOUNDS, map } from './map.ts';
import { mapWords, routeLegs, type JourneyRideStep, type JourneyStep, type MapLeg } from './journey-steps.ts';
import { journey, tracking } from './state.ts';
import { openRides, transit } from './transit.ts';
import { s3Plan } from './station-walk.ts';
import { SETTINGS } from '../settings.ts';
export const [journeyEl, jHead, jBody, jFoot, jHandle] = ['journey', 'jHead', 'jBody', 'jFoot', 'jHandle'].map(
  (id) => document.getElementById(id)!,
);
const S = { listening: false, active: false };
let hasRides = false;
export let transitView = false;
function updateTransitView() {
  const step = journey.steps[journey.step],
    next = hasRides && map.getZoom() < (journey.overview || step?.type === 'ride' ? 16.5 : 12);
  if (transitView === next) return false;
  transitView = next;
  transit('quiet', next);
  if (map.style?._loaded) map.setGlobalStateProperty('transit', next);
  return true;
}
export const friendPaths = (): LngLat[][] => (journey.join && !journey.join.asking ? journey.join.paths : []);

export const startPin = (you: LngLat | null) => transit('location', you);
export function refreshRouteHighlight() {
  updateTransitView();
  const p = tracking.hooks?.journeyProgress?.();
  transit('progress', {
    step: p?.i,
    km: p?.walkedKmIn ?? p?.kmIn ?? 0,
    focus: journey.overview ? undefined : journey.step,
  });
}
/** The station's own levels; none: the engine takes storeys of one height. */
function storeysOf(st: JourneyStep): [level: number, z: number][] {
  const plan = s3Plan(st);
  return (plan && window.STATION3D?.[plan.key]?.levels?.map((l): [number, number] => [l.id, l.z])) || [];
}
let legs: MapLeg[] = [],
  above: LngLat[][] | null = null,
  whole: LngLat[][] = [];
/** The lines above the ground: houses make way for them. */
export const ROUTE = {
  get paths(): LngLat[][] {
    // (the whole way until the engine is there to say where its tunnels are)
    const rides = above ? null : legs.some((l) => l.kind === 'ride') ? openRides() : [];
    if (rides) above = [...legs.flatMap((l) => (l.kind === 'walk' && l.path ? [l.path] : [])), ...rides];
    return above ?? whole;
  },
};
function sendRoute(now: MapLeg[]) {
  transit('words', mapWords());
  transit('route', now);
}
/** (its lines alone) */
export function previewRoute(steps: JourneyStep[]) {
  sendRoute(
    routeLegs(steps).map((leg) =>
      leg.ride
        ? { ...leg, path: leg.path ?? (steps[leg.step] as JourneyRideStep).stops, ride: { ...leg.ride, stops: [] } }
        : leg,
    ),
  );
}
export function setRoute(steps: JourneyStep[]) {
  hasRides = steps.some((s) => s.type === 'ride');
  updateTransitView();
  legs = routeLegs(steps, SETTINGS.prefs().stations3dMap ? storeysOf : undefined);
  above = null;
  whole = legs.map((l) => l.path ?? (steps[l.step] as JourneyRideStep).stops);
  if (S.active !== !!legs.length)
    map.setMaxBounds(
      (S.active = !!legs.length)
        ? [
            [0, 40],
            [17, 53],
          ]
        : MAP_BOUNDS,
    );
  if (!S.listening) {
    S.listening = true;
    SETTINGS.onChange((patch) => 'stations3dMap' in patch && S.active && setRoute(journey.steps));
    map.on('zoomend', updateTransitView);
  }
  sendRoute([
    ...legs,
    ...(legs.length ? friendPaths().map((path): MapLeg => ({ kind: 'friend', step: 0, path })) : []),
  ]);
  refreshRouteHighlight();
}
