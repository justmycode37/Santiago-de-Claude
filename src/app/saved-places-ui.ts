// Saved places UI (Home, Work, starred places) in search and Settings.
import { KIND, inputs, isPlaceResult, list, type SearchIcon, type SearchKind, type SearchOrigin, type SearchResult, type TripField } from './search.ts';
import { fillSubtitle, loadPlaceSheet, onTap, render } from './search-pins.ts';
import { blurSearch, choose, closeSearch, setField, startHere } from './trip-ends.ts';
import { armMapPick } from './pins.ts';
import { uncoverSearch } from './sheet.ts';
import { searchState } from './state.ts';
import { showToast } from '../toast.ts';
import { PlaceSearch } from '../places.ts';
import { SETTINGS } from '../settings.ts';
import { MAX_FAVS, SAVED_PLACES, label, type SavedPlace, type SavedRole } from '../saved-places.ts';
import type { HistoryPlace } from '../search-history.ts';
import { mk } from '../dom.ts';

type Role = 'home' | 'work';
const CANT = 'Could not change your saved places on this device.';
const ROLE_NAME: Record<Role, string> = { home: 'Home', work: 'Work' };
const ICON: Record<SavedRole, SearchIcon> = {
  home: { color: 'var(--navy)', svg: '<path d="M4 11.5L12 5l8 6.5M6.5 9.5V19h11V9.5M10 19v-5h4v5"/>' },
  work: { color: 'var(--navy)', svg: '<rect x="3.5" y="7.5" width="17" height="12" rx="2"/><path d="M9 7.5V5.5h6v2M3.5 12.5h17"/>' },
  fav: { color: 'var(--sun)', fg: '#344D77', svg: '<path d="M12 4l2.4 5 5.3.6-4 3.7 1.1 5.3L12 16l-4.8 2.6 1.1-5.3-4-3.7 5.3-.6z"/>' },
};
const PIN_SVG = '<path d="M12 21s-6.5-6-6.5-11a6.5 6.5 0 0 1 13 0c0 5-6.5 11-6.5 11z"/><circle cx="12" cy="10" r="2.3"/>';
const svg = (paths: string) => `<svg viewBox="0 0 24 24" aria-hidden="true">${paths}</svg>`;
const words = (s: string) => mk('span', null, s);
const name = (s: string) => Object.assign(words(s), { translate: false });
const setList = document.getElementById('savedPlacesList')!, setStatus = document.getElementById('savedPlacesStatus')!;
let setting: { role: Role; field: TripField; placeholder: string } | null = null, setAfterClose: Role | null = null, savedIds = 0;

