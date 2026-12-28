// Keys: / the search, 1 2 3 the pages, arrows through what can be opened, Enter (the browser's own), Escape one step back, ? this overview. Never while someone types.
// On a card of Now, P pins it and Delete or Backspace removes it (now-cards.ts).
import { h } from '../app/ui-bits.ts';
import { LAYERS } from '../layers.ts';
import { pointerWays, waysList } from './map-hint.ts';
import { PAGES, currentPage, escapes, go, type Page } from './pages.ts';
import { openCard } from './search-card.ts';
import { openSearch } from './strip.ts';
const tripShown = () => document.documentElement.hasAttribute('data-list');
export type KeyAct =
  { do: 'search' | 'help' | 'back' } | { do: 'page'; page: Page } | { do: 'move'; step: 1 | -1 } | null;
/** What a key does where nobody types and no card is open. */
export function keyAct(e: { key: string; metaKey?: boolean; ctrlKey?: boolean; altKey?: boolean }): KeyAct {
  if (e.metaKey || e.ctrlKey || e.altKey) return null;
  const page = PAGES[Number(e.key) - 1];
  if (page) return { do: 'page', page };
  if (e.key === '/') return { do: 'search' };
  if (e.key === '?') return { do: 'help' };
  if (e.key === 'Escape') return { do: 'back' };
  return e.key === 'ArrowDown' ? { do: 'move', step: 1 } : e.key === 'ArrowUp' ? { do: 'move', step: -1 } : null;
}
/** Not theirs: a field, a picker, tabs and the map, which have arrows of their own. */
const OWN = 'input, textarea, select, [contenteditable]',
  OWN_ARROWS = '[role="radio"], [role="slider"], .maplibregl-canvas, .maplibregl-map';
const MODAL = 'dialog[open], [aria-modal="true"]:not([hidden], [inert], [aria-hidden="true"])';
const place = () =>
  tripShown()
    ? '.look-trip'
    : document.body.matches('.journey-mode:not(.trip-away)')
      ? '#journey'
      : document.body.matches('.places-open')
        ? '#placeSheet'
        : `.look-${currentPage()}`;
function move(step: 1 | -1): boolean {
  const host = document.querySelector<HTMLElement>(place());
  if (!host || host.inert) return false;
  // (on the timetable through the connections, not the trip's card above them: that is for Tab)
  const all = [
    ...host.querySelectorAll<HTMLElement>(
      tripShown()
        ? ':is(.look-more, .more, .jt, .walkcard, .look-place):not(:disabled)'
        : 'button:not(:disabled), a[href], summary, select',
    ),
  ].filter((el) => el.tabIndex >= 0 && el.checkVisibility({ visibilityProperty: true }));
  const at = all.indexOf(document.activeElement as HTMLElement),
    first = host.querySelector<HTMLElement>('.jt, .walkcard, .look-place, .look-card, .look-dep, .look-tile');
  const next =
    at >= 0 ? all[at + step] : step > 0 && first && all.includes(first) ? first : all[step > 0 ? 0 : all.length - 1];
  next?.focus({ preventScroll: true });
  next?.scrollIntoView({ block: 'nearest', behavior: 'instant' });
  return !!next;
}
const KEYS: [string[], string][] = [
  [['/'], 'Search'],
  [['1', '2', '3'], 'Now, Map, Explore'],
  [['↑', '↓'], 'Through the list'],
  [['Enter'], 'Open it'],
  [['P'], 'Pin'],
  [['Del'], 'Remove'],
  [['Esc'], 'One step back'],
  [['?'], 'This overview'],
];
export const showKeys = () =>
  openCard('Keyboard', [
    h(
      'dl',
      'look-keys',
      ...KEYS.map(([keys, text]) =>
        h(
          'div',
          null,
          h('dt', null, ...keys.map((k) => Object.assign(h('kbd', null, k), { translate: false }))),
          h('dd', null, text),
        ),
      ),
    ),
    h('h2', 'look-keys-map', 'Map'),
    waysList(pointerWays()),
  ]);
/** A place taken with a finger gets no ring, although the focus goes there: only who uses the keys sees it. A phone's own keyboard has Enter as well. */
function ringForKeys() {
  const root = document.documentElement,
    phone = matchMedia('(hover: none)');
  addEventListener('pointerdown', () => root.setAttribute('data-touched', ''), true);
  addEventListener(
    'keydown',
    (e) => {
      if (e.key === 'Tab' || e.key.startsWith('Arrow') || (!phone.matches && !e.metaKey && !e.ctrlKey))
        root.removeAttribute('data-touched');
    },
    true,
  );
  root.toggleAttribute('data-touched', phone.matches);
}
export function start() {
  ringForKeys();
  addEventListener('keydown', (e) => {
    const at = document.activeElement,
      act = e.defaultPrevented || e.isComposing ? null : keyAct(e);
    if (!act || at?.closest(OWN) || document.querySelector(MODAL) || (act.do === 'move' && at?.closest(OWN_ARROWS)))
      return;
    if (act.do === 'page') go(act.page);
    else if (act.do === 'search') e.preventDefault(), openSearch();
    else if (act.do === 'help') showKeys();
    else if (act.do === 'move') move(act.step) && e.preventDefault();
    else ((top) => escapes(top) && LAYERS.of(top).close())(LAYERS.top());
  });
}
