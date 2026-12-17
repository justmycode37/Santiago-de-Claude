// Search history UI: Recent/Frequent sections, inline matches while typing, and recent-shortcut replay.
import { KIND, inputs, isPlaceResult, list, type SearchIcon, type SearchKind, type SearchOrigin, type SearchResult, type TripField } from './search.ts';
import { fillButton, fillSubtitle, loadPlaceSheet, onTap, render } from './search-pins.ts';
import { blurSearch, choose, chooseTrip, startHere } from './trip-ends.ts';
import { categoryForText, categoryFromHistory, enterCategory, type SearchCategory } from './categories.ts';
import { settingRole, typedSavedRows } from './saved-places-ui.ts';
import { notSaved } from '../saved-places.ts';
import { journey, searchState, type JourneyDest } from './state.ts';
import {
  clear, frequent, isOn, list as historyList, matching, recent, record, remove, samePlace,
  type HistoryEntry, type HistoryFilter, type HistoryPlace,
} from '../search-history.ts';
import { mk } from '../dom.ts';

const RECENT = 4, FREQUENT = 3, TYPED = 2;
const TRIP_ICON: SearchIcon = {
  color: 'var(--navy)', svg: '<circle cx="6" cy="18" r="2.2"/><circle cx="18" cy="6" r="2.2"/><path d="M8.2 18H15a3 3 0 0 0 0-6H9a3 3 0 0 1 0-6h6.8"/>',
};
const CLOCK_ICON: SearchIcon = { color: 'var(--pressed)', fg: 'var(--bar-secondary)', svg: '<circle cx="12" cy="12" r="8.5"/><path d="M12 7.5V12l3 2"/>' };
const X_SVG = '<svg viewBox="0 0 24 24" aria-hidden="true"><path d="M7 7l10 10M17 7L7 17"/></svg>';
const words = (s: string) => mk('span', null, s);

const historyPlace = (d: JourneyDest & Partial<Pick<SearchResult, 'subtitle' | 'kind'>>): HistoryPlace | null =>
  (!d.origin || d.origin === 'pin' || !d.title ? null
    : { title: d.title, sub: d.subtitle || '', kind: d.kind || 'other', origin: d.origin, ll: [d.lngLat[0], d.lngLat[1]], ...(d.kanteId ? { kanteId: d.kanteId } : {}) });

export function rememberTrip() {
  const from = searchState.tripStart && historyPlace(searchState.tripStart), to = journey.dest && historyPlace(journey.dest);
  if (from && to && !samePlace(from, to)) record({ k: 'j', from, to });
}
export function rememberChoice(r: SearchResult) {
  rememberPlace(r);
  rememberTrip();
}
export function rememberPlace(r: SearchResult) {
  const p = historyPlace(r);
  if (p) record({ k: 'p', p });
}
export const rememberCategory = (c: SearchCategory) =>
  record(c.query && c.key.startsWith('q:') ? { k: 'c', key: c.key, label: c.label, query: c.query } : { k: 'c', key: c.key, label: c.label });

const asResult = (p: HistoryPlace): SearchResult => ({
  title: p.title, subtitle: p.sub, kind: p.kind as SearchKind, origin: p.origin as SearchOrigin,
  lngLat: [p.ll[0], p.ll[1]], ...(p.kanteId ? { kanteId: p.kanteId } : {}),
});

function open(e: HistoryEntry, field: TripField) {
  if (!isOn() || !historyList().some((x) => x.id === e.id)) return render();
  if (e.k === 'p') {
    const r = asResult(e.p);
    if (field === 'to' && isPlaceResult(r) && !settingRole()) {
      clearTimeout(searchState.debounce);
      const id = ++searchState.reqId;
      list.classList.remove('open');
      blurSearch();
      loadPlaceSheet().then((mod) => { if (mod && id === searchState.reqId) mod.showPlace(r); });
    } else choose(r, field);
  } else if (e.k === 'j') chooseTrip(asResult(e.from), asResult(e.to));
  else {
    const c = categoryFromHistory(e.key, e.label, e.query);
    if (c) enterCategory(c);
    else {
      remove(e.id);
      render();
    }
  }
}

const filterFor = (field: TripField): HistoryFilter => {
  const unsaved = notSaved();
  return (e) => (e.k === 'p' ? unsaved(e) : !settingRole() && field === 'to' && (e.k === 'j' || (e.k === 'c' && !journey.dest)));
};
const iconOf = (e: HistoryEntry): SearchIcon =>
  (e.k === 'p' ? (Object.hasOwn(KIND, e.p.kind) && KIND[e.p.kind as SearchKind]) || KIND.other
    : e.k === 'j' ? TRIP_ICON : categoryFromHistory(e.key, e.label, e.query)?.icon || KIND.other);

