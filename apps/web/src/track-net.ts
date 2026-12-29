// Surveyed railway network: snaps rail/tram/metro/rack/funicular paths onto rails.bin through switches,
// routes trains to their true platform track (platform-tracks.bin + berth disambiguation), and extends ends onto real tracks.
// Port of apps/ios/Santiago/Live/Model/TrackNet.swift, TrackMatch.swift, and TrackWays.swift.
import { clamp, cumKm, distM, kxAt, M_PER_DEG, offset, pointAtKm, segAt, type LngLat } from './geo.ts';
import { Mode } from './kante-api.ts';
import { PlatformTracks, RAIL_KIND, RailTracks, type RailPlace } from './rail-tracks.ts';

type V2 = [number, number];

export interface LiveLine {
  pts: LngLat[];
  cum: number[];
  tunnel?: Uint8Array | null;
}

export interface TrackPart {
  pts: LngLat[];
  cum: number[]; // km
  before: number; // m
  beyond: number; // m
  isInto: boolean;
}

export interface TrackLead {
  pts: LngLat[];
  metres: number;
}

export interface PlatformTrack {
  place: RailPlace;
  at: LngLat;
  into: TrackLead | null;
  out: TrackLead | null;
}

export interface LaidBeyond {
  start: LngLat[];
  end: LngLat[];
  before: number | null;
  after: number | null;
}

export interface VehicleTrackInput {
  tripKey: string;
  mode: Mode;
  from: LngLat;
  to: LngLat;
  dep: number;
  arr: number;
  t?: number | null;
  standing: boolean;
  point?: LngLat | null;
  behind?: { text: string; pts: LngLat[]; start: number; end: number } | null;
  way?: { text: string; pts: LngLat[]; start: number; end: number } | null;
  onward?: { dep: number; way: { text: string; pts: LngLat[]; start: number; end: number } | null } | null;
}

export interface LaidWayOutput {
  pts: LngLat[];
  cum: number[];
  tunnel: Uint8Array | null;
  sideFrom: LngLat | null;
  sideTo: LngLat | null;
  beyond: LaidBeyond | null;
}

export interface VehicleTrackOutput {
  behind: LaidWayOutput | null;
  way: LaidWayOutput | null;
  onward: LaidWayOutput | null;
  point: LngLat | null;
}

interface End {
  line: number;
  isLast: boolean;
}

interface Plane {
  zero: LngLat;
  mx: number;
  my: number;
  ll(c: LngLat): V2;
  pt(idx: number): V2;
  back(p: V2): LngLat;
}

class LocalWay {
  readonly pts: V2[];
  readonly cum: number[];
  constructor(pts: V2[], cum?: number[]) {
    this.pts = pts;
    if (cum) {
      this.cum = cum;
    } else {
      const c = new Array<number>(pts.length);
      c[0] = 0;
      for (let i = 1; i < pts.length; i++)
        c[i] = c[i - 1] + Math.hypot(pts[i][0] - pts[i - 1][0], pts[i][1] - pts[i - 1][1]);
      this.cum = c;
    }
  }
  get length(): number {
    return this.cum[this.cum.length - 1];
  }
  at(d: number): V2 {
    const k = segAt(this.cum, d);
    const l = this.cum[k] - this.cum[k - 1];
    const t = l > 0 ? clamp((d - this.cum[k - 1]) / l, 0, 1) : 0;
    const a = this.pts[k - 1];
    const b = this.pts[k];
    return [a[0] + (b[0] - a[0]) * t, a[1] + (b[1] - a[1]) * t];
  }
  toward(d: number): V2 {
    const a = this.at(Math.max(0, d - 10));
    const b = this.at(Math.min(this.length, d + 10));
    const vx = b[0] - a[0];
    const vy = b[1] - a[1];
    const l = Math.hypot(vx, vy);
    return l > 0 ? [vx / l, vy / l] : [0, 0];
  }
  away(q: V2): number {
    let best = Infinity;
    for (let i = 1; i < this.pts.length; i++) {
      const a = this.pts[i - 1];
      const b = this.pts[i];
      const dx = b[0] - a[0];
      const dy = b[1] - a[1];
      const l2 = dx * dx + dy * dy;
      const t = l2 > 0 ? clamp(((q[0] - a[0]) * dx + (q[1] - a[1]) * dy) / l2, 0, 1) : 0;
      const ex = q[0] - (a[0] + dx * t);
      const ey = q[1] - (a[1] + dy * t);
      const d2 = ex * ex + ey * ey;
      if (d2 < best) best = d2;
    }
    return Math.sqrt(best);
  }
}

const END_STRIDE = 100_000_000;
const endKey = (x: number, y: number) => x * END_STRIDE + y;
const stepKey = (line: number, isBack: boolean) => line * 2 + (isBack ? 1 : 0);

// TrackNet constants (TrackNet.swift)
const MOST = 600;
const BEND = 0.93;
const CORNER = 0.7;
const SLIP = 100.0;
const WRONG = 0.4;
const HALF = 210.0;
const ABROAD: readonly LngLat[] = [
  [9.03452, 45.83083], // Chiasso
  [8.20974, 46.20632], // Iselle
];
const REACH = 1500.0;
const EDGE = 5.0;
const CLEAR = 2.0;
const SAME = 1.6;
const SURE = 1.0;
const NEAREST = REACH * 0.8;
const FARTHEST = REACH * 1.3;

// TrackMatch constants (TrackMatch.swift)
const LOOK_RAIL = 20.0;
const LOOK_TRAM = 10.0;
const BESIDE = 9.0;
const BESIDE_UNDER = 45.0;
const NONE = 3.9;
const NONE_UNDER = 5.0;
const LEAP = 120.0;
const LEAP_UNDER = 250.0;
const ASIDE = 4.0;
const SOFT = 60.0;
const ASTRAY = 60.0;
const HURRY = 0.25;

interface MatchState {
  line: number; // -1 for none
  isBack: boolean;
  at: number;
  left: number;
  isUnder: boolean;
  lvl: number;
  cost: number;
  from: number;
  via: number[] | null; // encoded stepKeys, null = leap / not connected
}

interface MeasuredLine {
  from: number;
  count: number;
  length: number;
}

interface MeasuredLead {
  toKey: number;
  metres: number;
  via: number[];
  cost: number;
}

class Measured {
  readonly net: TrackNet;
  readonly most: number;
  readonly cum: number[] = [];
  private readonly lines = new Map<number, MeasuredLine>();
  private readonly leads = new Map<number, MeasuredLead[]>();
  private lastLine = -1;
  private lastInfo: MeasuredLine | null = null;

  constructor(net: TrackNet, most: number) {
    this.net = net;
    this.most = most;
  }

  line(l: number): MeasuredLine {
    if (this.lastLine === l && this.lastInfo) return this.lastInfo;
    const hit = this.lines.get(l);
    if (hit) {
      this.lastLine = l;
      this.lastInfo = hit;
      return hit;
    }
    const { starts, xs, ys } = this.net.tracks;
    const s0 = starts[l];
    const s1 = starts[l + 1];
    const from = this.cum.length;
    const mx = kxAt(ys[s0] / 1e6) / 1e6;
    const my = M_PER_DEG / 1e6;
    let sum = 0;
    this.cum.push(0);
    for (let p = s0 + 1; p < s1; p++) {
      sum += Math.hypot((xs[p] - xs[p - 1]) * mx, (ys[p] - ys[p - 1]) * my);
      this.cum.push(sum);
    }
    const info: MeasuredLine = { from, count: s1 - s0, length: sum };
    this.lines.set(l, info);
    this.lastLine = l;
    this.lastInfo = info;
    return info;
  }

  on(cKey: number): MeasuredLead[] {
    const hit = this.leads.get(cKey);
    if (hit) return hit;
    const out: MeasuredLead[] = [];
    const look = (curKey: number, metres: number, via: number[], cost: number) => {
      const nexts = this.net.afterCourse(curKey >> 1, (curKey & 1) !== 0);
      for (let i = 0; i < nexts.length; i++) {
        const { key: nextKey, cost: slip } = nexts[i];
        if (via.includes(nextKey)) continue;
        out.push({ toKey: nextKey, metres, via, cost: cost + slip });
        const len = this.line(nextKey >> 1).length;
        if (metres + len < this.most && via.length < 6) look(nextKey, metres + len, [...via, nextKey], cost + slip);
      }
    };
    look(cKey, 0, [], 0);
    this.leads.set(cKey, out);
    return out;
  }

