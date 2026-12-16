// ---------- Live trip sharing ("Follow my trip"): the page's part (docs/live-share.md) ----------
// The traveller: while following a journey, "Share live" in its action bar opens a page that says exactly what is
// shared and for how long, with a switch for a rough position (off unless switched on). "Share link" starts the share
// on the Kante engine and hands the link to the phone's share sheet. While it is on, the bar shows a "Sharing live"
// chip in its place (it opens the same page, with "Stop sharing"), and the phone sends where the traveller is on the
// journey (src/live-share.ts: at once on a new step, every 30–60 s otherwise) while the app is open. It ends with
// "Stop sharing", when another journey is shown or the trip is closed, 30 min after the arrival, and after 12 h at
// the latest. The share's id and secret token are kept on the device (`live-share`, src/store.ts), so a reload of the
// journey goes on sharing.
//
// The one following: a link '#live=<id>' (the engine's /s/<id> page leads to it) opens the journey as a shared one
// does (journey-nav.ts openLink()), with a card at the top of its sheet: where the traveller is (on which ride, the
// last stop passed), when they arrive with the delay, how old that is, and "Trip ended" once it is over; a dot on
// the map at the last stop passed (or the rough position, when shared). It asks again every 20 s while the page is
// in sight, never while it is hidden.
import * as maplibregl from 'maplibre-gl';
import { map } from './map.ts';
import { KANTE } from '../engine.ts';
import { CODE } from '../grpc-web.ts';
import { jsonKey, textKey } from '../store.ts';
import { showToast } from '../toast.ts';
import { announce, focusOn } from '../announce.ts';
import { LAYERS } from '../layers.ts';
import { nowMs } from '../now.ts';
import { LivePhase, ll, type LiveShare, type StopCall } from '../kante-api.ts';
import { linkPage, makesRides, shareRecord } from '../shared-journey.ts';
import {
  POLL_MS, agoText, compactProgress, etaOf, etaText, liveEnd, liveEnds, liveShareUrl, sentOf, shareFate, shouldSend, tripKey,
  type LiveProgressInit, type LiveSent, type LiveWhere,
} from '../live-share.ts';
import { ridesOf } from '../engine-journey.ts';
import { fmtTime, journeyEnd, stopName, type JourneyRideStep } from './journey-steps.ts';
import { journeyProgress, stopKms, type TimedPlace } from './tracking.ts';
import { gpsOn, userLngLat } from './location.ts';
import { h, kBadge, kBtn, kIcon } from './sheet.ts';
import { copyText, journeyDescription, shownJourney } from './journey-actions.ts';
import { journey, tracking } from './state.ts';

// ---------------------------------------------------------------- the traveller's share

/** A live share started on this device: the engine's id and token, the link, which journey (tripKey(): its rides and
 *  destination), whether the rough position goes along, when it started and ends (ms), and when the traveller
 *  arrived (ms). */
interface Kept { id: string; token: string; url: string; trip: string; near: boolean; started: number; endsAt: number; arrived?: number }
const LIVE_KEY = jsonKey<Kept | null>('live-share', {
  clean: (v) => {
    const k = v as Kept | null;
    if (!k || typeof k !== 'object') return undefined;
    const text = (s: unknown) => typeof s === 'string' && s.length < 3000;
    return /^[0-9A-Za-z]{12}$/.test(String(k.id)) && /^[0-9A-Za-z]{32}$/.test(String(k.token)) && text(k.url) && text(k.trip)
      && Number.isFinite(k.started) && Number.isFinite(k.endsAt) ? { ...k, near: k.near === true } : undefined;
  },
  default: () => null,
});
/** The id of the share this tab shares (it started it, or has shown its journey), kept for the tab: a reload of it
 *  goes on sharing, and ends the share when its journey does not come back; another tab only mirrors it. */
const TAB_KEY = textKey('live-share-tab', { area: 'session' });
let kept: Kept | null = LIVE_KEY.get();
let mine = !!kept && TAB_KEY.get() === kept.id;
let lastSent: LiveSent | null = null;
let sending = false;
let retryAt = 0;
let ticker: number | undefined;
/** When the journey shared was last on show in this tab (ms): a reload brings it back after a few seconds. */
let seenAt = Date.now();

