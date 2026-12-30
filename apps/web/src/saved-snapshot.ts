import type { Journey } from './engine-journey.ts';
import type { Journey as Plan } from './kante-api.ts';
import { rulesNow } from './rules.ts';
import { answered, held } from './said.ts';

/** Rust selects the fields and calls to retain. Never serialize a complete browser journey. */
export function snapshotOf(conn: Journey | null, station: boolean, previous?: string) {
  if (!conn) return;
  const question = held(conn);
  const rides = conn.parts.flatMap((r) =>
    r.type === 'ride' ? r.legs.map((leg, n) => ({ leg, known: r.live[n] })) : [],
  );
  let i = 0;
  const legs = question.legs?.map(({ kind }) => {
    if (kind?.case !== 'ride') return { kind };
    const { leg, known } = rides[i++],
      { dep, arr } = kind.value;
    const trip = answered(known.trip);
    return {
      kind: {
        case: 'ride',
        value: {
          ...kind.value,
          line: leg.line,
          from: { ...leg.from, dep },
          to: { ...leg.to, arr },
          known: trip && { at: known.at, trip: { calls: trip.calls } },
        },
      },
    };
  });
  const plan = { dep: conn.dep, arr: conn.arr, legs, said: question.said, station };
  return rulesNow()?.<string>('saved-trips', { snapshot: { write: { plan, previous } } }) ?? undefined;
}

export function restoreSnapshot(read: string) {
  return rulesNow()?.<Plan & { station: boolean }>('saved-trips', { snapshot: { read } });
}
