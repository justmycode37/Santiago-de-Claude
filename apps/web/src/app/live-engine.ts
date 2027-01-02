import { isLiveTrip } from '../live-position.ts';
import { rulesNow } from '../rules.ts';
// The live times of the open journey, and what of them is said aloud. When they are asked for, and when they are old, say the rules (follow.ts).
import {
  fmtTime,
  isRide,
  lateMin,
  lineLabel,
  liveMs,
  modeOf,
  stopName,
  type JourneyRideStep,
} from './journey-steps.ts';
import { viasOf } from '../shared-journey.ts';
import { viaVisit } from './via-host.ts';
import * as LiveWire from '../live-wire.ts';
import type * as FollowWire from '../follow-wire.ts';
import { platformOf, platformWord, vehUpdate } from './live-vehicles.ts';
import { queueSheet, refreshList, renderHead, renderSheet } from './sheet-content.ts';
import { askWithMap, updatePillTimes, updateProgress } from './pill.ts';
import { refineWalks } from './routing.ts';
import { follow, hosts, lastView } from './follow.ts';
import { journey, tracking } from './state.ts';
import { KANTE } from '../engine.ts';
import { KANTE_LIVE } from '../live.ts';
import { show, type Journey, type JourneyOptions, type JourneyRide } from '../engine-journey.ts';
import { journeyRules } from '../plan-flow.ts';
import * as Timeline from '../timeline-wire.ts';
import { STARTUP } from '../startup-policy.ts';
import { announce, type Said } from '../announce.ts';
import { saidChange, saidLeaveBy, saidOf, saidWith } from '../said.ts';
import { nowMs } from '../now.ts';
import { isOff } from './journey-notes.ts';
import { ridden } from './ride-trouble.ts';

const MODE_NAME: Record<string, string> = { tram: 'Tram', bus: 'Bus', boat: 'Boat', cable: 'Cable car' };
let saidFor: Journey | null = null,
  kanteRetryTimer: number | null = null;
const liveRules = () => rulesNow()!;
let spokenState: LiveWire.Memory[] | undefined;
const rideName = (s: JourneyRide, m = modeOf(s.line.category)) =>
  (m === 'train' ? '' : `${MODE_NAME[m] || 'Bus'} `) + lineLabel(s.line);
const rides = (conn = journey.conn!) => conn.parts.filter(isRide);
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
        JSON.stringify([s.from, s.to].map(({ quay: q }) => [q?.id, q?.label, q?.sectors, q?.level, q?.pos])),
        s.stops.map((c) => (c.skipped ? 1 : 0)).join(''),
        s.legs.map((l) => (l.cancelled ? 1 : 0)).join(''),
        JSON.stringify([saidOf(s), saidChange(s), saidLeaveBy(s), saidWith(s)?.freeAt]),
      ].join(),
    )
    .join(';') +
  viasOf(journey.via)
    .map((v) => ((at) => `|${at?.i}|${at?.stop}|${at?.walk}`)(viaVisit(journey.steps, v)))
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
/** At once, not with the next tick: another journey is open, or the page is seen again. */
export function livePoll() {
  if (!document.hidden) void askWithMap();
  if (journey.conn) follow();
  void askList();
}
/** A page over the list: it is not seen. */
const OVER_LIST = ['trip-away', 'places-open', 'searching'];
let listAsked: JourneyOptions | null = null,
  listAskedAt = 0;
/** Brings the other connections of the list on show up to date, with one question for all that the rules say are due, as often as Android does. The
 *  open one is asked for as ever (askLive). */
export async function askList() {
  const { options, list, tab } = journey;
  if (!options || !list || tab !== 'pt' || !liveRules()) return; // (no rules yet: at the next tick)
  if (document.hidden || navigator.onLine === false || OVER_LIST.some((c) => document.body.classList.contains(c)))
    return;
  const now = nowMs();
  if (options === listAsked && Math.abs(now - listAskedAt) < STARTUP.journeyPollS * 1000) return;
  const conns = options.list.filter((c) => c !== journey.conn),
    journeys = conns.map((c) => c.words),
    { requests } = Timeline.ask(journeyRules(), { journeys, now: now / 1000 });
  if (!requests.length) return;
  [listAsked, listAskedAt] = [options, now];
  for (const { question, of } of requests) {
    const answer = await KANTE.refresh(question).catch(() => null);
    if (!answer || journey.options !== options) return; // (or it is another search by now)
    const asked = { journeys: of.map((i) => journeys[i]), answer, now: now / 1000 };
    Timeline.hear(journeyRules(), asked).forEach((news, n) => {
      const conn = conns[of[n]];
      if (news && conn !== journey.conn) show(conn, news.shown); // (opened meanwhile: askLive has it)
    });
    refreshList();
  }
}
/** Brings the open trip up to date with one question: the engine answers with its trains and with what the trip says by them. */
export async function askLive({ id, question }: FollowWire.Hear) {
  const { conn, req } = journey;
  seeLive(conn!);
  const answer = await KANTE.refresh(question).catch(() => null);
  follow({ heard: { id, answer } });
  if (journey.conn !== conn || journey.req !== req) return; // (another trip is open by now)
  renderHead();
  sayLiveChanges(conn!);
  refineWalks(req);
}
/** The trip goes by other times or another vehicle than it did (`liveSig`). */
function timesCame(before: string) {
  if (!journey.conn || liveSig() === before) return;
  [renderSheet, updatePillTimes, updateProgress, renderHead].forEach((f) => f());
  globalThis.dispatchEvent?.(new Event('app:live-changed'));
}
export function liveStale(): string | null {
  switch (lastView()?.notice) {
    case 'offline':
      return 'Offline · check times at the stop';
    case 'stale':
      return 'Live times unavailable';
    default:
      return null;
  }
}
export function start() {
  hosts.hear = askLive;
  hosts.shows = liveSig;
  hosts.times = timesCame;
  kanteConnect();
  KANTE?.onMeta(() => vehUpdate());
  addEventListener('offline', () => journey.conn && follow());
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
