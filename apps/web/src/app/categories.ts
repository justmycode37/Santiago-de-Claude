// The kinds of places that the search offers, and the one whose places are on the map.
import { map } from './map.ts';
import { refreshOverlays } from './overlays.ts';
import { showToast } from '../toast.ts';
import { inputs, list, type SearchIcon } from './search.ts';
import { categoryIcon } from './search-icons.ts';
import { clearPlacePins, listPlaces, onTap, tap, typed } from './search-pins.ts';
import { closeSearch, setField } from './trip-ends.ts';
import { endJourney } from './routing.ts';
import { rememberCategory } from './search-history-ui.ts';
import { journey, popup, searchState } from './state.ts';
import { SLOTS } from '../extensions/slots.ts';
import { LAYERS } from '../layers.ts';
import { openNearestBoard } from './platforms.ts';
import { hereLately, onceHere } from './location.ts';
import { mk } from '../dom.ts';
import { TRIP } from '../shell/trip-seam.ts';

/** An add-on's opens with `enter`. The places of another are listed by its key. */
export interface SearchCategory {
  key: string;
  label: string;
  icon: SearchIcon;
  enter?: () => void;
  subtitle?: string;
}
const BOARD_ICON: SearchIcon = {
  color: 'var(--navy)',
  svg: '<rect x="3.5" y="5" width="17" height="12" rx="2"/><path d="M7 9h4M7 13h7M15 9h2M9 21h6M12 17v4"/>',
};
export const categoryOf = ({ key, label }: { key: string; label: string }): SearchCategory =>
  SLOTS.list('search.categories').find((c) => c.key === key) ?? { key, label, icon: categoryIcon(key) };
function appendEl<K extends keyof HTMLElementTagNameMap>(tag: K, cls: string | null, ...kids: (Node | string)[]) {
  const el = mk(tag, cls);
  el.append(...kids);
  return el;
}
function makeIcon(tag: 'span' | 'div', cls: string, ic: SearchIcon) {
  const el = Object.assign(mk(tag, cls), { innerHTML: `<svg viewBox="0 0 24 24" aria-hidden="true">${ic.svg}</svg>` });
  Object.assign(el.style, { background: ic.color, ...(ic.fg ? { color: ic.fg } : {}) });
  return el;
}
function makeChip(ic: SearchIcon, label: string, run: () => void) {
  const b = Object.assign(appendEl('button', 'cat-chip', makeIcon('span', 'cat-icon', ic), label), { type: 'button' });
  onTap(b, run);
  return b;
}
let boardAsk = 0;
const openBoardHere = () =>
  void ((here) =>
    openNearestBoard(here || map.center).then(
      (found) => !found && showToast(here ? 'No stop within 1 km of you.' : 'No stop within 1 km of the map’s centre.'),
    ))(hereLately());
export function renderCategories() {
  const all = typed.show.offers.map((o, i) => ({ o, chip: () => makeChip(categoryOf(o).icon, o.label, tap('offer', i)) })),
    dep = () =>
      makeChip(BOARD_ICON, 'Departures', () => {
        closeSearch();
        const ask = ++boardAsk,
          top = LAYERS.top(),
          { req } = popup,
          plan = journey.req;
        onceHere(() => {
          if (
            ask === boardAsk &&
            (top === 'search' || LAYERS.top() === top) &&
            popup.req === req &&
            journey.req === plan
          )
            openBoardHere();
        });
      });
  for (const [title, chips] of [
    ['New to Switzerland', all.filter((c) => c.o.newcomer).map((c) => c.chip())],
    ['Nearby', [dep(), ...all.filter((c) => !c.o.newcomer).map((c) => c.chip())]],
  ] as const)
    if (chips.length)
      list.appendChild(
        appendEl('li', 'cats', mk('div', 'cats-title', title), appendEl('div', 'cats-row', ...chips)),
      );
  list.classList.add('open');
  list.scrollTop = 0;
}
export function categoryRow(c: SearchCategory, run: () => void) {
  const li = appendEl(
    'li',
    'cat-row',
    makeIcon('div', 'icon', c.icon),
    appendEl(
      'div',
      'text',
      appendEl('div', 'title', mk('span', null, c.label)),
      appendEl('div', 'subtitle', mk('span', null, c.subtitle || 'The best ones in this area')),
    ),
  );
  li.setAttribute('role', 'option');
  onTap(li, run);
  return li;
}
const categoryLayer = LAYERS.kind('category', { close: () => clearPlacePins() });
export function enterCategory(c: SearchCategory) {
  rememberCategory(c);
  if (!c.enter && journey.dest && !TRIP.look?.goesOn()) endJourney(true);
  clearPlacePins();
  searchState.category = c;
  setField('to', c.label);
  closeSearch();
  categoryLayer.open();
  c.enter ? c.enter() : listCategory(c, false);
}
export function exitCategory() {
  categoryLayer.closed();
  if (!searchState.category) return;
  const { label } = searchState.category;
  searchState.category = null;
  if (inputs.to.value === label) setField('to', '');
  refreshOverlays();
}
export const listCategory = ({ key, label }: SearchCategory, here: boolean) =>
  listPlaces({
    text: key,
    title: label,
    here,
    field: 'to',
    finding: `Finding the best ${label.toLowerCase()} here…`,
    none: `No ${label.toLowerCase()} found here.`,
    shown: () => categoryLayer.out(),
  });