/** The journey on show, as a share names it (null: none). */
const shownTrip = () => (journey.conn ? tripKey(ridesOf(journey.conn), journey.dest) : null);
/** Whether the journey on show is being shared live from this device. */
export const sharingLive = () => !!kept && kept.trip === shownTrip();
/** What the action bar shows of live sharing: the chip, the button (an engine that has it: its meta), or nothing
 *  (sheet-content.ts renderFoot() draws the bar again when it changes). */
export const liveBarState = () => (sharingLive() ? 'on' : KANTE.has('live-share') ? 'can' : '');

/** The journey's action bar: "Share live" while following, or the "Sharing live" chip while it is shared. */
export function liveShareButton(following: boolean): HTMLElement | null {
  if (sharingLive()) {
    const b = kBtn('pill-btn live-chip', null, () => openPage(), h('span', 'live-dot', ''), 'Sharing live');
    b.dataset.act = 'live';
    b.setAttribute('aria-haspopup', 'dialog');
    return b;
  }
  if (!following || !KANTE.has('live-share') || !journey.conn) return null;
  const b = kBtn('round-btn', 'Share live', () => openPage(), kIcon('live', 18));
  b.dataset.act = 'live';
  b.setAttribute('aria-haspopup', 'dialog');
  return b;
}

/** Where the traveller is on the journey on show (src/live-share.ts LiveWhere). */
function whereNow(): LiveWhere | null {
  const conn = journey.conn, steps = journey.steps;
  if (!conn || !steps.length) return null;
  const rides = steps.filter((st): st is JourneyRideStep => st.type === 'ride');
  const end = journeyEnd(), lastRide = rides[rides.length - 1];
  const base = {
    arrMs: end, aimedArrMs: conn.t1 ?? null,
    tailMs: lastRide && lastRide.t1 != null ? Math.max(0, end - lastRide.t1) : 0,
    near: gpsOn() ? userLngLat : null, // (sent only with the switch on, and then rounded: compactProgress())
  };
  const dest = journey.dest?.title || '';
  if (tracking.track?.arrived || tracking.arrivedAt === steps) return { ...base, phase: 'arrived', ride: rides.length };
  const p = journeyProgress();
  if (!p) return { ...base, phase: 'walking', ride: 0, nextStop: rides[0] ? stopName(rides[0].s.from) : dest };
  // (without GPS, the timetable says the trip is over: there)
  if ((p as TimedPlace).ended || steps[p.i]?.type === 'arrive') return { ...base, phase: 'arrived', ride: rides.length };
  const st = steps[p.i];
  const ride = steps.slice(0, p.i).filter((s) => s.type === 'ride').length;
  if (st.type === 'ride' && (p.kmIn > 0.02 || (st.t0 != null && nowMs() >= st.t0))) {
    const kms = stopKms(st);
    let j = 0;
    for (let k = 0; k < kms.length; k++) if (kms[k] <= p.kmIn + 0.03) j = k;
    const at = st.stopIdx[j] ?? 0, call = st.s.stops[at] || st.s.from;
    // (at the ride's last stop, where it is left: no next one on it)
    const next = at + 1 < st.s.stops.length ? st.s.stops[at + 1] : null;
    return { ...base, phase: 'onboard', ride, lastStopIndex: at, lastStop: stopName(call), nextStop: next ? stopName(next) : '' };
  }
  const next = st.type === 'ride' ? st : rides[ride];
  return { ...base, phase: 'walking', ride, nextStop: next ? stopName(next.s.from) : dest };
}

