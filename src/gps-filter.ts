// ---- Your position from the GPS fixes, steadier where they are coarse (location.ts) ----
// A fix as precise as GOOD_M or better is taken as it is: where it says you are, you are (where it came from, a jump
// or a stray fix, is for tracking.ts to weigh, as it always was). A coarser one (GPS in a street canyon, inside a
// train or a building, a fix from the mobile network) is blended with where you were: the coarser it is next to how
// sure that still is, the less it moves you. How sure where you were is fades with the time since and with how fast
// you were going (a coarse fix on a moving train counts for more than one while you stand), and how sure the result
// is follows: never surer than FLOOR of the fix's own accuracy (the errors of fixes one after the other are much
// alike, they do not average out), unless a precise fix not long before made it so. Nothing is carried on by a speed: a turn, a stop at a station are
// never overshot.
// A coarse fix far further off than both accuracies allow is left out, unless more fixes agree with it: two taken at
// least AGREE_MS apart and both as precise as AGREE_ACC, or three of any precision. After a gap without fixes you are
// where the next one says. Pure: tools/test_gps_filter.mts tests it.
//
// Also here: the one GPS fix type of the page (Fix: location.ts hands every fix on as one), and how fast the fixes
// say you go (speedOf()).

/** One GPS fix, as location.ts hands it on (onFix()). */
export interface Fix {
  ll: LngLat;
  /** How accurate it is (m). */
  acc: number;
  /** When it was taken (ms, the phone's clock). */
  t: number;
  /** The speed the phone gives with it (m/s), if any. */
  speed?: number | null;
  /** The course the phone gives with it (deg clockwise from true north), if any. */
  course?: number | null;
  /** A made-up position (a walk of the developer options), not the phone's. */
  simulated?: boolean;
}
/** What the filter makes of it: where you are, how sure (m), as of when; taken: this fix counted (false: left out);
 *  raw: it is the fix as it came. */
interface GpsEstimate { ll: LngLat; acc: number; t: number; taken: boolean; raw: boolean }

export const GPS_FILTER = {
  /** As precise as this (m), a fix is taken as it is. */
  GOOD_M: 20,
  /** How sure a blended position is: at least this share of the fix's accuracy (where it decides), and this many m. */
  FLOOR: 0.6,
  MIN_M: 8,
  /** How far you can have gone each second without it showing in your speed (m/s): walking off, turning a corner. */
  WANDER: 3,
  /** …and how much of your speed counts towards that (nothing is carried on by it: how sure it is fades faster). */
  SPEED_K: 2,
  /** A coarse fix further off than this many times the two accuracies together, plus OUT_M, is left out... */
  GATE: 3,
  OUT_M: 30,
  /** ...unless others agree with it (each within both their accuracies and OUT_M of it): one taken AGREE_MS later,
   *  both as precise as AGREE_ACC (m), or two more of any precision. */
  AGREE_MS: 2000,
  AGREE_ACC: 150,
  /** After this long without a fix (ms), the next one is where you are. */
  GAP_MS: 30000,
};

const KY = 111195;
const kx = (lat: number) => KY * Math.cos(lat * Math.PI / 180);
/** Metres east and north from a to b. */
function en(a: LngLat, b: LngLat): [number, number] { return [(b[0] - a[0]) * kx(a[1]), (b[1] - a[1]) * KY]; }
function move(a: LngLat, e: number, n: number): LngLat { return [a[0] + e / kx(a[1]), a[1] + n / KY]; }
const dist = (a: LngLat, b: LngLat) => Math.hypot(...en(a, b));
/** How long back (ms) the fixes are looked at for how fast you go. */
const SPEED_MS = 12000;

/** The filter, one per position source. */
export class GpsFilter {
  private p: LngLat | null = null;
  private s = 0; // how sure the position is (m)
  private t = 0;
  private speed = 0; // m/s, as last known
  private out: Fix[] = []; // coarse fixes left out, oldest first, that agree with each other
  private recent: Fix[] = []; // the fixes of the last SPEED_MS taken, for how fast you go
  private anchor: { acc: number; t: number } | null = null; // the last precise fix taken

  /** Forget everything (another source of fixes: a walk of the developer options, or back from one). */
  reset() { this.p = null; this.out = []; this.speed = 0; this.recent = []; this.anchor = null; }

