// The journeys of one trip: the shared rules decide what is asked for, what of the answer is on show and when it is asked again
// (engine/rust/crates/rules/src/plan.rs). Here the engine on this device is asked, and the journeys are kept under the numbers that the rules know them by.
import { create, fromBinary, toBinary } from '@bufbuild/protobuf';
import { KANTE } from './engine.ts';
import { journeyOf, missed, cancelled, noTimetable, rideLegs, ridesOf, type Journey } from './engine-journey.ts';
import { ChoiceSchema, PlanOptionsSchema, PlanRequestSchema } from './gen/kante/v1/engine_pb.js';
import type { WantedChange } from './kante-api.ts';
import { nowMs } from './now.ts';
import { step, stop, type Ask, type Did, type Fault, type Reply, type Row, type Show, type Trip } from './plan-wire.ts';
import { loadRules, type Rules } from './rules.ts';
import type { RoutingOptions } from './settings-store.ts';
import type { JourneyVia } from './shared-journey.ts';

export interface JourneyOptions {
  list: Journey[];
  walk: Journey | null;
  best: Journey;
  shared?: Journey | null;
  /** What is no longer as it was in the shared one. */
  changes?: WantedChange[];
  earlier: boolean;
  later: boolean;
  /** Planned through these: the trip's vias may be fewer by now (those behind you are gone). */
  via?: JourneyVia | null;
  /** What was asked for. */
  trip?: Trip;
  /** One journey was looked for, whatever else there is. */
  held?: boolean;
  /** Who has more of them. */
  planner?: Planner;
}
const text = (bytes: Uint8Array) => btoa(Array.from(bytes, (b) => String.fromCharCode(b)).join(''));
export const optionsText = (o: RoutingOptions) => text(toBinary(PlanOptionsSchema, create(PlanOptionsSchema, o)));

type Join = () => Promise<{ journeys: Journey[] | null; trip: Trip }>;
/** The reply to nothing at all. */
const NOTHING = { say: [], paged: null, open: null, locate: false, show: {} } as unknown as Reply;

let planners = 0,
  journeys = 0;
export class Planner {
  private readonly id = ++planners;
  /** There from the first thing on that happens. */
  private rules?: Rules;
  private rows = new Map<number, Journey>();
  private work?: AbortController;
  private changes?: WantedChange[];
  private days?: { from: string; to: string };
  private trip?: Trip;
  show?: Show;
  options: JourneyOptions | null = null;
  selected: Journey | null = null;
  /** Why the engine gave no answer, in its own words. */
  error: unknown;

  /** Tells the rules of one thing that happened, and asks the engine until they have what they need. The last reply is not `done` where something else is asked for by now.
   *  `join`: finds the ways onto a friend's trains, and the trip as it is asked for with them. */
  async did(did: Did, trip?: Trip, join?: Join): Promise<Reply> {
    try {
      this.rules ??= await loadRules();
      return await this.run(did, trip, join);
    } catch (e) {
      // (the rules did not take the message, or are not there: said like any other failure)
      console.error('The journey rules:', (this.error = e));
      const back = !!did.plan?.stays && did.plan.stays !== 'no';
      return { ...NOTHING, done: true, back, show: { ...NOTHING.show, phase: 'failed', why: 'engine', retry: true } };
    }
  }
  private async run(did: Did, trip?: Trip, join?: Join): Promise<Reply> {
    let reply = this.step(did, trip);
    if (reply.ask && !did.more && trip) this.trip = trip;
    while (reply.ask) {
      const { ask } = reply;
      const answer = await this.answer(ask, join);
      // (whether the timetable has that day at all)
      if (did.more || !answer.did.answer?.rows?.length) {
        const meta = await KANTE?.ready(!did.more).catch(() => null);
        if (meta) this.days = { from: meta.validFrom, to: meta.validTo };
      }
      if (answer.trip) this.trip = answer.trip;
      reply = this.step(answer.did, answer.trip);
    }
    return reply;
  }
  /** The number of `j`, one of the journeys here. */
  private key = (j: Journey | null) => [...this.rows].find(([, x]) => x === j)?.[0];
  choose(j: Journey) {
    const key = this.key(j);
    if (key != null) this.step({ choose: key });
  }
  clear() {
    if (this.rules) this.step({ clear: true });
    this.options = null;
  }
  end() {
    this.work?.abort();
    if (this.rules) stop(this.rules, { id: this.id });
  }

