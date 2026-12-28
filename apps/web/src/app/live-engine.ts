// Live journey polling from Kante GetTrip, staleness reporting, and screen-reader change announcements.
import {
  applyLiveTimes,
  fmtTime,
  isRide,
  lateMin,
  lineLabel,
  liveMs,
  modeOf,
  stopName,
  syncEnds,
  viaStep,
} from './journey-steps.ts';
import { viasOf } from '../shared-journey.ts';
import { tripLive } from './tracking.ts';
import { platformOf, platformWord, vehUpdate } from './live-vehicles.ts';
import { queueSheet, renderHead, renderSheet } from './sheet-content.ts';
import { updatePillTimes, updateProgress } from './pill.ts';
import { refineWalks } from './routing.ts';
import { journey, tracking } from './state.ts';
import { KANTE } from '../engine.ts';
import { KANTE_LIVE } from '../live.ts';
import { KanteJourney, type Journey, type JourneyRide } from '../engine-journey.ts';
import { announce, type Said } from '../announce.ts';
import { hear, held, saidChange, saidLeaveBy, saidOf, saidWith, unsay } from '../said.ts';
import { nowMs } from '../now.ts';
import type { Trip } from '../kante-api.ts';
import { seeRides } from './trip-reminders.ts';
import { isOff } from './journey-notes.ts';
import { skippedStop } from './ride-trouble.ts';

const MODE_NAME: Record<string, string> = { tram: 'Tram', bus: 'Bus', boat: 'Boat', cable: 'Cable car' };
let saidFor: Journey | null = null,
  polling = 0,
  kanteRetryTimer: number | null = null;
const said: { late: number; plat: string; cancelled: boolean; skip: 'from' | 'to' | null }[] = [];
const rideName = (s: JourneyRide, m = modeOf(s.line.category)) =>
  (m === 'train' ? '' : `${MODE_NAME[m] || 'Bus'} `) + lineLabel(s.line);
const rides = (conn = journey.conn!) => conn.parts.filter(isRide);
/** When it gets there, and the latest time known to be true of that: an arrival past now may have moved since its last answer (the phone locked or offline). */
const arrOf = (s: JourneyRide) => liveMs(s.to, 'arr') || 0,
  knownAt = (s: JourneyRide, n: number, now: number) => Math.min(now, s.live[n].at);
/** The same of one of its trains: with a train change one sits through, each ends where the next begins. */
const legEnd = (s: JourneyRide, n: number) => {
  const to = s.legs[n].to!,
    known = s.live[n].trip?.calls.find((c) => c.seq === to.seq);
  return n === s.legs.length - 1 ? arrOf(s) : (known?.arr ?? to.arr ?? 0) * 1000;
};
const isLiveTrip = (trip: NonNullable<JourneyRide['live'][number]['trip']>) =>
  KANTE_LIVE.isLive(KANTE_LIVE.liveInfoOf(trip));
export const seeLive = (conn: Journey) => (
  conn !== saidFor && ([saidFor, said.length] = [conn, 0]),
  rides(conn).forEach(
    (s, i) =>
      (said[i] ??= {
        late: lateMin(s.from, 'dep'),
        plat: platformOf(s.from),
        cancelled: isOff(s),
        skip: skippedStop(s),
      }),
  )
);
export function sayLiveChanges(conn: Journey) {
  if (conn !== saidFor) return;
  const now = nowMs(),
    news: Said[][] = [],
    flat = (n: readonly Said[]) => n.map((p) => (typeof p === 'string' ? p : p.asIs)).join(' ');
  rides(conn).forEach((s, i) => {
    const last = said[i];
    if (!last) return;
    const dep = liveMs(s.from, 'dep'),
      late = lateMin(s.from, 'dep'),
      plat = platformOf(s.from);
    const off = isOff(s),
      unsure = !off && s.live.some((k) => k.trip?.cancelled == null),
      skip = skippedStop(s);
    const riding = skip === 'to' && last.skip !== 'to' && (liveMs(s.to, 'arr') ?? 0) > now; // (your stop to get off, left out while you ride)
    if ((dep == null || dep < now - 60000) && !riding) return void (said[i] = { late, plat, cancelled: off, skip });
    const name = rideName(s);
    if (off && !last.cancelled) news.push([`${name} is cancelled.`]);
    else if (!off && skip)
      skip !== last.skip && news.push([`${name} no longer stops at`, { asIs: `${stopName(s[skip])}.` }]);
    else if (!off && dep != null && !(unsure && last.cancelled)) {
      if (plat !== last.plat && plat !== '–' && last.plat !== '–')
        news.push([`${name} now leaves from ${platformWord(s.line).toLowerCase()} ${plat}.`]);
      if (Math.abs(late - last.late) >= 2) {
        const verb =
          late >= 1
            ? `is ${late} min late, leaves`
            : late <= -1
              ? `leaves ${-late} min early,`
              : 'is on time again, leaves';
        news.push([`${name} ${verb} at ${fmtTime(dep)}.`]);
        last.late = late;
      }
    }
    if (plat !== '–') last.plat = plat;
    if (!unsure) last.cancelled = off;
    last.skip = skip;
  });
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
        platformOf(s.from),
        platformOf(s.to),
        s.from.quay?.id,
        s.to.quay?.id,
        s.stops.map((c) => (c.skipped ? 1 : 0)).join(''),
        s.legs.map((l, n) => ((s.live[n]?.trip?.cancelled ?? l.cancelled) ? 1 : 0)).join(''),
        JSON.stringify([saidOf(s), saidChange(s), saidLeaveBy(s), saidWith(s)?.freeAt]),
      ].join(),
    )
    .join(';') +
  viasOf(journey.via)
    .map((v) => `|${JSON.stringify(viaStep(journey.steps, v.kanteId, viasOf(v).length))}`)
    .join('');
