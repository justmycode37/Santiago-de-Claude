import type { Update } from '../types/application.d.ts';
import { dispatch } from '../application.ts';
// The three pages of the new look and which one is on show. They only show and hide: the map under them is one map, made once.
import { LAYERS } from '../layers.ts';
export const PAGES = ['now', 'map', 'explore'] as const;
export type Page = (typeof PAGES)[number];
export const BETWEEN = 700,
  DESKTOP = 1000,
  SIDEBAR = 252,
  FOLDED = 76,
  COLUMN = 420,
  GAP = 12;
export type Size = 'phone' | 'between' | 'desktop';
export const sizeOf = (width: number): Size => (width >= DESKTOP ? 'desktop' : width >= BETWEEN ? 'between' : 'phone');
export const pageOf = (v: unknown): Page => PAGES.find((p) => p === v) ?? 'now';
/** Something of the app that needs the map or the whole window is open (a journey, a place, the search…): the page steps aside until it closes. */
export const BUSY =
  '.plan-open:not(.trip-away),.searching,.journey-mode:not(.trip-away),.places-open,.pin-armed,.vehicle-following,.sim-mode,.hikes-open,.skiday-open';
/** What is drawn on the map itself: on a phone the page would hide it. */
const ON_MAP = new Set(['line', 'track', 'pins', 'category', 'map-pick']),
  CARDS = new Set(['popup', 'vehicle-popup', 'pin-menu']);
export const isBusy = (body: Element, top: string | null, size: Size) =>
  body.matches(BUSY) || (size !== 'desktop' && !!top && ON_MAP.has(top));
/** The page on show: the map while a stop's or a vehicle's card is open on it, then the one before again. */
export const shownPage = (page: Page, top: string | null, size: Size): Page =>
  size !== 'desktop' && !!top && CARDS.has(top) ? 'map' : page;
/** The desktop's sidebar starts folded where the map beside it and the column would get less than this. */
export const foldsAtFirst = (width: number) => width < SIDEBAR + COLUMN + GAP + 400;
/** The desktop's sidebar: whole, folded away by the two lines, or only its icons, so that a column can stand at the edge of the window. */
export type Side = 'open' | 'folded' | 'narrow';
/** A column stands over the map: the page Now, or whatever of the app is open. */
export const sideOf = (size: Size, page: Page, busy: boolean, folded: boolean): Side | null =>
  size !== 'desktop' ? null : busy || page === 'now' ? 'narrow' : folded ? 'folded' : 'open';
/** Where what stands on the page begins at the left (`--content-left` in shell.css): right of the sidebar, its icons, or the button it is folded to. */
export const contentLeft = (side: Side | null) => (!side ? 0 : side === 'open' ? SIDEBAR : FOLDED);
/** What the page and an open sheet leave of the map (src/app/map-space.ts). A sheet is a column: the sidebar is narrow beside it. */
export const spaceOf = (side: Side | null, page: Page) =>
  side
    ? {
        sheet: FOLDED + COLUMN + GAP,
        side: (page === 'now' ? FOLDED + COLUMN : side === 'folded' ? 0 : contentLeft(side)) + 48,
        foot: 0,
      }
    : { sheet: 444, side: 48, foot: 160 };

let page: Page = 'now';
const listeners = new Set<(page: Page) => void>();
export const currentPage = () => page,
  currentSize = () => sizeOf(innerWidth);
export const onPage = (fn: (page: Page) => void) => (listeners.add(fn), () => void listeners.delete(fn));
const show = (next: Page) => {
  if (next === page) return;
  page = next;
  listeners.forEach((fn) => fn(page));
};
let layer: ReturnType<typeof LAYERS.kind> | null = null;
/** Back from Map and Explore leads to Now. */
export function startPages() {
  layer = LAYERS.kind('page', { close: () => show('now'), reopen: ({ d }) => (show(pageOf(d)), page !== 'now') });
}
/** A journey that is followed is not ended by another page: it steps aside and goes on (trip.ts). False: there is none. */
let aside: () => boolean = () => false;
export const stepsAside = (fn: () => boolean) => {
  aside = fn;
};
/** Shows a page. What is open in front of it closes, but for a journey that is followed. */
export function go(next: Page) {
  const top = LAYERS.top(),
    covered = !!top && (isBusy(document.body, top, currentSize()) || (next !== page && top !== 'page'));
  const { state, effects } = dispatch<Update>({
    transition: { state: { page }, event: { type: 'select', target: next, covered, following: aside() } },
  });
  for (const effect of effects) {
    if (effect === 'clearAddress' && top) LAYERS.replaceAddress('');
    if (effect === 'dropPage') layer?.out();
    if (effect === 'openPage') layer?.open({ d: state.page });
  }
  show(state.page!);
}
/** Escape is one step back, but never the end of a journey that is followed: that has a button of its own. */
export const escapes = (top: string | null): top is string => !!top && top !== 'follow';
