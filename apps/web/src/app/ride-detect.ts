import type { Fix } from '../gps-filter.ts';
import type { Rules } from '../rules.ts';

export type RideFix = Fix;
export interface RideCandidate {
  key: string;
  planned?: boolean;
  live?: boolean;
  path: LngLat[];
  stops: { seq: number; km: number; arr: number | null; dep: number | null }[];
}
export interface RideMatch {
  key: string;
  score: number;
  boardSeq: number;
  lastSeq: number;
  nextSeq: number | null;
  km: number;
}
type Decision =
  | { kind: 'still' | 'none' | 'unsure' }
  | { kind: 'planned'; key: string; score: number; strong: boolean }
  | { kind: 'ride'; index: number; match: RideMatch };
export interface RideSeen {
  key: string;
  at: number;
  n: number;
}
interface Detection {
  indices: number[];
  heading: number | null;
  motion: { dispM: number; speed: number; spanMs: number } | null;
  local: Decision;
  decision: Decision;
  seen: RideSeen | null;
  sure: boolean;
}
export type RidePace = 'still' | 'walk' | 'vehicle';
interface Ranking {
  ranked: {
    index: number;
    match: RideMatch;
    track: boolean;
    distM: number | null;
    turn: number | null;
    toward: boolean | null;
  }[];
  pace: RidePace;
}

// GPS stays in the local rules. Fix times are milliseconds, stop times are Unix seconds.
function ride<T>(rules: Rules, question: object) {
  try {
    return rules<T>('ride', question);
  } catch {
    return null;
  }
}
export const RIDE_DETECT = {
  detect(
    rules: Rules,
    fixes: RideFix[],
    now: number,
    cands: RideCandidate[] = [],
    options: { seen?: RideSeen | null; fixAt?: number; crowded?: boolean } = {},
  ) {
    const result = ride<Detection>(rules, { ask: 'detect', fixes, now, cands, ...options });
    return result && { ...result, win: result.indices.map((i) => fixes[i]) };
  },
  rank: (rules: Rules, fixes: RideFix[], cands: RideCandidate[], now: number, dest: LngLat) =>
    ride<Ranking>(rules, { ask: 'rank', fixes, now, cands, dest }),
  snapshot: (rules: Rules, fixes: RideFix[], cand: RideCandidate, now: number) =>
    ride<{ match: RideMatch }>(rules, { ask: 'snapshot', fixes, now, cands: [cand] }),
};
