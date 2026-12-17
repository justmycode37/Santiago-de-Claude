// Saved places UI (Home, Work, starred places) in search and Settings.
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
const svgOf = (icon: SearchIcon) => `<svg viewBox="0 0 24 24" aria-hidden="true">${icon.svg}</svg>`;

function placeOf(r: Pick<SearchResult, 'title' | 'lngLat'> & Partial<Pick<SearchResult, 'subtitle' | 'kind' | 'origin' | 'kanteId'>>): HistoryPlace | null {
  if (!r.origin || !r.title) return null;
  const p: HistoryPlace = { title: r.title, sub: r.subtitle || '', kind: r.kind || 'other', origin: r.origin, ll: [r.lngLat[0], r.lngLat[1]] };
  if (r.kanteId) p.kanteId = r.kanteId;
  return p;
}

const asResult = (e: SavedPlace): SearchResult => ({
  title: e.p.title,
  subtitle: e.p.sub,
  kind: (Object.hasOwn(KIND, e.p.kind) ? e.p.kind : 'other') as SearchKind,
  origin: e.p.origin as SearchOrigin,
  lngLat: [e.p.ll[0], e.p.ll[1]],
  ...(e.p.kanteId ? { kanteId: e.p.kanteId } : {}),
});

function changed(settings = true) {
  if (settings) renderSettings();
  if (list.classList.contains('open') && !inputs[searchState.field].value.trim()) render();
}

function use(e: SavedPlace, field: TripField) {
  if (!SAVED_PLACES.list().some((x) => x.id === e.id)) {
    render();
    return;
  }
  const r = asResult(e);
  if (e.role === 'fav' && field === 'to' && isPlaceResult(r)) {
    clearTimeout(searchState.debounce);
    const id = ++searchState.reqId;
    list.classList.remove('open');
    blurSearch();
    loadPlaceSheet().then((mod) => { if (mod && id === searchState.reqId) mod.showPlace(r); });
  } else {
    choose(r, field);
  }
}

let setting: { role: Role; field: TripField; placeholder: string } | null = null;
export const settingRole = (): Role | null => setting?.role ?? null;

function startSetting(role: Role, field: TripField) {
  endSetting();
  setting = { role, field, placeholder: inputs[field].placeholder };
  searchState.field = field;
  inputs[field].placeholder = role === 'home' ? 'Search for your home' : 'Search for your work';
  render();
}

export function endSetting() {
  if (!setting) return;
  inputs[setting.field].placeholder = setting.placeholder;
  setting = null;
}

export function saveAs(role: Role, r: Parameters<typeof placeOf>[0]) {
  const p = placeOf(r);
  const was = p && SAVED_PLACES.find(p);
  const ok = !!p && SAVED_PLACES.setRole(role, p);
  const other = was && was.role !== role && was.role !== 'fav' ? was.role : null;
  showToast(!ok
    ? `${ROLE_NAME[role]} could not be saved on this device.`
    : other ? `${ROLE_NAME[role]} saved. It is no longer your ${other === 'home' ? 'home' : 'work'}.` : `${ROLE_NAME[role]} saved`);
  changed();
}

export function saveChoice(r: SearchResult): boolean {
  if (!setting) return false;
  const { role, field } = setting;
  endSetting();
  setField(field, '');
  closeSearch();
  saveAs(role, r);
  return true;
}

function pickOnMap() {
  if (!setting) return;
  const { role } = setting;
  endSetting();
  closeSearch();
  armMapPick(role === 'home' ? 'Tap the map to set your home' : 'Tap the map to set your work', async (ll) => {
    const hit = await PlaceSearch.reverse(ll).catch(() => null);
    saveAs(role, { title: hit?.title || 'Dropped pin', subtitle: '', kind: 'address', origin: 'pin', lngLat: ll });
  });
}

function openRoleSearch(role: Role) {
  setField('to', '');
  startSetting(role, 'to');
  uncoverSearch();
  inputs.to.focus();
}

const el = <K extends keyof HTMLElementTagNameMap>(tag: K, cls?: string, text?: string) => {
  const node = document.createElement(tag);
  if (cls) node.className = cls;
  if (text != null) node.textContent = text;
  return node;
};
const words = (s: string) => el('span', undefined, s);
const name = (s: string) => Object.assign(words(s), { translate: false });

function chip(icon: SearchIcon, text: HTMLElement, fn: () => void, ghost = false) {
  const b = el('button', ghost ? 'cat-chip saved-chip ghost' : 'cat-chip saved-chip');
  b.type = 'button';
  b.tabIndex = -1;
  const ic = el('span', 'cat-icon');
  ic.style.background = ghost ? 'var(--bar-secondary)' : icon.color;
  if (icon.fg && !ghost) ic.style.color = icon.fg;
  ic.innerHTML = svgOf(icon);
  b.append(ic, text);
  onTap(b, fn);
  return b;
}

