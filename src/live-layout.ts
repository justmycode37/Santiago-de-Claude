import { KANTE_LIVE, type KanteShownVehicle, type KanteVehicleHop } from './live.ts';
import type { TunnelSpot } from './tunnel-depth.ts';
import { cumKm, kxAt, M_PER_DEG, pointAtKm } from './geo.ts';
import { Mode, ll, type Line } from './kante-api.ts';

export interface Make { parts: number[]; width: number; cabs: 1 | 2; gap: number; rail: boolean; road: boolean; doors?: number[] }
export type LayoutVehicle = KanteVehicleHop & { tripId: string; serviceDate: string; line: Partial<Line>; t: number };
interface Placed<V extends LayoutVehicle> {
  i: number; k: string; v: V; s: KanteShownVehicle<V>; make: Make;
  cars: [LngLat, LngLat][] | null; tunnel: boolean[]; ends?: (TunnelSpot | null)[] | null;
}

const LONG_DISTANCE = /^(IC|ICE|ICN|IR|IRE|EC|EN|NJ|TGV|RJ|RJX|PE|EXT)$/;
const repeat = (n: number, len: number) => Array.from({ length: n }, () => len);
const mk = (parts: number[], width: number, cabs: 1 | 2, gap: number, rail = true, road = false, doors?: number[]): Make => ({ parts, width, cabs, gap, rail, road, doors });
const articulated = (spans: number[], width: number, cabs: 1 | 2, doors?: number[]) =>
  mk(spans.map((s, i) => s - (i > 0 ? 0.2 : 0) - (i < spans.length - 1 ? 0.2 : 0)), width, cabs, 0.4, true, false, doors);

// Fleet dimensions from operator specs:
// https://www.t-l.ch/app/uploads/2023/03/Caracteristiques_essentielles_ligne_m1.pdf
// https://www.vd.ch/fileadmin/user_upload/rag/2005/RAG2005_6_DINF.pdf
// https://www.bvb.ch/wp-content/bvb/Dokumente/Infrastruktur/Projektierungsrichtlinie_Stand_Januar_2026.pdf
// https://www.blt.ch/unternehmen/fahrzeuge/schienenfahrzeuge
// https://www.stadlerrail.com/api/docs/x/8e7747aa94/tramlink_blt_de.pdf
// https://www.tpg.ch/sites/default/files/2023-06/TPG_Directives_techniques_Chapitre_02_2022.pdf
// https://www.bernmobil.ch/de/fahrzeugpark/trams/siemens-combino-tram-xl
// https://www.stadt-zuerich.ch/content/dam/vbz/de/die-vbz/fahrzeuge/trams/2023-flexity-zuerich-fact-sheet-de.pdf
// https://www.sob.ch/services/im-service-zentrum/sob-flotte/spezialfahrzeuge/niederflurtram-sob-cobra
const TRAM_FLEET: [RegExp, RegExp | null, number[], number, 1 | 2, number[]?][] = [
  [/basler verkehrs-?betriebe|^BVB$/i, /^(15|16)$/, [6.89, 6.62, 4.61, 6.62, 6.89], 2.3, 1, [2.08, 8.49, 11.91, 19.72, 23.14, 29.55]],
  [/basler verkehrs-?betriebe|^BVB$/i, null, [6.89, 6.62, 4.61, 6.62, 4.61, 6.62, 6.89], 2.3, 1, [2.08, 8.49, 11.91, 19.72, 23.14, 30.95, 34.37, 40.78]],
  [/baselland transport|^BLT$/i, /^19$/, [7.5, 6.74, 4.5, 6.7, 4.5, 6.74, 7.5], 2.4, 2],
  [/baselland transport|^BLT$/i, null, [10.155, 4.5, 7.79, 7.79, 4.5, 10.155], 2.3, 1],
  [/transports publics genevois|^TPG$/i, null, [10.044, 4.278, 7.678, 7.678, 4.278, 10.044], 2.3, 2],
  [/bernmobil|städtische verkehrsbetriebe bern/i, /^6$/, [7.35, 6.82, 4.65, 4.86, 4.7, 6.82, 7.3], 2.3, 2],
  [/bernmobil|städtische verkehrsbetriebe bern/i, null, [6.45, 7.28, 4.14, 5.73, 4.14, 7.28, 6.43], 2.3, 1, [2.2, 8.5, 11.8, 20.7, 29.0, 33.0, 38.7]],
  [/^(verkehrsbetriebe zürich( info\+)?|VBZ)$/i, /^(2|4|7|11|13|14|17)$/, [7.19, 6.42, 4.61, 6.42, 4.61, 6.42, 7.19], 2.4, 1, [2.3, 8.8, 11.9, 19.8, 23.1, 30.9, 34.1, 40.6]],
  [/^(verkehrsbetriebe (zürich( info\+)?|glattal)|VBZ|VBG)$/i, null, [8.85, 6.0, 6.35, 5.95, 8.85], 2.4, 1],
];
const MODE_MAKES: Partial<Record<Mode, Make>> = {
  [Mode.TRAM]: mk([9.5, 5.5, 9, 5.5, 9.5], 2.4, 2, 0.5),
  [Mode.METRO]: mk(repeat(3, 20), 2.7, 2, 0.8),
  [Mode.RACK]: mk(repeat(2, 24), 2.65, 2, 0.8),
  [Mode.FUNICULAR]: mk([25], 2.6, 2, 0),
  [Mode.CABLEWAY]: mk([8], 3, 2, 0, false),
  [Mode.BOAT]: mk([50], 9, 1, 0, false),
};
const makes = new Map<string, Make>();
export function makeOf(line: Partial<Line>): Make {
  const key = `${line.mode}|${line.category || ''}|${line.operator || ''}|${line.name || ''}`;
  let m = makes.get(key);
  if (m) return m;
  const op = line.operator || '', name = (line.name || '').trim().toUpperCase();
  if (line.mode !== Mode.BUS && /région lausannoise/i.test(op) && (name === 'M1' || name === 'M2')) {
    m = name === 'M1' ? articulated([15.5, 15.5], 2.65, 2) : articulated([15, 15], 2.5, 2);
  } else if (line.mode === Mode.TRAM) {
    const f = TRAM_FLEET.find(([opRe, nameRe]) => opRe.test(op) && (!nameRe || nameRe.test(name)));
    m = f ? articulated(f[2], f[3], f[4], f[5]) : MODE_MAKES[Mode.TRAM]!;
  } else if (line.mode === Mode.BUS || line.mode === Mode.ON_DEMAND) {
    m = mk(/PostAuto|CarPostal|AutoPostale/i.test(op) ? [12] : [10.5, 7.2], 2.55, 1, 0.6, false, true);
  } else if (line.mode === Mode.RAIL) {
    m = mk(repeat(LONG_DISTANCE.test((line.category || '').toUpperCase()) ? 12 : 4, 25), 2.9, 2, 0.9);
  } else m = (line.mode != null && MODE_MAKES[line.mode]) || mk([12], 2.5, 1, 0.6, false, true);
  if (makes.size > 500) makes.clear();
  makes.set(key, m);
  return m;
}
export const lengthOf = (m: Make) => m.parts.reduce((a, x) => a + x, 0) + m.gap * (m.parts.length - 1);

