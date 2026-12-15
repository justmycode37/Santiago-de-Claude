// First steps, without using a compass. Run with node tools/test_walk_start.mts.
import assert from 'node:assert/strict';
import { create } from '@bufbuild/protobuf';
import { coord, Mode, QuayPrecision } from '../src/kante-api.ts';
import { TripSchema } from '../src/gen/kante/v1/engine_pb.js';
import { offset, type LngLat } from '../src/geo.ts';
import { busExit, continuingStraight } from '../src/walk-start.ts';

const origin: LngLat = [7.43223, 46.93760];
const north = (m: number) => offset(origin, 0, m);
const edge = { ll: origin, level: null, ref: 'B', key: 'B', bearing: 359, recordedBearing: true };
const trip = create(TripSchema, { line: { mode: Mode.BUS }, calls: [-200, 0, 300].map((m, seq) => ({
  seq, quay: { id: String(seq), pos: coord(north(m)), precision: QuayPrecision.EDGE, label: 'B' },
})) });
const stop = trip.calls[1];
const path = { coords: [origin, north(3), north(60)], net: true };
const exit = (changes: Partial<Parameters<typeof busExit>[3]> = {}) => busExit(trip, stop, [edge], { ...path, ...changes });
assert.equal(exit(), 'front');
assert.equal(exit({ coords: [origin, north(-90)] }), 'back');
assert.equal(exit({ coords: [origin, offset(origin, 25, 0)] }), null);
assert.equal(exit({ coords: [origin, offset(origin, 6, 2), north(30)] }), null);
assert.equal(exit({ coords: [origin, north(12)] }), null);
assert.equal(exit({ coords: [north(15), north(45)] }), null);
assert.equal(exit({ coords: [north(-7.5), north(45)] }), null);
assert.equal(exit({ levels: [0, 1, 1] }), null);
assert.equal(exit({ net: false }), null);
assert.equal(exit({ approxTo: 1 }), null);
assert.equal(exit({ approxFrom: 1 }), null);
assert.equal(exit({ noPath: true }), null);
assert.equal(busExit(trip, stop, [edge, edge], path), null);
assert.equal(busExit(trip, stop, [{ ...edge, recordedBearing: false }], path), null);
assert.equal(busExit(trip, stop, [{ ...edge, bearing: 180 }], path), null);
assert.equal(busExit(trip, { ...stop, plannedLabel: 'A' }, [edge], path), null);
assert.equal(busExit(trip, { ...stop, quay: { ...stop.quay!, precision: QuayPrecision.STATION } }, [edge], path), null);
assert.equal(busExit({ ...trip, line: { ...trip.line!, mode: Mode.TRAM } }, stop, [edge], path), null);
assert.equal(busExit({ ...trip, calls: trip.calls.slice(0, 2) }, stop, [edge], path), null);
trip.calls[2].skipped = true;
assert.equal(exit(), null);
trip.calls[2].skipped = false;
trip.calls[2].quay!.pos = coord(north(-100));
assert.equal(exit(), null);

const fixes = [0, 8, 16].map((m) => ({ ll: north(m), acc: 4, t: m * 700 }));
const now = fixes[2].t;
assert(continuingStraight(path, 16, fixes, now));
assert(!continuingStraight(path, 16, fixes.slice(1), now));
assert(!continuingStraight(path, 16, fixes, now + 9000));
assert(!continuingStraight(path, 16, fixes.map(f => ({ ...f, acc: 10 })), now));
assert(!continuingStraight(path, 16, fixes.map(f => ({ ...f, speed: 0 })), now));
assert(!continuingStraight(path, 16, fixes.map(f => ({ ...f, speed: 9 })), now));
assert(!continuingStraight(path, 16, fixes.map(f => ({ ...f, course: 180 })), now));
assert(!continuingStraight(path, 16, fixes.map(f => ({ ...f, ll: offset(f.ll, 10, 0) })), now));
assert(!continuingStraight({ ...path, coords: [origin, north(21), offset(origin, 25, 21)] }, 16, fixes, now));
console.log('Bus orientation and confirmation of the first steps passed');
