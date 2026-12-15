// ---- Your saved places (src/saved-places.ts) in the search and in Settings: Home, Work and the places you star ----
// Nothing typed: one row of shortcuts above "Recent" (Home and Work offer to be set until they are). While typing:
// those the text matches, on top. A star beside each result and on a place's card. Settings › Saved places: all of
// them, to rename, change and remove. "Set home" puts the search in a mode where the place picked (or a spot tapped
// on the map) becomes Home instead of an end of the trip; it lasts while the search box has the focus.
// search-pins.ts render() calls the render functions; choose() in trip-ends.ts asks saveChoice() first.
import { KIND, inputs, isPlaceResult, list } from './search.ts';
import { fillSubtitle, loadPlaceSheet, onTap, render } from './search-pins.ts';
import { blurSearch, choose, closeSearch, setField, startHere } from './trip-ends.ts';
import { armMapPick } from './pins.ts';
import { uncoverSearch } from './sheet.ts';
import { searchState } from './state.ts';
import { showToast } from '../toast.ts';
import { PlaceSearch } from '../places.ts';
import { SETTINGS } from '../settings.ts';
import { MAX_FAVS, SAVED_PLACES, label } from '../saved-places.ts';
import type { HistoryPlace } from '../search-history.ts';
import type { SavedPlace, SavedRole } from '../saved-places.ts';
import type { SearchIcon, SearchKind, SearchOrigin, SearchResult, TripField } from './search.ts';

const TYPED = 2;
type Role = 'home' | 'work';
const ROLE_NAME: Record<Role, string> = { home: 'Home', work: 'Work' };
const ICON: Record<SavedRole, SearchIcon> = {
  home: { color: 'var(--navy)', svg: '<path d="M4 11.5L12 5l8 6.5M6.5 9.5V19h11V9.5M10 19v-5h4v5"/>' },
  work: { color: 'var(--navy)', svg: '<rect x="3.5" y="7.5" width="17" height="12" rx="2"/><path d="M9 7.5V5.5h6v2M3.5 12.5h17"/>' },
  fav: { color: 'var(--sun)', fg: '#344D77', svg: '<path d="M12 4l2.4 5 5.3.6-4 3.7 1.1 5.3L12 16l-4.8 2.6 1.1-5.3-4-3.7 5.3-.6z"/>' },
};
const STAR_SVG = '<svg viewBox="0 0 24 24" aria-hidden="true"><path d="M12 4l2.4 5 5.3.6-4 3.7 1.1 5.3L12 16l-4.8 2.6 1.1-5.3-4-3.7 5.3-.6z"/></svg>';
const svgOf = (icon: SearchIcon) => `<svg viewBox="0 0 24 24" aria-hidden="true">${icon.svg}</svg>`; // our own icons only

// ---- Places as they are kept, and back ----
/** A result, a place's card or a spot on the map as a saved place keeps it; null for what has no source (your location). */
function placeOf(r: Pick<SearchResult, 'title' | 'lngLat'> & Partial<Pick<SearchResult, 'subtitle' | 'kind' | 'origin' | 'kanteId'>>): HistoryPlace | null {
  if (!r.origin || !r.title) return null;
  const p: HistoryPlace = { title: r.title, sub: r.subtitle || '', kind: r.kind || 'other', origin: r.origin, ll: [r.lngLat[0], r.lngLat[1]] };
  if (r.kanteId) p.kanteId = r.kanteId;
  return p;
}
// By its own name, as it was saved (the search history keeps the place, not the name you gave it)
const asResult = (e: SavedPlace): SearchResult => ({ title: e.p.title, subtitle: e.p.sub,
  kind: (Object.hasOwn(KIND, e.p.kind) ? e.p.kind : 'other') as SearchKind, origin: e.p.origin as SearchOrigin,
  lngLat: [e.p.ll[0], e.p.ll[1]], ...(e.p.kanteId ? { kanteId: e.p.kanteId } : {}) });

// Something changed: what shows them follows (this tab; another tab: the storage event in start())
function changed(settings = true) {
  if (settings) renderSettings();
  if (list.classList.contains('open') && !inputs[searchState.field].value.trim()) render();
}
/** Picking a saved place: Home and Work are planned at once, from where you are; a starred one as picking it in the
 *  list (where to: a place's card, Directions are on it; else planned at once). */
