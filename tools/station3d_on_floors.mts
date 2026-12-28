#!/usr/bin/env node
// Moves the points of a station's walking graph that lie a little beside the floors the 3D view draws (data/stations3d/<key>.solid.js) onto them, so that no way is drawn in the
// ground beside a passage. The ways are OpenStreetMap's lines, the floors the cadastral survey's: they are up to three metres apart. The street (level 0) is left alone: there the
// land is all round. A way that cuts a corner of a passage is led round it. Run it after tools/build_station3d.py and station3d_solid.py.
// Usage: node tools/station3d_on_floors.mts [--dry] zurich …
import fs from 'node:fs';
import path from 'node:path';

type XY = [number, number];
type Ring = XY[];
type Model = {
  graph: { nodes: [number, number, number][]; edges: { a: number; b: number; kind: string; len?: number }[] };
};
type Solid = { slabs: { level: number; rings: Ring[] }[] };
const root = path.join(import.meta.dirname, '..', 'stations3d'),
  far = 3.5,
  inside = 0.5;
const args = process.argv.slice(2),
  dry = args.includes('--dry');

const read = (file: string) => {
  const text = fs.readFileSync(path.join(root, file), 'utf8'),
    at = text.indexOf('] = {') + 4;
  return { text, at, end: text.lastIndexOf('}') + 1 };
};
const inRing = (x: number, y: number, r: Ring) => {
  let c = false;
  for (let i = 0, j = r.length - 1; i < r.length; j = i++) {
    const [xi, yi] = r[i]!,
      [xj, yj] = r[j]!;
    if (yi > y !== yj > y && x < ((xj - xi) * (y - yi)) / (yj - yi) + xi) c = !c;
  }
  return c;
};
const round = (v: number) => Math.round(v * 100) / 100;

