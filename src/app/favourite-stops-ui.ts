// ---- Your stops (src/favourite-stops.ts) in the search and in Settings ----
// Nothing typed, where to (not while setting Home or Work): "Your stops" above "Recent", each stop with its next
// departures as live countdowns ("9 in 3 min · 10 in 7 min"; only the lines pinned at it, when there are any). A tap
// opens the stop's board, × removes it. Settings › Your stops: the same stops, to put in order and remove.
//
// The departures come from the engine's board of the stop (KANTE_BOARD.load(): one request per stop, the board the
// card of a tapped stop asks for, and a board loaded in the last minute is used as it is), asked again no sooner than
// an open board asks (REFRESH_MS), one stop after the other, and only for the stops on show while the page is visible
// and the list open. The countdowns are counted again from what was asked every 10 s, without the engine. With no
// connection or an engine that does not answer, the last times stay, greyed, with their age; a stop never answered
// shows that in grey too. Once those are old or gone by, the timetable kept for offline use (offline-timetables.ts)
// takes their place, greyed, with "Timetable from HH:MM — no live data". Never a toast.
import { inputs, list, type SearchIcon, type TripField } from './search.ts';
import { onTap, render } from './search-pins.ts';
import { head, listRow } from './search-history-ui.ts';
import { settingRole } from './saved-places-ui.ts';
import { blurSearch } from './trip-ends.ts';
import { engineFailure, openBoardById } from './platforms.ts';
import { typeAheadOff } from './search-places.ts';
import { favDep } from './board-favourites.ts';
import { fmtTime } from './journey-steps.ts';
import { searchState } from './state.ts';
import { showToast } from '../toast.ts';
import { nowMs } from '../now.ts';
import { KANTE_BOARD } from '../engine-departures.ts';
import { FAV_STOPS, due, minutesTo, pick, stale, type FavDep, type FavStop } from '../favourite-stops.ts';
import { asBoardDeparture, keptBoard, onKept, timetableLabel } from './offline-timetables.ts';

/** Rows in the search list before "Show all". */
const SHOWN = 3;
/** The countdowns are counted again this often. */
const TICK_MS = 10000;
const ICON: SearchIcon = { color: 'var(--navy)', svg: '<path d="M12 4l2.4 5 5.3.6-4 3.7 1.1 5.3L12 16l-4.8 2.6 1.1-5.3-4-3.7 5.3-.6z"/>' };
const CANT = 'Could not change your stops on this device.';

/** Words of the app's own (not a name): in a span of their own, so the page's translation reaches them. */
const words = (s: string, cls?: string) => { const span = document.createElement('span'); span.textContent = s; if (cls) span.className = cls; return span; };
const name = (s: string) => { const span = words(s); span.translate = false; return span; };

// ---- What the engine last said of each stop ----
/** `at`: when it answered (Date.now(); 0: never), `tried`: when it was last asked, `rows`: its departures then;
 *  `failed`: the last time it was asked, the engine could not be reached ('off': there is none, switched off). */
interface Live { at: number; tried: number; rows: FavDep[]; failed?: 'off' | true }
const live = new Map<string, Live>();
// The rows on show, by stop: what to draw the countdowns into
const shown = new Map<string, { stop: FavStop; el: HTMLElement }>();
let busy = false, again = false;

