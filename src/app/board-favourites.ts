// ---- Your stops on a stop's departure board (platforms.ts openPlatform()): the star in the card's head that keeps the
//      stop (src/favourite-stops.ts), and, once it is kept, a pin beside each departure that keeps that line towards
//      that place: the search then shows only the pinned lines of the stop (favourite-stops-ui.ts). A pin is a button
//      of its own beside the row, not a long press on it: a screen reader reaches it, and a tap on the row still
//      follows the vehicle. ----
import { mk } from '../dom.ts';
import { showToast } from '../toast.ts';
import { lineLabel } from './journey-steps.ts';
import { FAV_STOPS, MAX_LINES, MAX_STOPS, sameLine, type FavDep, type FavLine, type FavStop } from '../favourite-stops.ts';
import type { BoardDeparture } from '../engine-departures.ts';

const CANT = 'Could not change your stops on this device.';
const STAR = '<svg viewBox="0 0 24 24" aria-hidden="true"><path d="M12 4l2.4 5 5.3.6-4 3.7 1.1 5.3L12 16l-4.8 2.6 1.1-5.3-4-3.7 5.3-.6z"/></svg>';
const PIN = '<svg viewBox="0 0 24 24" aria-hidden="true"><path d="M9 4h6l-1 5.5 3 3.5H7l3-3.5zM12 13v7"/></svg>';

/** A departure as the home screen keeps and matches it: its line as the badges read it and where it goes. */
export const favDep = (d: BoardDeparture): FavDep => ({ time: d.time, line: lineLabel(d.shown), to: d.headsign || d.towards || '', cancelled: !!d.cancelled });
const lineOf = (d: BoardDeparture): FavLine => { const f = favDep(d); return { line: f.line, to: f.to }; };
/** Whether a departure's line is pinned at its stop (null: the stop is not kept, so nothing can be pinned): for the
 *  board's rows, which are drawn again when it changes. `fav`: the stop as kept, read once for a whole drawing (not
 *  from storage for each row). */
export const pinState = (fav: FavStop | null, d: BoardDeparture): boolean | null => {
  if (!fav) return null;
  const l = lineOf(d);
  return !!fav.lines?.some((x) => sameLine(x, l));
};

// ---- The star ----
/** The star as it is now: filled when the stop is kept. Its label says what a tap does; aria-pressed what it is. */
export function paintStar(b: HTMLButtonElement, uic: string) {
  const on = FAV_STOPS.has(uic);
  b.setAttribute('aria-pressed', String(on));
  b.setAttribute('aria-label', on ? 'Remove from your stops' : 'Save this stop');
}
/** The star for a stop's card. The card hears the change (FAV_STOPS.KEY.onChange) and draws its rows again, which show a
 *  pin beside each departure once the stop is kept. */
export function starButton(uic: string, st: { name: string; mode: string }): HTMLButtonElement {
  const b = mk('button', 'pf-fav');
  b.type = 'button';
  b.innerHTML = STAR;
  paintStar(b, uic);
  b.addEventListener('click', (e) => {
    e.stopPropagation();
    if (FAV_STOPS.has(uic)) { if (!FAV_STOPS.remove(uic)) showToast(CANT); }
    else if (FAV_STOPS.add({ id: uic, name: st.name, mode: st.mode })) showToast('Stop saved. Find it in the search.');
    else showToast(FAV_STOPS.count() >= MAX_STOPS ? `You can save up to ${MAX_STOPS} stops. Remove one in Settings.` : CANT);
    paintStar(b, uic);
  });
  return b;
}

// ---- The pin beside a departure ----
let ids = 0;
/** The pin for a departure's row (null while the stop is not kept). `row` is the departure's own button: the pin's
 *  name for a screen reader is "Pin this line to your stop", then the departure's own words ("12:41 9 Wabern"). */
export function pinButton(uic: string, fav: FavStop | null, d: BoardDeparture, row: HTMLElement): HTMLButtonElement | null {
  const on = pinState(fav, d);
  if (on === null) return null;
  const b = mk('button', 'pf-pin');
  b.type = 'button';
  b.innerHTML = PIN;
  b.id = `pfPin${++ids}`;
  row.id ||= `pfRow${++ids}`;
  const paint = (pinned: boolean) => {
    b.setAttribute('aria-pressed', String(pinned));
    // (the label and the departure's words by reference: the names in it are not copied into a label the page translates)
    b.replaceChildren();
    b.insertAdjacentHTML('afterbegin', PIN);
    b.append(mk('span', 'sr-only', pinned ? 'Unpin this line' : 'Pin this line to your stop'));
    b.setAttribute('aria-labelledby', `${b.id}-t ${row.id}`);
    b.lastElementChild!.id = `${b.id}-t`;
  };
  paint(on);
  b.addEventListener('click', (e) => {
    e.stopPropagation();
    const before = FAV_STOPS.hasLine(uic, lineOf(d));
    if (!FAV_STOPS.toggleLine(uic, lineOf(d))) { showToast(!before && FAV_STOPS.get(uic)?.lines?.length === MAX_LINES ? `You can pin up to ${MAX_LINES} lines at a stop.` : CANT); return; }
    if (!before) showToast('Pinned. Your stop shows only pinned lines in the search.');
    paint(!before);
  });
  return b;
}
