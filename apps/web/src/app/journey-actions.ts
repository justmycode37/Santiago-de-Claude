import SERVER from '../../../../shared/server.json' with { type: 'json' };
import { map } from './map.ts';
import { showToast } from '../toast.ts';
import { askForCompass, gpsOn, onPosition, onPositionError } from './location.ts';
import { setFollowing } from './trip-ends.ts';
import { jBody, jFoot, jHandle, jHead, journeyEl, refreshRouteHighlight } from './journey-map.ts';
import {
  dayLabel,
  fmtTime,
  journeyEnd,
  journeyStart,
  lineLabel,
  planMs,
  stopName,
  stopUic,
  isOnboard,
  isRide,
  viaStep,
  type JourneyRideStep,
} from './journey-steps.ts';
import { journeyProgress, type TimedPlace } from './tracking.ts';
import { followCam, pauseFollowCam } from './follow-cam.ts';
import { stopFollowing } from './vehicle-follow.ts';
import { cap, platformOf, platformWord } from './live-vehicles.ts';
import { categoryMode } from '../line-colors.ts';
import { jsonKey } from '../store.ts';
import { h, kIcon, setDetent, sheetDetent } from './sheet.ts';
import { renderSheet, walkDirections } from './sheet-content.ts';
import { fitCoords, fitJourney, goToStep, mapPadding } from './pill.ts';
import { lengthKm } from '../geo.ts';
import { journey, searchState, sheet, tracking } from './state.ts';
import {
  linkPage,
  chainVias,
  senders,
  namedForAll,
  linkTrip,
  viasOf,
  type JourneyDest,
  type JourneyVia,
  type SharedJourney,
} from '../shared-journey.ts';
import { KANTE } from '../engine.ts';
import type { TicketFare } from '../pricing-history.ts';
import { connectionIn, fareShown, quoteIn, type FareRide } from '../fare-rules.ts';
import { fareWords } from './fare-words.ts';
import { loadRules, rulesNow } from '../rules.ts';
import { SLOTS, type FareRow, type FareTrip } from '../extensions/slots.ts';
import { KanteJourney, ridesOf, type Journey } from '../engine-journey.ts';
import { followOpened, stepLayer } from './journey-nav.ts';
import { nowMs } from '../now.ts';
import { focusOn } from '../announce.ts';
import { Mode, ll, type StopCall } from '../kante-api.ts';
export type { WalkFacts } from './journey-notes.ts';

const HEAD_SEL = 'h1, h2, [role="heading"], .jhead-times b',
  FARE_API = 'https://transport.opendata.ch/v1/';
const rideSteps = () => journey.steps.filter((st): st is JourneyRideStep => st.type === 'ride');
const flyClose = (center: LngLat) =>
  map.flyTo({ center, zoom: 18.5, bearing: 0, pitch: 0, padding: mapPadding(), duration: 700 });
const callIso = (c: StopCall, arr?: boolean, t = arr ? (c.aimedArr ?? c.arr) : (c.aimedDep ?? c.dep)) =>
  Number.isFinite(t) ? new Date(t! * 1000).toISOString() : null;