/** The journey on show as a live share sends it: never the traveller's own position as one of its ends (liveEnds()). */
function liveJourney() {
  const shown = shownJourney();
  if (!shown) return null;
  const rides = journey.steps.filter((st): st is JourneyRideStep => st.type === 'ride');
  const stop = (c: StopCall | undefined) => (c ? { title: stopName(c), lngLat: ll(c.quay?.pos) } : null);
  const ends = liveEnds(shown.from, shown.to, { from: !!journey.origin?.you }, stop(rides[0]?.s.from), stop(rides[rides.length - 1]?.s.to));
  return { ...shown, ...ends, description: journeyDescription() };
}

function keep(k: Kept | null) {
  kept = k;
  LIVE_KEY.set(k);
  mine = !!k;
  if (k) TAB_KEY.set(k.id);
  lastSent = null;
  retryAt = 0;
  clearInterval(ticker);
  ticker = k ? window.setInterval(tick, 5000) : undefined;
  if (k) seenAt = Date.now();
  stopRow();
  if (pageOpen()) fillPage();
  redrawBar();
}
/** The action bar again (its button or chip). */
let redrawBar = () => {};

/** Starts sharing the journey on show: the link to the share sheet. A share of another journey still kept (switched
 *  to this one within the 5 s before it is noticed) is ended first: one at a time. */
async function startSharing(near: boolean) {
  const where = whereNow(), shared = liveJourney(), trip = shownTrip();
  if (!where || !shared || !trip) return;
  if (kept && kept.trip !== trip) endQuietly();
  const progress = compactProgress(where, near);
  shareBtn.disabled = true;
  try {
    const res = await KANTE.liveCreate({ journey: shareRecord(shared), progress });
    const page = linkPage(location.href, window.APP_CONFIG && window.APP_CONFIG.appUrl);
    const url = liveShareUrl(page, KANTE.fromLink ? '' : res.app, KANTE.base, res.id);
    const now = Date.now();
    if (kept) endQuietly(); // (another started meanwhile, in another tab)
    keep({ id: res.id, token: res.token, url, trip, near, started: now, endsAt: res.endsAt ? res.endsAt * 1000 : liveEnd(now, where.arrMs, null, now) });
    lastSent = sentOf(progress, now);
    showToast('Sharing your trip live');
    await sendLink();
  } catch (e) {
    const code = (e as { code?: number }).code;
    showToast(code === CODE.ResourceExhausted ? 'Too many live trips shared. Try again later.' : 'Couldn’t start sharing your trip live');
  } finally {
    shareBtn.disabled = false;
  }
}
/** Ends the share kept without a word (another is started in its place). */
function endQuietly() {
  const k = kept;
  if (!k) return;
  keep(null);
  KANTE.liveEnd(k.id, k.token).catch(() => { /* it ends by itself all the same */ });
}
/** `text` in the app's language, for what leaves the page (the share sheet's title): at once when the app's own words
 *  have it, else the English after 300 ms (the tap's leave to open the share sheet does not last). */
function sayNow(text: string): Promise<string> {
  const say = window.APP_LANG?.say;
  if (!say) return Promise.resolve(text);
  return new Promise((done) => { say(text, done); setTimeout(() => done(text), 300); });
}
/** The link to the phone's share sheet, else to the clipboard (journey-actions.ts copyText(): also without HTTPS). */
async function sendLink() {
  const k = kept;
  if (!k) return;
  const title = await sayNow('Follow my trip live');
  const text = `${journey.from} → ${journey.dest?.title || ''}`;
  try {
    if (navigator.share) await navigator.share({ title, text, url: k.url });
    else { await copyText(`${title}: ${text}\n${k.url}`); showToast('Link copied'); }
  } catch (e) {
    const name = (e as Error).name;
    if (name === 'AbortError' || name === 'InvalidStateError') return;
    showToast(name === 'NotAllowedError' ? 'Link ready: tap Send the link again' : 'Couldn’t share the link');
  }
}
/** Stops sharing: `told` the engine (Stop sharing), else it has ended by itself. */
function stopSharing(told: boolean, why = 'Live sharing stopped') {
  const k = kept;
  if (!k) return;
  keep(null);
  if (told) KANTE.liveEnd(k.id, k.token).catch(() => { /* it ends by itself all the same */ });
  showToast(why);
  announce(why);
}
/** The journey is closed (journey-nav.ts planClosed(), from endJourney()): the share of it ends at once, in the tab
 *  that shares it; its page goes with it. */
