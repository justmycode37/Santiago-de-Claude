import { h, kBtn } from '../../app/sheet.ts';
import { ticketAmount, ticketMoney } from '../../app/journey-actions.ts';
import {
  PRICING_HISTORY,
  keepTripsWhen,
  type PricingProfile,
  type SavedPricingTrip,
  type TicketFare,
} from '../../pricing-history.ts';
import { SETTINGS } from '../../settings.ts';
import { swissDate } from '../../swiss-time.ts';
import type { FareRow, FareRowArgs } from '../slots.ts';
import { attrs, navRow, section, switchRow, type ExtensionContext } from '../host.ts';
const SBB = 'https://www.sbb.ch/en/',
  OFF = `${SBB}offers/`;
const OFFERS = {
  tickets: `${SBB}tickets-offers/tickets.html`,
  halfFare: `${OFF}half-fare-travelcard`,
  regularDay: `${OFF}day-pass-for-the-half-fare-travelcard`,
  saverDay: `${OFF}saver-day-pass`,
  friends: `${OFF}friends-day-pass-youth`,
  month: `${OFF}ga-1-month`,
  ga: `${OFF}ga-travelcard`,
  seniorGA: `${OFF}ga-travelcard-senior`,
  commuter: `${OFF}point-to-point-modular-regional-travelcards`,
};
const GA_PRICES = {
  old: { youth: [2780, 260], age25: [3495, 310], adult: [3995, 355], senior: [3040, 275] },
  new: { youth: [2875, 265], age25: [3535, 315], adult: [4095, 365], senior: [3260, 295] },
} as const;
const MONEY = new Intl.NumberFormat('en-CH', { style: 'currency', currency: 'CHF' });
const SAVE_MSG = {
  saved: 'Trip saved to your trip history',
  duplicate: 'Trip already saved',
  updated: 'Saved fares updated',
  unavailable: 'Could not save this trip on this device',
};
interface FareDay extends TicketFare {
  estimatedHalfFare?: boolean;
  groupSize?: number;
  allUnder25?: boolean;
}
interface FareRequest extends PricingProfile {
  days?: FareDay[];
  date?: string;
}
export interface FareOffer {
  id: 'tickets' | 'buy-half-fare' | 'one-month-ga' | 'annual-ga' | 'monthly-ga';
  label: string;
  cost: number;
  detail: string;
  url: string;
}
interface DailyFareOptions {
  age: number;
  covered: boolean;
  halfFare: boolean;
  saver: PricingProfile['saver'];
  dayPassPrice: number;
}
export interface FareSuggestionsOptions {
  history: typeof PRICING_HISTORY;
  trigger?: HTMLElement | null;
  onChange?: () => void;
  onClosed?: () => void;
}
type FareFields<K extends string> = HTMLFormControlsCollection & Record<K, HTMLInputElement>;
const isFare = (v: number | null | undefined): v is number => Number.isFinite(v) && v! >= 0;
const routeTicketFare = (t: TicketFare, half: boolean | undefined) =>
  !half ? t.fare! : isFare(t.halfFare) ? t.halfFare : t.fare! / 2;
const numeric = (input: HTMLInputElement) => (input.value === '' ? null : input.valueAsNumber);
const round2 = (n: number) => Math.round(n * 100) / 100,
  plural = (n: number, one: string) => `${n} ${n === 1 ? one : one + 's'}`;
