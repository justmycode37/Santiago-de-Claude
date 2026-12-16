// Live trip sharing (src/live-share.ts): what is sent, when, and what the one following reads. Run: node tools/test_live_share.mts
import assert from 'node:assert/strict';
import { create, fromBinary, toBinary } from '@bufbuild/protobuf';
import { LiveProgressSchema } from '../src/gen/kante/v1/engine_pb.js';
import { LivePhase } from '../src/kante-api.ts';
import {
  AFTER_ARRIVAL_MS, AWAY_MS, HEARTBEAT_MS, MAX_LIFE_MS, MIN_GAP_MS, STEP_GAP_MS, agoText, coarse, compactProgress, etaOf, etaText, liveEnd,
  liveEnds, liveShareId, liveShareUrl, sentOf, shareFate, shouldSend, tripKey, type LiveWhere,
} from '../src/live-share.ts';

const T = Date.UTC(2026, 11, 16, 17, 0); // 18:00 in Zurich
const fmt = (ms: number) => new Date(ms).toISOString().slice(11, 16); // (UTC: the test's own clock)
const onBoard: LiveWhere = {
  phase: 'onboard', ride: 1, lastStopIndex: 3, lastStop: 'Olten', nextStop: 'Aarau',
  arrMs: T + 42 * 60_000, aimedArrMs: T + 39 * 60_000, tailMs: 4 * 60_000, near: [7.9071234, 47.3517654],
};

// ---- the link ----
assert.equal(liveShareId('#live=Ab3dE6fG9hJk'), 'Ab3dE6fG9hJk');
const APP = 'https://justmycode37.github.io/Santiago-de-Claude/';
assert.equal(liveShareUrl(APP + '#r=x', APP, 'https://kante.omniroute.app', 'Ab3dE6fG9hJk'), 'https://kante.omniroute.app/s/Ab3dE6fG9hJk');
assert.equal(liveShareUrl('http://localhost:8000/?kante=http://127.0.0.1:8080#r=x', APP, 'http://127.0.0.1:8080', 'Ab3dE6fG9hJk'), 'http://localhost:8000/?kante=http://127.0.0.1:8080#live=Ab3dE6fG9hJk', 'a copy the engine\'s page does not lead to points at itself');
for (const h of ['#live=', '#live=Ab3dE6fG9h', '#live=Ab3dE6fG9hJk1', '#s=Ab3dE6fG9hJk', '#live=Ab3dE6fG9h/k']) assert.equal(liveShareId(h), null, h);

// ---- what is sent: a few words, no position unless chosen, and then only roughly ----
const p = compactProgress(onBoard, false);
assert.deepEqual({ ...p }, {
  phase: LivePhase.ON_BOARD, ride: 1, lastStopIndex: 3, lastStop: 'Olten', nextStop: 'Aarau',
  arr: (T + 42 * 60_000) / 1000, aimedArr: (T + 39 * 60_000) / 1000, tailS: 240, near: undefined,
});
const withNear = compactProgress(onBoard, true);
assert.deepEqual(coarse([7.9071234, 47.3517654]), [7.905, 47.35]);
assert.deepEqual(withNear.near, { $typeName: 'kante.v1.Coord', latE7: 473_500_000, lonE7: 79_050_000 }, 'to 0.005°, some 500 m');
// through the wire, as the engine gets it
const wire = fromBinary(LiveProgressSchema, toBinary(LiveProgressSchema, create(LiveProgressSchema, withNear)));
assert.equal(wire.near?.latE7, 473_500_000);
assert.equal(wire.lastStop, 'Olten');
const small = toBinary(LiveProgressSchema, create(LiveProgressSchema, p)).length;
assert.ok(small < 60, `a progress is a few dozen bytes (${small})`);
// walking: no stop passed; arrived: nowhere to head to; text cut short and without control characters
const walking = compactProgress({ ...onBoard, phase: 'walking', ride: 0, nextStop: 'Bern\n' + 'x'.repeat(300) }, false);
assert.equal(walking.phase, LivePhase.WALKING);
assert.equal(walking.lastStopIndex, undefined);
assert.equal(walking.lastStop, '');
assert.equal(walking.nextStop?.length, 120);
assert.ok(!/\n/.test(walking.nextStop || ""));
assert.equal(compactProgress({ ...onBoard, phase: 'arrived', ride: 2 }, false).nextStop, '');
assert.equal(compactProgress({ ...onBoard, arrMs: null, aimedArrMs: NaN, near: [NaN, 1] }, true).arr, 0);
assert.equal(compactProgress({ ...onBoard, near: [NaN, 1] }, true).near, undefined);