function row(e: HistoryEntry, field: TripField, icon = iconOf(e), typed = false) {
  const title = e.k === 'p' ? [e.p.title] : e.k === 'j' ? [`${e.from.title} → ${e.to.title}`] : [words(e.label)];
  let sub: (Node | string)[];
  if (e.k === 'p') {
    const tmp = mk('div');
    fillSubtitle(tmp, { subtitle: e.p.sub, kind: e.p.kind, origin: e.p.origin });
    sub = [...tmp.childNodes];
  } else sub = [words(e.k === 'j' ? 'Trip' : 'Category')];
  const del = () => {
    remove(e.id);
    render();
  };
  return listRow(icon, title, sub, () => open(e, field), del, 'Remove from history', typed && e.k === 'p' ? fillButton(e.p.title, e.p.kind, e.p.sub) : null);
}

export function listRow(
  icon: SearchIcon, title: (Node | string)[], sub: (Node | string)[],
  onOpen: () => void, onDel: () => void, delLabel: string, extra?: HTMLElement | null,
) {
  const li = mk('li', 'hist'), main = mk('div', 'hist-main'), ic = mk('div', 'icon'), text = mk('div', 'text'), t = mk('div', 'title'), s = mk('div', 'subtitle');
  li.setAttribute('role', 'none');
  main.setAttribute('role', 'option');
  ic.style.background = icon.color;
  if (icon.fg) ic.style.color = icon.fg;
  ic.innerHTML = `<svg viewBox="0 0 24 24" aria-hidden="true">${icon.svg}</svg>`;
  t.append(...title);
  s.append(...sub);
  text.append(t, s);
  main.append(ic, text);
  onTap(main, onOpen);
  const del = Object.assign(mk('button', 'hist-del'), { type: 'button', tabIndex: -1, innerHTML: X_SVG });
  del.setAttribute('aria-label', delLabel);
  onTap(del, onDel);
  li.append(...(extra ? [main, del, extra] : [main, del]));
  return li;
}

export function head(title: string, withClear: boolean) {
  const li = mk('li', 'hist-head');
  li.append(words(title));
  if (withClear) {
    const b = Object.assign(mk('button', 'hist-clear', 'Clear'), { type: 'button', tabIndex: -1 });
    let armed = 0;
    onTap(b, () => {
      if (armed) {
        clearTimeout(armed);
        clear();
        return render();
      }
      b.textContent = 'Clear recent searches?';
      b.classList.add('armed');
      armed = setTimeout(() => {
        armed = 0;
        b.textContent = 'Clear';
        b.classList.remove('armed');
      }, 4000);
    });
    li.append(b);
  }
  return li;
}

export function renderHistory(field: TripField): boolean {
  const filter = filterFor(field), rec = recent(RECENT, filter);
  if (!rec.length) return false;
  const freq = frequent(FREQUENT, rec, filter);
  list.append(head('Recent', true), ...rec.map((e) => row(e, field)));
  if (freq.length) list.append(head('Frequent', false), ...freq.map((e) => row(e, field)));
  list.classList.add('open');
  list.scrollTop = 0;
  return true;
}

function typedEntries(field: TripField) {
  const text = inputs[field].value.trim();
  if (!text) return [];
  const inResults = (p: HistoryPlace) => searchState.results.some((r) => samePlace(p, { title: r.title, ll: r.lngLat, kanteId: r.kanteId, origin: r.origin }));
  const named = field === 'to' ? categoryForText(text) : null;
  return matching(text, Infinity, filterFor(field))
    .filter((e) => !(e.k === 'p' && inResults(e.p)) && !(e.k === 'c' && named && e.key === named.key) && !(e.k === 'j' && searchState.tripStart))
    .slice(0, TYPED);
}

let typedTop: { open: () => void; field: TripField; li: HTMLElement } | null = null;
export function renderTypedHistory(): boolean {
  const field = searchState.field;
  typedTop = null;
  for (const s of typedSavedRows(field)) {
    typedTop ||= { open: s.open, field, li: s.li };
    list.appendChild(s.li);
  }
  for (const e of typedEntries(field)) {
    const li = row(e, field, CLOCK_ICON, true);
    typedTop ||= { open: () => open(e, field), field, li };
    list.appendChild(li);
  }
  return !!typedTop;
}
export function pickTypedHistory(): boolean {
  if (!typedTop || !typedTop.li.isConnected || !list.classList.contains('open') || typedTop.field !== searchState.field) return false;
  typedTop.open();
  return true;
}
export function openRecent(id: string): boolean {
  const e = isOn() ? historyList().find((x) => x.id === id) : undefined;
  if (!e || (e.k !== 'p' && e.k !== 'j')) return false;
  if (e.k === 'p') {
    startHere();
    choose(asResult(e.p), 'to');
  } else chooseTrip(asResult(e.from), asResult(e.to));
  return true;
}