function use(e: SavedPlace, field: TripField) {
  if (!SAVED_PLACES.list().some((x) => x.id === e.id)) { render(); return; } // removed in another tab meanwhile
  const r = asResult(e);
  if (e.role === 'fav' && field === 'to' && isPlaceResult(r)) {
    clearTimeout(searchState.debounce);
    const id = ++searchState.reqId;
    list.classList.remove('open');
    blurSearch();
    loadPlaceSheet().then((mod) => { if (mod && id === searchState.reqId) mod.showPlace(r); });
  } else choose(r, field);
}

// ---- "Set home": the next place picked becomes Home ----
let setting: { role: Role; field: TripField; placeholder: string } | null = null;
/** 'home' or 'work' while the search is choosing one (picks are then not trip ends), else null. */
export const settingRole = (): Role | null => setting?.role ?? null;
function startSetting(role: Role, field: TripField) {
  endSetting();
  setting = { role, field, placeholder: inputs[field].placeholder };
  searchState.field = field;
  inputs[field].placeholder = role === 'home' ? 'Search for your home' : 'Search for your work';
  render();
}
/** The search box lost the focus, or the place is chosen: back to planning trips. */
export function endSetting() {
  if (!setting) return;
  inputs[setting.field].placeholder = setting.placeholder;
  setting = null;
}
/** Saves `r` as Home or Work. */
export function saveAs(role: Role, r: Parameters<typeof placeOf>[0]) {
  const p = placeOf(r);
  const was = p && SAVED_PLACES.find(p); // your other one: it moves (one place, one entry), and you are told
  const ok = !!p && SAVED_PLACES.setRole(role, p);
  const other = was && was.role !== role && was.role !== 'fav' ? was.role : null;
  showToast(!ok ? `${ROLE_NAME[role]} could not be saved on this device.`
    : other ? `${ROLE_NAME[role]} saved. It is no longer your ${other === 'home' ? 'home' : 'work'}.` : `${ROLE_NAME[role]} saved`);
  changed();
}
/** choose() asks first: while setting Home or Work, the pick is saved instead (true: done, no trip). */
export function saveChoice(r: SearchResult): boolean {
  if (!setting) return false;
  const { role, field } = setting;
  endSetting();
  setField(field, ''); // not a trip end: the box goes back to what it was (its blur puts back the end it stands for)
  closeSearch();
  saveAs(role, r);
  return true;
}
function pickOnMap() {
  if (!setting) return;
  const role = setting.role;
  endSetting();
  closeSearch();
  armMapPick(role === 'home' ? 'Tap the map to set your home' : 'Tap the map to set your work', async (ll) => {
    const hit = await PlaceSearch.reverse(ll).catch(() => null); // "Kramgasse 12", when it is known
    saveAs(role, { title: hit?.title || 'Dropped pin', subtitle: '', kind: 'address', origin: 'pin', lngLat: ll });
  });
}

// ---- Drawing ----
/** Words of the app's own (not a name): in a span of their own, so the page's translation reaches them. */
const words = (s: string) => { const span = document.createElement('span'); span.textContent = s; return span; };
const name = (s: string) => { const span = words(s); span.translate = false; return span; };
function chip(icon: SearchIcon, text: HTMLElement, fn: () => void, ghost = false) {
  const b = document.createElement('button');
  b.type = 'button';
  b.className = ghost ? 'cat-chip saved-chip ghost' : 'cat-chip saved-chip';
  b.tabIndex = -1; // worked from the search box (focus on it would close the list)
  const ic = document.createElement('span');
  ic.className = 'cat-icon';
  ic.style.background = ghost ? 'var(--bar-secondary)' : icon.color;
  if (icon.fg && !ghost) ic.style.color = icon.fg;
  ic.innerHTML = svgOf(icon);
  b.append(ic, text);
  onTap(b, fn);
  return b;
}
/** Nothing typed: Home, Work and the starred places as one row of chips; while setting one, what to do instead. */
export function renderShortcuts(field: TripField) {
  list.classList.add('open');
  list.scrollTop = 0;
  if (setting) { renderSettingHead(); return; }
  const li = document.createElement('li');
  li.className = 'saved-row';
  li.setAttribute('role', 'none');
  li.append(shortcuts(field));
  list.appendChild(li);
}

