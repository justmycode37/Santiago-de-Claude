import type { PricingProfile, SavedPricingTrip, TicketFare, PRICING_HISTORY } from '../../pricing-history.ts';
import { money as moneyIn, moneyLocale } from '../../locale.ts';
import { PASS_PRICES, PASS_PRICES_AS_OF, heldPasses, passAdvice } from '../../passes.ts';

const offers = {
  tickets: 'https://www.sbb.ch/en/tickets-offers/tickets.html',
  halfFare: 'https://www.sbb.ch/en/offers/half-fare-travelcard',
  regularDay: 'https://www.sbb.ch/en/offers/day-pass-for-the-half-fare-travelcard',
  saverDay: 'https://www.sbb.ch/en/offers/saver-day-pass',
  friends: 'https://www.sbb.ch/en/offers/friends-day-pass-youth',
  month: 'https://www.sbb.ch/en/offers/ga-1-month',
  ga: 'https://www.sbb.ch/en/offers/ga-travelcard',
  seniorGA: 'https://www.sbb.ch/en/offers/ga-travelcard-senior',
};

const swissDate = new Intl.DateTimeFormat('en-CA', {
  timeZone: 'Europe/Zurich', year: 'numeric', month: '2-digit', day: '2-digit',
});

/** One complete travel day: what its tickets cost, in CHF. */
interface FareDay extends TicketFare {
  /** halfFare has trips in it without a reduced fare of their own, counted at half the full fare. */
  estimatedHalfFare?: boolean;
  groupSize?: number;
  allUnder25?: boolean;
}

/** What `recommendFares` compares: the travel profile and the travel days of a typical month. */
interface FareRequest extends PricingProfile {
  days?: FareDay[];
  /** yyyy-mm-dd: the prices of that day's tariff are used. */
  date?: string;
}

/** One way to pay for the travel, with what it costs for the months compared. */
export interface FareOffer {
  id: 'tickets' | 'buy-half-fare' | 'one-month-ga' | 'annual-ga' | 'monthly-ga';
  label: string;
  /** CHF */
  cost: number;
  detail: string;
  /** The offer's page on sbb.ch. */
  url: string;
}

/** The route travelled on the most days (in either direction), when on more than one. */
interface RepeatedFareRoute {
  from: string;
  to: string;
  dayCount: number;
}

/** How one day's tickets are priced. */
interface DailyFareOptions {
  age: number;
  covered: boolean;
  halfFare: boolean;
  saver: PricingProfile['saver'];
  /** Day Pass for the Half Fare Travelcard, CHF. */
  dayPassPrice: number;
}

function isFare(amount: number | null | undefined): amount is number {
  return Number.isFinite(amount) && amount! >= 0;
}

function routeTicketFare(trip: TicketFare, halfFare: boolean | undefined) {
  if (!halfFare) return trip.fare!;
  return isFare(trip.halfFare) ? trip.halfFare : trip.fare! / 2;
}

function bestDailyFare(day: FareDay, { age, covered, halfFare, saver, dayPassPrice }: DailyFareOptions) {
  const ticketFare = routeTicketFare(day, halfFare);
  const choices = [{ cost: ticketFare, label: 'route tickets', url: offers.tickets }];

  if (covered) {
    if (halfFare && isFare(dayPassPrice)) {
      choices.push({ cost: dayPassPrice, label: 'Half Fare Day Pass', url: offers.regularDay });
    }

    const saverPrice = halfFare ? saver?.half : saver?.full;
    if (isFare(saverPrice) && saverPrice > 0) {
      choices.push({ cost: saverPrice, label: 'Saver Day Pass', url: offers.saverDay });
    }

    if (age < 25 && day.allUnder25 === true && [2, 3, 4].includes(day.groupSize!)) {
      choices.push({
        cost: 80 / day.groupSize!,
        label: 'Friends Day Pass for Youth (CHF 80 per group, shared equally)',
        url: offers.friends,
      });
    }
  }

  return choices.reduce((best, choice) => choice.cost < best.cost ? choice : best);
}