  place(cKey: number, atM: number): LngLat {
    const line = cKey >> 1;
    const isBack = (cKey & 1) !== 0;
    const l = this.line(line);
    const { starts, xs, ys } = this.net.tracks;
    const s0 = starts[line];
    const d = isBack ? l.length - atM : atM;
    let lo = 1;
    let hi = l.count - 1;
    while (lo < hi) {
      const mid = (lo + hi) >> 1;
      if (this.cum[l.from + mid] < d) lo = mid + 1;
      else hi = mid;
    }
    const from = this.cum[l.from + lo - 1];
    const span = this.cum[l.from + lo] - from;
    const t = span > 0 ? clamp((d - from) / span, 0, 1) : 0;
    const a = s0 + lo - 1;
    const b = s0 + lo;
    return [(xs[a] + (xs[b] - xs[a]) * t) / 1e6, (ys[a] + (ys[b] - ys[a]) * t) / 1e6];
  }

  points(cKey: number, fromM: number, toM: number, body: (p: LngLat, atM: number) => void): void {
    const line = cKey >> 1;
    const isBack = (cKey & 1) !== 0;
    const l = this.line(line);
    const { starts, xs, ys } = this.net.tracks;
    const s0 = starts[line];
    const least = isBack ? l.length - toM : fromM;
    const most = isBack ? l.length - fromM : toM;
    let lo = 0;
    let hi = l.count;
    while (lo < hi) {
      const mid = (lo + hi) >> 1;
      if (this.cum[l.from + mid] < least) lo = mid + 1;
      else hi = mid;
    }
    let end = lo;
    while (end < l.count && this.cum[l.from + end] <= most) end++;
    for (let i = lo; i < end; i++) {
      const k = isBack ? end - 1 - (i - lo) : i;
      const idx = s0 + k;
      const d = this.cum[l.from + k];
      body([xs[idx] / 1e6, ys[idx] / 1e6], isBack ? l.length - d : d);
    }
  }
}

export class TrackMatched {
  private paths = new Map<string, { line: LiveLine; used: number }>();
  private starts = new Map<string, { at: LngLat; used: number }>();
  turn = 0;

  get count(): number {
    return this.paths.size;
  }

  private own(text: string, rawPts: LngLat[], mode: Mode, net: TrackNet): LiveLine {
    const key = `${mode}|${text}`;
    const hit = this.paths.get(key);
    if (hit) {
      hit.used = this.turn;
      return hit.line;
    }
    const raw: LiveLine = { pts: rawPts, cum: cumKm(rawPts) };
    const matched = net.match(raw, mode) ?? raw;
    this.paths.set(key, { line: matched, used: this.turn });
    return matched;
  }

  path(text: string, rawPts: LngLat[], mode: Mode, net: TrackNet, fromEnd: LngLat | null): LiveLine {
    const own = this.own(text, rawPts, mode, net);
    const nameKey = `${mode}|${text}`;
    if (!fromEnd || !own.pts.length) {
      this.starts.delete(nameKey);
      return own;
    }
    const d = distM(fromEnd, own.pts[0]);
    if (!(d > 0.5 && d < 30)) {
      this.starts.delete(nameKey);
      return own;
    }
    const spotKey = `${fromEnd[0].toFixed(6)},${fromEnd[1].toFixed(6)}`;
    const fullKey = `${nameKey}|${spotKey}`;
    let led: LiveLine;
    const hit = this.paths.get(fullKey);
    if (hit) {
      led = hit.line;
    } else {
      const matched = net.match({ pts: rawPts, cum: cumKm(rawPts) }, mode, fromEnd);
      led = matched && matched.pts.length && distM(matched.pts[0], fromEnd) < 0.5 ? matched : own;
    }
    this.paths.set(fullKey, { line: led, used: this.turn });
    if (led === own) this.starts.delete(nameKey);
    else this.starts.set(nameKey, { at: fromEnd, used: this.turn });
    return led;
  }

  again(text: string, rawPts: LngLat[], mode: Mode, net: TrackNet): LiveLine {
    return this.path(text, rawPts, mode, net, this.startOf(text, mode));
  }

  startOf(text: string, mode: Mode): LngLat | null {
    if (!this.starts.size) return null;
    const key = `${mode}|${text}`;
    const hit = this.starts.get(key);
    if (!hit) return null;
    hit.used = this.turn;
    return hit.at;
  }

  /** Lets go of what was last used before the turn `since`, and beyond `most` of what is the longest unused. */
  keep(since: number, most = Infinity): void {
    for (const all of [this.paths, this.starts] as Map<string, { used: number }>[]) {
      for (const [k, v] of all) if (v.used < since) all.delete(k);
      if (all.size > most)
        for (const [k] of [...all].sort((a, b) => a[1].used - b[1].used).slice(0, all.size - most)) all.delete(k);
    }
  }

  clear(): void {
    this.paths.clear();
    this.starts.clear();
  }
}

interface Berth {
  side: number;
  from: number;
  to: number;
}

/** Tracks side assignment (0 or 1) for trains at two-track boarding points ("41/42"). */
export class BerthTracker {
  private readonly berths = new Map<string, Map<string, Berth>>();

  assign(hops: VehicleTrackInput[], platforms: PlatformTracks | null): { from: number; to: number }[] {
    const out = hops.map(() => ({ from: 0, to: 0 }));
    if (!platforms) return out;
    const sideOf = (v: VehicleTrackInput, stop: LngLat, from: number, to: number): number => {
      if (v.mode !== Mode.RAIL || !v.tripKey || platforms.get(stop).length <= 1) return 0;
      const key = `${stop[0].toFixed(6)},${stop[1].toFixed(6)}`;
      let atStop = this.berths.get(key);
      if (!atStop) this.berths.set(key, (atStop = new Map()));
      const existing = atStop.get(v.tripKey);
      let s: number;
      if (existing !== undefined) {
        s = existing.side;
      } else {
        let c0 = 0;
        let c1 = 0;
        for (const [k, b] of atStop) {
          if (k !== v.tripKey && b.from < to && b.to > from) {
            if (b.side === 0) c0++;
            else if (b.side === 1) c1++;
          }
        }
        s = c0 > c1 ? 1 : 0;
      }
      atStop.set(v.tripKey, { side: s, from, to });
      return s;
    };
    const order = hops
      .map((_, i) => i)
      .sort((a, b) => {
        const ha = hops[a];
        const hb = hops[b];
        const ta = ha.standing ? 0 : ha.arr;
        const tb = hb.standing ? 0 : hb.arr;
        return ta !== tb ? ta - tb : ha.tripKey < hb.tripKey ? -1 : ha.tripKey > hb.tripKey ? 1 : 0;
      });
    let maxNow = -Infinity;
    for (const i of order) {
      const v = hops[i];
      const now = v.t ?? v.dep;
      if (v.t != null && v.t > maxNow) maxNow = v.t;
      if (v.standing) {
        const s = sideOf(v, v.from, Math.min(now, v.dep) - 60, v.dep + 30);
        out[i] = { from: s, to: s };
      } else {
        out[i] = {
          from: sideOf(v, v.from, v.dep - 60, v.dep + 30),
          to: sideOf(v, v.to, v.arr - 60, (v.onward?.dep ?? v.arr + 60) + 30),
        };
      }
    }
    if (Number.isFinite(maxNow)) {
      for (const [k, atStop] of this.berths) {
        for (const [tk, b] of atStop) if (b.to <= maxNow - 300) atStop.delete(tk);
        if (!atStop.size) this.berths.delete(k);
      }
    }
    return out;
  }

  clear(): void {
    this.berths.clear();
  }
}

export class TrackNet {
  readonly tracks: RailTracks;
  readonly platforms: PlatformTracks | null;
  private readonly ends = new Map<number, End[]>();
  private readonly ropes = new Map<number, End[]>();
  private readonly sides: Uint8Array;

  constructor(tracks: RailTracks, platforms: PlatformTracks | null = null) {
    this.tracks = tracks;
    this.platforms = platforms;
    this.sides = new Uint8Array(tracks.count);
    const { starts, kinds, xs, ys } = tracks;
    for (let l = 0; l < tracks.count; l++) {
      const s0 = starts[l];
      const s1 = starts[l + 1] - 1;
      const target = (kinds[l] & RAIL_KIND.FUNICULAR) !== 0 ? this.ropes : this.ends;
      const k0 = endKey(xs[s0], ys[s0]);
      const k1 = endKey(xs[s1], ys[s1]);
      let a = target.get(k0);
      if (!a) target.set(k0, (a = []));
      a.push({ line: l, isLast: false });
      let b = target.get(k1);
      if (!b) target.set(k1, (b = []));
      b.push({ line: l, isLast: true });
    }
  }

