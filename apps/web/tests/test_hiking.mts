import { assert, eq, finish, near, test, withRules } from './test-util.mts';
import { cumKm, offset, pointAtKm } from '../src/geo.ts';
import type { Fix } from '../src/gps-filter.ts';
import { loadRules } from '../src/rules.ts';
import { follow, trail, type Walk } from '../src/extensions/hiking/progress.ts';

withRules();
const ask = await loadRules();
type Progress = Walk['progress'];
type Line = ReturnType<typeof hikeLine>;
const step = (line: Line, walk: Walk | null, fix: Fix) =>
  follow(ask, line.path, walk, fix, fix.t, { hs: [], kms: [] }, 4.7);

/** Trails in kilometres east and north of 8, 47. */
const hikeLine = (...xy: [number, number][]) => {
  const corners = xy.map(([x, y]) => offset([8, 47], x * 1000, y * 1000)),
    at = cumKm(corners),
    n = Math.round(at.at(-1)! / 0.02);
  const pts = Array.from({ length: n + 1 }, (_, i) => pointAtKm(corners, at, (at.at(-1)! * i) / n));
  return { pts, cum: cumKm(pts), path: trail(pts) };
};
/** Walks `kms` one after the other at 4 km/h, a fix every 10 s and a few metres off; `gapS`: how long the phone was away before. */
const hikeWalk = (line: Line, kms: [from: number, to: number, gapS?: number][], walk: Walk | null = null) => {
  let t = walk?.state.seen ?? 1e12,
    i = 0;
  const seen: (Progress | null)[] = [];
  for (const [from, to, gapS = 10] of kms) {
    t += (gapS - 10) * 1000;
    const n = Math.max(1, Math.round(Math.abs(to - from) / (4 / 360)));
    for (let k = 0; k <= n; k++) {
      const ll = offset(
        pointAtKm(line.pts, line.cum, from + ((to - from) * k) / n),
        6 * Math.sin(++i),
        6 * Math.cos(i * 1.7),
      );
      walk = step(line, walk, { ll, acc: 10, t: (t += 10_000) });
      seen.push(walk?.progress);
    }
  }
  return { walk: walk!, seen, last: seen.at(-1) };
};
const hikeSays = (p: Progress | null | undefined) =>
  p
    ? `${p.left.toFixed(1)} left, ${!p.reverse ? 'to the end' : 'to the start'}${p.arrived ? ', there' : ''}`
    : 'unsure';
