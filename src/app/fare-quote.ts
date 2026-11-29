// ---- The fare of the journey on show. The fare service is transport.opendata.ch's (POST /v1/fare): it prices a
//      connection of its own timetable, and names operators its own way ("SBB", where the engine says
//      "Schweizerische Bundesbahnen SBB"). So the engine's rides are first found among its connections, by their
//      stops and times; only an exact match is priced. Journeys themselves never come from there.
//      The price shows at the end of the journey's action bar, at the traveller's rate (Half Fare or full, Settings ›
//      Tickets and travelcards). The fare optimizer add-on (src/extensions/fares/) puts its own row in its place
//      ('journey.fare'): the trip confirmed into the trip history, saved prices, the fare suggestions. ----
import { isRide, lineLabel, stopName, stopUic } from './journey-steps.ts';
import { h } from './sheet.ts';
import { swissTicketTime } from './journey-actions.ts';
import { journey } from './state.ts';
import { PRICING_HISTORY } from '../pricing-history.ts';
import { SLOTS } from '../extensions/slots.ts';
import type { Journey } from '../engine-journey.ts';
import type { TicketFare } from '../pricing-history.ts';
import type { FareRow, FareTrip } from '../extensions/slots.ts';

export interface FareCheckpoint { station: { id?: string | null; name?: string | null }; departure?: string | null; arrival?: string | null }
/** A ride as the fare service reads it: its two ends and its line (`operator` as that timetable names it, "SBB"). */
export interface FareSection {
  departure: FareCheckpoint;
  arrival: FareCheckpoint;
  journey: { name?: string | null; category?: string | null; number?: string | null; operator?: string | null } | null;
}
/** A connection of the fare service's timetable, as far as it is read and sent back to be priced. */
export interface FareConnection { sections: FareSection[] }

const FARE_API = 'https://transport.opendata.ch/v1/';
const ticketQuotes = new WeakMap<Journey, Promise<TicketFare | null>>();
export const ticketAmount = (amount: unknown): amount is number => typeof amount === 'number' && Number.isFinite(amount) && amount >= 0;
export const ticketMoney = (amount: number) => `CHF ${Number.isInteger(amount) ? amount : amount.toFixed(2)}`;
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

function quoteTicket(conn: Journey) {
  if (!ticketQuotes.has(conn)) {
    // Send only the data needed to price the exact rides: every trip ridden (a ride you stay seated on over
    // several trips is one section each), its two ends and its category; no walks, nothing else of the journey.
    const end = (call: KanteStopCall, field: 'departure' | 'arrival', clock: 'dep' | 'arr'): FareCheckpoint => {
      const time = call[clock];
      return { station: { id: stopUic(call) }, [field]: Number.isFinite(time) ? new Date(time! * 1000).toISOString() : null };
    };
    const sections: FareSection[] = conn.parts.filter(isRide).flatMap((ride) => ride.legs.map((leg) => ({
      departure: end(leg.from, 'departure', 'dep'),
      arrival: end(leg.to, 'arrival', 'arr'),
      journey: { category: leg.line.category },
    })));
    const request = (async () => {
      if (!sections.length || !sections.every(({ departure, arrival }) => departure.station.id && arrival.station.id
        && Number.isFinite(Date.parse(departure.departure!)) && Number.isFinite(Date.parse(arrival.arrival!)))) return null;
      const signal = AbortSignal.timeout?.(10000);
      const connection = await matchFareConnection(sections, signal);
      if (!connection) return null;
      const response = await fetch(`${FARE_API}fare`, {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify(connection),
        signal,
      });
      if (!response.ok) return null;
      const data = await response.json();
      const second = data.currency === 'CHF' && data.fares?.['2nd'];
      if (!second || (!ticketAmount(second.full) && !ticketAmount(second.halfFare))) return null;
      return { fare: second.full, halfFare: second.halfFare };
    })().catch(() => null);
    ticketQuotes.set(conn, request);
  }
  return ticketQuotes.get(conn)!;
}

/** The fare row of the journey's footer: an add-on's ('journey.fare') when one answers, else the fare service's price
 *  of the trip at the traveller's rate (with a ticket link only: the price of what the link sells). null: no row. */
export function fareRow(hasTicket: boolean): FareRow | null {
  const conn = journey.conn;
  const rides = journey.steps.filter((step) => step.type === 'ride').map((step) => step.s);
  if (!conn || !rides.length) return null;
  const iso = (c: KanteStopCall) => (c.dep != null ? new Date(c.dep * 1000).toISOString() : null);
  const trip: FareTrip = {
    from: stopName(rides[0].from),
    to: stopName(rides[rides.length - 1].to),
    departure: iso(rides[0].from),
    rides: rides.map((ride) => [lineLabel(ride.line), stopName(ride.from), stopName(ride.to), iso(ride.from)]),
  };
  const quote = hasTicket ? quoteTicket(conn) : Promise.resolve(null);
  const theirs = SLOTS.render('journey.fare', (row) => row({ trip, hasTicket, quote }))[0];
  if (theirs) return theirs;
  if (!hasTicket) return null;
  const summary = h('span', 'ticket-fare-summary');
  summary.id = 'journeyFareSummary';
  let fare: TicketFare | null = null;
  const show = () => {
    const reduced = PRICING_HISTORY.profile().hasHalfFare === true;
    const amount = fare?.[reduced ? 'halfFare' : 'fare'];
    // no fare known: the ticket button is enough
    summary.replaceChildren(...(ticketAmount(amount) ? [
      h('span', 'ticket-fare-price', ticketMoney(amount)),
      h('span', 'ticket-fare-rate', reduced ? 'Half Fare' : 'Full fare', h('span', 'ticket-fare-class', ' · 2nd class')),
    ] : []));
    summary.title = ticketAmount(amount) ? 'Standard second-class fare' : '';
  };
  show();
  quote.then((result) => { fare = result; if (result && summary.isConnected) show(); });
  return { row: h('div', 'ticket-fare-row aside', summary), refresh: show };
}
