import { trainSplit } from '../train-split.ts';
import { distM, rideStopLabel } from '../geo.ts';
import { busExit, continuingStraight, type HillCue } from '../walk-start.ts';
import { PLATFORMS } from './platforms.ts';
import { gpsOn, onceHere, recentFixList, takenFix, userLngLat } from './location.ts';
import { setRoute } from './journey-map.ts';
import {
  endAt,
  fmtTime,
  lateMin,
  liveMs,
  movedOff,
  spareOf,
  stopName,
  stopUic,
  viaAhead,
  viaArrival,
  viaOnward,
  viaSpareOf,
  viasAt,
  viaStayAt,
  type JourneyRideStep,
  type JourneyStep,
} from './journey-steps.ts';
import {
  aboardNow,
  askViasDone,
  fromStop,
  startAgain,
  strayed,
  gpsPlace,
  journeyProgress,
  rideGone,
  stopKms,
  tripLayout,
  walkingGrade,
} from './tracking.ts';
import { rideTrip } from './live-engine.ts';
import { rideTrouble } from './ride-trouble.ts';
import { fmtDist } from '../util.ts';
import { h, kBadge, kDelay, quayOf } from './sheet.ts';
import { renderHead } from './sheet-content.ts';
import { keepShown, leaveFromHere, startJourney, updateProgress } from './pill.ts';
import { journey, tracking } from './state.ts';
import { viasOf } from '../shared-journey.ts';
import { dropVia } from './trip-ends.ts';
import { KANTE_LIVE, type KanteRunOrWait } from '../live.ts';
import { SETTINGS } from '../settings.ts';
import type { JourneyRide } from '../engine-journey.ts';
import type { StopCall } from '../kante-api.ts';
import { TRIP } from '../shell/trip-seam.ts';

type LiveLinePart = string | HTMLElement | null;
type LiveLine = {
  kind: 'off' | 'gps' | 'est';
  parts: LiveLinePart[];
  replan?: boolean;
  rest?: string;
  restLevel?: KanteRunOrWait['level'] | null;
  alight?: boolean;
  alightKey?: string;
};
const off = (...parts: LiveLinePart[]): LiveLine => ({ kind: 'off', parts, replan: true });
const gps = (parts: LiveLinePart[], extra?: Partial<LiveLine>): LiveLine => ({ kind: 'gps', parts, ...extra });
const est = (parts: LiveLinePart[]): LiveLine => ({ kind: 'est', parts });
const place = (name: string) => Object.assign(h('span', 'stop-name', name), { translate: false });
const guide = (title: string | LiveLinePart[], ...detail: LiveLinePart[]) => [
  h('span', 'guide-title', title),
  h('span', 'guide-detail', detail),
];
/** The same for the new look, in lines: what to do, where and with what, when, and what else to know. */
const steer = (title: string | LiveLinePart[], row: LiveLinePart[], meta: LiveLinePart[], ...below: LiveLinePart[]) => [
  h('span', 'guide-title', title),
  ...(
    [
      ['trip-way', row],
      ['trip-meta', meta],
    ] as const
  ).flatMap(([cls, l]) => (l.some(Boolean) ? [h('span', cls, l)] : [])),
  ...below.filter(Boolean).map((p) => h('span', 'trip-below', p)),
];
const strong = (text: string | null) => (text ? h('b', null, text) : null);
const lateTag = (m: number) => (m >= 2 ? kDelay(m) : '');
const boardingSign = (r: JourneyRideStep, q = quayOf(r, 'dep')) =>
  q?.label ? [q.word, q.label, q.sectors].filter(Boolean).join(' ') : null;
const boardIn = (r: JourneyRideStep, before: string, after: string, s = boardingSign(r)): LiveLinePart[] =>
  s ? [before + s + after] : [before, place(stopName(r.s.from)), after];
/** "Platform 3 A–C" in one piece: a line ends before it, never in it. */
const whole = (sign: string | null, tag: 'span' | 'b' = 'span') => (sign ? h(tag, 'trip-sign', sign) : null);
const leaves = (t: number, now: number, r?: JourneyRide, m = Math.round((t - now) / 60000)) =>
  m < 0 && r && rideGone(r) !== 'measured'
    ? `due ${fmtTime(t)} · no departure reported yet`
    : m > 0
      ? `in ${m} min`
      : m === 0
        ? 'leaving now'
        : `left ${-m} min ago`;
