// The search as a page. From the strip (Strip.swift, SearchContent.swift) the strip itself is the field: on a phone at the foot, on the keyboard, the list over it;
// on a desktop at the column's top. For a place of the trip (PlacePicker.swift) the field is at the top. The fields and the list are the app's own (src/app/search*.ts); here is what makes a page of them.
import {
  FIELDS,
  clears,
  form,
  inputs,
  list,
  searchPage,
  wrap,
  type SearchField,
  type TripField,
} from '../app/search-dom.ts';
import { onTap } from '../app/search-pins.ts';
import { renderHistory } from '../app/search-history-ui.ts';
import { renderSavedJourneys, renderShortcuts, settingRole } from '../app/saved-places-ui.ts';
import { renderCategories } from '../app/categories.ts';
import { armPin } from '../app/pins.ts';
import { applyQuery, closeSearch, dateValue, setField, setStart } from '../app/trip-ends.ts';
import { journey, searchState } from '../app/state.ts';
import { h, kBtn } from '../app/sheet.ts';
import { LAYERS } from '../layers.ts';
import { lastConnection } from '../last-connection.ts';
import { nowMs } from '../now.ts';
import { swissHm } from '../swiss-time.ts';
import { showToast } from '../toast.ts';
import { icon } from './icons.ts';
import { currentSize } from './pages.ts';
import { TAP, drawing, pin } from './search-art.ts';
const TITLE: Record<SearchField, string> = { from: 'Starting point', via: 'Via stop', to: 'Destination' };
/** What a field asks here; the app's own words come back when the page closes. */
const ASK = 'Stop, place or address',
  ASK_START = 'Search a start',
  asked = new Map<SearchField, string>();
const source = (f: SearchField) => window.APP_LANG?.source(inputs[f], 'placeholder') ?? inputs[f].placeholder;
const title = h('h1');
/** What the arrows go through: the places, trips and categories, and the chips of the saved ones; not a row's small buttons. */
const PICKS = '[role="option"], .saved-chips button, .cats button';
let active: HTMLElement | null = null,
  opener: HTMLElement | null = null;
export const nextPick = (count: number, at: number, step: 1 | -1) =>
  !count ? -1 : at < 0 ? (step > 0 ? 0 : count - 1) : at + step < 0 || at + step >= count ? -1 : at + step;