function scrollActiveStep() {
  const row = jBody.querySelector<HTMLElement>('.steps .step.active'),
    sc = sheetDetent === 'full' ? journeyEl : jBody;
  const footTop = jFoot.offsetHeight ? jFoot.getBoundingClientRect().top : window.innerHeight;
  const b = sc.getBoundingClientRect(),
    r = row?.getBoundingClientRect(),
    visH = Math.min(sc.clientHeight, footTop - b.top),
    topInset = sc === journeyEl ? 34 : 8;
  if (!r || visH < 48) return;
  if (sc === jBody) jBody.style.paddingBottom = `${Math.max(0, Math.ceil(jBody.clientHeight - visH))}px`;
  sc.scrollTop +=
    r.top - b.top < topInset
      ? r.top - b.top - topInset
      : r.bottom - b.top > visH - 8
        ? r.bottom - b.top - (visH - 8)
        : 0;
}
function openView(
  over: boolean,
  step: number | undefined,
  focus: { step: number; dir: number } | null,
  move: () => void,
) {
  pauseFollowCam();
  stopFollowing();
  sheet.focus = focus;
  (over ? stepLayer.closed : stepLayer.open)();
  if (over) jBody.style.paddingBottom = '';
  else tracking.userPickedAt = nowMs();
  Object.assign(journey, over ? { overview: true } : { step: step!, overview: false });
  refreshRouteHighlight();
  move();
  if (!over && sheetDetent === 'full') setDetent('mid');
  renderSheet();
}
export function overview() {
  const wasStep = journey.step;
  openView(true, undefined, null, fitJourney);
  focusOn(
    jBody.querySelector<HTMLElement>(`[data-step="${wasStep}"]`) || jHead.querySelector<HTMLElement>(HEAD_SEL),
    journeyEl,
  );
}
export function focusDir(i: number, k: number) {
  const d = journey.steps[i] && walkDirections(journey.steps[i])[k],
    cs = (d?.coords || []).filter(Boolean);
  if (!d) return;
  openView(false, i, { step: i, dir: k }, () =>
    cs.length > 1 && lengthKm(cs) > 0.03
      ? fitCoords(cs, 18.5)
      : cs.length && flyClose(cs[Math.floor((cs.length - 1) / 2)]),
  );
  scrollActiveStep();
}
export function showQuay(i: number) {
  const r = journey.steps[i];
  if (!r) return;
  openView(false, i, null, () => r.depLL && flyClose(r.depLL));
  focusOn(
    sheetDetent === 'low'
      ? jHead.querySelector<HTMLElement>(HEAD_SEL) || jHandle
      : jBody.querySelector<HTMLElement>('.overview-btn'),
    journeyEl,
  );
}
export function startFollowing() {
  stopFollowing();
  void askForCompass(false);
  setFollowing(true);
  followOpened();
  if (!gpsOn() && window.isSecureContext)
    navigator.geolocation?.getCurrentPosition(onPosition, onPositionError, {
      enableHighAccuracy: true,
      maximumAge: 10000,
      timeout: 15000,
    });
  setDetent('low');
  followCam();
  const p = journeyProgress();
  goToStep(p && !(p as TimedPlace).ended ? p.i : 0, true);
}
export const swissTicketTime = (departure: string | number) =>
  Object.fromEntries(
    new Intl.DateTimeFormat('en-GB', {
      timeZone: 'Europe/Zurich',
      year: 'numeric',
      month: '2-digit',
      day: '2-digit',
      hour: '2-digit',
      minute: '2-digit',
      hourCycle: 'h23',
    })
      .formatToParts(new Date(departure))
      .map((p) => [p.type, p.value]),
  );
const sbbStopId = (id: string | null | undefined) => /^0?(\d{7})$/.exec(String(id || ''))?.[1];
export function ticketLink() {
  const rides = rideSteps(),
    a = rides[0]?.s.from,
    b = rides.at(-1)?.s.to,
    dep = a?.aimedDep ?? a?.dep;
  if (!a || !b || !sbbStopId(stopUic(a)) || !sbbStopId(stopUic(b)) || dep == null) return null;
  const stop = (c: StopCall) => `${stopName(c).replace(/[_~]/g, ' ')}_I${sbbStopId(stopUic(c))}`,
    p = swissTicketTime(dep * 1000);
  // Of a single ride SBB's offer for its first connection, which is this one. With changes SBB's connections by the same way: its first one may
  // leave in the same minute and go another way for another price (docs/journeys.md, "The ticket").
  const single = rides.length === 1,
    trains = rides.filter((st) => st.s.legs[0]?.line?.mode === Mode.RAIL);
  const changes = trains
    .slice(0, -1)
    .map((st) => st.s.to)
    .filter((c): c is StopCall => !!c && !!sbbStopId(stopUic(c)))
    .slice(0, 5);
  const q = new URLSearchParams({
    stops: [a, ...changes, b].map(stop).join('~'),
    day: `${p.year}-${p.month}-${p.day}`,
    time: `${p.hour}_${p.minute}`,
    moment: 'dep',
    ...(single ? { trip: '0_0' } : changes.length && { via: 'true' }),
  });
  const el = Object.assign(
    h('a', 'pill-btn ticket', kIcon('ticket', 18), h('span', 'tk-long', 'Get ticket'), h('span', 'tk-short', 'Ticket')),
    { href: `https://www.sbb.ch/en${single ? '/offer' : ''}?${q}`, target: '_blank', rel: 'noopener' },
  );
  el.setAttribute('aria-label', 'Get a ticket for this journey on sbb.ch');
  return el;
}
export const journeyHeadline = () =>
  `${fmtTime(journeyStart())} – ${fmtTime(journeyEnd())} · ${
    rideSteps()
      .map((st) => lineLabel(st.s.line))
      .join(' → ') || 'On foot'
  }`;
