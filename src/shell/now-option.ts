// What a card of the page Now needs of a journey: when to leave, with what, and when you are there (NowOption.swift).
import { runs, type Journey } from '../engine-journey.ts';
import { buildSteps, endOf, isRide, lateMin, spareOf, startOf } from '../app/journey-steps.ts';
import { rideTrouble } from '../app/ride-trouble.ts';
import type { NowOption } from './now-rules.ts';
/** A journey of the engine; null for one that cannot be made (cancelled, a stop that is left out, a change that is missed). */
export function optionOf(j: Journey): NowOption | null {
  const rides = j.parts.filter(isRide), first = rides[0];
  if (!runs(j) || rides.some((r) => rideTrouble(r))) return null;
  const steps = buildSteps(j, '');
  if (steps.some((st) => st.type === 'change' && spareOf(st).level === 'missed')) return null;
  const o = { leave: startOf(steps, j) / 1000, arrive: endOf(steps, j) / 1000, late: 0, changes: 0 };
  if (!first) return o;
  const { label = '', plannedLabel } = first.from.quay ? { ...first.from.quay, plannedLabel: first.from.plannedLabel } : {}, { category, number, operator, to } = first.line;
  return { ...o, line: { category, number, operator, to: to ?? '' }, ...(label && { quay: { label, ...(plannedLabel && plannedLabel !== label && { planned: plannedLabel }) } }),
    late: Math.max(0, lateMin(first.from, 'dep')), changes: rides.length - 1 };
}