  static lays(mode: Mode | undefined): boolean {
    return (
      mode === Mode.RAIL || mode === Mode.TRAM || mode === Mode.METRO || mode === Mode.RACK || mode === Mode.FUNICULAR
    );
  }

  static room(total: number, before: number, beyond: number): number {
    return before < NEAREST && beyond < NEAREST ? (total + beyond - before) / 2 : total * 0.85;
  }

  /** Metres from its two stops within which a part of a way (`len` m long as a whole) may be led. */
  static led(start: number, end: number, len: number): { from: number; to: number } {
    const before = start * len;
    const after = (1 - end) * len;
    const total = (end - start) * len;
    return {
      from: Math.min(FARTHEST, before + TrackNet.room(total, before, after)),
      to: Math.min(FARTHEST, after + TrackNet.room(total, after, before)),
    };
  }

  private makePlane(zero: LngLat): Plane {
    const mx = kxAt(zero[1]);
    const my = M_PER_DEG;
    const { xs, ys } = this.tracks;
    return {
      zero,
      mx,
      my,
      ll: (c) => [(c[0] - zero[0]) * mx, (c[1] - zero[1]) * my],
      pt: (idx) => [(xs[idx] / 1e6 - zero[0]) * mx, (ys[idx] / 1e6 - zero[1]) * my],
      back: (p) => [zero[0] + p[0] / mx, zero[1] + p[1] / my],
    };
  }

  place(p: RailPlace): LngLat {
    const { starts, xs, ys } = this.tracks;
    const idx = starts[p.line] + p.point;
    return [(xs[idx] + (xs[idx + 1] - xs[idx]) * p.t) / 1e6, (ys[idx] + (ys[idx + 1] - ys[idx]) * p.t) / 1e6];
  }

  private sea(p: RailPlace): number {
    const { starts, zs } = this.tracks;
    const idx = starts[p.line] + p.point;
    return (zs[idx] + (zs[idx + 1] - zs[idx]) * p.t) / 20;
  }

  private shape(line: number, isBack: boolean, plane: Plane): V2[] {
    const s0 = this.tracks.starts[line];
    const s1 = this.tracks.starts[line + 1];
    const cnt = s1 - s0;
    const out = new Array<V2>(cnt);
    for (let i = 0; i < cnt; i++) out[i] = plane.pt(isBack ? s1 - 1 - i : s0 + i);
    return out;
  }

  private afterStep(line: number, isBack: boolean, plane: Plane): { key: number; shape: V2[]; cost: number }[] {
    const { starts, xs, ys } = this.tracks;
    const s0 = starts[line];
    const s1 = starts[line + 1];
    const endIdx = isBack ? s0 : s1 - 1;
    const lastIdx = isBack ? s0 + 1 : s1 - 2;
    const ep = plane.pt(endIdx);
    const lp = plane.pt(lastIdx);
    const ox = ep[0] - lp[0];
    const oy = ep[1] - lp[1];
    const ol = Math.hypot(ox, oy) || 1;
    const ux = ox / ol;
    const uy = oy / ol;
    const all = this.ends.get(endKey(xs[endIdx], ys[endIdx])) ?? [];
    const on: { key: number; shape: V2[]; turn: number }[] = [];
    for (let i = 0; i < all.length; i++) {
      const e = all[i];
      if (e.line === line) continue;
      const p = this.shape(e.line, e.isLast, plane);
      const dx = p[1][0] - p[0][0];
      const dy = p[1][1] - p[0][1];
      const dl = Math.hypot(dx, dy) || 1;
      const turn = (ux * dx + uy * dy) / dl;
      if (turn > BEND) on.push({ key: stepKey(e.line, e.isLast), shape: p, turn });
    }
    let straight = -1;
    if (all.length > 3) {
      for (const o of on) if (o.turn > straight) straight = o.turn;
      if (straight < 0) straight = 1;
    }
    return on.map((o) => ({ key: o.key, shape: o.shape, cost: o.turn < straight ? SLIP : 0 }));
  }

  afterCourse(line: number, isBack: boolean): { key: number; cost: number }[] {
    const { starts, kinds, xs, ys } = this.tracks;
    const s0 = starts[line];
    const s1 = starts[line + 1];
    const endIdx = isBack ? s0 : s1 - 1;
    const lastIdx = isBack ? s0 + 1 : s1 - 2;
    const target = (kinds[line] & RAIL_KIND.FUNICULAR) !== 0 ? this.ropes : this.ends;
    const all = target.get(endKey(xs[endIdx], ys[endIdx])) ?? [];
    if (all.length <= 1) return [];
    const mx = kxAt(ys[endIdx] / 1e6) / 1e6;
    const my = M_PER_DEG / 1e6;
    const unit = (a: number, b: number): V2 => {
      const dx = (xs[b] - xs[a]) * mx;
      const dy = (ys[b] - ys[a]) * my;
      const l = Math.hypot(dx, dy) || 1;
      return [dx / l, dy / l];
    };
    const [ux, uy] = unit(lastIdx, endIdx);
    const minTurn = all.length === 2 ? CORNER : BEND;
    const on: { key: number; turn: number }[] = [];
    for (let i = 0; i < all.length; i++) {
      const e = all[i];
      if (e.line === line) continue;
      const ns0 = starts[e.line];
      const ns1 = starts[e.line + 1];
      const [vx, vy] = e.isLast ? unit(ns1 - 1, ns1 - 2) : unit(ns0, ns0 + 1);
      const turn = ux * vx + uy * vy;
      if (turn > minTurn) on.push({ key: stepKey(e.line, e.isLast), turn });
    }
    let straight = -1;
    if (all.length > 3) {
      for (const o of on) if (o.turn > straight) straight = o.turn;
      if (straight < 0) straight = 1;
    }
    return on.map((o) => ({ key: o.key, cost: o.turn < straight ? 1 : 0 }));
  }

  private isRight(line: number, isBack: boolean): boolean {
    let side = this.sides[line];
    if (side === 0) {
      side = this.beside(line);
      this.sides[line] = side;
    }
    return side === (isBack ? 3 : 2);
  }

  private beside(line: number): number {
    const { starts, xs, ys, zs } = this.tracks;
    const s0 = starts[line];
    const cnt = starts[line + 1] - s0;
    const k = s0 + (cnt >> 1);
    const plane = this.makePlane([xs[k] / 1e6, ys[k] / 1e6]);
    const a = plane.pt(k - 1);
    const b = plane.pt(k);
    const long = Math.hypot(b[0] - a[0], b[1] - a[1]);
    if (!(long > 0)) return 1;
    const m: V2 = [(a[0] + b[0]) / 2, (a[1] + b[1]) / 2];
    const tx = (b[0] - a[0]) / long;
    const ty = (b[1] - a[1]) / long;
    const high = zs[k] / 20;
    let left = false;
    let right = false;
    for (const q of this.tracks.places(plane.back(m), 6)) {
      if (
        q.line === line ||
        q.away <= 2.5 ||
        Math.abs(q.towardX * tx + q.towardY * ty) <= 0.98 ||
        Math.abs(this.sea(q) - high) >= 4
      )
        continue;
      const qp = plane.ll(this.place(q));
      const vx = qp[0] - m[0];
      const vy = qp[1] - m[1];
      if (tx * vy - ty * vx > 0) left = true;
      else right = true;
    }
    return left === right ? 1 : left ? 2 : 3;
  }

