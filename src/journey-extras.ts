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

// ---- The prices of a list's rows: one request per journey, few at a time, none while the service is in trouble ----

/** The fare service did not answer (overloaded, out of reach, too slow, a reply that was not its own): not "no price".
 *  It is left alone for `quietMs`, and the journey is asked about again later. */
export class FareTrouble extends Error {
  readonly quietMs: number;
  constructor(quietMs = 30_000) { super('fare service unavailable'); this.quietMs = quietMs; }
}

/** What the rows and the journey's footer ask of the fare service, kept apart from the page: `fetchQuote` asks for one
 *  journey (its answer, null for no price, or it throws: FareTrouble or any other error, which count as no answer).
 *  - ask(): the one request of a journey, shared by its row and its footer; the answer is kept, and asking again
 *    returns it. No answer (trouble, or a row's request ended) is not kept: the next ask asks again. While the service
 *    is in trouble nothing new is asked (null, not kept).
 *  - setList(): the list on screen (null: none). Another one ends what the rows of the earlier one asked, except the
 *    journey `keep` (the one whose details open: its footer has the same request).
 *  - want(): a row of the list on screen wants its price: queued once per list, at most `max` at a time; when its
 *    turn comes it is asked only if the list is still the same, the service not in trouble and `wanted()` still says
 *    so (the row in sight). `done()` when the answer is there.
 *  Trouble also drops what was waiting, and those rows may ask again (once the service is left alone no more). */
export function fareRequests<K extends object, A>(fetchQuote: (key: K, signal: AbortSignal) => Promise<A | null>,
  { max = 2, now = Date.now }: { max?: number; now?: () => number } = {}) {
  const pending = new Map<K, Promise<A | null>>();
  const answers = new WeakMap<K, A | null>();
  /** The requests a row started, which another list ends (a footer's is not among them). */
  const ending = new Map<K, AbortController>();
  const queue = limiter(max);
  let quietUntil = 0, list: object | null = null, gen = 0, asked = new WeakSet<K>();
  const quiet = () => now() < quietUntil;
  function trouble(ms: number) {
    quietUntil = Math.max(quietUntil, now() + ms);
    queue.drop();
    asked = new WeakSet(); // (the rows dropped may ask again)
  }
  function ask(key: K, row = false): Promise<A | null> {
    const open = pending.get(key);
    if (open) {
      if (!row) ending.delete(key); // (the footer has it too: no list ends it now)
      return open;
    }
    if (answers.has(key)) return Promise.resolve(answers.get(key)!);
    if (quiet()) return Promise.resolve(null);
    const control = new AbortController();
    const request = fetchQuote(key, control.signal).then((answer) => {
      answers.set(key, answer);
      return answer;
    }, (error) => {
      if (!control.signal.aborted) trouble(error instanceof FareTrouble ? error.quietMs : 30_000);
      return null;
    }).finally(() => {
      if (pending.get(key) === request) pending.delete(key);
      if (ending.get(key) === control) ending.delete(key);
    });
    pending.set(key, request);
    if (row) ending.set(key, control);
    return request;
  }
  function setList(next: object | null, keep?: K | null) {
    if (next === list) return;
    list = next;
    gen++;
    queue.drop();
    asked = new WeakSet();
    for (const [key, control] of [...ending]) {
      if (key === keep) continue;
      ending.delete(key);
      pending.delete(key); // (now, so that a footer opened next asks anew)
      control.abort();
    }
  }
  function want(key: K, of: object, wanted: () => boolean, done: () => void) {
    if (of !== list || answers.has(key) || asked.has(key) || quiet()) return;
    asked.add(key);
    const at = gen, mine = asked;
    const answered = () => { if (at === gen && answers.has(key)) done(); };
    const open = pending.get(key);
    if (open) { void open.then(answered); return; }
    void queue.run(() => {
      if (at !== gen || quiet() || answers.has(key) || !wanted()) {
        mine.delete(key); // (it may ask again when it is back in sight)
        return Promise.resolve(null);
      }
      return ask(key, true);
    }).then(answered);
  }
  return {
    ask, setList, want,
    /** The answer kept for a journey: null for no price, undefined while there is none. */
    answer: (key: K) => answers.get(key),
    /** Asked or waiting (tests). */
    get size() { return queue.size; },
  };
}
