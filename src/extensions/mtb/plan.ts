import { inBox, type Box, type LngLat } from '../ski/route.ts';
import { Bikes } from '../../kante-api.ts';

export type End = { title: string; ll: LngLat; area?: string };

export function loadedThere<A>(named: A[], has: (a: A) => boolean, at: A[], tapped?: A): { near: A[]; lost: A[] } {
  const near = [tapped, ...at.filter((a) => a !== tapped)].filter((a): a is A => !!a && has(a));
  return { near, lost: named.filter((a) => !has(a)) };
}

export function triedIn<A extends { b: Box }>(near: A[], start: End | null, you: LngLat | null, m: number): A[] {
  const begin = start?.ll ?? you;
  const holds = (a: A) => !!begin && inBox(begin, a.b, m);
  return start ? near.filter(holds) : [...near.filter(holds), ...near.filter((a) => !holds(a))];
}

export function startOn(list: { b: Box }[], start: LngLat | null, tripStart: LngLat | null, you: LngLat | null, m: number) {
  const held = (p: LngLat | null) => !!p && list.some((a) => inBox(p, a.b, m));
  const from = start ?? tripStart ?? you, outside = !!from && !held(from);
  return { outside, on: !outside && held(start ?? you) };
}

export function pickArea<A extends { b: Box }, R>(
  near: A[], lost: A[], start: End | null, you: LngLat | null, m: number, route: (a: A, from: LngLat) => R[],
): { area: A; from: End | null; options: R[] } | null {
  const begin = start?.ll ?? you, holds = (a: A) => !!begin && inBox(begin, a.b, m);
  const tries = triedIn(near, start, you, m);
  let best = { area: tries[0] ?? near[0], from: start, options: [] as R[] };
  for (const a of tries) {
    const f = start ?? (you && inBox(you, a.b, m) ? { title: 'your position', ll: you } : null);
    const options = f ? route(a, f.ll) : [];
    if (a === tries[0] || options.length) best = { area: a, from: f, options };
    if (options.length) return best;
  }
  return !near.length || lost.some(holds) ? null : best;
}

type Parts = { parts: ({ type: 'walk' } | { type: 'ride'; legs: { bikes: Bikes }[] })[] };
const bikes = (c: Parts) => c.parts.flatMap((p) => (p.type === 'ride' ? p.legs.map((l) => l.bikes) : []));
export const bikesOk = (c: Parts) => !bikes(c).includes(Bikes.NONE);
export const bikeReservation = (c: Parts) => bikes(c).includes(Bikes.RESERVATION);