  private route(a: RailPlace, off: V2, b: RailPlace, into: V2, way: LocalWay, most: number, plane: Plane): V2[] | null {
    const spot = (p: RailPlace, s: V2[], isBack: boolean): { at: V2; next: number } => {
      const k = isBack ? s.length - 1 - p.point : p.point + 1;
      const q = isBack ? s[k] : s[k - 1];
      const r = isBack ? s[k - 1] : s[k];
      return { at: [q[0] + (r[0] - q[0]) * p.t, q[1] + (r[1] - q[1]) * p.t], next: k };
    };
    const lenOf = (s: V2[], fromIdx = 0, toIdx = s.length): number => {
      let sum = 0;
      for (let i = fromIdx + 1; i < toIdx; i++) sum += Math.hypot(s[i][0] - s[i - 1][0], s[i][1] - s[i - 1][1]);
      return sum;
    };

    const firstBack = a.towardX * off[0] + a.towardY * off[1] < 0;
    const lastBack = b.towardX * into[0] + b.towardY * into[1] < 0;
    const firstKey = stepKey(a.line, firstBack);
    const lastKey = stepKey(b.line, lastBack);
    const begin = this.shape(a.line, firstBack, plane);
    const from = spot(a, begin, firstBack);
    const end = this.shape(b.line, lastBack, plane);
    const to = spot(b, end, lastBack);

    if (firstKey === lastKey) {
      if (
        from.next < to.next ||
        (from.next === to.next &&
          (to.at[0] - from.at[0]) * (end[to.next][0] - end[to.next - 1][0]) +
            (to.at[1] - from.at[1]) * (end[to.next][1] - end[to.next - 1][1]) >
            0)
      ) {
        return [from.at, ...begin.slice(from.next, to.next), to.at];
      }
    }

    interface Seen {
      cost: number;
      metres: number;
      from: number;
      shape: V2[];
      done: boolean;
    }
    const seen = new Map<number, Seen>();
    // Binary min-heap on cost
    const heap: { cost: number; key: number }[] = [];
    const push = (cost: number, key: number) => {
      heap.push({ cost, key });
      let i = heap.length - 1;
      while (i > 0) {
        const p = (i - 1) >> 1;
        if (heap[p].cost <= heap[i].cost) break;
        [heap[p], heap[i]] = [heap[i], heap[p]];
        i = p;
      }
    };
    const pop = (): { cost: number; key: number } | undefined => {
      if (!heap.length) return undefined;
      const top = heap[0];
      const last = heap.pop()!;
      if (heap.length) {
        heap[0] = last;
        let i = 0;
        for (;;) {
          let m = i;
          const l = 2 * i + 1;
          const r = 2 * i + 2;
          if (l < heap.length && heap[l].cost < heap[m].cost) m = l;
          if (r < heap.length && heap[r].cost < heap[m].cost) m = r;
          if (m === i) break;
          [heap[i], heap[m]] = [heap[m], heap[i]];
          i = m;
        }
      }
      return top;
    };
    const put = (key: number, x: Seen) => {
      const was = seen.get(key);
      if (was && was.cost <= x.cost) return;
      seen.set(key, x);
      push(x.cost, key);
    };

    const start = [from.at, ...begin.slice(from.next)];
    const startLen = lenOf(start);
    put(firstKey, { cost: startLen, metres: startLen, from: -1, shape: start, done: false });
    const endPart = [...end.slice(0, to.next), to.at];
    const endPartLen = lenOf(endPart);

    let looked = 0;
    while (looked < MOST) {
      const cur = pop();
      if (!cur) break;
      const x = seen.get(cur.key);
      if (!x || x.done || x.cost !== cur.cost) continue;
      looked++;
      x.done = true;
      if (cur.key === lastKey && x.from >= 0) {
        const chunks: V2[][] = [endPart];
        let at = x.from;
        while (at >= 0) {
          const y = seen.get(at);
          if (!y) break;
          chunks.push(y.shape.slice(0, -1));
          at = y.from;
        }
        chunks.reverse();
        return chunks.flat();
      }
      for (const next of this.afterStep(cur.key >> 1, (cur.key & 1) !== 0, plane)) {
        if (seen.get(next.key)?.done) continue;
        const l = next.key === lastKey ? endPartLen : lenOf(next.shape);
        if (x.metres + l >= most) continue;
        const p = next.shape;
        const midA = p[(p.length - 1) >> 1];
        const midB = p[p.length >> 1];
        const mid: V2 = [(midA[0] + midB[0]) / 2, (midA[1] + midB[1]) / 2];
        const nextLine = next.key >> 1;
        const nextBack = (next.key & 1) !== 0;
        const far =
          Math.min(1, way.away(mid) / 8) * 0.5 + ((this.tracks.kindOf(nextLine) & RAIL_KIND.TRAM) !== 0 ? 0.5 : 0);
        put(next.key, {
          cost: x.cost + l * (1 + far + (this.isRight(nextLine, nextBack) ? WRONG : 0)) + next.cost + 2,
          metres: x.metres + l,
          from: cur.key,
          shape: p,
          done: false,
        });
      }
    }
    return null;
  }

  /** Lays a whole way on the surveyed tracks (port of `TrackMatch.swift`). Returns `null` if none of it lies on a track. */
  match(way: LiveLine, mode: Mode, start?: LngLat | null): LiveLine | null {
    const isTram = mode === Mode.TRAM;
    const isFunicular = mode === Mode.FUNICULAR;
    const wayLenKm = way.cum[way.cum.length - 1] ?? 0;
    const length = wayLenKm * 1000;
    if (way.pts.length <= 1 || !(length > 1) || length >= 500_000) return null;

    const n = Math.max(1, Math.ceil(length / (isTram ? LOOK_TRAM : LOOK_RAIL)));
    const step = length / n;
    const long = step * 2.5;
    const measured = new Measured(this, long);

    const places = new Array<LngLat>(n + 1);
    let k = 1;
    for (let i = 0; i <= n; i++) {
      const km = Math.min(length, i * step) / 1000;
      while (k < way.pts.length - 1 && way.cum[k] < km) k++;
      const a = way.pts[k - 1];
      const b = way.pts[k];
      const span = way.cum[k] - way.cum[k - 1];
      const t = span > 0 ? clamp((km - way.cum[k - 1]) / span, 0, 1) : 0;
      places[i] = [a[0] + (b[0] - a[0]) * t, a[1] + (b[1] - a[1]) * t];
    }

    const states: MatchState[] = [];
    const rangeStart = new Int32Array(n + 1);
    const rangeEnd = new Int32Array(n + 1);
    const tracks = this.tracks;

    for (let i = 0; i <= n; i++) {
      const pPrev = places[Math.max(0, i - 1)];
      const pNext = places[Math.min(n, i + 1)];
      const kx = kxAt((pPrev[1] + pNext[1]) / 2);
      const ax = (pNext[0] - pPrev[0]) * kx;
      const ay = (pNext[1] - pPrev[1]) * M_PER_DEG;
      const al = Math.max(0.01, Math.hypot(ax, ay));
      const tx = ax / al;
      const ty = ay / al;

      const lastStart = i > 0 ? rangeStart[i - 1] : 0;
      const lastEnd = i > 0 ? rangeEnd[i - 1] : 0;
      const first = states.length;
      let wasUnder = false;
      let cheapest = -1;
      let cheapestCost = Infinity;
      for (let j = lastStart; j < lastEnd; j++) {
        if (states[j].isUnder) wasUnder = true;
        if (states[j].cost < cheapestCost) {
          cheapestCost = states[j].cost;
          cheapest = j;
        }
      }

      const near = tracks.places(places[i], BESIDE);
      if (!near.length || wasUnder) {
        const seenNear = new Set(near.map((p) => p.line));
        for (const p of tracks.places(places[i], BESIDE_UNDER)) {
          if ((tracks.kindOf(p.line) & RAIL_KIND.UNDER) !== 0 && !seenNear.has(p.line)) near.push(p);
        }
      }

      let hasUnderNear = false;
      for (let ni = 0; ni < near.length; ni++) {
        const p = near[ni];
        const kind = tracks.kindOf(p.line);
        const isUnder = (kind & RAIL_KIND.UNDER) !== 0;
        if (isUnder) hasUnderNear = true;
        const along = p.towardX * tx + p.towardY * ty;
        if (Math.abs(along) <= 0.85) continue;
        if (isFunicular) {
          if ((kind & (RAIL_KIND.FUNICULAR | RAIL_KIND.RACK)) === 0) continue;
        } else if ((kind & RAIL_KIND.FUNICULAR) !== 0) {
          continue;
        }

        const isBack = along < 0;
        const cKey = stepKey(p.line, isBack);
        const l = measured.line(p.line);
        const segFrom = measured.cum[l.from + p.point];
        const at = segFrom + (measured.cum[l.from + p.point + 1] - segFrom) * p.t;
        const own = isBack ? l.length - at : at;

        if (at <= 0 || at >= l.length) {
          const pp = this.place(p);
          const ex = (places[i][0] - pp[0]) * kxAt(pp[1]);
          const ey = (places[i][1] - pp[1]) * M_PER_DEG;
          if (Math.abs(ex * p.towardX + ey * p.towardY) > Math.max(3, p.away * 0.3)) continue;
        }

        const d = p.away / (isUnder ? 6 : 1.5);
        const scale = step / 10;
        const cost =
          (Math.min(isUnder ? 0.25 : ASIDE, d * d * (isUnder ? 0.25 : 1)) +
            (1 - Math.abs(along)) * 10 +
            (((kind & RAIL_KIND.TRAM) !== 0) === isTram ? 0 : 0.1)) *
          scale;
        const lvl = isUnder ? 1 : (kind & RAIL_KIND.BRIDGE) !== 0 ? 2 : 0;

        let bestCost =
          lastStart === lastEnd ? cost + (!start || distM(start, this.place(p)) < 0.5 ? 0 : 1000) : Infinity;
        let bestAt = own;
        let bestLeft = l.length - own;
        let bestFrom = -1;
        let bestVia: number[] | null = [];

        for (let j = lastStart; j < lastEnd; j++) {
          const s = states[j];
          if (s.line < 0 || s.cost + cost >= bestCost) continue;
          const sKey = stepKey(s.line, s.isBack);
          if (sKey === cKey) {
            const gone = own - s.at;
            if (gone > -3 && gone < long) {
              const clamped = Math.max(own, s.at);
              bestAt = clamped;
              bestLeft = l.length - clamped;
              bestCost = s.cost + cost;
              bestFrom = j;
              bestVia = [];
            }
          }
          if (s.left + own >= long) continue;
          const leads = measured.on(sKey);
          for (let li = 0; li < leads.length; li++) {
            const o = leads[li];
            if (o.toKey === cKey && s.left + o.metres + own < long && s.cost + cost + o.cost + 0.05 < bestCost) {
              bestAt = own;
              bestLeft = l.length - own;
              bestCost = s.cost + cost + o.cost + 0.05;
              bestFrom = j;
              bestVia = o.via;
            }
          }
        }
        if (cheapest >= 0) {
          const sum = states[cheapest].cost + cost + (isUnder ? LEAP_UNDER : LEAP);
          if (sum < bestCost) {
            bestAt = own;
            bestLeft = l.length - own;
            bestCost = sum;
            bestFrom = cheapest;
            bestVia = null;
          }
        }
        states.push({
          line: p.line,
          isBack,
          at: bestAt,
          left: bestLeft,
          isUnder,
          lvl,
          cost: bestCost,
          from: bestFrom,
          via: bestVia,
        });
      }

      const noneCost = ((hasUnderNear ? NONE_UNDER : NONE) * step) / 10;
      states.push({
        line: -1,
        isBack: false,
        at: 0,
        left: 0,
        isUnder: false,
        lvl: 0,
        cost: cheapest >= 0 ? states[cheapest].cost + noneCost : noneCost + (start ? 1000 : 0),
        from: cheapest,
        via: [],
      });
      rangeStart[i] = first;
      rangeEnd[i] = states.length;
    }

    let at = -1;
    let bestFinal = Infinity;
    for (let j = rangeStart[n]; j < rangeEnd[n]; j++) {
      if (states[j].cost < bestFinal) {
        bestFinal = states[j].cost;
        at = j;
      }
    }
    if (at < 0) return null;

    const chosen: MatchState[] = [];
    while (at >= 0) {
      chosen.push(states[at]);
      at = states[at].from;
    }
    chosen.reverse();
    if (chosen.length !== n + 1 || !chosen.some((s) => s.line >= 0)) return null;

    return this.drawMatched(way, this.bridged(chosen, places, step, measured), places, step, measured);
  }

