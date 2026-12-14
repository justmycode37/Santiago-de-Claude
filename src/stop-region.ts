// ---- What the data has at a stop: its country (src/station-id.ts) and that country's region (src/regions.ts),
//      plan decision 12: the app hides what a region lacks (Germany: no coach order, no occupancy, no fare per
//      journey; Austria: no live data either). docs/dach/contracts.md. Pure: no DOM, nothing runs as it loads. ----
import { countryOf } from './station-id.ts';
import { onRegions, regionHas, regionOfCountry, regions, type Region, type RegionFeature } from './regions.ts';
import { coverage, onCoverage } from './map-regions.ts';

/** What is read of a stop call: its quay's ids. */
export interface CallLike { quay?: { stationId?: string; sloid?: string; id?: string } | null }

/** The country a stop call is in, lowercase ("ch", "de", "at"): its station's id, else its boarding point's (SLOID,
 *  DHID), else its quay id. null when none of them says. */
export function countryOfCall(c: CallLike | null | undefined): string | null {
  const q = c?.quay;
  return q ? countryOf(q.stationId) || countryOf(q.sloid) || countryOf(q.id) : null;
}

/** The region whose data a station of `country` is in. A country no region lists, or none known, is the first
 *  region's: the stations abroad the Swiss timetable has (Milano Centrale, Paris Gare de Lyon) keep what they had
 *  before Germany and Austria came. */
const regionOf = (country: string | null): Region => regionOfCountry(country) ?? regions()[0];

/** Whether the data has `feature` ('formation', 'occupancy', 'fare', 'live') at a stop call. */
export const hasAtStop = (c: CallLike | null | undefined, feature: RegionFeature): boolean => regionHas(regionOf(countryOfCall(c)), feature);
/** The same at a station by its id (an engine id, a UIC number, a registry key). */
export const hasAtStation = (id: string | number | null | undefined, feature: RegionFeature): boolean => regionHas(regionOf(countryOf(id)), feature);

/** The countries the app covers, lowercase: the engine's regions', and the map's (src/map-regions.ts, G's stand-in,
 *  which also takes `?regions=ch,de,at` in the address for a test) until G reads them from src/regions.ts. */
export const coveredCountries = (): Set<string> => new Set([...regions().flatMap((r) => r.countries), ...coverage().map((r) => r.id)]);
/** fn() is called when the covered countries may have changed; returns its remover. */
export function onCoveredCountries(fn: () => void): () => void {
  const a = onRegions(fn), b = onCoverage(fn);
  return () => { a(); b(); };
}

/** A station's EVA (UIC) number, which DB's and ÖBB's shops take: a 7-digit 80… / 81… / 85… id, else null. (Where
 *  German and Austrian stations' numbers come from is stream A's: contracts.md.) */
export function evaOf(id: string | number | null | undefined): string | null {
  const m = /^0?(8[015]\d{5})$/.exec(String(id ?? '').trim());
  return m ? m[1] : null;
}
