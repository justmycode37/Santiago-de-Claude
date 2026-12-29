// Both outdoor add-ons load the on-device rules before activation. A feature
// index in an answer addresses the lifts first, then the runs or trails.
import { rulesNow } from '../rules.ts';
import { RIDE_DOWN, type LngLat, type SkiLift } from './sport-core.ts';

export const sportRule = <T>(op: string, input: object) => rulesNow()!<T>('sport', { [op]: input });

export const liftInput = (l: SkiLift) => ({
  name: l.n,
  kind: l.k,
  path: l.c,
  seconds: l.s,
  joined: !!l.j,
  down: RIDE_DOWN.has(l.k),
});

interface Result {
  s: number;
  m: number;
  up: number;
  down: number;
  hardest: number;
  legs: { f: number | null; m: number; s: number; up: number; down: number; c: LngLat[] }[];
}
export function solveRoutes<R>(options: boolean, input: object, read: (r: Result) => R): R[] {
  if (options) return sportRule<Result[]>('options', input).map(read);
  const r = sportRule<Result | null>('route', input);
  return r ? [read(r)] : [];
}
