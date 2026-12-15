// ---------- A station's identity ----------
// One StationId names a station through the app ("st:" + the station's timetable id, docs/engine-contract.md, "Station ids"):
//
//   st:Parentch:1:sloid:7000                  Swiss station (SLOID ch:1:sloid:7000; UIC 8507000)
//   st:de:11000:900003201                     German station (first 3 fields of DHID)
//   st:at:49:1349                             Austrian station (first 3 fields of IFOPT)
//   st:Parent8014584                          foreign station in Swiss timetable by UIC (80 = DE)
//
// Other spellings held by older links/storage or Swiss services:
//   st:8507000                                legacy share links & saved journeys
//   8507000, "8507000"                        UIC number (platforms.bin, 3D stations, SBB link, widget)
//   ch:1:sloid:7000, de:11000:900003201:2:8   registry key (station or boarding point)
//
// stationId() takes any of them to the one StationId, so that a link or a saved journey made before still finds
// its station, and two spellings of one station compare equal. uicOf() gives Swiss services the number they know,
// and null for every station they do not have. No table and no request: the id says it. (Where two feeds name one
// station under two ids, the engine keeps one and still takes the other.)

export type StationId = string & { readonly __stationId: true };
type Raw = string | number | null | undefined;

const SWISS = /^Parentch:1:sloid:(\d{1,5})$/;
const KEY = /^([a-z]{2}):[^:\s]+:[^:\s]+/;
const UIC_COUNTRY: Record<string, string> = {
  51: 'pl', 54: 'cz', 55: 'hu', 56: 'sk', 70: 'gb', 71: 'es', 74: 'se', 76: 'no', 78: 'hr', 79: 'si',
  80: 'de', 81: 'at', 82: 'lu', 83: 'it', 84: 'nl', 85: 'ch', 86: 'dk', 87: 'fr', 88: 'be',
};
const uicNumber = (s: string): number | null => (/^0?\d{7}$/.test(s) ? Number(s) : null);
const swiss = (n: number) => n > 8500000 && n < 8600000;
const stripParent = (s: string) => (s.startsWith('Parent') ? s.slice(6) : s);

function keyStation(key: string): string | null {
  if (!KEY.test(key)) return null;
  const f = key.split(':');
  const n = f[2] === 'sloid' ? 4 : 3;
  // Strip generated quay / DELFI twin suffixes ("ch:1:sloid:7000_gen:…", "de:06412:10_G")
  const head = f.slice(0, n).join(':').split('_')[0];
  return head.split(':').length === n && head.split(':').every(Boolean) ? head : null;
}

export function stationId(raw: Raw): StationId | null {
  if (raw == null) return null;
  let s = String(raw).trim();
  if (!s) return null;
  const tagged = s.startsWith('st:');
  if (tagged) s = s.slice(3);
  if (!s || /\s/.test(s)) return null;
  // a UIC number, with or without "st:" (and "Parent", as the Swiss feed has the stations abroad)
  const n = uicNumber(stripParent(s));
  if (n != null) return (swiss(n) ? `st:Parentch:1:sloid:${n - 8500000}` : `st:Parent${n}`) as StationId;
  // a registry key, a station's or a boarding point's; "Parent…" and "P…" are how feeds name the station's row
  const bare = s.startsWith('Parent') ? s.slice(6) : /^P[a-z]{2}:/.test(s) ? s.slice(1) : s;
  const key = keyStation(bare);
  if (key) return ('st:' + (key.startsWith('ch:1:sloid:') ? 'Parent' + key : key)) as StationId;
  // anything else the engine named a station by: kept as it is; without "st:" it is not known to be a station
  return tagged ? ('st:' + s) as StationId : null;
}

export function sameStation(a: Raw, b: Raw): boolean {
  const x = stationId(a);
  return x != null && x === stationId(b);
}

export function uicOf(id: Raw): string | null {
  const m = SWISS.exec(stationId(id)?.slice(3) ?? '');
  return m ? String(8500000 + Number(m[1])) : null;
}