const bestDailyFare = (day: FareDay, { age, covered, halfFare, saver, dayPassPrice }: DailyFareOptions) => {
  const saverPrice = halfFare ? saver?.half : saver?.full;
  return [
    { cost: routeTicketFare(day, halfFare), label: 'route tickets', url: OFFERS.tickets },
    ...(covered && halfFare && isFare(dayPassPrice)
      ? [{ cost: dayPassPrice, label: 'Half Fare Day Pass', url: OFFERS.regularDay }]
      : []),
    ...(covered && isFare(saverPrice) && saverPrice > 0
      ? [{ cost: saverPrice, label: 'Saver Day Pass', url: OFFERS.saverDay }]
      : []),
    ...(covered && age < 25 && day.allUnder25 === true && [2, 3, 4].includes(day.groupSize!)
      ? [
          {
            cost: 80 / day.groupSize!,
            label: 'Friends Day Pass for Youth (CHF 80 per group, shared equally)',
            url: OFFERS.friends,
          },
        ]
      : []),
  ].reduce((best, c) => (c.cost < best.cost ? c : best));
};
function compareTickets(days: FareDay[], months: number, options: DailyFareOptions, cardCost = 0): FareOffer {
  let total = 0,
    estHalf = false;
  const counts = new Map<string, number>(),
    links = new Set<string>();
  for (const day of days) {
    const best = bestDailyFare(day, options);
    total += best.cost;
    counts.set(best.label, (counts.get(best.label) ?? 0) + 1);
    links.add(best.url);
    if (options.halfFare && best.url === OFFERS.tickets && (!isFare(day.halfFare) || day.estimatedHalfFare))
      estHalf = true;
  }
  const only = counts.size === 1 ? [...counts.keys()][0] : null;
  const label = only?.startsWith('Friends Day Pass')
    ? 'Friends Day Pass for Youth'
    : only === 'route tickets'
      ? 'Point-to-point tickets'
      : only || 'A mix of tickets and day passes';
  return {
    id: cardCost ? 'buy-half-fare' : 'tickets',
    label: cardCost ? 'Half Fare Travelcard + tickets' : label,
    cost: round2(total * months + cardCost),
    detail:
      `${Array.from(counts, ([l, c]) => `${c * months} × ${l}`).join(', ')}.` +
      (cardCost ? ` Includes CHF ${cardCost} for the annual Half Fare Travelcard.` : '') +
      (links.has(OFFERS.saverDay) ? ' Saver Day Pass prices assume the quoted fare is available each time.' : '') +
      (estHalf ? ' Missing discounted fares are estimated at 50% of the full fare.' : ''),
    url: cardCost ? OFFERS.halfFare : links.size === 1 ? [...links][0] : OFFERS.tickets,
  };
}
function recommendFares({
  days,
  months = 1,
  age,
  hasHalfFare = false,
  saver,
  date,
  covered = false,
  seniorEligibility,
}: FareRequest = {}): FareOffer[] {
  if (!Array.isArray(days) || !Number.isInteger(months) || months < 1 || months > 12) return [];
  const priced = days.filter((d) => d && (isFare(d.fare) || (hasHalfFare && isFare(d.halfFare))));
  if (!priced.length) return [];
  const knownAge = Number.isInteger(age) && age! >= 16 && age! <= 130,
    newTariff = typeof date === 'string' && date >= '2026-12-13';
  const options: DailyFareOptions = {
    age: knownAge ? age! : Infinity,
    covered,
    halfFare: hasHalfFare,
    saver,
    dayPassPrice: newTariff ? 81 : 78,
  };
  const results = [compareTickets(priced, months, options)];
  if (!hasHalfFare && knownAge)
    results.push(
      compareTickets(priced, months, { ...options, halfFare: true }, age! < 25 ? 120 : newTariff ? 195 : 190),
    );
  if (covered && knownAge) {
    const monthPrice = age! < 25 ? (newTariff ? 310 : 295) : newTariff ? 465 : 440;
    results.push({
      id: 'one-month-ga',
      label: '1-month GA Travelcard',
      cost: monthPrice * months,
      detail: `CHF ${monthPrice} per month of travel, purchased separately for each month.`,
      url: OFFERS.month,
    });
    if (age !== 64 || typeof seniorEligibility === 'boolean') {
      const senior = age! >= 65 || (age === 64 && seniorEligibility);
      const [yearPrice, monthlyPrice] =
        GA_PRICES[newTariff ? 'new' : 'old'][senior ? 'senior' : age! < 25 ? 'youth' : age === 25 ? 'age25' : 'adult'];
      const gaName = senior ? 'GA Travelcard for Seniors' : 'GA Travelcard',
        gaUrl = senior ? OFFERS.seniorGA : OFFERS.ga,
        billed = Math.max(6, months);
      results.push(
        {
          id: 'annual-ga',
          label: `${gaName}, annual payment`,
          cost: yearPrice,
          url: gaUrl,
          detail: `Full year paid upfront, including the ${months === 1 ? 'one month' : plural(months, 'month')} of travel compared here.`,
        },
        {
          id: 'monthly-ga',
          label: `${gaName}, monthly payment`,
          cost: monthlyPrice * billed,
          url: gaUrl,
          detail: `CHF ${monthlyPrice} per month for ${billed} months. Six-month minimum term. Check SBB’s cancellation deadline.`,
        },
      );
    }
  }
  return results.sort((a, b) => a.cost - b.cost);
}
export function recommendFromHistory(
  trips: SavedPricingTrip[] | null | undefined,
  profile: PricingProfile = {},
  now = new Date(),
) {
  const today = swissDate(now.getTime()),
    t0 = Date.parse(`${today}T00:00:00Z`);
  const recentDates = new Set(
    Array.from({ length: 30 }, (_, i) => new Date(t0 - i * 86400e3).toISOString().slice(0, 10)),
  );
  const byDate = new Map<string, SavedPricingTrip[]>(),
    routeDays = new Map<string, Set<string>>(),
    seen = new Set<string>();
  let repeatedRoute: { from: string; to: string; dayCount: number } | null = null,
    tripCount = 0;
  for (const trip of trips ?? []) {
    if (!trip || trip.confirmed === false || !recentDates.has(trip.date) || Date.parse(trip.departure!) > now.getTime())
      continue;
    if (typeof trip.id === 'string' && (seen.has(trip.id) || !seen.add(trip.id))) continue;
    tripCount++;
    (byDate.get(trip.date) ?? byDate.set(trip.date, []).get(trip.date)!).push(trip);
    if (typeof trip.from !== 'string' || typeof trip.to !== 'string') continue;
    const stops = [trip.from, trip.to].map((n) => n.trim().normalize().toLocaleLowerCase('de-CH')).sort();
    if (!stops[0] || stops[0] === stops[1]) continue;
    const key = JSON.stringify(stops),
      dates = routeDays.get(key) ?? routeDays.set(key, new Set()).get(key)!;
    dates.add(trip.date);
    if (dates.size > (repeatedRoute?.dayCount ?? 1))
      repeatedRoute = { from: trip.from, to: trip.to, dayCount: dates.size };
  }
  const days: FareDay[] = [...byDate.values()]
    .filter((rs) => rs.every((t) => isFare(t.fare) || (profile.hasHalfFare && isFare(t.halfFare))))
    .map((routes) => ({
      fare: routes.every((t) => isFare(t.fare)) ? routes.reduce((s, t) => s + t.fare!, 0) : null,
      halfFare: routes.reduce((s, t) => s + routeTicketFare(t, true), 0),
      estimatedHalfFare: routes.some((t) => !isFare(t.halfFare)),
      groupSize: profile.groupSize,
      allUnder25: profile.allUnder25,
    }));
  return {
    ranked: recommendFares({ ...profile, days, date: today }),
    dayCount: days.length,
    tripCount,
    repeatedRoute,
    missingCount: byDate.size - days.length,
    monthlySpend: round2(days.reduce((s, d) => s + routeTicketFare(d, profile.hasHalfFare), 0)),
  };
}
const personal = <K extends keyof HTMLElementTagNameMap>(tag: K, text: string, cls?: string) =>
  attrs(h(tag, cls ?? null, text), { translate: 'no' });
