import { distM, localFrame, offset } from './geo.ts';

export interface Fix {
  ll: LngLat;
  acc: number;
  t: number;
  speed?: number | null;
  course?: number | null;
  simulated?: boolean;
}

interface GpsEstimate { ll: LngLat; acc: number; t: number; taken: boolean; raw: boolean }

export const GPS_FILTER = {
  GOOD_M: 20, FLOOR: 0.6, MIN_M: 8, WANDER: 3, SPEED_K: 2,
  GATE: 3, OUT_M: 30, AGREE_MS: 2000, AGREE_ACC: 150, GAP_MS: 30000,
};

const SPEED_MS = 12000;

export class GpsFilter {
  private p: LngLat | null = null;
  private s = 0;
  private t = 0;
  private speed = 0;
  private out: Fix[] = [];
  private recent: Fix[] = [];
  private anchor: { acc: number; t: number } | null = null;

  reset() { this.p = null; this.out = []; this.speed = 0; this.recent = []; this.anchor = null; }

  update(f: Fix): GpsEstimate {
    const F = GPS_FILTER, acc = Math.max(1, f.acc || 0), dt = (f.t - this.t) / 1000;
    if (!this.p || dt > F.GAP_MS / 1000 || dt < 0) { this.speed = 0; this.recent = []; return this.take(f, acc); }
    if (acc <= F.GOOD_M) return this.take(f, acc);
    const sp = Math.hypot(this.s, (F.WANDER + F.SPEED_K * this.speed) * dt);
    if (distM(this.p, f.ll) > F.GATE * Math.hypot(sp, acc) + F.OUT_M) {
      this.out = [...this.out.filter((o) => o.t < f.t && distM(o.ll, f.ll) <= o.acc + acc + F.OUT_M), f];
      const first = this.out[0];
      const agreed = this.out.length >= 3 || (this.out.length >= 2 && f.t - first.t >= F.AGREE_MS && first.acc <= F.AGREE_ACC && acc <= F.AGREE_ACC);
      return agreed ? this.take(f, acc) : { ll: this.p, acc: this.s, t: this.t, taken: false, raw: false };
    }
    this.out = [];
    const w = (sp * sp) / (sp * sp + acc * acc);
    const [de, dn] = localFrame(this.p).toXY(f.ll);
    const ll = offset(this.p, w * de, w * dn);
    const a = this.anchor, anchored = a ? a.acc + (F.WANDER + F.SPEED_K * this.speed) * (f.t - a.t) / 1000 : Infinity;
    const s = Math.max(Math.sqrt(w) * acc, Math.min(F.FLOOR * acc, anchored), F.MIN_M);
    this.p = ll; this.s = s; this.t = f.t;
    this.noteSpeed(f);
    return { ll, acc: s, t: f.t, taken: true, raw: false };
  }

  private take(f: Fix, acc: number): GpsEstimate {
    this.p = f.ll; this.s = acc; this.t = f.t; this.out = [];
    this.anchor = acc <= GPS_FILTER.GOOD_M ? { acc, t: f.t } : null;
    this.noteSpeed(f);
    return { ll: f.ll, acc, t: f.t, taken: true, raw: true };
  }

  private noteSpeed(f: Fix) {
    this.recent = [...this.recent.filter((r) => r.t > f.t - SPEED_MS && r.t < f.t), f];
    const v = speedOf(this.recent);
    if (v != null) this.speed += (Math.min(v, 70) - this.speed) * 0.5;
  }
}

export function speedOf(r: readonly Fix[]): number | null {
  const n = r.length, f = r[n - 1];
  if (!f) return null;
  if (f.speed != null && Number.isFinite(f.speed) && f.speed >= 0) return f.speed;
  const T = (f.t - r[0].t) / 1000;
  if (n >= 4 && T >= 3) {
    const t0 = r[0].t, ts = r.map((x) => (x.t - t0) / 1000), frame = localFrame(r[0].ll), xy = r.map((x) => frame.toXY(x.ll));
    const mt = ts.reduce((a, b) => a + b, 0) / n, stt = ts.reduce((a, t) => a + (t - mt) ** 2, 0);
    const slope = (k: 0 | 1) => {
      const m = xy.reduce((a, p) => a + p[k], 0) / n;
      return ts.reduce((a, t, i) => a + (t - mt) * (xy[i][k] - m), 0) / stt;
    };
    const acc = r.reduce((a, x) => a + x.acc, 0) / n;
    return Math.max(0, Math.hypot(slope(0), slope(1)) - 0.8 * acc / Math.sqrt(stt));
  }
  if (n >= 2 && T >= 1) {
    const a = r[n - 2];
    return Math.max(0, distM(a.ll, f.ll) - a.acc - f.acc) / ((f.t - a.t) / 1000);
  }
  return null;
}
