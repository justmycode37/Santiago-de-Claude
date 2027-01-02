import { rulesNow } from '../rules.ts';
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
  tripLayout,
  walkingGrade,
} from './tracking.ts';
import { rideTrip } from './live-engine.ts';
import { rideTrouble } from './ride-trouble.ts';
import { fmtDist } from '../util.ts';
import { h, kBadge, kDelay, quayOf } from './sheet.ts';
import { renderHead } from './sheet-content.ts';
import { follow, hosts, trackingView } from './follow.ts';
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
  onRide?: boolean;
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
function onRide(
  st: JourneyRideStep,
  ahead: { count: number; next?: StopCall },
  kind: 'gps' | 'est',
  following: boolean,
  now: number,
): LiveLine {
  const n = ahead.count,
    j = st.s.line,
    dest = stopName(st.s.to),
    arr = liveMs(st.s.to, 'arr'),
    at = fmtTime(arr),
    end = n <= 1,
    isNow = tracking.getOff === st.s,
    soon = isNow || (end && trackingView(now)?.exits.find((x) => x.i === journey.steps.indexOf(st))?.prompt === true),
    idx = journey.steps.indexOf(st);
  const label = (name: string) => rideStopLabel(stopName(st.s.from), dest, name),
    late = lateTag(lateMin(st.s.to, 'arr'));
  const to = following ? place(label(dest)) : h('b', 'stop-name', dest),
    next = n > 1 ? ahead.next : null;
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
  return {
    kind,
    onRide: true,
    alight: soon,
    alightKey: `${idx}|${j.name}|${dest}${isNow ? `|now${tracking.getOffNo}` : ''}`,
    parts,
  };
}
export const waitingToBoard = (st: JourneyRideStep, _km: number, now: number) =>
  trackingView(now)?.waiting === journey.steps.indexOf(st);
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
    const st = steps[t.i],
      left = Math.max(0, tripLayout().lens[t.i] - t.kmIn) * 1000 + t.aside;
    if (st.type === 'ride') {
      const view = trackingView(now);
      if (view?.waiting === t.i)
        return gps(
          following
            ? boarding(st, now)
            : [...boardIn(st, 'At ', ' · '), kBadge(st.s.line), ` ${leaves(st.t0!, now, st.s)}`, ...depTail(st)],
        );
      const stops = view?.exits.find((x) => x.i === t.i)?.atEnd
        ? []
        : (view?.ahead.map(({ call: m }) => st.s.stops[st.stopIdx[m]]) ?? []);
      return onRide(st, { count: stops.length, next: stops[0] }, 'gps', following, now);
    }
    const r = st.nextRide;
    let cue: HTMLElement | null = null,
      grade: HillCue | null = null;
    if (following && t.walkedKmIn == null && st.walks?.[0] && !st.reroute) {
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
  const rides = steps.filter((st): st is JourneyRideStep => st.type === 'ride');
  const progress = rulesNow()?.<{ ride: number; ahead: number; next: number | null } | null>('journey', {
    progress: {
      now: now / 1000,
      rides: rides.map((r) => ({
        dep: r.t0 == null ? null : r.t0 / 1000,
        arr: r.t1 == null ? null : r.t1 / 1000,
        stops: (r.s.stops ?? []).slice(1).map((c) => (c.skipped ? null : (c.arr ?? c.dep ?? null))),
      })),
    },
  });
  if (progress) {
    const ride = rides[progress.ride],
      next = progress.next == null ? undefined : ride.s.stops[progress.next + 1];
    return onRide(ride, { count: progress.ahead, next }, 'est', following, now);
  }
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
const rideOn = () => aboardNow(undefined, true);
export function replan() {
  if (!journey.dest) return;
  const { req, conn } = journey;
  const still = () => journey.req === req && journey.conn === conn && !journey.list,
    underWay = document.body.classList.contains('following') || !!strayed();
  follow({ cancel: true }); // (an offer they took goes with its question)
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
      hosts.another = () => still() && go();
      const said = underWay && follow({ another: true });
      if (!said) go();
      else if (!said.another) onceHere(() => void follow());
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
