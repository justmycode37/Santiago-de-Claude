import { h, kBtn } from '../../app/sheet.ts';
import { fareWords } from '../../app/fare-words.ts';
import { fareAdvice, fareEntry, fareShown, type FareWay, type Ticket } from '../../fare-rules.ts';
import { PRICING_HISTORY, keepTripsWhen, type TicketFare } from '../../pricing-history.ts';
import { SETTINGS } from '../../settings.ts';
import { loadRules, rulesNow } from '../../rules.ts';
import type { FareRow, FareRowArgs } from '../slots.ts';
import { attrs, navRow, section, switchRow, type ExtensionContext } from '../host.ts';
const MONEY = new Intl.NumberFormat('en-CH', { style: 'currency', currency: 'CHF' });
const SAVE_MSG = {
  saved: 'Trip saved to your trip history',
  duplicate: 'Trip already saved',
  updated: 'Saved fares updated',
  unavailable: 'Could not save this trip on this device',
};
const TICKETS: Record<Ticket, string> = {
  tickets: 'route tickets',
  'day-pass': 'Half Fare Day Pass',
  'saver-day-pass': 'Saver Day Pass',
  'friends-day-pass': 'Friends Day Pass for Youth (CHF 80 per group, shared equally)',
};
const ONLY: Record<Ticket, string> = {
  ...TICKETS,
  tickets: 'Point-to-point tickets',
  'friends-day-pass': 'Friends Day Pass for Youth',
};
/** A way to pay in words. */
export function offerOf(way: FareWay): { label: string; detail: string } {
  const ga = 'senior' in way && way.senior ? 'GA Travelcard for Seniors' : 'GA Travelcard';
  switch (way.kind) {
    case 'one-month-ga':
      return {
        label: '1-month GA Travelcard',
        detail: `CHF ${way.price} per month of travel, purchased separately for each month.`,
      };
    case 'annual-ga':
      return {
        label: `${ga}, annual payment`,
        detail: `Full year paid upfront, including the ${way.months === 1 ? 'one month' : plural(way.months, 'month')} of travel compared here.`,
      };
    case 'monthly-ga':
      return {
        label: `${ga}, monthly payment`,
        detail: `CHF ${way.price} per month for ${way.months} months. Six-month minimum term. Check SBB’s cancellation deadline.`,
      };
  }
  const { counts, estimated } = way,
    buys = way.kind === 'buy-half-fare';
  return {
    label: buys
      ? 'Half Fare Travelcard + tickets'
      : counts.length === 1
        ? ONLY[counts[0].offer]
        : 'A mix of tickets and day passes',
    detail:
      `${counts.map((c) => `${c.count} × ${TICKETS[c.offer]}`).join(', ')}.` +
      (buys ? ` Includes CHF ${way.card} for the annual Half Fare Travelcard.` : '') +
      (counts.some((c) => c.offer === 'saver-day-pass')
        ? ' Saver Day Pass prices assume the quoted fare is available each time.'
        : '') +
      (estimated ? ' Missing discounted fares are estimated at 50% of the full fare.' : ''),
  };
}
export interface FareSuggestionsOptions {
  history: typeof PRICING_HISTORY;
  trigger?: HTMLElement | null;
  onChange?: () => void;
  onClosed?: () => void;
}
type FareFields<K extends string> = HTMLFormControlsCollection & Record<K, HTMLInputElement>;
const numeric = (input: HTMLInputElement) => (input.value === '' ? null : input.valueAsNumber);
const plural = (n: number, one: string) => `${n} ${n === 1 ? one : one + 's'}`;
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
      ...(value != null ? { value: String(value) } : {}),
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
const offerLink = (url: string, label: string) => extLink('View on SBB', url, `View ${label} on SBB`);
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
    const advice = fareAdvice(trips, profile);
    if (!advice) return;
    const { ranked, dayCount, tripCount, missingCount, monthlySpend, savings, repeatedRoute } = advice;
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
          extLink('Check monthly or yearly point-to-point and regional travelcard prices on SBB', repeatedRoute.url),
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
    const period = plural(profile.months ?? 1, 'month'),
      { label, detail } = offerOf(best);
    const card = h(
      'div',
      'fare-card',
      h(
        'p',
        'fare-eyebrow',
        alternatives.length ? 'Suggested for your second-class trips' : 'Your second-class ticket estimate',
      ),
      h('h3', null, label),
      personal('p', `${MONEY.format(best.cost)} · ${period}`, 'fare-price'),
      personal('p', detail),
      offerLink(best.url, label),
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
      ` · ${MONEY.format(monthlySpend)} in estimated route tickets.` +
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
              ...alternatives.map((way) =>
                (({ label, detail }) =>
                  h(
                    'li',
                    null,
                    h('div', 'fare-offer', h('strong', null, label), personal('span', MONEY.format(way.cost))),
                    personal('p', detail, 'fare-note'),
                    offerLink(way.url, label),
                  ))(offerOf(way)),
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
      allUnder25: values.allUnder25.checked,
      seniorEligibility: seniorChoice.value === '' ? undefined : seniorChoice.value === 'true',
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
  if (!rulesNow()) loadRules().then(renderResults, () => setKids(results, note('Could not be looked up right now.')));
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
      suggested = fareEntry(saved, quote, false, {}, false, false),
      reduced = PRICING_HISTORY.card() === 'half-fare';
    submit.textContent = saved ? 'Save fares' : 'Confirm trip';
    for (const [input, field] of [
      [fare, 'fare'],
      [halfFare, 'halfFare'],
    ] as const) {
      if (!edited.has(input)) input.value = suggested?.[field]?.toFixed(2) ?? '';
    }
    [fullField.hidden, fare.disabled, reducedField.hidden, halfFare.disabled] = [reduced, reduced, !reduced, !reduced];
    const shown = fareShown(quote, trip.from, trip.to),
      live = !!shown && shown.as !== 'saved';
    summary.replaceChildren(...(shown ? fareWords(shown) : [hasTicket ? 'Check fare on SBB' : 'Trip fares']));
    [summary.title, detail.hidden, detail.textContent] = [
      live ? 'Standard second-class fare' : '',
      live,
      live
        ? ''
        : shown?.as === 'saved'
          ? `Saved on ${shown.date}. Enter the price for this trip.`
          : 'Enter the price you paid, if known.',
    ];
  }
  showFare();
  pendingQuote.then((r) => (quote = r) && summary.isConnected && showFare());
  if (!rulesNow())
    loadRules().then(
      () => summary.isConnected && showFare(),
      () => {},
    );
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
      const saved = PRICING_HISTORY.findConfirmed(trip);
      const entry = (offer: TicketFare | null, pending: boolean) =>
        fareEntry(
          saved,
          offer,
          pending,
          { fare: fare.valueAsNumber, halfFare: halfFare.valueAsNumber },
          edited.has(fare),
          edited.has(halfFare),
        );
      let prices = entry(quote, !quote);
      if (prices?.wait) {
        status.textContent = 'Checking the fare…';
        prices = entry(await pendingQuote, false);
      }
      const outcome = prices
        ? PRICING_HISTORY.confirm({ ...trip, fare: prices.fare, halfFare: prices.halfFare })
        : 'unavailable';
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
