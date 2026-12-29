// A grid over a station that says of each place how far inside an outline it lies, metres (below 0: outside), after the iPhone's LevelField.swift. What the map leaves out while a
// level of a station is looked at is where it is above 0, and as a picture (`bytes`) it is what the shaders ask: read between its points it has edges far finer than its cells.
export type P = readonly [x: number, y: number] | readonly number[];
export type Ring = readonly P[];
export type Way = { line: Ring; half: number };
export interface Grid {
  /** The middle of the first cell; metres from one to the next. */
  low: [x: number, y: number];
  cell: number;
  width: number;
  height: number;
}
/** The way inwards at both of its ends; the inside is on its left. */
export type Edge = { a: P; b: P; na: P; nb: P };

/** Metres on either side of the edge the picture tells apart, and what a cell at the edge has. */
export const REACH = 6,
  EDGE = 128;

export const gridOver = (low: P, high: P, cell: number): Grid => ({
  low: [low[0], low[1]],
  cell,
  width: Math.max(2, Math.ceil((high[0] - low[0]) / cell) + 1),
  height: Math.max(2, Math.ceil((high[1] - low[1]) / cell) + 1),
});
const place = (g: Grid, i: number, j: number): [number, number] => [g.low[0] + i * g.cell, g.low[1] + j * g.cell];
export const areaOf = (r: Ring) =>
  r.reduce((s, a, k) => s + a[0] * r[(k + 1) % r.length][1] - r[(k + 1) % r.length][0] * a[1], 0) / 2;

