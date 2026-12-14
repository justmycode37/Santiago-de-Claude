// ---- STAND-IN for stream X (docs/dach/plan.md): until src/regions.ts and the station identity module land
//      (docs/dach/contracts.md), this says the country a station is in and what each country's data has (plan
//      decision 12). Same intent, small on purpose: swap the imports for X's modules when they land and delete this
//      file. Pure: no DOM, nothing runs as it loads (the tests import it). ----

/** A country the app may cover. Liechtenstein's stops are in the Swiss timetable and sold by SBB. */
export type Country = 'CH' | 'LI' | 'DE' | 'AT';

/** What a country's data has (plan decision 12: the app hides what a region lacks). */
export interface RegionCaps {
  /** Live times. */
  live: boolean;
  /** A coach order (train formation). */
  formation: boolean;
  /** An occupancy forecast. */
  occupancy: boolean;
  /** A price per journey (Switzerland: transport.opendata.ch). */
  farePerJourney: boolean;
}
const ALL: RegionCaps = { live: true, formation: true, occupancy: true, farePerJourney: true };
const CAPS: Record<Country, RegionCaps> = {
  CH: ALL,
  LI: ALL,
  DE: { live: true, formation: false, occupancy: false, farePerJourney: false },
  AT: { live: false, formation: false, occupancy: false, farePerJourney: false },
};
/** What the data of `country` has; a country not known: nothing beyond the timetable. */
export const capsOf = (country: Country | null | undefined): RegionCaps =>
  (country && CAPS[country]) || { live: false, formation: false, occupancy: false, farePerJourney: false };

const PREFIX: Record<string, Country> = { ch: 'CH', li: 'LI', de: 'DE', at: 'AT' };
/** UIC country codes (the first two digits of a 7-digit station number, as EVA/IBNR numbers have them). */
const UIC: Record<string, Country> = { 85: 'CH', 80: 'DE', 81: 'AT' };

/**
 * The country of a station or stop by its id: the engine's Swiss "st:Parentch:1:sloid:7000", a SLOID
 * "ch:1:sloid:7000", a DHID / IFOPT "de:05315:11201", "at:49:1349:0:1", or a 7-digit UIC / EVA number (85… CH,
 * 80… DE, 81… AT). null when the id does not say.
 */
export function countryOfId(id: string | number | null | undefined): Country | null {
  const s = String(id ?? '').trim();
  if (!s) return null;
  const uic = /^0?(8[015])\d{5}$/.exec(s);
  if (uic) return UIC[uic[1]];
  const m = /^(?:st:)?(?:parent)?([a-z]{2})[:_]/i.exec(s);
  return (m && PREFIX[m[1].toLowerCase()]) || null;
}

/** What is read of a stop call: its quay's ids (and a country, once the engine sends one: contracts.md). */
export interface CallLike { quay?: { stationId?: string; sloid?: string; id?: string; country?: string } | null }
/** The country a stop call is in: the engine's own word when it sends one, else its station's id, its SLOID, its quay id. */
export function countryOfCall(c: CallLike | null | undefined): Country | null {
  const q = c?.quay;
  if (!q) return null;
  const own = String(q.country || '').toUpperCase();
  if (own in CAPS) return own as Country;
  return countryOfId(q.stationId) || countryOfId(q.sloid) || countryOfId(q.id);
}

/** What the data has at a stop call, or at a station by its id. A stop whose country the id does not say is taken
 *  as the Swiss timetable's: its foreign stations (Milano Centrale 8300046, Paris Gare de Lyon) keep what they had
 *  before Germany and Austria came. */
export const capsAt = (c: CallLike | null | undefined): RegionCaps => capsOf(countryOfCall(c) ?? 'CH');
export const capsAtId = (id: string | number | null | undefined): RegionCaps => capsOf(countryOfId(id) ?? 'CH');

/** A station's EVA (UIC) number, which DB's and ÖBB's shops take: a 7-digit 80… / 81… / 85… id, else null. */
export function evaOf(id: string | number | null | undefined): string | null {
  const m = /^0?(8[015]\d{5})$/.exec(String(id ?? '').trim());
  return m ? m[1] : null;
}

/**
 * The countries the engine covers. X will read them from the engine's meta; until then Switzerland only, or what the
 * page's address asks for in development (`?regions=CH,DE,AT`): the settings and wording for Germany and Austria can
 * be looked at before the engine has them.
 */
export function coveredCountries(search = (globalThis as { location?: { search: string } }).location?.search || ''): Set<Country> {
  const asked = new URLSearchParams(search).get('regions');
  const out = new Set<Country>(['CH', 'LI']);
  if (asked) for (const c of asked.toUpperCase().split(/[,\s]+/)) if (c in CAPS) out.add(c as Country);
  return out;
}