export function liveJourneyClosed() {
  if (pageOpen()) showPage(false); // (the layer's own close has done it, as a rule: never left over an inert page)
  if (kept && mine) stopSharing(true, 'Live sharing stopped: this journey is closed');
}

/** Every 5 s while a share is on: is it still on, and is there something to send. */
function tick() {
  const k = kept;
  if (!k) return;
  const now = Date.now();
  const fate = shareFate(k, shownTrip(), mine, seenAt, now);
  if (fate === 'over') { stopSharing(false, 'Live sharing ended'); return; }
  if (fate === 'closed') { stopSharing(true, 'Live sharing stopped: this journey is closed'); return; }
  if (fate !== 'on') return;
  seenAt = now;
  if (!mine) { mine = true; TAB_KEY.set(k.id); } // (its journey on show here: this tab shares it now)
  if (sending || now < retryAt || document.visibilityState === 'hidden') return;
  const where = whereNow();
  if (!where) return;
  if (where.phase === 'arrived' && !k.arrived) { kept = { ...k, arrived: now }; LIVE_KEY.set(kept); }
  const p: LiveProgressInit = compactProgress(where, k.near);
  if (!shouldSend(lastSent, p, now)) return;
  sending = true;
  KANTE.liveUpdate({ id: k.id, token: k.token, progress: p }).then((res) => {
    if (kept?.id !== k.id) return; // (stopped meanwhile, or another started: not this one's to change)
    lastSent = sentOf(p, now);
    if (res.endsAt) { kept = { ...kept, endsAt: res.endsAt * 1000 }; LIVE_KEY.set(kept); }
  }, (e) => {
    if (kept?.id !== k.id) return;
    const code = (e as { code?: number }).code;
    // gone (the engine restarted), not ours, ended there: it is over; too soon: next time
    if (code === CODE.NotFound || code === CODE.PermissionDenied || code === CODE.FailedPrecondition) stopSharing(false, 'Live sharing has stopped');
    else retryAt = now + 15_000;
  }).finally(() => { sending = false; });
}

// ---- the page: what is shared, the switch, Share link / Stop sharing ----
const page = h('section', 'sx-page ls-page');
page.setAttribute('role', 'dialog');
page.setAttribute('aria-modal', 'true');
page.setAttribute('aria-labelledby', 'lsTitle');
page.inert = true;
const title = h('h2', 'sx-h', 'Share your trip live');
title.id = 'lsTitle';
title.tabIndex = -1;
const closeBtn = kBtn('sx-close', 'Close', () => pageLayer.close(), svgClose());
const state = h('p', 'ls-state');
state.setAttribute('role', 'status');
const nearSwitch = h('input', 'switch');
nearSwitch.type = 'checkbox';
nearSwitch.setAttribute('role', 'switch');
nearSwitch.setAttribute('aria-labelledby', 'lsNearT');
nearSwitch.setAttribute('aria-describedby', 'lsNearD');
const nearRow = h('label', 'set-row ls-near',
  h('span', 'set-text', h('b', null, 'Share my rough position'), h('small', null, 'Within about 500 m, never exact. Off unless you switch it on.')),
  nearSwitch);