export class Field {
  readonly g: Grid;
  /** One a cell, 128 at the edge: `REACH` metres to either side. */
  readonly bytes: Uint8Array;
  constructor(g: Grid, bytes: Uint8Array) {
    this.g = g;
    this.bytes = bytes;
  }
  static of(g: Grid, metres: Float32Array): Field {
    const { width: w, height: h } = g,
      b = new Uint8Array(w * h);
    for (let k = 0; k < b.length; k++) b[k] = Math.max(0, Math.min(255, Math.round((metres[k] / REACH) * 127 + 128)));
    // (whatever is asked for, it ends within the grid: its edge is always closed)
    b.fill(0, 0, w).fill(0, w * (h - 1));
    for (let j = 0; j < h; j++) b[j * w] = b[(j + 1) * w - 1] = 0;
    return new Field(g, b);
  }
  /** Its outer corners. */
  get corner(): [number, number] {
    return [this.g.low[0] - this.g.cell / 2, this.g.low[1] - this.g.cell / 2];
  }
  get size(): [number, number] {
    return [this.g.width * this.g.cell, this.g.height * this.g.cell];
  }
  metres(k: number): number {
    return ((this.bytes[k] - 128) / 127) * REACH;
  }
  /** Between the cells as the graphics chip reads it. */
  at(px: number, py: number): number {
    const { low, cell, width, height } = this.g,
      x = Math.min(Math.max((px - low[0]) / cell, 0), width - 1),
      y = Math.min(Math.max((py - low[1]) / cell, 0), height - 1);
    const i = Math.min(width - 2, Math.floor(x)),
      j = Math.min(height - 2, Math.floor(y)),
      f = x - i,
      k = j * width + i;
    return (
      (this.metres(k) * (1 - f) + this.metres(k + 1) * f) * (1 - y + j) +
      (this.metres(k + width) * (1 - f) + this.metres(k + width + 1) * f) * (y - j)
    );
  }
  /** False also beside the grid. */
  holds(px: number, py: number): boolean {
    const [x, y] = this.corner,
      [w, h] = this.size;
    return px >= x && py >= y && px < x + w && py < y + h && this.at(px, py) > 0;
  }
  /** The edge as pieces of some metre. */
  edge(): Edge[] {
    const { width, height, cell } = this.g,
      out: Edge[] = [];
    const inwards = ([x, y]: P): P => {
      const v = [this.at(x + cell, y) - this.at(x - cell, y), this.at(x, y + cell) - this.at(x, y - cell)],
        l = Math.hypot(v[0], v[1]);
      return l > 1e-6 ? [v[0] / l, v[1] / l] : [1, 0];
    };
    for (let j = 0; j < height - 1; j++)
      for (let i = 0; i < width - 1; i++) {
        const k = j * width + i,
          ks = [k, k + 1, k + width + 1, k + width],
          isIn = ks.map((n) => this.bytes[n] > EDGE);
        if (isIn[0] === isIn[1] && isIn[1] === isIn[2] && isIn[2] === isIn[3]) continue;
        const v = ks.map((n) => this.metres(n)),
          c = [place(this.g, i, j), place(this.g, i + 1, j), place(this.g, i + 1, j + 1), place(this.g, i, j + 1)],
          leaves: P[] = [],
          enters: P[] = [];
        // (against the clock: where it leaves the inside, and where it comes back into it)
        for (let s = 0; s < 4; s++) {
          const e = (s + 1) % 4;
          if (isIn[s] === isIn[e]) continue;
          const t = v[s] / (v[s] - v[e]);
          (isIn[s] ? leaves : enters).push([c[s][0] + (c[e][0] - c[s][0]) * t, c[s][1] + (c[e][1] - c[s][1]) * t]);
        }
        if (enters.length === 2 && isIn[0]) enters.reverse();
        leaves.forEach((a, n) => {
          const b = enters[n];
          if (b && Math.hypot(a[0] - b[0], a[1] - b[1]) > 1e-6) out.push({ a, b, na: inwards(a), nb: inwards(b) });
        });
      }
    return out;
  }
  /** The same as whole lines, each closed, a point every metre or so, with the way inwards at each: evened over its neighbours, so that a wall along it is one, not many. */
  rings(): { points: P[]; inwards: P[] }[] {
    const all = this.edge(),
      next = new Map<string, number>(),
      used = new Uint8Array(all.length),
      out: { points: P[]; inwards: P[] }[] = [];
    // (two pieces meet to a hair's breadth)
    const key = (p: P, dx = 0, dy = 0) => `${Math.round(p[0] * 1000) + dx},${Math.round(p[1] * 1000) + dy}`;
    all.forEach((e, n) => next.set(key(e.a), n));
    all.forEach((_, first) => {
      const points: P[] = [],
        ways: P[] = [];
      for (let n: number | undefined = first; n !== undefined && !used[n]; ) {
        used[n] = 1;
        const e: Edge = all[n],
          last = points.at(-1);
        if (!last || Math.hypot(last[0] - e.a[0], last[1] - e.a[1]) > this.g.cell * 0.7)
          points.push(e.a), ways.push(e.na);
        n = [
          [0, 0],
          [1, 0],
          [-1, 0],
          [0, 1],
          [0, -1],
        ]
          .map(([x, y]) => next.get(key(e.b, x, y)))
          .find((m) => m !== undefined);
      }
      const c = points.length;
      if (c <= 5) return;
      const inwards = ways.map((own, i): P => {
        let x = 0,
          y = 0;
        for (let d = -2; d <= 2; d++) (x += ways[(i + d + c) % c][0]), (y += ways[(i + d + c) % c][1]);
        const l = Math.hypot(x, y);
        return l > 1e-6 ? [x / l, y / l] : own;
      });
      out.push({ points, inwards });
    });
    return out;
  }
}

// How they are made

/** The cells in a shape, a piece of a row at a time. */
function rows(g: Grid, rings: readonly Ring[], each: (from: number, to: number) => void) {
  const { low, cell, width, height } = g,
    // (each edge once, in the rows it crosses)
    cuts = new Map<number, number[]>();
  for (const r of rings)
    if (r.length > 2)
      r.forEach((a, k) => {
        const b = r[(k + 1) % r.length],
          [lo, hi] = a[1] < b[1] ? [a, b] : [b, a];
        const j1 = Math.min(height - 1, Math.ceil((hi[1] - low[1]) / cell) - 1);
        for (let j = Math.max(0, Math.ceil((lo[1] - low[1]) / cell)); j <= j1; j++) {
          const x = lo[0] + ((low[1] + j * cell - lo[1]) / (hi[1] - lo[1])) * (hi[0] - lo[0]);
          (cuts.get(j) ?? cuts.set(j, []).get(j)!).push(x);
        }
      });
  for (const [j, x] of cuts) {
    x.sort((a, b) => a - b);
    for (let k = 0; k + 1 < x.length; k += 2) {
      const i0 = Math.max(0, Math.ceil((x[k] - low[0]) / cell)),
        i1 = Math.min(width - 1, Math.floor((x[k + 1] - low[0]) / cell));
      if (i0 <= i1) each(j * width + i0, j * width + i1);
    }
  }
}