const note = (text: string) => h('p', 'fare-note', text);
const setKids = (el: Element, ...kids: (Node | string | false | null | undefined)[]) =>
  el.replaceChildren(...kids.filter((k): k is Node | string => !!k));
const btn = (text: string, action?: () => void, cls?: string) =>
  action ? kBtn(cls ?? '', null, action, text) : Object.assign(h('button', cls ?? null, text), { type: 'submit' });
const numField = (label: string, name: string, value: number | null | undefined, min: number, max?: number, step = 1) =>
  h(
    'label',
    null,
    label,
    Object.assign(h('input'), {
      name,
      type: 'number',
      min: String(min),
      step: String(step),
      inputMode: step === 1 ? 'numeric' : 'decimal',
      ...(max !== undefined ? { max: String(max) } : {}),
      ...(Number.isFinite(value) ? { value: String(value) } : {}),
    }),
  );
const farePair = (names: [string, string], vals: [number | null | undefined, number | null | undefined], min: number) =>
  h(
    'div',
    'fare-fields',
    numField('Full fare (CHF)', names[0], vals[0], min, undefined, 0.01),
    numField('Half Fare (CHF)', names[1], vals[1], min, undefined, 0.01),
  );
const checkField = (text: string, name: string, checked: boolean | undefined) =>
  h('label', 'fare-check', Object.assign(h('input'), { name, type: 'checkbox', checked: Boolean(checked) }), text);
