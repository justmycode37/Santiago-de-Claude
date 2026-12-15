import { KANTE } from '../engine.ts';
import { loadTrain, type TrainCoach, type TrainCrowd, type TrainShown } from '../train-formation.ts';
import type { JourneyRideStep } from './journey-steps.ts';
import { h } from './sheet.ts';
import { crowdOfCall, trainAtRide } from './station-walk.ts';
import { Mode } from '../kante-api.ts';
import { appLocale } from '../locale.ts';
import { feedHas } from '../regions.ts';

function coachCell(c: TrainCoach) {
  const kind = { coach: 'Coach', loco: 'Loco', restaurant: 'Dining', sleeper: 'Sleeper', luggage: 'Luggage', other: 'Unit' }[c.kind];
  const cls = c.cls === 12 ? '1/2' : c.cls ? String(c.cls) : '';
  const label = c.kind === 'coach' && cls ? cls : [kind, cls].filter(Boolean).join(' ');
  const sector = h('small', null, c.sectors.join('·') || '—');
  const big = h('b', c.cls === 1 || c.cls === 12 ? 'first' : null, label);
  sector.translate = false; // (platform sectors B·C stay as signed, never translated as "B.C.")
  if (c.kind === 'coach' && cls) big.translate = false;
  sector.setAttribute('aria-hidden', 'true'); // (a screen reader hears the whole coach in words, below)
  big.setAttribute('aria-hidden', 'true');
  const cell = h('div', 'coach-cell', sector, big,
    c.business ? h('small', null, 'Business') : null,
    c.closed || c.declassed ? h('small', null, c.closed ? 'Closed' : 'Open to all') : null);
  // (its name for a screen reader too: a coach of the list)
  cell.title = [c.number ? `Coach ${c.number}` : kind, cls && `Class ${cls}`,
    c.sectors.length ? 'Sector ' + c.sectors.join(', ') : 'Sector unknown'].filter(Boolean).join(', ');
  cell.setAttribute('role', 'listitem');
  return cell;
}

function crowdLevel(cls: string | null, level: TrainCrowd | null) {
  if (!level) return null;
  const bars = h('span', 'crowd-bars', [1, 2, 3].map(n => h('i', n <= level ? 'filled' : null)));
  bars.setAttribute('aria-hidden', 'true');
  const word = ['', 'low', 'moderate', 'high'][level];
  return h('span', 'crowd-level', bars, cls ? cls + ' ' + word : word);
}

// When an answer failed (no answer, the engine out of requests) or the formation is about to be published: asked
// again after these waits (ms), while the strip is on screen; then a tap asks again.
const RETRY_MS = [2000, 6000, 15000, 40000];
// (a time still to come: one gone by, while the service still says "not yet", is not shown)
const hhmm = (iso: string | null | undefined) => {
  const d = iso ? new Date(iso) : null;
  return d && !isNaN(+d) && +d > Date.now() ? d.toLocaleTimeString(appLocale(), { timeZone: 'Europe/Zurich', hour: '2-digit', minute: '2-digit' }) : '';
};

function showTrain(el: HTMLElement, data: TrainShown, retrying: boolean, again: () => void) {
  const coaches = data.coaches || data.unplacedCoaches;
  const heading = data.coaches ? 'Platform sector · Coach class' : 'Coach order · Sectors unknown';
  const order = coaches ? h('div', 'coach-order', coaches.map(coachCell)) : null;
  if (order) {
    order.tabIndex = 0; // (scrolled with the keyboard)
    order.setAttribute('role', 'list');
    order.setAttribute('aria-label', heading);
  }
  const crowd = data.crowd;
  const failed = data.missing === 'failed';
  const button = () => {
    const b = h('button', 'coach-retry', 'Try again');
    b.type = 'button';
    b.onclick = (e) => { e.stopPropagation(); again(); };
    return b;
  };
  // the railway publishes neither (a railway the formation service does not have: RBS, MGB, …): one line
  if (!coaches && !crowd && !data.retry && (data.missing === 'operator' || data.missing === 'none' || data.missing === 'nokey')) {
    el.replaceChildren(h('div', 'coach-caption', 'No coach order or crowding forecast is published for this train'));
    return;
  }
  const status = coaches ? heading
    : data.missing === 'pending' ? `Coach order is published about 3 hours before the train starts${hhmm(data.availableFrom) ? ` (from ${hhmm(data.availableFrom)})` : ''}`
      : failed ? (retrying ? 'Loading coach order…' : 'Coach order couldn’t be loaded')
        : 'No coach order is published for this train';
  el.replaceChildren(h('div', 'coach-caption', status, (failed || data.missing === 'pending') && !retrying ? button() : null));
  if (order) el.append(order);
  el.append(crowd ? h('div', 'coach-caption crowd-forecast', 'Expected crowding', crowdLevel('1st', crowd.first), crowdLevel('2nd', crowd.second))
    : data.crowdFailed ? h('div', 'coach-caption', retrying ? 'Loading crowding…' : 'Crowding couldn’t be loaded', retrying || failed || data.missing === 'pending' ? null : button())
      : h('div', 'coach-caption', 'No crowding forecast for this train'));
}

