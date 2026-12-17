// Tests for how deep tunnels are drawn on the tilted map (src/tunnel-depth.ts). Offline; exit code 1 on any failure.
//
//   node tools/test_tunnel_depth.mts
import { bridgeProfile, COVER, DEPTH, GRADE, RAMP, tunnelLine, tunnelProfile, tunnelSpot } from '../src/tunnel-depth.ts';
import { distM as metres } from '../src/geo.ts';

let passed = 0, failed = 0;
const check = (ok: boolean, what: string) => { if (ok) passed++; else failed++; console.log(`  ${ok ? 'ok  ' : 'FAIL'}  ${what}`); };
const near = (a: number | null, b: number, tol = 0.01) => a != null && Math.abs(a - b) < tol;
/** A tunnel `len` m long, the ground every 50 m by `g(s)`. */
const profile = (len: number, g: (s: number) => number | null, mouthA = true, mouthB = true) => {
  const along: number[] = [], ground: (number | null)[] = [];
  for (let s = 0; s <= len; s += 50) { along.push(s); ground.push(g(s)); }
  return { along, ground, height: tunnelProfile(along, ground, mouthA, mouthB) };
};

console.log('a city tunnel, both mouths at street level');
{
  const { height } = profile(2000, () => 500);
  check(near(height(0, 500), 500), 'at a mouth: at the ground');
  check(near(height(RAMP / 2, 500), 500 - DEPTH / 2), 'leaving a mouth: half way down at half the ramp');
  check(near(height(1000, 500), 500 - DEPTH), 'in the middle: DEPTH under the street');
  check(near(height(30, 500), 500 - DEPTH * 30 / RAMP), 'a short way in: only a little down');
}
console.log('through a mountain');
{
  // mouths at 1200 and 1220 m, a ridge of 2900 m between
  const g = (s: number) => 1200 + 20 * s / 14000 + 1700 * Math.sin(Math.PI * s / 14000);
  const { height, along, ground } = profile(14000, g);
  const mid = height(7000, g(7000))!;
  check(mid > 1150 && mid < 1225, `in the middle: near its mouths' height (${Math.round(mid)} m), not under the ridge`);
  check(along.every((s, i) => height(s, ground[i])! <= ground[i]! + 1e-6), 'never over the ground');
  // the far end beyond the tiles the map has: no mouth known there, the ground over it high on the mountain
  const cut = tunnelProfile(along.slice(0, 141), ground.slice(0, 141), true, false);
  const end = cut(7000, g(7000))!;
  check(end < 1200 + GRADE * 7000 + 1, `an end that is no mouth, deep in the mountain: no higher than its envelope allows (${Math.round(end)} m)`);
  check(end < g(7000) - 1000, 'not up at the ground over it');
}
console.log('under a valley and with no mouth');
{
  const { height } = profile(2000, (s) => (s > 800 && s < 1200 ? 470 : 500));
  check(height(1000, 470)! <= 470 - COVER, 'under a valley: at least COVER under its floor');
  const open = profile(1500, (s) => 520 - s / 100, false, false);
  const z = open.height(750, 512.5)!;
  check(z < 512.5 - DEPTH + 1e-6 && z > 505 - DEPTH - 1, `no mouths (an underground line between two stations): DEPTH under its envelope (${z.toFixed(1)} m)`);
  check(tunnelProfile([0, 100], [null, 0], true, true)(50, null) === null, 'nothing known: no height');
}
console.log('a mouth, and a long tunnel');
{
  const h = tunnelProfile([0, 100, 1000], [500, 480, 500], true, true);
  check(near(h(0, 500), 500), 'a mouth with lower ground just inside: at the ground there, not under it');
  // 57 km, a point every 40 m: the envelope worked out once (a lookup is quick)
  const along: number[] = [], ground: number[] = [];
  for (let s = 0; s <= 57000; s += 40) { along.push(s); ground.push(600 + 2000 * Math.sin(Math.PI * s / 57000)); }
  const t0 = performance.now(), hh = tunnelProfile(along, ground, true, true);
  let worst = 0;
  for (let i = 0; i < along.length; i++) worst = Math.max(worst, hh(along[i], ground[i])!);
  check(performance.now() - t0 < 200, `57 km at a point every 40 m in ${Math.round(performance.now() - t0)} ms`);
  check(worst <= 600 + 1e-6, "a base tunnel stays at its mouths' height");
}
console.log('a point of a way in its tunnel');
{
  const pts: LngLat[] = [[7, 46], [7.001, 46], [7.002, 46], [7.003, 46], [7.004, 46]];
  const cum = [0, 0.077, 0.154, 0.231, 0.308];
  const s = tunnelSpot(pts, cum, Uint8Array.from([0, 1, 1, 1, 0]), 0.154);
  check(!!s && s.from === 0 && s.to === 4 && s.mouthA && s.mouthB, 'its mouths are the points either side of the tunnel');
  check(tunnelSpot(pts, cum, Uint8Array.from([0, 1, 1, 1, 0]), 0.0) === null, 'out of the tunnel: none');
  const open = tunnelSpot(pts, cum, Uint8Array.from([1, 1, 1, 0, 0]), 0.1);
  check(!!open && open.from === 0 && !open.mouthA && open.mouthB && open.to === 3, 'a tunnel from the way\'s start: no mouth behind');
}
console.log('a bridge');
{
  const plain = bridgeProfile(200, 500, 520, true, true)!;
  check(near(plain(0), 500) && near(plain(100), 510) && near(plain(200), 520), 'both ends on solid ground: from one to the other');
  // Landwasser: the terrain by the tunnel reads the cliff over it
  const byTunnel = bridgeProfile(140, 1054.1, 1059.8, true, false)!;
  check(near(byTunnel(0), 1054.1) && near(byTunnel(140), 1054.1), 'one end at a tunnel: flat from the solid end');
  const between = bridgeProfile(140, 1060, 1050, false, false)!;
  check(near(between(0), 1050) && near(between(140), 1050), 'tunnels at both ends: flat at the lower end');
  check(bridgeProfile(140, null, 0, true, true) === null, 'nothing known: none');
}
console.log('a tunnel from a bridge');
{
  const bridge = bridgeProfile(200, 500, 560, true, false)!;
  const deck = bridge(200);
  for (const [what, gz] of [['the ground at its mouth lower (a valley)', 460], ['higher (a cliff)', 560]] as const) {
    const { along, ground } = profile(2000, () => gz);
    const h = tunnelProfile(along, ground, true, true, deck, null);
    check(near(h(0, gz), deck), `${what}: at its mouth at the deck's height`);
    let worst = 0;
    for (let s = 1; s <= 20; s++) worst = Math.max(worst, Math.abs(h(s, gz)! - h(s - 1, gz)!));
    check(worst < 0.5, `${what}: leaving it, no jump (${worst.toFixed(2)} m a metre at most)`);
    const zb = gz, grade = deck + (zb - deck) * 0.5;
    const mid = h(1000, gz)!;
    check(near(mid, Math.min(grade, gz) - DEPTH) && mid <= gz - COVER, `${what}: past RAMP, DEPTH under its grade and COVER under the ground (${mid.toFixed(1)} m)`);
  }
  const { along, ground } = profile(2000, () => 500);
  const plain = tunnelProfile(along, ground, true, true), same = tunnelProfile(along, ground, true, true, null, undefined);
  check(along.every((s) => plain(s, 500) === same(s, 500)), 'no mouth height given: as before');
}
console.log('a point of a way on a bridge, then in a tunnel');
{
  const pts: LngLat[] = [[7, 46], [7.001, 46], [7.002, 46], [7.003, 46], [7.004, 46], [7.005, 46]];
  const cum = [0, 0.077, 0.154, 0.231, 0.308, 0.385];
  const level = Uint8Array.from([0, 2, 2, 1, 1, 0]);
  const b = tunnelSpot(pts, cum, level, 0.077);
  check(!!b && b.bridge && b.from === 0 && b.to === 3 && b.level[b.to] === 1 && b.mouthA && b.mouthB, 'on the bridge: its ends are the points either side, a tunnel ahead');
  const t = tunnelSpot(pts, cum, level, 0.308);
  check(!!t && !t.bridge && t.from === 2 && t.to === 5 && t.level[t.from] === 2, 'in the tunnel: a bridge behind');
  const past = tunnelSpot(pts, cum, level, 0.35);
  check(!!past && !past.bridge && past.to === 5, 'between the tunnel\'s last point and the ground: still the tunnel (to its mouth)');
  check(tunnelSpot(pts, cum, Uint8Array.from([0, 2, 2, 0, 0, 0]), 0.2)?.bridge === true, '…and the bridge\'s, to the ground beyond it');
  check(tunnelSpot(pts, cum, level, 0.04)?.bridge === true, 'between the ground and the bridge\'s first point: the bridge (from the ground)');
}
console.log('from a viaduct into a mountain, and out onto one');
{
  // the deck at 1054 m, the gorge under its last point at 980 m, the mountain over the tunnel at 1150 m
  const along = [0, 100, 200, 300, 400, 500, 600], ground = [980, 1150, 1150, 1150, 1150, 1150, 1150];
  const h = tunnelProfile(along, ground, true, false, 1054);
  check([50, 150, 300].every((s) => h(s, 1150)! > 1054 - DEPTH - GRADE * s - 1e-6), 'not pulled down to the gorge under the bridge');
  const out = tunnelProfile([...along].reverse().map((s) => 600 - s), [...ground].reverse(), false, true, null, 1054);
  check(near(out(600, 980), 1054) && out(550, 1150)! > 1054 - DEPTH - 1, 'out onto it: at the deck at its mouth, not dived to the gorge');
  // a run of a tunnel, then a bridge: between their points, still the tunnel's (to its mouth at the bridge's first point)
  const pts: LngLat[] = [[7, 46], [7.001, 46], [7.002, 46], [7.003, 46], [7.004, 46], [7.005, 46]];
  const cum = [0, 0.005, 0.01, 0.015, 0.02, 0.025], level = Uint8Array.from([0, 1, 1, 2, 2, 0]);
  const t = tunnelSpot(pts, cum, level, 0.012), b = tunnelSpot(pts, cum, level, 0.015);
  check(!!t && !t.bridge && t.to === 3 && !!b && b.bridge && b.from === 2, 'tunnel to bridge: the tunnel up to the bridge\'s first point, the bridge from there');
  check(tunnelSpot(pts, [0, 0.005, 0.01, 0.015, 0.015, 0.025], level, 0.015, 3)?.bridge === true, 'a point given by its index: that point\'s run (two points at one place)');
}
console.log('a short tunnel between two decks over the ground');
{
  // 200 m, decks at 500 and 490 m at its mouths, the ground over it 460 m
  const h = tunnelProfile([0, 100, 200], [460, 460, 460], true, true, 500, 490);
  let worst = 0, prev = h(0, 460)!;
  for (let s = 0.5; s <= 200; s += 0.5) { const z = h(s, 460)!; worst = Math.max(worst, Math.abs(z - prev)); prev = z; }
  check(near(h(0, 460), 500) && near(h(200, 460), 490), 'at each mouth at its deck');
  check(worst < 0.5, `no step along it (${worst.toFixed(2)} m in half a metre at most)`);
}
console.log('a tunnel\'s line in 3D');
{
  const coords: LngLat[] = [[7, 46], [7.02, 46]];
  const L = metres(coords[0], coords[1]);
  const { pts, z } = tunnelLine(coords, false, false, () => 500, 50);
  check(pts.length === Math.floor(L / 50) + 2, `a point every 50 m (${pts.length} over ${Math.round(L)} m)`);
  check(near(z[0], 500) && near(z[z.length - 1], 500), 'up at both mouths');
  check(z.every((v) => v != null && v <= 500 && v >= 500 - DEPTH - 1e-6), 'never over the ground, never under its depth');
  const hill = tunnelLine(coords, false, false, (p) => 500 + 800 * Math.sin(Math.PI * (p[0] - 7) / 0.02), 50).z;
  check(hill.every((v) => v != null && v <= 500 + 1e-6), 'through a hill: not following the hill');
}

console.log(`\n${passed} passed, ${failed} failed`);
if (failed) process.exit(1);
