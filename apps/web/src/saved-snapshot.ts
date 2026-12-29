import type { Journey } from './engine-journey.ts';
import type { StopCall } from './kante-api.ts';
import { answered, held } from './said.ts';

/** Keep the plan's walk legs and grouped rides, without paths, coordinates or intermediate stops.
 * The two calls last heard from each trip let the normal live journey code resume where it left off. */
export function snapshotOf(conn: Journey | null, station: boolean, previous?: string) {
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
      last = answered(known.trip),
      trip = last && {
        tripId,
        serviceDate,
        cancelled,
        calls: last.calls.filter((c) => c.seq === from!.seq || c.seq === to!.seq).map(stop),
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
  const saved = { dep: conn.dep, arr: conn.arr, legs, said: question.said, station };
  // Poll timestamps alone should not wake the other tabs watching this storage key.
  const content = (v: unknown) => JSON.stringify(v, (k, value) => (k === 'at' ? undefined : value));
  return previous && content(JSON.parse(previous)) === content(saved) ? previous : JSON.stringify(saved);
}
