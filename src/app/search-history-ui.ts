// ---- Your searches in the search list: "Recent" and "Frequent" when nothing is typed, and the ones the text matches
//      while typing (above the results, so Enter opens what is on top). What is kept and how it is ranked:
//      search-history.ts. search-pins.ts render() calls the two render functions; choosing a result, a category or
//      a trip calls the remember functions. ----
import { KIND, inputs, isPlaceResult, list, type SearchIcon, type SearchKind, type SearchOrigin, type SearchResult, type TripField } from './search.ts';
import { fillButton, fillSubtitle, loadPlaceSheet, onTap, render } from './search-pins.ts';
import { blurSearch, choose, chooseTrip, startHere } from './trip-ends.ts';
import { categoryForText, categoryFromHistory, enterCategory, type SearchCategory } from './categories.ts';
import { settingRole, typedSavedRows } from './saved-places-ui.ts';
import { notSaved } from '../saved-places.ts';
import { journey, searchState, type JourneyDest } from './state.ts';
import { clear, frequent, isOn, list as historyList, matching, recent, record, remove, samePlace, type HistoryEntry, type HistoryFilter, type HistoryPlace } from '../search-history.ts';

const RECENT = 4, FREQUENT = 3, TYPED = 2;

// ---- Remembering ----
/** A searched place as the history keeps it; null for what was not searched for (a pin, your location, a place
 *  tapped on the map). */
function historyPlace(d: JourneyDest & Partial<Pick<SearchResult, 'subtitle' | 'kind'>>): HistoryPlace | null {
  if (!d.origin || d.origin === 'pin' || !d.title) return null;
  const p: HistoryPlace = { title: d.title, sub: d.subtitle || '', kind: d.kind || 'other', origin: d.origin, ll: [d.lngLat[0], d.lngLat[1]] };
  if (d.kanteId) p.kanteId = d.kanteId;
  return p;
}
/** The trip on show, when both its ends are places you searched for. */
export function rememberTrip() {
  const from = searchState.tripStart && historyPlace(searchState.tripStart), to = journey.dest && historyPlace(journey.dest);
  if (from && to && !samePlace(from, to)) record({ k: 'j', from, to });
}
/** A result picked for either end of the trip, and the trip if both ends are now places you searched for. */
export function rememberChoice(r: SearchResult) {
  const p = historyPlace(r);
  if (p) record({ k: 'p', p });
  rememberTrip();
}
/** A place whose card was opened (place-sheet.ts), without planning a trip to it. */
export function rememberPlace(r: SearchResult) {
  const p = historyPlace(r);
  if (p) record({ k: 'p', p });
}
export function rememberCategory(c: SearchCategory) {
  record(c.query && c.key.startsWith('q:') ? { k: 'c', key: c.key, label: c.label, query: c.query } : { k: 'c', key: c.key, label: c.label });
}

// ---- Opening one again ----
const asResult = (p: HistoryPlace): SearchResult => ({ title: p.title, subtitle: p.sub, kind: p.kind as SearchKind,
  origin: p.origin as SearchOrigin, lngLat: [p.ll[0], p.ll[1]], ...(p.kanteId ? { kanteId: p.kanteId } : {}) });
function open(e: HistoryEntry, field: TripField) {
  // still kept? (cleared or switched off in another tab since the row was drawn)
  if (!isOn() || !historyList().some((x) => x.id === e.id)) { render(); return; }
  if (e.k === 'p') {
    const r = asResult(e.p);
    // a place where to: its card again, as picking it in the list does (Directions are on it); else planned at once
    // (and while setting Home or Work, saved: choose() in trip-ends.ts)
    if (field === 'to' && isPlaceResult(r) && !settingRole()) {
      clearTimeout(searchState.debounce);
      const id = ++searchState.reqId;
      list.classList.remove('open');
      blurSearch();
      loadPlaceSheet().then((mod) => { if (mod && id === searchState.reqId) mod.showPlace(r); });
    } else choose(r, field);
  }
  else if (e.k === 'j') chooseTrip(asResult(e.from), asResult(e.to));
  else {
    const c = categoryFromHistory(e.key, e.label, e.query);
    if (c) enterCategory(c);
    else { remove(e.id); render(); } // a category this version no longer has
  }
}

