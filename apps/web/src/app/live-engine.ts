import { rulesNow } from '../rules.ts';
import { foregroundPlan } from '../plan-flow.ts';
// Live journey polling from Kante, staleness reporting, and screen-reader change announcements.
import {
  applyLiveTimes,
  fmtTime,
  isRide,
  journeyStart,
  journeyEnd,
  lateMin,
  lineLabel,
  liveMs,
  modeOf,
  stopName,
  syncEnds,
  viaStep,
} from './journey-steps.ts';
import { viasOf } from '../shared-journey.ts';
import * as LiveWire from '../live-wire.ts';
import { platformOf, platformWord, vehUpdate } from './live-vehicles.ts';
import { queueSheet, renderHead, renderSheet } from './sheet-content.ts';
import { askWithMap, updatePillTimes, updateProgress } from './pill.ts';
import { refineWalks } from './routing.ts';
import { journey, tracking } from './state.ts';
import { KANTE } from '../engine.ts';
import { KANTE_LIVE } from '../live.ts';
import { KanteJourney, walkQuay, type Journey, type JourneyRide } from '../engine-journey.ts';
import { announce, type Said } from '../announce.ts';
import { hear, held, saidChange, saidLeaveBy, saidOf, saidWith } from '../said.ts';
import { nowMs } from '../now.ts';
import type { Trip } from '../kante-api.ts';
import { isOff } from './journey-notes.ts';
import { ridden } from './ride-trouble.ts';
import { correctTimes } from './own-ride.ts';

const MODE_NAME: Record<string, string> = { tram: 'Tram', bus: 'Bus', boat: 'Boat', cable: 'Cable car' };
let saidFor: Journey | null = null,
  polling = 0,
  kanteRetryTimer: number | null = null;
const liveRules = () => rulesNow()!;
let spokenState: LiveWire.Memory[] | undefined;
const rideName = (s: JourneyRide, m = modeOf(s.line.category)) =>
  (m === 'train' ? '' : `${MODE_NAME[m] || 'Bus'} `) + lineLabel(s.line);
const rides = (conn = journey.conn!) => conn.parts.filter(isRide);
const arrOf = (s: JourneyRide) => liveMs(s.to, 'arr') || 0;
/** The same of one of its trains: with a train change one sits through, each ends where the next begins. */
const legEnd = (s: JourneyRide, n: number) => {
  const to = s.legs[n].to!,
    known = s.live[n].trip?.calls.find((c) => c.seq === to.seq);
  return n === s.legs.length - 1 ? arrOf(s) : (known?.arr ?? to.arr ?? 0) * 1000;
};
export const isLiveTrip = (trip: NonNullable<JourneyRide['live'][number]['trip']>) =>
  KANTE_LIVE.isLive(KANTE_LIVE.liveInfoOf(trip));
const liveLegs = () => rides().flatMap((s) => s.live.map((k, n) => ({ s, n, k })));
function schedule(now: number, legs: ReturnType<typeof liveLegs>, failed = false) {
  return LiveWire.poll(liveRules(), {
    now: now / 1000,
    failed,
    start: journeyStart() / 1000,
    end: journeyEnd() / 1000,
    followed: document.body.classList.contains('following'),
    arrived: tracking.track?.arrived,
    offline: navigator.onLine === false,
    asking: polling > 0,
    timetableOnly: KANTE?.timetableOnly?.(),
    legs: legs.map(({ s, n, k }) => ({
      end: legEnd(s, n) / 1000,
      rideEnd: arrOf(s) / 1000,
      at: k.at ? k.at / 1000 : null,
      live: !!k.trip && isLiveTrip(k.trip),
      plannedLive: s.stops.some((c) => c.live),
    })),
  });
}
function spokenChanges(rows: JourneyRide[], state?: LiveWire.Memory[]) {
  return LiveWire.news(liveRules(), {
    now: nowMs(),
    state,
    rides: rows.map((s) => ({
      dep: liveMs(s.from, 'dep'),
      arr: liveMs(s.to, 'arr'),
      late: lateMin(s.from, 'dep'),
      platform: platformOf(s.from),
      cancelled: isOff(s),
      aboard: ridden.has(s),
      skipFrom: saidOf(s)?.board?.leftOut,
      skipTo: saidOf(s)?.alight?.leftOut,
    })),
  });
}

export function seeLive(conn: Journey) {
  if (conn === saidFor) return;
  saidFor = conn;
  spokenState = spokenChanges(rides(conn)).state;
}

