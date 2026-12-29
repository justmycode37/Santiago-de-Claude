import { StopCover, type Outside as Said } from './kante-api.ts';
export type Cover = 'open' | 'roof' | 'under' | 'indoor';
export interface OutsideWait {
  ride: number;
  secs: number;
  cover: Cover;
  refugeS: number | null;
  refuge: boolean;
}
const COVER: Record<StopCover, Cover> = {
  [StopCover.UNSPECIFIED]: 'open',
  [StopCover.OPEN]: 'open',
  [StopCover.ROOF]: 'roof',
  [StopCover.UNDERGROUND]: 'under',
  [StopCover.INDOORS]: 'indoor',
};
/** How long a journey is outside, and where one waits. null: nobody reckoned it (a trip put together in the app). */
export const outside = (j: { outside?: Said }): { secs: number; waits: OutsideWait[] } | null =>
  j.outside
    ? {
        secs: j.outside.secs,
        waits: j.outside.waits.map((w) => ({ ...w, cover: COVER[w.cover], refugeS: w.refugeS ?? null })),
      }
    : null;