const KY = M_PER_DEG, LANE_SIDE_M = 1.5, SAME_WAY = 0.9, ROOM_M = 2;
const MOVE_UP = 6, GLIDE_UP_S = 3, LOOK_M = 60, HOLD_BRAKE = 1.2, HOLD_ACCEL = 1.2;
const llKey = (p: LngLat) => p[0] + ',' + p[1];

export class VehicleLayout<V extends LayoutVehicle> {
  depths = false;
  readonly shown = new Map<string, KanteShownVehicle<V>>();
  private held = new Map<string, { back: number; ll: LngLat; u: number; inset: number }>();
  private order = new Map<string, string>();
  private lastMs = NaN;
  private frame = 0;
  static key(v: { tripId: string; serviceDate: string }) { return v.tripId + '|' + v.serviceDate; }

  forget(keep: Set<string>) {
    for (const k of this.shown.keys()) if (!keep.has(k)) this.shown.delete(k);
    for (const k of this.held.keys()) if (!keep.has(k)) this.held.delete(k);
    for (const k of this.order.keys()) { const [a, b] = k.split('\n'); if (!keep.has(a) || !keep.has(b)) this.order.delete(k); }
  }
  step(list: V[], tNow: number, ms: number, near?: (p: LngLat) => boolean) {
    this.frame++;
    for (let i = 0; i < list.length; i++) {
      const v = list[i], k = VehicleLayout.key(v), s = this.shown.get(k);
      if (s && near && (i + this.frame) % 8 && !near(s.ll)) continue;
      this.shown.set(k, KANTE_LIVE.showVehicle(s, v, tNow, ms));
    }
  }
  place(list: V[], ms: number, drawn: (p: LngLat, v: V, make: Make, reachM: number) => boolean | 'near'): Placed<V>[] {
    const dt = Number.isFinite(this.lastMs) ? Math.max(0, Math.min(1, (ms - this.lastMs) / 1000)) : 0;
    this.lastMs = ms;
    const out: (Placed<V> & { len: number; inset: number; body: LngLat[] | null; dir: [number, number]; c: LngLat; near: boolean })[] = [];
    let lat = 0;
    list.forEach((v, i) => {
      const k = VehicleLayout.key(v), s = this.shown.get(k);
      if (!s) return;
      const make = makeOf(v.line), len = lengthOf(make), d = drawn(s.ll, v, make, len / 2 + 10);
      if (!d) return;
      const body = KANTE_LIVE.bodyAt(s.rec, s.f, len, s.prev, 0);
      let dir: [number, number] = [0, 0];
      if (body && body.length > 1) {
        const p = body[0], q = body[body.length - 1], dx = (q[0] - p[0]) * kxAt(p[1]), dy = (q[1] - p[1]) * KY, l = Math.hypot(dx, dy);
        if (l > 0) dir = [dx / l, dy / l];
      }
      const inset = KANTE_LIVE.stopInset(s.rec, s.f, len);
      const c = inset ? KANTE_LIVE.bodyAt(s.rec, s.f, 0, s.prev, inset)?.[0] || s.ll : s.ll;
      lat = s.ll[1];
      out.push({ i, k, v, s, make, cars: null, tunnel: [], len, inset, body, dir, c, near: d === 'near' });
    });
    const kx = kxAt(lat), cells = new Map<string, number[]>(), cellM = Math.min(400, Math.max(50, ...out.map((P) => P.len + ROOM_M + LOOK_M)));
    out.forEach((P, n) => {
      if (!P.dir[0] && !P.dir[1]) return;
      const key = Math.floor((P.c[0] * kx) / cellM) + ',' + Math.floor((P.c[1] * KY) / cellM);
      (cells.get(key) || cells.set(key, []).get(key)!).push(n);
    });
    const room = new Map<string, number>(), aheadGoes = new Map<string, number>();
    const pairs: { r: string; f: string; raw: number; need: number }[] = [];
    const backOf = (k: string) => this.held.get(k)?.back || 0;
    const recordPair = (A: (typeof out)[number], B: (typeof out)[number], diff: number, need: number) => {
      const pk = A.k < B.k ? A.k + '\n' + B.k : B.k + '\n' + A.k, drawnDiff = diff - backOf(B.k) + backOf(A.k);
      let front = this.order.get(pk);
      if (!front || (front === A.k && diff > 2 && drawnDiff > 2) || (front === B.k && diff < -2 && drawnDiff < -2)) {
        front = Math.abs(diff) > 0.5 ? (diff > 0 ? B.k : A.k) : first(A, B);
        this.order.set(pk, front);
      }
      const [F, R] = front === A.k ? [A, B] : [B, A], raw = front === B.k ? diff : -diff, gap = raw + backOf(R.k) - backOf(F.k);
      pairs.push({ r: R.k, f: F.k, raw, need });
      if (gap - need < (room.get(R.k) ?? Infinity)) { room.set(R.k, gap - need); aheadGoes.set(R.k, this.held.get(F.k)?.u ?? 0); }
    };
    for (const [key, here] of cells) {
      const [cx, cy] = key.split(',').map(Number);
      for (const a of here) for (let x = cx - 1; x <= cx + 1; x++) for (let y = cy - 1; y <= cy + 1; y++) for (const b of cells.get(x + ',' + y) || []) {
        if (b <= a) continue;
        const A = out[a], B = out[b];
        if ((!A.make.rail && !A.make.road) || (!B.make.rail && !B.make.road)) continue;
        const need = (A.len + B.len) / 2 + ROOM_M, maxSep = need + LOOK_M + backOf(A.k) + backOf(B.k);
        const dot = A.dir[0] * B.dir[0] + A.dir[1] * B.dir[1], at = dot > 0 ? throughStop(A, B) : null;
        if (at && Math.abs(at[0] - at[1]) < maxSep) { recordPair(A, B, at[1] - at[0], need); continue; }
        if (dot < SAME_WAY) continue;
        const dx = (B.c[0] - A.c[0]) * kx, dy = (B.c[1] - A.c[1]) * KY;
        const along = dx * A.dir[0] + dy * A.dir[1], side = Math.abs(-dx * A.dir[1] + dy * A.dir[0]);
        if (side <= LANE_SIDE_M && Math.abs(along) <= maxSep) recordPair(A, B, along, need);
      }
    }
    const laidOut = new Set(out.map((P) => P.k)), fresh = new Map<string, number>();
    for (const k of this.held.keys()) if (!laidOut.has(k)) this.held.delete(k);
    for (const P of out) if (!this.held.has(P.k)) fresh.set(P.k, 0);
    for (let it = 0; it < 4 && fresh.size && pairs.length; it++) {
      for (const pr of pairs) if (fresh.has(pr.r)) fresh.set(pr.r, Math.max(fresh.get(pr.r)!, pr.need - pr.raw + (fresh.get(pr.f) ?? backOf(pr.f))));
    }
    for (const P of out) {
      const h = this.held.get(P.k), r = room.get(P.k) ?? Infinity;
      let back: number, u: number;
      if (!h) { back = fresh.get(P.k) || 0; u = P.s.v || 0; } else {
        const gone = Math.max(0, (P.s.v || 0) * dt + h.inset - P.inset), v = dt > 0 ? gone / dt : P.s.v || 0;
        const free = !Number.isFinite(r) ? Infinity : r < 0 ? 0 : (aheadGoes.get(P.k) || 0) + Math.sqrt(2 * HOLD_BRAKE * 0.8 * Math.max(0, r - 0.5));
        const target = Math.min(v + Math.min(MOVE_UP, h.back / GLIDE_UP_S), free);
        u = Math.max(0, h.u + Math.max(-HOLD_BRAKE * 2 * dt, Math.min(HOLD_ACCEL * dt, target - h.u)));
        back = Math.max(0, h.back + gone - u * dt);
        if (back === 0) u = v;
      }
      this.held.set(P.k, { back, ll: P.c, u, inset: P.inset });
      if (P.near) continue;
      const body = back > 0.01 ? KANTE_LIVE.bodyAt(P.s.rec, P.s.f, P.len, P.s.prev, back) : P.body;
      P.cars = body && body.length > 1 ? cut(body, P.make, P.len) : null;
      if (P.cars) {
        const mids: number[] = [], ends: number[] = [];
        for (let i = 0, at = 0; i < P.make.parts.length; i++) { const pl = P.make.parts[i]; mids.push(at + pl / 2); ends.push(at, at + pl); at += pl + P.make.gap; }
        P.tunnel = KANTE_LIVE.bodyTunnels(P.s.rec, P.s.f, P.len, P.s.prev, back, mids);
        const spots = this.depths ? KANTE_LIVE.bodyDepths(P.s.rec, P.s.f, P.len, P.s.prev, back, ends) : null;
        P.ends = spots?.some(Boolean) ? spots : null;
      }
    }
    return out.filter((P) => !P.near).map(({ i, k, v, s, make, cars, tunnel, ends }) => ({ i, k, v, s, make, cars, tunnel, ends }));
  }
}

