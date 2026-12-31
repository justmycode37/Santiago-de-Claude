// The phone's fixes, map and trip answers stay in this browser.
import type { Fix } from './gps-filter.ts';
import type { JourneyRide } from './engine-journey.ts';
import { coord, ll, lls, modeWord, type Coord, type HopWay, type StopCall, type Trip } from './kante-api.ts';
import { KANTE_LIVE, type KanteVehicleHop, type OwnDrawn } from './live.ts';
import type { Rules } from './rules.ts';
import * as wire from './own-wire.ts';

export type OwnVehicleHop = KanteVehicleHop & { tripId: string; serviceDate: string };
export type OwnShown = wire.Reply & { id: string; seq: number; at: number[] };
export const tripKey = (x: { tripId: string; serviceDate: string }) => `${x.tripId}|${x.serviceDate}`;
const placeOf = (c: Coord) => lngLat(ll(c));
export const lngLat = (p: number[]): LngLat => [p[1], p[0]];
const wayOf = (w?: HopWay | null): wire.HopWay => ({
  path: w?.path ?? null,
  start: w?.span?.start ?? 0,
  end: w?.span?.end ?? 1,
  motion: w?.motion ?? null,
  run: null,
  survey: null,
});
/** An answer may leave out where a vehicle goes: that one is no vehicle to sit in, and the others are told of all the same. */
type WholeHop = OwnVehicleHop & Required<Pick<OwnVehicleHop, 'from' | 'to' | 'nextSeq'>>;
const isWhole = (v: OwnVehicleHop): v is WholeHop =>
  !!v.tripId && !!v.from && !!v.to && [v.nextSeq, v.dep, v.arr].every(Number.isFinite);
function nearOf(v: WholeHop, length: number, isLive: boolean): wire.Near {
  const o = v.onward;
  return {
    id: tripKey(v),
    length,
    isLive,
    hop: {
      from: placeOf(v.from),
      to: placeOf(v.to),
      dep: v.dep,
      arr: v.arr,
      seq: v.nextSeq,
      way: wayOf(v.way),
      behind: v.behind ? wayOf(v.behind) : null,
      onward:
        o?.to && [o.nextSeq, o.dep, o.arr].every(Number.isFinite)
          ? { seq: o.nextSeq, to: placeOf(o.to), dep: o.dep, arr: o.arr, way: wayOf(o.way) }
          : null,
      mode: modeWord(v.line?.mode),
      name: v.line?.name ?? null,
      onRequest: false,
    },
  };
}
const call = (c: StopCall): wire.Call => ({
  seq: c.seq,
  arr: c.arr,
  dep: c.dep,
  aimedArr: c.aimedArr,
  aimedDep: c.aimedDep,
  pos: c.quay?.pos && placeOf(c.quay.pos),
  skipped: !!c.skipped,
  live: !!c.live,
  onRequest: !!c.onRequest,
});
const service = (
  s: Pick<Trip, 'tripId' | 'serviceDate' | 'path' | 'pathAt'>,
  calls: StopCall[],
  info?: Trip['liveInfo'],
): wire.Service => ({
  id: tripKey(s),
  calls: calls.map(call),
  path: lls(s.path).map(lngLat),
  pathAt: s.pathAt,
  age: info?.ageS,
  observed: info?.observedSeq,
  congestion: !!info?.congestion,
  inaccurate: !!info?.inaccurate,
  state: info?.state ?? 0,
});
function display(w: wire.HopWay): HopWay {
  return {
    $typeName: 'kante.v1.HopWay',
    path: w.path ?? undefined,
    straight: false,
    span: { $typeName: 'kante.v1.Span', start: w.start, end: w.end },
    motion: w.motion ? { $typeName: 'kante.v1.Motion', ...w.motion } : undefined,
  };
}
const hop = (h: wire.Hop) => ({
  from: coord(lngLat(h.from)),
  to: coord(lngLat(h.to)),
  dep: h.dep,
  arr: h.arr,
  nextSeq: h.seq,
  way: display(h.way),
});
/** An answer that cannot be read leaves all as it is without it. Never logged: the question says where they are. */
function quietly<T>(ask: () => T): T | null {
  try {
    return ask();
  } catch {
    return null;
  }
}
let trackers = 0;
export class OwnVehicle {
  status: wire.Reply | null = null;
  private readonly tracker = ++trackers;
  private fixed = false;
  private said = 'null';
  private piece: wire.Sample | null = null;
  private readonly rules: () => Rules | undefined;
  private readonly clocks: () => { engine: number; device: number };
  constructor(rules: () => Rules | undefined, clocks: () => { engine: number; device: number }) {
    [this.rules, this.clocks] = [rules, clocks];
  }
  private ask(op: wire.Op, more: Partial<wire.Track> = {}) {
    const rules = this.rules();
    if (!rules) return null;
    const reply = quietly(() => wire.track(rules, { ...this.clocks(), ...more, op, tracker: this.tracker }));
    if (!reply) return null;
    if (reply.revision !== this.status?.revision) this.piece = null;
    this.status = reply;
    return reply;
  }
  fix(f: Fix, shown: Record<string, [seq: number, share: number]>, dot: LngLat | null) {
    if (
      this.ask('fix', {
        fix: { at: lngLat(f.ll), accuracy: f.acc, t: f.t / 1000, speed: f.speed, course: f.course },
        shown: Object.entries(shown).map(([id, [seq, share]]) => ({ id, seq, share })),
        dot: dot && lngLat(dot),
      })
    )
      this.fixed = true;
  }
  /** What the phone feels near their stop: the rules count the steps in it, and know by them who has got off where no fix says so. */
  felt(felt: wire.Felt[]) {
    this.ask('motion', { felt });
  }
  know(all: OwnVehicleHop[], lengthOf: (v: OwnVehicleHop) => number, isLive: (v: OwnVehicleHop) => boolean) {
    const ask = this.rules();
    if (!this.fixed || !ask) return;
    const whole = all.filter(isWhole),
      vehicles = whole.map((v) => ({ id: tripKey(v), from: placeOf(v.from), to: placeOf(v.to) })),
      near = quietly(() => wire.nearby(ask, { tracker: this.tracker, vehicles }));
    if (near) this.ask('know', { near: near.map((i) => nearOf(whole[i], lengthOf(whole[i]), isLive(whole[i]))) });
  }
  follow(plan: wire.Plan | null) {
    const said = JSON.stringify(plan);
    if (said !== this.said && this.ask('plan', { plan })) this.said = said;
  }
  look() {
    this.ask('status');
  }
  /** What the followed journey (`tracking` in the rules) is to know of it. `stepOf`: the step whose ride is in this vehicle, and ends at the stop `to` if that is given. */
  following(stepOf: (id: string, to?: number) => number | null) {
    const s = this.status,
      on = s?.id ? stepOf(s.id) : null,
      early = s?.gotOffEarly;
    return {
      detected: !!s?.id,
      watched: !s?.id && this.said !== 'null',
      carriedOn: s?.isAboard ? on : null,
      underWay: s?.isUnderWay ? on : null,
      standing: s?.id && s.stands != null ? stepOf(s.id, s.stands) : null,
      early: early ? stepOf(early.id) : null,
      earlyAt: early ? early.t * 1000 : null,
    };
  }
  walks() {
    return !!this.ask('walks')?.left;
  }
  show(): OwnShown | null {
    const s = this.status?.id && this.ask('show');
    return s && s.id && s.seq != null && s.at ? (s as OwnShown) : null;
  }
  times() {
    const s = this.status?.id && this.ask('times');
    return s && s.id ? { ...s, id: s.id } : null;
  }
  /** Nothing is known of where they are. (Also where the rules cannot be asked: `status` says so then.) */
  reset() {
    this.fixed = false;
    this.status = this.piece = null;
    this.ask('reset');
  }