(nearRow.querySelector('b') as HTMLElement).id = 'lsNearT';
(nearRow.querySelector('small') as HTMLElement).id = 'lsNearD';
const shareBtn = kBtn('ls-btn primary', null, () => {
  if (sharingLive()) void sendLink();
  else void startSharing(nearSwitch.checked);
}, 'Share link');
const stopBtn = kBtn('ls-btn stop', null, () => { stopSharing(true); pageLayer.close(); }, 'Stop sharing');
const nearItem = h('li', null);
page.append(
  h('div', 'sx-top', title, closeBtn),
  state,
  h('p', 'ls-p', 'Anyone with the link can follow this journey, without an account or the app:'),
  h('ul', 'ls-list',
    h('li', null, 'The journey: its stops, lines and times'),
    h('li', null, 'Where you are on it: walking, on which ride, the last stop passed'),
    h('li', null, 'When you arrive, with any delay'),
    nearItem),
  h('p', 'ls-p', 'Not shared: your name, your exact location, or anything else on this phone.'),
  h('p', 'ls-p', 'Sharing ends when you tap Stop sharing or close this journey, 30 minutes after you arrive, and after 12 hours at the latest. Updates go out every 30 to 60 seconds while the app is open. The server keeps nothing once it has ended.'),
  h('div', 'set-group', nearRow),
  h('div', 'ls-acts', shareBtn, stopBtn),
);
function svgClose() {
  const t = document.createElement('template');
  t.innerHTML = '<svg width="20" height="20" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.4" stroke-linecap="round" aria-hidden="true"><path d="M6 6l12 12M18 6L6 18"/></svg>';
  return t.content.firstChild as SVGSVGElement;
}
const pageOpen = () => page.classList.contains('open');
/** The page for the journey on show: its share's state when it is shared, else what Share link would start (a
 *  share kept of another journey is not this one's). */
function fillPage() {
  const on = sharingLive(), k = on ? kept! : null;
  title.textContent = k ? 'Sharing your trip live' : 'Share your trip live';
  state.textContent = k ? `Ends by itself at ${fmtTime(k.endsAt)} at the latest` : '';
  state.hidden = !k;
  if (k) nearSwitch.checked = k.near;
  nearItem.textContent = nearSwitch.checked ? 'Your rough position, within about 500 m' : 'Not your position: switched off below';
  shareBtn.textContent = k ? 'Send the link again' : 'Share link';
  stopBtn.hidden = !k;
}
// While it is up, the rest of the page is inert (as under the Disruptions page: disruptions-ui.ts)
let madeInert: HTMLElement[] = [];
function showPage(on: boolean) {
  madeInert.forEach((el) => { el.inert = false; });
  madeInert = on
    ? ([...document.body.children] as HTMLElement[]).filter((el) => el !== page && el.id !== 'srSay' && el.id !== 'toast' && el.tagName !== 'SCRIPT' && !el.inert)
    : [];
  madeInert.forEach((el) => { el.inert = true; });
  page.classList.toggle('open', on);
  page.inert = !on;
  page.setAttribute('aria-hidden', String(!on));
  if (!on) document.querySelector<HTMLElement>('#jFoot [data-act="live"]')?.focus({ preventScroll: true });
}
// (a layer of its own over the whole page, not of the plan's sheet: whatever closes the layers under it, the address
// bar, a shortcut or Back past the trip, closes it too, and the page under it is never left inert)
const pageLayer = LAYERS.kind('liveshare', { close: () => showPage(false) });
function openPage() {
  if (!sharingLive()) nearSwitch.checked = false; // (off every time it opens fresh)
  fillPage();
  showPage(true);
  pageLayer.open();
  focusOn(title, document.getElementById('jFoot'));
}

// ---------------------------------------------------------------- the one following

/** The share being followed from a '#live=' link, as the engine last gave it, and when (ms). */
let watching: { id: string; share: LiveShare | null; at: number; gone: boolean } | null = null;
let pollTimer: number | undefined;
let polling = false;
const dotEl = h('div', 'live-share-dot');
dotEl.setAttribute('aria-hidden', 'true'); // (the card says where)
const dot = new maplibregl.Marker({ element: dotEl });
/** The sheet is drawn again (sheet-content.ts queueSheet, handed over: it imports this module). */
let redraw = () => {};

/** A '#live=' link's share has come (journey-nav.ts): it is followed until the trip is closed. null: not asked yet
 *  (the trip planned again by a reload): asked at once. */