/** The same destinations on the home sheet and in search. Home has no field to hold keyboard focus. */
export function shortcuts(field: TripField, home = false) {
  const saved = SAVED_PLACES.list();
  const row = document.createElement('div');
  row.className = 'saved-chips';
  for (const role of ['home', 'work'] as const) {
    const e = saved.find((x) => x.role === role);
    row.append(e ? chip(ICON[role], words(ROLE_NAME[role]), () => use(e, field))
      : chip(ICON[role], words(role === 'home' ? 'Set home' : 'Set work'), () => home ? openShortcut(role) : startSetting(role, field), true));
  }
  for (const e of saved) if (e.role === 'fav') row.append(chip(ICON.fav, name(label(e)), () => use(e, field)));
  if (home) for (const b of row.querySelectorAll('button')) b.tabIndex = 0;
  return row;
}
function renderSettingHead() {
  const s = setting!;
  const head = document.createElement('li');
  head.className = 'hist-head';
  head.append(words(s.role === 'home' ? 'Set your home' : 'Set your work'));
  const cancel = document.createElement('button');
  cancel.type = 'button';
  cancel.className = 'hist-clear';
  cancel.textContent = 'Cancel';
  cancel.tabIndex = -1;
  onTap(cancel, () => { endSetting(); render(); });
  head.append(cancel);
  const onMap = document.createElement('li');
  onMap.className = 'on-map';
  onMap.setAttribute('role', 'option');
  onMap.innerHTML = '<svg viewBox="0 0 24 24" aria-hidden="true"><path d="M12 21s-6.5-6-6.5-11a6.5 6.5 0 0 1 13 0c0 5-6.5 11-6.5 11z"/><circle cx="12" cy="10" r="2.3"/></svg>';
  onMap.append('Pick a spot on the map');
  onTap(onMap, pickOnMap);
  list.append(head, onMap);
}
/** While typing: the saved places the text matches and the results do not already have, for search-history-ui.ts
 *  to draw on top (none while setting Home or Work). */
export function typedSavedRows(field: TripField): { li: HTMLElement; open: () => void }[] {
  const text = inputs[field].value.trim();
  if (!text || setting) return [];
  const inResults = (e: SavedPlace) => searchState.results.some((r) => SAVED_PLACES.find({ title: r.title, ll: r.lngLat, kanteId: r.kanteId, origin: r.origin })?.id === e.id);
  return SAVED_PLACES.matching(text, Infinity).filter((e) => !inResults(e)).slice(0, TYPED).map((e) => {
    const li = document.createElement('li');
    li.setAttribute('role', 'option');
    const ic = document.createElement('div');
    ic.className = 'icon';
    ic.style.background = ICON[e.role].color;
    if (ICON[e.role].fg) ic.style.color = ICON[e.role].fg!;
    ic.innerHTML = svgOf(ICON[e.role]);
    const box = document.createElement('div');
    box.className = 'text';
    const t = document.createElement('div');
    t.className = 'title';
    const s = document.createElement('div');
    s.className = 'subtitle';
    if (e.role === 'fav') {
      t.textContent = label(e);
      if (e.name) s.textContent = e.p.title;
      else fillSubtitle(s, { subtitle: e.p.sub, kind: e.p.kind, origin: e.p.origin });
    }
    else { t.append(words(ROLE_NAME[e.role])); s.textContent = e.p.title; }
    box.append(t, s);
    li.append(ic, box);
    const open = () => use(e, field);
    onTap(li, open);
    return { li, open };
  });
}

