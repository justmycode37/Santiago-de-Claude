// The followed journey and the shared rules (docs/shared-logic.md#following-live): `follow` tells them how things stand, and does what they ask for.
import * as FollowWire from '../follow-wire.ts';
import { KANTE, type KanteAsk } from '../engine.ts';
import { KanteJourney, type JourneyRide } from '../engine-journey.ts';
import { cumOf, lengthKm } from '../geo.ts';
import { coord, type Walk, type WalkRequestSchema } from '../kante-api.ts';
import { KANTE_LIVE } from '../live.ts';
import { isLiveTrip } from '../live-position.ts';
import { CLOCK, nowMs } from '../now.ts';
import { lngLat } from '../own.ts';
import { loadRules, rulesNow } from '../rules.ts';
import { SETTINGS } from '../settings.ts';
import { onForgotten } from './geo-core.ts';
import {
  applyLiveTimes,
  footEnd,
  hasForecast,
  journeyEnd,
  legEnd,
  liveMs,
  modeOf,
  rolling,
  routedSpan,
  spareOf,
  stopKms,
  viaInputs,
  wayKnown,
  type JourneyChangeStep,
  type JourneyRideStep,
  type JourneyStep,
  type JourneyWalkStep,
} from './journey-steps.ts';
import { rideTrip } from './live-engine.ts';
import { scheduleProgress } from './live-line.ts';
import { fixComing, fixTime, gpsOn, recentFixList, walkCourse } from './location.ts';
import { OWN, ownOn } from './own-vehicle.ts';
import { goToStep } from './pill.ts';
import { lineKey, tripKey } from './ride-facts.ts';
import { ridden, rideTrouble } from './ride-trouble.ts';
import { newWalkRev, walkGoal } from './routing.ts';
import { destMarker } from './search.ts';
import { queueSheet } from './sheet-content.ts';
import { journey, searchState, sheet, tracking, type JourneyDest } from './state.ts';
import { rideGone, stepLine, vehicleState, walkedPoints } from './tracking.ts';

type FootStep = JourneyWalkStep | JourneyChangeStep;
export interface TrackState extends Omit<FollowWire.On, 'missed'> {
  missed: JourneyRideStep | null;
  /** The last place on the journey that a fix was good enough for. */
  sure: FollowWire.Position | null;
}
const isFoot = (st: JourneyStep): st is FootStep => st.type === 'walk' || st.type === 'change';
const latLon = ([lon, lat]: LngLat) => [lat, lon];

// MARK: How things stand

/** One journey is followed at a time. Its plans are told apart by their steps: one put back is the one that it was. */
const ID = 1;
let plans = 0,
  followed: JourneyDest | null = null,
  since = 0;
const planNo = new WeakMap<JourneyStep[], number>();

function guesses(st: JourneyStep, km: number[]): FollowWire.Span[] {
  if (st.type === 'ride') return [];
  let from = 0;
  const out: FollowWire.Span[] = [],
    guess = (a: number, b: number) => b > a && out.push({ a: km[a], b: km[b] });
  for (const { coords, guess: is } of st.walked ?? []) {
    if (is) guess(from, from + coords.length - 1);
    from += coords.length;
  }
  for (const [k, line] of (st.lines ?? []).entries()) {
    const w = st.walks?.[k],
      end = from + line.length - 1;
    if (!w || w.approx) guess(from, end);
    else if (w.approxTo != null || w.approxFrom != null) {
      const [a, b] = routedSpan(w, line.length);
      guess(from, from + a);
      guess(from + b, end);
    }
    from = end + 1;
  }
  return out;
}
const MODES: Record<string, FollowWire.Mode> = {
  train: 'train',
  bus: 'local',
  tram: 'local',
  boat: 'local',
  cable: 'local',
};
const layout = () =>
  journey.steps.map((st): FollowWire.Line => {
    const line = stepLine(st),
      km = cumOf(line),
      floors = (points: LngLat[], known?: (number | null)[]) => known ?? points.map(() => null);
    return {
      mode: st.type === 'ride' ? (MODES[modeOf(st.s.line?.category ?? '')] ?? 'other') : 'foot',
      points: line.map(latLon),
      km: km.slice(0, line.length),
      walked: walkedPoints(st),
      guesses: guesses(st, km),
      stops: st.type === 'ride' && st.stops?.length ? stopKms(st) : [],
      levels: st.walks
        ? [
            ...(st.walked ?? []).flatMap((w) => floors(w.coords, w.levels)),
            ...st.walks.flatMap((w, k) => floors(st.lines![k], w?.levels)),
          ]
        : [],
    };
  });
