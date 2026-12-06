import { KANTE } from '../engine.ts';
import { makeOf } from '../live-layout.ts';
import { loadTrain, type TrainCoach, type TrainCrowd, type TrainShown } from '../train-formation.ts';
import type { JourneyRideStep } from './journey-steps.ts';
import { h } from './sheet.ts';
import { trainAtRide } from './station-walk.ts';
import { Mode } from '../kante-api.ts';

function coachCell(c: TrainCoach) {
  const kind = { coach: 'Coach', loco: 'Loco', restaurant: 'Dining', sleeper: 'Sleeper', luggage: 'Luggage', other: 'Unit' }[c.kind];
  const cls = c.cls === 12 ? '1/2' : c.cls ? String(c.cls) : '';
  const label = c.kind === 'coach' && cls ? cls : [kind, cls].filter(Boolean).join(' ');
  const cell = h('div', 'coach-cell', h('small', null, c.sectors.join('·') || '—'),
    h('b', c.cls === 1 || c.cls === 12 ? 'first' : null, label),
    c.business ? h('small', null, 'Business') : null,
    c.closed || c.declassed ? h('small', null, c.closed ? 'Closed' : 'Open to all') : null);
  cell.title = [c.number ? `Coach ${c.number}` : kind, cls && `Class ${cls}`,
    c.sectors.length ? 'Sector ' + c.sectors.join(', ') : 'Sector unknown'].filter(Boolean).join(' · ');
  return cell;
}

function crowdLevel(cls: string, level: TrainCrowd | null) {
  if (!level) return null;
  const bars = h('span', 'crowd-bars', [1, 2, 3].map(n => h('i', n <= level ? 'filled' : null)));
  bars.setAttribute('aria-hidden', 'true');
  return h('span', 'crowd-level', bars, cls + ' ' + ['', 'low', 'moderate', 'high'][level]);
}

function showTrain(el: HTMLElement, data: TrainShown) {
  const coaches = data.coaches || data.unplacedCoaches;
  const heading = data.coaches ? 'Platform sector · Coach class' : 'Coach order · Sectors unknown';
  const order = coaches ? h('div', 'coach-order', coaches.map(coachCell)) : null;
  if (order) {
    order.tabIndex = 0;
    order.setAttribute('role', 'group');
    order.setAttribute('aria-label', heading);
  }
  const crowd = data.crowd;
  el.replaceChildren(h('div', 'coach-caption', coaches ? heading : 'Coach order unavailable'));
  if (order) el.append(order);
  el.append(crowd ? h('div', 'coach-caption crowd-forecast', 'Expected crowding', crowdLevel('1st', crowd.first), crowdLevel('2nd', crowd.second))
    : h('div', 'coach-caption', 'Crowding unavailable'));
}

// The timeline is rebuilt as live times change. Reuse its strip (including its scroll position)
// unless the departure or boarding platform changed. Late answers only update their original node.
const strips = new WeakMap<JourneyRideStep, { key: string; el: HTMLElement; expires: number }>();
export function boardingStrip(st: JourneyRideStep) {
  const leg = st.s.legs[0];
  if (!leg || !leg.line || (leg.line.mode !== Mode.RAIL && leg.line.mode !== Mode.TRAM)) return null;
  const line = leg.line;
  const stop = st.s.from;
  const key = [leg.tripId, leg.serviceDate, stop.aimedDep ?? stop.dep, stop.quay?.label, stop.quay?.sectors].join('|');
  const cached = strips.get(st);
  if (cached?.key === key && cached.expires > Date.now()) return cached.el;
  const el = h('div', 'boarding-strip');
  strips.set(st, { key, el, expires: Date.now() + 180000 });
  if (line.mode === Mode.TRAM) {
    const parts = makeOf(line).parts;
    const profile = h('span', 'tram-profile', parts.map(length => {
      const section = h('i');
      section.style.flexGrow = String(length);
      return section;
    }));
    profile.setAttribute('aria-hidden', 'true');
    el.append(profile, h('div', 'coach-caption', 'Typical tram · Class and crowding unavailable'));
  } else {
    const train = trainAtRide(st, 'board');
    if (!train) return null;
    el.append(h('div', 'coach-caption', 'Loading coach order…'));
    void loadTrain(train, KANTE).then(data => showTrain(el, data));
  }
  return el;
}
