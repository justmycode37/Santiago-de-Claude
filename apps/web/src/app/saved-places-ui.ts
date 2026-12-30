import { selection } from '../search-intent.ts';
import { rulesNow } from '../rules.ts';
import { incomingLink } from '../incoming.ts';
// Saved places UI (Home, Work, starred places) in search & Settings, plus saved journeys bookmark & search section.
import {
  KIND,
  inputs,
  isPlaceResult,
  list,
  type SearchIcon,
  type SearchKind,
  type SearchOrigin,
  type SearchResult,
  type TripField,
} from './search.ts';
import { fillSubtitle, onTap, render } from './search-pins.ts';
import { choose, closeSearch, openPlaceResult, setField, startHere } from './trip-ends.ts';
import { head, listRow } from './search-history-ui.ts';
import { journeyDescription, shownJourney } from './journey-actions.ts';
import { openSaved } from './journey-nav.ts';
import {
  dayLabel,
  fmtTime,
  journeyEnd,
  journeyStart,
  kDur,
  planMs,
  stopName,
  viaStep,
  type JourneyRideStep,
} from './journey-steps.ts';
import { armMapPick } from './pins.ts';
import { kBtn, kIcon, uncoverSearch } from './sheet.ts';
import { journey, searchState } from './state.ts';
import { showToast } from '../toast.ts';
import { snapshotOf } from '../saved-snapshot.ts';
import { nowMs } from '../now.ts';
import { SETTINGS } from '../settings.ts';
import {
  MAX_FAVS,
  MAX_JOURNEYS,
  SAVED_JOURNEYS,
  SAVED_PLACES,
  label,
  type SavedJourney,
  type SavedPlace,
  type SavedRole,
} from '../saved-places.ts';
import { viasOf, type SharedJourney } from '../shared-journey.ts';
import { placeNames } from './via-host.ts';
import type { HistoryPlace } from '../search-history.ts';
import { ll } from '../kante-api.ts';
import { mk } from '../dom.ts';
type Role = 'home' | 'work';
const CANT = 'Could not change your saved places on this device.',
  CANT_J = 'Could not change your saved journeys on this device.';
const ROLE_NAME: Record<Role, string> = { home: 'Home', work: 'Work' },
  SHOWN_J = 3;
const ICON: Record<SavedRole, SearchIcon> = {
  home: { color: 'var(--navy)', svg: '<path d="M4 11.5L12 5l8 6.5M6.5 9.5V19h11V9.5M10 19v-5h4v5"/>' },
  work: {
    color: 'var(--navy)',
    svg: '<rect x="3.5" y="7.5" width="17" height="12" rx="2"/><path d="M9 7.5V5.5h6v2M3.5 12.5h17"/>',
  },
  fav: {
    color: 'var(--sun)',
    fg: '#344D77',
    svg: '<path d="M12 4l2.4 5 5.3.6-4 3.7 1.1 5.3L12 16l-4.8 2.6 1.1-5.3-4-3.7 5.3-.6z"/>',
  },
};
const JOURNEY_ICON: SearchIcon = { color: 'var(--navy)', svg: '<path d="M7 4h10v16l-5-3.8L7 20z"/>' };
const PIN_SVG =
  '<path d="M12 21s-6.5-6-6.5-11a6.5 6.5 0 0 1 13 0c0 5-6.5 11-6.5 11z"/><circle cx="12" cy="10" r="2.3"/>';
const svg = (paths: string) => `<svg viewBox="0 0 24 24" aria-hidden="true">${paths}</svg>`;
const words = (s: string) => mk('span', null, s),
  name = (s: string) => Object.assign(words(s), { translate: false });
const setList = document.getElementById('savedPlacesList')!,
  setStatus = document.getElementById('savedPlacesStatus')!;
let setting: { role: Role; field: TripField; placeholder: string } | null = null,
  setAfterClose: Role | null = null,
  savedIds = 0;
