// Journey action bar handlers, SBB ticket links, sharing, and fare lookup.
import { map } from './map.ts';
import { showToast } from '../toast.ts';
import { gpsOn, onPosition, onPositionError } from './location.ts';
import { setFollowing } from './trip-ends.ts';
import { jBody, jFoot, jHandle, jHead, journeyEl, refreshRouteHighlight } from './journey-map.ts';
import { dayLabel, fmtTime, journeyEnd, journeyStart, lineLabel, stopName, stopUic, isRide } from './journey-steps.ts';
import { journeyProgress, type TimedPlace } from './tracking.ts';
import { followCam, pauseFollowCam } from './follow-cam.ts';
import { stopFollowing } from './vehicle-follow.ts';
import { askForCompass } from './heading.ts';
import { h, kIcon, setDetent, sheetDetent } from './sheet.ts';
import { renderSheet, walkDirections } from './sheet-content.ts';
import { fitCoords, fitJourney, goToStep, mapPadding } from './pill.ts';
import { lengthKm } from '../geo.ts';
import { journey, searchState, sheet, tracking } from './state.ts';
import { linkPage, shareRecord, sharedJourneyUrl, shortShareUrl, type SharedJourney } from '../shared-journey.ts';
import { KANTE } from '../engine.ts';
import { PRICING_HISTORY, type TicketFare } from '../pricing-history.ts';
import { SLOTS, type FareRow, type FareTrip } from '../extensions/slots.ts';
import { KanteJourney, ridesOf, type Journey } from '../engine-journey.ts';
import { followOpened, stepLayer } from './journey-nav.ts';
import { nowMs } from '../now.ts';
import { focusOn } from '../announce.ts';
import type { StopCall } from '../kante-api.ts';

function scrollActiveStep() {
  const row = jBody.querySelector<HTMLElement>('.steps .step.active');
  if (!row) return;
  const sc = sheetDetent === 'full' && journeyEl.classList.contains('sheet-scroll-all') ? journeyEl : jBody;
  const footTop = jFoot.offsetHeight ? jFoot.getBoundingClientRect().top : window.innerHeight;
  const b = sc.getBoundingClientRect();
  const r = row.getBoundingClientRect();
  const visH = Math.min(sc.clientHeight, footTop - b.top);
  if (visH < 48) return;
  if (sc === jBody) jBody.style.paddingBottom = sheetDetent === 'full' ? '' : `${Math.max(0, Math.ceil(jBody.clientHeight - visH))}px`;
  const relTop = r.top - b.top;
  const relBot = r.bottom - b.top;
  const topInset = sc === journeyEl ? 34 : 8;
  if (relTop < topInset) sc.scrollTop += relTop - topInset;
  else if (relBot > visH - 8) sc.scrollTop += relBot - (visH - 8);
}

function enterStepFocus(i: number, focus: { step: number; dir: number } | null) {
  pauseFollowCam();
  stopFollowing();
  sheet.focus = focus;
  stepLayer.open();
  journey.step = i;
  journey.overview = false;
  tracking.userPickedAt = nowMs();
  refreshRouteHighlight();
}

export function overview() {
  const wasStep = journey.step;
  stepLayer.closed();
  pauseFollowCam();
  stopFollowing();
  sheet.focus = null;
  jBody.style.paddingBottom = '';
  journey.overview = true;
  refreshRouteHighlight();
  fitJourney();
  renderSheet();
  focusOn(jBody.querySelector<HTMLElement>(`[data-step="${wasStep}"]`)
    || jHead.querySelector<HTMLElement>('h1, h2, [role="heading"], .jhead-times b'), journeyEl);
}

export function focusDir(i: number, k: number) {
  const st = journey.steps[i];
  const d = st && walkDirections(st)[k];
  if (!d) return;
  enterStepFocus(i, { step: i, dir: k });
  const cs = (d.coords || []).filter(Boolean);
  if (cs.length > 1 && lengthKm(cs) > 0.03) fitCoords(cs, 18.5);
  else if (cs.length) map.flyTo({ center: cs[Math.floor((cs.length - 1) / 2)], zoom: 18.5, bearing: 0, pitch: 0, padding: mapPadding(), duration: 700 });
  if (sheetDetent === 'full') setDetent('mid');
  renderSheet();
  scrollActiveStep();
}