function compareTickets(days: FareDay[], months: number, options: DailyFareOptions, cardCost = 0): FareOffer {
  let total = 0;
  let usingEstimatedHalfFare = false;
  const counts = new Map<string, number>();
  const links = new Set<string>();
  for (const day of days) {
    const best = bestDailyFare(day, options);
    total += best.cost;
    counts.set(best.label, (counts.get(best.label) ?? 0) + 1);
    links.add(best.url);
    if (options.halfFare && best.url === offers.tickets && (!isFare(day.halfFare) || day.estimatedHalfFare)) {
      usingEstimatedHalfFare = true;
    }
  }

  const onlyOffer = counts.size === 1 ? [...counts.keys()][0] : null;
  const ticketLabel = onlyOffer?.startsWith('Friends Day Pass') ? 'Friends Day Pass for Youth'
    : onlyOffer === 'route tickets' ? 'Point-to-point tickets'
    : onlyOffer || 'A mix of tickets and day passes';
  const summary = Array.from(counts, ([label, count]) => `${count * months} × ${label}`).join(', ');
  const cardNote = cardCost ? ` Includes CHF ${cardCost} for the annual Half Fare Travelcard.` : '';
  const saverNote = links.has(offers.saverDay) ? ' Saver Day Pass prices assume the quoted fare is available each time.' : '';
  const estimationNote = usingEstimatedHalfFare ? ' Missing discounted fares are estimated at 50% of the full fare.' : '';
  return {
    id: cardCost ? 'buy-half-fare' : 'tickets',
    label: cardCost ? 'Half Fare Travelcard + tickets' : ticketLabel,
    cost: Math.round((total * months + cardCost) * 100) / 100,
    detail: `${summary}.${cardNote}${saverNote}${estimationNote}`,
    url: cardCost ? offers.halfFare : links.size === 1 ? links.values().next().value! : offers.tickets,
  };
}

/** Compare personal second-class costs in CHF for the supplied number of months.
 *  Each entry represents one complete travel day in a typical month. Quoted
 *  Saver Day Pass prices are used only as estimates for matching travel days. */
function recommendFares({
  days, months = 1, age, hasHalfFare = false, saver, date, covered = false, seniorEligibility,
}: FareRequest = {}) {
  if (!Array.isArray(days) || !Number.isInteger(months) || months < 1 || months > 12) return [];
  const pricedDays = days.filter((day) => day && (isFare(day.fare) || (hasHalfFare && isFare(day.halfFare))));
  if (pricedDays.length === 0) return [];

  const knownAge = Number.isInteger(age) && age! >= 16 && age! <= 130;
  const validAge = knownAge ? age! : Infinity;
  const newTariff = typeof date === 'string' && date >= '2026-12-13';
  const options = { age: validAge, covered, halfFare: hasHalfFare, saver, dayPassPrice: newTariff ? 81 : 78 };
  const results = [compareTickets(pricedDays, months, options)];
  if (!hasHalfFare && knownAge) {
    const price = age! < 25 ? 120 : newTariff ? 195 : 190;
    results.push(compareTickets(pricedDays, months, { ...options, halfFare: true }, price));
  }

  if (covered && knownAge) {
    const monthPrice = age! < 25 ? (newTariff ? 310 : 295) : (newTariff ? 465 : 440);
    results.push({
      id: 'one-month-ga',
      label: '1-month GA Travelcard',
      cost: monthPrice * months,
      detail: `CHF ${monthPrice} per month of travel, purchased separately for each month.`,
      url: offers.month,
    });

    if (age !== 64 || typeof seniorEligibility === 'boolean') {
      const senior = age! >= 65 || (age === 64 && seniorEligibility);
      const gaPrices = newTariff ? {
        youth: [2875, 265], age25: [3535, 315], adult: [4095, 365], senior: [3260, 295],
      } : {
        youth: [2780, 260], age25: [3495, 310], adult: [3995, 355], senior: [3040, 275],
      };
      const [yearPrice, monthlyPrice] = gaPrices[senior ? 'senior' : age! < 25 ? 'youth' : age === 25 ? 'age25' : 'adult'];
      const gaName = senior ? 'GA Travelcard for Seniors' : 'GA Travelcard';
      const gaUrl = senior ? offers.seniorGA : offers.ga;
      results.push({
        id: 'annual-ga',
        label: `${gaName}, annual payment`,
        cost: yearPrice,
        detail: `Full year paid upfront, including the ${months === 1 ? 'one month' : `${months} months`} of travel compared here.`,
        url: gaUrl,
      });

      const billedMonths = Math.max(6, months);
      results.push({
        id: 'monthly-ga',
        label: `${gaName}, monthly payment`,
        cost: monthlyPrice * billedMonths,
        detail: `CHF ${monthlyPrice} per month for ${billedMonths} months. Six-month minimum term. Check SBB’s cancellation deadline.`,
        url: gaUrl,
      });
    }
  }

  return results.sort((a, b) => a.cost - b.cost);
}

