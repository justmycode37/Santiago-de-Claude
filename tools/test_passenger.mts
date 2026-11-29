// The same place for canvas, camera and marker, on a loop with a skipped call. Only the page's
// state and the GPS receiver are stubbed. The trip geometry, layout and projections are real.
import { mock } from 'node:test';
import assert from 'node:assert/strict';
import { KANTE_LIVE } from '../src/live.ts';
const app = new URL('../src/app/', import.meta.url);
const at = (x: number, y: number): LngLat => [7.44 + x / 76000, 46.95 + y / 111195];
const path = [at(0, 0), at(350, 0), at(350, 90), at(0, 90), at(0, 0), at(300, 0)];
const day = '2026-11-29', start = Math.floor(Date.now() / 1000) - 100;
const call = (seq: number, p: LngLat, t: number) => ({
  seq, arr: t, dep: t, quay: { lon: p[0], lat: p[1] }, skipped: seq === 1,
});
const trip = { tripId: 'loop', serviceDate: day, line: { name: '8', mode: 'tram' }, path,
  calls: [call(0, path[0], start), call(1, path[2], start + 30), call(2, path[4], start + 90),
    call(3, path[5], start + 120)], pathAt: [0, 2, 4, 5] };
const ride = { type: 'ride', legs: [trip], live: [{}] };
const conn = { parts: [ride] }, tracking = { track: { i: 0, off: false, missed: null } };
let now = (start + 100) * 1000;
const phone = at(140, 0);
mock.module(new URL('state.ts', app).href, { exports: { journey: { conn, list: false, steps: [{ type: 'ride', s: ride }] }, tracking } });
mock.module(new URL('location.ts', app).href, { exports: { fixTime: () => now, userAccuracy: 5, userLngLat: phone } });
mock.module(new URL('../src/engine.ts', import.meta.url).href, { exports: { KANTE: {} } });
const { confirmPassenger, passengerPlace } = await import(new URL('passenger.ts', app).href);
const key = 'loop|' + day;
assert.equal(passengerPlace(key, now), null);
confirmPassenger(conn, trip, 1.02, true);
for (let i = 0; i < 10; i++) {
  const p = passengerPlace(key, now);
  assert.ok(p?.recent);
  assert.equal(p.rec.nextSeq, 3, 'uses the second pass of the street');
  const twice = passengerPlace(key, now);
  assert.deepEqual(twice.ll, p.ll, 'camera and marker use the canvas position');
  assert.deepEqual(p.ll, KANTE_LIVE.pointAtShare(p.rec, p.f));
  assert.ok(KANTE_LIVE.distKm(p.ll, phone) < 0.055);
  phone[0] += 10 / 76000; now += 1000;
}
// Shorten the earlier loop while the phone is still on the last hop.
const shorter = { ...trip, path: [path[0], at(200, 0), at(200, 90), ...path.slice(3)] };
const before = passengerPlace(key, now)!;
ride.live[0] = { trip: shorter, at: Date.now() + 1 };
now += 1000;
const after = passengerPlace(key, now)!;
assert.ok(KANTE_LIVE.distKm(before.ll, after.ll) < 0.025, 'refreshed geometry keeps the passenger on the same part of the hop');

confirmPassenger(conn, trip, 1.02, true, Date.now() + 2);
const restored = passengerPlace(key, now)!;
assert.ok(KANTE_LIVE.distKm(after.ll, restored.ll) < .001, 'nearby trip refresh rebases the same state');

assert.equal(passengerPlace('loop|2026-11-28', now), null);
assert.equal(passengerPlace('bunched|' + day, now), null);
tracking.track.off = true;
assert.equal(passengerPlace(key, now), null, 'raw tracking can revoke an explicit pick');
tracking.track.off = false;
assert.equal(passengerPlace(key, now), null, 'getting back near the track does not restore a previous pick');
console.log('Passenger drawing passed on a repeated street, skipped call, bunched rival, different service day and alighting.');

const { PassengerFilter } = await import('../src/app/passenger-filter.ts');
for (const visible of [false, true]) {
  const filter = new PassengerFilter();
  if (visible) filter.update(0, 500, 20);
  let centre = 0;
  for (let i = 0; i <= 60; i++) {
    const at = 1000 + i * 100;
    centre = filter.update(at, 500, 20, { at, m: 400, accuracy: 5 });
    if (!i) assert.equal(centre, visible ? 500 : 420, 'first accepted anchor or start of visual handover');
    if (visible && i === 5) assert.ok(centre < 500 && centre > 420, 'ease back once from the visible engine');
  }
  assert.equal(centre, 420, 'stationary passenger inside the rear of the vehicle');
}