// ---- when it is sent: at once on a new step, every 30–60 s otherwise ----
assert.ok(shouldSend(null, p, T), 'the first at once');
const last = sentOf(p, T);
assert.ok(!shouldSend(last, p, T + 20_000), 'nothing new: not yet');
assert.ok(shouldSend(last, p, T + HEARTBEAT_MS), 'every minute all the same');
const nextStop = compactProgress({ ...onBoard, lastStopIndex: 4, lastStop: 'Aarau' }, false);
assert.ok(!shouldSend(last, nextStop, T + STEP_GAP_MS - 1), 'a new step, but not sooner than the engine takes one');
assert.ok(shouldSend(last, nextStop, T + STEP_GAP_MS));
const later = compactProgress({ ...onBoard, arrMs: onBoard.arrMs! + 2 * 60_000 }, false);
assert.ok(!shouldSend(last, later, T + MIN_GAP_MS - 1));
assert.ok(shouldSend(last, later, T + MIN_GAP_MS), 'a later arrival after 30 s');
const lastNear = sentOf(withNear, T);
const moved = compactProgress({ ...onBoard, near: [7.95, 47.39] }, true);
assert.ok(shouldSend(lastNear, moved, T + MIN_GAP_MS), 'another rough position after 30 s');
assert.ok(!shouldSend(lastNear, compactProgress({ ...onBoard, near: [7.9068, 47.3519] }, true), T + MIN_GAP_MS), 'the same rough position: nothing new');

// ---- when it ends by itself ----
assert.equal(liveEnd(T, T + 3_600_000, null, T), T + 3_600_000 + AFTER_ARRIVAL_MS, '30 min after the arrival');
assert.equal(liveEnd(T, T + 3_600_000, null, T + 4_000_000), T + 4_000_000 + AFTER_ARRIVAL_MS, 'later than expected: from now');
assert.equal(liveEnd(T, T + 3_600_000, T + 3_000_000, T + 3_100_000), T + 3_000_000 + AFTER_ARRIVAL_MS, 'from the arrival reported');
assert.equal(liveEnd(T, T + 20 * 3_600_000, null, T), T + MAX_LIFE_MS, '12 h at most');

// ---- the journey's ends: never the traveller's own position ----
const gps: [number, number] = [8.5412345, 47.3787654];
const stopA = { title: 'Zürich, Central', lngLat: [8.5441, 47.3769] as [number, number] };
const stopB = { title: 'Bern', lngLat: [7.4391, 46.9488] as [number, number] };
const dest = { title: 'Bern, Bundesplatz', lngLat: [7.4441, 46.9467] as [number, number], subtitle: 'Bern', kanteId: 'x' };
const here = { title: 'Your location', lngLat: gps };
assert.deepEqual(liveEnds(here, dest, { from: true }, stopA, stopB), { from: stopA, to: dest }, 'from where you are: the first stop instead');
assert.deepEqual(liveEnds(here, dest, {}, stopA, stopB).from, stopA, 'known by its title too');
assert.deepEqual(liveEnds({ ...here, title: 'Map centre' }, dest, { from: true }, stopA, stopB).from, stopA, 'or by the app saying so');
assert.deepEqual(liveEnds(dest, here, {}, stopA, stopB), { from: dest, to: stopB }, 'swapped: the last stop instead');
assert.deepEqual(liveEnds(here, dest, { from: true }, null, null).from, { title: 'Your location', lngLat: [8.54, 47.38] }, 'a walk only: rounded to 500 m');
assert.deepEqual(liveEnds(here, dest, { from: true }, { title: 'x', lngLat: [NaN, NaN] }, null).from.lngLat, [8.54, 47.38], 'a stop without a position: rounded');
const picked = { title: 'Zürich HB', lngLat: [8.5402, 47.3781] as [number, number], kanteId: 'st:8503000' };
assert.equal(liveEnds(picked, dest, {}, stopA, stopB).from, picked, 'a place picked: as it is');
for (const e of Object.values(liveEnds(here, { ...here, title: 'Your location' }, { from: true, to: true }, null, null))) {
  assert.ok(e.lngLat.every((v) => Math.abs(v * 200 - Math.round(v * 200)) < 1e-9), 'no end more precise than 0.005°');
}