const LOOP = hikeLine([0, 0], [2, 0], [2, 2], [0, 2], [0, 0]); // 8 km
const BACK = hikeLine([0, 0], [4, 0], [0, 0]); // 4 km there, 4 km back
const ZIGZAG = hikeLine(
  [-0.5, 0],
  [0.15, 0],
  [0.15, 0.015],
  [0, 0.015],
  [0, 0.03],
  [0.15, 0.03],
  [0.15, 0.045],
  [0, 0.045],
  [0, 0.06],
  [0.5, 0.06],
); // legs 150 m long, 15 m apart
const HAIRPIN = hikeLine([0, 0], [1, 0], [1, 0.03], [0, 0.03], [0, 0.06], [1, 0.06]); // 3 legs 30 m apart
test('a hike: what is left on a loop, there and back, and between hairpins', () => {
  const run = (line: Line, ...kms: [number, number, number?][]) => hikeSays(hikeWalk(line, kms).last);
  eq(
    [run(LOOP, [0, 0]), run(LOOP, [0, 3]), run(LOOP, [0, 8]), run(LOOP, [8, 7]), run(LOOP, [5, 6]), run(LOOP, [6, 5])],
    [
      '8.0 left, to the end',
      '5.0 left, to the end',
      '0.0 left, to the end, there',
      '7.0 left, to the start',
      '2.0 left, to the end',
      '5.0 left, to the start',
    ],
  );
  eq(
    [
      run(BACK, [0, 0]),
      run(BACK, [0, 3]),
      run(BACK, [0, 5]),
      run(BACK, [0, 8]),
      run(BACK, [2, 2]),
      run(BACK, [2, 2.2]),
      run(BACK, [6, 6.2]),
    ],
    [
      '8.0 left, to the end',
      '5.0 left, to the end',
      '3.0 left, to the end',
      '0.0 left, to the end, there',
      'unsure',
      '5.8 left, to the end',
      '1.8 left, to the end',
    ],
  );
  // At the far end of the trail, then back the way you came.
  const { seen: back } = hikeWalk(LOOP, [
      [4, 8],
      [8, 8],
      [8, 7.8],
    ]),
    there = back.findIndex((p) => p?.arrived);
  assert(
    there > 0 &&
      back.slice(there).every((p) => !p || p.arrived || p.reverse || p.left < 0.15) &&
      hikeSays(back.at(-1)) === '7.8 left, to the start',
  );
  // Halfway, both ways have the same way left, but not the same climb: not said before you move.
  eq(
    [run(LOOP, [4, 4]), run(LOOP, [4, 4.2]), run(LOOP, [4, 3.8])],
    ['unsure', '3.8 left, to the end', '3.8 left, to the start'],
  );
  // Turned round before the far end: what is left is the way back, not the way on.
  eq(
    [run(BACK, [0, 3], [3, 2]), run(HAIRPIN, [0, 1.56]), run(HAIRPIN, [0, 2.56])],
    ['2.0 left, to the start', '1.5 left, to the end', '0.5 left, to the end'],
  );
  // Never a wrong number on the way.
  for (const [line, to] of [
    [LOOP, 8],
    [BACK, 8],
    [HAIRPIN, 3.06],
    [ZIGZAG, 1.66],
  ] as const) {
    const { seen } = hikeWalk(line, [[0, to]]);
    const off = seen.filter(
      (p, k) => p && Math.abs(line.cum.at(-1)! - (to * k) / (seen.length - 1) - p.left) > 0.12,
    ).length;
    assert(
      !off && seen.filter(Boolean).length > seen.length * 0.9,
      `${off} wrong, ${seen.filter(Boolean).length} of ${seen.length} shown`,
    );
  }
});
test('a hike: the phone back out of the pocket, breaks, and off the trail', () => {
  // Away for 45 min: 3 km on, past the far end; or for 5 min only: 300 m on, still before it.
  eq(
    [
      [1, 4, 2700],
      [2.8, 5.8, 2700],
      [3.4, 3.7, 270],
    ].map(([a, b, s]) =>
      hikeSays(
        hikeWalk(BACK, [
          [0, a],
          [b, b, s],
        ]).last,
      ),
    ),
    ['4.0 left, to the end', '2.2 left, to the end', '4.3 left, to the end'],
  );
  // Ten minutes later at a place passed both ways: 100 m on after a rest, or already on the way back? Not said until you walk on.
  eq(
    [
      hikeWalk(BACK, [
        [0, 3.5],
        [3.6, 3.6, 600],
      ]),
      hikeWalk(BACK, [
        [0, 3.5],
        [3.6, 3.8, 600],
      ]),
      hikeWalk(BACK, [
        [0, 3.5],
        [4.4, 4.6, 600],
      ]),
    ].map((r) => hikeSays(r.last)),
    ['unsure', '4.2 left, to the end', '3.4 left, to the end'],
  );
  // With a steady GPS: an hour later at the very place it was last seen at, on the way back by now? But a rest seen all along is no time to have walked in.
  const still = (walk: Walk, s: number) =>
    step(BACK, walk, { ll: walk.state.at.ll, acc: 10, t: walk.state.seen + s * 1000 })!;
  const { walk: hutUp } = hikeWalk(BACK, [[0, 3.5]]),
    rested = Array.from({ length: 60 }).reduce<Walk>((w) => still(w, 10), hutUp);
  eq([hikeSays(still(hutUp, 3600).progress), hikeSays(rested.progress)], ['unsure', '4.5 left, to the end']);
  assert(hikeWalk(BACK, [[3.5, 3.7]], rested).seen.every((p) => p && p.left > 4.2));
  // An hour on a bench by the trail changes nothing.
  const bench = hikeWalk(LOOP, [[0, 3], ...Array.from({ length: 180 }, (): [number, number] => [3, 3])]);
  assert(bench.seen.slice(-300).every((p) => p && Math.abs(p.left - 5) < 0.05 && !p.reverse));
  const { walk } = hikeWalk(LOOP, [[0, 3]]),
    at = (km: number, side: number) => offset(pointAtKm(LOOP.pts, LOOP.cum, km), side, 0);
  const hut = step(LOOP, walk, { ll: at(3, 200), acc: 10, t: walk.state.seen + 300_000 })!;
  assert(Math.abs(hut.state.off! - 200) < 15 && hut.off && !hut.progress);
  eq(
    [hikeSays(hikeWalk(LOOP, [[3.1, 3.2, 1800]], hut).last), hikeWalk(LOOP, [[3.1, 3.2, 1800]], hut).walk.off],
    ['4.8 left, to the end', false],
  );
  // Out of the pocket beside the trail: not where it was last seen.
  const seenOff = step(LOOP, walk, { ll: at(3, 200), acc: 10, t: walk.state.seen + 30_000 })!,
    later = step(LOOP, seenOff, { ll: at(3.2, 200), acc: 10, t: walk.state.seen + 900_000 })!;
  eq(
    [hut, seenOff, later].map((w) => w.state.unseen > 0),
    [true, false, true],
  );
  // A quarter of an hour beside the trail, seen all along, then back on it 90 m earlier: not on the way back.
  const beside = Array.from({ length: 90 }).reduce<Walk>(
    (w) => step(BACK, w, { ll: offset(hutUp.state.at.ll, 0, 70), acc: 10, t: w.state.seen + 10_000 })!,
    hutUp,
  );
  const again = hikeWalk(BACK, [[3.41, 3.6]], beside);
  assert(
    beside.state.off! > 60 &&
      !again.walk.off &&
      hikeSays(again.last) === '4.4 left, to the end' &&
      again.seen.every((p) => !p || p.left > 4.2),
  );
  // Opened at a loop's start, then in the pocket: walked the other way, or fast the signed way? Not said until you walk on.
  eq(
    [
      hikeWalk(LOOP, [
        [0, 0],
        [5, 5, 3600],
      ]),
      hikeWalk(LOOP, [
        [0, 0],
        [5, 4.8, 3600],
      ]),
      hikeWalk(LOOP, [
        [0, 0],
        [3, 3.2, 3600],
      ]),
    ].map((r) => hikeSays(r.last)),
    ['unsure', '4.8 left, to the start', '4.8 left, to the end'],
  );
  // ... also where the loop ends 20 m from its start, or is a small one at the far end.
  const open = hikeLine([0, 0], [2, 0], [2, 2], [0, 2], [0, 0.02]),
    summit = hikeLine([0, 0], [4, 0], [4.3, 0.3], [4.6, 0], [4.3, -0.3], [4, 0], [0, 0]);
  eq(
    [
      hikeWalk(open, [
        [0, 0],
        [5, 5, 3600],
      ]),
      hikeWalk(summit, [
        [0, 0],
        [5, 5, 3600],
      ]),
    ].map((r) => hikeSays(r.last)),
    ['unsure', 'unsure'],
  );
  // ... or 70 m from it; there, going on to the start (or, the other way round, to the end) is not setting off again.
  const wide = hikeLine([0, 0], [2, 0], [2, 2], [0, 2], [0, 0.07]),
    whole = wide.cum.at(-1)!;
  eq(
    [
      hikeWalk(wide, [
        [0, 0],
        [5, 5, 3600],
      ]),
      hikeWalk(wide, [
        [0, 0],
        [5, 4.8, 3600],
      ]),
    ].map((r) => hikeSays(r.last)),
    ['unsure', '4.8 left, to the start'],
  );
  for (const [from, to, y] of [
    [whole - 1, whole, [70, 0]],
    [1, 0, [0, 70]],
  ] as const) {
    let { walk: w } = hikeWalk(wide, [[from, to]]);
    for (let i = 0; i <= 12; i++)
      w = step(wide, w, {
        ll: offset([8, 47], 0, y[0] + (y[1] - y[0]) * Math.min(1, i / 7)),
        acc: 10,
        t: w.state.seen + 10_000,
      })!;
    assert(w.progress?.arrived, hikeSays(w.progress));
  }
  // Too coarse to use, or never on the trail: nothing.
  eq(
    [
      step(LOOP, walk, { ll: at(5, 0), acc: 200, t: walk.state.seen + 10_000 })?.state.seen === walk.state.seen,
      step(LOOP, null, { ll: at(3, 900), acc: 5, t: 1 }),
    ],
    [true, null],
  );
});

test('an uneven profile: the marker, remaining climb and walking speed in either direction', () => {
  const pts = [0, 1, 3, 4].map((km) => offset([8, 47], km * 1000, 0)),
    profile = { hs: [500, 700, 600, 900], kms: cumKm(pts) },
    path = trail(pts, 0.08);
  for (const reverse of [false, true]) {
    const start = { ll: pts[reverse ? 2 : 1], acc: 8, t: 0 },
      first = follow(ask, path, null, start, 0, profile, 4.7),
      fix = { ll: offset([8, 47], 2000, 0), acc: 8, t: 500000 },
      w = follow(ask, path, first, fix, fix.t, profile, 2.35),
      p = w!.progress!,
      c = p.climb!;
    eq([p.reverse, c.up, c.down, c.minutes], reverse ? [true, 50, 200, 98] : [false, 300, 50, 162]);
    near(p.fraction, 0.5, 0.001);
    near(p.left, 1.96, 0.001);
    near(c.height, 650, 0.01);
    eq(follow(ask, path, w, null, fix.t, profile, 4.7)?.waiting, true);
  }
});
finish('hiking');
