import type { Journey } from './engine-journey.ts';
import type { StopCall } from './kante-api.ts';
import { held } from './said.ts';

/** Keep the plan's walk legs and grouped rides, without paths, coordinates or intermediate stops.
 * The two calls last heard from each trip let the normal live journey code resume where it left off. */
export function snapshotOf(conn: Journey | null, station: boolean) {
  if (!conn?.legs?.length) return;
  const question = held(conn),
    calls = conn.parts.flatMap((r) => (r.type === 'ride' ? r.legs.map((leg, n) => ({ leg, known: r.live[n] })) : []));
  const stop = (c: StopCall) => ({
    seq: c.seq,
    arr: c.arr,
    dep: c.dep,
    aimedArr: c.aimedArr,
    aimedDep: c.aimedDep,
    quay: { stationName: c.quay?.stationName, label: c.quay?.label },
  });
  let i = 0;
  const legs = question.legs?.map(({ kind }) => {
    if (kind?.case !== 'ride') return { kind };
    const { leg, known } = calls[i++],
      { tripId, serviceDate, line, from, to } = leg,
      { dep, arr, stayOnBoard, onboard, cancelled } = kind.value,
      trip = known.trip && {
        tripId,
        serviceDate,
        cancelled,
        calls: known.trip.calls.filter((c) => c.seq === from!.seq || c.seq === to!.seq).map(stop),
      },
      value = {
        tripId,
        serviceDate,
        line,
        stayOnBoard,
        onboard,
        cancelled,
        intermediate: [],
        from: { ...stop(from!), dep },
        to: { ...stop(to!), arr },
        known: trip && { at: known.at, trip },
      };
    return { kind: { case: 'ride', value } };
  });
  return JSON.stringify({ dep: conn.dep, arr: conn.arr, legs, said: question.said, station });
}
