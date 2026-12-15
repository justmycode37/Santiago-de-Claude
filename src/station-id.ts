// ---------- A station's identity ----------
// One string names a station through the app, the StationId: the id the engine gives and takes ("st:" and the
// station's own id in the timetable), so it goes to the engine as it is. The forms (docs/engine-contract.md, "Station ids"):
//
//   st:Parentch:1:sloid:7000     a Swiss station (the Swiss registry's SLOID ch:1:sloid:7000; UIC number 8507000)
//   st:de:11000:900003201        a German one: the first three fields of its DHID
//   st:at:49:1349                an Austrian one: the first three fields of its IFOPT
//   st:Parent8014584             a station abroad the Swiss timetable knows by its UIC number (80: Germany)
//
// What the app holds from before, and what its Swiss services ask for, are other spellings of the first:
//
//   st:8507000                   in share links and saved journeys (a UIC number after "st:")
//   8507000, "8507000"           the UIC number: platforms.js, 3D stations, the SBB ticket link, the board widget
//   ch:1:sloid:7000, de:11000:900003201:2:8   a registry key, also a boarding point's (its station is its start)
//
// stationId() takes any of them to the one StationId, so that a link or a saved journey made before still finds
// its station, and two spellings of one station compare equal. uicOf() gives Swiss services the number they know,
// as src/engine.ts's uicOf does, and null for every station they do not have. No table and no request: the id says
// it. (Where two feeds name one station under two ids, the engine keeps one and still takes the other.)

/** A station's id through the app: "st:…", as the engine gives and takes it. Made by stationId(). */
export type StationId = string & { readonly __stationId: true };

const SWISS = /^Parentch:1:sloid:(\d{1,5})$/;
const KEY = /^([a-z]{2}):[^:\s]+:[^:\s]+/; // a registry key's start: a country, and two fields

/** A UIC station number's country ("ch" for 85…): its first two digits. Null for a number that is not one (seven
 *  digits) or a country not in the table. */
const UIC_COUNTRY: Record<string, string> = {
  51: 'pl', 54: 'cz', 55: 'hu', 56: 'sk', 70: 'gb', 71: 'es', 74: 'se', 76: 'no', 78: 'hr', 79: 'si',
  80: 'de', 81: 'at', 82: 'lu', 83: 'it', 84: 'nl', 85: 'ch', 86: 'dk', 87: 'fr', 88: 'be',
};
const uicNumber = (s: string): number | null => (/^0?\d{7}$/.test(s) ? Number(s) : null);
const swiss = (n: number) => n > 8500000 && n < 8600000;

/** The station of a registry key (a station's or one of its boarding points'): its first three fields, four of a
 *  SLOID (whose third is the word "sloid"); null when it is not one. */
function keyStation(key: string): string | null {
  if (!KEY.test(key)) return null;
  const f = key.split(':');
  const n = f[2] === 'sloid' ? 4 : 3;
  // (the Swiss feed's made-up boarding points, "ch:1:sloid:7000_gen:…", name their stop before the underscore; so
  // does DELFI's twin of a station, "de:06412:10_G")
  const head = f.slice(0, n).join(':').split('_')[0];
  return head.split(':').length === n && head.split(':').every(Boolean) ? head : null;
}

/** The body of a station id (what follows "st:") for a registry key: Swiss stations are "Parent" and the SLOID. */
const bodyOfKey = (key: string) => (key.startsWith('ch:1:sloid:') ? 'Parent' + key : key);

/**
 * The StationId of anything that names a station: an engine id, a stored id of old ("st:8507000"), a UIC number
 * (8507000, "8507000"), a registry key ("de:11000:900003201", also a boarding point's). Null for anything else
 * (an address's id, a coordinate, nothing).
 */
export function stationId(raw: string | number | null | undefined): StationId | null {
  if (raw == null) return null;
  let s = String(raw).trim();
  if (!s) return null;
  const tagged = s.startsWith('st:');
  if (tagged) s = s.slice(3);
  if (!s || /\s/.test(s)) return null;
  // a UIC number, with or without "st:" (and "Parent", as the Swiss feed has the stations abroad)
  const n = uicNumber(s.startsWith('Parent') ? s.slice(6) : s);
  if (n != null) return (swiss(n) ? `st:Parentch:1:sloid:${n - 8500000}` : `st:Parent${n}`) as StationId;
  // a registry key, a station's or a boarding point's; "Parent…" and "P…" are how feeds name the station's row
  const bare = s.startsWith('Parent') ? s.slice(6) : /^P[a-z]{2}:/.test(s) ? s.slice(1) : s;
  const key = keyStation(bare);
  if (key) return ('st:' + bodyOfKey(key)) as StationId;
  // anything else the engine named a station by: kept as it is; without "st:" it is not known to be a station
  return tagged ? ('st:' + s) as StationId : null;
}