/** Compare costs using complete travel days from the last 30 Swiss calendar dates. */
export function recommendFromHistory(trips: SavedPricingTrip[] | null | undefined, profile: PricingProfile = {}, now = new Date()) {
  const { year, month, day } = Object.fromEntries(
    swissDate.formatToParts(now).map(({ type, value }) => [type, value]),
  );
  const today = `${year}-${month}-${day}`;
  const cutoff = new Date(`${today}T00:00:00Z`);
  cutoff.setUTCDate(cutoff.getUTCDate() - 29);
  const recentDates = new Set<string>();
  for (let i = 0; i < 30; i++) {
    recentDates.add(cutoff.toISOString().slice(0, 10));
    cutoff.setUTCDate(cutoff.getUTCDate() + 1);
  }

  const byDate = new Map<string, SavedPricingTrip[]>();
  const routeDays = new Map<string, Set<string>>();
  let repeatedRoute: RepeatedFareRoute | null = null;
  const seen = new Set<string>();
  let tripCount = 0;
  for (const trip of trips ?? []) {
    // (a trip in Germany or Austria, in euros, is not one of these: euroAdvice() below)
    if (!trip || trip.confirmed === false || trip.currency === 'EUR' || !recentDates.has(trip.date) || Date.parse(trip.departure!) > now.getTime()) continue;
    if (typeof trip.id === 'string') {
      if (seen.has(trip.id)) continue;
      seen.add(trip.id);
    }
    tripCount++;
    if (!byDate.has(trip.date)) byDate.set(trip.date, []);
    byDate.get(trip.date)!.push(trip);
    if (typeof trip.from !== 'string' || typeof trip.to !== 'string') continue;
    const stops = [trip.from, trip.to].map(name => name.trim().normalize().toLocaleLowerCase('de-CH')).sort();
    if (!stops[0] || stops[0] === stops[1]) continue;
    const key = JSON.stringify(stops);
    if (!routeDays.has(key)) routeDays.set(key, new Set());
    const dates = routeDays.get(key)!;
    dates.add(trip.date);
    if (dates.size > (repeatedRoute?.dayCount ?? 1)) {
      repeatedRoute = { from: trip.from, to: trip.to, dayCount: dates.size };
    }
  }

  const days: FareDay[] = [];
  for (const routes of byDate.values()) {
    if (!routes.every((trip) => isFare(trip.fare) || (profile.hasHalfFare && isFare(trip.halfFare)))) continue;
    days.push({
      fare: routes.every((trip) => isFare(trip.fare)) ? routes.reduce((sum, trip) => sum + trip.fare!, 0) : null,
      halfFare: routes.reduce((sum, trip) => sum + routeTicketFare(trip, true), 0),
      estimatedHalfFare: routes.some((trip) => !isFare(trip.halfFare)),
      groupSize: profile.groupSize,
      allUnder25: profile.allUnder25,
    });
  }

  const routeSpend = days.reduce((sum, day) => sum + routeTicketFare(day, profile.hasHalfFare), 0);
  return {
    ranked: recommendFares({ ...profile, days, date: today }),
    dayCount: days.length,
    tripCount,
    repeatedRoute,
    missingCount: byDate.size - days.length,
    monthlySpend: Math.round(routeSpend * 100) / 100,
  };
}