export function renderShortcuts(field: TripField) {
  list.classList.add('open');
  list.scrollTop = 0;
  if (setting) {
    renderSettingHead();
    return;
  }
  const saved = SAVED_PLACES.list();
  const li = el('li', 'saved-row');
  li.setAttribute('role', 'none');
  const row = el('div', 'saved-chips');
  for (const role of ['home', 'work'] as const) {
    const e = saved.find((x) => x.role === role);
    row.append(e
      ? chip(ICON[role], words(ROLE_NAME[role]), () => use(e, field))
      : chip(ICON[role], words(role === 'home' ? 'Set home' : 'Set work'), () => startSetting(role, field), true));
  }
  for (const e of saved) {
    if (e.role === 'fav') row.append(chip(ICON.fav, name(label(e)), () => use(e, field)));
  }
  li.append(row);
  list.appendChild(li);
}

function renderSettingHead() {
  const head = el('li', 'hist-head');
  head.append(words(setting!.role === 'home' ? 'Set your home' : 'Set your work'));
  const cancel = el('button', 'hist-clear', 'Cancel');
  cancel.type = 'button';
  cancel.tabIndex = -1;
  onTap(cancel, () => { endSetting(); render(); });
  head.append(cancel);
  const onMap = el('li', 'on-map');
  onMap.setAttribute('role', 'option');
  onMap.innerHTML = '<svg viewBox="0 0 24 24" aria-hidden="true"><path d="M12 21s-6.5-6-6.5-11a6.5 6.5 0 0 1 13 0c0 5-6.5 11-6.5 11z"/><circle cx="12" cy="10" r="2.3"/></svg>';
  onMap.append('Pick a spot on the map');
  onTap(onMap, pickOnMap);
  list.append(head, onMap);
}

export function typedSavedRows(field: TripField): { li: HTMLElement; open: () => void }[] {
  const text = inputs[field].value.trim();
  if (!text || setting) return [];
  const inResults = (e: SavedPlace) => searchState.results.some((r) =>
    SAVED_PLACES.find({ title: r.title, ll: r.lngLat, kanteId: r.kanteId, origin: r.origin })?.id === e.id);
  return SAVED_PLACES.matching(text, Infinity).filter((e) => !inResults(e)).slice(0, TYPED).map((e) => {
    const li = el('li');
    li.setAttribute('role', 'option');
    const ic = el('div', 'icon');
    ic.style.background = ICON[e.role].color;
    if (ICON[e.role].fg) ic.style.color = ICON[e.role].fg!;
    ic.innerHTML = svgOf(ICON[e.role]);
    const box = el('div', 'text');
    const t = el('div', 'title');
    const s = el('div', 'subtitle');
    if (e.role === 'fav') {
      t.textContent = label(e);
      if (e.name) s.textContent = e.p.title;
      else fillSubtitle(s, { subtitle: e.p.sub, kind: e.p.kind, origin: e.p.origin });
    } else {
      t.append(words(ROLE_NAME[e.role]));
      s.textContent = e.p.title;
    }
    box.append(t, s);
    li.append(ic, box);
    const open = () => use(e, field);
    onTap(li, open);
    return { li, open };
  });
}

function toggleStar(r: SearchResult) {
  const p = placeOf(r);
  if (!p) return;
  const e = SAVED_PLACES.find(p);
  if (e && e.role === 'fav') {
    if (!SAVED_PLACES.remove(e.id)) showToast('Could not change your saved places on this device.');
  } else if (!e && !SAVED_PLACES.addFav(p)) {
    const full = SAVED_PLACES.list().filter((x) => x.role === 'fav').length >= MAX_FAVS;
    showToast(full ? `You can star up to ${MAX_FAVS} places. Remove one in Settings.` : 'Could not change your saved places on this device.');
  }
  renderSettings();
}

function paintStar(b: HTMLButtonElement, r: SearchResult, withText: boolean) {
  const p = placeOf(r);
  const e = p && SAVED_PLACES.find(p);
  const role = e ? e.role : null;
  const fixed = role === 'home' || role === 'work';
  b.classList.toggle('on', !!e);
  b.disabled = fixed;
  b.setAttribute('aria-pressed', String(role === 'fav'));
  b.innerHTML = fixed ? svgOf(ICON[role]) : STAR_SVG;
  if (withText) b.append(el('span', undefined, fixed ? ROLE_NAME[role] : role ? 'Saved' : 'Save'));
  b.setAttribute('aria-label', role === 'fav' ? 'Remove from saved places' : role ? `Saved as ${ROLE_NAME[role]}` : 'Save this place');
}

export function starButton(r: SearchResult): HTMLButtonElement | null {
  if (setting || !placeOf(r) || r.origin === 'pin') return null;
  const b = el('button', 'row-star');
  b.type = 'button';
  b.tabIndex = -1;
  paintStar(b, r, false);
  for (const ev of ['touchstart', 'touchend', 'click']) b.addEventListener(ev, (e) => e.stopPropagation());
  onTap(b, () => { toggleStar(r); paintStar(b, r, false); });
  return b;
}