// Where the trip starts takes only places; where it goes also trips, and categories while no trip is on show (a
// category's places are not on the map during one). Setting Home or Work: places only. A saved place is not here
// too: it is offered above, with the saved ones (saved-places-ui.ts).
const filterFor = (field: TripField): HistoryFilter => {
  const unsaved = notSaved();
  return (e) => e.k === 'p' ? unsaved(e) : !settingRole() && field === 'to' && (e.k === 'j' || (e.k === 'c' && !journey.dest));
};

// ---- Drawing ----
const TRIP_ICON: SearchIcon = { color: 'var(--navy)', svg: '<circle cx="6" cy="18" r="2.2"/><circle cx="18" cy="6" r="2.2"/><path d="M8.2 18H15a3 3 0 0 0 0-6H9a3 3 0 0 1 0-6h6.8"/>' };
const CLOCK_ICON: SearchIcon = { color: 'var(--pressed)', fg: 'var(--bar-secondary)', svg: '<circle cx="12" cy="12" r="8.5"/><path d="M12 7.5V12l3 2"/>' };
const X_SVG = '<svg viewBox="0 0 24 24" aria-hidden="true"><path d="M7 7l10 10M17 7L7 17"/></svg>';
function iconOf(e: HistoryEntry): SearchIcon {
  if (e.k === 'p') return (Object.hasOwn(KIND, e.p.kind) && KIND[e.p.kind as SearchKind]) || KIND.other;
  if (e.k === 'j') return TRIP_ICON;
  return categoryFromHistory(e.key, e.label, e.query)?.icon || KIND.other;
}
/** Words of the app's own (not a name): in a span of their own, so the page's translation reaches them. */
const words = (s: string) => { const span = document.createElement('span'); span.textContent = s; return span; };
/** typed: drawn while typing, where a place's row also has ↖ to put its name in the box (search-pins.ts). */
function row(e: HistoryEntry, field: TripField, icon = iconOf(e), typed = false) {
  const title = e.k === 'p' ? [e.p.title] : e.k === 'j' ? [`${e.from.title} → ${e.to.title}`] : [words(e.label)];
  let sub: (Node | string)[];
  if (e.k === 'p') {
    const tmp = document.createElement('div');
    fillSubtitle(tmp, { subtitle: e.p.sub, kind: e.p.kind, origin: e.p.origin });
    sub = [...tmp.childNodes];
  } else sub = [words(e.k === 'j' ? 'Trip' : 'Category')];
  // ↖ at the row's right edge, where it is on every other row (search-pins.ts); × beside it
  return listRow(icon, title, sub, () => open(e, field), () => { remove(e.id); render(); }, 'Remove from history',
    typed && e.k === 'p' ? fillButton(e.p.title, e.p.kind, e.p.sub) : null);
}
/** A row of the list with × beside it: one of your searches, or a saved journey (saved-journeys-ui.ts). */
export function listRow(icon: SearchIcon, title: (Node | string)[], sub: (Node | string)[], open: () => void, onDel: () => void, delLabel: string, extra?: HTMLElement | null) {
  const li = document.createElement('li');
  li.className = 'hist';
  li.setAttribute('role', 'none');
  const main = document.createElement('div');
  main.className = 'hist-main';
  main.setAttribute('role', 'option');
  const ic = document.createElement('div');
  ic.className = 'icon';
  ic.style.background = icon.color;
  if (icon.fg) ic.style.color = icon.fg;
  ic.innerHTML = `<svg viewBox="0 0 24 24" aria-hidden="true">${icon.svg}</svg>`; // our own icons only, never stored ones
  const text = document.createElement('div');
  text.className = 'text';
  const t = document.createElement('div');
  t.className = 'title';
  const s = document.createElement('div');
  s.className = 'subtitle';
  t.append(...title);
  s.append(...sub);
  text.append(t, s);
  main.append(ic, text);
  onTap(main, open);
  // beside the row, not in it: a tap on it must not also open the entry
  const del = document.createElement('button');
  del.type = 'button';
  del.className = 'hist-del';
  del.setAttribute('aria-label', delLabel);
  del.tabIndex = -1; // as the rows: worked from the search box (focus on it would close the list)
  del.innerHTML = X_SVG;
  onTap(del, onDel);
  if (extra) li.append(main, del, extra);
  else li.append(main, del);
  return li;
}
export function head(title: string, withClear: boolean) {
  const li = document.createElement('li');
  li.className = 'hist-head';
  li.append(words(title));
  if (withClear) {
    // twice to clear: once by mistake does nothing
    const b = document.createElement('button');
    b.type = 'button';
    b.className = 'hist-clear';
    b.textContent = 'Clear';
    b.tabIndex = -1;
    let armed = 0;
    onTap(b, () => {
      if (armed) { clearTimeout(armed); clear(); render(); return; }
      b.textContent = 'Clear recent searches?';
      b.classList.add('armed');
      armed = setTimeout(() => { armed = 0; b.textContent = 'Clear'; b.classList.remove('armed'); }, 4000);
    });
    li.append(b);
  }
  return li;
}