  private bridged(
    all: MatchState[],
    places: LngLat[],
    step: number,
    measured: Measured,
  ): { look: number; state: MatchState }[] {
    const out: { look: number; state: MatchState }[] = [];
    for (let i = 0; i < all.length; i++) {
      const s = all[i];
      if (s.line < 0 || s.via !== null) {
        out.push({ look: i, state: s });
        continue;
      }
      let aIdx = out.length - 1;
      while (aIdx >= 0 && out[aIdx].state.line < 0) aIdx--;
      if (aIdx < 0) {
        out.push({ look: i, state: s });
        continue;
      }
      const a = out[aIdx];
      const gone = (i - a.look) * step;
      if (i - a.look <= 1 || gone >= 3000) {
        out.push({ look: i, state: s });
        continue;
      }
      const fromKey = stepKey(a.state.line, a.state.isBack);
      const toKey = stepKey(s.line, s.isBack);
      let best: number[] | null = null;
      let near = gone * 0.08 + 20;
      let looked = 0;

      const look = (cKey: number, metres: number, via: number[]) => {
        const on = Math.round(metres / step) + a.look;
        if (looked >= 300 || on >= places.length) return;
        const cLen = measured.line(cKey >> 1).length;
        if (distM(measured.place(cKey, cLen), places[on]) >= ASTRAY) return;
        looked++;
        for (const { key: nextKey } of this.afterCourse(cKey >> 1, (cKey & 1) !== 0)) {
          if (via.includes(nextKey)) continue;
          if (nextKey === toKey && Math.abs(metres + s.at - gone) < near) {
            best = via;
            near = Math.abs(metres + s.at - gone);
          }
          const nl = measured.line(nextKey >> 1).length;
          if (metres + nl < gone * 1.08 + 20 && via.length < 12) look(nextKey, metres + nl, [...via, nextKey]);
        }
      };

      if (fromKey === toKey && Math.abs(s.at - a.state.at - gone) < near) best = [];
      else look(fromKey, a.state.left, []);

      if (best === null) {
        out.push({ look: i, state: s });
        continue;
      }
      while (out.length && out[out.length - 1].look > a.look) out.pop();
      out.push({ look: i, state: { ...s, via: best } });
    }
    return out;
  }

  private even(km: number[], points: LngLat[], step: number): void {
    if (points.length <= 2) return;
    const first = km[0];
    const last = km[km.length - 1];
    if (!(last > first)) return;
    const own = cumKm(points);
    const n = Math.max(1, Math.round(((last - first) * 1000) / step));
    const far = Math.max(1, Math.round(150 / step));
    const at = new Array<number>(n + 1);
    let k = 1;
    for (let i = 0; i <= n; i++) {
      const x = first + ((last - first) * i) / n;
      while (k < km.length - 1 && km[k] < x) k++;
      at[i] = own[k - 1] + (own[k] - own[k - 1]) * clamp((x - km[k - 1]) / Math.max(1e-9, km[k] - km[k - 1]), 0, 1);
    }
    const parts: [number, number][] = [];
    for (let i = 0; i < n; i++) {
      if (Math.abs(((at[i + 1] - at[i]) * 1000) / step - 1) <= HURRY) continue;
      const a = at[Math.max(0, i - far)];
      const b = at[Math.min(n, i + 1 + far)];
      if (parts.length && parts[parts.length - 1][1] >= a) parts[parts.length - 1][1] = b;
      else parts.push([a, b]);
    }
    for (const [lo, hi] of parts) {
      const endOf = (s: number): number => {
        let idx = own.findIndex((v) => v >= s);
        if (idx < 0) idx = own.length - 1;
        idx = Math.max(1, idx);
        const l = own[idx] - own[idx - 1];
        return km[idx - 1] + (km[idx] - km[idx - 1]) * (l > 0 ? clamp((s - own[idx - 1]) / l, 0, 1) : 0);
      };
      const e0 = endOf(lo);
      const e1 = endOf(hi);
      for (let i = 0; i < km.length; i++) {
        if (own[i] > lo && own[i] < hi) km[i] = e0 + ((e1 - e0) * (own[i] - lo)) / (hi - lo);
      }
    }
  }

