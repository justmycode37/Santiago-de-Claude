// Where each live vehicle on the map is drawn, frame by frame (src/app/live-vehicles.ts draws them; the replay
// tools/vehicle_replay.mts measures them): what is shown of it (KANTE_LIVE.showVehicle: glided to each newer answer),
// its body along its way, cut into its rigid carriages, and kept behind the one in front where two share a track or
// a lane. Pure (no DOM, no map): everything in [lon, lat].
//
// Nothing here moves a drawn vehicle back along its way or sideways off it: being kept behind another only ever holds
// a vehicle where it is (it waits until there is room, then moves up), never pulls it back.
import { KANTE_LIVE, type KanteShownVehicle, type KanteVehicleHop } from './live.ts';
import type { TunnelSpot } from './tunnel-depth.ts';
import { cumKm, kxAt, M_PER_DEG, pointAtKm } from './geo.ts';
import { Mode, ll, type Line } from './kante-api.ts';

/** How a vehicle of a kind is made up, metres: its parts' lengths, width, cabs at both ends, gap between parts. */
export interface Make { parts: number[]; width: number; cabs: 1 | 2; gap: number; rail: boolean; road: boolean; doors?: number[] }
// Swiss trams 36–43 m in five sections (Combino, Flexity, Cobra), city buses articulated (18 m), PostAuto's 12 m,
// regional trains about 100 m (FLIRT, KISS in pairs), long-distance ones 300 m in coaches of 25 m. Germany and
// Austria (sources in docs/line-colours.md, "Germany and Austria"): an ICE is 133–374 m by type and the category does not say which,
// so it stays at 300 m; a Railjet is a Taurus and seven coaches of 25.98 m, about 200 m; WESTbahn's KISS six cars of
// 25 m; a U-Bahn train about 115 m (Munich's C, six cars).
const LONG_DISTANCE = /^(IC|ICE|ICN|IR|IRE|EC|ECE|ECM|EN|NJ|TGV|RJ|RJX|PE|EXT|FLX|D)$/;
const repeat = (n: number, len: number) => Array.from({ length: n }, () => len);
const makes = new Map<string, Make>();
export function makeOf(line: Partial<Line>): Make {
  const key = line.mode + '|' + (line.category || '') + '|' + (line.operator || '') + '|' + (line.name || '');
  let m = makes.get(key);
  if (!m) { m = fleet(line) || makeOfLine(line); if (makes.size > 500) makes.clear(); makes.set(key, m); }
  return m;
}
// Dimensions are from end to articulation centre. Reserve half the drawn bellows on each side of a joint.
function articulated(spans: number[], width: number, cabs: 1 | 2, doors?: number[]): Make {
  const gap = 0.4, last = spans.length - 1;
  return { parts: spans.map((s, i) => s - (i > 0 ? gap / 2 : 0) - (i < last ? gap / 2 : 0)),
    width, cabs, gap, rail: true, road: false, doors };
}
function fleet(line: Partial<Line>): Make | null {
  const op = line.operator || '', name = (line.name || '').trim().toUpperCase();
  if (line.mode !== Mode.BUS && /région lausannoise/i.test(op)) {
    // https://www.t-l.ch/app/uploads/2023/03/Caracteristiques_essentielles_ligne_m1.pdf (one unit)
    if (name === 'M1') return articulated([15.5, 15.5], 2.65, 2);
    // https://www.vd.ch/fileadmin/user_upload/rag/2005/RAG2005_6_DINF.pdf
    if (name === 'M2') return articulated([15, 15], 2.5, 2);
  }
  if (line.mode !== Mode.TRAM) return null;
  // BVB sheets 09.01.04/05, 09.03.01 and door centres from 04.01:
  // https://www.bvb.ch/wp-content/bvb/Dokumente/Infrastruktur/Projektierungsrichtlinie_Stand_Januar_2026.pdf
  if (/basler verkehrs-?betriebe|^BVB$/i.test(op)) {
    // https://www.bvb.ch/wp-content/bvb/Dokumente/Medienmitteilungen/2016/20161104_Start_Fahrgastbetrieb_erster_kurzer_Flexity.pdf
    if (name === '15' || name === '16') return articulated([6.89, 6.62, 4.61, 6.62, 6.89], 2.3, 1, [2.08, 8.49, 11.91, 19.72, 23.14, 29.55]);
    return articulated([6.89, 6.62, 4.61, 6.62, 4.61, 6.62, 6.89], 2.3, 1, [2.08, 8.49, 11.91, 19.72, 23.14, 30.95, 34.37, 40.78]);
  }
  // https://www.blt.ch/unternehmen/fahrzeuge/schienenfahrzeuge (38 Tango)
  if (/baselland transport|^BLT$/i.test(op)) {
    // Line 19, one unit (can also run coupled). Joints scaled from Stadler's elevation:
    // https://www.stadlerrail.com/api/docs/x/8e7747aa94/tramlink_blt_de.pdf
    if (name === '19') return articulated([7.5, 6.74, 4.5, 6.7, 4.5, 6.74, 7.5], 2.4, 2);
    return articulated([10.155, 4.5, 7.79, 7.79, 4.5, 10.155], 2.3, 1);
  }
  // https://www.tpg.ch/sites/default/files/2023-06/TPG_Directives_techniques_Chapitre_02_2022.pdf (2.2, Tango)
  if (/transports publics genevois|^TPG$/i.test(op)) return articulated([10.044, 4.278, 7.678, 7.678, 4.278, 10.044], 2.3, 2);
  // Bern and Zürich: joint centres scaled from the side elevations to the dimensioned overall length.
  // Siemens drawing HTS 9066/109, Combino Bern XL (back to front), and Stadler's drawing below.
  // https://www.bernmobil.ch/de/fahrzeugpark/trams/siemens-combino-tram-xl
  // https://www.bernmobil.ch/de/einfuehrung-tramlink-auf-der-linie-6
  // https://www.stadlerrail.com/api/docs/x/c62c653679/tramlink_bern-mobil_en.pdf
  if (/bernmobil|städtische verkehrsbetriebe bern/i.test(op)) return name === '6'
    ? articulated([7.35, 6.82, 4.65, 4.86, 4.70, 6.82, 7.30], 2.3, 2)
    : articulated([6.45, 7.28, 4.14, 5.73, 4.14, 7.28, 6.43], 2.3, 1, [2.2, 8.5, 11.8, 20.7, 29.0, 33.0, 38.7]);
  // VBZ's planned Flexity lines; joint dimensions and door centres (the latter scaled from the elevation):
  // https://www.stadt-zuerich.ch/vbz/de/die-vbz/medien/medienmitteilungen/2020/01/linieneinsatz-flexity-zuerich-festgelegt.html
  // https://www.stadt-zuerich.ch/content/dam/vbz/de/die-vbz/fahrzeuge/trams/2023-flexity-zuerich-fact-sheet-de.pdf
  if (/^(verkehrsbetriebe zürich( info\+)?|VBZ)$/i.test(op) && /^(2|4|7|11|13|14|17)$/.test(name))
    return articulated([7.19, 6.42, 4.61, 6.42, 4.61, 6.42, 7.19], 2.4, 1, [2.3, 8.8, 11.9, 19.8, 23.1, 30.9, 34.1, 40.6]);
  // https://www.sob.ch/services/im-service-zentrum/sob-flotte/spezialfahrzeuge/niederflurtram-sob-cobra
  if (/^(verkehrsbetriebe (zürich( info\+)?|glattal)|VBZ|VBG)$/i.test(op)) return articulated([8.85, 6.00, 6.35, 5.95, 8.85], 2.4, 1);
  return null;
}
function makeOfLine(line: Partial<Line>): Make {
  const cat = (line.category || '').toUpperCase();
  switch (line.mode) {
    case Mode.TRAM: return { parts: [9.5, 5.5, 9, 5.5, 9.5], width: 2.4, cabs: 2, gap: 0.5, rail: true, road: false };
    case Mode.BUS: case Mode.ON_DEMAND:
      return { parts: /PostAuto|CarPostal|AutoPostale/i.test(line.operator || '') ? [12] : [10.5, 7.2], width: 2.55, cabs: 1, gap: 0.6, rail: false, road: true };
    case Mode.RAIL: return { parts: /^(RJ|RJX)$/.test(cat) ? [19.3, ...repeat(7, 25.98)] : cat === 'WB' ? repeat(6, 25)
      : LONG_DISTANCE.test(cat) ? repeat(12, 25) : repeat(4, 25), width: 2.9, cabs: 2, gap: 0.9, rail: true, road: false };
    // (Lausanne's m1 and m2 are in fleet())
    case Mode.METRO: return { parts: repeat(6, 19), width: 2.9, cabs: 2, gap: 0.8, rail: true, road: false };
    case Mode.RACK: return { parts: repeat(2, 24), width: 2.65, cabs: 2, gap: 0.8, rail: true, road: false };
    case Mode.FUNICULAR: return { parts: [25], width: 2.6, cabs: 2, gap: 0, rail: true, road: false };
    case Mode.CABLEWAY: return { parts: [8], width: 3, cabs: 2, gap: 0, rail: false, road: false };
    case Mode.BOAT: return { parts: [50], width: 9, cabs: 1, gap: 0, rail: false, road: false };
    default: return { parts: [12], width: 2.5, cabs: 1, gap: 0.6, rail: false, road: true };
  }
}
export const lengthOf = (m: Make) => m.parts.reduce((a, x) => a + x, 0) + m.gap * (m.parts.length - 1);

