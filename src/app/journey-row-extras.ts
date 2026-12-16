// ---- What a row of the list of journeys says besides its times: how full its busiest ride is expected to be, and
//      what it costs; and the crowding of each ride in the journey's details. The logic is journey-extras.ts; this draws
//      it and asks for the prices of the rows in sight (journey-actions.ts: wantFare). docs/journeys.md ("On every
//      row"). ----
import type { Journey, JourneyRide } from '../engine-journey.ts';
import { h, kBadge, kIcon, kSaid, kSeen } from './sheet.ts';
import { isRide, stopName } from './journey-steps.ts';
import { busiestRide, crowdWord, estimate, rideCrowd, rowPrice, ticketMoney, type CrowdLevel, type RowPrice } from '../journey-extras.ts';
import { quotedFare, wantFare } from './journey-actions.ts';
import { CLASS_KEY, type TicketClass } from '../ticket-class.ts';
import { PRICING_HISTORY } from '../pricing-history.ts';

/** What the rows of one drawing of the list share: the class and the rate they are for, and what to do when a price
 *  has come in. */
export interface RowContext { cls: TicketClass; half: boolean; list: object; refresh: () => void }
export const rowContext = (list: object, refresh: () => void): RowContext => ({
  cls: CLASS_KEY.get(), half: PRICING_HISTORY.profile().hasHalfFare === true, list, refresh,
});

/** "Busy" / "Very busy" with an icon: the words say it, the colour only helps (tang, then red). Nothing when the
 *  forecast is for few people or there is none. `line`: the ride it is of, shown when a journey has more than one. */
export function crowdChip(level: CrowdLevel, cls: TicketClass, line?: JourneyRide['line']): HTMLElement | null {
  const word = crowdWord(level);
  if (!word) return null;
  return h('span', 'crowd ' + (level === 3 ? 'very' : 'busy'), line ? kBadge(line) : null, kIcon('crowd', 15),
    h('span', null, word), kSaid(', '), kSaid('expected'), cls === 1 ? kSaid(' in 1st class') : null);
}
/** The crowding of one ride, in the journey's details (null: nothing to say). */
export const rideCrowdChip = (ride: JourneyRide, cls: TicketClass = CLASS_KEY.get()) => crowdChip(rideCrowd(ride.stops, cls), cls);

/** The price of a journey's row: the fare service's at the traveller's rate and class, else (it did not match, and the
 *  traveller saved a price for this route) an estimate marked ≈. */
export function priceOf(conn: Journey, x: RowContext): RowPrice | null {
  const answer = quotedFare(conn);
  if (answer === undefined) return null; // (not asked yet, or no answer yet)
  const priced = rowPrice(answer, x.half, x.cls);
  if (priced || answer) return priced; // (priced; or the service answered without this rate or class: none made up)
  const rides = conn.parts.filter(isRide);
  return rides.length ? estimate(PRICING_HISTORY.routeFare(stopName(rides[0].from), stopName(rides[rides.length - 1].to)), x.half, x.cls) : null;
}
function priceNode(p: RowPrice) {
  // (what is drawn as "≈ CHF 25.50 · Half Fare" is read as "about CHF 25.50, Half Fare")
  return h('span', 'jrow-price', p.estimate ? [kSeen('≈ '), kSaid('about ')] : null, h('b', null, ticketMoney(p.amount)),
    kSeen(' · '), kSaid(', '), h('span', null, p.half ? 'Half Fare' : 'Full fare'),
    p.cls === 1 ? [kSeen(' · '), kSaid(', '), h('span', null, '1st')] : null);
}

/** The line under a row's third: the crowding of its busiest ride, and its price. null when there is neither. */
export function rowExtras(conn: Journey, x: RowContext): HTMLElement | null {
  const rides = conn.parts.filter(isRide);
  const worst = busiestRide(rides, x.cls);
  const chip = worst.ride >= 0 ? crowdChip(worst.level, x.cls, rides.length > 1 ? rides[worst.ride].line : undefined) : null;
  const price = priceOf(conn, x);
  if (!chip && !price) return null;
  return h('span', 'jrow-xtra', chip, price ? priceNode(price) : null);
}

// ---- Asking for the prices of the rows on screen ----
const conns = new WeakMap<Element, Journey>();
/** The row is this journey's (for observeRows). */
export const watchRow = (row: Element, conn: Journey) => { conns.set(row, conn); };
let seen: IntersectionObserver | null = null;
/** The rows of the list drawn in `root` are asked about as they come into sight, and the ones still left (their first
 *  paint). A list drawn again watches its rows anew. */
export function observeRows(root: ParentNode, x: RowContext | null) {
  seen?.disconnect();
  seen = null;
  if (!x || typeof IntersectionObserver === 'undefined') return;
  const rows = [...root.querySelectorAll('.jrow:not(.gone)')];
  if (!rows.length) return;
  const watcher = new IntersectionObserver((entries) => {
    for (const entry of entries) {
      if (!entry.isIntersecting) continue;
      watcher.unobserve(entry.target);
      const conn = conns.get(entry.target);
      if (conn) wantFare(conn, x.list, x.refresh);
    }
  }, { rootMargin: '0px 0px 80px 0px' });
  seen = watcher;
  rows.forEach((row) => watcher.observe(row));
}
