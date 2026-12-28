// Where you are along a hike (no DOM): GPS fixes matched to a trail that may pass one place twice, be walked either way or joined midway.
import { distM, pointAtKm, projectOnSeg, segAt, type Ll } from '../../geo.ts';
import type { Fix } from '../../gps-filter.ts';
export interface Line {
  pts: readonly Ll[];
  cum: readonly number[];
}
/** A place you may be at, and the way you may be going (1: to the trail's end); `cost`: how badly it fits the fixes so far. */
interface Place {
  km: number;
  dir: 1 | -1;
  cost: number;
}
export interface Walk {
  places: Place[];
  dir: 1 | -1 | 0;
  /** Of the last fix on the trail; `at`: the last one matched; `seen`: the last one, also off the trail. */
  t: number;
  at: { ll: LngLat; t: number };
  seen: number;
  /** Now off the trail: metres to where you left it. */
  off?: number;
  /** ... milliseconds of it without GPS: it may have been elsewhere since. */
  unseen: number;
}
export interface Progress {
  km: number;
  left: number;
  dir: 1 | -1;
  arrived: boolean;
}
export const MAX_ACC = 60;
const UNSEEN_MS = 90_000,
  WOBBLE_M = 30;
// What a place costs: started afresh, at the start but going the other way, the same elsewhere, not at the start, turning round; and what it takes to be sure.
const AFRESH = 8,
  FROM_START = 4,
  OTHER_WAY = 2,
  NOT_START = 5,
  TURN = 6,
  SURE = 3,
  PRUNE = 16;
const BACK_KM = 0.02,
  FAST_KM = 0.05,
  WALK_KMS = 0.0025,
  END_KM = 0.05,
  SAME_KM = 0.15,
  LOOP_M = 100;
const total = (line: Line) => line.cum.at(-1)!,
  leftOf = (line: Line, p: Pick<Place, 'km' | 'dir'>) => (p.dir > 0 ? total(line) - p.km : p.km);
/** The places within `tol` metres where the trail comes nearest: one for each time it passes, also between the legs of a zigzag. */
function nearby({ pts, cum }: Line, ll: LngLat, tol: number): { km: number; d: number }[] {
  const out: { km: number; d: number }[] = [];
  let open: { km: number; d: number } | null = null,
    peak = 0;
  for (let j = 0; j < pts.length - 1; j++) {
    peak = Math.max(peak, distM(ll, pts[j]));
    const { d, t } = projectOnSeg(ll, pts[j], pts[j + 1]);
    if (d > tol) {
      open = null;
      continue;
    }
    const at = { km: cum[j] + t * (cum[j + 1] - cum[j]), d };
    if (!open || peak > tol || peak - Math.max(open.d, d) > 1) {
      out.push((open = at));
      peak = d;
    } else if (d < open.d) {
      Object.assign(open, at);
      peak = d;
    }
  }
  return out;
}
/** There and back by the same way: walked from either end it is the same walk. */
const thereAndBack = (line: Line) => {
  const at = (share: number) => pointAtKm(line.pts, line.cum, share * total(line));
  return Array.from({ length: 50 }, (_, i) => i / 100).every((s) => distM(at(s), at(1 - s)) < 40);
};
/** As far from where each is going; halfway along, not for the two ways from one place, which differ in all else. */
const sameLeft = (line: Line, a: Place, b: Place) =>
  Math.abs(leftOf(line, a) - leftOf(line, b)) < SAME_KM && (a.dir === b.dir || Math.abs(a.km - b.km) >= SAME_KM);
const cheapest = (places: readonly Place[], dir?: number) =>
  places.reduce<Place | null>((a, p) => ((dir && p.dir !== dir) || (a && a.cost <= p.cost) ? a : p), null);
