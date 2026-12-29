// How calmly the map goes with a vehicle, from the file the scene "vehicle-trace" writes (apps/ios/Santiago/Live/VehicleTrace.swift):
//   node apps/ios/scripts/vehicle-trace.mjs file.csv
// For each part of the scene, in points: how far the train is drawn from where it was a frame before (while it is followed it should stay), how much
// that changes from one frame to the next (a jolt), how far it wanders altogether, and the same of the ground.
import fs from 'node:fs';
const rows = fs
  .readFileSync(process.argv[2], 'utf8')
  .trim()
  .split('\n')
  .slice(1)
  .map((l) => {
    const [t, phase, vx, vy, gx, gy, sheet] = l.split(',');
    return { t: +t, phase, v: vx === '' ? null : [+vx, +vy], g: gx === '' ? null : [+gx, +gy], sheet: +sheet };
  });
const at = (list, p) =>
  list.length ? [...list].sort((a, b) => a - b)[Math.min(list.length - 1, Math.floor(list.length * p))] : NaN;
const f = (x) => (Number.isFinite(x) ? x.toFixed(1) : '–').padStart(7);
function look(part, key) {
  const steps = [],
    jolts = [];
  let was = null;
  for (let i = 1; i < part.length; i++) {
    const a = part[i - 1][key],
      b = part[i][key];
    if (!a || !b) {
      was = null;
      continue;
    }
    const s = [b[0] - a[0], b[1] - a[1]];
    steps.push(Math.hypot(...s));
    if (was) jolts.push(Math.hypot(s[0] - was[0], s[1] - was[1]));
    was = s;
  }
  const all = part.map((r) => r[key]).filter(Boolean),
    span = (k) => Math.max(...all.map((p) => p[k])) - Math.min(...all.map((p) => p[k]));
  return [
    at(steps, 0.5),
    at(steps, 0.95),
    Math.max(...steps),
    at(jolts, 0.5),
    at(jolts, 0.95),
    Math.max(...jolts),
    all.length ? Math.hypot(span(0), span(1)) : NaN,
  ]
    .map(f)
    .join('');
}
console.log('phase        frames  sheet | step 50%    95%    max | jolt 50%   95%    max | wander');
for (const phase of new Set(rows.map((r) => r.phase))) {
  const part = rows.filter((r) => r.phase === phase);
  for (const [name, key] of [
    ['train', 'v'],
    ['ground', 'g'],
  ]) {
    console.log(
      `${phase.padEnd(12)}${String(part.length).padStart(6)} ${String(Math.round(part.at(-1).sheet)).padStart(5)} ${name.padEnd(6)}${look(part, key)}`,
    );
  }
}