/** A stop's line under its name: the next departures as countdowns, or why there are none. */
function paint(id: string) {
  const s = shown.get(id);
  if (!s) return;
  const c = live.get(id), now = nowMs();
  let rows = c ? pick(s.stop, c.rows, now) : [];
  const old = !!c && c.at > 0 && stale(c.at, Date.now());
  // The engine did not answer the last time it was asked, and what it said before is old or gone by: the timetable
  // kept for offline use (offline-timetables.ts), when there is one, labelled with when it was kept
  // (not with the engine switched off: then there is nothing to stand in for)
  const failing = c?.failed === true;
  const keptNow = failing && (old || !rows.length) ? keptBoard(id) : null;
  const kept = keptNow ? pick(s.stop, keptNow.deps.map((d) => favDep(asBoardDeparture(d))), now) : [];
  if (keptNow && kept.length) {
    rows = kept;
    const sig = `kept${keptNow.at}|` + rows.map((d) => `${d.line}|${minutesTo(d.time, now)}`).join(',');
    if (s.el.dataset.sig === sig) return;
    s.el.dataset.sig = sig;
    s.el.classList.add('stale');
    s.el.replaceChildren(words(timetableLabel(keptNow.at), 'fav-age'), ' · ', ...deps(rows, now));
    return;
  }
  // (the same words again: left as they are, so that the list does not change under a finger or a screen reader)
  const sig = !c ? 'load' : !c.at ? 'none' : rows.map((d) => `${d.line}|${minutesTo(d.time, now)}`).join(',') + (old ? `|old${Math.floor((Date.now() - c.at) / 60000)}` : '') + (rows.length ? '' : 'empty');
  if (s.el.dataset.sig === sig) return;
  s.el.dataset.sig = sig;
  s.el.classList.toggle('stale', old || (!!c && !c.at));
  if (!c) { s.el.replaceChildren(words('Loading departures…')); return; }
  if (!c.at) { s.el.replaceChildren(words('Departures could not be loaded.')); return; }
  const ago = old ? [words(`${Math.max(1, Math.floor((Date.now() - c.at) / 60000))} min ago`, 'fav-age'), ' · '] : [];
  // (old, and all it knew has gone by: it does not know whether there are none, it could not ask)
  if (!rows.length) { s.el.replaceChildren(...ago, words(old ? 'Departures could not be loaded.' : 'No departures in the next hours.')); return; }
  // (the age first: where the line is cut or wraps, it is the last to go)
  s.el.replaceChildren(...ago, ...deps(rows, now));
}
/** The departures as countdowns: "9 in 3 min · 10 in 7 min". */
function deps(rows: FavDep[], now: number): (Node | string)[] {
  const out: (Node | string)[] = [];
  rows.forEach((d, i) => {
    if (i) out.push(' · ');
    const min = minutesTo(d.time, now);
    const dep = document.createElement('span');
    const line = document.createElement('b');
    line.translate = false; // lines, as written
    line.textContent = d.line;
    // (an hour or more away: the time itself, not "in 540 min")
    dep.append(line, ' ', min >= 60 ? name(fmtTime(d.time)) : words(min < 1 ? 'Now' : `in ${min} min`));
    out.push(dep);
  });
  return out;
}
const paintAll = () => { for (const id of shown.keys()) paint(id); };

/** Asks the engine for the stops on show whose departures are due, one at a time. Called while it is at work (stops
 *  newly shown, a tick): it goes round once more when it is done. */
async function refreshDue() {
  if (busy) { again = true; return; }
  busy = true;
  try {
    do {
      again = false;
      for (const { stop } of [...shown.values()]) {
        if (!visible()) break;
        if (!shown.has(stop.id)) continue; // (not on show any more, "Show fewer": not asked for)
        const had = live.get(stop.id);
        const st = { name: stop.name, edges: [] }; // (the stop as a whole: no edge of it is asked for)
        // A stop never answered takes a board loaded in the last minute (by a card that is open or was) as it is,
        // with the time it was really asked: it is due again 30 s after that, as an answer of its own would be
        const seed = !had?.at ? KANTE_BOARD.recent(stop.id, st) : null, seedAt = seed ? KANTE_BOARD.recentAt(stop.id) : null;
        if (seed && seedAt) { live.set(stop.id, { at: seedAt, tried: seedAt, rows: seed.map(favDep) }); paint(stop.id); continue; }
        if (had && !due(had.tried, Date.now())) continue;
        const tried = Date.now();
        try {
          const board = await KANTE_BOARD.load(stop.id, st);
          live.set(stop.id, { at: Date.now(), tried, rows: board.map(favDep) });
        } catch (e) {
          // (no connection, an engine that is busy or off: what was there stays, and it is asked again in its turn)
          live.set(stop.id, { at: had?.at ?? 0, tried, rows: had?.rows ?? [], failed: engineFailure(e) === 'off' ? 'off' : true });
        }
        paint(stop.id);
      }
    } while (again && visible());
  } finally { busy = false; again = false; }
}