export function watchLive(id: string, share: LiveShare | null) {
  clearTimeout(pollTimer);
  watching = { id, share, at: Date.now(), gone: false };
  if (!share) { void poll(); return; }
  schedule();
  liveShown();
  redraw(); // (its card, over the journey drawn before it came)
}
/** The trip is closed (journey-nav.ts planClosed()). */
export function unwatchLive() {
  watching = null;
  clearTimeout(pollTimer);
  dot.remove();
}
/** Whether a followed share is over: ended, or gone from the engine. */
const over = (w: NonNullable<typeof watching>) => w.gone || !!w.share?.ended;
/** Whether the trip on show is the one followed. Its journey is found again by its rides (also after a reload, when it
 *  is not shown as a shared one any more); another connection of the trip ("See available routes") shows neither
 *  card nor dot; another destination is another trip, and the share is no longer followed. */
function followed(): boolean {
  const w = watching;
  if (!w) return false;
  const j = w.share?.journey, to = j?.to, dest = journey.dest;
  if (dest && to && (dest.title !== to.title || Math.abs(dest.lngLat[0] - ll(to.pos)[0]) + Math.abs(dest.lngLat[1] - ll(to.pos)[1]) > 0.001)) {
    unwatchLive();
    return false;
  }
  const conn = journey.conn;
  if (!conn) return !journey.list; // (the trip being planned: its journey still to come)
  return !!j && !journey.list && (makesRides(ridesOf(conn), j.rides) || (!!j.core && makesRides(ridesOf(conn), j.core)));
}
function schedule() {
  clearTimeout(pollTimer);
  if (!watching || over(watching) || document.visibilityState === 'hidden') return;
  pollTimer = window.setTimeout(poll, POLL_MS);
}
async function poll() {
  const w = watching;
  if (!w || polling) return;
  clearTimeout(pollTimer);
  polling = true;
  try {
    const share = await KANTE.liveGet(w.id);
    if (watching !== w) return;
    const ended = share.ended && !w.share?.ended;
    w.share = share;
    w.at = Date.now();
    if (ended) announce('Trip ended');
  } catch (e) {
    if (watching !== w) return;
    if ((e as { code?: number }).code === CODE.NotFound) { w.gone = true; announce('Trip ended'); }
  } finally {
    polling = false;
  }
  if (watching !== w) return;
  liveShown();
  redraw();
  schedule();
}

/** The ride step of the journey on show that the traveller is on (by its place among the rides). */
const rideStep = (k: number) => journey.steps.filter((st): st is JourneyRideStep => st.type === 'ride')[k] || null;

/** The dot on the map for the journey now on show (sheet-content.ts buildBody(): whenever the trip's sheet is drawn,
 *  so it comes with the journey's steps): the last stop passed, or the rough position; none for another journey. */
export function liveShown() {
  const w = watching;
  const p = w?.share?.progress;
  if (!w || !p || over(w) || !followed()) { dot.remove(); return; }
  let at: LngLat | null = null;
  if (p.near) at = ll(p.near);
  else if (p.phase === LivePhase.ON_BOARD && p.lastStopIndex != null) {
    const st = rideStep(p.ride);
    const call = st?.s.stops[p.lastStopIndex];
    if (call && stopName(call) === p.lastStop) at = ll(call.quay?.pos);
    else { const c = st?.s.stops.find((s) => stopName(s) === p.lastStop); if (c) at = ll(c.quay?.pos); }
  }
  dotEl.classList.toggle('rough', !!p.near);
  if (at && at.every(Number.isFinite)) dot.setLngLat(at).addTo(map);
  else dot.remove();
}

