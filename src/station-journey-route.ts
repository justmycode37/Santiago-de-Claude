import { StationRoute } from './station-route.ts';
import type { StationRouteResult, StationRouteStep, StationRouteStepKind } from './station-route.ts';
interface WalkDirection { coords: LngLat[]; text: string; connector?: string }
interface WalkPart {
  coords: LngLat[];
  levels?: (number | null)[];
  dirs?: WalkDirection[];
  approx?: boolean;
  approxFrom?: number | null;
  approxTo?: number | null;
}
export interface StationJourneyWalk { walks: WalkPart[]; boarding: boolean }

interface Segment { start: XYL; end: XYL; direction?: WalkDirection }

// Clip a directed segment to the station, including long segments that cross both boundaries.
function clip(a: XYL, b: XYL, [west, south, east, north]: StationModel['bbox']) {
  let lo = 0, hi = 1;
  for (const [start, delta, min, max] of [[a[0], b[0] - a[0], west - 12, east + 12],
    [a[1], b[1] - a[1], south - 12, north + 12]]) {
    if (!delta) {
      if (start < min || start > max) return null;
      continue;
    }
    const t = (min - start) / delta, u = (max - start) / delta;
    lo = Math.max(lo, Math.min(t, u));
    hi = Math.min(hi, Math.max(t, u));
  }
  if (hi <= lo) return null;
  const at = (t: number): XYL => [a[0] + (b[0] - a[0]) * t, a[1] + (b[1] - a[1]) * t, a[2] + (b[2] - a[2]) * t];
  return { start: lo === 0 ? a : at(lo), end: hi === 1 ? b : at(hi), exits: hi < 1 };
}

const edgeKey = (a: LngLat, b: LngLat) => a.join(',') + '/' + b.join(',');

// A layout has no indoor graph. Take the planner's continuous, mapped path at the boarding
// or alighting end. Keep its travel order and never connect fragments across an unmapped gap.
export function stationJourneyRoute(model: StationModel, walk: StationJourneyWalk, fallbackLevel = 0): StationRouteResult | null {
  const runs: Segment[][] = [];
  let run: Segment[] = [];
  const endRun = () => {
    if (run.length) runs.push(run);
    run = [];
  };
  for (const part of walk.walks) {
    if (part.approx) { endRun(); continue; }
    const first = part.approxTo ?? 0, last = part.approxFrom ?? part.coords.length - 1;
    if (first > 0) endRun();
    if (last <= first) { endRun(); continue; }
    const directions = new Map<LngLat, WalkDirection>(), byEdge = new Map<string, WalkDirection>();
    for (const dir of part.dirs ?? []) {
      for (let i = 0; i + 1 < dir.coords.length; i++) {
        directions.set(dir.coords[i], dir);
        byEdge.set(edgeKey(dir.coords[i], dir.coords[i + 1]), dir);
      }
    }
    let level = part.levels?.slice(first, last + 1).find(l => l != null) ?? run.at(-1)?.end[2] ?? fallbackLevel;
    const point = (i: number): XYL => {
      level = part.levels?.[i] ?? level;
      return [...StationRoute.toLocal(model, part.coords[i]), level];
    };
    let a = point(first);
    for (let i = first; i < last; i++) {
      const b = point(i + 1), segment = clip(a, b, model.bbox);
      a = b;
      if (!segment) { endRun(); continue; }
      const { start, end, exits } = segment, prev = run.at(-1)?.end;
      if (prev && (Math.hypot(prev[0] - start[0], prev[1] - start[1]) > .05 || Math.abs(prev[2] - start[2]) > .001)) endRun();
      if (Math.hypot(start[0] - end[0], start[1] - end[1]) > .01 || start[2] !== end[2]) {
        const direction = directions.get(part.coords[i]) ?? byEdge.get(edgeKey(part.coords[i], part.coords[i + 1]));
        run.push({ start, end, direction });
      }
      if (exits) endRun();
    }
    if (last < part.coords.length - 1) endRun();
  }
  endRun();
  const path = walk.boarding ? runs.at(-1) : runs[0];
  if (!path?.length) return null;

  const points = [path[0].start, ...path.map(s => s.end)], dists = [0], steps: StationRouteStep[] = [];
  for (let i = 0; i < path.length;) {
    const from = i, direction = path[i].direction, connector = direction?.connector;
    const kind: StationRouteStepKind = connector === 'lift' ? 'elevator'
      : connector === 'stairs' || connector === 'ramp' || connector === 'escalator' ? connector : 'walk';
    do {
      const { start, end } = path[i++];
      const rise = StationRoute.z(model, end[2]) - StationRoute.z(model, start[2]);
      const length = kind === 'elevator' ? 0 : Math.hypot(end[0] - start[0], end[1] - start[1], rise);
      dists.push(dists.at(-1)! + length);
    } while (i < path.length && path[i].direction === direction);
    const level = points[from][2], toLevel = points[i][2], len = dists[i] - dists[from];
    steps.push({ from, to: i, level, toLevel, dir: toLevel === level ? null : toLevel > level ? 'up' : 'down',
      len, seconds: kind === 'elevator' ? 15 : len / 1.3, kind, text: direction?.text || 'Follow the walking route' });
  }
  const end = points.length - 1, level = points[end][2];
  steps.push({ from: end, to: end, kind: 'arrive', text: 'Arrive at the end of the station walk', level, toLevel: level, dir: null, len: 0, seconds: 0 });
  return { points, steps, dists, nodes: [], edges: path.map(() => -1), length: dists[end],
    seconds: steps.reduce((sum, step) => sum + step.seconds, 0), fromDist: 0, toDist: 0 };
}