const depTail = (r: JourneyRideStep, q = quayOf(r, 'dep')): LiveLinePart[] => [
  lateTag(lateMin(r.s.from, 'dep')),
  q?.planned ? h('b', 'plat-move', ` · ${q.word} ${q.planned} → ${q.label}`) : null,
];
const hurry = (
  left: number,
  r: JourneyRideStep,
  now: number,
  sPerM?: number,
  stayS = 0,
  leftS = (r.t0! - now) / 1000 - stayS,
) =>
  leftS > -30 && leftS <= 1200
    ? KANTE_LIVE.runOrWait(leftS, sPerM != null ? left * sPerM : left / ((SETTINGS.prefs?.().walkKmh || 4.7) / 3.6))
    : null;
function brokenChange(now: number, from: number): { next: JourneyRide } | undefined {
  for (const [i, st] of journey.steps.entries()) {
    if (i < from) continue;
    if (st.type === 'change') {
      const arr = liveMs(st.prev.to, 'arr'),
        dep = liveMs(st.next.from, 'dep'),
        stayS = viaStayAt(st);
      const v = stayS ? viasAt(st).at(-1)! : null,
        a = v && viaArrival(journey.steps, v.kanteId, stayS, undefined, undefined, viasOf(v).length),
        stayEnd = (a?.i === i ? a.t : (arr ?? 0)) + stayS * 1000;
      if (arr != null && dep != null && (now < dep || now < arr || now < stayEnd) && spareOf(st).level === 'missed')
        return st;
    } else if (st.type === 'walk' && viaSpareOf(journey.steps, i)?.level === 'missed') {
      const r = viaOnward(journey.steps, i)!,
        there = st.via === 'to' ? endAt(st) : journey.steps[i - 1] && endAt(journey.steps[i - 1]);
      if (now < (r.t0 ?? 0) || now < (there ?? 0) + (viasAt(st)[0]?.stayS || 0) * 1000) return { next: r.s };
    }
  }
}
function busCue(ride: JourneyRideStep, walk: JourneyStep | undefined, aboard: boolean) {
  if (!walk || (walk.type !== 'walk' && walk.type !== 'change') || walk.reroute || !walk.walks?.[0]) return null;
  const s = ride.s,
    leg = s.legs.at(-1)!,
    trip = rideTrip(s, s.legs.length - 1, true);
  if (!trip || trip.tripId !== leg.tripId || trip.serviceDate !== leg.serviceDate) return null;
  const edges = PLATFORMS.get(stopUic(s.to))?.edges,
    end = edges && busExit(trip, s.to, edges, walk.walks[0]);
  return end
    ? h(
        'span',
        'guide-exit',
        aboard ? `When you get off, head toward the ${end} of the bus` : `Head toward the ${end} of the bus`,
      )
    : null;
}
function boardingDestination(r: JourneyRideStep) {
  const split = trainSplit(r.s.legs);
  return split ? h('span', null, 'Board the section for ', place(split.destination)) : place(r.s.headsign);
}
const boardingTo = (r: JourneyRideStep) => (trainSplit(r.s.legs) ? boardingDestination(r) : place(r.s.headsign));
const platMove = (r: JourneyRideStep, q = quayOf(r, 'dep')) =>
  q?.planned ? h('b', 'plat-move', `${q.word} ${q.planned} → ${q.label}`) : null;
function boarding(
  r: JourneyRideStep,
  now: number,
  distance?: number,
  cue?: HTMLElement | null,
  grade?: HillCue | null,
) {
  const waiting = distance == null || distance < 30,
    sign = boardingSign(r),
    far = distance != null && distance > 400;
  const to = far || !sign ? place(stopName(r.s.from)) : TRIP.look ? whole(sign)! : sign,
    hill = !waiting && grade;
  if (TRIP.look)
    return steer(
      hill || [waiting ? null : 'Walk to ', to],
      [
        waiting ? null : strong(fmtDist(distance)),
        hill ? to : null,
        far ? whole(sign) : null,
        kBadge(r.s.line, 'lg'),
        boardingTo(r),
      ],
      [strong(leaves(r.t0!, now, r.s)), lateTag(lateMin(r.s.from, 'dep'))],
      platMove(r),
      waiting ? null : (cue ?? null),
    );
  return guide(
    hill || [waiting ? null : 'Walk to ', to],
    waiting ? null : fmtDist(distance),
    hill ? to : null,
    far ? sign : null,
    kBadge(r.s.line, 'lg'),
    boardingDestination(r),
    leaves(r.t0!, now, r.s),
    ...depTail(r),
    waiting ? null : (cue ?? null),
  );
}
/** Your stop is near enough to get up for: on a ride without a stop between, "Next stop" is true for the whole of it. */
const SOON_OFF_MS = 5 * 60000;
/** As near by position: on a vehicle before the planned one, or ahead of its times, the stop comes sooner than they say. By the share of the way from
 *  the stop before that is left, of the time it takes. */
