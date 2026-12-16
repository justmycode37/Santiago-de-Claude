// What a row of the list of journeys says besides its times: how full its busiest ride is expected to be, and what it
// costs. Plain functions on the engine's answers, no page: tools/test_journey_extras.mts runs them. The rows
// (app/sheet-content.ts) and the fare (app/journey-actions.ts) are the ones that draw and fetch. docs/journeys.md
// ("On every row").
import type { TicketFare } from './pricing-history.ts';
import type { TicketClass } from './ticket-class.ts';

// ---- Crowding ----------------------------------------------------------------------------------------------------
// The engine's plan carries it: every call of a train ride has `occupancy` (opentransportdata.swiss's forecast, per
// class: 1 low, 2 medium, 3 high, from that stop to the next), so nothing is fetched for a row.

/** 0: not known, then the forecast's levels: 1 few people, 2 some, 3 many. */
export type CrowdLevel = 0 | 1 | 2 | 3;
/** The calls of a ride, as far as the crowding reads them (a StopCall). */
export interface CrowdCall { occupancy?: { first?: number; second?: number } | null; skipped?: boolean }

/** How full the train is expected to be from this call on, in this class (0: no forecast). */
export function callCrowd(call: CrowdCall | null | undefined, cls: TicketClass): CrowdLevel {
  const n = call?.occupancy?.[cls === 1 ? 'first' : 'second'];
  return n === 1 || n === 2 || n === 3 ? n : 0;
}
/** The fullest stretch of a ride: the forecast of every call you ride on from, where you board to the one before you
 *  get off (the last call's forecast is for the stretch after you left). */
export function rideCrowd(stops: readonly CrowdCall[], cls: TicketClass): CrowdLevel {
  let level: CrowdLevel = 0;
  for (const call of stops.slice(0, -1)) level = Math.max(level, callCrowd(call, cls)) as CrowdLevel;
  return level;
}
/** The busiest ride of a journey: its level (0: none has a forecast) and which ride (the first of equals). */
export function busiestRide(rides: readonly { stops: readonly CrowdCall[] }[], cls: TicketClass): { level: CrowdLevel; ride: number } {
  let best = { level: 0 as CrowdLevel, ride: -1 };
  rides.forEach((ride, i) => {
    const level = rideCrowd(ride.stops, cls);
    if (level > best.level) best = { level, ride: i };
  });
  return best;
}
/** The word for a level; nothing for few people and for none known. */
export const crowdWord = (level: CrowdLevel) => (level === 3 ? 'Very busy' : level === 2 ? 'Busy' : null);

// ---- The price ----------------------------------------------------------------------------------------------------

/** What the fare service priced: second class, and the first class's when it said it. */
export interface TicketQuote extends TicketFare { first?: TicketFare | null }

export const ticketAmount = (amount: unknown): amount is number => typeof amount === 'number' && Number.isFinite(amount) && amount >= 0;
/** "CHF 20", "CHF 20.80". */
export const ticketMoney = (amount: number) => `CHF ${Number.isInteger(amount) ? amount : amount.toFixed(2)}`;

export interface RowPrice {
  amount: number;
  /** Half Fare, or full. */
  half: boolean;
  cls: TicketClass;
  /** Not the fare service's price of this journey: a price saved for the same route (estimate()). */
  estimate: boolean;
}
/** The price of a priced journey at the traveller's rate and class, null when it has none (a first class the service
 *  did not price is not made up from the second's). */
export function rowPrice(quote: TicketQuote | null | undefined, halfFare: boolean, cls: TicketClass): RowPrice | null {
  const fare = quote && (cls === 1 ? quote.first : quote);
  const amount = fare?.[halfFare ? 'halfFare' : 'fare'];
  return ticketAmount(amount) ? { amount, half: halfFare, cls, estimate: false } : null;
}
/** What the traveller paid before for the same route (the fare optimizer's trip history: its second-class, saved
 *  prices), as an estimate. Only the second class: nothing is known of the first. The route's fares do not depend on the
 *  time (saver tickets aside, which the saved price may be), so this is "about". */
export function estimate(saved: TicketFare | null | undefined, halfFare: boolean, cls: TicketClass): RowPrice | null {
  const amount = cls === 2 ? saved?.[halfFare ? 'halfFare' : 'fare'] : null;
  return ticketAmount(amount) ? { amount, half: halfFare, cls, estimate: true } : null;
}
/** "CHF 20.80", "≈ CHF 20.80" for an estimate (the class is said beside it, by the row, when it is the first). */
export const priceText = (p: RowPrice) => `${p.estimate ? '≈ ' : ''}${ticketMoney(p.amount)}`;

// ---- Asking for a few at a time ----------------------------------------------------------------------------------

/** Runs the tasks it is given at most `max` at a time, in the order given; `drop()` forgets those not yet started
 *  (their promises settle with undefined). */
export function limiter(max: number) {
  let running = 0;
  let queue: { task: () => Promise<unknown>; done: (v: unknown) => void }[] = [];
  const next = () => {
    while (running < max && queue.length) {
      const { task, done } = queue.shift()!;
      running++;
      task().then(done, () => done(undefined)).finally(() => { running--; next(); });
    }
  };
  return {
    run<T>(task: () => Promise<T>): Promise<T | undefined> {
      return new Promise((done) => { queue.push({ task, done: done as (v: unknown) => void }); next(); });
    },
    drop() { const gone = queue; queue = []; gone.forEach(({ done }) => done(undefined)); },
    /** Running and waiting. */
    get size() { return running + queue.length; },
  };
}
