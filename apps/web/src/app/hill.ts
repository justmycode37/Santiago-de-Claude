// "Walk uphill" at the start of a walk: the map tells the land and the streets there, and the shared rule (engine/rust/crates/rules/src/slope.rs) what
// follows from them.
import { hillPlan, hillStart, type HillCue, type StreetSegment } from '../walk-start.ts';
import { map } from './map.ts';
import type { RoutedWalk } from './routing.ts';

const known = new WeakMap<RoutedWalk, HillCue | null>();
let asked: RoutedWalk | undefined;
/** What is known of it by now: whoever shows it asks again every second or so. */
export function hillOf(path: RoutedWalk): HillCue | null {
  if (known.has(path)) return known.get(path)!;
  if (asked !== path) {
    const plan = hillPlan(path);
    if (!plan) return null;
    asked = path;
    map.update('hill', JSON.stringify({ points: plan.points, bounds: plan.bounds }));
  }
  const told = map.hit('hill', 0, 0);
  if (!told) return null;
  const { heights, streets } = JSON.parse(told) as { heights: number[]; streets: StreetSegment[] },
    cue = hillStart(path, heights, streets);
  known.set(path, cue);
  return cue;
}
