// ---- The journey's action bar: what its buttons do, and the fare of the journey on show (further down) ----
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
import { PRICING_HISTORY } from '../pricing-history.ts';
import { limiter, ticketAmount, ticketMoney, type TicketQuote } from '../journey-extras.ts';
import { SLOTS, type FareRow, type FareTrip } from '../extensions/slots.ts';
import { KanteJourney, ridesOf, type Journey } from '../engine-journey.ts';
import { followOpened, stepLayer } from './journey-nav.ts';
import { nowMs } from '../now.ts';
import { focusOn } from '../announce.ts';
import type { StopCall } from '../kante-api.ts';

// Keeps the highlighted walking direction visible in jBody above #jFoot while stepping through directions (also at mid,
// where the bottom of #journey sits under #jFoot and extra bottom padding lets the last steps scroll into view).
function scrollActiveStep() {
  const row = jBody.querySelector<HTMLElement>('.steps .step.active');
  if (!row) return;
  const sc = sheetDetent === 'full' && journeyEl.classList.contains('sheet-scroll-all') ? journeyEl : jBody;
  const footTop = jFoot.offsetHeight ? jFoot.getBoundingClientRect().top : window.innerHeight;
  const b = sc.getBoundingClientRect(), r = row.getBoundingClientRect();
  const visH = Math.min(sc.clientHeight, footTop - b.top);
  if (visH < 48) return;
  if (sc === jBody) jBody.style.paddingBottom = sheetDetent === 'full' ? '' : `${Math.max(0, Math.ceil(jBody.clientHeight - visH))}px`;
  const relTop = r.top - b.top, relBot = r.bottom - b.top;
  const topInset = sc === journeyEl ? 34 : 8;
  if (relTop < topInset) sc.scrollTop += relTop - topInset;
  else if (relBot > visH - 8) sc.scrollTop += relBot - (visH - 8);
}

