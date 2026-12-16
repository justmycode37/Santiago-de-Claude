// ---- The price of a journey, from the fare service: transport.opendata.ch's (POST /v1/fare). It prices a connection
//      of its own timetable, and names operators its own way ("SBB", where the engine says "Schweizerische Bundesbahnen
//      SBB"). So the engine's rides are first found among its connections, by their stops and times; only an exact
//      match is priced. Journeys themselves never come from there. The footer (journey-actions.ts fareRow) and the
//      rows of the list (journey-row-extras.ts) ask here; a module of its own, light, so that closing a journey
//      (routing.ts) can end the rows' requests without the rest of the journey's actions. docs/journeys.md ----
import { isRide, stopUic } from './journey-steps.ts';
import { journey } from './state.ts';
import { FareTrouble, fareRequests, ticketAmount, type TicketQuote } from '../journey-extras.ts';
import type { TicketFare } from '../pricing-history.ts';
import type { Journey } from '../engine-journey.ts';
import type { StopCall } from '../kante-api.ts';

/** A time's parts in Swiss time ("2026", "05", "09", "07", "30"): the fare service's and SBB's ticket page's. */
export function swissTicketTime(departure: string | number) {
  return Object.fromEntries(new Intl.DateTimeFormat('en-GB', {
    timeZone: 'Europe/Zurich', year: 'numeric', month: '2-digit', day: '2-digit', hour: '2-digit', minute: '2-digit', hourCycle: 'h23',
  }).formatToParts(new Date(departure)).map((p) => [p.type, p.value]));
}
interface FareCheckpoint { station: { id?: string | null; name?: string | null }; departure?: string | null; arrival?: string | null }
/** A ride as the fare service reads it: its two ends and its line (`operator` as that timetable names it, "SBB"). */
interface FareSection {
  departure: FareCheckpoint;
  arrival: FareCheckpoint;
  journey: { name?: string | null; category?: string | null; number?: string | null; operator?: string | null } | null;
}
/** A connection of the fare service's timetable, as far as it is read and sent back to be priced. */
interface FareConnection { sections: FareSection[] }

const FARE_API = 'https://transport.opendata.ch/v1/';
// A reply that is not an answer: the service is overloaded or broken (left alone a minute); any other failure (no
// connection, a timeout, a reply that was not the service's) counts as none too (half a minute). journey-extras.ts
const refused = (response: Response) => {
  if (response.status === 429 || response.status >= 500) throw new FareTrouble(60_000);
};
// The fare service's connection with exactly these rides (the same stops, times and categories), or null
async function matchFareConnection(sections: FareSection[], signal?: AbortSignal): Promise<FareConnection | null> {
  const first = sections[0], last = sections[sections.length - 1];
  const parts = swissTicketTime(first.departure.departure!);
  const params = new URLSearchParams({
    from: first.departure.station.id!,
    to: last.arrival.station.id!,
    date: `${parts.year}-${parts.month}-${parts.day}`,
    time: `${parts.hour}:${parts.minute}`,
    limit: '5',
  });
  const response = await fetch(`${FARE_API}connections?${params}`, { signal });
  refused(response);
  if (!response.ok) return null;
  const { connections }: { connections?: FareConnection[] } = await response.json();
  const sameStopTime = (a: FareCheckpoint, b: FareCheckpoint, field: 'departure' | 'arrival') => String(a.station.id) === String(b.station.id)
    && Date.parse(a[field]!) === Date.parse(b[field]!);
  const matches = (connections || []).filter((candidate) => {
    const rides = candidate.sections.filter((section) => section.journey);
    return rides.length === sections.length && rides.every((ride, i) =>
      sameStopTime(ride.departure, sections[i].departure, 'departure')
      && sameStopTime(ride.arrival, sections[i].arrival, 'arrival')
      && (!sections[i].journey!.category || ride.journey!.category === sections[i].journey!.category));
  });
  return matches.length === 1 ? matches[0] : null;
}
const priced = (fares: { full?: unknown; halfFare?: unknown } | undefined): TicketFare | null => (fares && (ticketAmount(fares.full) || ticketAmount(fares.halfFare))
  ? { fare: fares.full as number, halfFare: fares.halfFare as number } : null);

/** The fare service's price of a journey's exact rides: null when it has none for them (it throws when it did not
 *  answer). `signal` ends it (a row's, when its list is gone). */
async function fetchTicket(conn: Journey, signal: AbortSignal): Promise<TicketQuote | null> {
  // Send only the data needed to price the exact rides: every trip ridden (a ride you stay seated on over
  // several trips is one section each), its two ends and its category; no walks, nothing else of the journey.
  const end = (call: StopCall, field: 'departure' | 'arrival', clock: 'dep' | 'arr'): FareCheckpoint => {
    const time = clock === 'dep' ? call.aimedDep ?? call.dep : call.aimedArr ?? call.arr; // (as timetabled)
    return { station: { id: stopUic(call) }, [field]: Number.isFinite(time) ? new Date(time! * 1000).toISOString() : null };
  };
  const sections: FareSection[] = conn.parts.filter(isRide).flatMap((ride) => ride.legs.map((leg) => ({
    departure: end(leg.from!, 'departure', 'dep'),
    arrival: end(leg.to!, 'arrival', 'arr'),
    journey: { category: leg.line?.category || '' },
  })));
  if (!sections.length || !sections.every(({ departure, arrival }) => departure.station.id && arrival.station.id
    && Number.isFinite(Date.parse(departure.departure!)) && Number.isFinite(Date.parse(arrival.arrival!)))) return null;
  const timeout = AbortSignal.timeout?.(10000);
  const both = timeout && AbortSignal.any ? AbortSignal.any([signal, timeout]) : signal;
  const connection = await matchFareConnection(sections, both);
  if (!connection) return null;
  const response = await fetch(`${FARE_API}fare`, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify(connection),
    signal: both,
  });
  refused(response);
  if (!response.ok) return null;
  const data = await response.json();
  const fares = data.currency === 'CHF' ? data.fares : null;
  const second = priced(fares?.['2nd']), first = priced(fares?.['1st']);
  // (a first class without a second is a price too, for who rides in the first)
  return second || first ? { fare: second?.fare, halfFare: second?.halfFare, first } : null;
}

// ---- The price of a journey: asked once, for its row and its footer alike; for the rows of the list, at most two
//      journeys at once and only the rows on screen (journey-row-extras.ts asks as a row comes into view), the old
//      list's requests ended when it goes; nothing asked while the service is in trouble. journey-extras.ts ----
const fares = fareRequests<Journey, TicketQuote>(fetchTicket, { max: 2 });
/** The price of a journey (the request its row may have started): null for none, or no answer. */
export const quoteTicket = (conn: Journey) => fares.ask(conn);
/** What the fare service said of a journey: null for no price, undefined while it has not answered. */
export const quotedFare = (conn: Journey) => fares.answer(conn);
/** The list whose rows ask for prices (null: none on screen, the journey closed): another one ends what the earlier
 *  one's rows asked, except the journey on show, whose footer has the same request. */
export const setRowList = (list: object | null) => fares.setList(list, journey.conn);
/** A row of the list on screen wants its journey's price: asked once per list, when its turn comes and it is still in
 *  sight (`wanted`), then `done`. */
export const wantFare = (conn: Journey, list: object, wanted: () => boolean, done: () => void) => fares.want(conn, list, wanted, done);