/** `openSuggestions(options)` */
export interface FareSuggestionsOptions {
  /** The saved trips and the travel profile: PRICING_HISTORY. */
  history: typeof PRICING_HISTORY;
  /** Gets the focus back when the window closes (default: the element that has it now). */
  trigger?: HTMLElement | null;
  /** Called after the profile or a saved trip was changed. */
  onChange?: () => void;
  /** Called once the window has closed (however: its button, Escape, a tap beside it, Back). */
  onClosed?: () => void;
}
/** The fields of a form of the window, by name. */
type FareFields<K extends string> = HTMLFormControlsCollection & Record<K, HTMLInputElement>;

// francs and euros as the app's language writes them (src/locale.ts); in English "CHF 20.80", as before
const money = { format: (amount: number) => moneyIn(amount, 'CHF', false, moneyLocale()) };
const eur = (amount: number, whole = false) => moneyIn(amount, 'EUR', whole, moneyLocale());
const numeric = (input: HTMLInputElement) => input.value === '' ? null : input.valueAsNumber;

function el<K extends keyof HTMLElementTagNameMap>(tag: K, text?: string, className?: string) {
  const node = document.createElement(tag);
  if (text !== undefined) node.textContent = text;
  if (className) node.className = className;
  return node;
}

function button(text: string, action?: () => void, className?: string) {
  const node = el('button', text, className);
  node.type = action ? 'button' : 'submit';
  if (action) node.addEventListener('click', action);
  return node;
}

function personal<K extends keyof HTMLElementTagNameMap>(tag: K, text?: string, className?: string) {
  const node = el(tag, text, className);
  node.setAttribute('translate', 'no');
  return node;
}

function numberField(label: string, name: string, value: number | null | undefined, min: number, max?: number, step = 1) {
  const field = el('label', label);
  const input = el('input');
  Object.assign(input, { name, type: 'number', min, step, inputMode: step === 1 ? 'numeric' : 'decimal' });
  if (max !== undefined) input.max = max as unknown as string;
  if (Number.isFinite(value)) input.value = value as unknown as string;
  field.append(input);
  return field;
}

function checkbox(text: string, name: string, checked: boolean | undefined) {
  const label = el('label', undefined, 'fare-check');
  const input = el('input');
  Object.assign(input, { name, type: 'checkbox', checked: Boolean(checked) });
  label.append(input, text);
  return label;
}

function disclosure(title: string) {
  const box = el('details');
  box.append(el('summary', title));
  return box;
}

function offerLink(offer: FareOffer) {
  const link = el('a', 'View on SBB');
  Object.assign(link, { href: offer.url, target: '_blank', rel: 'noopener noreferrer' });
  link.setAttribute('aria-label', `View ${offer.label} on SBB`);
  return link;
}

/** Germany and Austria: what the confirmed trips in euros of the last 30 days cost, and the passes that would have
 *  paid off (src/passes.ts passAdvice). No price is known per journey there: this rests on the prices entered, and
 *  says so. null: no such trip. */