// The whole journey again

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
// One walking direction on the map, close up
export function focusDir(i: number, k: number) {
  const st = journey.steps[i], d = st && walkDirections(st)[k];
  if (!d) return;
  pauseFollowCam();
  stopFollowing();
  sheet.focus = { step: i, dir: k };
  stepLayer.open(); // Back: the whole journey again
  journey.step = i;
  journey.overview = false;
  tracking.userPickedAt = nowMs();
  refreshRouteHighlight();
  const cs = (d.coords || []).filter(Boolean);
  if (cs.length > 1 && lengthKm(cs) > 0.03) fitCoords(cs, 18.5);
  else if (cs.length) map.flyTo({ center: cs[Math.floor((cs.length - 1) / 2)], zoom: 18.5, bearing: 0, pitch: 0, padding: mapPadding(), duration: 700 });
  if (sheetDetent === 'full') setDetent('mid');
  renderSheet();
  scrollActiveStep();
}
// A boarding point close up
export function showQuay(i: number) {
  const r = journey.steps[i];
  if (!r) return;
  pauseFollowCam();
  stopFollowing();
  sheet.focus = null;
  stepLayer.open();
  journey.step = i;
  journey.overview = false;
  tracking.userPickedAt = nowMs();
  refreshRouteHighlight();
  if (r.depLL) map.flyTo({ center: r.depLL, zoom: 18.5, bearing: 0, pitch: 0, padding: mapPadding(), duration: 700 });
  if (sheetDetent === 'full') setDetent('mid');
  renderSheet();
  focusOn(sheetDetent === 'low'
    ? (jHead.querySelector<HTMLElement>('h1, h2, [role="heading"], .jhead-times b') || jHandle)
    : jBody.querySelector<HTMLElement>('.overview-btn'), journeyEl);
}
// Start (and "Back to where you are"): the sheet steps aside and the map follows you on the trip, turned the way you
// face (follow-cam.ts); until there is a GPS fix it shows the step you are on. The tap is the one iPhones need to
// be asked for the compass.
export function startFollowing() {
  stopFollowing(); // the map follows you, not a vehicle
  void askForCompass(true);
  setFollowing(true);
  followOpened(); // Back: the journey as it was before Start; a reload comes back to following it (journey-nav.ts)
  if (!gpsOn() && window.isSecureContext && navigator.geolocation) {
    navigator.geolocation.getCurrentPosition(onPosition, onPositionError, { enableHighAccuracy: true, maximumAge: 10000, timeout: 15000 });
  }
  setDetent('low');
  followCam(); // (once the sheet is down: the camera aims at the free part of the map)
  const p = journeyProgress();
  goToStep(p && !(p as TimedPlace).ended ? p.i : 0, true);
}
// "Get ticket": SBB's ticket page for this exact connection, ready to buy. SBB's own link format (read from sbb.ch):
//   /en/offer?stops=Name_I<stop id>~Name_I<stop id>&day=YYYY-MM-DD&time=HH_mm&moment=dep&trip=0_0
// From the first stop you board to the last one you leave, at the first departure (Swiss time), so SBB's first
// connection (trip=0_0) is this one. The page preselects the cheapest ticket for it (a supersaver ticket where
// there is one) and starts with a Half Fare Travelcard, which the buyer can change there.
export function swissTicketTime(departure: string | number) {
  return Object.fromEntries(new Intl.DateTimeFormat('en-GB', {
    timeZone: 'Europe/Zurich', year: 'numeric', month: '2-digit', day: '2-digit', hour: '2-digit', minute: '2-digit', hourCycle: 'h23',
  }).formatToParts(new Date(departure)).map((p) => [p.type, p.value]));
}
const sbbStopId = (id: string | null | undefined) => /^0?(\d{7})$/.exec(String(id || ''))?.[1];
function sbbTicketUrl() {
  const rides = journey.steps.filter((st) => st.type === 'ride');
  if (!rides.length) return null;
  const a = rides[0].s.from, b = rides[rides.length - 1].s.to;
  // (the timetable's time: the ticket is for the service as timetabled, however late it runs)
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
  if (!url) return null; // nothing to buy: a walk only, or a stop without an id
  const a = h('a', 'pill-btn ticket', kIcon('ticket', 18), h('span', 'tk-long', 'Get ticket'), h('span', 'tk-short', 'Ticket'));
  a.href = url;
  a.target = '_blank';
  a.rel = 'noopener';
  a.setAttribute('aria-label', 'Get a ticket for this journey on sbb.ch');
  return a;
}
// "14:05 – 15:10 · IC 8 → Tram 6": the journey on show, in a line
export function journeyHeadline() {
  const lines = journey.steps.filter((st) => st.type === 'ride').map(st => lineLabel(st.s.line)).join(' → ');
  return `${fmtTime(journeyStart())} – ${fmtTime(journeyEnd())} · ${lines || 'On foot'}`;
}
// What the journey on show is, line by line: the headline, then a line a ride (Share's text; a saved journey keeps it)
export function journeyDescription() {
  return [journeyHeadline(), ...journey.steps.filter((st) => st.type === 'ride')
    .map(st => `${fmtTime(st.t0)} ${stopName(st.s.from)} → ${fmtTime(st.t1)} ${stopName(st.s.to)} · ${lineLabel(st.s.line)}`)].join('\n');
}
// "Leaves 14:05 · Tomorrow": a shared journey before (or without) its connection
export const sharedWhen = (s: SharedJourney) => `${s.mode === 'arr' ? 'Arrives by' : 'Leaves'} ${fmtTime(s.at * 1000)} · ${dayLabel(s.at * 1000)}`;
// The link last made, for the journey it names: a second tap does not wait for the engine again (the link without
// it, '#r=', only for a minute: the engine may be back)
let lastShare: { key: string; url: string; until: number } | null = null;
let sharing = false; // a tap while the link is made or the share sheet is open does nothing
export async function shareJourney() {
  if (sharing) return;
  sharing = true;
  try { await share(); } finally { sharing = false; }
}
/** The journey on show as a link carries it (without its description): what Share sends, and what the address and
 *  the history entry of an open journey keep (journey-nav.ts). null while there is none. */