export const journeyDescription = () =>
  [
    journeyHeadline(),
    ...rideSteps().map(
      (st) =>
        `${fmtTime(st.t0)} ${stopName(st.s.from)} → ${fmtTime(st.t1)} ${stopName(st.s.to)} · ${lineLabel(st.s.line)}`,
    ),
  ].join('\n');
export const sharedWhen = (s: SharedJourney) =>
  ((ms) => `${s.mode === 'arr' ? 'Arrives by' : 'Leaves'} ${fmtTime(ms)} · ${dayLabel(ms)}`)(
    ((s.mode === 'dep' && Number(s.rides.split('|')[1])) || s.at) * 1000,
  );
/** A journey from on board is found again (a reload) from the stop passed last: early enough to walk to its platform. */
const ABOARD_LEAD_S = 300;
const stopEnd = (c: StopCall | undefined, q = c?.quay, title = c && stopName(c)): JourneyDest | undefined =>
  q?.pos && title
    ? { title, lngLat: ll(q.pos), ...(q.stationId.startsWith('st:') && { kanteId: q.stationId }) }
    : undefined;
/** Where a journey from on board begins: the stop its vehicle passed last. From anywhere else its rides are not found again. */
export const onboardStart = () =>
  isOnboard(journey.conn) ? stopEnd(journey.conn!.parts.find(isRide)!.from) : undefined;
let sharing = false;
export function shownJourney(): SharedJourney | null {
  const { conn, dest, origin, query } = journey,
    start = searchState.tripStart;
  return dest && origin && conn
    ? {
        from: onboardStart() || {
          title: journey.from,
          lngLat: origin.ll,
          subtitle: start?.subtitle,
          kanteId: start?.kanteId,
        },
        to: dest,
        mode: query.mode,
        at: query.mode === 'arr' ? conn.arr : conn.dep - (isOnboard(conn) ? ABOARD_LEAD_S : 0),
        rides: ridesOf(conn),
        ...(journey.via && { via: journey.via }),
      }
    : null;
}
/** The journey on show for a link: not from where you are but from the stop it boards at, a minute before (and to the stop, likewise), or from the via on that walk. On foot all the way: when one sets out. */
export function journeyForAll(s: SharedJourney): SharedJourney {
  const rides = rideSteps(),
    first = rides[0],
    last = rides.at(-1),
    vias = viasOf(s.via),
    at = (v?: JourneyVia) => (v ? viaStep(journey.steps, v.kanteId, viasOf(v).length)?.i : undefined);
  const isHost = (v: JourneyVia | undefined, c: StopCall | undefined) =>
    !!v?.kanteId && v.kanteId === c?.quay?.stationId;
  const v0 = at(vias[0]),
    v1 = at(vias.at(-1));
  // (a via on the walk to the first stop, or that stop, is where it begins: the rides are the same. Likewise at the end)
  const early =
      !!first &&
      senders(s.from.title) &&
      (isHost(vias[0], first.s.from) || (v0 != null && v0 < journey.steps.indexOf(first))),
    late =
      !!last &&
      senders(s.to.title) &&
      vias.length > Number(early) &&
      (isHost(vias.at(-1), last.s.to) || (v1 != null && v1 > journey.steps.indexOf(last)));
  const placeOf = ({ stayS: _, next: __, ...place }: JourneyVia): JourneyDest => place;
  const board = early ? placeOf(vias[0]) : stopEnd(first?.s.from),
    alight = late ? placeOf(vias.at(-1)!) : stopEnd(last?.s.to);
  const out = namedForAll(
      { ...s, via: chainVias(vias.slice(Number(early), vias.length - Number(late))) ?? undefined },
      board,
      alight,
    ),
    off = !!board && out.from === board,
    on = !!alight && out.to === alight;
  const when = s.mode === 'dep' ? off && planMs(first.s.from, 'dep') : on && planMs(last!.s.to, 'arr');
  return {
    ...out,
    mode: first ? out.mode : 'dep',
    at:
      !first && journey.conn ? journey.conn.dep : when ? Math.floor(when / 1000) + (s.mode === 'dep' ? -60 : 60) : s.at,
    description: journeyDescription().replace(
      /^\S+ – \S+/,
      `${fmtTime(off ? first.t0 : journeyStart())} – ${fmtTime(on ? last!.t1 : journeyEnd())}`,
    ),
  };
}
export async function shareJourney() {
  if (sharing) return;
  sharing = true;
  try {
    const { conn, dest, origin } = journey;
    if (!dest || !origin || (!conn && !journey.shared)) return;
    const shown = shownJourney(),
      shared = shown ? journeyForAll(shown) : namedForAll(journey.shared!);
    const title = `${shared.from.title} to ${shared.to.title}`;
    const text = `${title}: ${shared.description || sharedWhen(shared)}`;
    if (!rulesNow()) await loadRules().catch(() => {});
    const url = shareUrl(shared);
    sharing = false;
    try {
      if (navigator.share) await navigator.share({ title, text, ...(url && { url }) });
      else await copyText([text, url].filter(Boolean).join('\n')).then(() => showToast('Journey copied'));
    } catch (e) {
      const name = (e as Error).name;
      if (name !== 'AbortError' && name !== 'InvalidStateError')
        showToast(name === 'NotAllowedError' ? 'Link ready: tap Share again' : "Couldn't share the journey");
    }
  } finally {
    sharing = false;
  }
}
async function copyText(text: string) {
  if (navigator.clipboard) return navigator.clipboard.writeText(text);
  const was = document.activeElement as HTMLElement | null,
    ta = Object.assign(document.createElement('textarea'), { value: text, readOnly: true });
  ta.style.cssText = 'position:fixed;top:0;left:0;opacity:0';
  document.body.append(ta);
  ta.select();
  const ok = document.execCommand('copy');
  ta.remove();
  was?.focus({ preventScroll: true });
  if (!ok) throw Object.assign(new Error('Copy refused'), { name: 'NotAllowedError' });
}
/** Build the link locally. A walk between pins stays entirely in the web app's fragment. */
export function shareUrl(s: SharedJourney): string | null {
  const path = rulesNow()?.<string | null>('share', { send: { trip: linkTrip(s) } });
  if (!path) return null;
  if (path.startsWith('/')) return SERVER.engine + path;
  return Object.assign(new URL(linkPage(location.href, window.APP_CONFIG?.appUrl)), { search: '', hash: path }).href;
}
const ticketQuotes = new WeakMap<Journey, Promise<TicketFare | null>>();
export const ticketAmount = (amount: unknown): amount is number =>
  typeof amount === 'number' && Number.isFinite(amount) && amount >= 0;
