// Where a plan starts with none given (planOrigin(), src/app/state.ts): planned again (another time, other settings,
// Replan), the trip keeps the map centre it started from; a picked start or a GPS fix still wins, the fix marked as
// yours (`you`: off the route counts from the start).
import assert from 'node:assert/strict';
// (a specifier TypeScript does not follow: the app's modules are checked with the app, not with the tools)
const { planOrigin, sameOrigin } = await import(new URL('../src/app/state.ts', import.meta.url).href);

const centre = (): [number, number] => [8.5, 47.4]; // where the first plan has moved the map
const first = { ll: [7.4, 46.9] as [number, number], label: 'Map centre' };
const start = { title: 'Bern', lngLat: [7.44, 46.95] as [number, number] };

assert.deepEqual(planOrigin(null, null, null, centre), { ll: [8.5, 47.4], label: 'Map centre' }, 'a new trip: the map centre');
assert.equal(planOrigin(first, null, null, centre), first, 'planned again: the centre it started from');
assert.deepEqual(planOrigin(first, null, [7, 46], centre), { ll: [7, 46], label: 'Your location', you: true }, 'a GPS fix since: from there');
assert.deepEqual(planOrigin(first, start, null, centre), { ll: start.lngLat, label: 'Bern' }, 'a start picked since: from it');
assert.deepEqual(planOrigin(first, start, [7, 46], centre), { ll: start.lngLat, label: 'Bern' }, 'a picked start before your position');
// a trip from your position (a reload without a fix yet): planned again, from where you were, not the map centre
const were = { ll: [7.1, 46.8] as [number, number], label: 'Your location' };
assert.equal(planOrigin(were, null, null, centre), were);
// the same start planned again (Ski there's trip, src/extensions/ski/index.ts): a picked start is a new object each time
assert.ok(sameOrigin(planOrigin(first, start, null, centre), planOrigin(first, start, null, centre)), 'a picked start: the same');
assert.ok(sameOrigin(planOrigin(null, null, [7, 46], centre), planOrigin(null, null, [7.2, 46.1], centre)), 'from you: the same, moved or not');
assert.ok(!sameOrigin(planOrigin(null, start, null, centre), planOrigin(null, null, start.lngLat, centre)), 'a start, then you there: another');
assert.ok(!sameOrigin(planOrigin(null, start, null, centre), null) && !sameOrigin(first, were), 'another place: another');
console.log('plan origin: ok');