let saveBtn: HTMLButtonElement | null = null,
  showAllJourneys = false;
function el<K extends keyof HTMLElementTagNameMap>(
  tag: K,
  cls?: string | null,
  opts?: { attrs?: Record<string, string>; html?: string; type?: 'button'; tabIndex?: number; id?: string } | null,
  ...kids: (Node | string)[]
) {
  const n = mk(tag, cls);
  if (opts?.attrs) for (const [k, v] of Object.entries(opts.attrs)) n.setAttribute(k, v);
  if (opts)
    Object.assign(n, {
      ...(opts.html && { innerHTML: opts.html }),
      ...(opts.type && { type: opts.type }),
      ...(opts.tabIndex != null && { tabIndex: opts.tabIndex }),
      ...(opts.id && { id: opts.id }),
    });
  return (kids.length && n.append(...kids), n);
}
const tap = <T extends HTMLElement>(n: T, fn: () => void) => (onTap(n, fn), n);
const tapBtn = (cls: string, fn: () => void, ...kids: (Node | string)[]) =>
  tap(el('button', cls, { type: 'button', tabIndex: -1 }, ...kids), fn);
const iconEl = <K extends 'span' | 'div'>(tag: K, cls: string, ic: SearchIcon, ghost = false) =>
  ((n) => (
    Object.assign(n.style, {
      background: ghost ? 'var(--bar-secondary)' : ic.color,
      ...(ic.fg && !ghost && { color: ic.fg }),
    }),
    n
  ))(el(tag, cls, { html: svg(ic.svg) }));
const placeOf = (
  r: Pick<SearchResult, 'title' | 'lngLat'> & Partial<Pick<SearchResult, 'subtitle' | 'kind' | 'origin' | 'kanteId'>>,
): HistoryPlace | null =>
  r.origin && r.title
    ? {
        title: r.title,
        sub: r.subtitle || '',
        kind: r.kind || 'other',
        origin: r.origin,
        ll: [r.lngLat[0], r.lngLat[1]],
        ...(r.kanteId && { kanteId: r.kanteId }),
      }
    : null;
const asResult = (e: SavedPlace): SearchResult => ({
  title: e.p.title,
  subtitle: e.p.sub,
  kind: (Object.hasOwn(KIND, e.p.kind) ? e.p.kind : 'other') as SearchKind,
  origin: e.p.origin as SearchOrigin,
  lngLat: [e.p.ll[0], e.p.ll[1]],
  ...(e.p.kanteId && { kanteId: e.p.kanteId }),
});
const listEmpty = () => list.classList.contains('open') && !inputs[searchState.field].value.trim();
const changed = (settings = true) => (settings && renderSettings(), listEmpty() && render());
function use(e: SavedPlace, field: TripField) {
  if (!SAVED_PLACES.list().some((x) => x.id === e.id)) return render();
  const r = asResult(e);
  const action = selection({
    field,
    assigning: !!settingRole(),
    first: true,
    place: isPlaceResult(r),
    tap: true,
    direct: e.role !== 'fav',
  })?.action;
  if (action === 'card') return openPlaceResult(r);
  if (action === 'choose') return choose(r, field);
}
export const settingRole = (): Role | null => setting?.role ?? null;
// (the English one is put back: the page translates what it finds there)
const placeholderOf = (field: TripField) =>
  window.APP_LANG?.source(inputs[field], 'placeholder') ?? inputs[field].placeholder;