/** Metres to the nearest cell that is one of these: exact, a row at a time and then a column at a time (Felzenszwalb and Huttenlocher). */
function away(g: Grid, isOne: (k: number) => boolean): Float32Array {
  const { width, height, cell } = g,
    none = 1e12,
    n = Math.max(width, height),
    d = new Float64Array(width * height).map((_, k) => (isOne(k) ? 0 : none));
  const line = new Float64Array(n),
    out = new Float64Array(n),
    foot = new Int32Array(n),
    edge = new Float64Array(n + 1);
  const pass = (count: number) => {
    let k = 0;
    [foot[0], edge[0], edge[1]] = [0, -Infinity, Infinity];
    for (let q = 1; q < count; q++) {
      const meet = (v: number) => (line[q] + q * q - (line[v] + v * v)) / (2 * (q - v));
      let s = meet(foot[k]);
      while (s <= edge[k] && k > 0) s = meet(foot[--k]);
      if (s > edge[k]) k++;
      foot[k] = q;
      edge[k] = s;
      edge[k + 1] = Infinity;
    }
    k = 0;
    for (let q = 0; q < count; q++) {
      while (edge[k + 1] < q) k++;
      out[q] = (q - foot[k]) ** 2 + line[foot[k]];
    }
  };
  for (let j = 0; j < height; j++) {
    for (let i = 0; i < width; i++) line[i] = d[j * width + i];
    pass(width);
    for (let i = 0; i < width; i++) d[j * width + i] = Math.min(none, out[i]);
  }
  for (let i = 0; i < width; i++) {
    for (let j = 0; j < height; j++) line[j] = d[j * width + i];
    pass(height);
    for (let j = 0; j < height; j++) d[j * width + i] = Math.min(none, out[j]);
  }
  return Float32Array.from(d, (v) => Math.sqrt(v) * cell);
}

/** @param soft metres over which two shapes grow together: one goes over into the other in a bow, without a corner and without a crack between them */
function measured(
  g: Grid,
  shapes: readonly (readonly Ring[])[],
  ways: readonly Way[],
  grown: number,
  soft = 0,
): Float32Array {
  const { low, cell, width, height } = g,
    room = REACH + Math.max(0, grown) + cell + soft,
    metres = new Float32Array(width * height).fill(-REACH - soft);
  const join = (n: number, v: number) => {
    const a = metres[n],
      h = soft > 0 ? Math.max(0, soft - Math.abs(a - v)) : 0;
    metres[n] = Math.max(a, v) + (soft > 0 ? (h * h) / (4 * soft) : 0);
  };
  /** The places within `room` of a line, and how far they are from it, squared. */
  const near = (a: P, b: P, each: (n: number, d2: number) => void) => {
    const i0 = Math.max(0, Math.ceil((Math.min(a[0], b[0]) - room - low[0]) / cell)),
      i1 = Math.min(width - 1, Math.trunc((Math.max(a[0], b[0]) + room - low[0]) / cell)),
      j0 = Math.max(0, Math.ceil((Math.min(a[1], b[1]) - room - low[1]) / cell)),
      j1 = Math.min(height - 1, Math.trunc((Math.max(a[1], b[1]) + room - low[1]) / cell));
    const dx = b[0] - a[0],
      dy = b[1] - a[1],
      l = dx * dx + dy * dy,
      // (a long slanting line has a box far larger than what is near it: of each row only what lies between two lines beside it)
      half = Math.abs(dy) > 0 ? (room * Math.sqrt(l)) / Math.abs(dy) / cell : Infinity,
      isCut = half < i1 - i0;
    for (let j = j0; j <= j1; j++) {
      const y = low[1] + j * cell - a[1];
      let from = i0,
        to = i1;
      if (isCut) {
        const x = (a[0] + (y * dx) / dy - low[0]) / cell;
        [from, to] = [Math.max(i0, Math.floor(x - half)), Math.min(i1, Math.ceil(x + half))];
      }
      for (let i = from; i <= to; i++) {
        const x = low[0] + i * cell - a[0],
          t = l > 0 ? Math.min(1, Math.max(0, (x * dx + y * dy) / l)) : 0,
          d2 = (x - dx * t) ** 2 + (y - dy * t) ** 2;
        if (d2 < room * room) each(j * width + i, d2);
      }
    }
  };
  const far = new Float32Array(metres.length).fill(Infinity),
    isIn = new Uint8Array(metres.length);
  for (const s of shapes) {
    const inside: [number, number][] = [],
      touched: number[] = [];
    rows(g, s, (a, b) => (inside.push([a, b]), isIn.fill(1, a, b + 1)));
    for (const r of s)
      r.forEach((a, k) =>
        near(a, r[(k + 1) % r.length], (n, d2) => {
          if (far[n] === Infinity) touched.push(n);
          if (d2 < far[n]) far[n] = d2;
        }),
      );
    for (const [a, b] of inside)
      for (let n = a; n <= b; n++) join(n, (far[n] === Infinity ? REACH * 2 : Math.sqrt(far[n])) + grown);
    for (const n of touched) {
      if (!isIn[n]) join(n, grown - Math.sqrt(far[n]));
      far[n] = Infinity;
    }
    for (const [a, b] of inside) isIn.fill(0, a, b + 1);
  }
  for (const w of ways)
    for (let k = 1; k < w.line.length; k++)
      near(w.line[k - 1], w.line[k], (n, d2) => {
        const v = w.half + grown - Math.sqrt(d2);
        if (v > metres[n]) metres[n] = v;
      });
  return metres;
}