  private drawMatched(
    way: LiveLine,
    all: { look: number; state: MatchState }[],
    places: LngLat[],
    step: number,
    measured: Measured,
  ): LiveLine {
    interface Run {
      pts: LngLat[];
      km: number[];
      isTrack: boolean;
    }
    const runs: Run[] = [];
    const wayLenKm = way.cum[way.cum.length - 1];
    const kmOf = (i: number) => Math.min(wayLenKm, (i * step) / 1000);
    const add = (p: LngLat, at: number) => {
      const cur = runs[runs.length - 1];
      if (cur.km.length && at <= cur.km[cur.km.length - 1] + 1e-6) return;
      cur.pts.push(p);
      cur.km.push(at);
    };
    const pass = (cKey: number, fromM: number, toM: number, gone: number, whole: number, a: number, b: number) => {
      const denom = Math.max(0.01, whole);
      measured.points(cKey, fromM, toM, (p, at) => add(p, a + (b - a) * clamp((gone + at - fromM) / denom, 0, 1)));
    };

    // Track tunnel/bridge level per look index for output tunnel array
    const lookLvl = new Uint8Array(places.length);
    for (let n = 0; n < all.length; n++) {
      const { look: i, state: s } = all[n];
      const was = n > 0 ? all[n - 1] : null;
      if (was && s.line >= 0 && was.state.line >= 0) {
        const fillLvl = s.lvl || was.state.lvl;
        for (let m = was.look; m <= i; m++) lookLvl[m] = m === i ? s.lvl : m === was.look ? was.state.lvl : fillLvl;
      } else {
        lookLvl[i] = s.lvl;
      }
    }

    let ownIdx = 0;
    for (let n = 0; n < all.length; n++) {
      const { look: i, state: s } = all[n];
      const was = n > 0 ? all[n - 1] : null;
      if (s.line < 0) {
        if (was && was.state.line < 0) {
          const ki = kmOf(i);
          const kw = kmOf(was.look);
          while (ownIdx < way.pts.length && way.cum[ownIdx] < ki) {
            if (way.cum[ownIdx] > kw) add(way.pts[ownIdx], way.cum[ownIdx]);
            ownIdx++;
          }
        } else {
          runs.push({ pts: [], km: [], isTrack: false });
        }
        add(places[i], kmOf(i));
        continue;
      }
      const cKey = stepKey(s.line, s.isBack);
      if (!was || was.state.line < 0 || s.via === null) {
        runs.push({ pts: [], km: [], isTrack: true });
        add(measured.place(cKey, s.at), kmOf(i));
        continue;
      }
      const fromKey = stepKey(was.state.line, was.state.isBack);
      const a = kmOf(was.look);
      const b = kmOf(i);
      if (fromKey === cKey && s.via.length === 0 && s.at >= was.state.at) {
        pass(cKey, was.state.at, s.at, 0, s.at - was.state.at, a, b);
      } else {
        const left = was.state.left;
        const between = s.via.map((vk) => measured.line(vk >> 1).length);
        let whole = left + s.at;
        for (const bl of between) whole += bl;
        pass(fromKey, was.state.at, was.state.at + left, 0, whole, a, b);
        let gone = left;
        for (let vi = 0; vi < s.via.length; vi++) {
          pass(s.via[vi], 0, between[vi], gone, whole, a, b);
          gone += between[vi];
        }
        pass(cKey, 0, s.at, gone, whole, a, b);
      }
      if (n === all.length - 1 || all[n + 1].state.line < 0 || all[n + 1].state.via === null || i % 10 === 0) {
        add(measured.place(cKey, s.at), b);
      }
    }

    for (const r of runs) if (r.isTrack) this.even(r.km, r.pts, step);

    // Softly blend between adjacent disconnected runs
    for (let r = 0; r + 1 < runs.length; r++) {
      const ra = runs[r];
      const rb = runs[r + 1];
      if (!ra.pts.length || !rb.pts.length) continue;
      const p = ra.pts[ra.pts.length - 1];
      const q = rb.pts[0];
      const i = Math.round((rb.km[0] * 1000) / step);
      const p0 = places[Math.max(0, i - 1)];
      const p1 = places[Math.min(places.length - 1, i)];
      const ownX = (p1[0] - p0[0]) * kxAt((p0[1] + p1[1]) / 2);
      const ownY = (p1[1] - p0[1]) * M_PER_DEG;
      const vx = (q[0] - p[0]) * kxAt((p[1] + q[1]) / 2);
      const vy = (q[1] - p[1]) * M_PER_DEG;
      const ox = vx - ownX;
      const oy = vy - ownY;
      const offLen = Math.hypot(ox, oy);
      if (offLen <= 0.05) continue;
      const share = ra.isTrack === rb.isTrack ? 0.5 : ra.isTrack ? 0 : 1;
      const long = Math.max(SOFT, offLen * 10);

      const bend = (run: Run, bx: number, by: number, atEnd: boolean) => {
        if (Math.hypot(bx, by) <= 0.01 || !run.km.length) return;
        const a = run.km[0];
        const b = run.km[run.km.length - 1];
        if (!(b > a)) return;
        const far = Math.min(long / 1000, (b - a) * (run.isTrack ? 1 : 0.5));
        const shiftedCum = run.km.map((m) => m - a);
        const markSet = new Set<number>(run.km);
        for (let s = 0; s <= 12; s++) markSet.add(atEnd ? b - (far * s) / 12 : a + (far * s) / 12);
        const marks = [...markSet].sort((u, v) => u - v);
        run.pts = marks.map((m) => {
          const x = Math.max(0, 1 - (atEnd ? b - m : m - a) / far);
          const w = x * x * (3 - 2 * x);
          return offset(pointAtKm(run.pts, shiftedCum, m - a), bx * w, by * w);
        });
        run.km = marks;
      };
      bend(ra, ox * share, oy * share, true);
      bend(rb, -ox * (1 - share), -oy * (1 - share), false);
    }

    const pts: LngLat[] = [];
    const cum: number[] = [];
    for (const r of runs) {
      for (let i = 0; i < r.pts.length; i++) {
        pts.push(r.pts[i]);
        cum.push(r.km[i]);
      }
    }
    const tunnel = new Uint8Array(pts.length);
    let anyLvl = false;
    for (let i = 0; i < pts.length; i++) {
      const idx = clamp(Math.round((cum[i] * 1000) / step), 0, lookLvl.length - 1);
      tunnel[i] = lookLvl[idx];
      if (tunnel[i]) anyLvl = true;
    }
    return { pts, cum, tunnel: anyLvl ? tunnel : null };
  }

  // MARK: Beyond a way's end

  private under(line: LngLat[]): RailPlace | null {
    const plane = this.makePlane(line[line.length - 1]);
    const last: V2[] = [];
    let metres = 0;
    for (let i = line.length - 1; i >= 0; i--) {
      const q = plane.ll(line[i]);
      if (last.length) {
        const prev = last[last.length - 1];
        metres += Math.hypot(q[0] - prev[0], q[1] - prev[1]);
      }
      last.push(q);
      if (metres > 850) break;
    }
    const way = new LocalWay(last);
    const here = (d: number): RailPlace[] => {
      const to = way.toward(d);
      return this.tracks
        .places(plane.back(way.at(d)), 3)
        .filter(
          (p) =>
            (this.tracks.kindOf(p.line) & RAIL_KIND.FUNICULAR) === 0 &&
            Math.abs(p.towardX * to[0] + p.towardY * to[1]) > 0.97,
        );
    };
    const step = 40;
    const all: RailPlace[][] = [here(0)];
    if (!all[0].length) return null;
    while (all.length * step < Math.min(way.length, 800)) {
      const tail = all[all.length - 1];
      if (tail.length && !tail.some((p) => Math.abs(this.sea(p) - this.sea(tail[0])) > 4)) break;
      all.push(here(all.length * step));
    }
    let high: number | null = null;
    for (let i = all.length - 1; i >= 0; i--) {
      const some = all[i];
      if (!some.length) continue;
      if (high === null) {
        high = this.sea(some[0]);
      } else {
        let best = some[0];
        let bestD = Math.abs(this.sea(best) - high);
        for (let j = 1; j < some.length; j++) {
          const d = Math.abs(this.sea(some[j]) - high);
          if (d < bestD) {
            best = some[j];
            bestD = d;
          }
        }
        high = this.sea(best);
      }
    }
    return all[0].find((p) => high === null || Math.abs(this.sea(p) - high) < 4) ?? null;
  }