function el<K extends keyof HTMLElementTagNameMap>(
  tag: K, cls?: string | null, opts?: { role?: string; html?: string; type?: 'button'; tabIndex?: number; id?: string; ariaHidden?: string } | null, ...kids: (Node | string)[]
) {
  const n = mk(tag, cls);
  if (opts?.role) n.setAttribute('role', opts.role);
  if (opts?.ariaHidden) n.setAttribute('aria-hidden', opts.ariaHidden);
  Object.assign(n, {
    ...(opts?.html ? { innerHTML: opts.html } : {}), ...(opts?.type ? { type: opts.type } : {}),
    ...(opts?.tabIndex != null ? { tabIndex: opts.tabIndex } : {}), ...(opts?.id ? { id: opts.id } : {}),
  });
  if (kids.length) n.append(...kids);
  return n;
}
function iconEl<K extends 'span' | 'div'>(tag: K, cls: string, ic: SearchIcon, ghost = false) {
  const n = el(tag, cls, { html: svg(ic.svg) });
  n.style.background = ghost ? 'var(--bar-secondary)' : ic.color;
  if (ic.fg && !ghost) n.style.color = ic.fg;
  return n;
}
const placeOf = (r: Pick<SearchResult, 'title' | 'lngLat'> & Partial<Pick<SearchResult, 'subtitle' | 'kind' | 'origin' | 'kanteId'>>): HistoryPlace | null => (
  r.origin && r.title
    ? { title: r.title, sub: r.subtitle || '', kind: r.kind || 'other', origin: r.origin, ll: [r.lngLat[0], r.lngLat[1]], ...(r.kanteId ? { kanteId: r.kanteId } : {}) }
    : null
);
const asResult = (e: SavedPlace): SearchResult => ({
  title: e.p.title, subtitle: e.p.sub, kind: (Object.hasOwn(KIND, e.p.kind) ? e.p.kind : 'other') as SearchKind,
  origin: e.p.origin as SearchOrigin, lngLat: [e.p.ll[0], e.p.ll[1]], ...(e.p.kanteId ? { kanteId: e.p.kanteId } : {}),
});
function changed(settings = true) {
  if (settings) renderSettings();
  if (list.classList.contains('open') && !inputs[searchState.field].value.trim()) render();
}
function use(e: SavedPlace, field: TripField) {
  if (!SAVED_PLACES.list().some((x) => x.id === e.id)) return render();
  const r = asResult(e);
  if (e.role === 'fav' && field === 'to' && isPlaceResult(r)) {
    clearTimeout(searchState.debounce);
    const id = ++searchState.reqId;
    list.classList.remove('open');
    blurSearch();
    loadPlaceSheet().then((mod) => { if (mod && id === searchState.reqId) mod.showPlace(r); });
  } else choose(r, field);
}
export const settingRole = (): Role | null => setting?.role ?? null;
function startSetting(role: Role, field: TripField) {
  endSetting();
  setting = { role, field, placeholder: inputs[field].placeholder };
  searchState.field = field;
  inputs[field].placeholder = `Search for your ${role}`;
  render();
}
export function endSetting() {
  if (!setting) return;
  inputs[setting.field].placeholder = setting.placeholder;
  setting = null;
}
export function saveAs(role: Role, r: Parameters<typeof placeOf>[0]) {
  const p = placeOf(r), was = p && SAVED_PLACES.find(p), ok = !!p && SAVED_PLACES.setRole(role, p);
  const other = was && was.role !== role && was.role !== 'fav' ? was.role : null;
  showToast(!ok ? `${ROLE_NAME[role]} could not be saved on this device.`
    : other ? `${ROLE_NAME[role]} saved. It is no longer your ${other}.` : `${ROLE_NAME[role]} saved`);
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
  armMapPick(`Tap the map to set your ${role}`, async (ll) => {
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
function chip(ic: SearchIcon, text: HTMLElement, fn: () => void, ghost = false) {
  const b = el('button', ghost ? 'cat-chip saved-chip ghost' : 'cat-chip saved-chip', { type: 'button', tabIndex: -1 }, iconEl('span', 'cat-icon', ic, ghost), text);
  onTap(b, fn);
  return b;
}

export function renderShortcuts(field: TripField) {
  list.classList.add('open');
  list.scrollTop = 0;
  if (setting) {
    const cancel = el('button', 'hist-clear', { type: 'button', tabIndex: -1 }, 'Cancel');
    onTap(cancel, () => {
      endSetting();
      render();
    });
    const onMap = el('li', 'on-map', { role: 'option', html: svg(PIN_SVG) }, 'Pick a spot on the map');
    onTap(onMap, pickOnMap);
    return void list.append(el('li', 'hist-head', null, words(`Set your ${setting.role}`), cancel), onMap);
  }
  const saved = SAVED_PLACES.list();
  const row = el('div', 'saved-chips', null,
    ...(['home', 'work'] as const).map((role) => {
      const e = saved.find((x) => x.role === role);
      return e ? chip(ICON[role], words(ROLE_NAME[role]), () => use(e, field)) : chip(ICON[role], words(`Set ${role}`), () => startSetting(role, field), true);
    }),
    ...saved.filter((e) => e.role === 'fav').map((e) => chip(ICON.fav, name(label(e)), () => use(e, field))),
  );
  list.appendChild(el('li', 'saved-row', { role: 'none' }, row));
}

export function typedSavedRows(field: TripField): { li: HTMLElement; open: () => void }[] {
  const text = inputs[field].value.trim();
  if (!text || setting) return [];
  const inResults = (e: SavedPlace) =>
    searchState.results.some((r) => SAVED_PLACES.find({ title: r.title, ll: r.lngLat, kanteId: r.kanteId, origin: r.origin })?.id === e.id);
  return SAVED_PLACES.matching(text, Infinity).filter((e) => !inResults(e)).slice(0, 2).map((e) => {
    const t = mk('div', 'title'), s = mk('div', 'subtitle');
    if (e.role === 'fav') {
      t.textContent = label(e);
      if (e.name) s.textContent = e.p.title;
      else fillSubtitle(s, { subtitle: e.p.sub, kind: e.p.kind, origin: e.p.origin });
    } else {
      t.append(words(ROLE_NAME[e.role]));
      s.textContent = e.p.title;
    }
    const li = el('li', null, { role: 'option' }, iconEl('div', 'icon', ICON[e.role]), el('div', 'text', null, t, s));
    const open = () => use(e, field);
    onTap(li, open);
    return { li, open };
  });
}

function toggleStar(r: SearchResult) {
  const p = placeOf(r);
  if (!p) return;
  const e = SAVED_PLACES.find(p);
  if (e?.role === 'fav') { if (!SAVED_PLACES.remove(e.id)) showToast(CANT); }
  else if (!e && !SAVED_PLACES.addFav(p)) {
    const full = SAVED_PLACES.list().filter((x) => x.role === 'fav').length >= MAX_FAVS;
    showToast(full ? `You can star up to ${MAX_FAVS} places. Remove one in Settings.` : CANT);
  }
  renderSettings();
}
function paintStar(b: HTMLButtonElement, r: SearchResult, withText: boolean) {
  const p = placeOf(r), e = p && SAVED_PLACES.find(p), role = e ? e.role : null, fixed = role === 'home' || role === 'work';
  b.classList.toggle('on', !!e);
  b.disabled = fixed;
  b.setAttribute('aria-pressed', String(role === 'fav'));
  b.innerHTML = svg(fixed ? ICON[role].svg : ICON.fav.svg);
  if (withText) b.append(words(fixed ? ROLE_NAME[role] : role ? 'Saved' : 'Save'));
  b.setAttribute('aria-label', role === 'fav' ? 'Remove from saved places' : role ? `Saved as ${ROLE_NAME[role]}` : 'Save this place');
}
function makeStar(r: SearchResult, cls: string, withText: boolean, row: boolean) {
  const b = el('button', cls, { type: 'button', ...(row ? { tabIndex: -1 } : {}) });
  paintStar(b, r, withText);
  const act = () => {
    toggleStar(r);
    paintStar(b, r, withText);
  };
  if (row) {
    for (const ev of ['touchstart', 'touchend', 'click']) b.addEventListener(ev, (e) => e.stopPropagation());
    onTap(b, act);
  } else b.addEventListener('click', act);
  return b;
}
export const starButton = (r: SearchResult) => (setting || !placeOf(r) || r.origin === 'pin' ? null : makeStar(r, 'row-star', false, true));
export const cardSaveButton = (r: SearchResult) => (placeOf(r) ? makeStar(r, 'ps-action ps-save', true, false) : null);

function status(ok: boolean) {
  setStatus.hidden = ok;
  if (!ok) setStatus.textContent = CANT;
}
function favText(e: SavedPlace, b: HTMLElement, small: HTMLElement) {
  b.replaceChildren(name(label(e)));
  const sub = e.name ? e.p.title : e.p.sub;
  small.replaceChildren(...(sub ? [name(sub)] : []));
  small.hidden = !sub;
}
function renameInPlace(row: SavedPlace, b: HTMLElement, small: HTMLElement, btn: HTMLButtonElement) {
  const e = SAVED_PLACES.list().find((x) => x.id === row.id);
  if (!e) return changed();
  const input = Object.assign(mk('input', 'saved-rename'), { value: label(e), maxLength: 60, enterKeyHint: 'done' });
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
    if (ev.key !== 'Enter' && ev.key !== 'Escape') return;
    ev.preventDefault();
    if (ev.key === 'Escape') ev.stopPropagation();
    finish(ev.key === 'Enter');
  });
  input.addEventListener('blur', () => finish(true));
  btn.hidden = true;
  b.replaceChildren(input);
  input.focus();
  input.select();
}
function settingsRow(role: SavedRole, e: SavedPlace | null) {
  const ic = el('span', 'set-ic', { html: svg(ICON[role].svg), ariaHidden: 'true' });
  ic.style.setProperty('--c', ICON[role].color);
  if (ICON[role].fg) ic.style.setProperty('--f', ICON[role].fg!);
  const b = el('b', null, { id: `savedName${++savedIds}` }), small = mk('small');
  if (role === 'fav') favText(e!, b, small);
  else {
    b.textContent = ROLE_NAME[role];
    small.append(e ? name(e.p.title) : words('Not set'));
  }
  const btn = (text: string, fn: () => void) => {
    const x = el('button', 'set-mini', { type: 'button', id: `savedBtn${++savedIds}` }, text);
    x.setAttribute('aria-labelledby', `${x.id} ${b.id}`);
    x.addEventListener('click', fn);
    return x;
  };
  const acts = mk('span', 'saved-acts');
  if (role !== 'fav') acts.append(btn(e ? 'Change' : 'Set', () => {
    setAfterClose = role;
    SETTINGS.close();
  }));
  else {
    const rename = btn('Rename', () => renameInPlace(e!, b, small, rename));
    acts.append(rename);
  }
  if (e) acts.append(btn('Remove', () => {
    if (!window.confirm('Remove this saved place?')) return;
    status(SAVED_PLACES.remove(e.id));
    changed();
  }));
  return el('div', 'set-row saved-place', null, ic, el('span', 'set-text', null, b, small), acts);
}

export function renderSettings() {
  const saved = SAVED_PLACES.list();
  setList.replaceChildren(
    settingsRow('home', saved.find((e) => e.role === 'home') || null),
    settingsRow('work', saved.find((e) => e.role === 'work') || null),
    ...saved.filter((e) => e.role === 'fav').map((e) => settingsRow('fav', e)),
  );
}
export const shortcutOf = (hash: string): Role | null => (/^#go=(home|work)$/.exec(hash)?.[1] as Role) ?? null;
export function openShortcut(role: Role) {
  const e = SAVED_PLACES.get(role);
  if (!e) return openRoleSearch(role);
  startHere();
  use(e, 'to');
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
