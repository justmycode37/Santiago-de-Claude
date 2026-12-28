// node --experimental-test-module-mocks apps/web/tests/test_trip_snapshot.mts
import type { End } from '../../../tools/example-trips/shown.mts';
import { SRC_URL, loadMod, assert, eq, deepEq, withRules } from './test-util.mts';
import type { Snapshot } from '../src/trip-snapshot.ts';
import { rideName } from '../src/ride-name.ts';
import { chainVias, isLink } from '../src/shared-journey.ts';
import { snapshotLink, snapshotUrl } from '../src/trip-snapshot.ts';

withRules();
const { loadRules } = await loadMod('rules.ts', SRC_URL);
const rules = await loadRules();
const { names, read, stored } = await import('../../../tools/example-trips/shown.mts');
const end = (e: End) => ({ title: e.name, lngLat: [e.at[1], e.at[0]] as LngLat, kanteId: e.id });
const lengths: number[] = [];
const open = (link: string): Snapshot | null => rules('share', { open: { link } });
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
      const token = snapshotLink(s, j.legs);
      if (!token) throw Error(name + ' not packed ' + s.rides);
      assert(isLink('#' + token), name);
      const got = open(token);
      if (!got) throw Error(name + ' not decoded ' + token);
      lengths.push(token.length);
      eq(got.trip.rides, s.rides, name);
      eq(got.schedule.from, x.from.name, name);
      eq(got.schedule.to, x.to.name, name);
      deepEq(
        got.schedule.via,
        (x.via ?? []).map((v) => v.name),
      );
      deepEq(
        got.trip.via.map((v) => v.stay),
        (x.via ?? []).map((v) => (v.stayMin ?? 0) * 60),
      );
      deepEq(
        got.schedule.walks.map((w) => [w.seconds, w.metres]),
        j.legs.flatMap((l) => (l.kind.case === 'walk' ? [[l.kind.value.durationS, l.kind.value.distanceM]] : [])),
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
          deepEq(
            service[side].pos,
            p && c.plannedLabel == null ? [Math.round(p.latE7 / 100), Math.round(p.lonE7 / 100)] : null,
          );
        }
      }
      eq(open(token.slice(0, -1)), null, name);
      eq(open(token + 'x'), null, name);
      if (name === 'one-change') {
        const clean = snapshotLink(
          { ...s, from: { title: 'Thun', kanteId: rides[0].from!.quay!.stationId, lngLat: [7, 47] } },
          j.legs,
          true,
        );
        assert(clean && open(clean)?.schedule.walks.every((w) => w.after > 0), 'removed approach walk');
      }
    }
  }
}
lengths.sort((a, b) => a - b);
const median = lengths[Math.floor(lengths.length / 2)];
console.log(
  `${lengths.length} journeys, characters per token: median ${median}, p95 ${lengths[Math.floor(lengths.length * 0.95)]}, max ${lengths.at(-1)}`,
);
assert(lengths.length >= 185 && median < 100, 'snapshot size regression');
eq(snapshotUrl('https://app.test/?private', 'j1.abc.def'), 'https://app.test/#j1.abc.def');
eq(snapshotUrl('https://app.test/', 'j1.abc.def', 'https://preview.test'), 'https://preview.test/j/j1.abc.def');
eq(snapshotUrl('https://app.test/', 'j1.abc.def', 'http://preview.test'), 'https://app.test/#j1.abc.def');