const startSetting = (role: Role, field: TripField) => (
  endSetting(),
  ([setting, searchState.field, inputs[field].placeholder] = [
    { role, field, placeholder: placeholderOf(field) },
    field,
    `Search for your ${role}`,
  ]),
  render()
);
export const endSetting = () => {
  if (setting) [inputs[setting.field].placeholder, setting] = [setting.placeholder, null];
};
export function saveAs(role: Role, r: Parameters<typeof placeOf>[0]) {
  const p = placeOf(r),
    was = p && SAVED_PLACES.find(p),
    ok = !!p && SAVED_PLACES.setRole(role, p);
  const other = was && was.role !== role && was.role !== 'fav' ? was.role : null;
  showToast(
    !ok
      ? `${ROLE_NAME[role]} could not be saved on this device.`
      : other
        ? `${ROLE_NAME[role]} saved. It is no longer your ${other}.`
        : `${ROLE_NAME[role]} saved`,
  );
  changed();
}
export const saveChoice = (r: SearchResult): boolean =>
  !!setting &&
  (({ role, field }) => (endSetting(), setField(field, ''), closeSearch(), saveAs(role, r), true))(setting);
function pickOnMap() {
  if (!setting) return;
  const { role } = setting;
  endSetting();
  closeSearch();
  armMapPick(`Tap the map to set your ${role}`, (pos) =>
    saveAs(role, {
      title: 'Dropped pin',
      subtitle: '',
      kind: 'address',
      origin: 'pin',
      lngLat: pos,
    }),
  );
}
export const setRole = (role: Role) => (
  setField('to', ''), startSetting(role, 'to'), uncoverSearch(), inputs.to.focus()
);
const chip = (ic: SearchIcon, text: HTMLElement, fn: () => void, ghost = false) =>
  tapBtn(ghost ? 'cat-chip saved-chip ghost' : 'cat-chip saved-chip', fn, iconEl('span', 'cat-icon', ic, ghost), text);
export function shortcuts(field: TripField, home = false) {
  const saved = SAVED_PLACES.list(),
    row = el(
      'div',
      'saved-chips',
      null,
      ...(['home', 'work'] as const).map((role) =>
        ((e) =>
          e
            ? chip(ICON[role], words(ROLE_NAME[role]), () => use(e, field))
            : chip(
                ICON[role],
                words(`Set ${role}`),
                () => (home ? openShortcut(role) : startSetting(role, field)),
                true,
              ))(saved.find((x) => x.role === role)),
      ),
      ...saved.filter((e) => e.role === 'fav').map((e) => chip(ICON.fav, name(label(e)), () => use(e, field))),
    );
  if (home)
    row.querySelectorAll('button').forEach((b) => {
      b.tabIndex = 0;
    });
  return row;
}
export function renderShortcuts(field: TripField) {
  list.classList.add('open');
  list.scrollTop = 0;
  if (!setting) return void list.appendChild(el('li', 'saved-row', { attrs: { role: 'none' } }, shortcuts(field)));
  list.append(
    el(
      'li',
      'hist-head',
      null,
      words(`Set your ${setting.role}`),
      tapBtn('hist-clear', () => (endSetting(), render()), 'Cancel'),
    ),
    tap(el('li', 'on-map', { attrs: { role: 'option' }, html: svg(PIN_SVG) }, 'Pick a spot on the map'), pickOnMap),
  );
}
export function typedSavedRows(field: TripField, saved: SavedPlace[]): { li: HTMLElement; open: () => void }[] {
  return saved.map((e) => {
    const t = mk('div', 'title'),
      s = mk('div', 'subtitle'),
      open = () => use(e, field);
    if (e.role === 'fav') {
      t.textContent = label(e);
      e.name ? (s.textContent = e.p.title) : fillSubtitle(s, { subtitle: e.p.sub, kind: e.p.kind, origin: e.p.origin });
    } else t.append(words(ROLE_NAME[e.role])), (s.textContent = e.p.title);
    return {
      li: tap(
        el(
          'li',
          null,
          { attrs: { role: 'option' } },
          iconEl('div', 'icon', ICON[e.role]),
          el('div', 'text', null, t, s),
        ),
        open,
      ),
      open,
    };
  });
}
function toggleStar(r: SearchResult) {
  const p = placeOf(r),
    e = p && SAVED_PLACES.find(p);
  if (!p) return;
  if (e?.role === 'fav') !SAVED_PLACES.remove(e.id) && showToast(CANT);
  else if (!e && !SAVED_PLACES.addFav(p))
    showToast(
      SAVED_PLACES.list().filter((x) => x.role === 'fav').length >= MAX_FAVS
        ? `You can star up to ${MAX_FAVS} places. Remove one in Settings.`
        : CANT,
    );
  renderSettings();
}
function paintStar(b: HTMLButtonElement, r: SearchResult, withText: boolean) {
  const p = placeOf(r),
    e = p && SAVED_PLACES.find(p),
    role = e ? e.role : null,
    fixed = role === 'home' || role === 'work';
  b.classList.toggle('on', !!e);
  Object.assign(b, { disabled: fixed, innerHTML: svg(fixed ? ICON[role].svg : ICON.fav.svg) });
  b.setAttribute('aria-pressed', String(role === 'fav'));
  b.setAttribute(
    'aria-label',
    role === 'fav' ? 'Remove from saved places' : role ? `Saved as ${ROLE_NAME[role]}` : 'Save this place',
  );
  if (withText) b.append(words(fixed ? ROLE_NAME[role] : role ? 'Saved' : 'Save'));
}
function makeStar(r: SearchResult, cls: string, withText: boolean, row: boolean) {
  const b = el('button', cls, { type: 'button', ...(row && { tabIndex: -1 }) }),
    act = () => (toggleStar(r), paintStar(b, r, withText));
  paintStar(b, r, withText);
  if (!row) return (b.addEventListener('click', act), b);
  ['touchstart', 'touchend', 'click'].forEach((ev) => b.addEventListener(ev, (e) => e.stopPropagation()));
  return tap(b, act);
}
export const starButton = (r: SearchResult) =>
  setting || !placeOf(r) || r.origin === 'pin' ? null : makeStar(r, 'row-star', false, true);