  /** The ride of a followed journey, as the rules take it: by its trip as the engine answered it last, else as it was planned. */
  planOf(ride: JourneyRide, n: number, trip: Trip | null | undefined, length: number): wire.Plan | null {
    const leg = ride.legs[n],
      before = ride.legs[n - 1],
      ask = this.rules();
    if (!leg?.from || !leg.to || !ask) return null;
    const q: wire.Prepare = {
      leg: service(leg, [leg.from, ...leg.intermediate, leg.to]),
      trip: trip && service(trip, trip.calls, trip.liveInfo),
      length,
      from: leg.from.seq,
      to: leg.to.seq,
      follows: before && tripKey(before),
      mode: modeWord((leg.line ?? trip?.line)?.mode),
    };
    return quietly(() => wire.prepare(ask, q).plan);
  }
  /** Which of the rides they are in, or get into next. */
  select(legs: wire.Leg[], now: Omit<wire.Select, 'legs' | 'id'>): number | null {
    const ask = this.rules();
    return ask ? quietly(() => wire.select(ask, { ...now, legs, id: this.status?.id })) : null;
  }
  private correction(trip: Trip, times: wire.Time[], isSeen: boolean) {
    const ask = this.rules();
    return ask && times.length
      ? quietly(() =>
          wire.correct(ask, { calls: trip.calls.map(call), times, isSeen, state: trip.liveInfo?.state ?? 0 }),
        )
      : null;
  }
  /** The trip with the times that the place of its vehicle makes. */
  corrected(trip: Trip, times: wire.Time[], isSeen: boolean): Trip {
    const result = this.correction(trip, times, isSeen);
    if (!result) return trip;
    const calls = trip.calls.slice(),
      info = trip.liveInfo;
    for (const p of result.patches)
      calls[p.index] = {
        ...calls[p.index],
        live: true,
        ...(p.arr != null && { arr: p.arr, aimedArr: p.aimedArr! }),
        ...(p.dep != null && { dep: p.dep, aimedDep: p.aimedDep! }),
      };
    return { ...trip, calls, position: undefined, ...(info && { liveInfo: { ...info, state: result.state } }) };
  }
  /** Whether these times are worth another look at the journey. */
  isNews(trip: Trip, times: wire.Time[]): boolean {
    return this.correction(trip, times, false)?.news ?? false;
  }

  /** Only the piece that is drawn now is kept, as long as Rust has it so (`revision`). */
  drawn<V extends OwnVehicleHop>(v: V, on: OwnShown): OwnDrawn<V> | null {
    const ask = this.rules();
    if (!ask || on.id !== tripKey(v)) return null;
    if (this.piece?.seq !== on.seq)
      this.piece = quietly(() => wire.geometry(ask, { tracker: this.tracker, metres: on.middle, piece: true }));
    const h = this.piece?.hop;
    if (!h?.way.path || on.share < h.way.start - 0.01 || on.share > h.way.end + 0.01) return null;
    const o = h.onward,
      rec: V = {
        ...v,
        ...hop(h),
        point: undefined,
        frac: null,
        t: null,
        goesOn: !!o,
        behind: h.behind ? display(h.behind) : undefined,
        onward: o && {
          $typeName: 'kante.v1.Onward',
          nextSeq: o.seq,
          to: coord(lngLat(o.to)),
          dep: o.dep,
          arr: o.arr,
          way: display(o.way),
        },
      };
    return { rec, f: on.share, speed: on.speed, jumped: on.jumped, entry: on.isEntering };
  }
}
