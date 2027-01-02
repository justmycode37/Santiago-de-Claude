// The followed journey and the shared rules (docs/shared-logic.md#following-live): `follow` tells them how things stand, and does what they ask for.
import * as FollowWire from '../follow-wire.ts';
import { lngLat } from '../geo.ts';
import { KANTE, type KanteAsk } from '../engine.ts';
import { KanteJourney, type JourneyRide } from '../engine-journey.ts';
import { coord, type Walk, type WalkRequestSchema } from '../kante-api.ts';
import { CLOCK, engineNow, nowMs } from '../now.ts';
import { loadRules, rulesNow } from '../rules.ts';
import { SETTINGS } from '../settings.ts';
import { walkWords } from '../told.ts';
import { onForgotten } from './geo-core.ts';
import {
  addWay,
  spareOf,
  takeLaid,
  toldSteps,
  walkEnds,
  type JourneyRideStep,
  type JourneyStep,
} from './journey-steps.ts';
import { scheduleProgress } from './live-line.ts';
import { fixComing, gpsOn, recentFixList } from './location.ts';
import { map } from './map.ts';
import { OWN, ownOn } from './own-vehicle.ts';
import { goToStep } from './pill.ts';
import { ridden } from './ride-trouble.ts';
import { destMarker } from './search.ts';
import { queueSheet } from './sheet-content.ts';
import { journey, searchState, sheet, tracking, type JourneyDest } from './state.ts';

export interface TrackState extends Omit<FollowWire.On, 'missed'> {
  missed: JourneyRideStep | null;
  /** The last place on the journey that a fix was good enough for. */
  sure: FollowWire.Position | null;
}
const latLon = ([lon, lat]: LngLat) => [lat, lon];

// MARK: How things stand

/** One journey is followed at a time. Its plans are told apart by their steps: one put back is the one that it was. */
const ID = 1;
let plans = 0,
  followed: JourneyDest | null = null,
  since = 0;
const planNo = new WeakMap<JourneyStep[], number>();

function ask(now: number, more: Partial<FollowWire.Now>): FollowWire.Reply | null {
  const rules = rulesNow(),
    { steps, conn, dest } = journey,
    told = toldSteps(steps);
  if (!told) return null;
  if (!rules) {
    void loadRules().then(scheduleProgress, () => {});
    return null;
  }
  if (!planNo.has(steps)) planNo.set(steps, ++plans);
  const following = document.body.classList.contains('following'),
    options = KanteJourney.options(),
    { extraChangeMin, alightBuzz } = SETTINGS.prefs();
  const q: FollowWire.Now = {
    id: ID,
    now,
    offset: CLOCK.offset(),
    seen: !document.hidden,
    hidden: document.hidden,
    online: navigator.onLine !== false,
    located: fixComing(),
    timetableOnly: !!KANTE?.timetableOnly?.(),
    browsing: !following,
    offers: !!conn && !!dest && !journey.list && gpsOn(),
    alight: ownOn && !!alightBuzz && following,
    journey: planNo.get(steps)!,
    version: told.version,
    engineNow: engineNow() * 1000 + now - nowMs(),
    destination: destMarker.at && latLon(destMarker.at),
    startsElsewhere: !!(searchState.tripStart || journey.origin?.query),
    pace: options.walkSpeed,
    marginS: (extraChangeMin || 0) * 60,
    options: JSON.stringify(options),
    fixes: recentFixList().map((f) => ({ ...f, ll: latLon(f.ll) })),
    ridesSince: since,
    own: ownOn ? OWN.tracker : null,
    ...more,
  };
  try {
    const reply = FollowWire.step(rules, q);
    return reply.needsTrip ? FollowWire.step(rules, { ...q, trip: told.trip }) : reply;
  } catch (e) {
    console.error('following', (e as Error).message); // (the rules never quote a place)
    return null;
  }
}

// MARK: What comes of it

/** Who does what the rules ask for. */
export const hosts = {
  /** The ride they have to get off now, or none any more. `rings`: it is said now, once for each ride (own-ride.ts). */
  getOff: (_ride: JourneyRide | null, _rings: boolean): void => {},
  /** Another vehicle than planned: the offer of it that stands, and one they took that came to nothing (pill.ts). */
  offer: (_offer: FollowWire.Offer | null): void => {},
  lost: (): void => {},
  /** The live times are due; and it is over (journey-nav.ts). */
  hear: (_ask: FollowWire.Hear): unknown => null,
  over: (): void => {},
  look: (_ask: FollowWire.Look): unknown => null,
  plan: (_ask: FollowWire.Plan): unknown => null,
  /** They took the offer of another vehicle, which the trip goes by from now on. */
  onto: (_on: FollowWire.Onto): void => {},
  /** All that the page shows of the trip's times, and what is to be done where that was something else before. */
  shows: (): string => '',
  times: (_before: string): void => {},
  /** What only they know of a via, or nothing any more; and the other way they want, to be planned now (live-line.ts). */
  question: (_ask: FollowWire.ViaAsked | null): void => {},
  another: (_way: FollowWire.Way): void => {},
};
let shown: FollowWire.Show | null = null;
/** How it was when it was last told. */
export const lastView = () => shown;
/** How it is at this time. Nothing comes of it. */
export const trackingView = (now = nowMs()) => ask(now, { peek: true })?.show;

