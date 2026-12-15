// Tests for where the map's live vehicles are drawn (src/live-layout.ts, src/live-lines.ts, src/vector-lines.ts and the
// gliding in src/live.ts): never back along their way, never sideways off it, buses on the roads the map draws.
// Offline; exit code 1 on any failure.
//
//   node tools/test_live_layout.mts
import { KANTE_LIVE } from '../src/live.ts';
import { distKm } from '../src/geo.ts';
import { DrawnLines, layRoad, railTunnels } from '../src/live-lines.ts';
import { VehicleLayout, makeOf, lengthOf, mergeAnswer } from '../src/live-layout.ts';
import type { LayoutVehicle } from '../src/live-layout.ts';
import { tileLines } from '../src/vector-lines.ts';
import { Mode } from '../src/kante-api.ts';
import { C as coordOf, onward, way } from './kante-fixtures.mts';
import { HOP_PRECISION, encodePath } from '../src/polyline.ts';

let passed = 0, failed = 0;
const check = (ok: boolean, what: string) => { if (ok) passed++; else failed++; console.log(`  ${ok ? 'ok  ' : 'FAIL'}  ${what}`); };
const { showVehicle } = KANTE_LIVE;
const m = (a: LngLat, b: LngLat) => distKm(a, b) * 1000;
// metres east / north of a point near Bern, as [lon, lat]
const O: LngLat = [7.44, 46.95], KX = 111320 * Math.cos((O[1] * Math.PI) / 180), KY = 110540;
const at = (e: number, n: number): LngLat => [O[0] + e / KX, O[1] + n / KY];
const enc = (pts: LngLat[]) => encodePath(pts, HOP_PRECISION); // a hop's way as the engine sends it

for (const [operator, name, count, length] of [
  ['Basler Verkehrsbetriebe', '3', 7, 42.86], ['Basler Verkehrsbetriebe', '15', 5, 31.63],
  ['Städtische Verkehrsbetriebe Bern', '6', 7, 42.5], ['Städtische Verkehrsbetriebe Bern', '9', 7, 41.45],
  ['Verkehrsbetriebe Zürich', '10', 5, 36], ['Verkehrsbetriebe Zürich', '11', 7, 42.86], ['Transports Publics Genevois', '14', 6, 44],
  ['Baselland Transport', '10', 6, 44.89], ['Baselland Transport', '19', 7, 44.18], ['Other', '15', 5, 41],
] as const) {
  const make = makeOf({ mode: Mode.TRAM, operator, name });
  check(make.parts.length === count && Math.abs(lengthOf(make) - length) < 0.001, operator + ' ' + name + ': ' + count + ' sections, ' + length + ' m including joints');
}
// Germany and Austria (docs/line-colours.md, "Germany and Austria"); a Swiss IC and S-Bahn are as before
for (const [mode, category, length] of [
  [Mode.RAIL, 'RJX', 207.5], [Mode.RAIL, 'WB', 154.5], [Mode.RAIL, 'FLX', 309.9], [Mode.RAIL, 'IC', 309.9],
  [Mode.RAIL, 'S', 102.7], [Mode.METRO, 'U', 118],
] as const) {
  const l = lengthOf(makeOf({ mode, category, operator: 'x', name: category + '1' }));
  check(Math.abs(l - length) < 0.1, `${category}: ${length} m (${l.toFixed(1)})`);
}
for (const dir of [-1, 1]) {
  const A = at(-80 * dir, 0), B = at(0, 0), C = at(0, 80 * dir);
  const inbound = { from: coordOf(A), to: coordOf(B), dep: 0, arr: 60, way: way(enc([A, B])), line: { mode: Mode.TRAM } };
  const outward = { from: coordOf(B), to: coordOf(C), dep: 75, arr: 135, way: way(enc([B, C])), nextSeq: 3 };
  const onOut = onward({ nextSeq: outward.nextSeq, to: outward.to, dep: outward.dep, arr: outward.arr, way: outward.way });
  const dwell = { ...inbound, from: coordOf(B), to: coordOf(B), way: undefined, onward: onOut };
  const bodies = [KANTE_LIVE.bodyAt({ ...inbound, onward: onOut }, 1, 42), KANTE_LIVE.bodyAt(dwell, 0, 42, inbound),
    KANTE_LIVE.bodyAt({ ...outward, line: inbound.line }, 0, 42, inbound)];
  check(bodies.every(b => b && m(b[0], bodies[0]![0]) < 0.1 && m(b[b.length - 1], bodies[0]!.at(-1)!) < 0.1),
    'both ends keep their places through arrival, dwell and departure on a bend, direction ' + dir);
  const end = KANTE_LIVE.bodyAt({ ...dwell, onward: undefined }, 0, 42, inbound);
  check(!!end && Math.abs(m(end[0], B) - 21) < 1 && Math.abs(m(end.at(-1)!, B) - 21) < 1,
    'unknown front stop at terminus: keep the centre estimate, direction ' + dir);
  KANTE_LIVE.setTramMarks(p => m(p, B) < 1 ? B : null);
  const approach = KANTE_LIVE.bodyAt({ ...inbound, onward: onOut }, 1, 42)!;
  const halt = KANTE_LIVE.bodyAt(dwell, 0, 42, inbound)!;
  const departure = KANTE_LIVE.bodyAt({ ...outward, line: inbound.line }, 0, 42, inbound)!;
  const terminus = KANTE_LIVE.bodyAt({ ...dwell, onward: undefined }, 0, 42, inbound)!;
  check([approach, halt, departure, terminus].every(b => m(b.at(-1)!, B) < 1 && m(b[0], halt[0]) < 1),
    'surveyed stop bar: cab and tail keep their places into and out of a bend, direction ' + dir);
  const bad = at(0, 12);
  KANTE_LIVE.setTramMarks(() => bad);
  check(KANTE_LIVE.stopInset(dwell, 0, 42) === 0, 'stop bar off this track: centre estimate');
  KANTE_LIVE.setTramMarks(null);
}