for (const key of args.filter((a) => !a.startsWith('--'))) {
  const file = read(`${key}.js`),
    solid = read(`${key}.solid.js`);
  const model = JSON.parse(file.text.slice(file.at, file.end)) as Model,
    floors = (JSON.parse(solid.text.slice(solid.at, solid.end)) as Solid).slabs;
  const isOn = (x: number, y: number, level: number) =>
    floors.some((s) => s.level === level && s.rings.reduce((c, r) => c !== inRing(x, y, r), false));
  /** The nearest place half a metre inside a floor. */
  const onto = (x: number, y: number, level: number) => {
    let best: { d: number; at: XY } | undefined;
    for (const s of floors)
      if (s.level === level)
        for (const r of s.rings)
          for (let k = 1; k < r.length; k++) {
            const [ax, ay] = r[k - 1]!,
              [bx, by] = r[k]!,
              dx = bx - ax,
              dy = by - ay,
              l2 = dx * dx + dy * dy;
            if (!l2) continue;
            const t = Math.max(0, Math.min(1, ((x - ax) * dx + (y - ay) * dy) / l2)),
              px = ax + t * dx,
              py = ay + t * dy,
              d = Math.hypot(x - px, y - py);
            if (d > far || (best && d >= best.d)) continue;
            const l = Math.sqrt(l2),
              side = ([1, -1] as const)
                .map((s): XY => [round(px - (s * dy * inside) / l), round(py + (s * dx * inside) / l)])
                .find(([u, v]) => isOn(u, v, level));
            if (side) best = { d, at: side };
          }
    return best;
  };
  const { nodes, edges } = model.graph;
  let moved = 0,
    most = 0,
    split = 0;
  // (stairs, escalators, ramps and lifts are drawn from these points: they stand where they stand)
  const flights = new Set(
    edges.flatMap((e) => (e.kind === 'elevator' || nodes[e.a]![2] !== nodes[e.b]![2] ? [e.a, e.b] : [])),
  );
  const was = nodes.map(([x, y]): XY => [x, y]),
    shifted = new Set<number>();
  nodes.forEach(([x, y, level], i) => {
    const to = level === 0 || flights.has(i) || isOn(x, y, level) ? undefined : onto(x, y, level);
    if (!to) return;
    nodes[i] = [to.at[0], to.at[1], level];
    shifted.add(i);
    moved++;
    most = Math.max(most, to.d);
  });
  // (as much longer or shorter as the point has moved)
  for (const e of edges) {
    if (e.len === undefined || !(shifted.has(e.a) || shifted.has(e.b))) continue;
    const a = nodes[e.a]!,
      b = nodes[e.b]!,
      p = was[e.a]!,
      q = was[e.b]!;
    e.len = Math.max(0, round(e.len + Math.hypot(a[0] - b[0], a[1] - b[1]) - Math.hypot(p[0] - q[0], p[1] - q[1])));
  }
  // (round a corner of the passage: one more point where the way was furthest off)
  for (let turn = 0, last = edges.length, first = 0; turn < 3 && first < last; turn++) {
    const end = last;
    for (let i = first; i < end; i++) {
      const e = edges[i]!,
        a = nodes[e.a]!,
        b = nodes[e.b]!,
        long = Math.hypot(b[0] - a[0], b[1] - a[1]);
      if (a[2] !== b[2] || a[2] === 0 || long < 2) continue;
      let off: { d: number; at: XY } | undefined;
      for (let t = 0.5 / long; t < 1; t += 0.5 / long) {
        const x = a[0] + t * (b[0] - a[0]),
          y = a[1] + t * (b[1] - a[1]),
          to = isOn(x, y, a[2]) ? undefined : onto(x, y, a[2]);
        if (to && to.d > (off?.d ?? inside)) off = to;
      }
      if (!off) continue;
      const n = nodes.push([off.at[0], off.at[1], a[2]]) - 1,
        one = Math.hypot(off.at[0] - a[0], off.at[1] - a[1]),
        two = Math.hypot(off.at[0] - b[0], off.at[1] - b[1]);
      edges.push({ ...e, a: n, len: round(two) });
      edges[i] = { ...e, b: n, len: round(one) };
      split++;
    }
    [first, last] = [0, edges.length];
  }
  // (one that still cuts a corner is led round it over the floor, on a grid of half a metre)
  const isClear = (a: XY, b: XY, level: number) => {
    const n = Math.max(1, Math.ceil(Math.hypot(b[0] - a[0], b[1] - a[1]) / 0.25));
    let off = 0;
    for (let i = 0; i <= n; i++)
      if (!isOn(a[0] + ((b[0] - a[0]) * i) / n, a[1] + ((b[1] - a[1]) * i) / n, level)) off++;
    return off * 0.25 <= 0.5;
  };
  const around = (a: XY, b: XY, level: number): XY[] | undefined => {
    const cell = 0.5,
      room = 15,
      x0 = Math.min(a[0], b[0]) - room,
      y0 = Math.min(a[1], b[1]) - room,
      w = Math.ceil((Math.abs(a[0] - b[0]) + 2 * room) / cell),
      h = Math.ceil((Math.abs(a[1] - b[1]) + 2 * room) / cell);
    const at = (c: number): XY => [round(x0 + (c % w) * cell), round(y0 + Math.floor(c / w) * cell)],
      near = (p: XY) => Math.round((p[0] - x0) / cell) + w * Math.round((p[1] - y0) / cell);
    const from = near(a),
      to = near(b),
      came = new Map([[from, from]]),
      todo = [from];
    while (todo.length && !came.has(to)) {
      const c = todo.shift()!;
      for (const d of [1, -1, w, -w, w + 1, w - 1, -w + 1, -w - 1]) {
        const n = c + d;
        if (
          n < 0 ||
          n >= w * h ||
          Math.abs((n % w) - (c % w)) > 1 ||
          came.has(n) ||
          (n !== to && !isOn(...at(n), level))
        )
          continue;
        came.set(n, c);
        todo.push(n);
      }
    }
    if (!came.has(to)) return undefined;
    const way = [b];
    for (let c = came.get(to)!; c !== from; c = came.get(c)!) way.unshift(at(c));
    way.unshift(a);
    // (only the points it needs)
    const out = [a];
    for (let i = 0; i < way.length - 1; ) {
      let k = way.length - 1;
      while (k > i + 1 && !isClear(way[i]!, way[k]!, level)) k--;
      out.push(way[(i = k)]!);
    }
    return out;
  };
  let led = 0;
  for (let i = 0, n = edges.length; i < n; i++) {
    const e = edges[i]!,
      a = nodes[e.a]!,
      b = nodes[e.b]!;
    if (a[2] !== b[2] || a[2] === 0 || isClear([a[0], a[1]], [b[0], b[1]], a[2])) continue;
    const way = around([a[0], a[1]], [b[0], b[1]], a[2]),
      long = way?.slice(1).reduce((m, p, k) => m + Math.hypot(p[0] - way[k]![0], p[1] - way[k]![1]), 0) ?? Infinity;
    if (!way || way.length < 3 || long > 2 * Math.hypot(b[0] - a[0], b[1] - a[1]) + 6) continue;
    const ns = [e.a, ...way.slice(1, -1).map((p) => nodes.push([p[0], p[1], a[2]]) - 1), e.b];
    ns.slice(1).forEach((to, k) => {
      const part = {
        ...e,
        a: ns[k]!,
        b: to,
        len: round(Math.hypot(way[k + 1]![0] - way[k]![0], way[k + 1]![1] - way[k]![1])),
      };
      if (k) edges.push(part);
      else edges[i] = part;
    });
    led++;
  }
  console.log(
    `${key}: ${moved} of ${nodes.length} points moved, the furthest ${most.toFixed(1)} m; ${split} ways round a corner, ${led} led round one`,
  );
  if (dry || !(moved + split + led)) continue;
  // (only the graph: all else stays byte for byte)
  let text = file.text;
  const put = (name: string, list: unknown[]) => {
    const a = text.indexOf(`"${name}":`, text.indexOf('"graph":')) + name.length + 3,
      b = text.indexOf(name === 'nodes' ? ']]' : '}]', a) + 2;
    if (!Array.isArray(JSON.parse(text.slice(a, b)))) throw new Error(`${key}: ${name} is not where it was expected`);
    text = text.slice(0, a) + JSON.stringify(list) + text.slice(b);
  };
  put('nodes', nodes);
  put('edges', edges);
  fs.writeFileSync(path.join(root, `${key}.js`), text);
}