export function showQuay(i: number) {
  const r = journey.steps[i];
  if (!r) return;
  enterStepFocus(i, null);
  if (r.depLL) map.flyTo({ center: r.depLL, zoom: 18.5, bearing: 0, pitch: 0, padding: mapPadding(), duration: 700 });
  if (sheetDetent === 'full') setDetent('mid');
  renderSheet();
  focusOn(sheetDetent === 'low'
    ? (jHead.querySelector<HTMLElement>('h1, h2, [role="heading"], .jhead-times b') || jHandle)
    : jBody.querySelector<HTMLElement>('.overview-btn'), journeyEl);
}

export function startFollowing() {
  stopFollowing();
  void askForCompass(true);
  setFollowing(true);
  followOpened();
  if (!gpsOn() && window.isSecureContext && navigator.geolocation) {
    navigator.geolocation.getCurrentPosition(onPosition, onPositionError, { enableHighAccuracy: true, maximumAge: 10000, timeout: 15000 });
  }
  setDetent('low');
  followCam();
  const p = journeyProgress();
  goToStep(p && !(p as TimedPlace).ended ? p.i : 0, true);
}

export function swissTicketTime(departure: string | number) {
  return Object.fromEntries(new Intl.DateTimeFormat('en-GB', {
    timeZone: 'Europe/Zurich', year: 'numeric', month: '2-digit', day: '2-digit', hour: '2-digit', minute: '2-digit', hourCycle: 'h23',
  }).formatToParts(new Date(departure)).map((p) => [p.type, p.value]));
}

const sbbStopId = (id: string | null | undefined) => /^0?(\d{7})$/.exec(String(id || ''))?.[1];

function sbbTicketUrl() {
  const rides = journey.steps.filter((st) => st.type === 'ride');
  if (!rides.length) return null;
  const a = rides[0].s.from;
  const b = rides[rides.length - 1].s.to;
  const dep = a.aimedDep ?? a.dep;
  if (!sbbStopId(stopUic(a)) || !sbbStopId(stopUic(b)) || dep == null) return null;
  const stop = (c: StopCall) => `${stopName(c).replace(/[_~]/g, ' ')}_I${sbbStopId(stopUic(c))}`;
  const parts = swissTicketTime(dep * 1000);
  const q = new URLSearchParams({
    stops: `${stop(a)}~${stop(b)}`,
    day: `${parts.year}-${parts.month}-${parts.day}`,
    time: `${parts.hour}_${parts.minute}`,
    moment: 'dep',
    trip: '0_0',
  });
  return `https://www.sbb.ch/en/offer?${q}`;
}

export function ticketLink() {
  const url = sbbTicketUrl();
  if (!url) return null;
  const a = h('a', 'pill-btn ticket', kIcon('ticket', 18), h('span', 'tk-long', 'Get ticket'), h('span', 'tk-short', 'Ticket'));
  a.href = url;
  a.target = '_blank';
  a.rel = 'noopener';
  a.setAttribute('aria-label', 'Get a ticket for this journey on sbb.ch');
  return a;
}

export function journeyHeadline() {
  const lines = journey.steps.filter((st) => st.type === 'ride').map((st) => lineLabel(st.s.line)).join(' → ');
  return `${fmtTime(journeyStart())} – ${fmtTime(journeyEnd())} · ${lines || 'On foot'}`;
}

export function journeyDescription() {
  return [
    journeyHeadline(),
    ...journey.steps.filter((st) => st.type === 'ride')
      .map((st) => `${fmtTime(st.t0)} ${stopName(st.s.from)} → ${fmtTime(st.t1)} ${stopName(st.s.to)} · ${lineLabel(st.s.line)}`),
  ].join('\n');
}

export const sharedWhen = (s: SharedJourney) => `${s.mode === 'arr' ? 'Arrives by' : 'Leaves'} ${fmtTime(s.at * 1000)} · ${dayLabel(s.at * 1000)}`;

let lastShare: { key: string; url: string; until: number } | null = null;
let sharing = false;

export async function shareJourney() {
  if (sharing) return;
  sharing = true;
  try { await share(); } finally { sharing = false; }
}