// One quay on two separately surveyed hops. Either endpoint can miss the bar by 3.79 m.
for (const missed of ['inbound', 'outbound']) {
  const A = at(-200, 0), B = at(0, 0), C = at(200, 0), off = at(3.79, 0);
  const line = { mode: Mode.TRAM, operator: 'BVB', name: '3' };
  const rec = { tripId: 'bar', t: 0, serviceDate: 'd', line, from: coordOf(A), to: coordOf(B), dep: 0, arr: 60, nextSeq: 1,
    way: way(enc([A, missed === 'inbound' ? off : B])),
    onward: onward({ to: coordOf(C), nextSeq: 2, dep: 70, arr: 130, way: way(enc([missed === 'outbound' ? off : B, C])) }) };
  KANTE_LIVE.setTramMarks(p => p === B ? B : null);
  const layout = new VehicleLayout<LayoutVehicle>();
  let prev = -Infinity, forward = true, maxStep = 0;
  for (let ms = 58000; ms <= 75000; ms += 50) {
    layout.step([rec], ms / 1000, ms);
    const cars = layout.place([rec], ms, () => true)[0].cars!;
    const mid = (cars[0][0][0] + cars.at(-1)![1][0]) / 2;
    if (Number.isFinite(prev)) maxStep = Math.max(maxStep, (mid - prev) * KX);
    forward &&= mid >= prev - 0.05 / KX;
    prev = mid;
  }
  check(forward && maxStep < 1, missed + ' endpoint off the bar: continuous forward layout through dwell');
  KANTE_LIVE.setTramMarks(null);
}