// ---- which journey, and what a tab does with the share ----
assert.equal(tripKey('a|d|1|2', dest), 'a|d|1|2>Bern, Bundesplatz@7.4441,46.9467');
assert.notEqual(tripKey('', dest), tripKey('', { ...dest, lngLat: [7.5, 46.9] }), 'two walks to different places are two journeys');
assert.equal(tripKey('', null), null);
assert.equal(tripKey(null, dest), null);
const k = { trip: tripKey('', dest)!, started: T, endsAt: T + 3_600_000 };
assert.equal(shareFate(k, k.trip, false, T, T + 1000), 'on', 'its journey on show: on, in any tab');
assert.equal(shareFate(k, tripKey('', stopB), true, T, T + 1000), 'closed', 'a walk elsewhere on show: closed at once');
assert.equal(shareFate(k, tripKey('a|d|1|2', dest), true, T, T + 1000), 'closed', 'another journey on show: closed at once');
assert.equal(shareFate(k, null, true, T, T + AWAY_MS), 'away', 'none on show for a while: a reload brings it back');
assert.equal(shareFate(k, null, true, T, T + AWAY_MS + 1), 'closed', '… then closed');
assert.equal(shareFate(k, tripKey('a|d|1|2', dest), false, T, T + 1000), 'away', 'another tab shows another journey: it is not that tab\'s to end');
assert.equal(shareFate(k, null, false, T, T + 10 * AWAY_MS), 'away');
assert.equal(shareFate(k, k.trip, true, T, T + 3_600_000), 'over', 'its time is up');
assert.equal(shareFate(k, null, false, T, T + MAX_LIFE_MS), 'over');

// ---- what the one following reads ----
const nowS = T / 1000;
const share = { progress: create(LiveProgressSchema, p), eta: { $typeName: 'kante.v1.LiveEta' as const, arr: nowS + 50 * 60, aimedArr: nowS + 39 * 60 + 240, live: true }, updatedAt: nowS - 30 };
assert.deepEqual(etaOf(share, nowS), { arr: p.arr, aimed: p.aimedArr, by: 'traveller' }, 'the traveller\'s while fresh');
assert.deepEqual(etaOf({ ...share, updatedAt: nowS - 300 }, nowS), { arr: nowS + 50 * 60, aimed: nowS + 39 * 60 + 240, by: 'engine' }, 'the engine\'s once the phone is quiet');
assert.deepEqual(etaOf({ ...share, eta: undefined, updatedAt: nowS - 300 }, nowS)?.by, 'traveller', 'no engine arrival: the last one sent');
assert.equal(etaOf({ progress: undefined, eta: undefined, updatedAt: nowS }, nowS), null);

assert.equal(etaText(nowS + 42 * 60, nowS + 39 * 60, fmt), 'Arrives 17:42, 3 min late');
assert.equal(etaText(nowS + 42 * 60, nowS + 42 * 60 + 20, fmt), 'Arrives 17:42, on time');
assert.equal(etaText(nowS + 40 * 60, nowS + 42 * 60, fmt), 'Arrives 17:40, 2 min early');
assert.equal(etaText(nowS + 40 * 60, 0, fmt), 'Arrives 17:40');
assert.equal(agoText(nowS - 10, nowS), 'Updated just now');
assert.equal(agoText(nowS + 5, nowS), 'Updated just now', 'a clock a little ahead');
assert.equal(agoText(nowS - 70, nowS), 'Updated 1 min ago');
assert.equal(agoText(nowS - 14 * 60, nowS), 'Updated 14 min ago');
assert.equal(agoText(nowS - 2 * 3600, nowS), 'Updated 2 h ago');

console.log('live share: ok');