/** Whether two spellings name the same station (null and what is no station are equal to nothing). */
export function sameStation(a: string | number | null | undefined, b: string | number | null | undefined): boolean {
  const x = stationId(a);
  return x != null && x === stationId(b);
}

/** The UIC number ("8507000") of a Swiss station, for what goes by it: the platform data of old, the 3D stations,
 *  the SBB ticket link, the board widget, fares. Null for every other station (as src/engine.ts's uicOf). */
export function uicOf(id: string | number | null | undefined): string | null {
  const m = SWISS.exec(stationId(id)?.slice(3) ?? '');
  return m ? String(8500000 + Number(m[1])) : null;
}

/** The UIC (EVA) number a station's id carries, of any country ("8507000" of st:Parentch:1:sloid:7000, "8000105" of
 *  st:Parent8000105 or of the number itself): what the railways' shops take. Null for an id that has none: a German
 *  or Austrian registry key, whose number the engine sends beside it (`Quay.stationNumber`, src/ticket-links.ts). */
export function uicNumberOf(id: string | number | null | undefined): string | null {
  const body = stationId(id)?.slice(3);
  if (!body) return null;
  const swissStation = SWISS.exec(body);
  if (swissStation) return String(8500000 + Number(swissStation[1]));
  const n = uicNumber(body.startsWith('Parent') ? body.slice(6) : body);
  return n != null ? String(n) : null;
}

/** The StationId of a Swiss UIC number, null for any other number (as src/engine.ts's stationIdOf). */
export function stationOfUic(uic: string | number | null | undefined): StationId | null {
  const n = uic == null ? null : uicNumber(String(uic).trim());
  return n != null && swiss(n) ? stationId(n) : null;
}

/** The station's key in its country's registry: "ch:1:sloid:7000", "de:11000:900003201", "at:49:1349". Null where
 *  the id is none (a station abroad the Swiss timetable knows by its number only). */
export function registryKeyOf(id: string | number | null | undefined): string | null {
  const body = stationId(id)?.slice(3);
  if (!body) return null;
  return keyStation(body.startsWith('Parent') ? body.slice(6) : body);
}

/** The station's country, ISO 3166-1 alpha-2 in lowercase ("ch", "de", "at"): its registry key's, else its UIC
 *  number's. Null where the id does not say. */
export function countryOf(id: string | number | null | undefined): string | null {
  const body = stationId(id)?.slice(3);
  if (!body) return null;
  const key = registryKeyOf(id);
  if (key) return key.slice(0, 2);
  const n = uicNumber(body.startsWith('Parent') ? body.slice(6) : body);
  return n != null ? UIC_COUNTRY[String(n).slice(0, 2)] ?? null : null;
}

/** Every spelling an older build of the app may hold for the station (its StationId first): what a stored list is
 *  searched by. */
export function spellingsOf(id: string | number | null | undefined): string[] {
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
export function engineIdOf(raw: string | number | null | undefined): string | null {
  if (raw == null) return null;
  const s = String(raw).trim();
  if (s.startsWith('st:') && s.length > 3 && !/\s/.test(s) && uicNumber(s.slice(3)) == null) return s;
  return stationId(s);
}

/** Whether it names a station (an engine id, a number, a registry key): what stationId() takes. */
export const isStation = (raw: string | number | null | undefined): boolean => stationId(raw) !== null;
/** Whether it is an engine's id of a station ("st:…"): what a place kept with its engine id (`kanteId`) holds when
 *  it is a station, and not an address ("addr:…"), a place ("poi:…") or a boarding point's key. */
export const isStationId = (raw: string | null | undefined): raw is string => typeof raw === 'string' && raw.startsWith('st:') && stationId(raw) !== null;

/**
 * The key the app's lists and its Swiss data go by for a station: its UIC number where it is a Swiss one ("8507000":
 * platforms.bin, the 3D stations, Scan, the board widget), else the engine's id of it as given. Either spelling goes
 * back to the station with stationId() / engineIdOf(). '' for nothing; what names no station is kept as it is.
 */
export function stopKeyOf(raw: string | number | null | undefined): string {
  return uicOf(raw) ?? engineIdOf(raw) ?? (raw == null ? '' : String(raw).trim());
}

/**
 * The ids to ask the engine for a stop key by, in order, until one is known there. A Swiss number is two: the
 * station's row ("st:Parentch:1:sloid:7000"), and the stop itself where it is no part of a larger station
 * ("st:ch:1:sloid:7000"); anything else is the one id.
 */
export function engineIdsOf(key: string | number | null | undefined): string[] {
  const st = stationOfUic(key);
  if (st) return [st, st.replace('Parent', '')];
  const id = engineIdOf(key);
  return id ? [id] : [];
}
