import type { Fix } from '../gps-filter.ts';
import type { Rules } from '../rules.ts';

export type RideFix = Fix;
/** A ride of the journey as it is laid out here, or a whole trip nearby. */
export type RideCandidate = { key: string; live: boolean } & (
  | {
      planned: true;
      cancelled: boolean;
      path: LngLat[];
      stops: { seq: number; km: number; arr: number | null; dep: number | null }[];
    }
  | {
      trip: {
        line: string;
        cancelled: boolean;
        path: string;
        pathAt: number[];
        calls: {
          seq: number;
          arr?: number | null;
          dep?: number | null;
          skipped: boolean;
          station: string;
          ll?: LngLat | null;
        }[];
      };
    }
);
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
interface Detection {
  indices: number[];
  heading: number | null;
  motion: { dispM: number; speed: number; spanMs: number } | null;
  decision: Decision;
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
export interface WatchResult {
  state: string;
  look: { id: number; center: LngLat; heading: number | null; half: number } | null;
  plan: number | null;
  replace: [number, number] | null;
  decision: Decision | null;
  accepted: boolean;
  offer: number | null;
  refresh: number | null;
  switch: boolean;
  rejected: boolean;
  taken: string | null;
}
export const RIDE_DETECT = {
  pick(rules: Rules, pick: object) {
    return ride<{ picks: { index: number }[]; crowded: boolean }>(rules, { ask: 'pick', now: 0, pick });
  },
  watch(rules: Rules, now: number, watch: object, fixes: RideFix[] = [], cands: RideCandidate[] = [], crowded = false) {
    return ride<WatchResult>(rules, { ask: 'watch', now, watch, fixes, cands, crowded });
  },
  detect(rules: Rules, fixes: RideFix[], now: number, cands: RideCandidate[] = []) {
    const result = ride<Detection>(rules, { ask: 'detect', fixes, now, cands });
    return result && { ...result, win: result.indices.map((i) => fixes[i]) };
  },
  rank: (rules: Rules, fixes: RideFix[], cands: RideCandidate[], now: number, dest: LngLat) =>
    ride<Ranking>(rules, { ask: 'rank', fixes, now, cands, dest }),
  snapshot: (rules: Rules, fixes: RideFix[], cand: RideCandidate, now: number) =>
    ride<{ match: RideMatch }>(rules, { ask: 'snapshot', fixes, now, cands: [cand] }),
};
