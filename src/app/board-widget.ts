// ---- The Android app's departures widget: a stop's next departures on the home screen. The app's BoardWidget.java
//      asks the engine for them itself (every few minutes while the phone is in use, and with its ↻), so it needs the
//      engine's id of the stop and the engine's address from here. A whole stop's card offers it (its button in the
//      card's head); a widget added from the launcher's list shows the stop whose card was opened last. A tap on the
//      widget opens that stop's card in the app ('#go=board&id=<the stop's key>': main.ts, openBoardById()). The key
//      (src/station-id.ts stopKeyOf()) is a Swiss stop's UIC number, as every widget placed so far has it, and the
//      engine's id of a station outside Switzerland ('#go=board&id=st:de:11000:900003201', its colons as they are or
//      escaped). ----
import { KANTE } from '../engine.ts';
import { KANTE_BOARD, type BoardDeparture } from '../engine-departures.ts';
import { lineLabel } from './journey-steps.ts';
import { platformKey } from '../util.ts';
import { mk } from '../dom.ts';
import { showToast } from '../toast.ts';
import { stopKeyOf } from '../station-id.ts';

/** What the widget needs of a stop. */
export interface WidgetStop {
  /** Its key (a Swiss stop's UIC number, else the engine's id): what a tap on the widget opens. */
  id: string;
  /** The engine's id of it (engine-departures.ts stationId()). */
  station: string;
  name: string;
  /** What stops there ('train', 'bus', …): kept with the stop (the widget shows no icon of it yet). */
  mode: string;
  /** The engine's address. */
  engine: string;
}
/** A departure as the widget keeps it (BoardWidget.java Dep): seconds, the badge's text, today's platform and the one
 *  planned when it changed. */
interface WidgetRow { dep: number; aimed: number; live: boolean; cancelled: boolean; line: string; to: string; plat: string; planned: string }
const rowOf = (d: BoardDeparture): WidgetRow => ({
  dep: Math.round(d.time / 1000), aimed: d.aimedDep ?? 0, live: !!d.live, cancelled: !!d.cancelled, line: lineLabel(d.shown),
  to: d.headsign || d.towards || '', plat: d.label || '',
  planned: d.plannedLabel && platformKey(d.plannedLabel) !== platformKey(d.label) ? d.plannedLabel : '',
});
interface WidgetBridge {
  /** Asks the launcher to place a widget of this stop; pinned: false where it cannot (then from its list). rows: what
   *  the card shows, for the launcher's dialog and the new widget's first rows. */
  pinBoard?(o: WidgetStop & { rows?: WidgetRow[] }): Promise<{ pinned?: boolean }>;
  /** The stop a widget added from the launcher's list shows. */
  boardSeen?(o: WidgetStop): Promise<unknown>;
}
const bridge = () => (window as unknown as { Capacitor?: { Plugins?: { AppBridge?: WidgetBridge } } }).Capacitor?.Plugins?.AppBridge;

function stopOf(uic: string, st: { name: string; mode: string }): WidgetStop | null {
  const station = KANTE_BOARD.stationId(uic);
  if (!station || !KANTE?.base) return null;
  return { id: uic, station, name: st.name, mode: st.mode, engine: KANTE.base };
}

/** A whole stop's board has loaded: the stop a widget added from the launcher's list shows. */
export function boardSeen(uic: string, st: { name: string; mode: string }) {
  const b = bridge(), s = stopOf(uic, st);
  if (b?.boardSeen && s) void b.boardSeen(s).catch(() => {});
}

const ICON = '<svg viewBox="0 0 24 24" aria-hidden="true"><rect x="3.5" y="3.5" width="7" height="7" rx="1.5"/>'
  + '<rect x="13.5" y="3.5" width="7" height="7" rx="1.5"/><rect x="3.5" y="13.5" width="7" height="7" rx="1.5"/>'
  + '<path d="M17 13.5v7M13.5 17h7"/></svg>';
/** The card's button that puts the stop's departures on the home screen; null where that cannot be done (a browser,
 *  or an app from before the widget). rows: the card's departures as they are when it is pressed. */
export function widgetButton(uic: string, st: { name: string; mode: string }, rows?: () => BoardDeparture[]): HTMLElement | null {
  const b = bridge();
  if (!b?.pinBoard) return null;
  const btn = mk('button', 'pf-widget') as HTMLButtonElement;
  btn.type = 'button';
  btn.innerHTML = ICON;
  btn.setAttribute('aria-label', `Add the departures of ${st.name} to your home screen`);
  btn.addEventListener('click', (e) => {
    e.stopPropagation();
    const s = stopOf(uic, st);
    if (!s) { showToast('The departures of this stop cannot be put on the home screen.'); return; }
    const byHand = 'Long-press your home screen, then Widgets › Santiago: it shows the stop whose departures you opened last.';
    const now = Date.now() - 30_000;
    const shown = (rows?.() ?? []).filter((d) => d.time >= now).slice(0, 8).map(rowOf);
    b.pinBoard!({ ...s, rows: shown }).then((r) => { if (!r?.pinned) showToast(byHand, 9000); }, () => showToast(byHand, 9000));
  });
  return btn;
}

/** The app icon's "Departures" (a long press on it, the Android app's shortcuts.xml): the board of the stop nearest
 *  to you, as the search's Departures chip opens it. */
export const nearbyBoards = (hash: string) => hash === '#go=departures';

/** The stop a tap on the widget opens: its key (a UIC number, or an engine id of a station), or null. */
export function boardOf(hash: string): string | null {
  const m = /^#go=board&id=([^&#\s]{1,160})$/.exec(hash);
  if (!m) return null;
  if (/^\d{7}$/.test(m[1])) return m[1];
  let id: string;
  try { id = decodeURIComponent(m[1]); } catch { return null; }
  // (only what the engine names a station by: nothing else of a link's making is asked for)
  return /^st:[\w:.-]{1,120}$/.test(id) ? stopKeyOf(id) : null;
}
