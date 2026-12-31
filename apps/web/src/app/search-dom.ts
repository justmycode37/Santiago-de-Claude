// DOM elements and icons for search, without the map (used by shell & app).
import type { SearchIcon, SearchKind, SearchResult } from '../search-result.ts';
export type * from '../search-result.ts';
import { flow } from '../search-intent.ts';
import { lookIs13 } from '../shell/look.ts';

export type TripField = 'from' | 'to';
export type SearchField = TripField | 'via';
export interface FieldSearch {
  field: SearchField;
  text: string;
}
export interface PlaceMatches {
  kinds: SearchResult[];
  names: SearchResult[];
  toilets: boolean;
}
export const isPlaceResult = (r: SearchResult) =>
  r.destinationPlace ??
  flow<{ place: boolean }[]>({
    features: [{ origin: r.origin, kind: r.kind, id: r.kanteId }],
  })?.[0]?.place === true;
const el = (id: string) => document.getElementById(id)!;
export const wrap = el('searchWrap'),
  form = el('searchForm') as HTMLFormElement,
  list = el('results');
export const FIELDS: SearchField[] = ['from', 'via', 'to'];
const qBtn = (a: string) =>
  Object.fromEntries(FIELDS.map((f) => [f, form.querySelector<HTMLButtonElement>(`[data-${a}="${f}"]`)!])) as Record<
    SearchField,
    HTMLButtonElement
  >;
export const inputs = {
  from: el('qFrom') as HTMLInputElement,
  via: el('qVia') as HTMLInputElement,
  to: el('q') as HTMLInputElement,
};
export const clears = qBtn('clear'),
  toks = qBtn('pin');
/** The new look's search is a page (src/shell/search-page.ts): it `stays` when the phone's keyboard goes (`held`: its field), until it is closed, and has `rows` of its own while nothing is typed. */
export const searchPage: {
  held: SearchField | null;
  stays: ((f: SearchField, to: EventTarget | null) => boolean) | null;
  rows: ((f: SearchField) => HTMLElement[]) | null;
} = { held: null, stays: null, rows: null };
/** The field typed in, or whose page is open. */
export const inField = (f: SearchField) => document.activeElement === inputs[f] || searchPage.held === f;
export const PIN_ART = (kind: SearchField) =>
  lookIs13() // (the iPhone's drop: DROP in map13-signs.ts)
    ? `<svg class="pin-art ${kind}" viewBox="-9 -1 18 22" aria-hidden="true"><path d="M-8 8A8 8 0 0 1 8 8C8 13 2.6 18.2 .9 19.7Q0 20.3 -.9 19.7C-2.6 18.2 -8 13 -8 8Z"/><circle cx="0" cy="8" r="3"/></svg>`
    : `<svg class="pin-art ${kind}" viewBox="-2 -2 30 38" aria-hidden="true">` +
      '<path d="M13 34C10 25 0 20 0 13A13 13 0 0 1 26 13C26 20 16 25 13 34Z"/><circle cx="13" cy="13" r="5"/></svg>';
const ic = (c: string, svg: string, fg?: string): SearchIcon => ({ color: `var(--${c})`, ...(fg ? { fg } : {}), svg });
const PIN_SVG =
  '<path d="M12 21s-6.5-6-6.5-11a6.5 6.5 0 0 1 13 0c0 5-6.5 11-6.5 11z"/><circle cx="12" cy="10" r="2.3"/>';
export const KIND: Partial<Record<SearchKind, SearchIcon>> & { other: SearchIcon } = {
  address: ic('tang', PIN_SVG),
  other: ic('navy', PIN_SVG),
  postcode: ic('navy', '<path d="M4 6h16v12H4zM4 7l8 6 8-6"/>'),
  bar: ic('rose', '<path d="M5 4h14l-7 8zM12 12v8M8 20h8"/>'),
  mountain: ic('rose', '<path d="M2.5 19.5l6.5-12 4 7 2.5-3.5 6 8.5z"/>'),
  drink: ic('navy', '<path d="M12 3s6 6.5 6 11a6 6 0 0 1-12 0c0-4.5 6-11 6-11z"/>'),
  health: ic('rose', '<path d="M9.5 4h5v5.5H20v5h-5.5V20h-5v-5.5H4v-5h5.5z"/>'),
  sport: ic('navy', '<path d="M6.5 7v10M17.5 7v10M3.5 10v4M20.5 10v4M6.5 12h11"/>'),
  shop: ic('sun', '<path d="M5 8h14l-1 13H6zM9 8V6a3 3 0 0 1 6 0v2"/>', '#344D77'),
  nature: ic('sun', '<path d="M12 3l6 8.5h-3.5L19 17H5l4.5-5.5H6zM12 17v4"/>', '#344D77'),
  city: ic('navy', '<path d="M3 21h18M5 21V11l5-3v13M10 21V5l9 4v12M14 10h2M14 14h2M14 18h2"/>'),
  water: ic('navy', '<path d="M3 9.5c2-2 4-2 6 0s4 2 6 0 4-2 6 0M3 15.5c2-2 4-2 6 0s4 2 6 0 4-2 6 0"/>'),
  building: ic('rose', '<path d="M5 21V4h14v17M3 21h18M9 8h2M13 8h2M9 12h2M13 12h2M10 21v-4h4v4"/>'),
  station: ic(
    'navy',
    '<path d="M7 3h10a3 3 0 0 1 3 3v8a3 3 0 0 1-3 3H7a3 3 0 0 1-3-3V6a3 3 0 0 1 3-3zM4 10h16M8 17l-2 4M16 17l2 4"/>',
  ),
  food: ic('tang', '<path d="M7 3v7a2 2 0 0 0 2 2v9M11 3v7a2 2 0 0 1-2 2M9 3v5M17 21V3c-2 1-3 4-3 8h3"/>'),
  cafe: ic(
    'tang',
    '<path d="M5 9h11v5a5 5 0 0 1-5 5h-1a5 5 0 0 1-5-5zM16 10h1.5a2.5 2.5 0 0 1 0 5H16M8 3c0 1.5 1 1.5 1 3M12 3c0 1.5 1 1.5 1 3"/>',
  ),
  money: ic(
    'navy',
    '<rect x="3" y="6" width="18" height="12" rx="2"/><circle cx="12" cy="12" r="2.5"/><path d="M6.5 9.5v5M17.5 9.5v5"/>',
  ),
  toilet: ic(
    'navy',
    '<circle cx="7.5" cy="5" r="1.6"/><circle cx="16.5" cy="5" r="1.6"/><path d="M5.5 21v-6H4.5l1.5-6h3l1.5 6h-1v6M14.5 21V9h4v12M12 3v18"/>',
  ),
  bed: ic('navy', '<path d="M3 19V6M3 15h18v4M21 15v-3a3 3 0 0 0-3-3h-7v6"/><circle cx="7" cy="11" r="2"/>'),
};
