// The phone's fixes, map and trip answers stay in this browser.
import type { Fix } from './gps-filter.ts';
import type { JourneyRide } from './engine-journey.ts';
import {
  coord,
  decodePath,
  ll,
  lls,
  modeWord,
  type Coord,
  type HopWay,
  type Line,
  type StopCall,
  type Trip,
} from './kante-api.ts';
import { cumKm } from './geo.ts';
import {
  forecastOf,
  KANTE_LIVE,
  tramMark,
  type KanteVehicleHop,
  type LaidHopWay,
  type LaidWay,
  type OwnDrawn,
} from './live.ts';
import type { Rules } from './rules.ts';
import { shapeOf } from './track-net.ts';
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
const marksOf = (line: Partial<Line> | null | undefined, from?: Coord, to?: Coord, onward?: Coord): wire.Marks => ({
  from: tramMark(line, from),
  to: tramMark(line, to),
  onward: tramMark(line, onward),
});
function nearOf(v: WholeHop, length: number, isLive: boolean): wire.Near {
  const o = v.onward;
  return {
    id: tripKey(v),
    length,
    isLive,
    likely: forecastOf(v),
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
      marks: marksOf(v.line, v.from, v.to, o?.to),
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
/** `ver`: which tracks those are (own-rails.ts). */
function display(w: wire.HopWay, ver: number): LaidHopWay {
  return {
    $typeName: 'kante.v1.HopWay',
    path: w.path ?? undefined,
    straight: false,
    span: { $typeName: 'kante.v1.Span', start: w.start, end: w.end },
    motion: w.motion ? { $typeName: 'kante.v1.Motion', ...w.motion } : undefined,
    laid: w.survey ? laidOf(w.survey, ver) : null,
  };
}
/** The tracks of a way as the map takes them. The same ones come again with each answer, and the map knows a line by its points: they stay the same object. */
const laidWays = new Map<string, LaidWay>(),
  MOST_LAID = 24,
  /** …and by the piece that is drawn, which each frame asks for. */
  ofPiece = new WeakMap<wire.Survey, LaidWay>();
function laidOf(s: wire.Survey, ver: number): LaidWay {
  const now = ofPiece.get(s);
  if (now?.ver === ver) return now;
  const key = `${ver}|${JSON.stringify(s)}`,
    laid = laidWays.get(key) ?? read(s, ver);
  if (!laidWays.has(key) && laidWays.size >= MOST_LAID) laidWays.delete(laidWays.keys().next().value!);
  laidWays.set(key, laid);
  ofPiece.set(s, laid);
  return laid;
}
function read(s: wire.Survey, ver: number): LaidWay {
  const line = (text: string | null | undefined) => decodePath(text, SURVEY_PRECISION),
    pts = line(s.points),
    [start, end] = [line(s.tail), line(s.lead)],
    // (0: in the middle of the line there; else 1 and the place)
    side = (s.side ?? []).slice(1),
    from = side.shift() ? lngLat(side.splice(0, 2)) : null,
    to = side.shift() ? lngLat(side.splice(0, 2)) : null;
  return {
    ...{ pts, cum: s.cum ?? cumKm(pts), sideFrom: from, sideTo: to, ver },
    ...{ shape: shapeOf([pts, from && [from], to && [to], start, end]) },
    beyond:
      start.length || end.length || s.before != null || s.after != null
        ? { start, end, before: s.before ?? null, after: s.after ?? null }
        : null,
  };
}
const SURVEY_PRECISION = 7;
const hop = (h: wire.Hop, ver: number) => ({
  from: coord(lngLat(h.from)),
  to: coord(lngLat(h.to)),
  dep: h.dep,
  arr: h.arr,
  nextSeq: h.seq,
  way: display(h.way, ver),
});
/** An answer that cannot be read leaves all as it is without it. Never logged: the question says where they are. */
function quietly<T>(ask: () => T): T | null {
  try {
    return ask();
  } catch {
    return null;
  }
}
const ridesOf = (plan: wire.Plan | null): wire.Trip[] => plan?.hops.map((hop) => ({ id: plan.id, hop })) ?? [];
let trackers = 0;
export class OwnVehicle {
  status: wire.Reply | null = null;
  private readonly tracker = ++trackers;
  private fixed = false;
  private said = 'null';
  private piece: wire.Sample | null = null;
  private plan: wire.Plan | null = null;
  /** Which question for tracks is the last one: an answer to one before it counts no more. */
  private readonly turns = { know: 0, plan: 0 };
  private ver = 0;
  /** Where the tracks lie, once the page has any (app/own-rails.ts); `mine`: the vehicle they are in, once that is known. No promise, or null in it: a way is as it was sent. */
  tracks: (rides: wire.Trip[], linked: boolean, mine: string | null) => Promise<wire.Hop[] | null> | null = () => null;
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
    // (they are found to be in the ride that is told of already: that asks for its tracks)
    if (!this.ver && this.plan && this.status?.id === this.plan.id) this.tracks(ridesOf(this.plan), true, this.plan.id);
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
    if (!near) return;
    const told = near.map((i) => nearOf(whole[i], lengthOf(whole[i]), isLive(whole[i])));
    this.onTracks('know', told, (hops) => this.ask('know', { near: told.map((n, i) => ({ ...n, hop: hops[i] })) }));
  }
  follow(plan: wire.Plan | null) {
    const said = JSON.stringify(plan);
    if (said !== this.said) this.tell(plan, said);
  }
  private tell(plan: wire.Plan | null, said: string) {
    const was = this.said;
    [this.said, this.plan] = [said, plan];
    this.onTracks(
      'plan',
      ridesOf(plan),
      // (not taken: it is told again)
      (hops) => this.ask('plan', { plan: plan && { ...plan, hops } }) ?? (this.said = was),
    );
  }
  /** There are tracks now, or others than before: the followed ride is on them at once, the vehicles around with the next answer. */
  tracksCame(ver: number) {
    this.ver = ver;
    if (this.plan) this.tell(this.plan, this.said);
  }
  /** The rules measure along the tracks that the map draws the vehicle on. Those are looked for in the worker; without any they are told at once of the ways as they were sent. */
  private onTracks(what: 'know' | 'plan', rides: wire.Trip[], tell: (hops: wire.Hop[]) => void) {
    const turn = ++this.turns[what],
      sent = rides.map(({ hop }) => hop),
      asked = rides.length ? this.tracks(rides, what === 'plan', this.status?.id ?? null) : null;
    if (!asked) return tell(sent);
    void asked.then((hops) => {
      if (turn === this.turns[what]) tell(hops ?? sent);
    });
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
    this.turns.know++;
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
    const line = leg.line ?? trip?.line,
      at = (p?: number[]) => p && coord(lngLat(p)),
      plan = quietly(() => wire.prepare(ask, q).plan);
    return (
      plan && {
        ...plan,
        hops: plan.hops.map((h) => ({ ...h, marks: marksOf(line, at(h.from), at(h.to), at(h.onward?.to)) })),
      }
    );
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
        ...hop(h, this.ver),
        point: undefined,
        laidPoint: null,
        frac: null,
        t: null,
        goesOn: !!o,
        behind: h.behind ? display(h.behind, this.ver) : undefined,
        onward: o && {
          $typeName: 'kante.v1.Onward',
          nextSeq: o.seq,
          to: coord(lngLat(o.to)),
          dep: o.dep,
          arr: o.arr,
          way: display(o.way, this.ver),
        },
      };
    return { rec, f: on.share, speed: on.speed, jumped: on.jumped, entry: on.isEntering };
  }
}