console.log('never back along its way');
{
  // shown standing at B (its arrival time has passed); the next answer was worked out a moment before it arrived
  const A = at(0, 0), B = at(500, 0), C = at(1000, 0);
  const ab = { from: coordOf(A), to: coordOf(B), dep: 0, arr: 60, nextSeq: 2, frac: 0.9, t: 54, way: way(enc([A, B])), onward: onward({ nextSeq: 3, to: coordOf(C), dep: 90, arr: 150, way: way(enc([B, C])) }) };
  let s = showVehicle(null, ab, 61, 0);
  check(m(s.ll, B) < 1.5, `past its arrival it stands at the stop (${m(s.ll, B).toFixed(1)} m off)`);
  const early = { ...ab, frac: 0.99, t: 59.4 };
  let back = 0, last = s.ll;
  for (let ms = 16; ms < 3000; ms += 16) {
    s = showVehicle(s, early, 61 + ms / 1000 - 0.8, ms);
    back = Math.max(back, m(B, last) < m(B, s.ll) ? m(last, s.ll) : 0);
    last = s.ll;
  }
  check(back < 0.01, `an answer from a moment before it arrived: it stays at the stop (${back.toFixed(2)} m back)`);
  // shown on Bâ†’C; a newer answer has it still on Aâ†’B (a delay): it waits, never back to Aâ†’B
  const bc = { from: coordOf(B), to: coordOf(C), dep: 90, arr: 150, nextSeq: 3, frac: 0.2, t: 102, way: way(enc([B, C])) };
  let w = showVehicle(null, bc, 102, 0);
  const shownAt = w.ll;
  const late = { ...ab, frac: 0.5, t: 103, dep: 70, arr: 130 };
  let wBack = 0, wLast = w.ll;
  for (let ms = 16; ms < 12000; ms += 16) {
    w = showVehicle(w, late, 103 + ms / 1000, ms);
    if (m(w.ll, C) > m(wLast, C) + 1e-6) wBack = Math.max(wBack, m(w.ll, wLast));
    wLast = w.ll;
  }
  const v0 = 500 / 60, stopM = (v0 * v0) / 4; // braking at 2 m/sÂ² from its pace
  check(wBack === 0 && (w.v || 0) === 0 && m(w.ll, shownAt) <= stopM + 1, `a delay reported after it was shown further on: it comes to a stand, never back (${m(w.ll, shownAt).toFixed(1)} m on, braking)`);
  // the same hop, an answer far behind what is shown: it waits, does not jump back
  const g = KANTE_LIVE.glide(0.8, 0.1, 0.01, 0.016);
  check(g === 0.8, 'gliding: a target far behind is waited for, not jumped to');
}

console.log('kept behind the one in front');
{
  // two trams heading east on one track, the second arriving at the stop where the first stands
  const S = at(0, 0), N = at(400, 0), P = at(-400, 0);
  KANTE_LIVE.setTramMarks(p => m(p, S) < 1 ? S : null);
  const line = { mode: Mode.TRAM, name: '9', category: 'T' };
  const first: LayoutVehicle = { tripId: 'a', serviceDate: 'd', line, t: 0, from: coordOf(S), to: coordOf(S), dep: 200, arr: 0, nextSeq: 5, point: coordOf(S), way: undefined,
    onward: onward({ nextSeq: 6, to: coordOf(N), dep: 200, arr: 260, way: way(enc([S, N])) }) };
  const second = (tt: number): LayoutVehicle => ({ tripId: 'b', serviceDate: 'd', line, t: tt, from: coordOf(P), to: coordOf(S), dep: 0, arr: 60, nextSeq: 5, frac: tt / 60, way: way(enc([P, S])),
    onward: onward({ nextSeq: 6, to: coordOf(N), dep: 300, arr: 360, way: way(enc([S, N])) }) });
  const L = new VehicleLayout<LayoutVehicle>();
  let lastFront: LngLat | null = null, back = 0, gap = Infinity;
  for (let ms = 0; ms < 70000; ms += 50) {
    const tt = ms / 1000, list = [first, second(Math.min(60, tt))];
    L.step(list, tt, ms);
    const placed = L.place(list, ms, () => true), b = placed.find((x) => x.k === 'b|d')!, a = placed.find((x) => x.k === 'a|d')!;
    const front = b.cars![b.cars!.length - 1][1], tail = a.cars![0][0];
    if (lastFront && front[0] < lastFront[0]) back = Math.max(back, m(front, lastFront));
    lastFront = front;
    if (tt > 50) gap = Math.min(gap, (tail[0] - front[0]) * KX);
  }
  check(back < 0.01, `the one arriving behind never goes back (${back.toFixed(2)} m)`);
  check(gap > 0, `â€¦and stops behind the other's tail (${gap.toFixed(1)} m apart)`);
  // three standing at one stop, first shown together: one behind the other, none over another
  {
    const L3 = new VehicleLayout<LayoutVehicle>();
    const at3 = (k: string, dep: number): LayoutVehicle => ({ tripId: k, serviceDate: 'd', line, t: 0, from: coordOf(S), to: coordOf(S), dep, arr: 0, nextSeq: 5, point: coordOf(S),
      onward: onward({ nextSeq: 6, to: coordOf(N), dep, arr: dep + 60, way: way(enc([S, N])) }), behind: way(enc([P, S])) });
    const list3 = [at3('x', 30), at3('y', 60), at3('z', 90)];
    L3.step(list3, 0, 0);
    const pl = L3.place(list3, 0, () => true), mid = (k: string) => { const c = pl.find((x) => x.k === k + '|d')!.cars!; return (c[0][0][0] + c[c.length - 1][1][0]) / 2; };
    const xs = ['x', 'y', 'z'].map(mid).sort((a, b) => b - a), gaps = [xs[0] - xs[1], xs[1] - xs[2]].map((d) => d * KX);
    check(gaps.every((g) => g > 39.5), `three at one stop, first shown together: one behind the other (${gaps.map((g) => g.toFixed(1)).join(', ')} m apart)`);
  }
  KANTE_LIVE.setTramMarks(null);
  // an answer that lacks a vehicle keeps it for two answers
  const v1 = second(10), v2 = { ...second(10), tripId: 'c' };
  let list = mergeAnswer<LayoutVehicle & { missed?: number }>([], [v1, v2]);
  list = mergeAnswer(list, [v1]);
  check(list.length === 2 && list[1].missed === 1, 'a vehicle an answer lacks is kept');
  list = mergeAnswer(mergeAnswer(list, [v1]), [v1]);
  check(list.length === 1, 'â€¦for two answers');
}