export function cardSaveButton(r: SearchResult): HTMLButtonElement | null {
  if (!placeOf(r)) return null;
  const b = el('button', 'ps-action ps-save');
  b.type = 'button';
  paintStar(b, r, true);
  b.addEventListener('click', () => { toggleStar(r); paintStar(b, r, true); });
  return b;
}

const setList = document.getElementById('savedPlacesList')!;
const setStatus = document.getElementById('savedPlacesStatus')!;
let setAfterClose: Role | null = null;
let savedIds = 0;

function setBtn(text: string, fn: () => void) {
  const b = el('button', 'set-mini', text);
  b.type = 'button';
  b.addEventListener('click', fn);
  return b;
}

function status(ok: boolean) {
  setStatus.hidden = ok;
  if (!ok) setStatus.textContent = 'Could not change your saved places on this device.';
}

function favText(e: SavedPlace, b: HTMLElement, small: HTMLElement) {
  b.replaceChildren(name(label(e)));
  const sub = e.name ? e.p.title : e.p.sub;
  small.replaceChildren(...(sub ? [name(sub)] : []));
  small.hidden = !sub;
}

function renameInPlace(row: SavedPlace, b: HTMLElement, small: HTMLElement, btn: HTMLButtonElement) {
  const e = SAVED_PLACES.list().find((x) => x.id === row.id);
  if (!e) { changed(); return; }
  const input = el('input', 'saved-rename');
  input.value = label(e);
  input.maxLength = 60;
  input.enterKeyHint = 'done';
  input.setAttribute('aria-label', 'New name');
  let done = false;
  const finish = (keep: boolean) => {
    if (done) return;
    done = true;
    if (keep) status(SAVED_PLACES.rename(e.id, input.value));
    favText(SAVED_PLACES.list().find((x) => x.id === e.id) || e, b, small);
    btn.hidden = false;
    changed(false);
  };
  input.addEventListener('keydown', (ev) => {
    if (ev.key === 'Enter') { ev.preventDefault(); finish(true); }
    else if (ev.key === 'Escape') { ev.preventDefault(); ev.stopPropagation(); finish(false); }
  });
  input.addEventListener('blur', () => finish(true));
  btn.hidden = true;
  b.replaceChildren(input);
  input.focus();
  input.select();
}

function settingsRow(role: SavedRole, e: SavedPlace | null) {
  const row = el('div', 'set-row saved-place');
  const ic = el('span', 'set-ic');
  ic.style.setProperty('--c', ICON[role].color);
  if (ICON[role].fg) ic.style.setProperty('--f', ICON[role].fg!);
  ic.setAttribute('aria-hidden', 'true');
  ic.innerHTML = svgOf(ICON[role]);
  const text = el('span', 'set-text');
  const b = el('b');
  const small = el('small');
  if (role === 'fav') {
    favText(e!, b, small);
  } else {
    b.textContent = ROLE_NAME[role];
    small.append(e ? name(e.p.title) : words('Not set'));
  }
  text.append(b, small);
  row.append(ic, text);
  b.id = `savedName${++savedIds}`;
  const of = (btn: HTMLButtonElement) => {
    btn.id = `savedBtn${++savedIds}`;
    btn.setAttribute('aria-labelledby', `${btn.id} ${b.id}`);
    return btn;
  };
  const acts = el('span', 'saved-acts');
  if (role !== 'fav') {
    acts.append(of(setBtn(e ? 'Change' : 'Set', () => { setAfterClose = role; SETTINGS.close(); })));
  } else {
    const rename = of(setBtn('Rename', () => renameInPlace(e!, b, small, rename)));
    acts.append(rename);
  }
  if (e) {
    acts.append(of(setBtn('Remove', () => {
      if (!window.confirm('Remove this saved place?')) return;
      status(SAVED_PLACES.remove(e.id));
      changed();
    })));
  }
  row.append(acts);
  return row;
}

export function renderSettings() {
  const saved = SAVED_PLACES.list();
  setList.replaceChildren(
    settingsRow('home', saved.find((e) => e.role === 'home') || null),
    settingsRow('work', saved.find((e) => e.role === 'work') || null),
    ...saved.filter((e) => e.role === 'fav').map((e) => settingsRow('fav', e)),
  );
}

export function shortcutOf(hash: string): Role | null {
  const m = /^#go=(home|work)$/.exec(hash);
  return m ? (m[1] as Role) : null;
}

export function openShortcut(role: Role) {
  const e = SAVED_PLACES.get(role);
  if (e) {
    startHere();
    use(e, 'to');
    return;
  }
  openRoleSearch(role);
}

export function start() {
  renderSettings();
  SETTINGS.onClose(() => {
    const role = setAfterClose;
    setAfterClose = null;
    if (role) openRoleSearch(role);
  });
  SAVED_PLACES.KEY.onChange((elsewhere) => { if (elsewhere) changed(); });
}