const stepNo = (st: JourneyStep | null | undefined) => {
  const i = st ? journey.steps.indexOf(st) : -1;
  return i < 0 ? null : i;
};
function rideNow(st: JourneyRideStep, i: number, now: number): FollowWire.Live {
  const { s } = st,
    trouble = rideTrouble(s);
  return {
    t0: liveMs(s.from, 'dep') ?? st.t0,
    t1: liveMs(s.to, 'arr') ?? st.t1,
    cancelled: trouble === 'cancelled',
    skipFrom: trouble === 'from',
    skipTo: trouble === 'to',
    vehicleKm: st.stops?.length ? vehicleState(st, now)?.km : null,
    measured: rideGone(s) === 'measured',
    forecast: !!hasForecast(s.from, 'dep') && !!rideTrip(s, 0),
    onboard: !!s.legs[0]?.onboard,
    key: `${i}|${s.from?.quay?.id ?? ''}|${s.from?.quay?.label ?? ''}`,
    departureKey: s.from?.quay?.id,
    arrivalKey: s.to?.quay?.id,
    from: st.depLL && latLon(st.depLL),
    to: st.arrLL && latLon(st.arrLL),
    line: lineKey(s.legs[0]?.line),
    live: !!s.live?.some((k) => !!k.trip && KANTE_LIVE.isLive(KANTE_LIVE.liveInfoOf(k.trip))),
    legs: s.legs.map((leg, n) => ({
      key: tripKey(leg),
      to: leg.to?.seq ?? 0,
      cancelled: s.live?.[n]?.trip?.cancelled ?? leg.cancelled ?? false,
      end: legEnd(s, n),
      heard: s.live?.[n]?.at || null,
      live: !!s.live?.[n]?.trip && isLiveTrip(s.live[n].trip),
      plannedLive: s.stops.some((c) => c.live),
      stops: [...(s.seqIdx?.[n] ?? [])].flatMap(([seq, k]) => {
        const call = st.stopIdx.indexOf(k);
        return call < 0 ? [] : [{ seq, call }];
      }),
    })),
    calls: (st.stopIdx ?? []).map((k) => {
      const c = s.stops[k];
      return {
        at: liveMs(c, 'arr') ?? liveMs(c, 'dep'),
        dep: liveMs(c, 'dep'),
        skipped: !!c?.skipped,
        station: c?.quay?.stationId,
      };
    }),
  };
}
function footNow(st: JourneyStep): FollowWire.Live {
  if (!isFoot(st)) return { t0: st.t0, t1: st.t1 };
  const end = footEnd(st),
    climbs = (w: NonNullable<FootStep['walks']>[number]) =>
      !!w?.facts && w.facts.stairsDown + w.facts.stairsUp + w.facts.lifts + w.facts.escalators > 0;
  return {
    t0: st.t0,
    t1: st.t1,
    walkMs: st.type === 'change' ? st.walkMin * 60000 : null,
    change: st.type === 'change',
    finalWalk: st.type === 'walk' && !!st.final,
    routed: !!st.walks?.some((w) => w?.net && !w.approx),
    indoor: !!st._modelDrawn,
    climbs: !!st.floors?.length || !!st.walks?.some(climbs),
    locked: !!st._modelDrawn || !!(st.lines && st._askFor === st.lines && st._netFor !== st.lines),
    next: stepNo(st.nextRide),
    side: st.via,
    stations: st.engineWalks?.map((w) => w.to?.quay?.stationId ?? ''),
    to: end && latLon(end),
    pieces: st.walked
      ? st.lines.map((line, k) => ({
          km: lengthKm(line),
          metres: st.walks?.[k]?.dist,
          seconds: st.walks?.[k]?.walkS,
          straight: st.walks?.[k]?.walkS == null,
        }))
      : [],
  };
}
function ask(now: number, more: Partial<FollowWire.Now>): FollowWire.Reply | null {
  const rules = rulesNow(),
    { steps, conn, dest } = journey;
  if (!steps.length) return null;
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
    version: tracking.geoVersion,
    steps: steps.map((st, i) => (st.type === 'ride' ? rideNow(st, i, now) : footNow(st))),
    vias: viaInputs(),
    planned: conn?.t0,
    end: conn && journeyEnd(),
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
    return reply.needsLayout ? FollowWire.step(rules, { ...q, layout: layout() }) : reply;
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
  replace: (_ask: FollowWire.Replace): void => {},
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
  show(reply?.show ?? null, !!reply?.alarms.some((a) => a.kind === 'now'));
  if (!reply) return null;
  if (reply.hear) hosts.hear(reply.hear);
  if (reply.walk) askWalk(reply.walk);
  if (reply.replace) hosts.replace(reply.replace);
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
      rolling[view.rolling.includes(i) ? 'add' : 'delete'](st.s);
    });
    view.marks.forEach((m, i) => mark(steps[i], m));
  }
  hosts.offer(view?.offer ?? null);
  hosts.question(view?.question ?? null);
  hosts.getOff(rideAt(view?.getOff)?.s ?? null, rings);
  if (on && !on.off && on.missed == null && on.i !== tracking.autoStep) {
    tracking.autoStep = on.i;
    if (nowMs() - tracking.userPickedAt > 20000 && !journey.list) goToStep(on.i, true);
  }
}
function mark(st: JourneyStep, m: FollowWire.Mark) {
  st.seen = m.seen ?? undefined;
  st.got = m.got != null && m.place ? { at: m.got, ll: lngLat(m.place) } : undefined;
  if (!isFoot(st) || m.eta == null || m.rate == null || !m.walkS) return;
  const says = () => `${Math.floor((st.reroute?.eta ?? 0) / 60000)}|${st.type === 'change' ? spareOf(st).level : ''}`,
    was = st.reroute && says();
  if (st.reroute?.eta === m.eta && st.walkS === m.walkS) return;
  st.reroute = { eta: m.eta, sPerM: m.rate };
  if (st.walkS !== m.walkS)
    Object.assign(
      st,
      { walkS: m.walkS, ...wayKnown(st, st.walks ?? []) },
      st.type === 'change' ? { walkMin: m.minutes } : { min: m.minutes },
    );
  applyLiveTimes(journey.steps);
  if (says() !== was) queueSheet(true);
}
/** The way on from where they are, to where the walk goes. */
function askWalk({ id, step, from, time, limitS }: FollowWire.WalkAsk) {
  const st = journey.steps[step] as FootStep,
    end = st.ends?.at(-1)?.[1] ?? {},
    deg = walkCourse(fixTime());
  const body: KanteAsk<typeof WalkRequestSchema> = {
    from: { pos: coord(lngLat(from)), ...(deg != null && { heading: Math.round(deg) }) },
    to: {
      pos: coord(walkGoal(st, footEnd(st)!)),
      ...(end.quay && { quay: end.quay }),
      ...(end.exact && { exact: true }),
    },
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
    Object.assign(st, {
      walked: take.walked.map(({ points, ...pc }) => ({ ...pc, coords: points.map(lngLat) })),
      lines: [w.coords],
      walks: [w],
      floors: w.floors.length ? w.floors : null,
      kanteWalk: true,
      _modelDrawn: false,
      ends: [[{}, end]],
    });
    newWalkRev(st).done();
    tracking.geoVersion++;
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
