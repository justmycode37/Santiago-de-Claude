// What the shared rules say of prices (docs/fares.md, engine/rust/crates/fares), worked out on this device. Each says nothing (null) until loadRules() has come.
import { PRICING_HISTORY, type PricingProfile, type SavedPricingTrip, type TicketFare } from './pricing-history.ts';
import { loadRules, rulesNow } from './rules.ts';

type Rate = 'full' | 'half-fare';
/** The price beside a journey's ticket. */
export type ShownFare =
  | { as: 'live'; rate: Rate; amount: number }
  | { as: 'both'; full: number; half: number }
  | { as: 'saved'; rate: Rate; amount: number; date: string }
  | { as: 'ga' };
export type Ticket = 'tickets' | 'day-pass' | 'saver-day-pass' | 'friends-day-pass';
/** A way to pay for the travel, its cost for all the months compared. */
export type FareWay = { cost: number; url: string } & (
  | { kind: 'tickets'; counts: { offer: Ticket; count: number }[]; estimated: boolean }
  | { kind: 'buy-half-fare'; card: number; counts: { offer: Ticket; count: number }[]; estimated: boolean }
  | { kind: 'one-month-ga'; price: number }
  | { kind: 'annual-ga'; senior: boolean; months: number }
  | { kind: 'monthly-ga'; senior: boolean; price: number; months: number }
);
export interface FareAdvice {
  ranked: FareWay[];
  tripCount: number;
  dayCount: number;
  missingCount: number;
  monthlySpend: number;
  savings: number;
  repeatedRoute: { from: string; to: string; dayCount: number; url: string } | null;
}

export const fareAdvice = (trips: SavedPricingTrip[], profile: PricingProfile, now = Date.now()) =>
  rulesNow()?.<FareAdvice>('fares', { advise: { trips, profile, now } }) ?? null;
export function fareShown(quote: TicketFare | null, from: string, to: string): ShownFare | null {
  const { hasHalfFare } = PRICING_HISTORY.profile(),
    card = hasHalfFare === undefined ? null : hasHalfFare ? 'half-fare' : 'none';
  return (
    rulesNow()?.('fares', { shown: { quote: quote ?? {}, last: PRICING_HISTORY.routeFare(from, to), card } }) ?? null
  );
}

export interface FareRide {
  from: string;
  to: string;
  dep: number;
  arr: number;
  category: string;
}
/** Of transport.opendata.ch's answers: the one connection that is exactly these rides, to be sent on as it is; and the fare of it. */
export const connectionIn = async (answer: string, rides: FareRide[]) =>
  (await loadRules())<string | null>('fares', { connection: { answer, rides } });
export const quoteIn = async (answer: string) => (await loadRules())<TicketFare | null>('fares', { quote: { answer } });