/** A vehicle the layout takes: a Vehicle of the API with the time of its answer. */
export type LayoutVehicle = KanteVehicleHop & { tripId: string; serviceDate: string; line: Partial<Line>; t: number };
/** A vehicle as drawn: its carriages back to front, each from where its back is to where its front is. */
interface Placed<V extends LayoutVehicle> {
  /** Its index in the list. */
  i: number; k: string; v: V; s: KanteShownVehicle<V>; make: Make;
  /** Null: its way is not known (drawn as a disc at s.ll). */
  cars: [LngLat, LngLat][] | null;
  /** Per carriage: in a tunnel. */
  tunnel: boolean[];
  /** Per carriage, at its back and its front (two each), where it is in a tunnel or on a bridge (null: on the ground);
   *  null where no end is in one or on one. For the tilted map, which draws them at the tunnel's depth or the deck's
   *  height (tunnel-depth.ts). */
  ends?: (TunnelSpot | null)[] | null;
}

const KY = M_PER_DEG;

const LANE_SIDE_M = 1.5; // two going the same way less than this apart across: the same track or lane
const SAME_WAY = 0.9; // …and facing the same way (cos)
const ROOM_M = 2; // the room kept between one and the one in front
const MOVE_UP = 6; // m/s: how fast one kept back moves up once there is room (on top of its own pace) at most
const GLIDE_UP_S = 3; // …closing what it is behind in about this many seconds
const LOOK_M = 60; // how far ahead the one in front is looked for (it is braked for in good time)
const HOLD_BRAKE = 1.2, HOLD_ACCEL = 1.2; // m/s²: how it slows down for the one in front and moves up again

