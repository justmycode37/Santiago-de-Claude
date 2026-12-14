// ---- The address that opens a stop's departures in the app ('#go=board&id=<the stop's key>': a tap on the Android
//      app's departures widget, src/app/board-widget.ts; main.ts opens it with openBoardById()). The key
//      (src/station-id.ts stopKeyOf()) is a Swiss stop's UIC number, as every widget placed so far has it, and the
//      engine's id of a station anywhere else ('#go=board&id=st:de:11000:900003201', its colons as they are or
//      escaped). Pure: no page, no engine. ----
import { isStationId, stopKeyOf } from './station-id.ts';

/** The address for a stop's key. */
export const boardLink = (key: string) => '#go=board&id=' + (/^\d{7}$/.test(key) ? key : encodeURIComponent(key).replace(/%3A/g, ':'));

/** The stop a tap on the widget opens: its key (a UIC number, or an engine id of a station), or null. */
export function boardOf(hash: string): string | null {
  const m = /^#go=board&id=([^&#\s]{1,160})$/.exec(hash);
  if (!m) return null;
  if (/^\d{7}$/.test(m[1])) return m[1];
  let id: string;
  try { id = decodeURIComponent(m[1]); } catch { return null; }
  // (only what the engine names a station by: nothing else of a link's making is asked for)
  // eslint-disable-next-line no-control-regex
  return id.length <= 120 && !/[\s\u0000-\u001f\u007f]/.test(id) && isStationId(id) ? stopKeyOf(id) : null;
}