/** Today's fare of exactly this journey, where transport.opendata.ch has it. */
function quoteTicket(conn: Journey) {
  if (ticketQuotes.has(conn)) return ticketQuotes.get(conn)!;
  const time = (c: StopCall, arr?: boolean) => Date.parse(callIso(c, arr) ?? '') / 1000;
  const rides: FareRide[] = conn.parts.filter(isRide).flatMap((ride) =>
    ride.legs.map((leg) => ({
      from: stopUic(leg.from!) ?? '',
      to: stopUic(leg.to!) ?? '',
      dep: time(leg.from!),
      arr: time(leg.to!, true),
      category: leg.line?.category || '',
    })),
  );
  const req = (async () => {
    if (!rides.length || !rides.every((r) => r.from && r.to && Number.isFinite(r.dep) && Number.isFinite(r.arr)))
      return null;
    const signal = AbortSignal.timeout?.(10000),
      p = swissTicketTime(rides[0].dep * 1000);
    const params = new URLSearchParams({
      from: rides[0].from,
      to: rides.at(-1)!.to,
      date: `${p.year}-${p.month}-${p.day}`,
      time: `${p.hour}:${p.minute}`,
      limit: '5',
    });
    const [list] = await Promise.all([fetch(`${FARE_API}connections?${params}`, { signal }), loadRules()]),
      body = list.ok ? await connectionIn(await list.text(), rides) : null;
    if (!body) return null;
    const fare = await fetch(`${FARE_API}fare`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body,
      signal,
    });
    return fare.ok ? quoteIn(await fare.text()) : null;
  })().catch(() => null);
  return ticketQuotes.set(conn, req).get(conn)!;
}
export function fareRow(hasTicket: boolean): FareRow | null {
  const conn = journey.conn,
    rides = rideSteps().map((step) => step.s);
  if (!conn || !rides.length) return null;
  const trip: FareTrip = {
    from: stopName(rides[0].from),
    to: stopName(rides.at(-1)!.to),
    departure: callIso(rides[0].from),
    rides: rides.map((ride) => [lineLabel(ride.line), stopName(ride.from), stopName(ride.to), callIso(ride.from)]),
  };
  const quote = hasTicket ? quoteTicket(conn) : Promise.resolve(null),
    theirs = SLOTS.render('journey.fare', (row) => row({ trip, hasTicket, quote }))[0];
  if (theirs || !hasTicket) return theirs || null;
  const summary = Object.assign(h('span', 'ticket-fare-summary'), { id: 'journeyFareSummary' });
  let fare: TicketFare | null = null;
  const show = () => {
    const shown = fare && fareShown(fare, trip.from, trip.to);
    summary.replaceChildren(...(shown ? fareWords(shown) : []));
    summary.title = shown ? 'Standard second-class fare' : '';
  };
  show();
  quote.then((result) => (fare = result) && summary.isConnected && show());
  return { row: h('div', 'ticket-fare-row aside', summary), refresh: show };
}
export interface CopyRide {
  dep: string;
  line: string;
  from: string;
  fromAt: string;
  arr: string;
  to: string;
  toAt: string;
}
export interface JourneyCopy {
  to: string;
  at: number;
  end: number;
  rides: CopyRide[];
}
const str200 = (v: unknown) => (typeof v === 'string' && v.length <= 200 ? v : null);
const KEPT = jsonKey<JourneyCopy | null>('journey-copy', {
  clean(saved) {
    const o = saved as Partial<JourneyCopy> | null;
    if (
      !o ||
      typeof o.to !== 'string' ||
      typeof o.at !== 'number' ||
      typeof o.end !== 'number' ||
      !Array.isArray(o.rides)
    )
      return undefined;
    const rides = o.rides.slice(0, 12).flatMap((v) => {
      if (!v || typeof v !== 'object') return [];
      const r = Object.fromEntries(
        ['dep', 'line', 'from', 'fromAt', 'arr', 'to', 'toAt'].map((k) => [
          k,
          str200((v as unknown as Record<string, unknown>)[k]),
        ]),
      );
      return Object.values(r).every((x) => x != null) ? [r as unknown as CopyRide] : [];
    });
    return rides.length ? { to: o.to, at: o.at, end: o.end, rides } : null;
  },
  default: () => null,
  empty: (k) => !k,
});
function keepCopy() {
  if (!journey.dest || !journey.conn) return;
  const at = (st: JourneyRideStep, end: 'from' | 'to') =>
    platformOf(st.s[end]) === '–' ? '' : `${platformWord(st.s.line)} ${platformOf(st.s[end])}`;
  const rides = rideSteps().map<CopyRide>((st) => ({
    dep: fmtTime(st.t0),
    line: /^\d/.test(lineLabel(st.s.line))
      ? `${cap(categoryMode(st.s.line.category))} ${lineLabel(st.s.line)}`
      : lineLabel(st.s.line),
    from: stopName(st.s.from),
    fromAt: at(st, 'from'),
    arr: fmtTime(st.t1),
    to: stopName(st.s.to),
    toAt: at(st, 'to'),
  }));
  KEPT.set(rides.length ? { to: journey.dest.title, at: Date.now(), end: journeyEnd(), rides } : null);
}
let reopened: string | null = null;
export const reopening = (to: string) => {
  reopened = to;
};
export const copyLoaded = () => {
  reopened = null;
};
export const planChanged = copyLoaded;
export function copyGone() {
  reopened = null;
  KEPT.set(null);
}
export const copyFor = (to: string): JourneyCopy | null =>
  ((c) =>
    !c || c.to !== to || reopened !== to || Date.now() - c.at > 12 * 3600e3 || nowMs() - c.end > 30 * 60e3 ? null : c)(
    KEPT.get(),
  );
export function start() {
  const keepIfHidden = () => document.visibilityState === 'hidden' && keepCopy();
  addEventListener('pagehide', keepCopy);
  document.addEventListener('visibilitychange', keepIfHidden);
  addEventListener('app:live-changed', keepIfHidden);
}