console.log('a bus on the road the map draws');
{
  // the map draws a road 2 m north of the engine's way (eastâ€“west), then turning north; another road 9 m south
  const lines = new DrawnLines();
  lines.add('t', [
    { cls: 'secondary', tunnel: false, bridge: false, oneway: false, pts: [at(-50, 2), at(200, 2), at(200, 200)] },
    { cls: 'minor', tunnel: false, bridge: false, oneway: false, pts: [at(-50, -9), at(300, -9)] },
  ]);
  const raw = [at(0, 0), at(198, 0), at(198, 150)];
  const laid = layRoad(raw, lines);
  const offsets = laid.pts.slice(3, 30).map((p) => (p[1] - O[1]) * KY);
  check(offsets.every((o) => o > 0.9 && o < 1.1), `laid onto the drawn road, 1 m right of its middle (${Math.min(...offsets).toFixed(2)}â€“${Math.max(...offsets).toFixed(2)} m north)`);
  const cum = laid.cum[laid.cum.length - 1] * 1000;
  check(Math.abs(cum - 348) < 1, `measured along the engine's way (${cum.toFixed(1)} m)`);
  let step = 0;
  for (let k = 1; k < laid.pts.length; k++) {
    const d = m(laid.pts[k - 1], laid.pts[k]), along = (laid.cum[k] - laid.cum[k - 1]) * 1000;
    step = Math.max(step, Math.abs(d - along));
  }
  check(step < 2, `no step sideways anywhere along it (at most ${step.toFixed(2)} m more than it goes on)`);
  check(laid.complete === false, 'a way crossing tiles not yet in is laid again later');
  // at the end of its run (nothing ahead): all of it on its way, arriving and standing alike
  const E = at(198, 150), bus = { mode: Mode.BUS, name: '12', category: 'B' };
  const arriving = { from: coordOf(at(0, 0)), to: coordOf(E), dep: 0, arr: 60, nextSeq: 9, frac: 1, t: 60, way: way(enc(raw)), line: bus };
  const standing = { from: coordOf(E), to: coordOf(E), dep: 60, arr: 60, nextSeq: 9, point: coordOf(E), line: bus };
  const b1 = KANTE_LIVE.bodyAt(arriving, 1, 18)!, b2 = KANTE_LIVE.bodyAt(standing, 0, 18, arriving)!;
  const front1 = b1[b1.length - 1], front2 = b2[b2.length - 1];
  check(m(front1, E) < 0.6 && m(front2, front1) < 0.6, `its front at the end of its way, as it came in and standing (${m(front1, E).toFixed(1)} m, ${m(front2, front1).toFixed(1)} m apart)`);
  // no drawn road near: the engine's way as it is
  const far = layRoad([at(0, 500), at(100, 500)], lines);
  check(far.pts.length === 2 && far.pts[0] === raw[0] || m(far.pts[0], at(0, 500)) < 0.01, 'no drawn road near: its own way');
}