/** Tells the rules how things stand, and what came of what they asked for. Called whenever something happened, and with each tick. */
export function follow(did: Partial<FollowWire.Did> = {}): FollowWire.Reply | null {
  // (nobody is asked while a plan is made: what is to be forgotten then goes with all the rest)
  if (journey.dest !== followed || (did.forget && !journey.steps.length)) {
    const rules = rulesNow();
    if (rules) FollowWire.stop(rules, { id: ID });
    [followed, since] = [journey.dest, recentFixList().at(-1)?.t ?? 0];
  }
  const reply = ask(nowMs(), { did });
  if (reply?.lost) hosts.lost();
  if (reply?.take) return reply;
  const before = reply?.show?.trip?.shown?.journey ? hosts.shows() : null;
  show(reply?.show ?? null, !!reply?.alarms.some((a) => a.kind === 'now'));
  if (!reply) return null;
  if (reply.hear) hosts.hear(reply.hear);
  if (reply.walk) askWalk(reply.walk);
  if (before != null) hosts.times(before);
  if (reply.onto) hosts.onto(reply.onto);
  if (reply.look) hosts.look(reply.look);
  if (reply.plan) hosts.plan(reply.plan);
  if (reply.show?.over) hosts.over();
  const way = reply.another;
  if (way) queueMicrotask(() => hosts.another(way)); // (it takes the journey away that is being drawn)
  return reply;
}
function show(view: FollowWire.Show | null, rings: boolean) {
  const steps = journey.steps,
    on = view?.track,
    rideAt = (i: number | null | undefined) => (i == null ? null : (steps[i] as JourneyRideStep));
  shown = view;
  tracking.track = on ? { ...on, missed: rideAt(on.missed), sure: view!.onward.sure } : null;
  if (view) {
    steps.forEach((st, i) => {
      if (st.type !== 'ride') return;
      ridden[view.riding.includes(i) ? 'add' : 'delete'](st.s);
    });
    if (view.trip) stepsNow(view.trip);
  }
  if (view?.lead) map.goAlong({ trip: view.lead });
  else if (!document.body.classList.contains('following')) map.goAlong({ trip: null });
  hosts.offer(view?.offer ?? null);
  hosts.question(view?.question ?? null);
  hosts.getOff(rideAt(view?.getOff)?.s ?? null, rings);
  if (on && !on.off && on.missed == null && on.i !== tracking.autoStep) {
    tracking.autoStep = on.i;
    if (nowMs() - tracking.userPickedAt > 20000 && !journey.list) goToStep(on.i, true);
  }
}
/** The steps are as the rules say now. The sheet says it at once of a walk from where they are. */
function stepsNow(trip: FollowWire.Laid) {
  const says = () =>
      journey.steps.map((st) =>
        st.reroute ? `${Math.floor(st.reroute.eta / 60000)}|${st.type === 'change' ? spareOf(st).level : ''}` : '',
      ),
    was = says();
  if (takeLaid(journey.steps, trip)) [tracking.geoVersion, journey.routeKey] = [tracking.geoVersion + 1, ''];
  if (says().some((now, i) => was[i] && now !== was[i])) queueSheet(true);
}
/** The way on from where they are, to where the walk goes. */
function askWalk({ id, step, from, heading, time, limitS }: FollowWire.WalkAsk) {
  const { steps } = journey,
    st = steps[step],
    [, end] = walkEnds(st);
  const body: KanteAsk<typeof WalkRequestSchema> = {
    from: { pos: coord(lngLat(from)), ...(heading != null && { heading: Math.round(heading) }) },
    to: { pos: coord(lngLat(st.laid.goal!)), ...end },
    options: KanteJourney.options(),
    time,
    ...(limitS != null && { limitS }),
  };
  const told = (walk?: Walk, refused = false) => {
    const w = walk && KanteJourney.routed(walk),
      line = w?.coords.map(latLon),
      take = follow({
        walk: { id, line, approximate: !!w && (w.approx || !!w.noPath), start: w?.approxTo, refused },
      })?.take;
    if (!take || !w) return scheduleProgress();
    const { walked, ends } = take;
    addWay(steps, { step: take.step, ends, walk: walkWords(walk), walked }, [w], w.floors);
    follow();
    if (sheet.focus?.step === take.step) sheet.focus = null;
    journey.routeKey = '';
    queueSheet(true);
    scheduleProgress();
  };
  KANTE.walk(body).then(
    (walk) => told(walk),
    (e) => told(undefined, KANTE.failure(e) === 'refused'),
  );
}
export function start() {
  const again = () => void (journey.conn && follow());
  CLOCK.onChange(again);
  SETTINGS.onChange(again);
  document.addEventListener('visibilitychange', () => document.hidden && again());
  onForgotten((switched) => void follow({ forget: { switched } }));
}
