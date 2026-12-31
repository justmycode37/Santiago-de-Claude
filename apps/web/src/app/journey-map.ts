import { mapWords, routeLegs, type JourneyRideStep, type JourneyStep, type MapLeg } from './journey-steps.ts';
import { journey, tracking } from './state.ts';
import { transit } from './transit.ts';
import { s3Plan } from './station-walk.ts';
import { SETTINGS } from '../settings.ts';
export const [journeyEl, jHead, jBody, jFoot, jHandle] = ['journey', 'jHead', 'jBody', 'jFoot', 'jHandle'].map(
  (id) => document.getElementById(id)!,
);
const S = { listening: false, active: false };
export const friendPaths = (): LngLat[][] => (journey.join && !journey.join.asking ? journey.join.paths : []);

export const startPin = (you: LngLat | null) => transit('location', you);
export function refreshRouteHighlight() {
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
  const legs = routeLegs(steps, SETTINGS.prefs().stations3dMap ? storeysOf : undefined);
  S.active = !!legs.length;
  if (!S.listening) {
    S.listening = true;
    SETTINGS.onChange((patch) => 'stations3dMap' in patch && S.active && setRoute(journey.steps));
  }
  sendRoute([
    ...legs,
    ...(legs.length ? friendPaths().map((path): MapLeg => ({ kind: 'friend', step: 0, path })) : []),
  ]);
  refreshRouteHighlight();
  globalThis.dispatchEvent?.(new Event('app:route-drawn'));
}
