import { journeyIn, type Journey } from './engine-journey.ts';
import type { Journey as Plan, RideLeg, Trip, Walk, WalkDoor } from './kante-api.ts';
import { rulesNow } from './rules.ts';
import { journeyWords } from './told.ts';

/** A ride in a snapshot: as it was planned, and what was heard of it since (ms). */
type KeptRide = RideLeg & { known?: { at: number; trip: Trip } };
type KeptPlan = Plan & { station: boolean };
/** Of the door that a walk ends at it is kept only that there is one. */
type KeptWalk = Omit<Walk, 'door'> & { door: boolean };

/** Rust selects the fields and calls to retain. Never serialize a complete browser journey. */
export function snapshotOf(conn: Journey | null, station: boolean, previous?: string) {
  if (!conn) return;
  const planned = conn.known?.plan ?? conn;
  const legs = planned.legs.map(({ kind }, i) => {
    if (kind.case === 'walk') return { kind: { ...kind, value: { ...kind.value, door: !!kind.value.door } } };
    if (kind.case !== 'ride') return { kind };
    const { value } = kind,
      held = conn.held?.legs[i]?.kind,
      [dep, arr] = held?.case === 'ride' ? [held.value.dep, held.value.arr] : [value.from?.dep, value.to?.arr],
      { tripId, serviceDate } = value,
      heard = conn.known?.heard.find(({ trip: t }) => t?.tripId === tripId && t.serviceDate === serviceDate),
      { from, to, stayOnBoard, onboard, line } = value,
      cancelled = heard?.trip?.calls.length ? heard.trip.cancelled : value.cancelled,
      known = heard?.trip?.calls.length && { at: heard.at * 1000, trip: { calls: heard.trip.calls } };
    return {
      kind: {
        case: 'ride',
        value: {
          ...{ tripId, serviceDate, stayOnBoard, onboard, line, cancelled, known },
          ...{ from: { ...from, dep }, to: { ...to, arr } },
        },
      },
    };
  });
  const plan = { dep: planned.dep, arr: planned.arr, legs, said: conn.said, station };
  return rulesNow()?.<string>('saved-trips', { snapshot: { write: { plan, previous } } }) ?? undefined;
}

export function restoreSnapshot(read: string): { conn: Journey; station: boolean } | null {
  const plan = rulesNow()?.<KeptPlan | null>('saved-trips', { snapshot: { read } });
  if (!plan) return null;
  const heard = plan.legs.flatMap(({ kind }) => {
    const known = kind.case === 'ride' && (kind.value as KeptRide).known;
    return known ? [{ trip: known.trip, at: known.at / 1000 }] : [];
  });
  for (const { kind } of plan.legs)
    if (kind.case === 'walk') {
      const walk = kind.value as Walk | KeptWalk;
      walk.door = walk.door ? ({} as WalkDoor) : undefined;
    }
  const conn = journeyIn(journeyWords({ ...plan, known: { plan, heard } } as unknown as Plan));
  return conn && { conn, station: plan.station };
}