// ---- The star: beside a result, and on a place's card ----
function toggleStar(r: SearchResult) {
  const p = placeOf(r);
  if (!p) return;
  const e = SAVED_PLACES.find(p);
  if (e && e.role === 'fav') { if (!SAVED_PLACES.remove(e.id)) showToast('Could not change your saved places on this device.'); }
  else if (!e && !SAVED_PLACES.addFav(p)) {
    showToast(SAVED_PLACES.list().filter((x) => x.role === 'fav').length >= MAX_FAVS ? `You can star up to ${MAX_FAVS} places. Remove one in Settings.`
      : 'Could not change your saved places on this device.');
  }
  renderSettings();
}
// The star as it is now: starred, Home or Work (its own icon, nothing to tap: change those in Settings), or not
function paintStar(b: HTMLButtonElement, r: SearchResult, withText: boolean) {
  const p = placeOf(r);
  const e = p && SAVED_PLACES.find(p);
  const role = e ? e.role : null;
  b.classList.toggle('on', !!e);
  b.disabled = role === 'home' || role === 'work';
  b.setAttribute('aria-pressed', String(role === 'fav'));
  b.innerHTML = role === 'home' || role === 'work' ? svgOf(ICON[role]) : STAR_SVG;
  const text = role === 'home' || role === 'work' ? ROLE_NAME[role] : role ? 'Saved' : 'Save';
  if (withText) { const sp = document.createElement('span'); sp.textContent = text; b.append(sp); }
  b.setAttribute('aria-label', role === 'fav' ? 'Remove from saved places' : role ? `Saved as ${ROLE_NAME[role]}` : 'Save this place');
}
/** The star beside a result row (null: nothing to save, or while setting Home or Work). Beside the row, not in it:
 *  a tap on it must not also pick the result. */
export function starButton(r: SearchResult): HTMLButtonElement | null {
  if (setting || !placeOf(r) || r.origin === 'pin') return null;
  const b = document.createElement('button');
  b.type = 'button';
  b.className = 'row-star';
  b.tabIndex = -1;
  paintStar(b, r, false);
  for (const ev of ['touchstart', 'touchend', 'click']) b.addEventListener(ev, (e) => e.stopPropagation());
  onTap(b, () => { toggleStar(r); paintStar(b, r, false); });
  return b;
}
/** "Save" on a place's card (place-sheet.ts), as its other actions. */
export function cardSaveButton(r: SearchResult): HTMLButtonElement | null {
  if (!placeOf(r)) return null;
  const b = document.createElement('button');
  b.type = 'button';
  b.className = 'ps-action ps-save';
  paintStar(b, r, true);
  b.addEventListener('click', () => { toggleStar(r); paintStar(b, r, true); });
  return b;
}