/** The vehicles' layout: what is shown of each, kept from frame to frame. */
export class VehicleLayout<V extends LayoutVehicle> {
  /** Work out where each carriage end is in a tunnel or on a bridge (Placed.ends): only the tilted map draws them there. */
  depths = false;
  readonly shown = new Map<string, KanteShownVehicle<V>>();
  /** How far each is held back (m) and where it was (to tell how far it has gone since). */
  private held = new Map<string, { back: number; ll: LngLat; u: number; inset: number }>();
  /** Which of two is in front, by pair ("a|b" with a < b): the one in front's key. */
  private order = new Map<string, string>();
  private lastMs = NaN;
  static key(v: { tripId: string; serviceDate: string }) { return v.tripId + '|' + v.serviceDate; }

  /** Forgets the vehicles not in `keep`. */
  forget(keep: Set<string>) {
    for (const k of this.shown.keys()) if (!keep.has(k)) this.shown.delete(k);
    for (const k of this.held.keys()) if (!keep.has(k)) this.held.delete(k);
    for (const k of this.order.keys()) { const [a, b] = k.split('\n'); if (!keep.has(a) || !keep.has(b)) this.order.delete(k); }
  }
  /** Moves what is shown of each vehicle on to tNow (the engine's clock) at ms (the page's clock). */
  step(list: V[], tNow: number, ms: number, near?: (p: LngLat) => boolean) {
    this.frame++;
    for (let i = 0; i < list.length; i++) {
      const v = list[i], k = VehicleLayout.key(v), s = this.shown.get(k);
      // far from the view: every eighth frame (each its own), enough to keep it going on
      if (s && near && (i + this.frame) % 8 && !near(s.ll)) continue;
      this.shown.set(k, KANTE_LIVE.showVehicle(s, v, tNow, ms));
    }
  }
  private frame = 0;
  /** The vehicles of `list` drawn as bodies that `drawn` takes (where it is, what it is, how far its body reaches from
   *  there, metres), after step(): each one's carriages, the one behind kept behind the one in front. */
  place(list: V[], ms: number, drawn: (p: LngLat, v: V, make: Make, reachM: number) => boolean | 'near'): Placed<V>[] {
    const dt = Number.isFinite(this.lastMs) ? Math.max(0, Math.min(1, (ms - this.lastMs) / 1000)) : 0;
    this.lastMs = ms;
    // (those `drawn` calls 'near': laid out with the others, not drawn: kept apart from them before they come into view)
    const out: (Placed<V> & { len: number; inset: number; body: LngLat[] | null; dir: [number, number]; c: LngLat; near: boolean })[] = [];
    let lat = 0;
    list.forEach((v, i) => {
      const k = VehicleLayout.key(v), s = this.shown.get(k);
      if (!s) return;
      const make = makeOf(v.line), len = lengthOf(make);
      const d = drawn(s.ll, v, make, len / 2 + 10);
      if (!d) return;
      const body = KANTE_LIVE.bodyAt(s.rec, s.f, len, s.prev, 0);
      let dir: [number, number] = [0, 0];
      if (body && body.length > 1) {
        const p = body[0], q = body[body.length - 1], kx = kxAt(p[1]), dx = (q[0] - p[0]) * kx, dy = (q[1] - p[1]) * KY, l = Math.hypot(dx, dy);
        if (l > 0) dir = [dx / l, dy / l];
      }
      const inset = KANTE_LIVE.stopInset(s.rec, s.f, len);
      const centre = inset ? KANTE_LIVE.bodyAt(s.rec, s.f, 0, s.prev, inset)?.[0] || s.ll : s.ll;
      lat = s.ll[1];
      out.push({ i, k, v, s, make, cars: null, tunnel: [], len, inset, body, dir, c: centre, near: d === 'near' });
    });
    // two on the same track or in the same lane, the same way: the one behind behind the other's tail (by cells as
    // large as the longest of them: only those near enough to touch are compared)
    const kx = kxAt(lat), cells = new Map<string, number[]>();
    const CELLM = Math.min(400, Math.max(50, ...out.map((P) => P.len + ROOM_M + LOOK_M)));
    out.forEach((P, n) => {
      if (!P.dir[0] && !P.dir[1]) return;
      const key = Math.floor((P.c[0] * kx) / CELLM) + ',' + Math.floor((P.c[1] * KY) / CELLM);
      (cells.get(key) || cells.set(key, []).get(key)!).push(n);
    });
    // per vehicle behind another: the room it has before it is too near the one in front (as drawn), and how fast
    // that one is drawn going
    const room = new Map<string, number>(), aheadGoes = new Map<string, number>();
    const pairs: { r: string; f: string; raw: number; need: number }[] = [];
    const backOf = (k: string) => this.held.get(k)?.back || 0;
    for (const [key, here] of cells) {
      const [cx, cy] = key.split(',').map(Number);
      for (const a of here) for (let x = cx - 1; x <= cx + 1; x++) for (let y = cy - 1; y <= cy + 1; y++) for (const b of cells.get(x + ',' + y) || []) {
        if (b <= a) continue;
        const A = out[a], B = out[b];
        // on rails or on the road (a tram and a bus in one street's lane too)
        if ((!A.make.rail && !A.make.road) || (!B.make.rail && !B.make.road)) continue;
        const need = (A.len + B.len) / 2 + ROOM_M;
        // going the same way through the same boarding point (heading for it, standing at it, or just gone from it): one
        // after the other through it, by where each is along its own way from it (two lines coming in from two
        // branches queue before they meet; one leaving on a bend stays ahead of one coming in)
        const at = throughStop(A, B);
        if (at && A.dir[0] * B.dir[0] + A.dir[1] * B.dir[1] > 0) {
          // (which is first by where they are, a change of that only once their drawn places agree; how far apart by
          // where they are drawn)
          const [ra, rb] = at;
          if (Math.abs(ra - rb) < need + LOOK_M + backOf(A.k) + backOf(B.k)) {
            const pk = A.k < B.k ? A.k + '\n' + B.k : B.k + '\n' + A.k;
            const da = ra - backOf(A.k), db = rb - backOf(B.k);
            let front = this.order.get(pk);
            if (!front || (front === A.k && rb > ra + 2 && db > da + 2) || (front === B.k && ra > rb + 2 && da > db + 2)) {
              front = Math.abs(ra - rb) > 0.5 ? (ra > rb ? A.k : B.k) : first(A, B);
              this.order.set(pk, front);
            }
            const [F, R, gap] = front === A.k ? [A, B, da - db] : [B, A, db - da];
            pairs.push({ r: R.k, f: F.k, raw: gap - backOf(R.k) + backOf(F.k), need });
            if (gap - need < (room.get(R.k) ?? Infinity)) { room.set(R.k, gap - need); aheadGoes.set(R.k, this.held.get(F.k)?.u ?? 0); }
            continue;
          }
        }
        if (A.dir[0] * B.dir[0] + A.dir[1] * B.dir[1] < SAME_WAY) continue;
        const dx = (B.c[0] - A.c[0]) * kx, dy = (B.c[1] - A.c[1]) * KY;
        const along = dx * A.dir[0] + dy * A.dir[1], side = Math.abs(-dx * A.dir[1] + dy * A.dir[0]);
        if (side > LANE_SIDE_M || Math.abs(along) > need + LOOK_M + backOf(A.k) + backOf(B.k)) continue;
        // which is in front: as it was, unless clearly the other way now; first time: the one further on, at one
        // place the one that came first (arrived earlier), then by key
        const pk = A.k < B.k ? A.k + '\n' + B.k : B.k + '\n' + A.k;
        const drawnAlong = along - backOf(B.k) + backOf(A.k);
        let front = this.order.get(pk);
        if (!front || (front === A.k && along > 2 && drawnAlong > 2) || (front === B.k && along < -2 && drawnAlong < -2)) {
          front = Math.abs(along) > 0.5 ? (along > 0 ? B.k : A.k) : first(A, B);
          this.order.set(pk, front);
        }
        const [F, R] = front === A.k ? [A, B] : [B, A];
        // how far the one in front is ahead of the one behind as drawn
        const gap = (front === B.k ? along : -along) + backOf(R.k) - backOf(F.k);
        pairs.push({ r: R.k, f: F.k, raw: gap - backOf(R.k) + backOf(F.k), need });
            if (gap - need < (room.get(R.k) ?? Infinity)) { room.set(R.k, gap - need); aheadGoes.set(R.k, this.held.get(F.k)?.u ?? 0); }
      }
    }
    // each drawn going at a speed of its own: its vehicle's, slower where the one in front is near (braking for it in
    // good time, never harder than a vehicle brakes), catching up once there is room again; held back by what it has
    // not gone since, never pulled back. Where it first shows, straight where it belongs.
    // those no longer laid out (gone from view and round it): forgotten, placed afresh when they come back
    const laidOut = new Set(out.map((P) => P.k));
    for (const k of this.held.keys()) if (!laidOut.has(k)) this.held.delete(k);
    // those first shown now: each behind the one in front as that one is placed (three at one stop: one behind the
    // other, not two behind the first)
    const fresh = new Map<string, number>();
    for (const P of out) if (!this.held.has(P.k)) fresh.set(P.k, 0);
    for (let it = 0; it < 4 && fresh.size && pairs.length; it++) {
      for (const pr of pairs) if (fresh.has(pr.r)) fresh.set(pr.r, Math.max(fresh.get(pr.r)!, pr.need - pr.raw + (fresh.get(pr.f) ?? backOf(pr.f))));
    }
    for (const P of out) {
      const h = this.held.get(P.k), r = room.get(P.k) ?? Infinity;
      let back: number, u: number;
      if (!h) { back = fresh.get(P.k) || 0; u = P.s.v || 0; } else {
        // (its vehicle's own speed as shown: where its point is drawn can step a little where a hop ends)
        const gone = Math.max(0, (P.s.v || 0) * dt + h.inset - P.inset);
        const v = dt > 0 ? gone / dt : P.s.v || 0;
        // what it may go: up to its own place (and its speed), not into the one ahead (its speed, and what it can
        // still brake for in the room left)
        // (braking for it at a little less than it can, so it stops in time though it starts braking a frame late)
        // (over it already, as two can come into view: it stands until the one in front has drawn away)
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
        let at = 0;
        for (const pl of P.make.parts) { mids.push(at + pl / 2); ends.push(at, at + pl); at += pl + P.make.gap; }
        P.tunnel = KANTE_LIVE.bodyTunnels(P.s.rec, P.s.f, P.len, P.s.prev, back, mids);
        // (a bridge too, and an end in a tunnel with its middle out of it: so all ends, not only where a middle is in one)
        const spots = this.depths ? KANTE_LIVE.bodyDepths(P.s.rec, P.s.f, P.len, P.s.prev, back, ends) : null;
        P.ends = spots && spots.some(Boolean) ? spots : null;
      }
    }
    return out.filter((P) => !P.near).map(({ i, k, v, s, make, cars, tunnel, ends }) => ({ i, k, v, s, make, cars, tunnel, ends }));
  }
}