  private step(did: Did, trip?: Trip): Reply {
    const reply = step(this.rules!, {
        id: this.id,
        now: nowMs() / 1000,
        trip,
        days: this.days,
        did,
      }),
      { show } = reply,
      of = (key: number | null) => (key == null ? null : (this.rows.get(key) ?? null));
    this.show = show;
    if (reply.cancel) this.work?.abort();
    const shown = [...show.list, show.walk, show.selected, show.aboard];
    for (const key of this.rows.keys()) if (!shown.includes(key)) this.rows.delete(key);
    this.selected = of(show.selected);
    if (show.phase === 'loaded' && (reply.done || reply.paged) && !reply.back)
      // (a page is added to the same list)
      this.options = Object.assign(reply.paged ? (this.options ?? {}) : {}, {
        list: show.list.map((key) => of(key)!),
        walk: of(show.walk),
        best: of(show.best)!,
        shared: of(show.wanted),
        changes: this.changes,
        earlier: show.earlier,
        later: show.later,
        held: show.link || show.wanted != null,
        ...(reply.done && { trip: this.trip }),
        planner: this,
      });
    return reply;
  }
  private take(j: Journey, walk: boolean): Row {
    this.rows.set(++journeys, j);
    const ride = rideLegs(j)[0];
    return {
      key: journeys,
      id: j.id,
      rides: ridesOf(j),
      dep: j.dep,
      arr: j.arr,
      ride: ride && (ride.from?.dep ?? j.dep),
      transfers: j.transfers,
      missed: missed(j),
      cancelled: cancelled(j),
      guess: j.parts.some((p) => p.type === 'walk' && p.approximate),
      walk,
    };
  }
  private async answer(ask: Ask, join?: Join): Promise<{ did: Did; trip?: Trip }> {
    const { id } = ask;
    this.error = undefined;
    try {
      if (ask.join) {
        const found = await join!();
        if (!found.journeys)
          return {
            did: { failed: { id, fault: 'noMeeting' } },
            trip: found.trip,
          };
        return {
          did: {
            answer: {
              id,
              rows: found.journeys.map((j) => this.take(j, false)),
            },
          },
          trip: found.trip,
        };
      }
      if (!KANTE)
        throw Object.assign(new Error('engine.js not loaded'), {
          reason: 'off',
        });
      const work = (this.work = new AbortController()),
        bytes = Uint8Array.from(atob(ask.request), (c) => c.charCodeAt(0)),
        res = await KANTE.plan(fromBinary(PlanRequestSchema, bytes), work.signal);
      if (!res) return { did: { failed: { id, fault: 'refused' } } };
      const choice = res.choice && create(ChoiceSchema, res.choice);
      if (!work.signal.aborted) this.changes = choice?.changes;
      const row = (walk: boolean) => (j: Parameters<typeof journeyOf>[0]) =>
        this.take(Object.assign(journeyOf(j), ask.omitsVia && { viaLeftOut: true }), walk);
      return {
        did: {
          answer: {
            id,
            rows: [...res.journeys.map(row(false)), ...(res.walkOnly ? [row(true)(res.walkOnly)] : [])],
            choice: choice && text(toBinary(ChoiceSchema, choice)),
            earlier: res.earlier,
            later: res.later,
            realtime: res.realtime,
          },
        },
      };
    } catch (e) {
      this.error = e;
      const fault: Fault = noTimetable(e)
        ? 'outside'
        : KANTE?.failure(e) === 'refused'
          ? 'refused'
          : (e as { reason?: string } | null)?.reason === 'off'
            ? 'off'
            : 'down';
      return {
        did: {
          failed: { id, fault, message: (e as Error | null)?.message ?? '' },
        },
      };
    }
  }
}

/** The page's own. Each card, add-on and saved journey has one for itself. */
export const foreground = new Planner();
