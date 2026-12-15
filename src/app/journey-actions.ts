// ---- The journey's action bar: what its buttons do, and the fare of the journey on show (further down) ----
import { map } from './map.ts';
import { showToast } from '../toast.ts';
import { gpsOn, onPosition, onPositionError } from './location.ts';
import { setFollowing } from './trip-ends.ts';
import { jBody, jFoot, jHandle, jHead, journeyEl, refreshRouteHighlight } from './journey-map.ts';
import { dayLabel, fmtTime, journeyEnd, journeyStart, lineLabel, stopName, stopKey, isRide } from './journey-steps.ts';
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
import { PRICING_HISTORY, type TicketQuote } from '../pricing-history.ts';
import { money } from '../locale.ts';
import { SLOTS, type FareRow, type FareTrip } from '../extensions/slots.ts';
import { KanteJourney, ridesOf, type Journey } from '../engine-journey.ts';
import { followOpened, stepLayer } from './journey-nav.ts';
import { nowMs } from '../now.ts';
import { focusOn } from '../announce.ts';
import type { StopCall } from '../kante-api.ts';
import { ticketLinkFor, ticketTime, type TicketLink } from '../ticket-links.ts';
import { countryOfCall, fareNetworksAt, hasAtStop, type CallLike } from '../stop-region.ts';
import { PASS_PRICES, covers, coveringPasses, heldPasses } from '../passes.ts';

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
// "Get ticket": the ticket page of the shop of the country the journey starts in, for this connection where the
// shop's link can say it (src/ticket-links.ts): sbb.ch (its first connection, trip=0_0, is this one; the page
// preselects the cheapest ticket and starts with a Half Fare Travelcard, which the buyer can change there), bahn.de,
// ÖBB. From the first stop you board to the last one you leave, at the first departure as timetabled.
/** The ticket link of the journey on show; null with nothing to buy (a walk only, or a stop of no known country). */
export function journeyTicket(): TicketLink | null {
  const rides = journey.steps.filter((st) => st.type === 'ride');
  if (!rides.length) return null;
  const a = rides[0].s.from, b = rides[rides.length - 1].s.to;
  // (the timetable's time: the ticket is for the service as timetabled, however late it runs)
  const dep = a.aimedDep ?? a.dep;
  if (dep == null) return null;
  const end = (c: StopCall) => ({ name: stopName(c), id: c.quay?.stationId || '', number: c.quay?.stationNumber, country: countryOfCall(c) });
  return ticketLinkFor(end(a), end(b), dep * 1000);
}
export function ticketLink() {
  const t = journeyTicket();
  if (!t) return null;
  // the label names the shop: sbb.ch's as before ("Get ticket", its name for a screen reader), the others' on the button
  const long = t.shop === 'sbb' && t.exact ? 'Get ticket' : `${t.exact ? 'Ticket' : 'Tickets'} · ${t.label}`;
  const a = h('a', 'pill-btn ticket', kIcon('ticket', 18), h('span', 'tk-long', long), h('span', 'tk-short', 'Ticket'));
  a.href = t.url;
  a.target = '_blank';
  a.rel = 'noopener';
  a.dataset.shop = t.shop;
  a.setAttribute('aria-label', t.exact ? `Get a ticket for this journey on ${t.label}` : `Search for tickets on ${t.label}`);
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

// ---- The fare of the journey on show, by the regions its rides are in (their meta, src/regions.ts): where they have
//      tariffs of zones the engine prices (a region's `fareNetworks`: MVV's), the engine's (GetFare: a ticket for
//      the whole journey, the cheapest that holds, with what it is: "MVV single ticket, zones M–2", "MVV short
//      trip"); where their fare is an outside service's (Switzerland's), transport.opendata.ch's (POST /v1/fare). That one prices a connection of its own
//      timetable, and names operators its own way ("SBB", where the engine says "Schweizerische Bundesbahnen SBB"):
//      so the engine's rides are first found among its connections, by their stops and times; only an exact match is
//      priced. Journeys themselves never come from there. A journey whose rides are in regions of both kinds, or of
//      none, has no price.
//      The price shows at the end of the journey's action bar, at the traveller's rate (Half Fare or full, Settings ›
//      Tickets and travelcards; a network's ticket as its price list gives it). The fare optimizer add-on (src/extensions/fares/) puts its own row in its place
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
export const ticketAmount = (amount: unknown): amount is number => typeof amount === 'number' && Number.isFinite(amount) && amount >= 0;
export const ticketMoney = (amount: number) => `CHF ${Number.isInteger(amount) ? amount : amount.toFixed(2)}`;
// The fare service's connection with exactly these rides (the same stops, times and categories), or null
async function matchFareConnection(sections: FareSection[], signal?: AbortSignal): Promise<FareConnection | null> {
  const first = sections[0], last = sections[sections.length - 1];
  const parts = ticketTime(new Date(first.departure.departure!).getTime());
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

/** Where a journey's fare comes from: 'network' (the engine), 'service' (transport.opendata.ch), null (none): the
 *  regions of every ride's two ends must have a fare, and the same kind of it. */
function fareSource(calls: (CallLike | null | undefined)[]): 'network' | 'service' | null {
  const kinds = calls.map((c) => (!hasAtStop(c, 'fare') ? null : fareNetworksAt(c).length ? 'network' : 'service'));
  return kinds.length && kinds.every((k) => k && k === kinds[0]) ? kinds[0] : null;
}

/** The journey's ticket in a tariff of zones the engine prices (GetFare): every trip ridden with the calls boarded and
 *  got off at; null where none prices it whole. */
function quoteInNetwork(conn: Journey): Promise<TicketQuote | null> {
  const rides = conn.parts.filter(isRide).flatMap((ride) => ride.legs.map((leg) => ({
    tripId: leg.tripId, date: leg.serviceDate, fromSeq: leg.from?.seq ?? 0, toSeq: leg.to?.seq ?? 0,
  })));
  if (!rides.length || rides.some((r) => !r.tripId || !r.date || r.fromSeq >= r.toSeq)) return Promise.resolve(null);
  return KANTE.fare({ rides }).then(({ fare }) => {
    if (!fare || fare.currency !== 'EUR' || !ticketAmount(fare.amount)) return null;
    const zones = !fare.zones ? '' : `, ${fare.zones.includes('–') ? 'zones' : 'zone'} ${fare.zones}`;
    return { fare: fare.amount / 100, halfFare: null, currency: 'EUR' as const, label: `${fare.networkName} ${fare.product}${zones}` };
  }).catch(() => null);
}

/** The journey's fare from its source (fareSource()), asked once a journey. */
function quoteTicket(conn: Journey, source: 'network' | 'service'): Promise<TicketQuote | null> {
  if (!ticketQuotes.has(conn)) ticketQuotes.set(conn, source === 'network' ? quoteInNetwork(conn) : quoteFromService(conn));
  return ticketQuotes.get(conn)!;
}

/** The journey's fare from Switzerland's fare service (transport.opendata.ch): full and Half Fare, in francs. */
function quoteFromService(conn: Journey): Promise<TicketQuote | null> {
  // Send only the data needed to price the exact rides: every trip ridden (a ride you stay seated on over
  // several trips is one section each), its two ends and its category; no walks, nothing else of the journey.
  const end = (call: StopCall, field: 'departure' | 'arrival', clock: 'dep' | 'arr'): FareCheckpoint => {
    const time = clock === 'dep' ? call.aimedDep ?? call.dep : call.aimedArr ?? call.arr; // (as timetabled)
    return { station: { id: stopKey(call) }, [field]: Number.isFinite(time) ? new Date(time! * 1000).toISOString() : null };
  };
  const sections: FareSection[] = conn.parts.filter(isRide).flatMap((ride) => ride.legs.map((leg) => ({
    departure: end(leg.from!, 'departure', 'dep'),
    arrival: end(leg.to!, 'arrival', 'arr'),
    journey: { category: leg.line?.category || '' },
  })));
  return (async () => {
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
}

/** The fare row of the journey's footer: an add-on's ('journey.fare') when one answers, else the journey's price (with
 *  a ticket link only): at the traveller's rate from Switzerland's fare service (for what sbb.ch's link sells), as
 *  the network's price list gives it from the engine. null: no row. */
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
  // a journey a pass the traveller holds covers in full (Germany, Austria: src/passes.ts) needs no ticket: said so,
  // in place of a price or a fare form
  const passRides = rides.map((ride) => ({ from: countryOfCall(ride.from), to: countryOfCall(ride.to),
    category: ride.line.category, operator: ride.line.operator }));
  const covering = coveringPasses(passRides, heldPasses());
  if (covering) {
    const names = covering.map((p) => PASS_PRICES[p].name);
    const summary = h('span', 'ticket-fare-summary', `Covered by your ${names.join(' and ')}`);
    summary.id = 'journeyFareSummary';
    return { row: h('div', 'ticket-fare-row aside', summary) };
  }
  // a price per journey only where one can be had (docs/regions.md, "Fares and passes"): a network the engine prices
  // (MVV's), or Switzerland's fare service for what sbb.ch sells; none for the rest of Germany and Austria. A journey
  // starting there is entered in euros
  const source = fareSource(rides.flatMap((ride) => [ride.from, ride.to]));
  const start = passRides[0].from;
  const euro = start === 'de' || start === 'at'
    ? { country: start, regional: passRides.every((r) => covers('deutschlandticket', r)) } : null;
  const shop = journeyTicket();
  const quote = !hasTicket ? Promise.resolve(null)
    : source === 'network' && KANTE.has('fare') ? quoteTicket(conn, 'network')
      : source === 'service' && shop?.shop === 'sbb' ? quoteTicket(conn, 'service') : Promise.resolve(null);
  const theirs = SLOTS.render('journey.fare', (row) => row({ trip, hasTicket, quote, shop: shop?.shop ?? null, euro }))[0];
  if (theirs) return theirs;
  if (!hasTicket) return null;
  const summary = h('span', 'ticket-fare-summary');
  summary.id = 'journeyFareSummary';
  let fare: TicketQuote | null = null;
  const show = () => {
    // (a network's ticket has one price, in its currency, and says what it is)
    const reduced = !fare?.currency && PRICING_HISTORY.profile().hasHalfFare === true;
    const amount = fare?.[reduced ? 'halfFare' : 'fare'];
    // no fare known: the ticket button is enough
    summary.replaceChildren(...(ticketAmount(amount) ? [
      h('span', 'ticket-fare-price', fare?.currency ? money(amount, fare.currency) : ticketMoney(amount)),
      h('span', 'sr-only', ', '), // (read "CHF 20.80, Full fare", not "CHF 20.80Full fare")
      fare?.label ? h('span', 'ticket-fare-rate', fare.label)
        : h('span', 'ticket-fare-rate', reduced ? 'Half Fare' : 'Full fare', h('span', 'ticket-fare-class', ' · 2nd class')),
    ] : []));
    summary.title = !ticketAmount(amount) ? '' : fare?.label ? `${fare.label}, by the network's price list` : 'Standard second-class fare';
  };
  show();
  quote.then((result) => { fare = result; if (result && summary.isConnected) show(); });
  return { row: h('div', 'ticket-fare-row aside', summary), refresh: show };
}