/** The walk after one more fix; null while you have not been on the trail. */
export function follow(line: Line, walk: Walk | null, fix: Fix): Walk | null {
  if (!(fix.acc <= MAX_ACC) || (walk && fix.t <= walk.seen)) return walk;
  const gap = walk ? fix.t - walk.seen : 0;
  // (a rest: fixes that only wobble would add up to a way walked; not when back at the same place after a time unseen)
  if (walk && walk.off == null && gap <= UNSEEN_MS && distM(walk.at.ll, fix.ll) < Math.min(fix.acc, WOBBLE_M))
    return { ...walk, t: fix.t, seen: fix.t };
  const found = nearby(line, fix.ll, Math.max(40, fix.acc + 25));
  if (!found.length) {
    const off = walk && distM(fix.ll, pointAtKm(line.pts, line.cum, cheapest(walk.places)!.km));
    return walk && { ...walk, seen: fix.t, off: off!, unseen: walk.unseen + (gap > UNSEEN_MS ? gap : 0) };
  }
  // A loop may end some metres from its start: at one of them you may as well be at the other.
  if (distM(line.pts[0], line.pts.at(-1)!) < LOOP_M) {
    const first = found.find((f) => f.km < END_KM),
      last = found.find((f) => total(line) - f.km < END_KM);
    if (first && !last) found.push({ km: total(line), d: first.d });
    else if (last && !first) found.unshift({ km: 0, d: last.d });
    else if (first && last) first.d = last.d = Math.min(first.d, last.d);
  }
  const dt = walk ? (fix.t - walk.at.t) / 1000 : 0,
    atStart = found.some((f) => f.km < END_KM),
    loop = atStart && !thereAndBack(line);
  // As far as you may have come: on foot while unseen, and off the trail (seen) not much farther than straight across.
  const reach =
    0.03 +
    fix.acc / 1000 +
    (walk ? (WALK_KMS * (walk.unseen + gap)) / 1000 + (walk.off == null ? 0 : distM(walk.at.ll, fix.ll) / 500) : 0);
  const places = found.flatMap(({ km, d }) =>
    ([1, -1] as const).map((dir): Place => {
      // Afresh: at the start rather than at the end of a loop (unless about to walk it the other way), and rather towards the end, unless you are standing at it.
      const back = dir < 0 && total(line) - km < 2 * END_KM;
      let cost =
        (walk ? AFRESH : 0) +
        (dir > 0 || (back && !atStart) ? 0 : km < END_KM ? FROM_START : OTHER_WAY) +
        (atStart && km >= END_KM && !(back && loop) ? NOT_START : 0);
      for (const p of walk?.places ?? []) {
        const moved = km - p.km,
          tooFast = Math.max(0, Math.abs(moved) - reach) / FAST_KM;
        cost = Math.min(
          cost,
          p.cost +
            (p.dir === dir || leftOf(line, p) < END_KM ? 0 : TURN) +
            Math.max(0, -moved * dir) / Math.max(BACK_KM, fix.acc / 1000) +
            tooFast,
        );
      }
      // (fixes a second apart are off by the same: they count together as one; no single one is enough to be sure)
      return {
        km,
        dir,
        cost: cost + (walk ? Math.min(1, dt / 10) : 1) * Math.min(2, (d / Math.max(10, fix.acc)) ** 2 / 2),
      };
    }),
  );
  const least = cheapest(places)!.cost,
    kept = places.map((p) => ({ ...p, cost: p.cost - least })).filter((p) => p.cost < PRUNE);
  // The way you go: once clear, and then until the other way is clearer still; not carried over to another part of the trail, nor back from its end.
  const lead = (cheapest(kept, -1)?.cost ?? PRUNE) - (cheapest(kept, 1)?.cost ?? PRUNE),
    top = cheapest(kept)!;
  const was = walk?.dir ? cheapest(walk.places, walk.dir) : null,
    now = was && cheapest(kept, was.dir);
  const turned = now && leftOf(line, was) < 2 * END_KM && leftOf(line, now) >= 2 * END_KM; // back from the end
  const dir =
    Math.abs(lead) >= (!turned && walk && walk.dir * lead < 0 ? 2 * SURE : SURE)
      ? lead > 0
        ? 1
        : -1
      : now && Math.abs(now.km - was.km) < SAME_KM && !turned
        ? was.dir
        : kept.every((p) => p.cost >= SURE || sameLeft(line, p, top))
          ? top.dir
          : 0;
  return { places: kept, t: fix.t, at: { ll: fix.ll, t: fix.t }, seen: fix.t, unseen: 0, dir };
}
/** How far you are; null while the fixes fit places with different ways left. */
export function progressOf(line: Line, walk: Walk): Progress | null {
  const best = walk.dir ? cheapest(walk.places, walk.dir) : null;
  if (!best) return null;
  const left = leftOf(line, best);
  const sure = walk.places.every(
    (p) => p.cost >= SURE || Math.abs(p.km - best.km) < SAME_KM || sameLeft(line, p, best),
  );
  return sure ? { km: best.km, left, dir: best.dir, arrived: left < END_KM } : null;
}
/** The heights still ahead, in the order you walk them (`kms`: where along the trail each one is). */
export function heightsAhead(
  heights: readonly number[],
  kms: readonly number[],
  { km, dir }: Pick<Progress, 'km' | 'dir'>,
): number[] {
  const i = segAt(kms, km),
    span = kms[i] - kms[i - 1],
    t = span > 0 ? Math.max(0, Math.min(1, (km - kms[i - 1]) / span)) : 0;
  const here = heights[i - 1] + (heights[i] - heights[i - 1]) * t;
  return [here, ...(dir > 0 ? heights.filter((_, k) => kms[k] > km) : heights.filter((_, k) => kms[k] < km).reverse())];
}
