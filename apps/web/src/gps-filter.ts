import { distM, localFrame, offset } from './geo.ts';
export interface Fix {
  ll: LngLat;
  acc: number;
  t: number;
  speed?: number | null;
  course?: number | null;
  simulated?: boolean;
}
interface GpsEstimate {
  ll: LngLat;
  acc: number;
  t: number;
  taken: boolean;
  raw: boolean;
}
export const GPS_FILTER = {
  GOOD_M: 20,
  FLOOR: 0.6,
  MIN_M: 8,
  WANDER: 3,
  SPEED_K: 2,
  GATE: 3,
  OUT_M: 30,
  AGREE_MS: 2000,
  AGREE_ACC: 150,
  GAP_MS: 30000,
};
const SPEED_MS = 12000;
export class GpsFilter {
  private st = {
    p: null as LngLat | null,
    s: 0,
    t: 0,
    speed: 0,
    out: [] as Fix[],
    recent: [] as Fix[],
    anchor: null as { acc: number; t: number } | null,
  };
  reset() {
    Object.assign(this.st, { p: null, out: [], speed: 0, recent: [], anchor: null });
  }
  update(f: Fix): GpsEstimate {
    const F = GPS_FILTER,
      st = this.st,
      acc = Math.max(1, f.acc || 0),
      dt = (f.t - st.t) / 1000;
    if (!st.p || dt > F.GAP_MS / 1000 || dt < 0) return this.take(f, acc, true);
    if (acc <= F.GOOD_M) return this.take(f, acc);
    const sp = Math.hypot(st.s, (F.WANDER + F.SPEED_K * st.speed) * dt);
    if (distM(st.p, f.ll) > F.GATE * Math.hypot(sp, acc) + F.OUT_M) {
      st.out = [...st.out.filter((o) => o.t < f.t && distM(o.ll, f.ll) <= o.acc + acc + F.OUT_M), f];
      const first = st.out[0],
        agreed =
          st.out.length >= 3 ||
          (st.out.length >= 2 && f.t - first.t >= F.AGREE_MS && first.acc <= F.AGREE_ACC && acc <= F.AGREE_ACC);
      return agreed ? this.take(f, acc) : { ll: st.p, acc: st.s, t: st.t, taken: false, raw: false };
    }
    const w = (sp * sp) / (sp * sp + acc * acc),
      [de, dn] = localFrame(st.p).toXY(f.ll),
      ll = offset(st.p, w * de, w * dn);
    const a = st.anchor,
      anchored = a ? a.acc + ((F.WANDER + F.SPEED_K * st.speed) * (f.t - a.t)) / 1000 : Infinity;
    const s = Math.max(Math.sqrt(w) * acc, Math.min(F.FLOOR * acc, anchored), F.MIN_M);
    Object.assign(st, { out: [], p: ll, s, t: f.t });
    this.noteSpeed(f);
    return { ll, acc: s, t: f.t, taken: true, raw: false };
  }
  private take(f: Fix, acc: number, reset = false): GpsEstimate {
    Object.assign(this.st, {
      p: f.ll,
      s: acc,
      t: f.t,
      out: [],
      anchor: acc <= GPS_FILTER.GOOD_M ? { acc, t: f.t } : null,
      ...(reset ? { speed: 0, recent: [] } : {}),
    });
    this.noteSpeed(f);
    return { ll: f.ll, acc, t: f.t, taken: true, raw: true };
  }
  private noteSpeed(f: Fix) {
    this.st.recent = [...this.st.recent.filter((r) => r.t > f.t - SPEED_MS && r.t < f.t), f];
    const v = speedOf(this.st.recent);
    if (v != null) this.st.speed += (Math.min(v, 70) - this.st.speed) * 0.5;
  }
}
export function speedOf(r: readonly Fix[]): number | null {
  const n = r.length,
    f = r[n - 1];
  if (!f) return null;
  if (f.speed != null && Number.isFinite(f.speed) && f.speed >= 0) return f.speed;
  const T = (f.t - r[0].t) / 1000;
  if (n >= 4 && T >= 3) {
    const t0 = r[0].t,
      ts = r.map((x) => (x.t - t0) / 1000),
      frame = localFrame(r[0].ll),
      xy = r.map((x) => frame.toXY(x.ll));
    const mt = ts.reduce((a, b) => a + b, 0) / n,
      stt = ts.reduce((a, t) => a + (t - mt) ** 2, 0);
    const slope = (k: 0 | 1, m = xy.reduce((a, p) => a + p[k], 0) / n) =>
      ts.reduce((a, t, i) => a + (t - mt) * (xy[i][k] - m), 0) / stt;
    return Math.max(
      0,
      Math.hypot(slope(0), slope(1)) - (0.8 * (r.reduce((a, x) => a + x.acc, 0) / n)) / Math.sqrt(stt),
    );
  }
  // Two providers can report milliseconds apart: measure from a fix at least a second older, not simply the last one.
  const a = r.findLast((x) => f.t - x.t >= 1000);
  return a ? Math.max(0, distM(a.ll, f.ll) - a.acc - f.acc) / ((f.t - a.t) / 1000) : null;
}