export const cardSaveButton = (r: SearchResult) => (placeOf(r) ? makeStar(r, 'ps-action ps-save', true, false) : null);
const status = (ok: boolean) => {
  if (!(setStatus.hidden = ok)) setStatus.textContent = CANT;
};
const favText = (e: SavedPlace, b: HTMLElement, small: HTMLElement, sub = e.name ? e.p.title : e.p.sub) => (
  b.replaceChildren(name(label(e))), small.replaceChildren(...(sub ? [name(sub)] : [])), void (small.hidden = !sub)
);
function renameInPlace(row: SavedPlace, b: HTMLElement, small: HTMLElement, btn: HTMLButtonElement) {
  const e = SAVED_PLACES.list().find((x) => x.id === row.id);
  if (!e) return changed();
  const input = Object.assign(el('input', 'saved-rename', { attrs: { 'aria-label': 'New name' } }), {
    value: label(e),
    maxLength: 60,
    enterKeyHint: 'done',
  });
  let done = false;
  const finish = (keep: boolean) => {
    if (done) return;
    done = true;
    if (keep) status(SAVED_PLACES.rename(e.id, input.value));
    favText(SAVED_PLACES.list().find((x) => x.id === e.id) || e, b, small);
    btn.hidden = false;
    changed(false);
  };
  input.addEventListener(
    'keydown',
    (ev) =>
      (ev.key === 'Enter' || ev.key === 'Escape') &&
      (ev.preventDefault(), ev.key === 'Escape' && ev.stopPropagation(), finish(ev.key === 'Enter')),
  );
  input.addEventListener('blur', () => finish(true));
  btn.hidden = true;
  b.replaceChildren(input);
  input.focus();
  input.select();
}
function settingsRow(role: SavedRole, e: SavedPlace | null) {
  const ic = el('span', 'set-ic', { html: svg(ICON[role].svg), attrs: { 'aria-hidden': 'true' } });
  ic.style.setProperty('--c', ICON[role].color);
  if (ICON[role].fg) ic.style.setProperty('--f', ICON[role].fg!);
  const b = el('b', null, { id: `savedName${++savedIds}` }),
    small = mk('small'),
    acts = mk('span', 'saved-acts');
  role === 'fav'
    ? favText(e!, b, small)
    : ((b.textContent = ROLE_NAME[role]), small.append(e ? name(e.p.title) : words('Not set')));
  const btn = (text: string, fn: () => void) =>
    ((id) =>
      ((x) => (x.addEventListener('click', fn), x))(
        el('button', 'set-mini', { type: 'button', id, attrs: { 'aria-labelledby': `${id} ${b.id}` } }, text),
      ))(`savedBtn${++savedIds}`);
  acts.append(
    role !== 'fav'
      ? btn(e ? 'Change' : 'Set', () => ((setAfterClose = role), SETTINGS.close()))
      : btn('Rename', () => renameInPlace(e!, b, small, acts.firstChild as HTMLButtonElement)),
    ...(e
      ? [
          btn(
            'Remove',
            () => window.confirm('Remove this saved place?') && (status(SAVED_PLACES.remove(e.id)), changed()),
          ),
        ]
      : []),
  );
  return el('div', 'set-row saved-place', null, ic, el('span', 'set-text', null, b, small), acts);
}
export function renderSettings() {
  const saved = SAVED_PLACES.list();
  setList.replaceChildren(
    ...(['home', 'work'] as const).map((r) => settingsRow(r, saved.find((e) => e.role === r) || null)),
    ...saved.filter((e) => e.role === 'fav').map((e) => settingsRow('fav', e)),
  );
}
export const savedResult = asResult;
export function shortcutOf(hash: string): Role | null {
  const key = incomingLink(hash)?.kind;
  return key === 'home' || key === 'work' ? key : null;
}
export const openShortcut = (role: Role) =>
  ((e) => (e ? (startHere(), use(e, 'to')) : setRole(role)))(SAVED_PLACES.get(role));