// ---- Keeping them fresh only while they are seen ----
let timer = 0;
/** The search list is open with rows of ours in it, and the page is shown. */
function visible() {
  return !document.hidden && list.classList.contains('open') && [...shown.values()].some((s) => s.el.isConnected);
}
function tick() {
  if (!visible()) { clearInterval(timer); timer = 0; return; }
  paintAll();
  void refreshDue();
}
function watch() {
  if (!visible()) return;
  if (!timer) timer = window.setInterval(tick, TICK_MS);
  paintAll();
  void refreshDue();
}

// ---- The list in the search ----
let all = false;
const open = (e: FavStop) => {
  if (!FAV_STOPS.has(e.id)) { render(); return; } // removed in another tab meanwhile
  clearTimeout(searchState.debounce);
  typeAheadOff();
  list.classList.remove('open');
  blurSearch();
  void openBoardById(e.id).then((ok) => { if (!ok) showToast('This stop’s departures are not on the map.'); });
};
function row(e: FavStop) {
  const sub = document.createElement('span');
  sub.className = 'fav-deps';
  shown.set(e.id, { stop: e, el: sub });
  const li = listRow(ICON, [name(e.name)], [sub], () => open(e), () => {
    if (!FAV_STOPS.remove(e.id)) showToast(CANT); // (removed: the change redraws the list, start())
  }, 'Remove from your stops');
  return li;
}
/** Nothing typed, where to: your stops with their next departures (the first few, then "Show all"). */
export function renderFavouriteStops(field: TripField) {
  shown.clear();
  if (field !== 'to' || settingRole()) return;
  const stops = FAV_STOPS.list();
  if (!stops.length) return;
  const top = head('Your stops', false);
  if (stops.length > SHOWN) {
    const more = document.createElement('button');
    more.type = 'button';
    more.className = 'hist-clear';
    more.textContent = all ? 'Show fewer' : 'Show all';
    more.tabIndex = -1;
    onTap(more, () => { all = !all; render(); });
    top.append(more);
  }
  list.append(top, ...(all ? stops : stops.slice(0, SHOWN)).map(row));
  list.classList.add('open');
  // (drawn from what the engine last said, at once; what is due is asked once the list is on show)
  queueMicrotask(watch);
}

