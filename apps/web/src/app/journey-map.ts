import { map } from './map.ts';
import { mapWords, routeLegs, type JourneyRideStep, type JourneyStep, type MapLeg } from './journey-steps.ts';
import { journey, tracking } from './state.ts';
import { isQuiet, openRides, transit } from './transit.ts';
import { s3Plan } from './station-walk.ts';
import { SETTINGS } from '../settings.ts';
export const [journeyEl, jHead, jBody, jFoot, jHandle] = ['journey', 'jHead', 'jBody', 'jFoot', 'jHandle'].map(
  (id) => document.getElementById(id)!,
);
const S = { listening: false, active: false };
/** The journey is looked at as a whole, as the engine has it: houses, trees and what is dug in the ground go too. */
export let transitView = false;
const told = new Set<(on: boolean) => void>();
export const onTransitView = (fn: (on: boolean) => void) => void told.add(fn);
function updateTransitView() {
  const next = isQuiet();
  if (transitView === next) return;
  transitView = next;
  told.forEach((fn) => fn(next));
}
export const friendPaths = (): LngLat[][] => (journey.join && !journey.join.asking ? journey.join.paths : []);

export const startPin = (you: LngLat | null) => transit('location', you);
export function refreshRouteHighlight() {
  const p = tracking.hooks?.journeyProgress?.();
  transit('progress', {
    step: p?.i,
    km: p?.walkedKmIn ?? p?.kmIn ?? 0,
    focus: journey.overview ? undefined : journey.step,
  });
  updateTransitView();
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
  legs = routeLegs(steps, SETTINGS.prefs().stations3dMap ? storeysOf : undefined);
  above = null;
  whole = legs.map((l) => l.path ?? (steps[l.step] as JourneyRideStep).stops);
  S.active = !!legs.length;
  if (!S.listening) {
    S.listening = true;
    SETTINGS.onChange((patch) => 'stations3dMap' in patch && S.active && setRoute(journey.steps));
    // ('whole': also once the engine is there)
    for (const event of ['rests', 'whole'] as const) map.hear(event, updateTransitView);
  }
  sendRoute([
    ...legs,
    ...(legs.length ? friendPaths().map((path): MapLeg => ({ kind: 'friend', step: 0, path })) : []),
  ]);
  refreshRouteHighlight();
  globalThis.dispatchEvent?.(new Event('app:route-drawn'));
}