function first(A: { k: string; s: KanteShownVehicle<LayoutVehicle> }, B: { k: string; s: KanteShownVehicle<LayoutVehicle> }): string {
  const when = (x: KanteShownVehicle<LayoutVehicle>) => (llKey(ll(x.rec.from)) === llKey(ll(x.rec.to)) ? x.rec.dep : x.rec.arr);
  const a = when(A.s), b = when(B.s);
  return a !== b ? (a < b ? A.k : B.k) : A.k < B.k ? A.k : B.k;
}

type Through = { s: KanteShownVehicle<LayoutVehicle>; make: Make; inset: number };
function throughStop(A: Through, B: Through): [number, number] | null {
  const along = (P: Through, key: string) => {
    const r = P.s.rec, from = llKey(ll(r.from)), to = llKey(ll(r.to));
    return from === to ? (from === key ? -P.inset : null) : to === key ? -(1 - P.s.f) * KANTE_LIVE.wayLenM(r) - P.inset : from === key ? P.s.f * KANTE_LIVE.wayLenM(r) - P.inset : null;
  };
  for (const key of [llKey(ll(A.s.rec.to)), llKey(ll(B.s.rec.to)), llKey(ll(A.s.rec.from)), llKey(ll(B.s.rec.from))]) {
    const a = along(A, key), b = along(B, key);
    if (a != null && b != null) return [a, b];
  }
  return null;
}

function cut(body: LngLat[], make: Make, len: number): [LngLat, LngLat][] {
  const cum = cumKm(body), scale = cum[cum.length - 1] / len || 0.001, cars: [LngLat, LngLat][] = [];
  for (let i = 0, from = 0; i < make.parts.length; i++) {
    cars.push([pointAtKm(body, cum, from * scale), pointAtKm(body, cum, (from + make.parts[i]) * scale)]);
    from += make.parts[i] + make.gap;
  }
  return cars;
}

export function mergeAnswer<V extends LayoutVehicle & { missed?: number }>(prev: V[], next: V[], misses = 2): V[] {
  const keys = new Set(next.map((v) => VehicleLayout.key(v)));
  const kept = prev.filter((v) => !keys.has(VehicleLayout.key(v)) && (v.missed || 0) < misses).map((v) => ({ ...v, missed: (v.missed || 0) + 1 }));
  return kept.length ? next.concat(kept) : next;
}
