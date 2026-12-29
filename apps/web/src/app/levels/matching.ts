// The search in the list of stations.
/** Key, name, longitude, latitude, and how far it reaches from there, metres. */
export type Place = [key: string, name: string, lng: number, lat: number, reach: number];
/** Without accents, capitals and signs: "zurich" finds Zürich HB, "st gallen" St. Gallen. */
export const fold = (s: string) =>
  s
    .normalize('NFD')
    .replace(/\p{M}/gu, '')
    .toLowerCase()
    .replace(/[^\p{L}\p{N}]+/gu, ' ')
    .trim();
export const matching = (all: readonly Place[], query: string) =>
  ((q) => (q ? all.filter((p) => fold(p[1]).includes(q)) : [...all]))(fold(query));