function mark(el: HTMLElement | null) {
  active?.classList.remove('picked');
  active = el;
  FIELDS.forEach((f) => inputs[f].removeAttribute('aria-activedescendant'));
  list.querySelectorAll('[aria-selected]').forEach((o) => o.removeAttribute('aria-selected'));
  if (!el) return;
  el.classList.add('picked');
  el.id ||= `pick${Math.random().toString(36).slice(2, 8)}`;
  if (el.getAttribute('role') === 'option') el.setAttribute('aria-selected', 'true');
  inputs[searchState.field].setAttribute('aria-activedescendant', el.id);
  el.scrollIntoView({ block: 'nearest', inline: 'nearest' });
}
function onKey(e: KeyboardEvent) {
  if (e.isComposing || !(e.target instanceof HTMLInputElement)) return;
  if (e.key === 'ArrowDown' || e.key === 'ArrowUp') {
    const picks = [...list.querySelectorAll<HTMLElement>(PICKS)],
      at = nextPick(picks.length, active ? picks.indexOf(active) : -1, e.key === 'ArrowDown' ? 1 : -1);
    e.preventDefault();
    mark(picks[at] ?? null);
  } else if (e.key === 'Enter' && active?.isConnected) {
    const el = active;
    e.preventDefault();
    mark(null);
    el.click();
  }
}
/** "Last connection" in the card of the time: the last sensible one of that evening, src/last-connection.ts. */
function lastButton() {
  const sheet = document.getElementById('tSheet')!,
    date = document.getElementById('tDate') as HTMLInputElement,
    title = h('h2', 'look-when-title', 'When');
  const b = kBtn(
    't-btn look-last',
    null,
    async () => {
      const { dest, origin } = journey,
        day = date.value || dateValue(nowMs());
      if (!dest || !origin) return;
      b.disabled = true;
      const last = await lastConnection(origin.ll, dest, day).then(
        (x) => x.last,
        () => undefined,
      );
      b.disabled = false;
      if (journey.dest !== dest || !sheet.classList.contains('open')) return;
      if (!last)
        return showToast(
          last === null ? 'No last connection was found for that evening.' : 'Connections could not be loaded',
        );
      applyQuery({ mode: 'dep', date: dateValue(last.dep * 1000), time: swissHm(last.dep * 1000) });
    },
    'Last connection',
  );
  sheet.prepend(title);
  sheet.querySelector('.t-actions')!.append(b);
  // (with a stop on the way it is not known; without both ends there is nothing to ask for)
  new MutationObserver(() => {
    b.hidden = !journey.dest || !journey.origin || !!journey.via;
  }).observe(sheet, { attributes: true, attributeFilter: ['class'] });
}
const row = (art: Node, text: string, run: () => void) => {
  const li = h('li', 'look-here-row', h('div', 'icon', art), h('span', 'title', h('span', null, text)));
  li.setAttribute('role', 'option');
  onTap(li, run);
  return li;
};
/** Asked for from the strip, the page is the iPhone's search; with the trip open, its picker of one place. */
const picks = () => document.body.matches('.plan-open');
function words(f: SearchField) {
  const role = settingRole();
  wrap.dataset.field = f;
  wrap.dataset.as = picks() ? 'pick' : 'strip';
  title.textContent = role ? `Set ${role}` : picks() ? TITLE[f] : 'Where to?';
  const ask = role || f === 'via' ? null : f === 'from' ? ASK_START : picks() ? 'Where to?' : ASK,
    was = source(f);
  if (!ask || was === ask) return;
  asked.set(f, was);
  inputs[f].placeholder = ask;
}
/** While nothing is typed: the saved places and journeys, what was searched last, and the kinds of places; for a place of the trip first where you are and a spot on the map. */
function rows(f: SearchField): HTMLElement[] {
  const had = list.childElementCount,
    setting = !!settingRole(),
    spot = () => row(drawing(TAP, 24), 'Pick a spot on the map', () => (closeSearch(), armPin(f)));
  words(f);
  if (!setting && picks()) {
    if (f === 'from') list.append(row(icon('locate', 22), 'Your location', () => (closeSearch(), setStart(null))));
    list.append(spot());
  }
  renderShortcuts(f as TripField);
  renderSavedJourneys(f as TripField);
  renderHistory(f as TripField);
  if (f === 'to' && !journey.dest && !setting) renderCategories();
  if (!setting && !picks()) list.append(spot());
  list.classList.add('open');
  return [...list.children].slice(had) as HTMLElement[];
}
/** Where the window is over the keyboard: Safari pushes the page up under it, Chrome does not. */
function overKeyboard() {
  const vv = window.visualViewport,
    root = document.documentElement;
  if (!vv) return;
  const place = () => {
    if (vv.scale > 1.01) return; // (zoomed in, that is not the keyboard)
    root.style.setProperty('--s-vt', `${Math.round(vv.offsetTop)}px`);
    root.style.setProperty('--s-vh', `${Math.round(vv.height)}px`);
    root.toggleAttribute('data-typing', innerHeight - vv.height > 120);
  };
  for (const t of ['resize', 'scroll']) vv.addEventListener(t, place);
  place();
}
export function start(openPlan: () => void) {
  wrap.prepend(
    h(
      'div',
      'look-search-head',
      title,
      kBtn('look-round look-glass', 'Close the search', () => LAYERS.of('search').close(), icon('close', 22)),
    ),
  );
  form.prepend(h('span', 'look-field-pin', pin(18, 24), icon('search', 20)));
  form.append(
    kBtn('look-field-turn', 'Choose where the trip starts', () => (closeSearch(), openPlan()), icon('turn', 24)),
  );
  overKeyboard();
  searchPage.rows = rows;
  // On a phone the page stays when its keyboard goes; on a desktop a click beside the column closes it.
  searchPage.stays = (_f, to) =>
    to instanceof Node ? wrap.contains(to) : currentSize() !== 'desktop' || !document.hasFocus();
  wrap.addEventListener('focusout', (e) => {
    const to = e.relatedTarget;
    if (searchPage.held && to instanceof Node && !wrap.contains(to) && !(e.target instanceof HTMLInputElement))
      closeSearch();
  });
  for (const f of FIELDS) {
    const input = inputs[f];
    for (const [k, v] of [
      ['role', 'combobox'],
      ['aria-controls', list.id],
      ['aria-autocomplete', 'list'],
      ['aria-expanded', 'false'],
    ])
      input.setAttribute(k, v);
    input.addEventListener(
      'focus',
      () => {
        words(f);
      },
      true,
    );
    // (here the ✕ takes the words out, not the place off the trip: that is on the page before)
    clears[f].addEventListener(
      'click',
      (e) => {
        if (!document.body.matches('.searching')) return;
        e.stopImmediatePropagation();
        setField(f, '');
        input.dispatchEvent(new Event('input', { bubbles: true }));
        input.focus();
      },
      true,
    );
  }
  lastButton();
  form.addEventListener('keydown', onKey);
  // Another list: the row picked with the arrows stays picked if it is there still
  new MutationObserver(() => {
    FIELDS.forEach((f) => inputs[f].setAttribute('aria-expanded', String(list.classList.contains('open'))));
    if (!active || active.isConnected) return;
    const text = active.textContent;
    mark([...list.querySelectorAll<HTMLElement>(PICKS)].find((o) => o.textContent === text) ?? null);
  }).observe(list, { childList: true, attributes: true, attributeFilter: ['class'] });
  let open = false;
  new MutationObserver(() => {
    const now = document.body.matches('.searching');
    if (now === open) return;
    open = now;
    if (now) return;
    mark(null);
    for (const [f, was] of asked) if ([ASK, ASK_START].includes(source(f))) inputs[f].placeholder = was;
    asked.clear();
    if (
      opener?.isConnected &&
      (!document.activeElement || document.activeElement === document.body) &&
      !document.body.matches('.plan-open, .places-open, .pin-armed')
    )
      setTimeout(() => opener?.focus({ preventScroll: true }));
  }).observe(document.body, { attributes: true, attributeFilter: ['class'] });
}
/** What had the focus gets it back when nothing came of the search. */
export const openedFrom = (el: Element | null) => {
  opener =
    el instanceof HTMLElement && el !== document.body ? el : document.querySelector<HTMLElement>('.look-strip-go');
};