/** Nothing typed: "Recent" and "Frequent". Returns whether there was anything to show (the list is then open). */
export function renderHistory(field: TripField): boolean {
  const filter = filterFor(field);
  const rec = recent(RECENT, filter);
  if (!rec.length) return false;
  const freq = frequent(FREQUENT, rec, filter);
  list.appendChild(head('Recent', true));
  for (const e of rec) list.appendChild(row(e, field));
  if (freq.length) {
    list.appendChild(head('Frequent', false));
    for (const e of freq) list.appendChild(row(e, field));
  }
  list.classList.add('open');
  list.scrollTop = 0;
  return true;
}

// While typing: your searches the text matches, those the list does not already have (a place among the results,
// the category the text names)
function typedEntries(field: TripField) {
  const text = inputs[field].value.trim();
  if (!text) return [];
  const inResults = (p: HistoryPlace) => searchState.results.some((r) => samePlace(p, { title: r.title, ll: r.lngLat, kanteId: r.kanteId, origin: r.origin }));
  const named = field === 'to' ? categoryForText(text) : null;
  // not a trip once you have picked where to start: Enter would replace your start with the trip's
  return matching(text, Infinity, filterFor(field))
    .filter((e) => !(e.k === 'p' && inResults(e.p)) && !(e.k === 'c' && named && e.key === named.key) && !(e.k === 'j' && searchState.tripStart))
    .slice(0, TYPED);
}
// The first of them as drawn: Enter opens it, as it is what the list shows on top
let typedTop: { open: () => void; field: TripField; li: HTMLElement } | null = null;
/** While typing: your saved places the text matches (saved-places-ui.ts), then the searches of yours it matches,
 *  marked with a clock, above the results. Returns whether there were any. */
export function renderTypedHistory(): boolean {
  const field = searchState.field;
  typedTop = null;
  if (field === 'via') return false; // (a station only: the engine's, trip-ends.ts setVia())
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
/** Enter: the saved place or search of yours on top of the list, if one is on show. Returns whether one was opened. */
export function pickTypedHistory(): boolean {
  if (!typedTop || !typedTop.li.isConnected || !list.classList.contains('open') || typedTop.field !== searchState.field) return false;
  typedTop.open();
  return true;
}

// ---- A recent place or trip on the Android app's icon (recent-shortcuts.ts): the trip there again, from where you
//      are, as the Home shortcut plans it (not the place's card a row in "Recent" opens: the shortcut says where to). ----
/** Opens the entry with this id; false when it is no longer kept (removed, cleared, or the history switched off). */
export function openRecent(id: string): boolean {
  const e = isOn() ? historyList().find((x) => x.id === id) : undefined;
  if (!e || (e.k !== 'p' && e.k !== 'j')) return false;
  if (e.k === 'p') { startHere(); choose(asResult(e.p), 'to'); }
  else chooseTrip(asResult(e.from), asResult(e.to));
  return true;
}