function euroAdvice(trips: readonly SavedPricingTrip[], now = new Date()): HTMLElement | null {
  const { year, month, day } = Object.fromEntries(swissDate.formatToParts(now).map(({ type, value }) => [type, value]));
  const today = `${year}-${month}-${day}`;
  const days = new Set<string>();
  const d = new Date(`${today}T00:00:00Z`);
  d.setUTCDate(d.getUTCDate() - 29);
  for (let i = 0; i < 30; i++, d.setUTCDate(d.getUTCDate() + 1)) days.add(d.toISOString().slice(0, 10));
  const euro = trips.filter((t) => t.currency === 'EUR' && t.confirmed !== false && days.has(t.date) && !(Date.parse(t.departure!) > now.getTime()));
  if (!euro.length) return null;
  const priced = euro.filter((t) => isFare(t.fare));
  const spent = priced.reduce((sum, t) => sum + t.fare!, 0);
  const advice = passAdvice(priced, days, heldPasses(), today);
  const card = el('div', undefined, 'fare-card');
  card.append(el('p', 'Germany and Austria', 'fare-eyebrow'));
  const per = (p: 'month' | 'year') => (p === 'month' ? 'a month' : 'a year');
  const [best, ...more] = advice;
  if (best) {
    const p = PASS_PRICES[best.pass];
    card.append(el('h3', p.name), personal('p', `${eur(best.cost)} ${per(best.per)}`, 'fare-price'),
      personal('p', p.kind === 'covers'
        ? `Your tickets like these: about ${eur(best.worth)} ${per(best.per)}.`
        : `It would take about ${eur(best.worth)} ${per(best.per)} off tickets like these.`));
    for (const a of more) {
      card.append(personal('p', `${PASS_PRICES[a.pass].name}: ${eur(a.cost)} ${per(a.per)}, worth about ${eur(a.worth)}.`, 'fare-note'));
    }
  } else {
    card.append(el('h3', priced.length ? 'No pass would have cost less' : 'Add the prices you paid'));
  }
  const basis = `Last 30 days · ${euro.length} ${euro.length === 1 ? 'trip' : 'trips'} · ${eur(spent)} entered.`;
  card.append(personal('p', basis, 'fare-note'),
    el('p', `Estimated from the prices you entered: no price per journey is published for Germany or Austria. Pass prices as of ${PASS_PRICES_AS_OF}.`, 'fare-note'));
  return card;
}