export function shownJourney(): SharedJourney | null {
  const { conn, dest, origin, query } = journey;
  if (!dest || !origin || !conn) return null;
  const start = searchState.tripStart;
  return {
    from: { title: journey.from, lngLat: origin.ll, subtitle: start?.subtitle, kanteId: start?.kanteId }, to: dest,
    mode: query.mode, at: query.mode === 'arr' ? conn.arr : conn.dep, rides: ridesOf(conn), core: KanteJourney.coreOf(conn) || undefined,
    // the settings it was planned with (opened from a link, or saved or reloaded from one, and found only at the
    // sender's pace: theirs), for the receiver to find it again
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
  // (the link is made: from here on a tap may share again; a browser whose share sheet never answers kept Share dead)
  sharing = false;
  try {
    if (navigator.share) await navigator.share({ title, text, url });
    else { await copyText(`${text}\n${url}`); showToast('Journey copied'); }
  } catch (e) {
    const name = (e as Error).name;
    // (the sheet closed; or tapped again while it is open: the browser answers that one InvalidStateError)
    if (name === 'AbortError' || name === 'InvalidStateError') return;
    // Waiting for the engine can outlast what the tap allows (Safari): the link is ready for the next tap
    showToast(name === 'NotAllowedError' ? 'Link ready: tap Share again' : 'Couldn\'t share the journey');
  }
}
// The clipboard, else (no Clipboard API: a page not served over HTTPS) the old way, a selected text and 'copy'
async function copyText(text: string) {
  if (navigator.clipboard) return navigator.clipboard.writeText(text);
  const was = document.activeElement as HTMLElement | null;
  const ta = document.createElement('textarea');
  ta.value = text;
  ta.readOnly = true; // (no keyboard)
  ta.style.cssText = 'position:fixed;top:0;left:0;opacity:0';
  document.body.append(ta);
  ta.select();
  const ok = document.execCommand('copy');
  ta.remove();
  was?.focus({ preventScroll: true });
  if (!ok) throw Object.assign(new Error('Copy refused'), { name: 'NotAllowedError' });
}
// The page links are made from: this one, or the address config.js says the app is published at (shared-journey.ts)
const page = () => linkPage(location.href, window.APP_CONFIG && window.APP_CONFIG.appUrl);
// The short link (the engine keeps the journey whole), else, without the engine, the journey in the link itself. A
// link to the published page (config.js appUrl) is opened with the hosted engine: a journey kept by another engine
// (one config.js or ?kante= chose) would not be found there, so then the journey goes in the link itself.
async function shareUrl(shared: SharedJourney) {
  const config = window.APP_CONFIG;
  const elsewhere = page() !== location.href && (KANTE.fromLink || typeof (config && config.kanteUrl) === 'string');
  if (!elsewhere) try {
    const record = shareRecord(shared);
    // an engine from before the settings went along takes the journey without them
    const { id, app } = await KANTE.shareSave(record).catch((e) => {
      if (KANTE.failure(e) !== 'refused' || !record.options) throw e;
      return KANTE.shareSave({ ...record, options: undefined });
    });
    // an engine the link chose (?kante=, one on this machine) is not where the /s/ page leads people
    if (/^[0-9A-Za-z]{10}$/.test(id) && typeof app === 'string') return shortShareUrl(page(), KANTE.fromLink ? '' : app, KANTE.base, id);
  } catch { /* off, down or refused */ }
  return sharedJourneyUrl(page(), shared);
}

// ---- The fare of the journey on show. The fare service is transport.opendata.ch's (POST /v1/fare): it prices a
//      connection of its own timetable, and names operators its own way ("SBB", where the engine says
//      "Schweizerische Bundesbahnen SBB"). So the engine's rides are first found among its connections, by their
//      stops and times; only an exact match is priced. Journeys themselves never come from there.
//      The price shows at the end of the journey's action bar, at the traveller's rate (Half Fare or full, Settings ›
//      Tickets and travelcards). The fare optimizer add-on (src/extensions/fares/) puts its own row in its place
//      ('journey.fare'): the trip confirmed into the trip history, saved prices, the fare suggestions. ----
interface FareCheckpoint { station: { id?: string | null; name?: string | null }; departure?: string | null; arrival?: string | null }
/** A ride as the fare service reads it: its two ends and its line (`operator` as that timetable names it, "SBB"). */
interface FareSection {
  departure: FareCheckpoint;
  arrival: FareCheckpoint;
  journey: { name?: string | null; category?: string | null; number?: string | null; operator?: string | null } | null;
}
/** A connection of the fare service's timetable, as far as it is read and sent back to be priced. */
interface FareConnection { sections: FareSection[] }

const FARE_API = 'https://transport.opendata.ch/v1/';
const ticketQuotes = new WeakMap<Journey, Promise<TicketQuote | null>>();
export { ticketAmount, ticketMoney };
/** What the service said of the journeys asked about (a journey of the list, or the one on show): null for none that
 *  matches, and not here before it answered. A row draws from this, so that drawing the list again asks nothing. */
const quoted = new WeakMap<Journey, TicketQuote | null>();
// A service that is overloaded or out of reach is left alone for a while: rows do not ask it again meanwhile.
let quietUntil = 0;
const quiet = (ms: number) => { quietUntil = Date.now() + ms; };
const failed = (response: Response) => { if (response.status === 429 || response.status >= 500) quiet(60_000); };
// The fare service's connection with exactly these rides (the same stops, times and categories), or null
async function matchFareConnection(sections: FareSection[], signal?: AbortSignal): Promise<FareConnection | null> {
  const first = sections[0], last = sections[sections.length - 1];
  const parts = swissTicketTime(first.departure.departure!);
  const params = new URLSearchParams({
    from: first.departure.station.id!,
    to: last.arrival.station.id!,
    date: `${parts.year}-${parts.month}-${parts.day}`,
    time: `${parts.hour}:${parts.minute}`,
    limit: '5',
  });
  const response = await fetch(`${FARE_API}connections?${params}`, { signal });
  if (!response.ok) { failed(response); return null; }
  const { connections }: { connections?: FareConnection[] } = await response.json();
  const sameStopTime = (a: FareCheckpoint, b: FareCheckpoint, field: 'departure' | 'arrival') => String(a.station.id) === String(b.station.id)
    && Date.parse(a[field]!) === Date.parse(b[field]!);
  const matches = (connections || []).filter((candidate) => {
    const rides = candidate.sections.filter((section) => section.journey);
    return rides.length === sections.length && rides.every((ride, i) =>
      sameStopTime(ride.departure, sections[i].departure, 'departure')
      && sameStopTime(ride.arrival, sections[i].arrival, 'arrival')
      && (!sections[i].journey!.category || ride.journey!.category === sections[i].journey!.category));
  });
  return matches.length === 1 ? matches[0] : null;
}
const priced = (fares: { full?: unknown; halfFare?: unknown } | undefined) => (fares && (ticketAmount(fares.full) || ticketAmount(fares.halfFare))
  ? { fare: fares.full as number, halfFare: fares.halfFare as number } : null);

/** Asks for the price of a journey once, however often it is asked for: the same answer to the footer and to its row.
 *  `outer` ends the request when the list the row is in is gone (the answer is then not kept: another list may ask
 *  again). */
function quoteTicket(conn: Journey, outer?: AbortSignal) {
  if (!ticketQuotes.has(conn)) {
    // Send only the data needed to price the exact rides: every trip ridden (a ride you stay seated on over
    // several trips is one section each), its two ends and its category; no walks, nothing else of the journey.
    const end = (call: StopCall, field: 'departure' | 'arrival', clock: 'dep' | 'arr'): FareCheckpoint => {
      const time = clock === 'dep' ? call.aimedDep ?? call.dep : call.aimedArr ?? call.arr; // (as timetabled)
      return { station: { id: stopUic(call) }, [field]: Number.isFinite(time) ? new Date(time! * 1000).toISOString() : null };
    };
    const sections: FareSection[] = conn.parts.filter(isRide).flatMap((ride) => ride.legs.map((leg) => ({
      departure: end(leg.from!, 'departure', 'dep'),
      arrival: end(leg.to!, 'arrival', 'arr'),
      journey: { category: leg.line?.category || '' },
    })));
    const request = (async (): Promise<TicketQuote | null> => {
      if (!sections.length || !sections.every(({ departure, arrival }) => departure.station.id && arrival.station.id
        && Number.isFinite(Date.parse(departure.departure!)) && Number.isFinite(Date.parse(arrival.arrival!)))) return null;
      const timeout = AbortSignal.timeout?.(10000);
      const signal = outer && timeout && AbortSignal.any ? AbortSignal.any([outer, timeout]) : outer || timeout;
      const connection = await matchFareConnection(sections, signal);
      if (!connection) return null;
      const response = await fetch(`${FARE_API}fare`, {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify(connection),
        signal,
      });
      if (!response.ok) { failed(response); return null; }
      const data = await response.json();
      const fares = data.currency === 'CHF' ? data.fares : null;
      const second = priced(fares?.['2nd']);
      return second ? { ...second, first: priced(fares?.['1st']) } : null;
    })().catch(() => {
      if (outer?.aborted) ticketQuotes.delete(conn); // (it ended unanswered: not "no price")
      else quiet(30_000); // (no connection, a reply that was not the service's)
      return null;
    });
    ticketQuotes.set(conn, request);
    void request.then((answer) => { if (!outer?.aborted) quoted.set(conn, answer); });
  }
  return ticketQuotes.get(conn)!;
}

// ---- The rows of the list: the price of each, at most two journeys asked about at once and only the rows on screen
//      (sheet-content.ts asks as a row comes into view). Another list ends what the old one had asked. ----
const rowQueue = limiter(2);
let rowList: object | null = null, rowEnd: AbortController | null = null;
/** What the fare service said of a journey asked about: null for no price, undefined while it has not answered. */
export const quotedFare = (conn: Journey) => quoted.get(conn);
/** Asks for a journey's price for its row (once; the footer's, when it is opened, is the same request), then `done`.
 *  `list` is the list the row is in: asking from another one ends what the earlier list's rows were waiting for. */
export function wantFare(conn: Journey, list: object, done: () => void) {
  if (quoted.has(conn) || Date.now() < quietUntil) return;
  if (list !== rowList) {
    rowEnd?.abort();
    rowQueue.drop();
    rowList = list;
    rowEnd = new AbortController();
  }
  const { signal } = rowEnd!;
  const open = ticketQuotes.get(conn);
  if (open) { void open.then(done); return; }
  void rowQueue.run(() => (signal.aborted ? Promise.resolve(null) : quoteTicket(conn, signal))).then((answer) => { if (answer !== undefined && !signal.aborted) done(); });
}

/** The fare row of the journey's footer: an add-on's ('journey.fare') when one answers, else the fare service's price
 *  of the trip at the traveller's rate (with a ticket link only: the price of what the link sells). null: no row. */
export function fareRow(hasTicket: boolean): FareRow | null {
  const conn = journey.conn;
  const rides = journey.steps.filter((step) => step.type === 'ride').map((step) => step.s);
  if (!conn || !rides.length) return null;
  const iso = (c: StopCall, t = c.aimedDep ?? c.dep) => (t != null ? new Date(t * 1000).toISOString() : null); // (as timetabled)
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
  let fare: TicketQuote | null = null;
  const show = () => {
    const reduced = PRICING_HISTORY.profile().hasHalfFare === true;
    const amount = fare?.[reduced ? 'halfFare' : 'fare'];
    // no fare known: the ticket button is enough
    summary.replaceChildren(...(ticketAmount(amount) ? [
      h('span', 'ticket-fare-price', ticketMoney(amount)),
      h('span', 'sr-only', ', '), // (read "CHF 20.80, Full fare", not "CHF 20.80Full fare")
      h('span', 'ticket-fare-rate', reduced ? 'Half Fare' : 'Full fare', h('span', 'ticket-fare-class', ' · 2nd class')),
    ] : []));
    summary.title = ticketAmount(amount) ? 'Standard second-class fare' : '';
  };
  show();
  quote.then((result) => { fare = result; if (result && summary.isConnected) show(); });
  return { row: h('div', 'ticket-fare-row aside', summary), refresh: show };
}