/** Of two at one place, the one in front: the one leaving first (standing), or arriving first (coming in); then by key. */
function first(A: { k: string; s: KanteShownVehicle<LayoutVehicle> }, B: { k: string; s: KanteShownVehicle<LayoutVehicle> }): string {
  const when = (x: KanteShownVehicle<LayoutVehicle>) => (llKey(ll(x.rec.from)) === llKey(ll(x.rec.to)) ? x.rec.dep : x.rec.arr);
  const a = when(A.s), b = when(B.s);
  return a !== b ? (a < b ? A.k : B.k) : A.k < B.k ? A.k : B.k;
}
/** Where two vehicles are along their ways through a boarding point both go through, metres (heading for it: below 0;
 *  standing at it: 0; gone from it: above): by the stop either is heading for or standing at, else the one either has
 *  just left. Null where they go through none together. */
function throughStop(A: Through, B: Through): [number, number] | null {
  for (const key of [stopOf(A, 'to'), stopOf(B, 'to'), stopOf(A, 'from'), stopOf(B, 'from')]) {
    if (!key) continue;
    const a = alongFrom(A, key), b = alongFrom(B, key);
    if (a != null && b != null) return [a, b];
  }
  return null;
}
type Through = { s: KanteShownVehicle<LayoutVehicle>; make: Make; inset: number };
const llKey = (p: LngLat) => p[0] + ',' + p[1];
function stopOf(P: Through, end: 'to' | 'from'): string | null {
  if (!P.make.rail && !P.make.road) return null;
  return llKey(ll(P.s.rec[end]));
}
function alongFrom(P: Through, key: string): number | null {
  const r = P.s.rec, from = llKey(ll(r.from)), to = llKey(ll(r.to)), standing = from === to;
  if (standing) return from === key ? -P.inset : null;
  if (to === key) return -(1 - P.s.f) * KANTE_LIVE.wayLenM(r) - P.inset;
  if (from === key) return P.s.f * KANTE_LIVE.wayLenM(r) - P.inset;
  return null;
}
/** A body (its stretch of way, back to front) cut into its carriages: each straight from its back to its front. */
function cut(body: LngLat[], make: Make, len: number): [LngLat, LngLat][] {
  const cum = cumKm(body), scale = cum[cum.length - 1] / len || 0.001, cars: [LngLat, LngLat][] = [];
  let from = 0;
  for (const pl of make.parts) {
    cars.push([pointAtKm(body, cum, from * scale), pointAtKm(body, cum, (from + pl) * scale)]);
    from += pl + make.gap;
  }
  return cars;
}

/** The vehicles of a newer answer, and those of the list before that it lacks, kept for `misses` answers (an answer for
 *  another box, or one a moment off, can lack a vehicle briefly: dropped and back, it would start its gliding again). */
export function mergeAnswer<V extends LayoutVehicle & { missed?: number }>(prev: V[], next: V[], misses = 2): V[] {
  const keys = new Set(next.map((v) => VehicleLayout.key(v)));
  const kept = prev.filter((v) => !keys.has(VehicleLayout.key(v)) && (v.missed || 0) < misses).map((v) => ({ ...v, missed: (v.missed || 0) + 1 }));
  return kept.length ? next.concat(kept) : next;
}