let currentWindow: { dialog: HTMLDialogElement; cleanup: () => void } | undefined;
export function openSuggestions({ history, trigger = document.activeElement as HTMLElement | null, onChange, onClosed }: FareSuggestionsOptions) {
  if (currentWindow?.dialog.open) return currentWindow.dialog;
  currentWindow?.cleanup();

  const dialog = el('dialog', undefined, 'fare-dialog');
  dialog.id = 'fare-suggestions';
  dialog.dataset.fareSuggestions = '';
  dialog.setAttribute('aria-labelledby', 'fare-title');
  const shell = el('div', undefined, 'fare-shell');
  const header = el('header', undefined, 'fare-header');
  const title = el('h2', 'Fare suggestions');
  title.id = 'fare-title';
  const close = button('×', dismiss, 'fare-close');
  close.setAttribute('aria-label', 'Close fare suggestions');
  close.autofocus = true;
  header.append(title, close);

  const body = el('div', undefined, 'fare-body');
  const results = el('section', undefined, 'fare-results');
  const status = el('p', '', 'fare-status');
  status.setAttribute('role', 'status');
  const profileBox = disclosure('Travel profile');
  const fareStatus = el('span', '', 'fare-current-rate');
  profileBox.querySelector('summary')!.append(' ', fareStatus);
  const tripBox = disclosure('Trip history');
  const tripList = el('div', undefined, 'fare-trips');
  tripBox.append(tripList);
  body.append(results, profileBox, tripBox, status);
  shell.append(header, body);
  dialog.append(shell);

  function renderResults() {
    const profile = history.profile();
    fareStatus.textContent = profile.hasHalfFare ? 'Half Fare' : 'Full fare';
    const trips = history.list();
    const { ranked, dayCount, tripCount, missingCount, monthlySpend, repeatedRoute } =
      recommendFromHistory(trips, profile);
    const [best, ...alternatives] = ranked;
    const alternativesOpen = results.querySelector('details')?.open;
    results.replaceChildren();
    const euro = euroAdvice(trips);
    if (euro) results.append(euro);
    function appendCommuterSuggestion() {
      if (!repeatedRoute) return;
      const { from, to, dayCount } = repeatedRoute;
      const note = el('p', undefined, 'fare-note');
      const link = el('a', 'Check monthly or yearly point-to-point and regional travelcard prices on SBB');
      Object.assign(link, { href: 'https://www.sbb.ch/en/offers/point-to-point-modular-regional-travelcards', target: '_blank', rel: 'noopener noreferrer' });
      note.append(personal('span', `${from} ↔ ${to} on ${dayCount} of the last 30 days. `), link);
      results.append(note);
    }
    if (!best) {
      if (euro && !tripCount) return; // (only trips in Germany or Austria: their card says it all)
      const card = el('div', undefined, 'fare-card');
      card.append(el('h3', tripCount ? 'Add fares to compare tickets' : 'No recent trips'),
        el('p', tripCount ? 'Enter ticket prices for your recent trips in Trip history.' :
          trips.length ? 'Suggestions use confirmed rides that departed within the last 30 days.' :
          'Tap the fare below Get ticket on a journey, then choose Confirm trip.'));
      if (tripCount && !profile.hasHalfFare && trips.some((trip) => trip.fare == null && trip.halfFare != null)) {
        card.append(el('p', 'If you already have Half Fare, select it in your travel profile to use saved reduced fares.'));
      }
      if (tripCount) card.append(button('Edit trip fares', () => {
        tripBox.open = true;
        tripBox.querySelector('summary')!.focus();
      }));
      results.append(card);
      appendCommuterSuggestion();
      return;
    }

    const months = profile.months ?? 1;
    const period = months === 1 ? '1 month' : `${months} months`;
    const card = el('div', undefined, 'fare-card');
    card.append(el('p', alternatives.length ? 'Suggested for your second-class trips' : 'Your second-class ticket estimate', 'fare-eyebrow'),
      el('h3', best.label), personal('p', `${money.format(best.cost)} · ${period}`, 'fare-price'),
      personal('p', best.detail), offerLink(best));
    const savings = Math.round((monthlySpend * months - best.cost) * 100) / 100;
    if (savings > 0) card.append(personal('p', `Estimated savings of ${money.format(savings)} over ${period} compared with buying the same route tickets.`, 'fare-note'));
    results.append(card);

    const basis = `Last 30 days · ${dayCount} priced travel ${dayCount === 1 ? 'day' : 'days'}`;
    const spend = Number.isFinite(monthlySpend) ? ` · ${money.format(monthlySpend)} in estimated route tickets.` : '';
    const missing = missingCount ? ` ${missingCount} ${missingCount === 1 ? 'travel day has missing fares' : 'travel days have missing fares'}.` : '';
    const receipt = el('p', basis + spend + missing, 'fare-note');
    receipt.setAttribute('translate', 'no');
    results.append(receipt);
    if (profile.age === undefined || profile.covered === undefined) {
      const hint = el('div', undefined, 'fare-profile-hint');
      hint.append(el('p', 'Add your age and route coverage to compare eligible passes.', 'fare-note'),
        button('Set travel profile', () => {
          profileBox.open = true;
          profileBox.querySelector('summary')!.focus();
        }));
      results.append(hint);
    }

    if (alternatives.length) {
      const other = disclosure('Compare other options');
      other.open = Boolean(alternativesOpen);
      const list = el('ul', undefined, 'fare-alternatives');
      for (const offer of alternatives) {
        const item = el('li');
        const name = el('div', undefined, 'fare-offer');
        name.append(el('strong', offer.label), personal('span', money.format(offer.cost)));
        item.append(name, personal('p', offer.detail, 'fare-note'), offerLink(offer));
        list.append(item);
      }
      other.append(list);
      results.append(other);
    }
    results.append(el('p', 'Estimates repeat your recent travel pattern. Check fares and validity with SBB.', 'fare-note'));
    appendCommuterSuggestion();
  }

  function changed(message: string) {
    renderResults();
    status.textContent = message;
    onChange?.();
  }

  const profile = history.profile();
  const settings = el('form', undefined, 'fare-form');
  const fields = el('div', undefined, 'fare-fields');
  const group = numberField('Group size', 'groupSize', profile.groupSize ?? 1, 1, 4);
  fields.append(numberField('Age (16+)', 'age', profile.age, 16, 130),
    numberField('Months to compare', 'months', profile.months ?? 1, 1, 12), group);
  const youth = checkbox('Everyone is under 25 and travels together on every projected travel day', 'allUnder25', profile.allUnder25);
  const senior = el('label', 'Eligible for the GA Senior rate?');
  const seniorChoice = el('select');
  seniorChoice.name = 'seniorEligibility';
  for (const [value, text] of [['', 'Select eligibility'], ['true', 'Yes'], ['false', 'No']]) {
    const option = el('option', text);
    option.value = value;
    seniorChoice.append(option);
  }
  seniorChoice.value = profile.seniorEligibility === undefined ? '' : String(profile.seniorEligibility);
  senior.append(seniorChoice);
  const coverage = checkbox('All routes are within the GA validity area', 'covered', profile.covered);
  const saver = disclosure('Saver Day Pass quotes');
  const quotes = el('div', undefined, 'fare-form');
  const quoteFields = el('div', undefined, 'fare-fields');
  quoteFields.append(numberField('Full fare (CHF)', 'saverFull', profile.saver?.full, 0.01, undefined, 0.01),
    numberField('Half Fare (CHF)', 'saverHalf', profile.saver?.half, 0.01, undefined, 0.01));
  quotes.append(el('p', 'Optional. Enter quotes only if you expect those fares on the days you travel.', 'fare-note'), quoteFields);
  saver.append(quotes);
  const values = settings.elements as FareFields<'age' | 'months' | 'groupSize' | 'allUnder25' | 'covered' | 'saverFull' | 'saverHalf' | 'hasHalfFare'>;
  function showYouth() {
    const age = numeric(values.age);
    senior.hidden = age !== 64;
    group.hidden = !(age! >= 16 && age! < 25);
    values.groupSize.disabled = group.hidden;
    youth.hidden = group.hidden || !(numeric(values.groupSize)! > 1);
  }
  const halfFare = checkbox('I have a valid Half Fare Travelcard for this period', 'hasHalfFare', profile.hasHalfFare);
  const fareHelp = el('p', 'Select and save to show Half Fare ticket prices. Clear and save to show full fares.', 'fare-note');
  fareHelp.id = 'fare-rate-help';
  halfFare.querySelector('input')!.setAttribute('aria-describedby', fareHelp.id);
  const rateSetting = el('div', undefined, 'fare-rate-setting');
  rateSetting.append(halfFare, fareHelp);
  settings.append(rateSetting, fields, senior, coverage, youth, saver, button('Save profile'));
  function showSaver() {
    saver.hidden = !values.covered.checked;
    values.saverFull.disabled = saver.hidden;
    values.saverHalf.disabled = saver.hidden;
  }
  values.covered.addEventListener('change', showSaver);
  showSaver();
  values.age.addEventListener('input', showYouth);
  values.groupSize.addEventListener('input', showYouth);
  showYouth();
  settings.addEventListener('submit', (event) => {
    event.preventDefault();
    const groupSize = numeric(values.groupSize) ?? 1;
    const saved = history.setProfile({
      age: numeric(values.age),
      months: numeric(values.months) ?? 1,
      groupSize,
      allUnder25: !youth.hidden && values.allUnder25.checked,
      seniorEligibility: senior.hidden || seniorChoice.value === '' ? undefined : seniorChoice.value === 'true',
      saver: { full: numeric(values.saverFull), half: numeric(values.saverHalf) },
      covered: values.covered.checked,
      hasHalfFare: values.hasHalfFare.checked,
    });
    if (saved === false) status.textContent = 'Could not save your travel profile.';
    else changed('Travel profile saved.');
  });
  profileBox.append(settings);

  function renderTrips() {
    const trips = history.list();
    const summary = tripBox.querySelector('summary')!;
    summary.replaceChildren(el('span', 'Trip history'), personal('span', ` · ${trips.length}`));
    tripList.replaceChildren();
    if (!trips.length) {
      tripList.append(el('p', 'Confirmed journeys will appear here.', 'fare-note'));
      return;
    }
    for (const trip of trips) {
      const form = el('form', undefined, 'fare-form fare-trip');
      form.setAttribute('translate', 'no');
      const fares = el('div', undefined, 'fare-fields');
      // a trip in Germany or Austria: the price paid in euros, and no Half Fare (kept hidden, so the form reads the same)
      const inEuros = trip.currency === 'EUR';
      const half = numberField('Half Fare (CHF)', 'halfFare', trip.halfFare, 0, undefined, 0.01);
      half.hidden = inEuros;
      fares.append(numberField(inEuros ? 'Price paid (EUR)' : 'Full fare (CHF)', 'fare', trip.fare, 0, undefined, 0.01), half);
      const actions = el('div', undefined, 'fare-actions');
      const remove = button('Remove', () => {
        if (!history.remove(trip.id)) {
          status.textContent = 'Could not remove this trip.';
          return;
        }
        renderTrips();
        summary.focus();
        changed('Trip removed.');
      });
      remove.setAttribute('aria-label', `Remove ${trip.from} to ${trip.to} on ${trip.date}`);
      actions.append(button('Save fares'), remove);
      form.append(el('strong', `${trip.from} → ${trip.to}`), el('p', trip.date, 'fare-note'), fares, actions);
      form.addEventListener('submit', (event) => {
        event.preventDefault();
        const { fare, halfFare } = form.elements as FareFields<'fare' | 'halfFare'>;
        if (!history.update(trip.id, { fare: numeric(fare), halfFare: numeric(halfFare) })) {
          status.textContent = 'Could not save fares.';
          return;
        }
        changed('Fares saved.');
      });
      tripList.append(form);
    }

    const confirmClear = el('div', undefined, 'fare-actions');
    confirmClear.hidden = true;
    const clear = button('Clear trip history', () => {
      clear.hidden = true;
      confirmClear.hidden = false;
      cancel.focus();
    });
    const cancel = button('Cancel', () => {
      clear.hidden = false;
      confirmClear.hidden = true;
      clear.focus();
    });
    confirmClear.append(el('p', 'Remove all confirmed trips from this device?'), cancel,
      button('Clear all trips', () => {
        if (!history.clear()) {
          status.textContent = 'Could not clear trip history.';
          return;
        }
        renderTrips();
        summary.focus();
        changed('Trip history cleared.');
      }));
    tripList.append(clear, confirmClear);
  }

  let backdropPressed = false;
  dialog.addEventListener('pointerdown', (event) => { backdropPressed = event.target === dialog; });
  dialog.addEventListener('click', (event) => {
    if (backdropPressed && event.target === dialog) dismiss();
    backdropPressed = false;
  });
  function cleanup() {
    if (currentWindow?.dialog !== dialog) return;
    currentWindow = undefined;
    dialog.remove();
    if (onClosed) onClosed();
    if (trigger?.isConnected && trigger.getClientRects().length && !trigger.closest('[inert]')) {
      trigger.focus({ preventScroll: true });
    }
  }

  function dismiss() {
    if (dialog.open) dialog.close();
    cleanup();
  }
  dialog.addEventListener('cancel', (event) => {
    event.preventDefault();
    dismiss();
  });
  dialog.addEventListener('close', cleanup, { once: true });
  currentWindow = { dialog, cleanup };
  renderResults();
  renderTrips();
  document.body.append(dialog);
  dialog.showModal();
  return dialog;
}
