// ---- What a row of the list of journeys says besides its times: how full its busiest ride is expected to be, and
//      what it costs; and the crowding of each ride in the journey's details. The logic is journey-extras.ts; this draws
//      it and asks for the prices of the rows in sight (journey-fares.ts: wantFare). docs/journeys.md ("On every
//      row"). ----
import type { Journey, JourneyRide } from '../engine-journey.ts';
import { h, kBadge, kIcon, kSaid, kSeen } from './sheet.ts';
import { isRide, stopName, stopUic } from './journey-steps.ts';
import { busiestRide, crowdWord, estimate, rideCrowd, rowPrice, ticketMoney, type CrowdLevel, type RowPrice } from '../journey-extras.ts';
import { quotedFare, setRowList, wantFare } from './journey-fares.ts';
import { CLASS_KEY, type TicketClass } from '../ticket-class.ts';
import { PRICING_HISTORY } from '../pricing-history.ts';
import { gaCovers, type RideFacts } from '../ticket-options.ts';
import { modeWord } from '../kante-api.ts';

/** What the rows of one drawing of the list share: the class and the rate they are for. */
export interface RowContext { cls: TicketClass; half: boolean; /** Holds a GA (Settings): the journeys it covers show "GA" for a price. */ ga: boolean }
export const rowContext = (): RowContext => ({ cls: CLASS_KEY.get(), half: PRICING_HISTORY.profile().hasHalfFare === true, ga: PRICING_HISTORY.profile().hasGA === true });
/** What the GA's coverage reads of a ride (ticket-options.ts gaCovers): one entry for each of its legs, every trip of
 *  it (a ride the traveller stays seated in can go on as another trip, of another line, mode or operator, over the
 *  border): the leg's mode, line and operator, and the stations of every stop it calls at, from where it is boarded to
 *  where it is left. */
export const rideFacts = (ride: JourneyRide): RideFacts[] => ride.legs.map((leg) => ({
  mode: modeWord(leg.line?.mode),
  operator: leg.line?.operator,
  line: leg.line?.name,
  stations: [leg.from, ...leg.intermediate, leg.to].map((c) => (c ? stopUic(c) : '')),
}));
/** The traveller's GA covers every ride of the journey: its row says "GA" and asks for no price. */
const gaCovered = (conn: Journey, x: RowContext) => x.ga && gaCovers(conn.parts.filter(isRide).flatMap(rideFacts));

/** "Busy" / "Very busy" with an icon: the words say it, the colour only helps (tang, then rose). Nothing when the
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
  // (a journey the GA covers is not priced: "GA", said in full to a screen reader)
  const ga = gaCovered(conn, x);
  const price = ga ? null : priceOf(conn, x);
  if (!chip && !price && !ga) return null;
  return h('span', 'jrow-xtra', chip, ga ? h('span', 'jrow-price', h('b', null, 'GA'), kSaid(', '), kSaid('Covered by your GA')) : price ? priceNode(price) : null);
}

// ---- Asking for the prices of the rows on screen ----
const conns = new WeakMap<Element, Journey>();
/** The row is this journey's (for observeRows). */
export const watchRow = (row: Element, conn: Journey) => { conns.set(row, conn); };
let seen: IntersectionObserver | null = null;
/** The rows in sight (or nearly) of the list drawn last. */
const inSight = new WeakSet<Element>();
const rowsOf = (root: ParentNode, conn: Journey) => [...root.querySelectorAll('.jrow')].filter((row) => conns.get(row) === conn);
/** A price came in: the line under the row's third is drawn again, only it (the rest of the row, and the focus in the
 *  list, stay as they are; the app's translation sees the new line as any other). */
function priceCame(root: ParentNode, conn: Journey) {
  const x = rowContext();
  for (const row of rowsOf(root, conn)) {
    const old = row.querySelector(':scope > .jrow-xtra'), line = rowExtras(conn, x);
    if (old && line) old.replaceWith(line);
    else if (old) old.remove();
    else if (line) row.querySelector(':scope > .jrow-l3')?.after(line);
  }
}
/** The rows of the list drawn in `root` ask for their prices as they come into sight (the ones there already, at
 *  once). `list`: the list of journeys they are of; null when no list is on screen (the journey's details, a walk, the
 *  journey closed): what the rows asked then ends (journey-fares.ts setRowList). A list drawn again watches its rows
 *  anew; the same list asks nothing twice. */
export function observeRows(root: ParentNode, list: object | null) {
  seen?.disconnect();
  seen = null;
  setRowList(list);
  if (!list || typeof IntersectionObserver === 'undefined') return;
  const rows = [...root.querySelectorAll('.jrow:not(.gone)')];
  if (!rows.length) return;
  const wanted = (conn: Journey) => () => rowsOf(root, conn).some((row) => row.isConnected && inSight.has(row));
  const watcher = new IntersectionObserver((entries) => {
    for (const entry of entries) {
      if (!entry.isIntersecting) { inSight.delete(entry.target); continue; }
      inSight.add(entry.target);
      const conn = conns.get(entry.target);
      if (conn && !gaCovered(conn, rowContext())) wantFare(conn, list, wanted(conn), () => priceCame(root, conn));
    }
  }, { rootMargin: '0px 0px 80px 0px' });
  seen = watcher;
  rows.forEach((row) => watcher.observe(row));
}
