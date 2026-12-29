// node --experimental-test-module-mocks apps/web/tests/test_sent_timetable.mts
import type { End } from '../../../tools/example-trips/shown.mts';
import { SRC_URL, loadMod, assert, eq, deepEq, withRules } from './test-util.mts';
import { rideName } from '../src/ride-name.ts';
import { chainVias, isLink, linkTrip, type SharedJourney } from '../src/shared-journey.ts';
import { timetableIn, type SentRide, type SentTimetable } from '../src/sent-timetable.ts';
import type { Leg, StopCall } from '../src/kante-api.ts';
import { rulesNow } from '../src/rules.ts';

// Produce legacy snapshots only here, to check old links against the example trips.
type SentStop = SentRide['from'];
const stop = ({ quay: q, plannedLabel }: StopCall): SentStop => ({
  name: q?.stationName || '',
  platform: plannedLabel ?? q?.label ?? '',
  pos: q?.pos ? [Math.round(q.pos.latE7 / 100), Math.round(q.pos.lonE7 / 100)] : null,
});
/** What stands after the "#" of it. Null: there are no rides to say, or it cannot be said. */
function timetableLink(s: SharedJourney, legs: readonly Leg[]): string | null {
  const rides = legs.flatMap(({ kind }): SentRide[] => {
    const r = kind.case === 'ride' ? kind.value : null;
    if (!r?.from || !r.to) return [];
    return [
      {
        from: stop(r.from),
        to: stop(r.to),
        dep: r.from.aimedDep ?? 0,
        arr: r.to.aimedArr ?? 0,
        line: r.line?.name || r.line?.category || '',
        towards: r.headsign,
        stay: r.stayOnBoard,
      },
    ];
  });
  if (!rides.length) return null;
  const schedule: SentTimetable['schedule'] = { from: s.from.title, to: s.to.title, rides };
  return rulesNow()?.<string | null>('share', { pack: { trip: linkTrip(s), schedule } }) ?? null;
}

withRules();
const { loadRules } = await loadMod('rules.ts', SRC_URL);
await loadRules();
const { names, read, stored } = await import('../../../tools/example-trips/shown.mts');
const end = (e: End) => ({ title: e.name, lngLat: [e.at[1], e.at[0]] as LngLat, kanteId: e.id });
const lengths: number[] = [];
for (const name of names()) {
  const x = read(name);
  for (const answer of stored(name).answers) {
    for (const j of [...answer.journeys, ...(answer.walkOnly ? [answer.walkOnly] : [])]) {
      const rides = j.legs.flatMap((l) => (l.kind.case === 'ride' ? [l.kind.value] : []));
      const via = chainVias((x.via ?? []).map((v) => ({ ...end(v), stayS: (v.stayMin ?? 0) * 60 }))) ?? undefined;
      const s = {
        from: end(x.from),
        to: end(x.to),
        via,
        at: j.dep,
        mode: 'dep' as const,
        rides: rides.map(rideName).join(' '),
      };
      const token = timetableLink(s, j.legs);
      if (!rides.length) {
        eq(token, null, 'on foot there is no timetable');
        continue;
      }
      if (!token) throw Error(name + ' not packed ' + s.rides);
      assert(isLink('#' + token), name);
      const got = timetableIn(token);
      if (!got) throw Error(name + ' not decoded ' + token);
      lengths.push(token.length);
      eq(got.trip.rides, s.rides, name);
      eq(got.schedule.from, x.from.name, name);
      eq(got.schedule.to, x.to.name, name);
      deepEq(
        got.trip.via.map((v) => v.stay),
        (x.via ?? []).map((v) => (v.stayMin ?? 0) * 60),
      );
      for (const [i, r] of rides.entries()) {
        const service = got.schedule.rides[i];
        deepEq(
          [service.dep, service.arr, service.line, service.towards, service.stay],
          [r.from!.aimedDep, r.to!.aimedArr, r.line?.name || r.line?.category, r.headsign, r.stayOnBoard],
        );
        for (const side of ['from', 'to'] as const) {
          const c = r[side]!,
            p = c.quay?.pos;
          eq(service[side].name, c.quay?.stationName);
          eq(service[side].platform, c.plannedLabel ?? c.quay?.label ?? '');
          deepEq(service[side].pos, p ? [Math.round(p.latE7 / 100), Math.round(p.lonE7 / 100)] : null);
        }
      }
      eq(timetableIn(token.slice(0, -1)), null, name);
      eq(timetableIn(token + 'x'), null, name);
    }
  }
}
lengths.sort((a, b) => a - b);
const median = lengths[Math.floor(lengths.length / 2)];
console.log(
  `${lengths.length} journeys, characters per token: median ${median}, p95 ${lengths[Math.floor(lengths.length * 0.95)]}, max ${lengths.at(-1)}`,
);
assert(lengths.length >= 150 && median < 100, 'the links have grown');