/** The cells of each thing that hangs together, and whether it reaches the grid's edge. */
function pieces({ width, height }: Grid, isIn: (k: number) => boolean): { cells: number[]; isOpen: boolean }[] {
  const seen = new Uint8Array(width * height),
    out: { cells: number[]; isOpen: boolean }[] = [];
  for (let first = 0; first < seen.length; first++) {
    if (seen[first] || !isIn(first)) continue;
    const cells = [first];
    let isOpen = false;
    seen[first] = 1;
    for (let n = 0; n < cells.length; n++) {
      const k = cells[n],
        i = k % width,
        j = (k - i) / width;
      if (!i || !j || i === width - 1 || j === height - 1) isOpen = true;
      for (const m of [
        i > 0 ? k - 1 : -1,
        i < width - 1 ? k + 1 : -1,
        j > 0 ? k - width : -1,
        j < height - 1 ? k + width : -1,
      ])
        if (m >= 0 && !seen[m] && isIn(m)) (seen[m] = 1), cells.push(m);
    }
    out.push({ cells, isOpen });
  }
  return out;
}

/** The line one would stretch round some places, against the clock. */
export function hull(some: readonly P[]): P[] {
  const p = [...some].sort((a, b) => a[0] - b[0] || a[1] - b[1]);
  if (p.length <= 2) return p;
  const half = (points: P[]) => {
    const h: P[] = [];
    for (const q of points) {
      while (h.length > 1) {
        const [o, a] = [h[h.length - 2], h[h.length - 1]];
        if ((a[0] - o[0]) * (q[1] - a[1]) - (a[1] - o[1]) * (q[0] - a[0]) > 1e-9) break;
        h.pop();
      }
      h.push(q);
    }
    return h.slice(0, -1);
  };
  return [...half(p), ...half([...p].reverse())];
}

/** The place round a floor under the ground: what lies within `close` metres of each other gets one outline with straight edges and without a bay, `margin` metres round it. One looks at a floor as at a
 *  model that somebody has cut out, not into a pond, and corridors side by side are one place, not trenches.
 *  @param least a thing smaller than this, square metres, gets none beside others (a lift's shaft) */
