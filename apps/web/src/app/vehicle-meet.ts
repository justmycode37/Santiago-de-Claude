// Vehicles out of each other's way, as in the iPhone app (VehicleLayout.swift, "Out of each other's way"): looked at along the ways they really take, round curves, over switches and crossings.
// Of two in the same place the later one waits; two that come towards each other on one line each keep to their side; what of a long train would still lie in another is not shown.
import { clamp, cumKm, kxAt, M_PER_DEG, pointAtKm } from '../geo.ts';
import { Mode } from '../kante-api.ts';
import {
  KANTE_LIVE,
  VehicleLayout,
  lengthOf,
  type KanteShownVehicle,
  type LayoutVehicle,
  type Make,
  type Placed,
} from '../live.ts';
import { Track, type Contact } from './vehicle-track.ts';

type Item<V extends LayoutVehicle> = {
  i: number;
  k: string;
  v: V;
  s: KanteShownVehicle<V>;
  make: Make;
  len: number;
  inset: number;
  near: boolean;
};
type Held = { back: number; u: number; inset: number; aside: number };
type Cut = { rear: number; front: number; at: number };
const ROOM_M = 3,
  MOVE_UP = 6,
  GLIDE_UP_S = 3,
  LOOK_M = 400,
  BRAKE = 1.2,
  ACCEL = 1.2;
/** How often is looked who is in whose way (s), how fast one gives way to the side (m/s), how far at most (m), and how long a train stays cut (s). */
const LOOK_S = 0.1,
  GIVE_WAY = 0.8,
  ASIDE_M = 1.8,
  CUT_S = 3;
const kindOf = (make: Make, mode: Mode | undefined) =>
  make.road ? 1 : mode === Mode.RAIL ? 2 : mode === Mode.TRAM ? 3 : 4 + (mode ?? 0);
