// ---- The fare optimizer add-on: trips you confirm are kept on this device (Trip history), and the fare suggestions
//      (pricing-panel.ts) compare what they cost with travelcards and saver tickets. Its row in the
//      journey's footer (tripForm(), below) takes the place of core's price while Trip history is on. ----
// Trips are kept only while it is on and Trip history too (pricing-history.ts keepTripsWhen). Switched off, nothing
// new is kept; what was kept stays, and Settings › Tickets and travelcards can clear it.

import { h, kBtn } from '../../app/sheet.ts';
import { PRICING_HISTORY, keepTripsWhen, type TicketFare } from '../../pricing-history.ts';
import { rowPrice, ticketAmount, ticketMoney, type TicketQuote } from '../../journey-extras.ts';
import { CLASS_KEY } from '../../ticket-class.ts';
import { SETTINGS } from '../../settings.ts';
import type { FareRow, FareRowArgs } from '../slots.ts';
import { load, reloadNote } from '../../lazy.ts';
import { showToast } from '../../toast.ts';
import { navRow, section, switchRow } from '../settings-ui.ts';
import type { ExtensionContext } from '../api.ts';

// ---- The fare optimizer's row in the journey's footer ('journey.fare', in place of core's price, app/journey-actions.ts),
//      while Trip history is on: the price (live, else the one saved for the route) opens a form to confirm the trip
//      into the trip history, with the prices paid, and leads to the fare suggestions. With Trip history off it gives
//      no row, and core's price shows as without the add-on. ----