export function isClose(st: JourneyRideStep, km: number, kms = stopKms(st)): boolean {
  const l = lastWay(st, kms);
  return !!l && (Math.max(0, kms.at(-1)! - km) / Math.max(0.001, l.km)) * l.ms <= SOON_OFF_MS;
}
/** How fast it goes from the stop before theirs to theirs, all in all (m/s). */
export function lastSpeed(st: JourneyRideStep): number | null {
  const l = lastWay(st, stopKms(st));
  return l && l.km > 0 && l.ms > 0 ? (l.km * 1e6) / l.ms : null;
}
function lastWay(st: JourneyRideStep, kms: ReturnType<typeof stopKms>) {
  const { stops } = st.s,
    end = kms.length - 1,
    last = kms.findLastIndex((_, m) => m < end && !stops[st.stopIdx[m]].skipped);
  const arr = liveMs(st.s.to, 'arr'),
    dep = last < 0 ? null : liveMs(stops[st.stopIdx[last]], 'dep');
  return arr != null && dep != null ? { km: kms[end] - kms[last], ms: arr - dep } : null;
}
// `ahead`: the stops still to come, without those left out; `km`: how far along its line, by position
function onRide(
  st: JourneyRideStep,
  ahead: StopCall[],
  kind: 'gps' | 'est',
  following: boolean,
  now: number,
  km?: number,
): LiveLine {
  const n = ahead.length,
    j = st.s.line,
    dest = stopName(st.s.to),
    arr = liveMs(st.s.to, 'arr'),
    at = fmtTime(arr),
    end = n <= 1,
    isNow = tracking.getOff === st.s,
    soon = isNow || (end && (arr == null || arr - now <= SOON_OFF_MS || (km != null && isClose(st, km)))),
    idx = journey.steps.indexOf(st);
  const label = (name: string) => rideStopLabel(stopName(st.s.from), dest, name),
    late = lateTag(lateMin(st.s.to, 'arr'));
  const to = following ? place(label(dest)) : h('b', 'stop-name', dest),
    next = n > 1 ? ahead[0] : null;
  const change = journey.steps[idx + 1],
    transfer = change?.type === 'change' && change.nextRide && end ? change.nextRide : null;
  const parts =
    following && TRIP.look
      ? steer(
          [isNow ? 'Get off now: ' : 'Get off at ', to],
          [kBadge(j, 'lg')],
          [
            strong(n === 1 ? 'Next stop' : n > 1 ? `${n} stops` : null),
            at || null,
            late,
            kind === 'est' ? h('span', null, 'Timetable') : null,
          ],
          end ? busCue(st, change, true) : null,
          transfer
            ? h(
                'span',
                'guide-next',
                'Change to ',
                kBadge(transfer.s.line),
                whole(boardingSign(transfer)) || place(stopName(transfer.s.from)),
                fmtTime(transfer.t0),
              )
            : null,
          next ? h('span', 'guide-next', 'Next stop', ' ', place(label(stopName(next)))) : null,
        )
      : following
        ? guide(
            [isNow ? 'Get off now: ' : 'Get off at ', to],
            kBadge(j, 'lg'),
            n === 1 ? 'Next stop' : n > 1 ? `${n} stops` : null,
            at ? h('span', 'guide-arrival', at) : null,
            late,
            kind === 'est' ? 'Timetable' : null,
            end ? busCue(st, change, true) : null,
            next ? h('span', 'guide-next', 'Next stop', place(label(stopName(next)))) : null,
            transfer
              ? h(
                  'span',
                  'guide-next',
                  'Change to ',
                  kBadge(transfer.s.line),
                  boardingSign(transfer) || place(stopName(transfer.s.from)),
                  fmtTime(transfer.t0),
                )
              : null,
          )
        : isNow
          ? [kBadge(j), ' Get off now: ', to]
          : end
            ? [
                kBadge(j),
                n === 1 ? ' Next stop: ' : ' Get off at ',
                to,
                soon ? (n === 1 ? ' · get off' : null) : ` · ${at}`,
                soon ? null : late,
              ]
            : [kBadge(j), ' Get off at ', to, ` · ${n} stops · ${at}`, late];
  return { kind, alight: soon, alightKey: `${idx}|${j.name}|${dest}${isNow ? `|now${tracking.getOffNo}` : ''}`, parts };
}
const stopsAfter = (st: JourneyRideStep, km: number, kms = stopKms(st)) =>
  st.stopIdx.flatMap((k, m) => (kms[m] > km + 0.03 && !st.s.stops[k].skipped ? [st.s.stops[k]] : []));
