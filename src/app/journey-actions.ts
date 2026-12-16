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
import { h, kBtn, kIcon, setDetent, sheetDetent } from './sheet.ts';
import { renderSheet, walkDirections } from './sheet-content.ts';
import { fitCoords, fitJourney, goToStep, mapPadding } from './pill.ts';
import { lengthKm } from '../geo.ts';
import { journey, searchState, sheet, tracking } from './state.ts';
import { linkPage, shareRecord, sharedJourneyUrl, shortShareUrl, type SharedJourney } from '../shared-journey.ts';
import { KANTE } from '../engine.ts';
import { PRICING_HISTORY } from '../pricing-history.ts';
import { rowPrice, ticketAmount, ticketMoney, type TicketQuote } from '../journey-extras.ts';
import { quoteTicket, swissTicketTime } from './journey-fares.ts';
import { rideFacts } from './journey-row-extras.ts';
import { CLASS_KEY } from '../ticket-class.ts';
import { coverage, gaCovers, networkOf, swissStation, ticketOptions, type LonLat, type Passes } from '../ticket-options.ts';
import { openTicketChooser } from './ticket-chooser.ts';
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
// connection (trip=0_0) is this one (swissTicketTime(): journey-fares.ts). The page preselects the cheapest ticket for
// it (a supersaver ticket where there is one) and starts with a Half Fare Travelcard, which the buyer can change there.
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
// "More ways to buy": the ways to buy a ticket besides SBB's page, and which pass of the traveller's covers the trip.
// What the journey on show gives them: its rides' modes and operators, and every stop of every ride that has a position
// (the fare network is the one all of them lie in: ticket-options.ts). The choices and what to say are there.
const passesHeld = (): Passes => {
  const p = PRICING_HISTORY.profile();
  return { ga: p.hasGA === true, halfFare: p.hasHalfFare === true, regional: p.regionalPass ?? null };
};
function ticketFacts() {
  const rides = journey.steps.filter((st) => st.type === 'ride');
  const facts = rides.flatMap((st) => rideFacts(st.s));
  const points: LonLat[] = rides.flatMap((st) => st.stops.map((p): LonLat => [p[0], p[1]]));
  // (a ride's stop without a position is left out of `stops`: then not all of the ride is known, and no network is
  // claimed; nor for a trip with a stop that is not a Swiss station: a network's rectangles are drawn for Switzerland)
  const known = rides.every((st) => st.stops.length === st.s.stops.length && st.s.stops.every((c) => swissStation(stopUic(c))));
  return { facts, network: known ? networkOf(points) : null };
}
/** Whether the GA the traveller holds covers the journey on show (its footer shows "GA" for a price). */
export const gaOnShow = () => passesHeld().ga === true && gaCovers(ticketFacts().facts);
/** "More ways to buy" for the footer: a button for the sheet of choices (SBB first, as the link is), the passes'
 *  words in it. null: nothing to buy. */
export function ticketMore(): HTMLElement | null {
  const options = ticketOptions(sbbTicketUrl(), ticketFacts().network);
  if (!options.length) return null;
  const button = kBtn('ticket-more', null, () => {
    const { facts, network } = ticketFacts();
    openTicketChooser({
      options: ticketOptions(sbbTicketUrl(), network),
      coverage: coverage(passesHeld(), facts, network),
      trigger: button,
    });
  }, 'More ways to buy', kIcon('down', 14));
  button.setAttribute('aria-haspopup', 'dialog');
  return button;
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
export async function copyText(text: string) {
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

// ---- The fare of the journey on show (journey-fares.ts asks the fare service). The price shows at the end of the
//      journey's action bar, at the traveller's rate (Half Fare or full, Settings › Tickets and travelcards) and class.
//      The fare optimizer add-on (src/extensions/fares/) puts its own row in its place ('journey.fare'): the trip
//      confirmed into the trip history, saved prices, the fare suggestions. ----
/** The fare row of the journey's footer: an add-on's ('journey.fare') when one answers, else the fare service's price
 *  of the trip at the traveller's rate (with a ticket link only: the price of what the link sells). null: no row. */
export function fareRow(hasTicket: boolean, more?: HTMLElement | null): (FareRow & { withMore?: boolean }) | null {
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
  // the fare service is asked only for a trip the GA does not cover (resolved first: a covered trip is not sent), and
  // only once (the row's refresh() asks it when the GA is switched off while the footer is open)
  let asked: Promise<TicketQuote | null> | null = null;
  const quote = () => (asked ??= hasTicket ? quoteTicket(conn) : Promise.resolve(null));
  const theirs = SLOTS.render('journey.fare', (row) => row({ trip, hasTicket, quote, gaCovered: gaOnShow }))[0];
  if (theirs) return theirs;
  if (!hasTicket) return null;
  const summary = h('span', 'ticket-fare-summary');
  summary.id = 'journeyFareSummary';
  let fare: TicketQuote | null = null;
  const show = () => {
    // a GA that covers the trip: no price (the fare service is not asked), the GA said instead
    if (gaOnShow()) {
      summary.replaceChildren(h('span', 'ticket-fare-price', 'GA'), h('span', 'sr-only', ', '), h('span', 'ticket-fare-rate', 'Covered by your GA'));
      summary.title = '';
      return;
    }
    if (!asked) quote().then((result) => { fare = result; if (result && summary.isConnected) show(); });
    // at the traveller's rate, in the class they ride in (as the journey's row: journey-row-extras.ts)
    const price = rowPrice(fare, PRICING_HISTORY.profile().hasHalfFare === true, CLASS_KEY.get());
    // no fare known: the ticket button is enough
    summary.replaceChildren(...(price ? [
      h('span', 'ticket-fare-price', ticketMoney(price.amount)),
      h('span', 'sr-only', ', '), // (read "CHF 20.80, Full fare", not "CHF 20.80Full fare")
      h('span', 'ticket-fare-rate', price.half ? 'Half Fare' : 'Full fare', h('span', 'ticket-fare-class', price.cls === 1 ? ' · 1st class' : ' · 2nd class')),
    ] : []));
    summary.title = price ? (price.cls === 1 ? 'Standard first-class fare' : 'Standard second-class fare') : '';
  };
  show();
  return { row: h('div', 'ticket-fare-row aside', more, summary), refresh: show, withMore: !!more };
}