/** The UIC (EVA) number a station's id carries, of any country ("8507000" of st:Parentch:1:sloid:7000, "8000105" of
 *  st:Parent8000105 or of the number itself): what the railways' shops take. Null for an id that has none: a German
 *  or Austrian registry key, whose number the engine sends beside it (`Quay.stationNumber`, src/ticket-links.ts). */
export function uicNumberOf(id: Raw): string | null {
  const body = stationId(id)?.slice(3);
  if (!body) return null;
  const m = SWISS.exec(body);
  if (m) return String(8500000 + Number(m[1]));
  const n = uicNumber(stripParent(body));
  return n != null ? String(n) : null;
}

export function stationOfUic(uic: Raw): StationId | null {
  const n = uic == null ? null : uicNumber(String(uic).trim());
  return n != null && swiss(n) ? stationId(n) : null;
}

export function registryKeyOf(id: Raw): string | null {
  const body = stationId(id)?.slice(3);
  return body ? keyStation(stripParent(body)) : null;
}

export function countryOf(id: Raw): string | null {
  const body = stationId(id)?.slice(3);
  if (!body) return null;
  const key = keyStation(stripParent(body));
  if (key) return key.slice(0, 2);
  const n = uicNumber(stripParent(body));
  return n != null ? UIC_COUNTRY[String(n).slice(0, 2)] ?? null : null;
}

export function spellingsOf(id: Raw): string[] {
  const st = stationId(id);
  if (!st) return [];
  const uic = uicOf(st);
  return uic ? [st, 'st:' + uic, uic] : [st];
}

// ---- what goes to the engine, and what the app's lists go by (docs/storage.md, "Station ids") ----

/**
 * What goes to the engine for a station the app holds: the engine's own id as it gave it, untouched (any "st:…"
 * that is not a number of old), else stationId()'s. An id the engine gave is not respelled: a Swiss stop that has no
 * parent row is "st:ch:1:sloid:91187" there, which stationId() spells with "Parent" (the two compare equal, but the
 * engine takes only its own). Null for what names no station.
 */
export function engineIdOf(raw: Raw): string | null {
  if (raw == null) return null;
  const s = String(raw).trim();
  if (s.startsWith('st:') && s.length > 3 && !/\s/.test(s) && uicNumber(s.slice(3)) == null) return s;
  return stationId(s);
}

export const isStation = (raw: Raw): boolean => stationId(raw) !== null;
export const isStationId = (raw: string | null | undefined): raw is string =>
  typeof raw === 'string' && raw.startsWith('st:') && stationId(raw) !== null;
/**
 * The key the app's lists and its Swiss data go by for a station: its UIC number where it is a Swiss one ("8507000":
 * platforms.bin, the 3D stations, Scan, the board widget), else the engine's id of it as given. Either spelling goes
 * back to the station with stationId() / engineIdOf(). '' for nothing; what names no station is kept as it is.
 */
export const stopKeyOf = (raw: Raw): string => uicOf(raw) ?? engineIdOf(raw) ?? (raw == null ? '' : String(raw).trim());

/**
 * The ids to ask the engine for a stop key by, in order, until one is known there. A Swiss number is two: the
 * station's row ("st:Parentch:1:sloid:7000"), and the stop itself where it is no part of a larger station
 * ("st:ch:1:sloid:7000"); anything else is the one id.
 */
export function engineIdsOf(key: Raw): string[] {
  const st = stationOfUic(key);
  if (st) return [st, st.replace('Parent', '')];
  const id = engineIdOf(key);
  return id ? [id] : [];
}

/** The stop a tap on the Android app's departures widget opens ('#go=board&id=<the stop's key>', src/app/board-widget.ts;
 *  main.ts opens it with openBoardById()): a Swiss stop's UIC number, or an engine id of a station anywhere else
 *  ('#go=board&id=st:de:11000:900003201', colons raw or escaped), or null. */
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