  /** Surveyed track beyond `line`'s last point (up to 210 m), straightest at switches, stopping at buffers. */
  beyond(line: LngLat[]): { pts: LngLat[]; ends: number | null } {
    const tail: LngLat[] = [];
    let metres = 0;
    for (let i = line.length - 1; i >= 0; i--) {
      if (tail.length) metres += distM(tail[tail.length - 1], line[i]);
      tail.push(line[i]);
      if (metres > 30) break;
    }
    if (!tail.length || !(metres > 1)) return { pts: line, ends: null };
    const zero = tail[0];
    const plane = this.makePlane(zero);
    const t0 = new LocalWay(tail.map((c) => plane.ll(c))).toward(0);
    const into: V2 = [-t0[0], -t0[1]];
    const straight: LngLat[] = [zero, plane.back([into[0] * 10, into[1] * 10])];
    const p = this.under(line);
    if (!p) return { pts: straight, ends: null };

    let curLine = p.line;
    let curBack = p.towardX * into[0] + p.towardY * into[1] < 0;
    let own = this.shape(curLine, curBack, plane);
    const k = curBack ? own.length - 1 - p.point : p.point + 1;
    const pXY = plane.ll(this.place(p));
    const beside: V2 = [-pXY[0], -pXY[1]];
    const out: V2[] = [pXY, ...own.slice(k)];
    const seen = new Set<number>([p.line]);
    let isEnd = false;

    const totalLen = () => {
      let s = 0;
      for (let i = 1; i < out.length; i++) s += Math.hypot(out[i][0] - out[i - 1][0], out[i][1] - out[i - 1][1]);
      return s;
    };

    while (totalLen() < HALF) {
      const ownWay = new LocalWay(own);
      const end = own[own.length - 1];
      const backPt = ownWay.at(Math.max(0, ownWay.length - 20));
      const tx = end[0] - backPt[0];
      const ty = end[1] - backPt[1];
      const tl = Math.hypot(tx, ty) || 1;
      const ux = tx / tl;
      const uy = ty / tl;

      const cands = this.afterStep(curLine, curBack, plane).filter((o) => !seen.has(o.key >> 1));
      if (!cands.length) {
        const s0 = this.tracks.starts[curLine];
        const s1 = this.tracks.starts[curLine + 1];
        const high = this.tracks.zs[curBack ? s0 : s1 - 1] / 20;
        const endLL = plane.back(end);
        const hasOther = this.tracks
          .places(endLL, 2)
          .some((q) => !seen.has(q.line) && Math.abs(this.sea(q) - high) < 5);
        isEnd = !hasOther && !ABROAD.some((a) => distM(a, endLL) < 100);
        break;
      }
      let best = cands[0];
      let bestTurn = -Infinity;
      for (const c of cands) {
        const w = new LocalWay(c.shape);
        const farPt = w.at(40);
        const dx = farPt[0] - c.shape[0][0];
        const dy = farPt[1] - c.shape[0][1];
        const dl = Math.hypot(dx, dy) || 1;
        const turn = (ux * dx + uy * dy) / dl;
        if (turn > bestTurn) {
          bestTurn = turn;
          best = c;
        }
      }
      curLine = best.key >> 1;
      curBack = (best.key & 1) !== 0;
      own = best.shape;
      seen.add(curLine);
      for (let i = 1; i < own.length; i++) out.push(own[i]);
    }

    const way = new LocalWay(out);
    const ends = isEnd && way.length < HALF ? way.length : null;
    if (!(way.length > 1)) return { pts: straight, ends };
    const to = Math.min(way.length, HALF);
    const n = Math.ceil(to / 10);
    const pts = new Array<LngLat>(n + 1);
    for (let i = 0; i <= n; i++) {
      const d = (to * i) / n;
      const x = Math.max(0, 1 - d / 40);
      const w = x * x * (3 - 2 * x);
      const q = way.at(d);
      pts[i] = plane.back([q[0] + beside[0] * w, q[1] + beside[1] * w]);
    }
    return { pts, ends };
  }

  // MARK: Platform tracks

  track(stop: LngLat, parts: TrackPart[], side = 0): PlatformTrack | null {
    interface Known {
      way: LocalWay;
      part: TrackPart;
      room: number;
    }
    const plane = this.makePlane(stop);
    const ways: Known[] = [];
    for (const p of parts) {
      if (p.pts.length <= 1 || p.before >= NEAREST) continue;
      const cumM = p.cum.map((v) => v * 1000);
      const total = cumM[cumM.length - 1];
      if (!(total > 150 && total < 400_000)) continue;
      const n = Math.min(cumM.length, segAt(cumM, FARTHEST + 100) + 1);
      const pts = p.pts.slice(0, n).map((c) => plane.ll(c));
      ways.push({ way: new LocalWay(pts, cumM.slice(0, n)), part: p, room: TrackNet.room(total, p.before, p.beyond) });
    }
    if (!ways.length) return null;

    const isAlong = (p: RailPlace) =>
      ways.some((w) => {
        const t0 = w.way.toward(0);
        return Math.abs(p.towardX * t0[0] + p.towardY * t0[1]) > 0.7;
      });
    const near = this.tracks
      .places(stop, EDGE)
      .filter((p) => (this.tracks.kindOf(p.line) & RAIL_KIND.FUNICULAR) === 0 && isAlong(p));

    // Known platform-to-track overrides nearest
    const toldIds = this.platforms?.get(stop) ?? [];
    let own: RailPlace | null = null;
    if (toldIds.length) {
      const targetId = toldIds[Math.min(side, toldIds.length - 1)];
      const localLine = this.tracks.indexOfLineId(targetId);
      if (localLine >= 0) {
        own = this.tracks.places(stop, 30).find((p) => p.line === localLine && isAlong(p)) ?? null;
      }
    }
    const first = own ?? near[0];
    if (!first) return null;

    const all: RailPlace[] = own ? [own] : [];
    if (!own) {
      for (const p of near) {
        if (p.away >= first.away + CLEAR) continue;
        if (all.some((q) => distM(this.place(q), this.place(p)) < 1 && Math.abs(this.sea(q) - this.sea(p)) < 3))
          continue;
        all.push(p);
      }
    }

    const isOn = (p: RailPlace, w: Known) => w.part.before <= 0 && w.way.away(plane.ll(this.place(p))) < SAME;

    const usual: number[] = [];
    for (const w of ways) {
      if (w.part.before <= 0) {
        for (const p of this.tracks.places(plane.back(w.way.at(0)), SAME)) usual.push(this.sea(p));
      }
    }
    const level = all.filter((p) => usual.some((h) => Math.abs(h - this.sea(p)) < 4));
    const groups = !level.length || level.length === all.length ? [all] : [level, all];

    for (const some of groups) {
      const can: PlatformTrack[] = [];
      for (const p of some) {
        const to = ways.filter((w) => !isOn(p, w));
        const t: PlatformTrack = { place: p, at: this.place(p), into: null, out: null };
        let isLed = true;
        for (const w of to) {
          const l = this.begin(w.way, p, w.part.before, w.room, plane);
          if (!l) {
            isLed = false;
            break;
          }
          if (w.part.isInto) t.into = l;
          else t.out = l;
        }
        if (!isLed) continue;
        if (!to.length) return null;
        can.push(t);
      }
      if (!can.length) continue;
      const one = can[0];
      if (can.length > 1 && can[1].place.away < one.place.away + SURE) return null;
      for (const w of ways) {
        if (!isOn(one.place, w)) continue;
        const l = this.begin(w.way, one.place, w.part.before, w.room, plane);
        if (w.part.isInto) one.into = l;
        else one.out = l;
      }
      return one;
    }
    return null;
  }

  private begin(way: LocalWay, a: RailPlace, before: number, room: number, plane: Plane): TrackLead | null {
    const placeXY = plane.ll(this.place(a));
    const high = this.sea(a);
    const w0 = way.at(0);
    if (before <= 0 && Math.hypot(placeXY[0] - w0[0], placeXY[1] - w0[1]) >= 60) return null;
    const tried: number[] = [];
    for (const mult of [1, 0.7, 1.3, 0.45]) {
      const d = Math.min(room, mult * REACH - before);
      if (!(d > 100) || tried.includes(d)) continue;
      tried.push(d);
      const into = way.toward(d);
      const at = way.at(d);
      const whole = before + d;
      const there = this.tracks
        .places(plane.back(at), 3)
        .filter((p) => Math.abs(p.towardX * into[0] + p.towardY * into[1]) > 0.97);
      if (!there.length) continue;
      const first = there[0];
      const over = there.find((p) => Math.abs(this.sea(p) - this.sea(first)) > 4);
      const aims = over ? [first, over] : [first];
      aims.sort((u, v) => Math.abs(this.sea(u) - high) - Math.abs(this.sea(v) - high));

      let off: V2;
      if (before > 0) {
        const dx = at[0] - placeXY[0];
        const dy = at[1] - placeXY[1];
        const dl = Math.hypot(dx, dy) || 1;
        off = [dx / dl, dy / dl];
      } else {
        off = way.toward(0);
      }

      let r: V2[] | null = null;
      for (const b of aims) {
        r = this.route(a, off, b, into, way, whole * 1.08 + 30, plane);
        if (r) break;
      }
      if (!r) continue;
      const p = new LocalWay(r);
      if (!(p.length > whole * 0.92 - 30)) continue;

      const lastPt = p.pts[p.pts.length - 1];
      const bx = at[0] - lastPt[0];
      const by = at[1] - lastPt[1];
      const soft = Math.min(80, p.length / 3);
      const q: V2[] = [];
      for (let k = 0; k + 1 < p.pts.length; k++) {
        const u = p.pts[k];
        const v = p.pts[k + 1];
        q.push(u);
        const seg = p.cum[k + 1] > p.length - soft ? Math.floor(Math.hypot(v[0] - u[0], v[1] - u[1]) / 10) : 0;
        for (let i = 1; i < Math.max(1, seg); i++)
          q.push([u[0] + ((v[0] - u[0]) * i) / seg, u[1] + ((v[1] - u[1]) * i) / seg]);
      }
      q.push(lastPt);
      const c = new LocalWay(q).cum;
      for (let k = 0; k < q.length; k++) {
        const x = clamp((c[k] - p.length + soft) / soft, 0, 1);
        const w = x * x * (3 - 2 * x);
        q[k] = [q[k][0] + bx * w, q[k][1] + by * w];
      }
      if (before <= 0) return { pts: q.map((pt) => plane.back(pt)), metres: d };
      const wq = new LocalWay(q);
      const cut = (before / whole) * wq.length;
      const idx = segAt(wq.cum, cut);
      return { pts: [wq.at(cut), ...q.slice(idx)].map((pt) => plane.back(pt)), metres: d };
    }
    return null;
  }