function moved([x, y]: LngLat, q: LngLat, right: number): LngLat {
  const kx = kxAt(y),
    dx = (q[0] - x) * kx,
    dy = (q[1] - y) * M_PER_DEG,
    l = Math.max(Math.hypot(dx, dy), 0.01);
  return [x + ((dy / l) * right) / kx, y - ((dx / l) * right) / M_PER_DEG];
}
export class MeetingLayout<V extends LayoutVehicle> extends VehicleLayout<V> {
  private lies = new Map<string, Held>();
  /** Of two on one track, the one in front. */
  private fronts = new Map<string, string>();
  private waits = new Map<string, { room: number; u: number; front: string }>();
  private asides = new Map<string, number>();
  private cuts = new Map<string, Cut>();
  /** How far back those start that have just come into view. */
  private fresh = new Map<string, number>();
  private placedAt = NaN;
  private metAt = -Infinity;
  private short = new WeakMap<Make, Map<number, Make>>();
  constructor(was?: VehicleLayout<V>) {
    super();
    if (was) for (const [k, s] of was.shown) this.shown.set(k, s);
  }
  override forget(keep: Set<string>) {
    super.forget(keep);
    for (const k of this.lies.keys()) if (!keep.has(k)) this.lies.delete(k);
  }
  override place(
    list: V[],
    ms: number,
    drawn: (p: LngLat, v: V, make: Make, reachM: number) => boolean | 'near',
  ): Placed<V>[] {
    const clock = ms / 1000,
      dt = Number.isFinite(this.placedAt) ? clamp(clock - this.placedAt, 0, 1) : 0,
      items: Item<V>[] = [];
    this.placedAt = clock;
    list.forEach((v, i) => {
      const k = VehicleLayout.key(v),
        s = this.shown.get(k),
        make = s && this.makes(v, s.ll),
        len = make ? lengthOf(make) : 0,
        d = s && make && drawn(s.ll, v, make, len / 2 + 10);
      if (s && make && d)
        items.push({
          i,
          k,
          v,
          s,
          make,
          len,
          inset: k === this.ownKey ? 0 : KANTE_LIVE.stopInset(s.rec, s.f, len),
          near: d === 'near',
        });
    });
    if (clock - this.metAt >= LOOK_S || clock < this.metAt || items.some((P) => !this.lies.has(P.k)))
      this.meet(items, clock);
    const was = this.lies;
    this.lies = new Map();
    return items.flatMap<Placed<V>>((P) => {
      const h = was.get(P.k),
        wait = this.waits.get(P.k);
      let back = this.fresh.get(P.k) ?? 0,
        u = P.s.v || 0;
      if (h) {
        const r = wait?.room ?? Infinity,
          ahead = wait?.u ?? 0,
          gone = Math.max(0, u * dt + h.inset - P.inset),
          v = dt > 0 ? gone / dt : u;
        const free = !Number.isFinite(r)
          ? Infinity
          : r < 0
            ? 0
            : ahead + Math.sqrt(2 * BRAKE * 0.8 * Math.max(0, r - 0.5));
        u = Math.max(
          0,
          h.u + clamp(Math.min(v + Math.min(MOVE_UP, h.back / GLIDE_UP_S), free) - h.u, -BRAKE * 2 * dt, ACCEL * dt),
        );
        const left = h.back + gone - u * dt;
        back = Math.max(0, left);
        if (left <= 0) u = v;
        if (wait) wait.room += (ahead - u) * dt;
      }
      // (where the phone has it is where it is)
      if (P.k === this.ownKey) [back, u] = [0, P.s.v || 0];
      const want = this.asides.get(P.k) ?? 0,
        before = h?.aside ?? want,
        aside = before + clamp(want - before, -GIVE_WAY * dt, GIVE_WAY * dt);
      this.lies.set(P.k, { back, u, inset: P.inset, aside });
      return P.near ? [] : [this.lay(P, back > 0.01 ? back : 0, aside, u)];
    });
  }
  private lay(P: Item<V>, back: number, aside: number, u: number): Placed<V> {
    const { i, k, v, s, make, len } = P,
      body = KANTE_LIVE.bodyAt(s.rec, s.f, len, s.prev, back);
    if (!body || body.length < 2) return { i, k, v, s, make, cars: null, tunnel: [], u };
    const cum = cumKm(body),
      scale = cum[cum.length - 1] / len || 0.001,
      n = make.parts.length,
      cut = this.cuts.get(k),
      ends: number[] = [],
      cars: [LngLat, LngLat][] = [];
    // (two are left: a train there is one)
    const part = len / n,
      from = cut ? Math.min(Math.ceil(cut.rear / part), Math.max(0, n - 2)) : 0,
      to = cut ? Math.max(n - Math.ceil(cut.front / part), Math.min(from + 2, n)) : n;
    for (let at = 0, c = 0; c < n; at += make.parts[c++] + make.gap)
      if (c >= from && c < to) {
        const end = at + make.parts[c],
          p = pointAtKm(body, cum, at * scale),
          q = pointAtKm(body, cum, end * scale);
        cars.push(Math.abs(aside) > 0.01 ? [moved(p, q, aside), moved(q, p, -aside)] : [p, q]);
        ends.push(at, end);
      }
    const tunnel = KANTE_LIVE.bodyTunnels(
        s.rec,
        s.f,
        len,
        s.prev,
        back,
        cars.map((_, c) => (ends[2 * c] + ends[2 * c + 1]) / 2),
      ),
      spots = this.depths ? KANTE_LIVE.bodyDepths(s.rec, s.f, len, s.prev, back, ends) : null;
    return {
      i,
      k,
      v,
      s,
      make: to - from < n ? this.shorter(make, from, to) : make,
      cars,
      tunnel,
      u,
      ends: spots?.some(Boolean) ? spots : null,
    };
  }
  private shorter(make: Make, from: number, to: number): Make {
    const all = this.short.get(make) ?? this.short.set(make, new Map()).get(make)!,
      key = from * 1000 + to;
    return (
      all.get(key) ??
      all
        .set(key, { ...make, parts: make.parts.slice(from, to), looks: make.looks?.slice(from, to), doors: undefined })
        .get(key)!
    );
  }
  private meet(items: Item<V>[], clock: number) {
    this.metAt = clock;
    [this.waits, this.asides, this.fresh] = [new Map(), new Map(), new Map()];
    for (const [k, c] of this.cuts) if (clock - c.at >= CUT_S) this.cuts.delete(k);
    if (!items.length) return;
    const zero = items[0].s.ll,
      kx = kxAt(zero[1]),
      speed = (P: Item<V>) => this.lies.get(P.k)?.u ?? (P.s.v || 0),
      backOf = (P: Item<V>) => this.lies.get(P.k)?.back ?? 0;
    const tracks = items.flatMap((P) => {
      // (a funicular's two cars have a track each in their loop, closer than any others)
      if ((!P.make.rail && !P.make.road) || P.v.line.mode === Mode.FUNICULAR) return [];
      const u = speed(P),
        line = KANTE_LIVE.bodyAt(
          P.s.rec,
          P.s.f,
          P.len,
          P.s.prev,
          backOf(P),
          Math.min(LOOK_M, (u * u) / (2 * BRAKE * 0.8) + 25),
        );
      const track =
        line &&
        Track.of(
          line.map((p) => [(p[0] - zero[0]) * kx, (p[1] - zero[1]) * M_PER_DEG]),
          P.len,
          P.make.width,
        );
      return track ? [{ P, kind: kindOf(P.make, P.v.line.mode), track }] : [];
    });
    const under = ({ P }: (typeof tracks)[number], s: number) =>
      KANTE_LIVE.bodyTunnels(P.s.rec, P.s.f, P.len, P.s.prev, backOf(P), [s])[0];
    const pairs: { rear: string; front: string; gap: number }[] = [],
      kept = new Map<string, string>();
    const wait = (r: Item<V>, f: Item<V>, gap: number, turn: number) => {
      pairs.push({ rear: r.k, front: f.k, gap });
      if (gap - ROOM_M < (this.waits.get(r.k)?.room ?? Infinity))
        this.waits.set(r.k, { room: gap - ROOM_M, u: turn > 0.5 ? speed(f) : 0, front: f.k });
    };
    // What of a long train lies in another is not shown: how many coaches it has is not known anyway.
    const shorten = (...both: [Item<V>, Contact | null][]) => {
      let best: { k: string; rear: number; front: number; share: number } | null = null;
      for (const [P, c] of both)
        if (c && P.v.line.mode === Mode.RAIL && this.lies.has(P.k) && c.from < P.len - 1) {
          const front = P.len - c.from,
            rear = Math.min(c.to, P.len),
            share = Math.min(front, rear) / P.len;
          if (share < (best?.share ?? Infinity))
            best = { k: P.k, share, rear: front <= rear ? 0 : rear, front: front <= rear ? front : 0 };
        }
      if (!best) return;
      const was = this.cuts.get(best.k);
      this.cuts.set(best.k, {
        rear: Math.max(best.rear, was?.rear ?? 0),
        front: Math.max(best.front, was?.front ?? 0),
        at: clock,
      });
    };
    for (const [i, j] of Track.close(tracks)) {
      const m = tracks[i].track.meeting(tracks[j].track),
        c = m?.a ?? m?.b;
      if (!m || !c) continue;
      // (one under the ground and one above it do not meet)
      if (under(tracks[i], m.a?.from ?? m.b?.there ?? 0) !== under(tracks[j], m.a?.there ?? m.b?.from ?? 0)) continue;
      const A = tracks[i].P,
        B = tracks[j].P,
        apart = (A.make.width + B.make.width) / 2 + 0.2;
      // to the side: how far the first has to be to the right or left of the other for all of it to be clear
      const [lo, hi] = m.a || c.turn < 0 ? c.right : [-c.right[1], -c.right[0]],
        toRight = apart + hi,
        toLeft = apart - lo;
      const goesRight = Math.abs(toRight - toLeft) < 0.8 ? A.make.road : toRight < toLeft,
        by = (goesRight ? toRight : -toLeft) / 2;
      if (!c.deep || c.turn < -0.85) {
        if (Math.abs(by) <= ASIDE_M) {
          if (Math.abs(by) > Math.abs(this.asides.get(A.k) ?? 0)) this.asides.set(A.k, by);
          if (Math.abs(by) > Math.abs(this.asides.get(B.k) ?? 0)) this.asides.set(B.k, c.turn < 0 ? by : -by);
        } else if (!m.ahead) shorten([A, m.a], [B, m.b]);
        continue;
      }
      const key = A.k < B.k ? `${A.k}\n${B.k}` : `${B.k}\n${A.k}`,
        x = m.a ? m.a.from - A.len : null,
        y = m.b ? m.b.from - B.len : null;
      let front = x !== null && y === null ? B.k : A.k;
      if (x !== null && y !== null) {
        front =
          this.fronts.get(key) ??
          ((m.ahead && x / Math.max(A.s.v || 0, 1) <= y / Math.max(B.s.v || 0, 1)) || (!m.ahead && x < y) ? A.k : B.k); // (the one that is the shorter way out of it goes back)
        if (!m.ahead && Math.abs(x - y) > (A.len + B.len) / 4) front = x >= y ? B.k : A.k;
      }
      kept.set(key, front);
      if (front === B.k) x !== null && (wait(A, B, x, c.turn), shorten([A, m.a]));
      else if (y !== null) wait(B, A, y, c.turn), shorten([B, m.b]);
    }
    this.fronts = kept;
    // three that wait for each other in a ring: one of them goes
    for (const k of [...this.waits.keys()].sort())
      for (let at = k, n = 0, next: string | undefined; (next = this.waits.get(at)?.front) && n < 6; n++)
        if ((at = next) === k) {
          this.waits.delete(k);
          break;
        }
    // one that comes into view behind another starts behind it
    for (const P of items) if (!this.lies.has(P.k)) this.fresh.set(P.k, 0);
    for (let n = 0; n < 4 && this.fresh.size; n++)
      for (const p of pairs)
        if (this.fresh.has(p.rear))
          this.fresh.set(p.rear, Math.max(this.fresh.get(p.rear)!, ROOM_M - p.gap + (this.fresh.get(p.front) ?? 0)));
  }
}