export function sayLiveChanges(conn: Journey) {
  if (conn !== saidFor) return;
  const rows = rides(conn),
    result = spokenChanges(rows, spokenState),
    news: Said[][] = [],
    flat = (n: readonly Said[]) => n.map((p) => (typeof p === 'string' ? p : p.asIs)).join(' ');
  spokenState = result.state;
  for (const { ride, kind } of result.news) {
    const s = rows[ride],
      name = rideName(s);
    switch (kind) {
      case 'cancelled':
        news.push([`${name} is cancelled.`]);
        break;
      case 'from':
      case 'to':
        news.push([`${name} no longer stops at`, { asIs: `${stopName(s[kind])}.` }]);
        break;
      case 'platform':
        news.push([`${name} now leaves from ${platformWord(s.line).toLowerCase()} ${platformOf(s.from)}.`]);
        break;
      case 'timing': {
        const late = lateMin(s.from, 'dep'),
          verb =
            late >= 1
              ? `is ${late} min late, leaves`
              : late <= -1
                ? `leaves ${-late} min early,`
                : 'is on time again, leaves';
        news.push([`${name} ${verb} at ${fmtTime(liveMs(s.from, 'dep')!)}.`]);
        break;
      }
    }
  }
  if (!news.length || journey.list || document.hidden) return;
  // (one announcement replaces the one before: the header's line said by this same poll goes first, not lost)
  const line = conn === tripFor && Date.now() - tripLineAt < 100 ? tripLine : [],
    rest = news
      .filter((n) => flat(n) !== `${flat(line)}.`)
      .flat()
      .reduce<Said[]>(
        (out, p) => (
          typeof p === 'string' && typeof out.at(-1) === 'string' ? (out[out.length - 1] += ` ${p}`) : out.push(p), out
        ),
        [],
      );
  if (rest.length) announce(line.length ? [...line, '·', ...rest] : rest);
}
let tripFor: Journey | null = null,
  tripAlight = '',
  tripOff = '',
  tripLine: readonly Said[] = [],
  tripLineAt = 0;
// The header's urgent line (it is no live region), said as it appears and not as it is redrawn: 'alight' once a ride, 'off' until the line clears.
export function sayTripState(conn: Journey, state: 'alight' | 'off' | null, key = '', line: readonly Said[] = []) {
  if (conn !== tripFor) [tripFor, tripAlight, tripOff] = [conn, '', ''];
  if (state !== 'off') tripOff = '';
  if (!state || document.hidden || key === (state === 'off' ? tripOff : tripAlight)) return; // (out of sight: said on coming back, if it still stands)
  state === 'off' ? (tripOff = key) : (tripAlight = key);
  [tripLine, tripLineAt] = [line, Date.now()];
  announce(line);
}
const liveSig = () =>
  rides()
    .map((s) =>
      [
        liveMs(s.from, 'dep'),
        liveMs(s.to, 'arr'),
        JSON.stringify([walkQuay(s.from), walkQuay(s.to)]),
        s.stops.map((c) => (c.skipped ? 1 : 0)).join(''),
        s.legs.map((l, n) => ((s.live[n]?.trip?.cancelled ?? l.cancelled) ? 1 : 0)).join(''),
        JSON.stringify([saidOf(s), saidChange(s), saidLeaveBy(s), saidWith(s)?.freeAt]),
      ].join(),
    )
    .join(';') +
  viasOf(journey.via)
    .map((v) => `|${JSON.stringify(viaStep(journey.steps, v.kanteId, viasOf(v).length))}`)
    .join('');
function kanteConnect(force?: boolean) {
  if (!KANTE?.base) return;
  clearTimeout(kanteRetryTimer);
  KANTE.ready(force).then(
    (m) =>
      void (m
        ? (vehUpdate(), journey.conn && livePoll())
        : !document.hidden &&
          (clearTimeout(kanteRetryTimer), (kanteRetryTimer = setTimeout(kanteConnect, KANTE.RETRY_MS + 500)))),
  );
}
export const rideTrip = (s: JourneyRide | null | undefined, n: number, anyState?: boolean) =>
  ((k) => (k?.trip && nowMs() - k.at <= 100000 && (anyState || isLiveTrip(k.trip)) ? k.trip : null))(s?.live[n]);
