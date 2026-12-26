// The three pages of the new look and which one is on show. They only show and hide: the map under them is one map, made once.
import { LAYERS } from '../layers.ts';
export const PAGES = ['now', 'map', 'explore'] as const;
export type Page = (typeof PAGES)[number];
export const BETWEEN = 700, DESKTOP = 1000, SIDEBAR = 232, FOLDED = 76, COLUMN = 420, GAP = 12;
export type Size = 'phone' | 'between' | 'desktop';
export const sizeOf = (width: number): Size => (width >= DESKTOP ? 'desktop' : width >= BETWEEN ? 'between' : 'phone');
export const pageOf = (v: unknown): Page => PAGES.find((p) => p === v) ?? 'now';
/** Something of the app that needs the map or the whole window is open (a journey, a place, the search…): the page steps aside until it closes. */
export const BUSY = '.plan-open,.searching,.journey-mode,.places-open,.pin-armed,.vehicle-following,.sim-mode,.hikes-open,.skiday-open';
/** What is drawn on the map itself: on a phone the page would hide it. */
const ON_MAP = new Set(['line', 'track', 'pins', 'category', 'map-pick']), CARDS = new Set(['popup', 'vehicle-popup', 'pin-menu']);
export const isBusy = (body: Element, top: string | null, size: Size) => body.matches(BUSY) || (size !== 'desktop' && !!top && ON_MAP.has(top));
/** The page on show: the map while a stop's or a vehicle's card is open on it, then the one before again. */
export const shownPage = (page: Page, top: string | null, size: Size): Page => (size !== 'desktop' && !!top && CARDS.has(top) ? 'map' : page);
/** The desktop's sidebar starts folded where the map beside it and the column would get less than this. */
export const foldsAtFirst = (width: number) => width < SIDEBAR + COLUMN + GAP + 400;
/** Where what stands on the page begins at the left (`--content-left` in shell.css): right of the sidebar, or of the button it is folded to. */
export const contentLeft = (size: Size, folded: boolean) => (size !== 'desktop' ? 0 : folded ? FOLDED : SIDEBAR);
/** What the page and an open sheet leave of the map (src/app/map-space.ts). */
export const spaceOf = (size: Size, page: Page, folded = false) => (size === 'desktop'
  ? { sheet: contentLeft(size, folded) + COLUMN + GAP, side: (page !== 'map' ? contentLeft(size, folded) + COLUMN : folded ? 0 : SIDEBAR) + 48, foot: 0 }
  : { sheet: 444, side: 48, foot: 160 });

let page: Page = 'now';
const listeners = new Set<(page: Page) => void>();
export const currentPage = () => page, currentSize = () => sizeOf(innerWidth);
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
export function go(next: Page) {
  if (next !== 'now') layer?.open({ d: next });
  else if (LAYERS.top()) LAYERS.replaceAddress('');
  show(next);
}