function tripForm({ trip, hasTicket, quote: askQuote, gaCovered }: FareRowArgs, openSuggestions: (trigger: HTMLElement) => void): FareRow | null {
  const tracking = SETTINGS.prefs().fareTracking;
  if (!tracking) return null;
  let quote: TicketQuote | null = null;
  const fare = h('input'), halfFare = h('input');
  const fullField = h('label', null, 'Full fare (CHF)', fare);
  const reducedField = h('label', null, 'Half Fare (CHF)', halfFare);
  const edited = new Set<HTMLInputElement>();
  const submit = h('button', 'pill-btn ticket-fare-save');
  submit.type = 'submit';
  for (const input of [fare, halfFare]) {
    input.type = 'number';
    input.inputMode = 'decimal';
    input.min = '0';
    input.step = '0.01';
    input.addEventListener('input', () => edited.add(input));
  }
  const summary = h('span', 'ticket-fare-summary');
  summary.id = 'journeyFareSummary';
  const detail = h('p', 'ticket-fare-context');
  // the fare service is asked only while the traveller's GA does not cover the trip (core's row does the same): a covered
  // trip is not sent to it, and one that stops being covered (the GA switched off) is asked at the next showFare()
  let pendingQuote: Promise<TicketQuote | null> | null = null;
  const ask = () => {
    if (!pendingQuote) pendingQuote = askQuote().then((result) => {
      quote = result;
      if (result && summary.isConnected) showFare();
      return result;
    });
    return pendingQuote;
  };
  function showFare() {
    const covered = gaCovered();
    if (!covered) void ask();
    const saved = PRICING_HISTORY.findConfirmed(trip);
    submit.textContent = saved ? 'Save fares' : 'Confirm trip';
    for (const [input, field] of [[fare, 'fare'], [halfFare, 'halfFare']] as const) {
      const value = saved ? saved[field] : quote?.[field];
      if (!edited.has(input)) input.value = ticketAmount(value) ? value.toFixed(2) : '';
    }
    const previous = PRICING_HISTORY.routeFare(trip.from, trip.to);
    const reduced = PRICING_HISTORY.profile().hasHalfFare === true;
    fullField.hidden = fare.disabled = reduced;
    reducedField.hidden = halfFare.disabled = !reduced;
    const field = reduced ? 'halfFare' : 'fare';
    const rate = reduced ? 'Half Fare' : 'Full fare';
    // the price shown is the fare service's in the class the traveller rides in (as the journey's row); the fields
    // above and the trip history keep second-class prices, as the fare suggestions compare them
    const cls = CLASS_KEY.get();
    const livePrice = covered ? null : rowPrice(quote, reduced, cls);
    const live = !!livePrice;
    const amount = livePrice ? livePrice.amount : previous?.[field];
    const priceKnown = !covered && ticketAmount(amount);
    const caption = live ? (cls === 1 ? '1st class' : '2nd class') : 'Saved price';
    // a GA that covers the trip: no price, live or saved (as core's row: "GA")
    summary.replaceChildren(...(covered ? [
      h('span', 'ticket-fare-price', 'GA'),
      h('span', 'sr-only', ', '),
      h('span', 'ticket-fare-rate', 'Covered by your GA'),
    ] : priceKnown ? [
      h('span', 'ticket-fare-price', ticketMoney(amount)),
      h('span', 'sr-only', ', '), // (read "CHF 20.80, Full fare", not "CHF 20.80Full fare")
      h('span', 'ticket-fare-rate', rate, h('span', live ? 'ticket-fare-class' : null, ' · ' + caption)),
    ] : [hasTicket ? 'Check fare on SBB' : 'Trip fares']));
    summary.title = live ? (cls === 1 ? 'Standard first-class fare' : 'Standard second-class fare') : '';
    detail.hidden = live || covered; // the fields already hold the fare, or the GA covers it
    detail.textContent = live || covered ? ''
      : priceKnown ? `Saved on ${previous?.date}. Enter the price for this trip.`
        : 'Enter the price you paid, if known.';
  }
  showFare();

  const form = h('form', 'ticket-fare-form', detail);
  form.id = 'journeyFareForm';
  form.hidden = true;
  const arrow = h('span', 'ticket-fare-chevron');
  arrow.setAttribute('aria-hidden', 'true');
  const toggle = kBtn('ticket-fare-row ticket-fare-toggle', 'Fare options', () => {
    form.hidden = !form.hidden;
    toggle.setAttribute('aria-expanded', String(!form.hidden));
  }, summary, arrow);
  toggle.setAttribute('aria-controls', form.id);
  toggle.setAttribute('aria-describedby', summary.id);
  toggle.setAttribute('aria-expanded', 'false');
  const status = h('p', 'ticket-fare-status');
  status.setAttribute('role', 'status');
  const suggestions = kBtn('ticket-fare-suggestions', null, () => openSuggestions(suggestions), 'Fare suggestions');
  form.append(h('div', 'ticket-fare-fields', fullField, reducedField),
    h('div', 'ticket-fare-actions', submit, suggestions), status);
  form.addEventListener('submit', async (event) => {
    event.preventDefault();
    if (submit.disabled) return;
    submit.disabled = true;
    try {
      // A quick confirmation can precede the price response. Use the quote for
      // unanswered fields, while preserving every amount the rider entered.
      const saved = PRICING_HISTORY.findConfirmed(trip);
      // (not for a trip the GA covers: it is not sent to the fare service)
      const needsQuote = !saved && !quote && !gaCovered() && [fare, halfFare].some((input) => !input.value && !edited.has(input));
      if (needsQuote) status.textContent = 'Checking the fare…';
      const result = needsQuote ? await ask() : quote;
      const amount = (input: HTMLInputElement, field: keyof TicketFare) => input.value || edited.has(input) || saved ? input.valueAsNumber : result?.[field];
      const outcome = PRICING_HISTORY.confirm({ ...trip, fare: amount(fare, 'fare'), halfFare: amount(halfFare, 'halfFare') });
      const messages = {
        saved: 'Trip saved to your trip history',
        duplicate: 'Trip already saved',
        updated: 'Saved fares updated',
        unavailable: 'Could not save this trip on this device',
      };
      status.textContent = messages[outcome];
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
  // The window is a layer of the Back stack (src/layers.ts): Back closes it, as its button does
  const layer = ctx.layer('fares', { close: () => document.querySelector<HTMLDialogElement>('dialog[data-fare-suggestions][open]')?.close() });
  const openSuggestions = async (trigger: HTMLElement) => {
    if (!SETTINGS.prefs().fareTracking) return;
    try {
      const { openSuggestions: open } = await load(import.meta.url, () => import('./pricing-panel.ts'));
      if (ctx.signal.aborted || !SETTINGS.prefs().fareTracking || !trigger.isConnected) return;
      open({ history: PRICING_HISTORY, trigger, onClosed: () => layer.closed() }); // (what it changes: PRICING_HISTORY.onChange)
      layer.open();
    } catch (e) {
      showToast(reloadNote(e, 'to see the fare suggestions') || 'Fare suggestions could not load. Please try again.');
    }
  };

  ctx.contribute('journey.fare', (args) => tripForm(args, openSuggestions));

  // Settings › Tickets and travelcards: Trip history, and the fare suggestions while it is on
  const history = switchRow({
    setting: 'fareTracking', title: 'Trip history', note: 'Save rides you confirm on this device for fare suggestions.',
    icon: { path: 'M3 6h18v4a2 2 0 0 0 0 4v4H3v-4a2 2 0 0 0 0-4zM15 7v2m0 3v1m0 3v1', color: 'var(--navy)' },
  });
  const suggestions = navRow({ title: 'Fare suggestions', onClick: () => openSuggestions(suggestions.row) });
  const rows = document.createElement('div');
  rows.className = 'ext-slot';
  rows.append(history, suggestions.row);
  function renderRows() {
    const count = PRICING_HISTORY.list().length;
    suggestions.row.hidden = !SETTINGS.prefs().fareTracking;
    suggestions.note!.textContent = count ? `${count} saved ${count === 1 ? 'trip' : 'trips'}` : 'See how your saved trips compare';
  }
  ctx.contribute('settings.parts', { where: 'tickets', element: rows, render: renderRows });

  // Developer options: four weeks of dummy commutes (they need Trip history on, or the suggestions ignore them)
  const dummy = switchRow({ id: 'devDummyTrips', title: 'Dummy trips', note: 'Fill trip history with four weeks of Bern ↔ Zürich commutes. Turning it off removes them; your own trips stay.' });
  const dummyInput = dummy.querySelector('input')!;
  const dummyStatus = document.createElement('p');
  dummyStatus.className = 'set-foot';
  dummyStatus.setAttribute('role', 'status');
  dummyStatus.hidden = true;
  dummyInput.addEventListener('change', () => {
    const on = dummyInput.checked; // read first: switching Trip history on draws the switches again
    const switchOn = on && !SETTINGS.prefs().fareTracking;
    if (switchOn) SETTINGS.set({ fareTracking: true });
    const saved = PRICING_HISTORY.setDummy(on);
    dummyStatus.hidden = saved;
    if (!saved) dummyStatus.textContent = 'Could not save the dummy trips.';
    SETTINGS.render();
    if (switchOn) PRICING_HISTORY.keepingChanged(); // trips are kept now: the journey's footer changes row
  });
  const dev = section({ title: 'Test: fare suggestions', rows: [dummy] });
  dev.append(dummyStatus);
  ctx.contribute('settings.parts', { where: 'dev', element: dev, render: () => { dummyInput.checked = PRICING_HISTORY.hasDummy(); } });

  // the trips changed (here or in another tab): the rows follow (and the journey's footer: app/sheet-content.ts)
  ctx.onDispose(PRICING_HISTORY.onChange(renderRows));
  // trips are kept from now on, while Trip history is on: the journey's footer changes row (renderFoot follows the
  // setting itself); switched off, no longer
  keepTripsWhen(() => SETTINGS.prefs().fareTracking);
  ctx.onDispose(() => {
    document.querySelector<HTMLDialogElement>('dialog[data-fare-suggestions][open]')?.close();
    keepTripsWhen(null);
  });
}