export function shownJourney(): SharedJourney | null {
  const { conn, dest, origin, query } = journey;
  if (!dest || !origin || !conn) return null;
  const start = searchState.tripStart;
  return {
    from: { title: journey.from, lngLat: origin.ll, subtitle: start?.subtitle, kanteId: start?.kanteId },
    to: dest,
    mode: query.mode,
    at: query.mode === 'arr' ? conn.arr : conn.dep,
    rides: ridesOf(conn),
    core: KanteJourney.coreOf(conn) || undefined,
    options: journey.sharedBySender || journey.options?.request.body.options || KanteJourney.options(),
  };
}

async function share() {
  const { conn, dest, origin } = journey;
  if (!dest || !origin || (!conn && !journey.shared)) return;
  const title = `${journey.from} to ${dest.title}`;
  const shown = shownJourney();
  const shared: SharedJourney = shown ? { ...shown, description: journeyDescription() } : journey.shared!;
  const text = `${title}: ${shared.description || sharedWhen(shared)}`;
  const key = JSON.stringify(shareRecord(shared));
  const url = lastShare?.key === key && Date.now() < lastShare.until ? lastShare.url : await shareUrl(shared);
  lastShare = { key, url, until: url.includes('#r=') ? Date.now() + 60000 : Infinity };
  sharing = false;
  try {
    if (navigator.share) await navigator.share({ title, text, url });
    else { await copyText(`${text}\n${url}`); showToast('Journey copied'); }
  } catch (e) {
    const name = (e as Error).name;
    if (name === 'AbortError' || name === 'InvalidStateError') return;
    showToast(name === 'NotAllowedError' ? 'Link ready: tap Share again' : "Couldn't share the journey");
  }
}

async function copyText(text: string) {
  if (navigator.clipboard) return navigator.clipboard.writeText(text);
  const was = document.activeElement as HTMLElement | null;
  const ta = document.createElement('textarea');
  ta.value = text;
  ta.readOnly = true;
  ta.style.cssText = 'position:fixed;top:0;left:0;opacity:0';
  document.body.append(ta);
  ta.select();
  const ok = document.execCommand('copy');
  ta.remove();
  was?.focus({ preventScroll: true });
  if (!ok) throw Object.assign(new Error('Copy refused'), { name: 'NotAllowedError' });
}

const page = () => linkPage(location.href, window.APP_CONFIG && window.APP_CONFIG.appUrl);

async function shareUrl(shared: SharedJourney) {
  const config = window.APP_CONFIG;
  const elsewhere = page() !== location.href && (KANTE.fromLink || typeof (config && config.kanteUrl) === 'string');
  if (!elsewhere) {
    try {
      const record = shareRecord(shared);
      const { id, app } = await KANTE.shareSave(record).catch((e) => {
        if (KANTE.failure(e) !== 'refused' || !record.options) throw e;
        return KANTE.shareSave({ ...record, options: undefined });
      });
      if (/^[0-9A-Za-z]{10}$/.test(id) && typeof app === 'string') return shortShareUrl(page(), KANTE.fromLink ? '' : app, KANTE.base, id);
    } catch { /* off, down or refused */ }
  }
  return sharedJourneyUrl(page(), shared);
}

interface FareCheckpoint { station: { id?: string | null; name?: string | null }; departure?: string | null; arrival?: string | null }
interface FareSection {
  departure: FareCheckpoint;
  arrival: FareCheckpoint;
  journey: { name?: string | null; category?: string | null; number?: string | null; operator?: string | null } | null;
}
interface FareConnection { sections: FareSection[] }

const FARE_API = 'https://transport.opendata.ch/v1/';
const ticketQuotes = new WeakMap<Journey, Promise<TicketFare | null>>();
export const ticketAmount = (amount: unknown): amount is number => typeof amount === 'number' && Number.isFinite(amount) && amount >= 0;
export const ticketMoney = (amount: number) => `CHF ${Number.isInteger(amount) ? amount : amount.toFixed(2)}`;

