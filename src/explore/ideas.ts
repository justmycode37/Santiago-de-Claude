import { distM } from '../geo.ts';
import { swissParts } from '../swiss-time.ts';
/** Name, a line under it, latitude, longitude (explore/<kind>.json, tools/explore-from-ios.mts). */
export type Idea = [name: string, sub: string, lat: number, lng: number];
export const isWinter = (ms: number) => ((m) => m >= 11 || m <= 4)(swissParts(ms).month);
export const nearestIdeas = (all: Idea[], at: LngLat, n: number) =>
  all.map((x) => ({ x, d: distM(at, [x[3], x[2]]) })).sort((a, b) => a.d - b.d).slice(0, n);
