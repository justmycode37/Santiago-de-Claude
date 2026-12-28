// What a card of the page Now needs of a journey: when to leave, with what, and when you are there (NowOption.swift).
import { runs, type Journey } from '../engine-journey.ts';
import { saidLate, saidOf } from '../said.ts';
import {
  buildSteps,
  endOf,
  isRide,
  lateMin,
  lineLabel,
  liveMs,
  spareOf,
  startOf,
  stopName,
} from '../app/journey-steps.ts';
import { rideTrouble } from '../app/ride-trouble.ts';
import type { Trip } from '../kante-api.ts';
import type { NowOption } from './now-rules.ts';
import type { RideAsk, SavedRide } from './now-saved-rules.ts';
/** A journey of the engine; null for one that cannot be made (cancelled, a stop that is left out, a change that is missed). */
export function optionOf(j: Journey): NowOption | null {
  const rides = j.parts.filter(isRide),
    first = rides[0];
  if (!runs(j) || rides.some((r) => rideTrouble(r))) return null;
  const steps = buildSteps(j, '');
  if (steps.some((st) => st.type === 'change' && spareOf(st).level === 'missed')) return null;
  const o = { leave: startOf(steps, j) / 1000, arrive: endOf(steps, j) / 1000, late: 0, changes: 0 };
  if (!first) return o;
  const label = first.from.quay?.label ?? '',
    said = saidOf(first)?.board,
    was = said ? said.movedFrom : first.from.plannedLabel,
    { category, number, operator, to } = first.line;
  return {
    ...o,
    line: { category, number, operator, to: to ?? '' },
    ...(label && { quay: { label, ...(was && was !== label && { planned: was }) } }),
    late: Math.max(0, saidLate(first) ?? lateMin(first.from, 'dep')),
    changes: rides.length - 1,
  };
}
/** A ride as its vehicle's trip has it now; null where that does not make its two stops. */
export function rideOf(t: Trip, { from, to }: RideAsk): SavedRide | null {
  const a = t.calls.find((c) => c.seq === from),
    b = t.calls.find((c) => c.seq === to),
    dep = liveMs(a, 'dep'),
    arr = liveMs(b, 'arr');
  if (!a || !b || dep == null || arr == null) return null;
  const off = t.cancelled ? 'cancelled' : a.skipped ? 'from' : b.skipped ? 'to' : null,
    quay = a.quay?.label,
    planned = a.plannedLabel;
  return {
    label: t.line ? lineLabel(t.line) : '',
    from: stopName(a),
    to: stopName(b),
    dep: dep / 1000,
    arr: arr / 1000,
    late: Math.max(0, lateMin(a, 'dep')),
    ...(t.line && { category: t.line.category }),
    ...(quay && { quay }),
    ...(quay && planned && planned !== quay && { planned }),
    ...(off && { off }),
  };
}
