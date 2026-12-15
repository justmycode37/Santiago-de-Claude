// ---- What the data has at a stop: its country (src/station-id.ts) and that country's region (src/regions.ts): the
//      app hides what a region lacks (Germany: no coach order, occupancy only of MVV's regional buses, a fare only
//      inside a network the engine prices; Austria: no live data, no fare). docs/engine-contract.md, "Regions in `GetMeta`". Pure: no DOM, nothing runs as it loads. ----
import { countryOf } from './station-id.ts';
import { onRegions, regionHas, regionOfCountry, regions, type Region, type RegionFeature } from './regions.ts';

/** What is read of a stop call: its quay's ids. */
export interface CallLike { quay?: { stationId?: string; sloid?: string; id?: string } | null }

/** The country of a boarding point, lowercase ("ch", "de", "at"): its station's id, else its own registry id (SLOID,
 *  DHID), else its quay id. null when none of them says. */
export function countryOfQuay(q: CallLike['quay']): string | null {
  return q ? countryOf(q.stationId) || countryOf(q.sloid) || countryOf(q.id) : null;
}
/** The country a stop call is in (countryOfQuay() of its boarding point). */
export const countryOfCall = (c: CallLike | null | undefined): string | null => countryOfQuay(c?.quay);

/** The region whose data a station of `country` is in. A country no region lists, or none known, is the first
 *  region's: the stations abroad the Swiss timetable has (Milano Centrale, Paris Gare de Lyon) keep what they had
 *  before Germany and Austria came. */
const regionOf = (country: string | null): Region => regionOfCountry(country) ?? regions()[0];

/** Whether the data has `feature` (a fare) at a stop call. */
export const hasAtStop = (c: CallLike | null | undefined, feature: RegionFeature): boolean => regionHas(regionOf(countryOfCall(c)), feature);
/** The tariffs of zones the engine prices in the region of a stop call (its `fareNetworks`): none where its fare is an
 *  outside service's (Switzerland's). */
export const fareNetworksAt = (c: CallLike | null | undefined): readonly string[] => regionOf(countryOfCall(c)).fareNetworks;

/** The countries the engine's regions cover, lowercase. */
export const coveredCountries = (): Set<string> => new Set(regions().flatMap((r) => r.countries));
/** fn() is called when the covered countries may have changed; returns its remover. */
export const onCoveredCountries = (fn: () => void): (() => void) => onRegions(fn);
