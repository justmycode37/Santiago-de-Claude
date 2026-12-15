// ---------- A station's identity ----------
// One StationId names a station through the app ("st:" + the station's timetable id, docs/engine-contract.md):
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
  const n = uicNumber(stripParent(s));
  if (n != null) return (swiss(n) ? `st:Parentch:1:sloid:${n - 8500000}` : `st:Parent${n}`) as StationId;
  const bare = s.startsWith('Parent') ? s.slice(6) : /^P[a-z]{2}:/.test(s) ? s.slice(1) : s;
  const key = keyStation(bare);
  if (key) return ('st:' + (key.startsWith('ch:1:sloid:') ? 'Parent' + key : key)) as StationId;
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

/** Preserves engine-issued "st:…" verbatim (e.g. non-parent Swiss stops); canonicalizes legacy "st:8507000" & others. */
export function engineIdOf(raw: Raw): string | null {
  if (raw == null) return null;
  const s = String(raw).trim();
  if (s.startsWith('st:') && s.length > 3 && !/\s/.test(s) && uicNumber(s.slice(3)) == null) return s;
  return stationId(s);
}

export const isStation = (raw: Raw): boolean => stationId(raw) !== null;
export const isStationId = (raw: string | null | undefined): raw is string =>
  typeof raw === 'string' && raw.startsWith('st:') && stationId(raw) !== null;
export const stopKeyOf = (raw: Raw): string => uicOf(raw) ?? engineIdOf(raw) ?? (raw == null ? '' : String(raw).trim());

export function engineIdsOf(key: Raw): string[] {
  const st = stationOfUic(key);
  if (st) return [st, st.replace('Parent', '')];
  const id = engineIdOf(key);
  return id ? [id] : [];
}

/** Parses '#go=board&id=<uic|st:...>' deep links into a stop key, or null. */
export function boardOf(hash: string): string | null {
  const m = /^#go=board&id=([^&#\s]{1,160})$/.exec(hash);
  if (!m) return null;
  if (/^\d{7}$/.test(m[1])) return m[1];
  let id: string;
  try { id = decodeURIComponent(m[1]); } catch { return null; }
  // eslint-disable-next-line no-control-regex
  return id.length <= 120 && !/[\s\u0000-\u001f\u007f]/.test(id) && isStationId(id) ? stopKeyOf(id) : null;
}