const extLink = (text: string, href: string, aria?: string) =>
  attrs(
    Object.assign(h('a', null, text), { href, target: '_blank', rel: 'noopener noreferrer' }),
    aria ? { 'aria-label': aria } : {},
  );
const offerLink = (o: FareOffer) => extLink('View on SBB', o.url, `View ${o.label} on SBB`);
let currentWindow: { dialog: HTMLDialogElement; cleanup: () => void } | undefined;
export function openSuggestions({
  history,
  trigger = document.activeElement as HTMLElement | null,
  onChange,
  onClosed,
}: FareSuggestionsOptions) {
  if (currentWindow?.dialog.open) return currentWindow.dialog;
  currentWindow?.cleanup();
  const results = h('section', 'fare-results'),
    status = attrs(h('p', 'fare-status', ''), { role: 'status' });
  const fareStatus = h('span', 'fare-current-rate', ''),
    tripList = h('div', 'fare-trips');
  const profileBox = h('details', null, h('summary', null, 'Travel profile', ' ', fareStatus));
  const tripBox = h('details', null, h('summary', null, 'Trip history'), tripList);
  const dialog = attrs(
    Object.assign(
      h(
        'dialog',
        'fare-dialog',
        h(
          'div',
          'fare-shell',
          h(
            'header',
            'fare-header',
            Object.assign(h('h2', null, 'Fare suggestions'), { id: 'fare-title' }),
            attrs(
              Object.assign(
                btn('×', () => dismiss(), 'fare-close'),
                { autofocus: true },
              ),
              { 'aria-label': 'Close fare suggestions' },
            ),
          ),
          h('div', 'fare-body', results, profileBox, tripBox, status),
        ),
      ),
      { id: 'fare-suggestions' },
    ),
    { 'aria-labelledby': 'fare-title' },
  );
  dialog.dataset.fareSuggestions = '';
  const openDetails = (box: HTMLDetailsElement) => ((box.open = true), box.querySelector('summary')!.focus());
  function renderResults() {
    const profile = history.profile(),
      trips = history.list();
    fareStatus.textContent = profile.hasHalfFare ? 'Half Fare' : 'Full fare';
    const { ranked, dayCount, tripCount, missingCount, monthlySpend, repeatedRoute } = recommendFromHistory(
      trips,
      profile,
    );
    const [best, ...alternatives] = ranked,
      altOpen = results.querySelector('details')?.open;
    const commuterNote = repeatedRoute
      ? h(
          'p',
          'fare-note',
          personal(
            'span',
            `${repeatedRoute.from} ↔ ${repeatedRoute.to} on ${repeatedRoute.dayCount} of the last 30 days. `,
          ),
          extLink('Check monthly or yearly point-to-point and regional travelcard prices on SBB', OFFERS.commuter),
        )
      : null;
    if (!best)
      return setKids(
        results,
        h(
          'div',
          'fare-card',
          h('h3', null, tripCount ? 'Add fares to compare tickets' : 'No recent trips'),
          h(
            'p',
            null,
            tripCount
              ? 'Enter ticket prices for your recent trips in Trip history.'
              : trips.length
                ? 'Suggestions use confirmed rides that departed within the last 30 days.'
                : 'Tap the fare below Get ticket on a journey, then choose Confirm trip.',
          ),
          tripCount && !profile.hasHalfFare && trips.some((t) => t.fare == null && t.halfFare != null)
            ? h(
                'p',
                null,
                'If you already have Half Fare, select it in your travel profile to use saved reduced fares.',
              )
            : null,
          tripCount ? btn('Edit trip fares', () => openDetails(tripBox)) : null,
        ),
        commuterNote,
      );
    const months = profile.months ?? 1,
      period = plural(months, 'month'),
      savings = round2(monthlySpend * months - best.cost);
    const card = h(
      'div',
      'fare-card',
      h(
        'p',
        'fare-eyebrow',
        alternatives.length ? 'Suggested for your second-class trips' : 'Your second-class ticket estimate',
      ),
      h('h3', null, best.label),
      personal('p', `${MONEY.format(best.cost)} · ${period}`, 'fare-price'),
      personal('p', best.detail),
      offerLink(best),
      savings > 0
        ? personal(
            'p',
            `Estimated savings of ${MONEY.format(savings)} over ${period} compared with buying the same route tickets.`,
            'fare-note',
          )
        : null,
    );
    const basis =
      `Last 30 days · ${dayCount} priced travel ${dayCount === 1 ? 'day' : 'days'}` +
      (Number.isFinite(monthlySpend) ? ` · ${MONEY.format(monthlySpend)} in estimated route tickets.` : '') +
      (missingCount
        ? ` ${missingCount} ${missingCount === 1 ? 'travel day has missing fares' : 'travel days have missing fares'}.`
        : '');
    setKids(
      results,
      card,
      personal('p', basis, 'fare-note'),
      (profile.age === undefined || profile.covered === undefined) &&
        h(
          'div',
          'fare-profile-hint',
          note('Add your age and route coverage to compare eligible passes.'),
          btn('Set travel profile', () => openDetails(profileBox)),
        ),
      alternatives.length > 0 &&
        Object.assign(
          h(
            'details',
            null,
            h('summary', null, 'Compare other options'),
            h(
              'ul',
              'fare-alternatives',
              ...alternatives.map((o) =>
                h(
                  'li',
                  null,
                  h('div', 'fare-offer', h('strong', null, o.label), personal('span', MONEY.format(o.cost))),
                  personal('p', o.detail, 'fare-note'),
                  offerLink(o),
                ),
              ),
            ),
          ),
          { open: Boolean(altOpen) },
        ),
      note('Estimates repeat your recent travel pattern. Check fares and validity with SBB.'),
      commuterNote,
    );
  }
  const changed = (msg: string) => (renderResults(), (status.textContent = msg), onChange?.());
  const profile = history.profile(),
    group = numField('Group size', 'groupSize', profile.groupSize ?? 1, 1, 4);
  const youth = checkField(
    'Everyone is under 25 and travels together on every projected travel day',
    'allUnder25',
    profile.allUnder25,
  );
  const seniorChoice = Object.assign(
    h(
      'select',
      null,
      ...[
        ['', 'Select eligibility'],
        ['true', 'Yes'],
        ['false', 'No'],
      ].map(([v, t]) => Object.assign(h('option', null, t), { value: v })),
    ),
    {
      name: 'seniorEligibility',
      value: profile.seniorEligibility === undefined ? '' : String(profile.seniorEligibility),
    },
  );
  const senior = h('label', null, 'Eligible for the GA Senior rate?', seniorChoice);
  const saver = h(
    'details',
    null,
    h('summary', null, 'Saver Day Pass quotes'),
    h(
      'div',
      'fare-form',
      note('Optional. Enter quotes only if you expect those fares on the days you travel.'),
      farePair(['saverFull', 'saverHalf'], [profile.saver?.full, profile.saver?.half], 0.01),
    ),
  );
  const halfFare = checkField(
    'I have a valid Half Fare Travelcard for this period',
    'hasHalfFare',
    profile.hasHalfFare,
  );
  const fareHelp = Object.assign(
    note('Select and save to show Half Fare ticket prices. Clear and save to show full fares.'),
    { id: 'fare-rate-help' },
  );
  halfFare.querySelector('input')!.setAttribute('aria-describedby', fareHelp.id);
  const settings = h(
    'form',
    'fare-form',
    h('div', 'fare-rate-setting', halfFare, fareHelp),
    h(
      'div',
      'fare-fields',
      numField('Age (16+)', 'age', profile.age, 16, 130),
      numField('Months to compare', 'months', profile.months ?? 1, 1, 12),
      group,
    ),
    senior,
    checkField('All routes are within the GA validity area', 'covered', profile.covered),
    youth,
    saver,
    btn('Save profile'),
  );
  const values = settings.elements as FareFields<
    'age' | 'months' | 'groupSize' | 'allUnder25' | 'covered' | 'saverFull' | 'saverHalf' | 'hasHalfFare'
  >;
  const syncForm = () => {
    const age = numeric(values.age),
      under25 = age! >= 16 && age! < 25,
      cov = values.covered.checked;
    [
      senior.hidden,
      group.hidden,
      values.groupSize.disabled,
      youth.hidden,
      saver.hidden,
      values.saverFull.disabled,
      values.saverHalf.disabled,
    ] = [age !== 64, !under25, !under25, !under25 || !(numeric(values.groupSize)! > 1), !cov, !cov, !cov];
  };
  for (const ev of ['input', 'change'] as const) settings.addEventListener(ev, syncForm);
  syncForm();
  settings.addEventListener('submit', (e) => {
    e.preventDefault();
    const ok = history.setProfile({
      age: numeric(values.age),
      months: numeric(values.months) ?? 1,
      groupSize: numeric(values.groupSize) ?? 1,
      allUnder25: !youth.hidden && values.allUnder25.checked,
      seniorEligibility: senior.hidden || seniorChoice.value === '' ? undefined : seniorChoice.value === 'true',
      saver: { full: numeric(values.saverFull), half: numeric(values.saverHalf) },
      covered: values.covered.checked,
      hasHalfFare: values.hasHalfFare.checked,
    });
    if (ok === false) status.textContent = 'Could not save your travel profile.';
    else changed('Travel profile saved.');
  });
  profileBox.append(settings);
  function renderTrips() {
    const trips = history.list(),
      summary = tripBox.querySelector('summary')!;
    summary.replaceChildren(h('span', null, 'Trip history'), personal('span', ` · ${trips.length}`));
    if (!trips.length) return tripList.replaceChildren(note('Confirmed journeys will appear here.'));
    const applyTripOp = (ok: boolean, fail: string, done: string) =>
      !ok ? void (status.textContent = fail) : (renderTrips(), summary.focus(), changed(done));
    const nodes = trips.map((trip) => {
      const form = attrs(
        h(
          'form',
          'fare-form fare-trip',
          h('strong', null, `${trip.from} → ${trip.to}`),
          note(trip.date),
          farePair(['fare', 'halfFare'], [trip.fare, trip.halfFare], 0),
          h(
            'div',
            'fare-actions',
            btn('Save fares'),
            attrs(
              btn('Remove', () => applyTripOp(history.remove(trip.id), 'Could not remove this trip.', 'Trip removed.')),
              { 'aria-label': `Remove ${trip.from} to ${trip.to} on ${trip.date}` },
            ),
          ),
        ),
        { translate: 'no' },
      );
      form.addEventListener('submit', (e) => {
        e.preventDefault();
        const { fare, halfFare } = form.elements as FareFields<'fare' | 'halfFare'>;
        if (!history.update(trip.id, { fare: numeric(fare), halfFare: numeric(halfFare) }))
          return void (status.textContent = 'Could not save fares.');
        changed('Fares saved.');
      });
      return form;
    });
    const confirmClear = Object.assign(h('div', 'fare-actions'), { hidden: true });
    const toggleClear = (show: boolean, focusEl: HTMLElement) => (
      ([clear.hidden, confirmClear.hidden] = [show, !show]), focusEl.focus()
    );
    const clear = btn('Clear trip history', () => toggleClear(true, cancel)),
      cancel = btn('Cancel', () => toggleClear(false, clear));
    confirmClear.append(
      h('p', null, 'Remove all confirmed trips from this device?'),
      cancel,
      btn('Clear all trips', () =>
        applyTripOp(history.clear(), 'Could not clear trip history.', 'Trip history cleared.'),
      ),
    );
    tripList.replaceChildren(...nodes, clear, confirmClear);
  }
  let backdrop = false;
  dialog.addEventListener('pointerdown', (e) => {
    backdrop = e.target === dialog;
  });
  dialog.addEventListener('click', (e) => {
    if (backdrop && e.target === dialog) dismiss();
    backdrop = false;
  });
  function cleanup() {
    if (currentWindow?.dialog !== dialog) return;
    currentWindow = undefined;
    dialog.remove();
    onClosed?.();
    if (trigger?.isConnected && trigger.getClientRects().length && !trigger.closest('[inert]'))
      trigger.focus({ preventScroll: true });
  }
  const dismiss = () => (dialog.open && dialog.close(), cleanup());
  dialog.addEventListener('cancel', (e) => (e.preventDefault(), dismiss()));
  dialog.addEventListener('close', cleanup, { once: true });
  currentWindow = { dialog, cleanup };
  renderResults();
  renderTrips();
  document.body.append(dialog);
  dialog.showModal();
  return dialog;
}
function tripForm(
  { trip, hasTicket, quote: pendingQuote }: FareRowArgs,
  openModal: (trigger: HTMLElement) => void,
): FareRow | null {
  if (!SETTINGS.prefs().fareTracking) return null;
  let quote: TicketFare | null = null;
  const edited = new Set<HTMLInputElement>(),
    mkInput = () =>
      ((i) => (i.addEventListener('input', () => edited.add(i)), i))(
        Object.assign(h('input'), { type: 'number', inputMode: 'decimal', min: '0', step: '0.01' }),
      );
  const fare = mkInput(),
    halfFare = mkInput(),
    fullField = h('label', null, 'Full fare (CHF)', fare),
    reducedField = h('label', null, 'Half Fare (CHF)', halfFare);
  const submit = Object.assign(h('button', 'pill-btn ticket-fare-save'), { type: 'submit' });
  const summary = Object.assign(h('span', 'ticket-fare-summary'), { id: 'journeyFareSummary' }),
    detail = h('p', 'ticket-fare-context');
  function showFare() {
    const saved = PRICING_HISTORY.findConfirmed(trip),
      prev = PRICING_HISTORY.routeFare(trip.from, trip.to),
      reduced = PRICING_HISTORY.profile().hasHalfFare === true;
    submit.textContent = saved ? 'Save fares' : 'Confirm trip';
    for (const [input, field] of [
      [fare, 'fare'],
      [halfFare, 'halfFare'],
    ] as const) {
      const v = saved ? saved[field] : quote?.[field];
      if (!edited.has(input)) input.value = ticketAmount(v) ? v.toFixed(2) : '';
    }
    [fullField.hidden, fare.disabled, reducedField.hidden, halfFare.disabled] = [reduced, reduced, !reduced, !reduced];
    const field = reduced ? 'halfFare' : 'fare',
      live = ticketAmount(quote?.[field]),
      amount = live ? quote?.[field] : prev?.[field],
      known = ticketAmount(amount);
    summary.replaceChildren(
      ...(known
        ? [
            h('span', 'ticket-fare-price', ticketMoney(amount)),
            h('span', 'sr-only', ', '),
            h(
              'span',
              'ticket-fare-rate',
              reduced ? 'Half Fare' : 'Full fare',
              h('span', live ? 'ticket-fare-class' : null, ' · ' + (live ? '2nd class' : 'Saved price')),
            ),
          ]
        : [hasTicket ? 'Check fare on SBB' : 'Trip fares']),
    );
    [summary.title, detail.hidden, detail.textContent] = [
      live ? 'Standard second-class fare' : '',
      live,
      live
        ? ''
        : known
          ? `Saved on ${prev?.date}. Enter the price for this trip.`
          : 'Enter the price you paid, if known.',
    ];
  }
  showFare();
  pendingQuote.then((r) => (quote = r) && summary.isConnected && showFare());
  const status = attrs(h('p', 'ticket-fare-status'), { role: 'status' });
  const suggestions = kBtn('ticket-fare-suggestions', null, () => openModal(suggestions), 'Fare suggestions');
  const form = Object.assign(
    h(
      'form',
      'ticket-fare-form',
      detail,
      h('div', 'ticket-fare-fields', fullField, reducedField),
      h('div', 'ticket-fare-actions', submit, suggestions),
      status,
    ),
    { id: 'journeyFareForm', hidden: true },
  );
  const toggle = attrs(
    kBtn(
      'ticket-fare-row ticket-fare-toggle',
      'Fare options',
      () => toggle.setAttribute('aria-expanded', String(!(form.hidden = !form.hidden))),
      summary,
      attrs(h('span', 'ticket-fare-chevron'), { 'aria-hidden': 'true' }),
    ),
    { 'aria-controls': form.id, 'aria-describedby': summary.id, 'aria-expanded': 'false' },
  );
  form.addEventListener('submit', async (e) => {
    e.preventDefault();
    if (submit.disabled) return;
    submit.disabled = true;
    try {
      const saved = PRICING_HISTORY.findConfirmed(trip),
        needsQuote = !saved && !quote && [fare, halfFare].some((i) => !i.value && !edited.has(i));
      if (needsQuote) status.textContent = 'Checking the fare…';
      const result = needsQuote ? await pendingQuote : quote;
      const amt = (i: HTMLInputElement, f: keyof TicketFare) =>
        i.value || edited.has(i) || saved ? i.valueAsNumber : result?.[f];
      const outcome = PRICING_HISTORY.confirm({
        ...trip,
        fare: amt(fare, 'fare'),
        halfFare: amt(halfFare, 'halfFare'),
      });
      status.textContent = SAVE_MSG[outcome];
      if (outcome !== 'unavailable') {
        edited.clear();
        showFare();
      }
    } finally {
      submit.disabled = false;
    }
  });
  return { row: toggle, form, refresh: showFare };
}
export function activate(ctx: ExtensionContext): void {
  const closeDialog = () => document.querySelector<HTMLDialogElement>('dialog[data-fare-suggestions][open]')?.close();
  const layer = ctx.layer('fares', { close: closeDialog });
  const openModal = (trigger: HTMLElement) =>
    SETTINGS.prefs().fareTracking &&
    trigger.isConnected &&
    (openSuggestions({ history: PRICING_HISTORY, trigger, onClosed: () => layer.closed() }), layer.open());
  ctx.contribute('journey.fare', (args) => tripForm(args, openModal));
  const historyRow = switchRow({
    setting: 'fareTracking',
    title: 'Trip history',
    note: 'Save rides you confirm on this device for fare suggestions.',
    icon: { path: 'M3 6h18v4a2 2 0 0 0 0 4v4H3v-4a2 2 0 0 0 0-4zM15 7v2m0 3v1m0 3v1', color: 'var(--navy)' },
  });
  const suggestions = navRow({ title: 'Fare suggestions', onClick: () => openModal(suggestions.row) });
  const renderRows = () =>
    ((count) =>
      ([suggestions.row.hidden, suggestions.note!.textContent] = [
        !SETTINGS.prefs().fareTracking,
        count ? plural(count, 'saved trip') : 'See how your saved trips compare',
      ]))(PRICING_HISTORY.list().length);
  ctx.contribute('settings.parts', {
    where: 'tickets',
    element: h('div', 'ext-slot', historyRow, suggestions.row),
    render: renderRows,
  });
  const dummy = switchRow({
    id: 'devDummyTrips',
    title: 'Dummy trips',
    note: 'Fill trip history with four weeks of Bern ↔ Zürich commutes. Turning it off removes them; your own trips stay.',
  });
  const dummyInput = dummy.querySelector('input')!,
    dummyStatus = attrs(Object.assign(h('p', 'set-foot'), { hidden: true }), { role: 'status' });
  dummyInput.addEventListener('change', () => {
    const on = dummyInput.checked,
      switchOn = on && !SETTINGS.prefs().fareTracking;
    if (switchOn) SETTINGS.set({ fareTracking: true });
    const saved = PRICING_HISTORY.setDummy(on);
    [dummyStatus.hidden, dummyStatus.textContent] = [saved, saved ? '' : 'Could not save the dummy trips.'];
    SETTINGS.render();
    if (switchOn) PRICING_HISTORY.keepingChanged();
  });
  const dev = section({ title: 'Test: fare suggestions', rows: [dummy] });
  dev.append(dummyStatus);
  ctx.contribute('settings.parts', {
    where: 'dev',
    element: dev,
    render: () => {
      dummyInput.checked = PRICING_HISTORY.hasDummy();
    },
  });
  ctx.onDispose(PRICING_HISTORY.onChange(renderRows));
  keepTripsWhen(() => SETTINGS.prefs().fareTracking);
  ctx.onDispose(() => (closeDialog(), keepTripsWhen(null)));
}
