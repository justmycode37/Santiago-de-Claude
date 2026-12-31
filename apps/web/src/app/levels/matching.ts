// The search in the list of stations.
/** A station with levels, and how near one looks at it. */
export interface Place {
  key: string;
  name: string;
  at: LngLat;
  zoom: number;
}
/** Without accents, capitals and signs: "zurich" finds Zürich HB, "st gallen" St. Gallen. */
export const fold = (s: string) =>
  s
    .normalize('NFD')
    .replace(/\p{M}/gu, '')
    .toLowerCase()
    .replace(/[^\p{L}\p{N}]+/gu, ' ')
    .trim();
export const matching = (all: readonly Place[], query: string) =>
  ((q) => (q ? all.filter((p) => fold(p.name).includes(q)) : [...all]))(fold(query));
