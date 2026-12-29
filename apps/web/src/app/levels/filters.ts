// What the map writes on the land of its own accord and never gives way (stops, platform numbers) is filtered out where a level is open. Ours is known by its shape, not remembered:
// after the graphics chip has lost all, the map builds its style again with the filters as they were, ours among them.
import type { FilterSpecification } from 'maplibre-gl';

type Area = GeoJSON.MultiPolygon;
type Filter = FilterSpecification | null | undefined;
const isOurs = (f: unknown) =>
  Array.isArray(f) && f.length === 2 && f[0] === '!' && Array.isArray(f[1]) && f[1][0] === 'within';
/** The layer's own filter. */
export function without(f: Filter): FilterSpecification | null {
  if (!f || isOurs(f)) return null;
  const all = f as unknown[];
  return all[0] === 'all' && all.length === 3 && isOurs(all[2]) ? (all[1] as FilterSpecification) : f;
}
/** The same, but for what lies in `area`; null: all of it. */
export function outside(f: Filter, area: Area | null): FilterSpecification | null {
  const own = without(f);
  if (!area) return own;
  const out = ['!', ['within', area]];
  return (own ? ['all', own, out] : out) as unknown as FilterSpecification;
}
