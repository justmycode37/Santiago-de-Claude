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
import { jsonKey } from '../store.ts';
import { showToast } from '../toast.ts';
import { announce, focusOn } from '../announce.ts';
import { LAYERS } from '../layers.ts';
import { nowMs } from '../now.ts';
import { LivePhase, ll, type LiveShare } from '../kante-api.ts';
import { linkPage, shareRecord } from '../shared-journey.ts';
import {
  MAX_LIFE_MS, POLL_MS, agoText, compactProgress, etaOf, etaText, liveEnd, liveShareUrl, sentOf, shouldSend,
  type LiveProgressInit, type LiveSent, type LiveWhere,
} from '../live-share.ts';
import { ridesOf } from '../engine-journey.ts';
import { fmtTime, journeyEnd, stopName, type JourneyRideStep } from './journey-steps.ts';
import { journeyProgress, stopKms, type TimedPlace } from './tracking.ts';
import { gpsOn, userLngLat } from './location.ts';
import { h, kBadge, kBtn, kIcon } from './sheet.ts';
import { journeyDescription, shownJourney } from './journey-actions.ts';
import { journey, tracking } from './state.ts';

// ---------------------------------------------------------------- the traveller's share

/** A live share started on this device: the engine's id and token, the link, which journey (its rides), whether the
 *  rough position goes along, when it started and ends (ms), and when the traveller arrived (ms). */
interface Kept { id: string; token: string; url: string; rides: string; near: boolean; started: number; endsAt: number; arrived?: number }
const LIVE_KEY = jsonKey<Kept | null>('live-share', {
  clean: (v) => {
    const k = v as Kept | null;
    if (!k || typeof k !== 'object') return undefined;
    const text = (s: unknown) => typeof s === 'string' && s.length < 3000;
    return /^[0-9A-Za-z]{12}$/.test(String(k.id)) && /^[0-9A-Za-z]{32}$/.test(String(k.token)) && text(k.url) && text(k.rides)
      && Number.isFinite(k.started) && Number.isFinite(k.endsAt) ? { ...k, near: k.near === true } : undefined;
  },
  default: () => null,
});
let kept: Kept | null = LIVE_KEY.get();
let lastSent: LiveSent | null = null;
let sending = false;
let retryAt = 0;
let ticker: number | undefined;
/** When the journey shared was last on show (ms): a reload brings it back after a few seconds. */
let seenAt = Date.now();

/** Whether the journey on show is being shared live from this device. */
export const sharingLive = () => !!kept && !!journey.conn && ridesOf(journey.conn) === kept.rides;

/** The journey's action bar: "Share live" while following, or the "Sharing live" chip while it is shared. */
export function liveShareButton(following: boolean): HTMLElement | null {
  if (sharingLive()) {
    const b = kBtn('pill-btn live-chip', null, () => openPage(), h('span', 'live-dot', ''), 'Sharing live');
    b.dataset.act = 'live';
    b.setAttribute('aria-haspopup', 'dialog');
    return b;
  }
  if (!following || !KANTE.has('live-share') || !journey.conn) return null; // (an engine that has it: its meta)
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
    near: gpsOn() ? userLngLat : null,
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
    const at = st.stopIdx[j] ?? 0, call = st.s.stops[at] || st.s.from, next = st.s.stops[at + 1] || st.s.to;
    return { ...base, phase: 'onboard', ride, lastStopIndex: at, lastStop: stopName(call), nextStop: stopName(next) };
  }
  const next = st.type === 'ride' ? st : rides[ride];
  return { ...base, phase: 'walking', ride, nextStop: next ? stopName(next.s.from) : dest };
}