export const waitingToBoard = (st: JourneyRideStep, kmIn: number, now: number) =>
  !movedOff(st, kmIn) && (now < st.t0! || rideGone(st.s) !== 'measured');
export function liveParts(now: number, following = false): LiveLine | null {
  const t = tracking.track && gpsOn() ? tracking.track : null,
    steps = journey.steps;
  if (t?.off) return off(`Off the route · ${fmtDist(t.d)} away`);
  if (t?.missed)
    return off(
      'Missed ',
      kBadge(t.missed.s.line),
      `? It ${rideGone(t.missed.s) === 'measured' ? 'left' : 'was due'} at ${fmtTime(t.missed.t0)}`,
    );
  for (const [i, st] of steps.entries()) {
    const what = st.type === 'ride' && (!t || i >= t.i) ? rideTrouble(st.s) : null;
    if (st.type !== 'ride' || !what || !(now < st.t1! || (what === 'to' && t?.i === i))) continue; // (still on it past the time: still so)
    return what === 'cancelled'
      ? off(kBadge(st.s.line), ' is cancelled')
      : off(kBadge(st.s.line), ' no longer stops at ', place(stopName(st.s[what])));
  }
  const walking = !!t && !t.arrived && steps[t.i].type !== 'ride' && !steps[t.i].final && !!steps[t.i].nextRide;
  const g = gpsPlace(),
    ahead = walking ? viaAhead(g.p, now, g.here) : null,
    n = viasOf(ahead).length,
    v = ahead && viasOf(journey.via).at(-n)!;
  const via = v && viaArrival(steps, v.kanteId, v.stayS, undefined, undefined, n),
    stayS = via && via.i <= t!.i ? ahead!.stayS : 0;
  const broken = brokenChange(now, t ? t.i + (walking && !stayS ? 1 : 0) : 0);
  if (broken) {
    const dep = liveMs(broken.next.from, 'dep')!,
      gone = dep <= now && rideGone(broken.next) === 'measured';
    return off(
      'Not enough time to change at ',
      h('b', 'stop-name', stopName(broken.next.from)),
      ' · ',
      kBadge(broken.next.line),
      ` ${gone ? 'left' : dep <= now ? 'was due' : 'leaves'} ${fmtTime(dep)}`,
    );
  }
  if (t) {
    if (t.arrived) return gps(following && TRIP.look ? steer('You have arrived', [], []) : ['You have arrived']);
    const p = journeyProgress(),
      st = steps[t.i],
      left = Math.max(0, tripLayout().lens[t.i] - t.kmIn) * 1000 + (t.aside ?? 0);
    const km = p?.i === t.i ? p.kmIn : t.kmIn;
    if (st.type === 'ride')
      return waitingToBoard(st, t.kmIn, now)
        ? gps(
            following
              ? boarding(st, now)
              : [...boardIn(st, 'At ', ' · '), kBadge(st.s.line), ` ${leaves(st.t0!, now, st.s)}`, ...depTail(st)],
          )
        : onRide(st, stopsAfter(st, km), 'gps', following, now, km);
    const r = st.nextRide;
    let cue: HTMLElement | null = null,
      grade: HillCue | null = null;
    if (following && !t.guess && st.walks?.[0] && !st.reroute) {
      const prev = steps[t.i - 1],
        w0 = st.walks[0];
      if (
        prev?.type === 'ride' &&
        t.kmIn < 0.012 &&
        prev.t1 != null &&
        Math.abs(now - prev.t1) < 45000 &&
        userLngLat &&
        prev.arrLL &&
        distM(userLngLat, prev.arrLL) < 15
      )
        cue = busCue(prev, st, false);
      if (t.kmIn >= 0.012 && t.kmIn <= 0.035 && continuingStraight(w0, t.kmIn * 1000, recentFixList(), Date.now()))
        cue = h('span', 'guide-exit', 'Continue straight');
      else if (!cue) grade = walkingGrade(w0, takenFix(), Date.now(), t.kmIn * 1000);
    }
    if (st.final || !r)
      return gps(
        ((dest) =>
          !following
            ? [`${fmtDist(left)} to `, dest]
            : TRIP.look
              ? steer(
                  grade || ['Walk to ', dest],
                  [strong(fmtDist(left)), grade ? h('span', null, 'to ', dest) : null],
                  [],
                  cue,
                )
              : grade
                ? guide(grade, h('span', null, fmtDist(left), ' to ', dest))
                : guide(['Walk to ', dest], fmtDist(left), cue))(st.toName ? place(st.toName) : 'your destination'),
      );
    const where = h('span', null, boardIn(r, left < 30 ? 'At ' : `${fmtDist(left)} to `, ' ·')),
      hr = left >= 30 ? hurry(left, r, now, st.reroute?.sPerM, stayS) : null;
    return gps(
      following
        ? boarding(r, now, left, cue, grade)
        : [h('span', 'live-lead', where, kBadge(r.s.line)), ` ${leaves(r.t0!, now, r.s)}`, ...depTail(r)],
      { rest: hr?.text || '', restLevel: hr?.level },
    );
  }
  const ride = steps.find(
    (st): st is JourneyRideStep => st.type === 'ride' && st.t0 != null && now >= st.t0 && now <= st.t1!,
  );
  if (ride)
    return onRide(
      ride,
      ride.s.stops.slice(1).filter((c) => !c.skipped && (liveMs(c, 'arr') ?? liveMs(c, 'dep') ?? 0) > now),
      'est',
      following,
      now,
    );
  const r = steps.find((st): st is JourneyRideStep => st.type === 'ride' && st.t0 != null && st.t0 > now);
  if (following) {
    const walk = steps.find(
      (st) =>
        st.type !== 'ride' && st.type !== 'arrive' && st.t0 != null && st.t0 <= now && st.t1 != null && now < st.t1,
    );
    if (walk && (walk.via === 'to' || !r))
      return est(
        guide(
          [
            'Walk to ',
            walk.via === 'to' ? place(walk.toName) : journey.dest ? place(journey.dest.title) : 'your destination',
          ],
          'Timetable',
        ),
      );
    if (r && TRIP.look)
      return est(
        steer(
          [walk ? 'Walk to ' : null, place(stopName(r.s.from))],
          [whole(boardingSign(r), 'b'), kBadge(r.s.line, 'lg'), boardingTo(r)],
          [strong(leaves(r.t0!, now, r.s)), lateTag(lateMin(r.s.from, 'dep')), h('span', null, 'Timetable')],
          platMove(r),
        ),
      );
    if (r)
      return est(
        guide(
          [walk ? 'Walk to ' : null, place(stopName(r.s.from))],
          boardingSign(r),
          kBadge(r.s.line, 'lg'),
          boardingDestination(r),
          fmtTime(r.t0),
          ...depTail(r),
          'Timetable',
        ),
      );
  }
  return r && r.t0! - now < 3600000
    ? est([kBadge(r.s.line), ...boardIn(r, ' leaves ', ` ${leaves(r.t0!, now)}`), ...depTail(r)])
    : null;
}
export const renderLive = () => void renderHead();
/** The vehicle to go on from: not one cancelled, nor, without GPS to show you on it, one that leaves out the stop you get on at. */
function rideOn() {
  const on = aboardNow(),
    st = on && journey.steps.find((x): x is JourneyRideStep => x.type === 'ride' && x.s.legs.includes(on.leg));
  const what = st && rideTrouble(st.s);
  return what === 'cancelled' || what === 'from' ? null : on;
}
export function replan() {
  if (!journey.dest) return;
  const { req, conn } = journey;
  const still = () => journey.req === req && journey.conn === conn && !journey.list,
    underWay = document.body.classList.contains('following') || !!strayed();
  askViasDone(
    false,
    still,
    (been) => {
      const go = () => {
        if (been) dropVia(false, been);
        const back = keepShown(),
          on = rideOn(),
          from = on ? fromStop(on.last) : underWay ? startAgain() : null;
        journey.join = null; // (another way for you, not onto your friend's trip again)
        leaveFromHere(!!from);
        void startJourney(journey.dest!, true, from ?? undefined, undefined, undefined, back, on);
      };
      // (the phone was locked, say: a new position is better than the last one of before)
      underWay && (strayed() || !rideOn()) ? onceHere(() => still() && go()) : go();
    },
    true,
  );
}
let progressQueued = false;
export function scheduleProgress() {
  if (progressQueued) return;
  progressQueued = true;
  requestAnimationFrame(() => {
    progressQueued = false;
    updateProgress();
  });
}
export function redrawRoute(force?: boolean) {
  const p = journeyProgress(),
    key = p ? `${p.i}|${Math.round((p.walkedKmIn ?? p.kmIn) * 200)}` : '-';
  if (!force && key === journey.routeKey) return;
  journey.routeKey = key;
  setRoute(journey.steps);
}