  update(f: Fix): GpsEstimate {
    const F = GPS_FILTER, acc = Math.max(1, f.acc || 0);
    const dt = (f.t - this.t) / 1000;
    // (afresh: nothing of before holds, how fast you went neither)
    if (!this.p || dt > F.GAP_MS / 1000 || dt < 0) { this.speed = 0; this.recent = []; return this.take(f, acc); }
    if (acc <= F.GOOD_M) return this.take(f, acc);
    // how sure where you were still is: less with the time since, more so at speed
    const sp = Math.hypot(this.s, (F.WANDER + F.SPEED_K * this.speed) * dt);
    const off = dist(this.p, f.ll);
    if (off > F.GATE * Math.hypot(sp, acc) + F.OUT_M) {
      const near = (a: Fix) => dist(a.ll, f.ll) <= a.acc + acc + F.OUT_M;
      this.out = [...this.out.filter((o) => o.t < f.t && near(o)), f];
      const first = this.out[0];
      const agreed = this.out.length >= 3 || (this.out.length >= 2 && f.t - first.t >= F.AGREE_MS && first.acc <= F.AGREE_ACC && acc <= F.AGREE_ACC);
      if (agreed) return this.take(f, acc);
      return { ll: this.p, acc: this.s, t: this.t, taken: false, raw: false };
    }
    this.out = [];
    // blended: as far towards the fix as how sure each is. Never surer than FLOOR of its accuracy, unless a precise fix
    // not long ago made it so (as sure as that one, less what you can have gone since)
    const w = (sp * sp) / (sp * sp + acc * acc);
    const [de, dn] = en(this.p, f.ll);
    const ll = move(this.p, w * de, w * dn);
    const a = this.anchor, anchored = a ? a.acc + (F.WANDER + F.SPEED_K * this.speed) * (f.t - a.t) / 1000 : Infinity;
    const s = Math.max(Math.sqrt(w) * acc, Math.min(F.FLOOR * acc, anchored), F.MIN_M);
    this.p = ll; this.s = s; this.t = f.t;
    this.noteSpeed(f);
    return { ll, acc: s, t: f.t, taken: true, raw: false };
  }

  // Where you are is where the fix says
  private take(f: Fix, acc: number): GpsEstimate {
    this.p = f.ll; this.s = acc; this.t = f.t; this.out = [];
    this.anchor = acc <= GPS_FILTER.GOOD_M ? { acc, t: f.t } : null;
    this.noteSpeed(f);
    return { ll: f.ll, acc, t: f.t, taken: true, raw: true };
  }
  // How fast you go (speedOf() over the fixes taken in the last SPEED_MS), eased so that one fix does not swing it
  private noteSpeed(f: Fix) {
    this.recent = [...this.recent.filter((r) => r.t > f.t - SPEED_MS && r.t < f.t), f];
    const v = speedOf(this.recent);
    if (v == null) return;
    this.speed += (Math.min(v, 70) - this.speed) * 0.5;
  }
}

/** How fast you go (m/s), from fixes (oldest first, the newest last, as far back as the caller wants them to count):
 *  the phone's own speed with the newest where it gives one, else the straight line that fits the fixes best (its
 *  slope, less what their scatter alone could make of it: standing is no speed), with fewer than 4 fixes over 3 s
 *  the way from the one before the newest (less both accuracies); null: too few fixes to tell. */
export function speedOf(r: readonly Fix[]): number | null {
  const n = r.length, f = r[n - 1];
  if (!f) return null;
  if (f.speed != null && Number.isFinite(f.speed) && f.speed >= 0) return f.speed;
  const T = (f.t - r[0].t) / 1000;
  if (n >= 4 && T >= 3) {
    const t0 = r[0].t, ts = r.map((x) => (x.t - t0) / 1000), xy = r.map((x) => en(r[0].ll, x.ll));
    const mt = ts.reduce((a, b) => a + b, 0) / n, stt = ts.reduce((a, t) => a + (t - mt) ** 2, 0);
    const slope = (k: 0 | 1) => { const m = xy.reduce((a, p) => a + p[k], 0) / n; return ts.reduce((a, t, i) => a + (t - mt) * (xy[i][k] - m), 0) / stt; };
    const acc = r.reduce((a, x) => a + x.acc, 0) / n;
    return Math.max(0, Math.hypot(slope(0), slope(1)) - 0.8 * acc / Math.sqrt(stt));
  }
  if (n >= 2 && T >= 1) {
    const a = r[n - 2];
    return Math.max(0, dist(a.ll, f.ll) - a.acc - f.acc) / ((f.t - a.t) / 1000);
  }
  return null;
}