/** The question for the open trip that is out: for which opening of it, and on which vehicles. */
let asking: { id: number; on: JourneyRide['live'] } | null = null;
/** Brings the open trip up to date with one question: the engine answers with its trains and with what the trip says by them. */
export async function livePoll() {
  if (!document.hidden) void askWithMap();
  if (!journey.conn || (document.hidden && !document.body.classList.contains('following')) || !KANTE?.base) return;
  const id = journey.req,
    conn = journey.conn,
    on = () => rides(conn).flatMap((s) => s.live),
    were = on(),
    same = (q: typeof asking) =>
      journey.conn === conn &&
      q?.id === journey.req &&
      were.length === q.on.length &&
      on().every((k, n) => k === q.on[n]);
  const legs = liveLegs(),
    todo = schedule(nowMs(), legs).due.map((i) => legs[i]);
  if (!todo.length || same(asking)) return;
  const question = held(conn),
    mine = (asking = { id, on: were });
  seeLive(conn);
  polling++;
  const online = foregroundPlan.refresh(!!journey.options?.request?.publicTrip);
  if (!foregroundPlan.publicTrip && journey.options?.request) journey.options.request.publicTrip = false;
  const answer = await KANTE.refresh([question], online).catch(() => null);
  polling--;
  if (asking === mine) asking = null;
  if (!same(mine)) return; // (another trip is open by now, or they are on another vehicle: that has been asked for)
  const before = liveSig(),
    now = nowMs();
  if (journey.liveTimer != null) {
    clearInterval(journey.liveTimer);
    journey.liveTimer = setInterval(livePoll, schedule(now, [], !answer).delayS * 1000);
  }
  for (const { s, n, k } of todo) {
    if (KanteJourney.take(s, n, answer, now)) continue;
    if (answer?.realtime && legEnd(s, n) < now)
      k.at = now; // (there already, and the engine has nothing more of it)
    else k.fails++;
  }
  hear(conn, answer?.said[0]);
  correctTimes(rides(conn)); // (the vehicle they sit in goes by its place)
  showLive(before);
  renderHead();
  sayLiveChanges(conn);
  refineWalks(id, true);
}
/** They are on `trip` in place of the vehicle planned for the ride: it goes by that one's times at once, everywhere. */
export function rideOn(s: JourneyRide, trip: Trip, tripAt: number) {
  const before = liveSig();
  // The replacement comes from GPS, even when both ends of the original plan were public.
  foregroundPlan.revoke();
  if (journey.options?.request) journey.options.request.publicTrip = false;
  KanteJourney.rideOn(s, trip, tripAt);
  showLive(before);
  renderHead();
  refineWalks(journey.req, true);
  void livePoll(); // (what the trip says with this one)
}
/** The place of the vehicle they sit in makes other times (`correct`), or there is another word for it. */
export function ownTimesCame(correct: boolean) {
  if (!journey.conn) return;
  const before = liveSig();
  if (correct && !correctTimes(rides())) return;
  showLive(before);
  renderHead();
}
function showLive(before: string) {
  const id = journey.req;
  if (journey.conn && liveSig() !== before) {
    const moved = () =>
      id === journey.req &&
      (([tracking.geoVersion, journey.routeKey] = [tracking.geoVersion + 1, '']),
      syncEnds(journey.steps),
      refineWalks(id, true),
      queueSheet(),
      updateProgress());
    KanteJourney.requay(journey.steps, moved);
    [() => applyLiveTimes(journey.steps), renderSheet, updatePillTimes, updateProgress].forEach((f) => f());
    globalThis.dispatchEvent?.(new Event('app:live-changed'));
  }
}
export function liveStale(now: number): string | null {
  if (!journey.conn) return null;
  switch (schedule(now, liveLegs()).notice) {
    case 'none':
      return null;
    case 'offline':
      return 'Offline · check times at the stop';
    case 'stale':
      return 'Live times unavailable';
  }
}
export function start() {
  kanteConnect();
  KANTE?.onMeta(() => vehUpdate());
  addEventListener('offline', () => journey.conn && renderHead());
  addEventListener(
    'online',
    () => (KANTE && !KANTE.ok() && kanteConnect(true), journey.conn && (livePoll(), renderHead())),
  );
  document.addEventListener(
    'visibilitychange',
    () => (
      !document.hidden && KANTE && !KANTE.ok() && kanteConnect(true),
      vehUpdate(),
      !document.hidden && journey.conn && (livePoll(), updateProgress())
    ),
  );
}
