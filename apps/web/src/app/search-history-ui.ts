// Search history UI: Recent/Frequent sections, inline matches while typing, and recent-shortcut replay.
import {
  KIND,
  inputs,
  inField,
  isPlaceResult,
  list,
  type SearchIcon,
  type SearchKind,
  type SearchOrigin,
  type SearchResult,
  type TripField,
} from './search.ts';
import { fillButton, fillSubtitle, onTap, render } from './search-pins.ts';
import { choose, chooseTrip, openPlaceResult, startHere } from './trip-ends.ts';
import { categoryForText, categoryFromHistory, enterCategory, type SearchCategory } from './categories.ts';
import { settingRole, typedSavedRows } from './saved-places-ui.ts';
import { loadRules, rulesNow } from '../rules.ts';
import { selection } from '../search-intent.ts';
import { suggestions } from '../search-rank.ts';
import { SAVED_PLACES, notSaved } from '../saved-places.ts';
import { journey, searchState, type JourneyDest } from './state.ts';
import {
  frequent,
  isOn,
  list as historyList,
  recent,
  record,
  remove,
  type HistoryEntry,
  type HistoryFilter,
  type HistoryPlace,
} from '../search-history.ts';
import { mk } from '../dom.ts';
import { clearHistory } from '../history-undo.ts';
const RECENT = 4,
  FREQUENT = 3,
  words = (s: string) => mk('span', null, s);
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
export const rememberCategory = (c: SearchCategory) =>
  record(
    c.query && c.key.startsWith('q:')
      ? { k: 'c', key: c.key, label: c.label, query: c.query }
      : { k: 'c', key: c.key, label: c.label },
  );
function open(e: HistoryEntry, field: TripField) {
  if (!isOn() || !historyList().some((x) => x.id === e.id)) return render();
  if (e.k === 'p') {
    const r = asResult(e.p);
    const action = selection({
      field,
      assigning: !!settingRole(),
      first: true,
      place: isPlaceResult(r),
      tap: true,
    })?.action;
    if (action === 'card') return openPlaceResult(r);
    if (action === 'choose') return choose(r, field);
    return;
  }
  if (e.k === 'j') return chooseTrip(asResult(e.from), asResult(e.to));
  const c = categoryFromHistory(e.key, e.label, e.query);
  c ? enterCategory(c) : (remove(e.id), render());
}
const filterFor = (field: TripField): HistoryFilter =>
  (
    (unsaved) => (e) =>
      e.k === 'p'
        ? unsaved(e)
        : !settingRole() &&
          field === 'to' &&
          (e.k === 'j' || (e.k === 'c' && !journey.dest && !!categoryFromHistory(e.key, e.label, e.query)))
  )(notSaved()); // (none: its add-on is off)
const iconOf = (e: HistoryEntry): SearchIcon =>
  e.k === 'p'
    ? (Object.hasOwn(KIND, e.p.kind) && KIND[e.p.kind as SearchKind]) || KIND.other
    : e.k === 'j'
      ? TRIP_ICON
      : categoryFromHistory(e.key, e.label, e.query)?.icon || KIND.other;
function row(e: HistoryEntry, field: TripField, icon = iconOf(e), typed = false) {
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
    () => open(e, field),
    () => (remove(e.id), render()),
    'Remove from history',
    typed && e.k === 'p' ? fillButton(e.p.title, e.p.kind) : null,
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
      ? (clearTimeout(armed), clearHistory(render))
      : ((b.textContent = 'Clear recent searches?'),
        b.classList.add('armed'),
        (armed = setTimeout(() => ((armed = 0), (b.textContent = 'Clear'), b.classList.remove('armed')), 4000))),
  );
  return app(li, b);
}
export function renderHistory(field: TripField): boolean {
  const filter = filterFor(field),
    rec = recent(RECENT, filter),
    freq = rec.length ? frequent(FREQUENT, rec, filter) : [];
  if (!rec.length) return false;
  list.append(
    head('Recent', true),
    ...rec.map((e) => row(e, field)),
    ...(freq.length ? [head('Frequent', false), ...freq.map((e) => row(e, field))] : []),
  );
  return (list.classList.add('open'), (list.scrollTop = 0), true);
}
function typedEntries(field: TripField) {
  const text = inputs[field].value.trim();
  if (!text) return { saved: [], recent: [] };
  // A single letter shows personal suggestions before the full search starts.
  if (text.length === 1 && !rulesNow()) {
    const id = searchState.reqId;
    void loadRules().then(
      () => {
        if (
          id === searchState.reqId &&
          field === searchState.field &&
          inputs[field].value.trim() === text &&
          inField(field) &&
          list.classList.contains('open')
        )
          render();
      },
      () => {},
    );
  }
  if (!rulesNow()) return { saved: [], recent: [] };
  const named = field === 'to' ? categoryForText(text) : null;
  const allowed = filterFor(field);
  const filter = (e: HistoryEntry) =>
    allowed(e) && !(e.k === 'c' && e.key === named?.key) && !(e.k === 'j' && searchState.tripStart);
  const saved = settingRole() ? [] : SAVED_PLACES.list();
  const recent = isOn() ? historyList().filter(filter) : [];
  if (!saved.length && !recent.length) return { saved: [], recent: [] };
  return suggestions(text, searchState.results, saved, recent);
}
let typedTop: { text: string; open: () => void; field: TripField; li: HTMLElement } | null = null;
export function renderTypedHistory(): boolean {
  const field = searchState.field;
  typedTop = null;
  if (field === 'via') return false;
  const rows = typedEntries(field),
    text = inputs[field].value.trim();
  for (const s of typedSavedRows(field, rows.saved))
    (typedTop ||= { text, open: s.open, field, li: s.li }), list.appendChild(s.li);
  for (const e of rows.recent)
    ((li) => ((typedTop ||= { text, open: () => open(e, field), field, li }), list.appendChild(li)))(
      row(e, field, CLOCK_ICON, true),
    );
  return !!typedTop;
}
export const pickTypedHistory = (open = true): boolean =>
  !!typedTop &&
  typedTop.li.isConnected &&
  list.classList.contains('open') &&
  typedTop.field === searchState.field &&
  typedTop.text === inputs[typedTop.field].value.trim() &&
  (!open || (typedTop.open(), true));
export const historyResult = asResult;
export const openRecent = (id: string): boolean =>
  ((e) =>
    !!e &&
    (e.k === 'p' || e.k === 'j') &&
    (e.k === 'p' ? startHere() && choose(asResult(e.p), 'to') : chooseTrip(asResult(e.from), asResult(e.to)), true))(
    isOn() ? historyList().find((x) => x.id === id) : undefined,
  );
