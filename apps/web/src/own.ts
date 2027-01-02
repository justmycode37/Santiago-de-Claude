// The vehicle the traveller sits in, as the shared rules look for it. The phone's fixes, map and trip answers stay in this browser.
import type { Fix } from './gps-filter.ts';
import type { JourneyRide } from './engine-journey.ts';
import { ll, lls, modeWord, type Coord, type Line, type StopCall, type Trip } from './kante-api.ts';
import { lngLat } from './geo.ts';
import type { Rules } from './rules.ts';
import * as wire from './own-wire.ts';

export const tripKey = (x: { tripId: string; serviceDate: string }) => `${x.tripId}|${x.serviceDate}`;
const placeOf = (c: Coord) => lngLat(ll(c));
const call = (c: StopCall): wire.Call => ({
  seq: c.seq,
  arr: c.arr,
  dep: c.dep,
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
/** An answer that cannot be read leaves all as it is without it. Never logged: the question says where they are. */
function quietly<T>(ask: () => T): T | null {
  try {
    return ask();
  } catch {
    return null;
  }
}
/** What the map has of the vehicles (`hit` in docs/map-engine.md), as it gives it. */
export interface OwnMap {
  /** Those round a place, on their tracks; without one only the one they are in. */
  near(at: LngLat | null): string | undefined;
  /** How far along its hop each is drawn. */
  shown(): string | undefined;
  /** It lays this ride on its tracks: there it is a little later (`plan`). */
  lay(plan: wire.Plan | null): void;
  plan(): string | undefined;
  /** Where the dot is. */
  dot(): LngLat | null;
  /** Takes what it draws of the one they are in. - Returns: false: it has to be told all of it */
  carry(told: string): boolean;
  /** How long one is. */
  length(key: string, line: Partial<Line> | null | undefined): number;
}
const read = <T>(text: string | undefined): T | null => (text ? (JSON.parse(text) as T) : null);
let trackers = 0;
export class OwnVehicle {
  status: wire.Reply | null = null;
  readonly tracker = ++trackers;
  /** The last fix that was told. */
  private at: LngLat | null = null;
  private said = 'null';
  private plan: wire.Plan | null = null;
  private laid = '';
  private carries = false;
  private anew = false;
  private readonly rules: () => Rules | undefined;
  private readonly clocks: () => { engine: number; device: number };
  private readonly map: OwnMap;
  constructor(rules: () => Rules | undefined, clocks: () => { engine: number; device: number }, map: OwnMap) {
    [this.rules, this.clocks, this.map] = [rules, clocks, map];
  }
  private ask(op: wire.Op, more: Partial<wire.Track> = {}) {
    const rules = this.rules();
    if (!rules) return null;
    const reply = quietly(() => wire.track(rules, { ...this.clocks(), ...more, op, tracker: this.tracker }));
    if (reply) this.status = reply;
    return reply;
  }
  fix(f: Fix) {
    const dot = this.map.dot(),
      fix = { at: lngLat(f.ll), accuracy: f.acc, t: f.t / 1000, speed: f.speed, course: f.course },
      shown = read<wire.Shown[]>(this.map.shown()) ?? [];
    if (this.ask('fix', { fix, shown, dot: dot && lngLat(dot) })) this.at = f.ll;
  }
  /** What the phone feels near their stop: the rules count the steps in it, and know by them who has got off where no fix says so. */
  felt(felt: wire.Felt[]) {
    this.ask('motion', { felt });
  }
  /** The map knows other vehicles, or has found the tracks of some. */
  know() {
    const { at, plan, status } = this;
    if (!at) return;
    const near =
      status?.isLooking || status?.id ? read<wire.Near[]>(this.map.near(status.isLooking ? at : null)) : null;
    if (near) this.ask('know', { near });
    const laid = this.map.plan();
    if (!plan || !laid || laid === this.laid) return;
    const { id, hops } = read<wire.Plan>(laid)!;
    if (id === plan.id && this.ask('plan', { plan: { ...plan, hops } })) this.laid = laid;
  }
  /** At once as it was sent, and once more when the map has it on its tracks: the rules measure along those that it is drawn on. */
  follow(plan: wire.Plan | null) {
    const said = JSON.stringify(plan);
    if (said === this.said || !this.ask('plan', { plan })) return; // (not taken: it is told again)
    [this.said, this.plan, this.laid] = [said, plan, ''];
    this.map.lay(plan);
  }
  look() {
    this.ask('status');
  }
  /** A frame is about to be drawn: the map has the one they are in where their phone has it. */
  draw() {
    if (!this.status?.id && !this.carries) return;
    const told = this.ask('draw', { anew: this.anew })?.drawn ?? NOBODY;
    this.carries = told !== NOBODY;
    this.anew = !this.map.carry(told);
  }
  /** Nothing is known of where they are. (Also where the rules cannot be asked: `status` says so then.) */
  reset() {
    this.at = this.status = null;
    this.ask('reset');
  }

  /** The ride of a followed journey, as the rules take it: by its trip as the engine answered it last, else as it was planned. */
  planOf(ride: JourneyRide, n: number, trip: Trip | null | undefined): wire.Plan | null {
    const leg = ride.legs[n],
      before = ride.legs[n - 1],
      ask = this.rules(),
      line = leg?.line ?? trip?.line;
    if (!leg?.from || !leg.to || !ask) return null;
    const q: wire.Prepare = {
      leg: service(leg, [leg.from, ...leg.intermediate, leg.to]),
      trip: trip && service(trip, trip.calls, trip.liveInfo),
      length: this.map.length(tripKey(leg), line),
      from: leg.from.seq,
      to: leg.to.seq,
      follows: before && tripKey(before),
      mode: modeWord(line?.mode),
    };
    const plan = quietly(() => wire.prepare(ask, q).plan);
    return plan && { ...plan, hops: plan.hops.map((hop) => ({ ...hop, name: line?.name ?? null })) };
  }
  /** Which of the rides they are in, or get into next. */
  select(legs: wire.Leg[], now: Omit<wire.Select, 'legs' | 'id'>): number | null {
    const ask = this.rules();
    return ask ? quietly(() => wire.select(ask, { ...now, legs, id: this.status?.id })) : null;
  }
}
const NOBODY = '{"own":null}';