// ---- Settings › Saved places ----
const setList = document.getElementById('savedPlacesList')!;
const setStatus = document.getElementById('savedPlacesStatus')!;
let setAfterClose: Role | null = null;
function setBtn(text: string, fn: () => void) {
  const b = document.createElement('button');
  b.type = 'button';
  b.className = 'set-mini';
  b.textContent = text;
  b.addEventListener('click', fn);
  return b;
}
function status(ok: boolean) {
  setStatus.hidden = ok;
  if (!ok) setStatus.textContent = 'Could not change your saved places on this device.';
}
let savedIds = 0;
function settingsRow(role: SavedRole, e: SavedPlace | null) {
  const row = document.createElement('div');
  row.className = 'set-row saved-place';
  const ic = document.createElement('span');
  ic.className = 'set-ic';
  ic.style.setProperty('--c', ICON[role].color);
  if (ICON[role].fg) ic.style.setProperty('--f', ICON[role].fg!);
  ic.setAttribute('aria-hidden', 'true');
  ic.innerHTML = svgOf(ICON[role]);
  const text = document.createElement('span');
  text.className = 'set-text';
  const b = document.createElement('b'), small = document.createElement('small');
  if (role === 'fav') favText(e!, b, small);
  else {
    b.textContent = ROLE_NAME[role];
    small.append(e ? name(e.p.title) : words('Not set'));
  }
  text.append(b, small);
  row.append(ic, text);
  // "Set", "Change", "Remove": of which place, in the button's own name for a screen reader ("Set Home", "Remove
  // Coop"), not in a description it says last, after a pause (by reference: the name is not copied into a label)
  b.id = `savedName${++savedIds}`;
  const of = (btn: HTMLButtonElement) => {
    btn.id = `savedBtn${++savedIds}`;
    btn.setAttribute('aria-labelledby', `${btn.id} ${b.id}`);
    return btn;
  };
  // (the buttons together: where the name would be cut to a few letters beside them, they go under it, at the right)
  const acts = document.createElement('span');
  acts.className = 'saved-acts';
  if (role !== 'fav') {
    const r = role;
    acts.append(of(setBtn(e ? 'Change' : 'Set', () => { setAfterClose = r; SETTINGS.close(); })));
  } else {
    const rename = of(setBtn('Rename', () => renameInPlace(e!, b, small, rename)));
    acts.append(rename);
  }
  if (e) acts.append(of(setBtn('Remove', () => {
    if (!window.confirm('Remove this saved place?')) return; // (no way back but searching it again)
    status(SAVED_PLACES.remove(e.id));
    changed();
  })));
  row.append(acts);
  return row;
}
// A starred place: the name you gave it, and below its own name (or, with none given, where it is)
function favText(e: SavedPlace, b: HTMLElement, small: HTMLElement) {
  b.replaceChildren(name(label(e)));
  const sub = e.name ? e.p.title : e.p.sub;
  small.replaceChildren(...(sub ? [name(sub)] : []));
  small.hidden = !sub;
}
// Rename: the name becomes a text field where it is; Enter or leaving it keeps the name, Escape does not, and an
// empty one gives the place its own name back
function renameInPlace(row: SavedPlace, b: HTMLElement, small: HTMLElement, btn: HTMLButtonElement) {
  const e = SAVED_PLACES.list().find((x) => x.id === row.id); // as it is now (renamed since the row was drawn?)
  if (!e) { changed(); return; }
  const input = document.createElement('input');
  input.className = 'saved-rename';
  input.value = label(e);
  input.maxLength = 60;
  input.enterKeyHint = 'done';
  input.setAttribute('aria-label', 'New name'); // not the place's name: aria-labels go to the page's translation
  let done = false;
  const finish = (keep: boolean) => {
    if (done) return;
    done = true;
    if (keep) status(SAVED_PLACES.rename(e.id, input.value));
    // only this row's name changes: the list drawn anew would lose a tap on another of its buttons, which blurs this
    favText(SAVED_PLACES.list().find((x) => x.id === e.id) || e, b, small);
    btn.hidden = false;
    changed(false);
  };
  input.addEventListener('keydown', (ev) => {
    if (ev.key === 'Enter') { ev.preventDefault(); finish(true); }
    else if (ev.key === 'Escape') { ev.preventDefault(); ev.stopPropagation(); finish(false); } // not Settings' Escape
  });
  input.addEventListener('blur', () => finish(true));
  btn.hidden = true;
  b.replaceChildren(input);
  input.focus();
  input.select();
}
/** Settings › Saved places: Home and Work (set or not), then the starred places. */
export function renderSettings() {
  const saved = SAVED_PLACES.list();
  setList.replaceChildren(settingsRow('home', saved.find((e) => e.role === 'home') || null),
    settingsRow('work', saved.find((e) => e.role === 'work') || null),
    ...saved.filter((e) => e.role === 'fav').map((e) => settingsRow('fav', e)));
}

/** What this part of the page does when it starts (main.ts calls it, in the order the parts start). */
// ---- A shortcut on the app's icon (a long press on it: "Home", "Work"; manifest.webmanifest, and the Android app's
//      own): the address '#go=home' or '#go=work'. The trip there from where you are, as the chip in the search
//      plans it; or, while that place is not set, the search for it ("Set home"). main.ts reads it as the layers
//      read an address (src/layers.ts): as the page starts, and when the address changes while it is open (the app
//      already open when the shortcut is pressed). It opens no layer, so the address is written without it. ----
/** The role a shortcut's address names, or null. */
export function shortcutOf(hash: string): Role | null {
  const m = /^#go=(home|work)$/.exec(hash);
  return m ? (m[1] as Role) : null;
}
/** What the shortcut for `role` opens, once the map is there. */
export function openShortcut(role: Role) {
  const e = SAVED_PLACES.get(role);
  if (e) { startHere(); use(e, 'to'); return; } // (from where you are, not a start picked before)
  setField('to', '');
  startSetting(role, 'to');
  uncoverSearch();
  inputs.to.focus(); // its focus handler draws the list, which is now the one for setting it
}

export function start() {
  renderSettings();
  // "Set" or "Change" in Settings: once the page has closed, the search for it
  SETTINGS.onClose(() => {
    const role = setAfterClose;
    setAfterClose = null;
    if (!role) return;
    setField('to', '');
    startSetting(role, 'to');
    uncoverSearch();
    inputs.to.focus(); // its focus handler draws the list, which is now the one for setting it
  });
  // saved, renamed or removed in another tab: this one follows (its own changes draw what they change themselves)
  SAVED_PLACES.KEY.onChange((elsewhere) => { if (elsewhere) changed(); });
}
