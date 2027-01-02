import type { JourneyVia } from '../shared-journey.ts';
import { viasOf } from '../shared-journey.ts';
import { journeyRules } from '../plan-flow.ts';
import * as Timeline from '../timeline-wire.ts';
import { endOfTrip, laidOf, type JourneyStep } from './journey-steps.ts';
import type { JourneyDest } from './state.ts';

/** The names of a trip's places in order, none that comes right after itself. */
export const placeNames = (places: Pick<JourneyDest, 'title' | 'lngLat' | 'kanteId'>[]) =>
  Timeline.distinct(journeyRules(), { places: places.map(endOfTrip) }).map((i) => places[i].title);

/** Whose row says the via: the start, the destination, or where the ride of step `i` is boarded or left. */
export type ViaHost = 'start' | 'end' | `board ${number}` | `alight ${number}`;
/** Where a via is. Without a `host` it has a row of its own (reached on foot) or the ride goes through it. */
export function viaVisit(steps: readonly JourneyStep[], via: JourneyVia | null | undefined) {
  // (counted from the last one: those behind you are dropped from the front)
  const at = via && laidOf(steps)?.vias.at(-viasOf(via).length);
  if (!at) return null;
  const h = at.host,
    host: ViaHost | null = !h ? null : h.row === 'start' || h.row === 'end' ? h.row : `${h.row} ${h.step}`;
  return { ...at, host };
}