// A bus (or another ride without a coach order) with the engine's forecast from where you board (MVV's regional buses,
// from what was counted on them; docs/train-formation.md): the crowding line alone, of one class; without one, nothing.
function crowdStrip(st: JourneyRideStep) {
  const leg = st.s.legs[0], board = st.s.stops[0];
  if (!board || !feedHas(leg.feed, 'occupancy') || !KANTE.has('occupancy')) return null;
  const crowd = crowdOfCall(board);
  if (!crowd?.second) return null;
  return h('div', 'boarding-strip', h('div', 'coach-caption crowd-forecast', 'Expected crowding', crowdLevel(null, crowd.second)));
}

// The timeline is rebuilt as live times change. Reuse its strip (including its scroll position)
// unless the departure or boarding platform changed. Late answers only update their original node.
interface Strip { key: string; el: HTMLElement; expires: number; resume: (() => void) | null }
const strips = new WeakMap<JourneyRideStep, Strip>();
export function boardingStrip(st: JourneyRideStep) {
  const leg = st.s.legs[0];
  if (!leg || !leg.line) return null;
  if (leg.line.mode !== Mode.RAIL) return crowdStrip(st);
  const stop = st.s.from;
  // where neither is published (the trains of Germany's and Austria's feeds: no coach order, and a forecast only of
  // MVV's buses), no strip at all rather than a line saying so
  const board = st.s.stops[0];
  if (!feedHas(leg.feed, 'formation') && !(board && feedHas(leg.feed, 'occupancy') && crowdOfCall(board))) return null;
  const key = [leg.tripId, leg.serviceDate, stop.aimedDep ?? stop.dep, stop.quay?.label, stop.quay?.sectors].join('|');
  const cached = strips.get(st);
  if (cached?.key === key && cached.expires > Date.now()) {
    // a retry that waited while the strip was off screen goes on now
    const resume = cached.resume;
    cached.resume = null;
    if (resume) setTimeout(resume, 0);
    return cached.el;
  }
  const train = trainAtRide(st, 'board');
  if (!train) return null;
  const el = h('div', 'boarding-strip');
  const strip: Strip = { key, el, expires: Date.now() + 180000, resume: null };
  strips.set(st, strip);
  el.append(h('div', 'coach-caption', 'Loading coach order…'));
  // asked again while something failed, as long as this strip is the one shown (a rebuilt timeline makes another)
  const current = () => strips.get(st) === strip;
  // one chain of asking at a time: "Try again" (or an answer) ends the one waiting, a later answer of an older ask is dropped
  let timer: ReturnType<typeof setTimeout> | null = null, asked = 0;
  // fresh: "Try again" tapped (asked again, not answered from what was kept)
  const ask = (n: number, fresh = false) => {
    if (timer) { clearTimeout(timer); timer = null; }
    strip.resume = null;
    const mine = ++asked;
    void loadTrain(train, KANTE, fresh).then((data) => {
    if (!current() || mine !== asked) return;
    const retrying = !!data.retry && n < RETRY_MS.length;
    showTrain(el, data, retrying, () => { el.replaceChildren(h('div', 'coach-caption', 'Loading coach order…')); ask(0, true); });
    const later = (ms: number, next: number) => timer = setTimeout(() => {
      timer = null;
      if (!current() || mine !== asked) return;
      if (el.isConnected) ask(next);
      else strip.resume = () => ask(next);
    }, ms);
    if (retrying) later(RETRY_MS[n], n + 1);
    else if (data.missing === 'pending' && data.availableFrom) {
      // not published yet: asked again just after it is to be (within the next hours)
      const wait = Date.parse(data.availableFrom) + 20000 - Date.now();
      if (wait > 0 && wait < 3 * 3600e3) later(wait, 0);
    }
    });
  };
  ask(0);
  return el;
}
