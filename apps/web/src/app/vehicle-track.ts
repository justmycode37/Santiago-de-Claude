// The rails or the lane a vehicle lies on, from its rear on past its front as far as it needs to brake: where two of them come together, one has to wait for the other.
// The iPhone app's VehicleTrack.swift. Pure: tests/test_look_models.mts
import { clamp, segAt } from '../geo.ts';
type V2 = [number, number];
/** A stretch of one on which another is too near: where that begins and ends, metres along it, and where along the other it begins (`there`). `deep`: they would lie in each other, not only touch.
 *  `turn`: the cosine of the angle between them, 1 the same way. `right`: the other's middle line lies this far to its right, at least and at most. */
export interface Contact {
  from: number;
  to: number;
  there: number;
  deep: boolean;
  turn: number;
  right: V2;
}
/** On each of them; null: the other does not lie in its way. `ahead`: neither does yet, their ways come together ahead of both. */
export interface Meeting {
  a: Contact | null;
  b: Contact | null;
  ahead: boolean;
}
const EIGHT = 8;
export class Track {
  private readonly x: number[] = [];
  private readonly y: number[] = [];
  private readonly along: number[] = [0];
  /** The corners round each eight stretches between two points: what is far away is left out by them. */
  private readonly boxes: [number, number, number, number][] = [];
  readonly body: number;
  readonly reach: number;
  readonly width: number;
  readonly low: V2;
  readonly high: V2;
  private constructor(line: V2[], body: number, width: number) {
    const { x, y, along } = this;
    [x[0], y[0]] = line[0];
    for (const [px, py] of line) {
      const n = x.length - 1,
        l = Math.hypot(px - x[n], py - y[n]);
      if (l > 0.01) along.push(along[n] + l), x.push(px), y.push(py);
    }
    this.reach = along[along.length - 1];
    [this.body, this.width] = [Math.min(body, this.reach), width];
    for (let from = 0; from < x.length - 1; from += EIGHT) {
      const b: [number, number, number, number] = [Infinity, Infinity, -Infinity, -Infinity];
      for (let k = from; k <= Math.min(from + EIGHT, x.length - 1); k++)
        [b[0], b[1], b[2], b[3]] = [
          Math.min(b[0], x[k]),
          Math.min(b[1], y[k]),
          Math.max(b[2], x[k]),
          Math.max(b[3], y[k]),
        ];
      this.boxes.push(b);
    }
    [this.low, this.high] = [
      [Math.min(...this.boxes.map((b) => b[0])), Math.min(...this.boxes.map((b) => b[1]))],
      [Math.max(...this.boxes.map((b) => b[2])), Math.max(...this.boxes.map((b) => b[3]))],
    ];
  }
  /** `line`: from its rear, in metres on a plane. */
  static of(line: V2[], body: number, width: number): Track | null {
    const t = line.length > 1 ? new Track(line, body, width) : null;
    return t && t.x.length > 1 ? t : null;
  }
  private seg(s: number) {
    return clamp(segAt(this.along, s), 1, this.x.length - 1);
  }
  at(s: number): V2 {
    const { x, y, along } = this,
      k = this.seg(s),
      t = clamp((s - along[k - 1]) / (along[k] - along[k - 1]), 0, 1);
    return [x[k - 1] + (x[k] - x[k - 1]) * t, y[k - 1] + (y[k] - y[k - 1]) * t];
  }
  private direction(s: number): V2 {
    const { x, y, along } = this,
      k = this.seg(s),
      l = along[k] - along[k - 1];
    return [(x[k] - x[k - 1]) / l, (y[k] - y[k - 1]) / l];
  }
  /** Which of them may meet at all: pairs of one kind whose corners come close. */
  static close(tracks: { kind: number; track: Track }[]): [number, number][] {
    const out: [number, number][] = [];
    tracks.forEach(({ kind, track: a }, i) => {
      for (let j = i + 1; j < tracks.length; j++) {
        const b = tracks[j].track,
          room = (a.width + b.width) / 2;
        if (
          tracks[j].kind === kind &&
          a.low[0] - room <= b.high[0] &&
          a.low[1] - room <= b.high[1] &&
          b.low[0] - room <= a.high[0] &&
          b.low[1] - room <= a.high[1]
        )
          out.push([i, j]);
      }
    });
    return out;
  }
  private near = 0;
  /** How far a place is from the stretch `a`…`b` of it, and where along it that is. */
  private distance(px: number, py: number, a: number, b: number): V2 {
    const { x, y, along, boxes } = this,
      n = x.length,
      start = this.seg(a);
    let best = Infinity,
      place = a,
      at = this.near;
    const on = (k: number) => {
      const vx = x[k] - x[k - 1],
        vy = y[k] - y[k - 1],
        l = along[k] - along[k - 1],
        qx = px - x[k - 1],
        qy = py - y[k - 1];
      const s = Math.min(l, b - along[k - 1], Math.max(0, a - along[k - 1], (qx * vx + qy * vy) / l)),
        rx = qx - (vx * s) / l,
        ry = qy - (vy * s) / l,
        d = rx * rx + ry * ry;
      if (d < best) [best, place, at] = [d, along[k - 1] + s, k];
    };
    if (at >= start && at < n && (along[at - 1] < b || at === 1)) on(at);
    for (let k = start; k < n && (along[k - 1] < b || k === 1); k++) {
      if (k === start || (k - 1) % EIGHT === 0) {
        const m = Math.floor((k - 1) / EIGHT),
          c = boxes[m],
          ox = Math.max(c[0] - px, px - c[2], 0),
          oy = Math.max(c[1] - py, py - c[3], 0);
        if (ox * ox + oy * oy > best + 1e-6) {
          k = (m + 1) * EIGHT;
          continue;
        }
      }
      on(k);
    }
    this.near = at;
    return [Math.sqrt(best), place];
  }
  /** The first place on the stretch `a`…`b` of this one that is within `r` metres of the stretch `c`…`d` of another, and where that is on the other. */
  private first(a: number, b: number, o: Track, c: number, d: number, r: number): V2 | null {
    if (b <= a || d <= c) return null;
    for (let s = a; ; ) {
      const p = this.at(s),
        n = o.distance(p[0], p[1], c, d);
      if (n[0] < r) return [s, n[1]];
      if (s >= b) return null;
      s = Math.min(b, s + Math.max(2, n[0] - r)); // (nothing is nearer than that)
    }
  }
  /** The first stretch of `a`…`b` on which the stretch `c`…`d` of the other lies in its way, to where it is the last time; else one where they touch. */
  private contact(a: number, b: number, o: Track, c: number, d: number): Contact | null {
    const near = (this.width + o.width) / 2 - 0.1;
    let touch: Contact | null = null,
      found: Contact | null = null;
    for (let at = a, hit: V2 | null; (hit = this.first(at, b, o, c, d, near)); ) {
      let [s, there] = hit,
        least = Infinity,
        low = Infinity,
        high = -Infinity;
      const u0 = this.direction(s),
        v0 = o.direction(there),
        turn = u0[0] * v0[0] + u0[1] * v0[1];
      for (;;) {
        const p = this.at(s),
          n = o.distance(p[0], p[1], c, d);
        if (n[0] >= near) break;
        there = n[1];
        const q = o.at(there),
          u = this.direction(s),
          side = (q[0] - p[0]) * u[1] - (q[1] - p[1]) * u[0];
        [least, low, high] = [Math.min(least, n[0]), Math.min(low, side), Math.max(high, side)];
        if (s >= b) break;
        s = Math.min(b, s + 3);
      }
      const it: Contact = { from: hit[0], to: s, there: hit[1], deep: least < near * 0.55, turn, right: [low, high] };
      if (found) (found.to = it.to), (found.right = [Math.min(found.right[0], low), Math.max(found.right[1], high)]);
      else if (it.deep) found = it;
      else touch ??= it;
      at = s + 1;
    }
    return found ?? touch;
  }
  meeting(o: Track): Meeting | null {
    const a = this.contact(0, this.reach, o, 0, o.body),
      b = o.contact(0, o.reach, this, 0, this.body);
    if (a?.deep || b?.deep) return { a: a?.deep ? a : null, b: b?.deep ? b : null, ahead: false };
    const c = this.contact(this.body, this.reach, o, o.body, o.reach),
      d = c?.deep ? o.contact(o.body, o.reach, this, this.body, this.reach) : null;
    return c && d?.deep ? { a: c, b: d, ahead: true } : a || b ? { a, b, ahead: false } : null;
  }
}