export const platSig = () =>
  rides()
    .map((s) => `${platformOf(s.from)},${platformOf(s.to)}`)
    .join(';');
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
/** The question for all of the open trip that is out: for which, and on which vehicles. `asked`: how many there have been. */
let asking: { id: number; conn: Journey; on: JourneyRide['live'] } | null = null,
  asked = 0;
export async function livePoll() {
  if (
    !journey.conn ||
    (document.hidden && !document.body.classList.contains('following')) ||
    !tripLive() ||
    !KANTE?.base
  )
    return;
  const id = journey.req,
    now = nowMs(),
    conn = journey.conn;
  // The engine says with it what the trip says now. An older one is asked for each train, and it is worked out here.
  const whole = KANTE.has('refresh'),
    on = () => conn.parts.flatMap((p) => (p.type === 'ride' ? p.live : [])),
    were = on();
  const todo = rides()
    .flatMap((s) => s.legs.map((leg, n) => ({ s, leg, n })))
    .filter(({ s, n }) => (whole || !s.live[n].busy) && legEnd(s, n) > knownAt(s, n, now) - 120000);
  if (!todo.length || (whole && asking?.id === id && asking.conn === conn && asking.on.every((k, n) => k === were[n])))
    return;
  const before = liveSig();
  [() => seeLive(conn), seeRides].forEach((f) => f());
  polling++;
  if (whole) [asking, asked] = [{ id, conn, on: were }, asked + 1];
  const all = whole ? KANTE.refresh([held(conn)]).catch(() => null) : null,
    mine = asked;
  // (an answer for all counts as a whole: nothing asked for before it is taken any more, and not this one either once they are on another vehicle)
  const late = () => id !== journey.req || asked !== mine || (whole && !on().every((k, n) => k === were[n]));
  let dropped = false;
  try {
    await Promise.all(
      todo.map(async ({ s, leg, n }) => {
        const k = s.live[n],
          one = ({ tripId, serviceDate }: Trip) => tripId === leg.tripId && serviceDate === leg.serviceDate,
          trip =
            ((k.busy = !whole),
            await (all ? all.then((r) => r?.trips.find(one)) : KANTE.trip(leg.tripId, leg.serviceDate)).then(
              (t) => (KANTE.timetableOnly?.() ? null : t),
              () => null,
            )); // (the delay known last says more than the timetable)
        k.busy = false;
        const live = !whole || !!(await all)?.realtime; // (without live data an arrival by the timetable says nothing of when it is over)
        if (late() || s.live[n] !== k) return; // (or they are on another vehicle by now: `rideOn`)
        if (trip) {
          Object.assign(k, { trip, at: live ? nowMs() : k.at, fails: 0 }), KanteJourney.applyTrip(s, n, trip);
          if (!whole) conn.parts.forEach(unsay); // (what the plan said is older than these times)
        } else if (whole && live && !KANTE.timetableOnly?.() && k.trip && legEnd(s, n) < nowMs())
          k.at = nowMs(); // (there already, and the engine has nothing more of it)
        else k.fails++;
      }),
    );
  } finally {
    polling--;
    dropped = late();
    if (whole && asked === mine) asking = null;
  }
  if (dropped) return;
  const answer = await all,
    news = KANTE.timetableOnly?.() ? null : answer; // (as above)
  if (news) news.said[0]?.leave ? hear(conn, news.said[0]) : conn.parts.forEach(unsay);
  showLive(before);
  renderHead();
  if (journey.conn === conn) sayLiveChanges(conn);
  refineWalks(id, true);
}
/** They are on `trip` in place of the vehicle planned for the ride: it goes by that one's times at once, everywhere. */
export function rideOn(s: JourneyRide, trip: Trip, tripAt: number) {
  const before = liveSig();
  KanteJourney.rideOn(s, trip, tripAt);
  showLive(before);
  renderHead();
  refineWalks(journey.req, true);
  if (KANTE?.has('refresh')) void livePoll(); // (what the trip says with this one)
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
    if (platSig() !== journey.platKey) (journey.platKey = platSig()), moved();
    [() => applyLiveTimes(journey.steps), renderSheet, updatePillTimes, updateProgress].forEach((f) => f());
    globalThis.dispatchEvent?.(new Event('app:live-changed'));
  }
}
export function liveStale(now: number): string | null {
  const offline = navigator.onLine === false;
  if (!journey.conn || !tripLive(now) || tracking.track?.arrived || (!offline && polling)) return null;
  if (KANTE?.timetableOnly?.()) return offline ? 'Offline · check times at the stop' : 'Live times unavailable';
  const at = Math.max(
    0,
    ...rides().flatMap((s) =>
      s.live.filter((k, n) => k.trip && isLiveTrip(k.trip) && legEnd(s, n) > knownAt(s, n, now)).map((k) => k.at),
    ),
  );
  return at && (offline || now - at >= 75000)
    ? offline
      ? 'Offline · check times at the stop'
      : 'Live times unavailable'
    : null;
}
export function start() {
  kanteConnect();
  KANTE?.onMeta(() => vehUpdate()); // however the features were asked for: the vehicles wait for them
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