function toKeep(s: SharedJourney) {
  const first = journey.steps.find((st): st is JourneyRideStep => st.type === 'ride');
  const ll0 = first && (first.depLL || ll(first.s.from.quay?.pos)),
    id = first?.s.from.quay?.stationId;
  const v = s.via && viaStep(journey.steps, s.via.kanteId, viasOf(s.via).length),
    before = !!v?.walk && v.i < journey.steps.indexOf(first!);
  const viaFirst = !!s.via && (viasOf(s.via).some((x) => !!x.kanteId && x.kanteId === id) || before);
  const board =
    first && ll0 && !viaFirst && first.t0 != null
      ? {
          title: stopName(first.s.from),
          lon: ll0[0],
          lat: ll0[1],
          dep: Math.round(first.t0 / 1000),
          planned: ((t) => (t ? Math.floor(t / 1000) : undefined))(planMs(first.s.from, 'dep')),
        }
      : undefined;
  const draft = rulesNow()?.<{ dep: number; arr: number; station: boolean; at: number }>('saved-trips', {
    draft: {
      startTitle: s.from.title,
      dep: Math.round(journeyStart() / 1000),
      arr: Math.round(journeyEnd() / 1000),
      at: s.at,
      arriveBy: s.mode === 'arr',
      board,
    },
  });
  if (!draft) return null;
  const from =
    draft.station && board && ll0
      ? { title: board.title, lngLat: ll0, ...(id?.startsWith('st:') && { kanteId: id }) }
      : s.from;
  const description = journeyDescription().replace(/^\S+/, fmtTime(draft.dep * 1000));
  return { ...draft, j: { ...s, from, at: draft.at, description } };
}
function paintSave(b: HTMLButtonElement) {
  const s = shownJourney(),
    now = nowMs(),
    keep = s && toKeep(s),
    e = keep && SAVED_JOURNEYS.find(keep.j, now);
  if (keep && e && keep.arr > e.arr) SAVED_JOURNEYS.extend(e.id, keep.arr, now);
  b.classList.toggle('on', !!e);
  b.setAttribute('aria-pressed', String(!!e));
}
function toggleSave(b: HTMLButtonElement) {
  const s = shownJourney(),
    now = nowMs();
  if (!s) return;
  const keep = toKeep(s);
  if (!keep) return void showToast(CANT_J);
  if (SAVED_JOURNEYS.gone(keep, now))
    return (b.remove(), void showToast('This journey is over, so it can’t be saved any more.'));
  const e = SAVED_JOURNEYS.find(keep.j, now);
  if (!e && b.classList.contains('on')) return paintSave(b);
  if (e) !SAVED_JOURNEYS.remove(e.id, now) && showToast(CANT_J);
  else if (SAVED_JOURNEYS.add(keep.j, keep.dep, keep.arr, now, snapshotOf(journey.conn, keep.station)))
    showToast('Journey saved. Find it in the search.');
  else
    showToast(
      SAVED_JOURNEYS.count(now) >= MAX_JOURNEYS
        ? `You can save up to ${MAX_JOURNEYS} journeys. Remove one first.`
        : CANT_J,
    );
  paintSave(b);
}
export function saveButton(): HTMLButtonElement | null {
  saveBtn = null;
  if (
    !journey.conn ||
    !journey.steps.some((st) => st.type === 'ride') ||
    SAVED_JOURNEYS.gone({ arr: journeyEnd() / 1000 }, nowMs())
  )
    return null;
  const b = kBtn('round-btn save-journey', 'Save journey', () => toggleSave(b), kIcon('bookmark', 18));
  return (paintSave(b), (saveBtn = b));
}
export const refreshSave = () => {
  if (saveBtn?.isConnected) paintSave(saveBtn);
};
function journeyRow(e: SavedJourney) {
  const day = words(dayLabel(e.dep * 1000)),
    rest = name(` · ${e.j.description!.split('\n')[0]}`),
    vias = viasOf(e.j.via);
  return listRow(
    JOURNEY_ICON,
    [placeNames([e.j.from, ...vias, e.j.to]).join(' → ')],
    [day, ...vias.flatMap((v) => (v.stayS ? [' · ', words(`Stay ${kDur(v.stayS)}`)] : [])), rest],
    () => (SAVED_JOURNEYS.list(nowMs()).some((x) => x.id === e.id) ? openSaved(e.j) : render()),
    () => (!SAVED_JOURNEYS.remove(e.id, nowMs()) && showToast(CANT_J), render()),
    'Remove from saved journeys',
  );
}
export function renderSavedJourneys(field: TripField) {
  const saved = field === 'to' && !settingRole() ? SAVED_JOURNEYS.list(nowMs()) : [];
  if (!saved.length) return;
  const top = head('Saved journeys', false);
  if (saved.length > SHOWN_J)
    top.append(
      tapBtn(
        'hist-clear',
        () => ((showAllJourneys = !showAllJourneys), render()),
        showAllJourneys ? 'Show fewer' : 'Show all',
      ),
    );
  list.append(top, ...(showAllJourneys ? saved : saved.slice(0, SHOWN_J)).map(journeyRow));
  list.classList.add('open');
}
export function start() {
  renderSettings();
  SETTINGS.onClose(() => ((role) => ((setAfterClose = null), role && setRole(role)))(setAfterClose));
  SAVED_PLACES.KEY.onChange((elsewhere) => elsewhere && changed());
  inputs.to.addEventListener('blur', () => {
    showAllJourneys = false;
  });
  SAVED_JOURNEYS.KEY.onChange(
    (elsewhere) => (saveBtn?.isConnected && paintSave(saveBtn), elsewhere && listEmpty() && render()),
  );
}