async function matchFareConnection(sections: FareSection[], signal?: AbortSignal): Promise<FareConnection | null> {
  const first = sections[0];
  const last = sections[sections.length - 1];
  const parts = swissTicketTime(first.departure.departure!);
  const params = new URLSearchParams({
    from: first.departure.station.id!,
    to: last.arrival.station.id!,
    date: `${parts.year}-${parts.month}-${parts.day}`,
    time: `${parts.hour}:${parts.minute}`,
    limit: '5',
  });
  const response = await fetch(`${FARE_API}connections?${params}`, { signal });
  if (!response.ok) return null;
  const { connections }: { connections?: FareConnection[] } = await response.json();
  const sameStopTime = (a: FareCheckpoint, b: FareCheckpoint, field: 'departure' | 'arrival') =>
    String(a.station.id) === String(b.station.id) && Date.parse(a[field]!) === Date.parse(b[field]!);
  const matches = (connections || []).filter((candidate) => {
    const rides = candidate.sections.filter((section) => section.journey);
    return rides.length === sections.length && rides.every((ride, i) =>
      sameStopTime(ride.departure, sections[i].departure, 'departure')
      && sameStopTime(ride.arrival, sections[i].arrival, 'arrival')
      && (!sections[i].journey!.category || ride.journey!.category === sections[i].journey!.category));
  });
  return matches.length === 1 ? matches[0] : null;
}

function quoteTicket(conn: Journey) {
  if (!ticketQuotes.has(conn)) {
    const end = (call: StopCall, field: 'departure' | 'arrival', clock: 'dep' | 'arr'): FareCheckpoint => {
      const time = clock === 'dep' ? call.aimedDep ?? call.dep : call.aimedArr ?? call.arr;
      return { station: { id: stopUic(call) }, [field]: Number.isFinite(time) ? new Date(time! * 1000).toISOString() : null };
    };
    const sections: FareSection[] = conn.parts.filter(isRide).flatMap((ride) => ride.legs.map((leg) => ({
      departure: end(leg.from!, 'departure', 'dep'),
      arrival: end(leg.to!, 'arrival', 'arr'),
      journey: { category: leg.line?.category || '' },
    })));
    const request = (async () => {
      if (!sections.length || !sections.every(({ departure, arrival }) => departure.station.id && arrival.station.id
        && Number.isFinite(Date.parse(departure.departure!)) && Number.isFinite(Date.parse(arrival.arrival!)))) return null;
      const signal = AbortSignal.timeout?.(10000);
      const connection = await matchFareConnection(sections, signal);
      if (!connection) return null;
      const response = await fetch(`${FARE_API}fare`, {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify(connection),
        signal,
      });
      if (!response.ok) return null;
      const data = await response.json();
      const second = data.currency === 'CHF' && data.fares?.['2nd'];
      if (!second || (!ticketAmount(second.full) && !ticketAmount(second.halfFare))) return null;
      return { fare: second.full, halfFare: second.halfFare };
    })().catch(() => null);
    ticketQuotes.set(conn, request);
  }
  return ticketQuotes.get(conn)!;
}

export function fareRow(hasTicket: boolean): FareRow | null {
  const conn = journey.conn;
  const rides = journey.steps.filter((step) => step.type === 'ride').map((step) => step.s);
  if (!conn || !rides.length) return null;
  const iso = (c: StopCall, t = c.aimedDep ?? c.dep) => (t != null ? new Date(t * 1000).toISOString() : null);
  const trip: FareTrip = {
    from: stopName(rides[0].from),
    to: stopName(rides[rides.length - 1].to),
    departure: iso(rides[0].from),
    rides: rides.map((ride) => [lineLabel(ride.line), stopName(ride.from), stopName(ride.to), iso(ride.from)]),
  };
  const quote = hasTicket ? quoteTicket(conn) : Promise.resolve(null);
  const theirs = SLOTS.render('journey.fare', (row) => row({ trip, hasTicket, quote }))[0];
  if (theirs) return theirs;
  if (!hasTicket) return null;
  const summary = h('span', 'ticket-fare-summary');
  summary.id = 'journeyFareSummary';
  let fare: TicketFare | null = null;
  const show = () => {
    const reduced = PRICING_HISTORY.profile().hasHalfFare === true;
    const amount = fare?.[reduced ? 'halfFare' : 'fare'];
    summary.replaceChildren(...(ticketAmount(amount) ? [
      h('span', 'ticket-fare-price', ticketMoney(amount)),
      h('span', 'sr-only', ', '),
      h('span', 'ticket-fare-rate', reduced ? 'Half Fare' : 'Full fare', h('span', 'ticket-fare-class', ' · 2nd class')),
    ] : []));
    summary.title = ticketAmount(amount) ? 'Standard second-class fare' : '';
  };
  show();
  quote.then((result) => { fare = result; if (result && summary.isConnected) show(); });
  return { row: h('div', 'ticket-fare-row aside', summary), refresh: show };
}