console.log('a train on a bridge, in a tunnel');
{
  // a drawn track 1 m north of the way (east–west): on the ground, on a bridge (200–400 m), on the ground, in a tunnel (600–800 m)
  const rails = new DrawnLines(), roads = new DrawnLines();
  const piece = (from: number, to: number, tunnel: boolean, bridge: boolean) => ({ cls: 'rail', tunnel, bridge, oneway: false, pts: [at(from, 1), at(to, 1)] });
  rails.add('t', [piece(-50, 200, false, false), piece(200, 400, false, true), piece(400, 600, false, false), piece(600, 850, true, false)]);
  const { cum, tunnel: level } = railTunnels([at(0, 0), at(800, 0)], rails);
  const where = (from: number, to: number) => [...level].filter((_, k) => cum[k] * 1000 > from && cum[k] * 1000 < to);
  check(where(220, 380).every((x) => x === 2), 'on the bridge: level 2');
  check(where(0, 180).every((x) => x === 0) && where(420, 580).every((x) => x === 0), 'off it: on the ground');
  check(where(620, 780).every((x) => x === 1), 'in the tunnel: level 1');
  roads.add('t', [{ cls: 'secondary', tunnel: false, bridge: true, oneway: false, pts: [at(-50, 2), at(300, 2)] }]);
  const laid = layRoad([at(0, 0), at(200, 0)], roads);
  check(!!laid.tunnel && laid.tunnel.every((x) => x === 2), 'a bus on a road bridge: level 2');
  const short = new DrawnLines();
  short.add('t', [piece(-50, 100, false, false), piece(100, 120, false, true), piece(120, 250, false, false)]);
  const s2 = railTunnels([at(0, 0), at(200, 0)], short);
  check([...s2.tunnel].filter((_, k) => s2.cum[k] * 1000 > 102 && s2.cum[k] * 1000 < 118).every((x) => x === 2), 'a short bridge (20 m): level 2 too');
}

console.log("the base map's tiles");
{
  // a hand-made tile: one layer "transportation", one line of class "rail" from (100,100) to (200,4196) in 4096 units,
  // running past the tile's edge (as tiles do around their edge): cut at it
  const bytes: number[] = [];
  const varint = (v: number, out: number[]) => { while (v >= 0x80) { out.push((v & 0x7f) | 0x80); v = Math.floor(v / 128); } out.push(v); };
  const field = (f: number, wire: number, out: number[]) => varint((f << 3) | wire, out);
  const lenField = (f: number, body: number[], out: number[]) => { field(f, 2, out); varint(body.length, out); out.push(...body); };
  const str = (s: string) => [...Buffer.from(s)];
  const zz = (n: number) => (n << 1) ^ (n >> 31);
  const geom: number[] = [];
  for (const v of [(1 << 3) | 1, zz(100), zz(100), (1 << 3) | 2, zz(100), zz(4096)]) varint(v, geom);
  const feat: number[] = [];
  const tags: number[] = []; varint(0, tags); varint(0, tags);
  lenField(2, tags, feat); field(3, 0, feat); varint(2, feat); lenField(4, geom, feat);
  const val: number[] = []; lenField(1, str('rail'), val);
  const layer: number[] = [];
  lenField(1, str('transportation'), layer); lenField(2, feat, layer); lenField(3, str('class'), layer); lenField(4, val, layer); field(5, 0, layer); varint(4096, layer);
  lenField(3, layer, bytes);
  const ls = tileLines(new Uint8Array(bytes), 14, 8530, 5766, 'transportation', new Set(['rail']));
  const whole = tileLines(new Uint8Array(bytes), 14, 8530, 5766, 'transportation', new Set(['rail']), false);
  check(ls.length === 1 && ls[0].cls === 'rail' && ls[0].pts.length === 2, 'a line of the class asked for is read');
  const len = (l: LngLat[]) => m(l[0], l[l.length - 1]);
  check(len(ls[0].pts) < len(whole[0].pts) - 30, `cut at the tile's edge (${len(ls[0].pts).toFixed(0)} of ${len(whole[0].pts).toFixed(0)} m)`);
  check(tileLines(new Uint8Array(bytes), 14, 8530, 5766, 'transportation', new Set(['primary'])).length === 0, 'other classes are left out');
}

console.log(`\n${passed} passed, ${failed} failed`);
process.exit(failed ? 1 : 0);