export function outline(
  g: Grid,
  shapes: readonly Ring[],
  ways: readonly Way[],
  close: number,
  margin: number,
  least = 0,
): Field {
  const { low, cell, width, height } = g,
    isIn = new Uint8Array(width * height),
    fill = (r: Ring) => rows(g, [r], (a, b) => isIn.fill(1, a, b + 1));
  shapes.forEach(fill);
  for (const w of ways)
    for (let k = 1; k < w.line.length; k++) {
      const [a, b] = [w.line[k - 1], w.line[k]],
        from = [0, 1].map((n) => (Math.min(a[n], b[n]) - w.half - low[n]) / cell),
        to = [0, 1].map((n) => (Math.max(a[n], b[n]) + w.half - low[n]) / cell),
        dx = b[0] - a[0],
        dy = b[1] - a[1],
        l = dx * dx + dy * dy;
      for (let j = Math.max(0, Math.trunc(from[1])); j <= Math.min(height - 1, Math.trunc(to[1]) + 1); j++)
        for (let i = Math.max(0, Math.trunc(from[0])); i <= Math.min(width - 1, Math.trunc(to[0]) + 1); i++) {
          const x = low[0] + i * cell - a[0],
            y = low[1] + j * cell - a[1],
            t = l > 0 ? Math.min(1, Math.max(0, (x * dx + y * dy) / l)) : 0;
          if (Math.hypot(x - dx * t, y - dy * t) < w.half) isIn[j * width + i] = 1;
        }
    }
  const reach = away(g, (k) => !!isIn[k]),
    grown = away(g, (k) => reach[k] > close);
  isIn.set(grown.map((v) => (v > 0 ? 1 : 0)));
  // (two outlines that touch become one, until none do)
  let hulls: P[][] = [];
  for (let n = 0; n < 6; n++) {
    const now = pieces(g, (k) => !!isIn[k])
      .map(({ cells }) =>
        hull(
          cells
            .filter((k) => {
              const i = k % width,
                j = (k - i) / width;
              return (
                !i ||
                !j ||
                i === width - 1 ||
                j === height - 1 ||
                !(isIn[k - 1] && isIn[k + 1] && isIn[k - width] && isIn[k + width])
              );
            })
            .map((k) => place(g, k % width, Math.floor(k / width))),
        ),
      )
      .filter((h) => h.length > 2);
    const isSame = now.length === hulls.length;
    hulls = now;
    if (isSame) break;
    hulls.forEach(fill);
  }
  const big = hulls.filter((h) => Math.abs(areaOf(h)) >= least);
  return Field.of(
    g,
    measured(
      g,
      (big.length ? big : hulls).map((h) => [h]),
      [],
      margin,
      14,
    ),
  );
}
/** The place round floors on the street and over it: as they are, and with what they shut in.
 *  @param shut square metres a yard between them may have to go with them; the land goes on in a larger one */
export function whole(g: Grid, shapes: readonly Ring[], ways: readonly Way[], grown: number, shut: number): Field {
  const m = measured(
    g,
    shapes.map((r) => [r]),
    ways,
    grown,
  );
  for (const p of pieces(g, (k) => m[k] <= 0))
    if (!p.isOpen && p.cells.length * g.cell * g.cell <= shut) for (const k of p.cells) m[k] = 0.1 - m[k];
  return Field.of(g, m);
}
/** Floors and tracks with the stairs to them. What is left of the ground between a stair and the floor beside it, less than two metres wide, goes: it would stand there as a row of teeth. */
export function rooms(
  g: Grid,
  shapes: readonly (readonly Ring[])[],
  ways: readonly Way[],
  stairs: readonly Way[],
  grown: number,
): Field {
  const m = measured(g, shapes, [...ways, ...stairs], grown);
  if (stairs.length) {
    const far = away(g, (k) => m[k] < -0.9),
      near = measured(g, [], stairs, 1.6);
    for (let k = 0; k < m.length; k++) if (m[k] <= 0 && near[k] > 0 && far[k] > 2.3) m[k] = 0.3;
  }
  return Field.of(g, m);
}
/** How far each place is from these things, and from the edge of the rooms they stand in. */
export function beside(
  g: Grid,
  shapes: readonly (readonly Ring[])[],
  ways: readonly Way[],
  inRooms: Field | null,
): Field {
  const m = measured(g, shapes, ways, 0);
  for (let k = 0; k < m.length; k++) m[k] = Math.min(-m[k], inRooms ? inRooms.metres(k) : Infinity);
  return Field.of(g, m);
}