  /** Replace the ends of `way` with the led platform tracks `from`/`to`, preserving total `cum` length. */
  lay(way: LiveLine, from: PlatformTrack | null, to: PlatformTrack | null): LiveLine | null {
    const a = from?.out ?? null;
    const b = to?.into ?? null;
    const line = way.pts;
    if (line.length <= 1 || (!a && !b)) return null;
    const own = way.cum;
    const totalKm = own[own.length - 1];
    const low = (a?.metres ?? 0) / 1000;
    const high = totalKm - (b?.metres ?? 0) / 1000;
    const least = 0.00005;
    const pts: LngLat[] = [];
    const cum: number[] = [];

    const add = (p: LngLat[], fromKm: number, metres: number) => {
      const c = cumKm(p);
      const len = c[c.length - 1];
      const scale = len > 0 ? metres / 1000 / len : 0;
      for (let i = 0; i < p.length; i++) {
        const v = fromKm + c[i] * scale;
        if (!cum.length || v > cum[cum.length - 1] + least) {
          pts.push(p[i]);
          cum.push(v);
        }
      }
    };

    if (a) add(a.pts, 0, a.metres);
    for (let i = 0; i < line.length; i++) {
      if ((a === null || own[i] > low + least) && (b === null || own[i] < high - least)) {
        pts.push(line[i]);
        cum.push(own[i]);
      }
    }
    if (b) add([...b.pts].reverse(), high, b.metres);
    if (pts.length <= 1) return null;

    // Interpolate tunnel flags onto the new cum parameterization if the original had any
    let tunnel: Uint8Array | null = null;
    if (way.tunnel) {
      tunnel = new Uint8Array(pts.length);
      let any = false;
      for (let i = 0; i < pts.length; i++) {
        const idx = segAt(own, cum[i]);
        tunnel[i] = way.tunnel[idx];
        if (tunnel[i]) any = true;
      }
      if (!any) tunnel = null;
    }
    return { pts, cum, tunnel };
  }

  /** Lay all ways of a rail/tram/metro/rack/funicular vehicle onto surveyed tracks (port of `TrackWays.swift`). */
  layVehicle(v: VehicleTrackInput, matched: TrackMatched, sides: { from: number; to: number }): VehicleTrackOutput {
    const empty: VehicleTrackOutput = { behind: null, way: null, onward: null, point: null };
    if (!TrackNet.lays(v.mode)) return empty;

    const matchWay = (
      w: { text: string; pts: LngLat[]; start: number; end: number } | null | undefined,
      after: { line: LiveLine; end: number } | null,
    ): LiveLine | null => {
      if (!w || w.pts.length < 2) return null;
      if (w.start > 0) return matched.path(w.text, w.pts, v.mode, this, null);
      if (!after) return matched.again(w.text, w.pts, v.mode, this);
      return matched.path(
        w.text,
        w.pts,
        v.mode,
        this,
        after.end >= 1 ? after.line.pts[after.line.pts.length - 1] : null,
      );
    };

    let behindLine = matchWay(v.behind, null);
    let nowLine = v.standing
      ? null
      : matchWay(v.way, behindLine && v.behind ? { line: behindLine, end: v.behind.end } : null);
    const prevForOnward = v.standing
      ? behindLine && v.behind
        ? { line: behindLine, end: v.behind.end }
        : null
      : nowLine && v.way
        ? { line: nowLine, end: v.way.end }
        : null;
    let nextLine = matchWay(v.onward?.way, prevForOnward);

    const reaching = (line: LiveLine | null): LaidBeyond | null => {
      if (!line || line.pts.length < 2) return null;
      const start = this.beyond([...line.pts].reverse());
      const end = this.beyond(line.pts);
      return {
        start: [...start.pts].reverse(),
        end: end.pts,
        before: start.ends,
        after: end.ends,
      };
    };

    if (v.mode !== Mode.RAIL) {
      let pt: LngLat | null = null;
      if (v.standing && v.point) {
        const cand =
          (v.behind && v.behind.end >= 1 && behindLine ? behindLine.pts[behindLine.pts.length - 1] : null) ??
          (v.onward?.way && v.onward.way.start <= 0 && nextLine ? nextLine.pts[0] : null);
        if (cand && distM(cand, v.from) < 60) pt = cand;
      }
      const needBeyond = v.mode !== Mode.FUNICULAR;
      const wrap = (l: LiveLine | null): LaidWayOutput | null =>
        l
          ? {
              pts: l.pts,
              cum: l.cum,
              tunnel: l.tunnel ?? null,
              sideFrom: null,
              sideTo: null,
              beyond: needBeyond ? reaching(l) : null,
            }
          : null;
      return { behind: wrap(behindLine), way: wrap(nowLine), onward: wrap(nextLine), point: pt };
    }

    interface Read {
      line: LiveLine;
      before: number;
      after: number;
    }
    const read = (w: { start: number; end: number } | null | undefined, line: LiveLine | null): Read | null => {
      if (!w || !line || !(w.end > w.start)) return null;
      const whole = (line.cum[line.cum.length - 1] * 1000) / (w.end - w.start);
      return { line, before: w.start * whole, after: (1 - w.end) * whole };
    };
    const rBehind = read(v.behind, behindLine);
    const rNow = v.standing ? null : read(v.way, nowLine);
    const rNext = read(v.onward?.way, nextLine);

    const makePart = (r: Read, isInto: boolean): TrackPart =>
      isInto
        ? {
            pts: [...r.line.pts].reverse(),
            cum: [...r.line.cum].reverse().map((c) => r.line.cum[r.line.cum.length - 1] - c),
            before: r.after,
            beyond: r.before,
            isInto: true,
          }
        : {
            pts: r.line.pts,
            cum: r.line.cum,
            before: r.before,
            beyond: r.after,
            isInto: false,
          };

    const resolveStop = (stop: LngLat, a: Read | null, b: Read | null, side: number): PlatformTrack | null => {
      const parts: TrackPart[] = [];
      if (a) parts.push(makePart(a, true));
      if (b) parts.push(makePart(b, false));
      return parts.length ? this.track(stop, parts, side) : null;
    };

    const fromTrack = resolveStop(v.from, rBehind, v.standing ? rNext : rNow, sides.from);
    const toTrack = v.standing ? fromTrack : resolveStop(v.to, rNow, rNext, sides.to);

    const apply = (r: Read | null, a: PlatformTrack | null, b: PlatformTrack | null): LaidWayOutput | null => {
      if (!r) return null;
      const led = this.lay(r.line, a, b);
      const line = led ?? r.line;
      return {
        pts: line.pts,
        cum: line.cum,
        tunnel: line.tunnel ?? null,
        sideFrom: led && a ? a.at : null,
        sideTo: led && b ? b.at : null,
        beyond: reaching(line),
      };
    };

    return {
      behind: apply(rBehind, null, fromTrack),
      way: apply(rNow, fromTrack, toTrack),
      onward: apply(rNext, toTrack, null),
      point: v.standing && fromTrack ? fromTrack.at : null,
    };
  }
}
