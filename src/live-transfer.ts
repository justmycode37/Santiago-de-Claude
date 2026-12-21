// Exact seconds throughout. The minute-rounded journey header is for display only.
import type { ContinuationRide, Journey as PlanJourney, RideLeg } from './kante-api.ts';
import type { JourneyPart, JourneyRide } from './engine-journey.ts';

export type RemainingRide = Omit<ContinuationRide, '$typeName' | '$unknown'>;
export interface Comparison {
  continuation: RemainingRide[];
  shown?: string;
  dismissed: ReadonlySet<string>;
}
export interface FasterChange {
  key: string;
  gain: number;
  exit: number;
  deadline: number;
  walkBy: number;
  walkM: number;
}

// Keep the selected rides, including those which disappear from the new search.
// Pass walking times in seconds and a via stay once, never the waiting time.
export function remainingRides(parts: JourneyPart[], active: JourneyRide, activeLeg: number, stayAfter: JourneyRide | undefined, stayS: number) {
  const rides: RemainingRide[] = [];
  const start = parts.indexOf(active);
  if (start < 0 || (stayS && (!stayAfter || parts.indexOf(stayAfter) < start))) return [];
  for (const part of parts.slice(start)) {
    // Use the engine's original seconds on both sides, including short final
    // walks omitted from the timeline and walks later redrawn by the map.
    if (part.type === 'walk') {
      rides.at(-1)!.afterS += part.durationS;
      continue;
    }
    for (const leg of part.legs.slice(part === active ? activeLeg : 0)) {
      const a = leg.from, b = leg.to;
      if (!a?.quay || !b?.quay || a.skipped || b.skipped) return [];
      rides.push({ tripId: leg.tripId, serviceDate: leg.serviceDate, fromSeq: a.seq, toSeq: b.seq,
        fromQuay: a.quay.id, toQuay: b.quay.id, afterS: 0, stayOnBoard: !!rides.length && leg.stayOnBoard });
    }
    if (part === stayAfter) rides.at(-1)!.afterS += stayS;
  }
  return rides;
}

const identity = (r: RemainingRide) => [r.tripId, r.serviceDate, r.fromSeq, r.toSeq];
const sequence = (rides: RemainingRide[]) => JSON.stringify(rides.map((r, i) => i ? identity(r) : [r.tripId, r.serviceDate, r.toSeq]));

export function fasterChange(j: PlanJourney, currentArr: number, check: Comparison, now: number, margin: number, maxWalk: number): FasterChange | null {
  const gain = currentArr - j.arr;
  if (gain < 30 || !j.transfers) return null;
  const rides: RemainingRide[] = [];
  let exit: RideLeg | undefined, walkBy = 0, walkM = 0, previous: RideLeg | undefined;
  let walk = 0, slack: number | undefined;
  for (const leg of j.legs) {
    if (leg.kind.case === 'walk') {
      const w = leg.kind.value;
      if (w.durationS > maxWalk || (w.slackS != null && w.slackS < 0)) return null;
      walk += w.durationS;
      if (!exit) walkM += w.distanceM;
      if (w.slackS != null) slack = w.slackS;
      continue;
    }
    if (leg.kind.case !== 'ride') return null;
    const r = leg.kind.value, a = r.from, b = r.to;
    if (!a || !b || a.skipped || b.skipped || r.cancelled || b.arr == null) return null;
    if (previous && !r.stayOnBoard) {
      if (a.dep == null) return null;
      const arr = previous.to!.arr!;
      // The engine's slack accounts for via stays. Also count the actual
      // walk from now during a dwell, even if the arrival was earlier.
      const latest = Math.min(a.dep - walk - margin, slack == null ? Infinity : arr + slack);
      if (latest < Math.max(arr, now)) return null;
      if (!exit) { exit = previous; walkBy = latest; }
    }
    rides.push({ tripId: r.tripId, serviceDate: r.serviceDate, fromSeq: a.seq, toSeq: b.seq,
      fromQuay: a.quay?.id || '', toQuay: b.quay?.id || '', stayOnBoard: r.stayOnBoard, afterS: 0 });
    previous = r;
    walk = 0;
    slack = undefined;
  }
  if (!exit) return null;
  const key = sequence(rides), off = exit.to!;
  const deadline = Math.min(off.dep ?? off.arr!, walkBy);
  if (deadline < now || (key !== check.shown && deadline - now < 30)
    || check.dismissed.has(key) || key === sequence(check.continuation)) return null;
  return { key, gain, exit: off.arr!, deadline, walkBy, walkM };
}

// A request belongs to one journey, ride, position and set of options.
// A refresh and a stop arrival can coincide. A tap always starts a fresh check.
export class TransferCycle {
  private position = '';
  private arrived = false;
  private generation = 0;
  private busyAt: number | null = null;
  begin(position: string, refresh: boolean, at = 0, atStop = false, tap = false) {
    // Crossing the platform radius repeatedly with noisy GPS is one arrival.
    if (position !== this.position) this.arrived = false;
    else if (!tap && (!atStop || this.arrived) && (!refresh || this.busyAt === at)) return null;
    this.position = position;
    this.arrived ||= atStop;
    const generation = ++this.generation;
    this.busyAt = position ? at : null;
    if (!position) return null;
    return () => {
      if (generation !== this.generation) return false;
      this.busyAt = null;
      return true;
    };
  }
  clear() { this.begin('', false); }
}