/** The card at the top of the followed journey's sheet (sheet-content.ts buildBody()); null when none is followed. */
export function liveCard(): HTMLElement | null {
  const w = watching;
  if (!w || !journey.dest || !followed()) return null;
  const s = w.share, p = s?.progress;
  const ended = over(w);
  const nowS = nowMs() / 1000;
  const head = h('div', 'live-card-top', ended ? null : h('span', 'live-dot', ''), h('strong', null, ended ? 'Trip ended' : 'Live trip'));
  const lines: (HTMLElement | null)[] = [];
  if (ended) lines.push(h('p', null, w.gone ? 'This trip is not shared live any more.' : 'The traveller stopped sharing, or the trip is over.'));
  else if (p) {
    if (p.phase === LivePhase.ARRIVED) lines.push(h('p', 'live-where', h('b', null, 'Arrived')));
    else if (p.phase === LivePhase.ON_BOARD) {
      const st = rideStep(p.ride);
      lines.push(h('p', 'live-where', h('b', null, 'On board'), st ? ' ' : null, st ? kBadge(st.s.line) : null));
      if (p.lastStop) lines.push(h('p', 'live-stop', h('span', 'live-k', 'Last stop passed:'), ' ', named(p.lastStop)));
      if (p.nextStop) lines.push(h('p', 'live-stop', h('span', 'live-k', 'Next stop:'), ' ', named(p.nextStop)));
    } else {
      lines.push(h('p', 'live-where', h('b', null, 'On foot')));
      if (p.nextStop) lines.push(h('p', 'live-stop', h('span', 'live-k', 'Heading to:'), ' ', named(p.nextStop)));
    }
    const eta = p.phase === LivePhase.ARRIVED ? null : etaOf(s!, nowS);
    if (eta) {
      const late = eta.aimed && eta.arr - eta.aimed >= 60;
      lines.push(h('p', 'live-eta' + (late ? ' late' : ''), etaText(eta.arr, eta.aimed, fmtTime),
        eta.by === 'engine' ? [' · ', h('small', null, 'from the live times')] : null));
    }
    lines.push(h('p', 'live-ago', agoText(s!.updatedAt, nowS)));
  }
  return h('div', 'live-card' + (ended ? ' over' : ''), head, ...lines);
}
const named = (text: string) => { const b = h('b', null, text); b.setAttribute('translate', 'no'); return b; };

// ---------------------------------------------------------------- Settings › Privacy

function stopRow() {
  const b = document.getElementById('liveShareStop');
  if (b) b.hidden = !kept;
}

/** What this part of the page does when it starts (main.ts). `queue` draws the journey's sheet again (`whole`: also
 *  without a journey found, only the shared one's summary); `bar` its action bar. */
export function start(queue: () => void, whole: () => void, bar: () => void) {
  redraw = () => (journey.conn ? queue() : whole());
  redrawBar = bar;
  document.body.append(page);
  showPage(false);
  page.addEventListener('keydown', (e) => { if (e.key === 'Escape') { e.stopPropagation(); pageLayer.close(); } });
  nearSwitch.addEventListener('change', () => {
    if (sharingLive() && kept!.near !== nearSwitch.checked) { kept = { ...kept!, near: nearSwitch.checked }; LIVE_KEY.set(kept); lastSent = null; }
    fillPage();
  });
  document.getElementById('liveShareStop')?.addEventListener('click', () => stopSharing(true));
  stopRow();
  if (kept) ticker = window.setInterval(tick, 5000); // (a reload: the journey comes back, and sharing goes on)
  document.addEventListener('visibilitychange', () => {
    if (document.visibilityState !== 'visible') { clearTimeout(pollTimer); return; }
    if (watching && !over(watching)) void poll(); // (in sight again: at once)
    if (kept) tick();
  });
  // Another tab stopped it, started one, or changed it: this tab mirrors it (its page, its bar), and shares it only
  // once it shows its journey (tick()); ending it is left to the tab that shares it
  LIVE_KEY.onChange((elsewhere) => {
    if (!elsewhere) return;
    const k = LIVE_KEY.get();
    if (!k || k.id !== kept?.id) { mine = false; lastSent = null; retryAt = 0; }
    kept = k;
    clearInterval(ticker);
    ticker = kept ? window.setInterval(tick, 5000) : undefined;
    stopRow();
    if (pageOpen()) fillPage();
    redrawBar();
  });
  // the engine's meta came after the journey was followed: its "Share live" button
  KANTE.onMeta(() => redrawBar());
  // the "updated 1 min ago" of the card moves on between two answers
  window.setInterval(() => { if (watching && !over(watching) && document.visibilityState === 'visible') redraw(); }, 30_000);
}