// ---- Settings › Your stops ----
const setBox = document.getElementById('favStops')!;
const setList = document.getElementById('favStopsList')!;
const setStatus = document.getElementById('favStopsStatus')!;
let ids = 0;
function setBtn(text: string, fn: () => void, named: HTMLElement, key: string) {
  const b = document.createElement('button');
  b.type = 'button';
  b.className = 'set-mini';
  b.textContent = text;
  b.dataset.fav = key; // (which button it is, for the focus to come back to it when the rows are drawn again)
  b.addEventListener('click', fn);
  // "Move up", "Remove": of which stop, in the button's own name for a screen reader ("Remove Bern"), by reference
  b.id = `favBtn${++ids}`;
  b.setAttribute('aria-labelledby', `${b.id} ${named.id}`);
  return b;
}
function status(ok: boolean) {
  setStatus.hidden = ok;
  if (!ok) setStatus.textContent = CANT;
}
function settingsRow(e: FavStop, i: number, n: number) {
  const row = document.createElement('div');
  row.className = 'set-row saved-place';
  const ic = document.createElement('span');
  ic.className = 'set-ic';
  ic.style.setProperty('--c', ICON.color);
  ic.setAttribute('aria-hidden', 'true');
  ic.innerHTML = `<svg viewBox="0 0 24 24" aria-hidden="true">${ICON.svg}</svg>`; // our own icon only
  const text = document.createElement('span');
  text.className = 'set-text';
  const b = document.createElement('b'), small = document.createElement('small');
  b.id = `favName${++ids}`;
  b.append(name(e.name));
  // what it shows: every line, or the ones pinned at it
  if (e.lines?.length) {
    small.append(...e.lines.flatMap((l, k) => [...(k ? [' · '] : []), name(l.to ? `${l.line} → ${l.to}` : l.line)]));
  } else small.append(words('All lines'));
  text.append(b, small);
  row.append(ic, text);
  const acts = document.createElement('span');
  acts.className = 'saved-acts';
  const up = setBtn('Move up', () => status(FAV_STOPS.move(e.id, -1)), b, `${e.id} up`), down = setBtn('Move down', () => status(FAV_STOPS.move(e.id, 1)), b, `${e.id} down`);
  up.disabled = i === 0;
  down.disabled = i === n - 1;
  const rm = setBtn('Remove', () => {
    if (!window.confirm('Remove this stop from your stops?')) return; // (no way back but starring it again)
    status(FAV_STOPS.remove(e.id));
  }, b, `${e.id} rm`);
  acts.append(up, down, rm);
  row.append(acts);
  return row;
}
/** Settings › Your stops: in your order; nothing at all while none is kept. */
export function renderSettings() {
  const stops = FAV_STOPS.list();
  // the button that had the focus, so that it has it again (drawn anew, the page would drop it on the body)
  const had = document.activeElement instanceof HTMLElement && setList.contains(document.activeElement) ? document.activeElement.dataset.fav ?? null : null;
  const removes = [...setList.querySelectorAll<HTMLElement>('[data-fav$=" rm"]')].map((b) => b.dataset.fav);
  setBox.hidden = !stops.length;
  setList.replaceChildren(...stops.map((e, i) => settingsRow(e, i, stops.length)));
  if (!had) return;
  const [id, action] = had.split(' ');
  const find = (key: string) => setList.querySelector<HTMLButtonElement>(`[data-fav="${key}"]:not(:disabled)`);
  // (at an end of the list the other way to move; a stop removed: the one that took its place, else the one before)
  const rm = [...setList.querySelectorAll<HTMLButtonElement>('[data-fav$=" rm"]')];
  const next = rm[Math.min(removes.indexOf(had), rm.length - 1)];
  (find(had) ?? (action === 'up' ? find(`${id} down`) : action === 'down' ? find(`${id} up`) : null) ?? (action === 'rm' ? next : null))?.focus();
}

/** What this part of the page does when it starts (main.ts calls it, in the order the parts start). */
export function start() {
  renderSettings();
  // "Show all" lasts while the search is open: not while the focus only moves into the list (a screen reader, a keyboard)
  const leave = (e: FocusEvent) => {
    const to = e.relatedTarget as Node | null;
    if (to && (list.contains(to) || to === inputs.to)) return;
    all = false;
  };
  inputs.to.addEventListener('blur', leave);
  list.addEventListener('focusout', leave);
  // starred, pinned, moved or removed here, on a board, or in another tab: the settings and the open list follow
  FAV_STOPS.KEY.onChange(() => {
    renderSettings();
    if (list.classList.contains('open') && !inputs[searchState.field].value.trim()) render();
  });
  // shown again, or back online: what is due is asked at once, as an open board does
  // (hidden: the countdowns stop at once, not at the next tick)
  document.addEventListener('visibilitychange', () => {
    if (document.hidden) { clearInterval(timer); timer = 0; } else if (shown.size) watch();
  });
  // back online: only what is due is asked, as at any tick (a connection that comes and goes does not make it more)
  addEventListener('online', () => { if (shown.size) watch(); });
  // the timetable kept for offline use changed (kept anew, removed): drawn again from it where it is shown
  onKept(paintAll);
}
