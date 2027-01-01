// Search history UI: Recent/Frequent sections, inline matches while typing, and recent-shortcut replay.
import { KIND, list, type SearchIcon, type SearchKind, type SearchOrigin, type SearchResult } from './search.ts';
import { fillButton, fillSubtitle, onTap, tap as choice, typed } from './search-pins.ts';
import { choose, chooseTrip, startHere } from './trip-ends.ts';
import { categoryOf, enterCategory, type SearchCategory } from './categories.ts';
import { searchState, journey, type JourneyDest } from './state.ts';
import { isOn, list as historyList, record, remove, type HistoryEntry, type HistoryPlace } from '../search-history.ts';
import { mk } from '../dom.ts';
import { clearHistory } from '../history-undo.ts';
const words = (s: string) => mk('span', null, s);
const app = <T extends HTMLElement>(el: T, ...kids: (Node | string)[]) => (el.append(...kids), el);
const setA = <T extends Element>(el: T, k: string, v: string) => (el.setAttribute(k, v), el);
const tap = <T extends HTMLElement>(el: T, fn: () => void) => (onTap(el, fn), el);
const TRIP_ICON: SearchIcon = {
  color: 'var(--navy)',
  svg: '<circle cx="6" cy="18" r="2.2"/><circle cx="18" cy="6" r="2.2"/><path d="M8.2 18H15a3 3 0 0 0 0-6H9a3 3 0 0 1 0-6h6.8"/>',
};
const CLOCK_ICON: SearchIcon = {
  color: 'var(--pressed)',
  fg: 'var(--bar-secondary)',
  svg: '<circle cx="12" cy="12" r="8.5"/><path d="M12 7.5V12l3 2"/>',
};
const X_SVG = '<svg viewBox="0 0 24 24" aria-hidden="true"><path d="M7 7l10 10M17 7L7 17"/></svg>';
const historyPlace = (d: JourneyDest & Partial<Pick<SearchResult, 'subtitle' | 'kind'>>): HistoryPlace | null =>
  !d.origin || d.origin === 'pin' || !d.title
    ? null
    : {
        title: d.title,
        sub: d.subtitle || '',
        kind: d.kind || 'other',
        origin: d.origin,
        ll: [d.lngLat[0], d.lngLat[1]],
        ...(d.kanteId && { kanteId: d.kanteId }),
      };
const asResult = (p: HistoryPlace): SearchResult => ({
  title: p.title,
  subtitle: p.sub,
  kind: p.kind as SearchKind,
  origin: p.origin as SearchOrigin,
  lngLat: [p.ll[0], p.ll[1]],
  ...(p.kanteId && { kanteId: p.kanteId }),
});
export const rememberTrip = () =>
  ((from, to) => void (from && to && record({ k: 'j', from, to })))(
    searchState.tripStart && historyPlace(searchState.tripStart),
    journey.dest && historyPlace(journey.dest),
  );
export const rememberPlace = (r: SearchResult) => {
  ((p) => p && record({ k: 'p', p }))(historyPlace(r));
};
export const rememberChoice = (r: SearchResult) => (rememberPlace(r), rememberTrip());
export const rememberCategory = ({ key, label }: SearchCategory) => record({ k: 'c', key, label });
/** What a tap on an entry comes to. */
export function openEntry(e: HistoryEntry, place: (r: SearchResult) => void) {
  if (e.k === 'p') place(asResult(e.p));
  if (e.k === 'j') chooseTrip(asResult(e.from), asResult(e.to));
  if (e.k === 'c') enterCategory(categoryOf(e));
}
const iconOf = (e: HistoryEntry): SearchIcon =>
  e.k === 'p'
    ? (Object.hasOwn(KIND, e.p.kind) && KIND[e.p.kind as SearchKind]) || KIND.other
    : e.k === 'j'
      ? TRIP_ICON
      : categoryOf(e).icon;
function row(e: HistoryEntry, open: () => void, icon = iconOf(e), extra?: HTMLElement | null) {
  const title = e.k === 'p' ? [e.p.title] : e.k === 'j' ? [`${e.from.title} → ${e.to.title}`] : [words(e.label)];
  const sub =
    e.k === 'p'
      ? ((tmp) => (fillSubtitle(tmp, { subtitle: e.p.sub, kind: e.p.kind, origin: e.p.origin }), [...tmp.childNodes]))(
          mk('div'),
        )
      : [words(e.k === 'j' ? 'Trip' : 'Category')];
  return listRow(
    icon,
    title,
    sub,
    open,
    () => void remove(e.id),
    'Remove from history',
    extra,
  );
}
export function listRow(
  icon: SearchIcon,
  title: (Node | string)[],
  sub: (Node | string)[],
  onOpen: () => void,
  onDel: () => void,
  delLabel: string,
  extra?: HTMLElement | null,
) {
  const ic = Object.assign(mk('div', 'icon'), {
    innerHTML: `<svg viewBox="0 0 24 24" aria-hidden="true">${icon.svg}</svg>`,
  });
  Object.assign(ic.style, { background: icon.color, ...(icon.fg && { color: icon.fg }) });
  const main = tap(
    setA(
      app(
        mk('div', 'hist-main'),
        ic,
        app(mk('div', 'text'), app(mk('div', 'title'), ...title), app(mk('div', 'subtitle'), ...sub)),
      ),
      'role',
      'option',
    ),
    onOpen,
  );
  const del = tap(
    setA(
      Object.assign(mk('button', 'hist-del'), { type: 'button', tabIndex: -1, innerHTML: X_SVG }),
      'aria-label',
      delLabel,
    ),
    onDel,
  );
  return app(setA(mk('li', 'hist'), 'role', 'none'), ...(extra ? [main, del, extra] : [main, del]));
}
export function head(title: string, withClear: boolean) {
  const li = app(mk('li', 'hist-head'), words(title));
  if (!withClear) return li;
  const b = Object.assign(mk('button', 'hist-clear', 'Clear'), { type: 'button', tabIndex: -1 });
  let armed = 0;
  onTap(b, () =>
    armed
      ? (clearTimeout(armed), clearHistory(() => {}))
      : ((b.textContent = 'Clear recent searches?'),
        b.classList.add('armed'),
        (armed = setTimeout(() => ((armed = 0), (b.textContent = 'Clear'), b.classList.remove('armed')), 4000))),
  );
  return app(li, b);
}
export function renderHistory(): void {
  const { recent, frequent } = typed.show,
    rows = (of: number[]) => of.map((i) => row(typed.recent[i], choice('recent', i)));
  if (!recent.length) return;
  list.append(
    head('Recent', true),
    ...rows(recent),
    ...(frequent.length ? [head('Frequent', false), ...rows(frequent)] : []),
  );
  list.classList.add('open');
  list.scrollTop = 0;
}
export const typedHistoryRow = (e: HistoryEntry, open: () => void) =>
  row(e, open, CLOCK_ICON, e.k === 'p' ? fillButton(e.p.title, e.p.kind, e.p.sub) : null);
export const historyResult = asResult;
export const openRecent = (id: string): boolean =>
  ((e) =>
    !!e &&
    (e.k === 'p' || e.k === 'j') &&
    (e.k === 'p' ? startHere() && choose(asResult(e.p), 'to') : chooseTrip(asResult(e.from), asResult(e.to)), true))(
    isOn() ? historyList().find((x) => x.id === id) : undefined,
  );