function keep(k: Kept | null) {
  kept = k;
  LIVE_KEY.set(k);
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

/** Starts sharing the journey on show: the link to the share sheet. */
async function startSharing(near: boolean) {
  const where = whereNow(), shown = shownJourney();
  if (!where || !shown) return;
  const shared = { ...shown, description: journeyDescription() };
  const progress = compactProgress(where, near);
  shareBtn.disabled = true;
  try {
    const res = await KANTE.liveCreate({ journey: shareRecord(shared), progress });
    const page = linkPage(location.href, window.APP_CONFIG && window.APP_CONFIG.appUrl);
    const url = liveShareUrl(page, KANTE.fromLink ? '' : res.app, KANTE.base, res.id);
    const now = Date.now();
    keep({ id: res.id, token: res.token, url, rides: shared.rides, near, started: now, endsAt: res.endsAt ? res.endsAt * 1000 : liveEnd(now, where.arrMs, null, now) });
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
/** The link to the phone's share sheet, else to the clipboard. */
async function sendLink() {
  if (!kept) return;
  const title = 'Follow my trip live';
  const text = `${journey.from} → ${journey.dest?.title || ''}`;
  try {
    if (navigator.share) await navigator.share({ title, text, url: kept.url });
    else { await navigator.clipboard.writeText(`${title}: ${text}\n${kept.url}`); showToast('Link copied'); }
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

/** Every 5 s while a share is on: is it still on, and is there something to send. */
function tick() {
  const k = kept;
  if (!k) return;
  const now = Date.now();
  if (now >= k.endsAt || now >= k.started + MAX_LIFE_MS) { stopSharing(false, 'Live sharing ended'); return; }
  const shown = journey.conn ? ridesOf(journey.conn) : null;
  if (shown === k.rides) seenAt = now;
  // another journey on show, or none for a while (closed; a reload has brought it back by then): the trip has ended
  else if (shown || now - seenAt > 120_000) { stopSharing(true, 'Live sharing stopped: this journey is closed'); return; }
  if (shown !== k.rides || sending || now < retryAt || document.visibilityState === 'hidden') return;
  const where = whereNow();
  if (!where) return;
  if (where.phase === 'arrived' && !k.arrived) { kept = { ...k, arrived: now }; LIVE_KEY.set(kept); }
  const p: LiveProgressInit = compactProgress(where, k.near);
  if (!shouldSend(lastSent, p, now)) return;
  sending = true;
  KANTE.liveUpdate({ id: k.id, token: k.token, progress: p }).then((res) => {
    lastSent = sentOf(p, now);
    if (kept && kept.id === k.id && res.endsAt) { kept = { ...kept, endsAt: res.endsAt * 1000 }; LIVE_KEY.set(kept); }
  }, (e) => {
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
  if (kept) void sendLink();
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
function fillPage() {
  const on = !!kept;
  title.textContent = on ? 'Sharing your trip live' : 'Share your trip live';
  state.textContent = on ? `Ends by itself at ${fmtTime(kept!.endsAt)} at the latest` : '';
  state.hidden = !on;
  nearSwitch.checked = on ? kept!.near : nearSwitch.checked;
  nearItem.textContent = nearSwitch.checked ? 'Your rough position, within about 500 m' : 'Not your position: switched off below';
  shareBtn.textContent = on ? 'Send the link again' : 'Share link';
  stopBtn.hidden = !on;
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
const pageLayer = LAYERS.kind('liveshare', { close: () => showPage(false), within: ['plan'] });
function openPage() {
  fillPage();
  showPage(true);
  pageLayer.open();
  focusOn(title, document.getElementById('jFoot'));
}

// ---------------------------------------------------------------- the one following

/** The share being followed from a '#live=' link, as the engine last gave it, and when (ms). */
let watching: { id: string; share: LiveShare | null; at: number; gone: boolean } | null = null;
let pollTimer: number | undefined;
const dotEl = h('div', 'live-share-dot');
dotEl.setAttribute('aria-hidden', 'true'); // (the card says where)
const dot = new maplibregl.Marker({ element: dotEl });
/** The sheet is drawn again (sheet-content.ts queueSheet, handed over: it imports this module). */
let redraw = () => {};

/** A '#live=' link's share has come (journey-nav.ts): it is followed until the trip is closed. null: not asked yet
 *  (the trip planned again by a reload): asked at once. */
export function watchLive(id: string, share: LiveShare | null) {
  watching = { id, share, at: Date.now(), gone: false };
  if (!share) { void poll(); return; }
  schedule();
  placeDot();
}
/** The trip is closed (journey-nav.ts planClosed()). */
export function unwatchLive() {
  watching = null;
  clearTimeout(pollTimer);
  dot.remove();
}
function schedule() {
  clearTimeout(pollTimer);
  if (!watching || watching.gone || watching.share?.ended || document.visibilityState === 'hidden') return;
  pollTimer = window.setTimeout(poll, POLL_MS);
}
async function poll() {
  const w = watching;
  if (!w) return;
  // (another trip planned meanwhile, not the shared one: no longer followed)
  if (journey.dest && !journey.shared) { unwatchLive(); return; }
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
  }
  placeDot();
  redraw();
  schedule();
}

/** The ride step of the journey on show that the traveller is on (by its place among the rides). */
const rideStep = (k: number) => journey.steps.filter((st): st is JourneyRideStep => st.type === 'ride')[k] || null;

function placeDot() {
  const p = watching?.share?.progress;
  if (!p || watching?.share?.ended || watching?.gone) { dot.remove(); return; }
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
  if (!w || !journey.shared) return null;
  const s = w.share, p = s?.progress;
  const over = w.gone || !!s?.ended;
  const nowS = nowMs() / 1000;
  const head = h('div', 'live-card-top', over ? null : h('span', 'live-dot', ''), h('strong', null, over ? 'Trip ended' : 'Live trip'));
  const lines: (HTMLElement | null)[] = [];
  if (over) lines.push(h('p', null, w.gone ? 'This trip is not shared live any more.' : 'The traveller stopped sharing, or the trip is over.'));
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
  return h('div', 'live-card' + (over ? ' over' : ''), head, ...lines);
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
    if (kept && kept.near !== nearSwitch.checked) { kept = { ...kept, near: nearSwitch.checked }; LIVE_KEY.set(kept); lastSent = null; }
    fillPage();
  });
  document.getElementById('liveShareStop')?.addEventListener('click', () => stopSharing(true));
  stopRow();
  if (kept) ticker = window.setInterval(tick, 5000); // (a reload: the journey comes back, and sharing goes on)
  document.addEventListener('visibilitychange', () => {
    if (document.visibilityState !== 'visible') { clearTimeout(pollTimer); return; }
    if (watching) void poll(); // (in sight again: at once)
    if (kept) tick();
  });
  // (another tab stopped it, or started one)
  LIVE_KEY.onChange((elsewhere) => {
    if (!elsewhere) return;
    kept = LIVE_KEY.get();
    clearInterval(ticker);
    ticker = kept ? window.setInterval(tick, 5000) : undefined;
    stopRow();
    redrawBar();
  });
  // the "updated 1 min ago" of the card moves on between two answers
  window.setInterval(() => { if (watching && document.visibilityState === 'visible') redraw(); }, 30_000);
}
