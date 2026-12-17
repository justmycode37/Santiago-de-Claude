// Journey Back-stack layers (plan / trip / step / follow), reload restoration, and shared-link opening.
import { LAYERS } from '../layers.ts';
import { readSharedJourney, ridesKey, sameRides, sharedFromRecord, sharedJourneyUrl, shareId, type SharedJourney } from '../shared-journey.ts';
import { KANTE } from '../engine.ts';
import { ridesOf } from '../engine-journey.ts';
import { showToast } from '../toast.ts';
import { nowMs } from '../now.ts';
import { journeyEnd } from './journey-steps.ts';
import { map } from './map.ts';
import { destMarker, startMarker } from './search.ts';
import { userLngLat, whenLocated } from './location.ts';
import { chooseTrip, setField, setFollowing, setPlanOpen, showDestinationJourney } from './trip-ends.ts';
import { endJourney } from './routing.ts';
import { overview, shownJourney, startFollowing } from './journey-actions.ts';
import { chosenOnboard, optionCount, showOptions, showPicked } from './sheet-content.ts';
import { journey, ownEnds, searchState, type JourneyDest, type JourneyOrigin } from './state.ts';
import type { JourneyQuery } from './time-picker.ts';
import { copyGone, copyLoaded, reopening } from './journey-copy.ts';

interface PlanData {
  to?: JourneyDest;
  from?: JourneyDest | null;
  origin?: JourneyOrigin | null;
  query?: JourneyQuery;
  shared?: SharedJourney;
  link?: string;
}
type JourneyData = SharedJourney;

const ENDED_MS = 30 * 60_000;
const linkOf = (s: SharedJourney) => new URL(sharedJourneyUrl(location.href, s)).hash.slice(1);
const allOf = () => {
  const o = journey.options;
  const ob = chosenOnboard();
  return o ? [...o.list, ...(o.walk ? [o.walk] : []), ...(ob ? [ob] : [])] : [];
};
const find = (d: JourneyData) => allOf().find((c) => sameRides(ridesOf(c), d.rides)) || null;
const dataOf = (s: SharedJourney): JourneyData => ({ ...s, description: undefined, options: journey.sharedBySender ? s.options : undefined });

let link = '';
let wanted: { d: JourneyData; follow: boolean; saved?: boolean } | null = null;

export const planLayer = LAYERS.kind('plan', { close: () => endJourney(), reopen: (p) => reopenPlan((p.d || {}) as PlanData) });
export const tripLayer = LAYERS.kind('trip', { within: ['plan'], close: () => showOptions(), reopen: (p) => reopenJourney(p.d as JourneyData, false) });
export const stepLayer = LAYERS.kind('step', { within: ['plan', 'trip'], close: () => overview() });
export const followLayer = LAYERS.kind('follow', { within: ['plan'], close: () => setFollowing(false), reopen: (p) => reopenJourney(p.d as JourneyData, true) });

function planPart() {
  const d: PlanData = { ...ownEnds(journey.dest!, journey.origin), from: searchState.tripStart, query: { ...journey.query } };
  if (journey.shared) Object.assign(d, { shared: journey.shared, link });
  const shown = !journey.list && shownJourney();
  return { d, h: journey.shared && link ? link : shown ? linkOf(shown) : undefined };
}

function journeyPart() {
  const s = shownJourney();
  return s ? { d: dataOf(s), h: linkOf(s) } : null;
}

export function planOpened() {
  if (!journey.dest) return;
  if (!journey.shared) link = '';
  planLayer.open(planPart());
  if (!wanted && !document.body.classList.contains('following')) {
    tripLayer.closed();
    stepLayer.closed();
  }
}

export function planClosed() {
  wanted = null;
  link = '';
  copyGone();
  planLayer.closed();
}

export function tripOpened() {
  const p = journeyPart();
  if (p) tripLayer.open(p);
  if (planLayer.isOpen()) planLayer.open(planPart());
}

export function tripClosed() {
  tripLayer.closed();
  if (planLayer.isOpen()) planLayer.open(planPart());
}

export function followOpened() {
  const p = journeyPart();
  if (!p) return;
  stepLayer.closed();
  followLayer.open(p);
}

export function journeyShown() {
  stepLayer.closed();
  copyLoaded();
  if (!planLayer.isOpen() || !journey.dest) return;
  planLayer.open(planPart());
  const p = journeyPart();
  if (p && tripLayer.isOpen()) tripLayer.open(p);
  if (p && followLayer.isOpen()) followLayer.open(p);
}

function reopenPlan(d: PlanData) {
  if (d.to) {
    queueMicrotask(() => replan(d));
    return true;
  }
  return d.link ? openLink(d.link) : false;
}

function replan(d: PlanData) {
  const to = d.to!;
  link = d.shared ? d.link || '' : '';
  reopening(to.title);
  searchState.tripStart = d.from || null;
  setField('from', d.from ? d.from.title : '');
  if (d.from) startMarker.setLngLat(d.from.lngLat).addTo(map);
  else startMarker.remove();
  const go = () => {
    if (!planLayer.isOpen() || journey.dest) return;
    const want = wanted;
    const origin = d.from || !d.origin || (d.origin.label === 'Your location' && userLngLat) ? undefined : d.origin;
    showDestinationJourney(to, true, want ? want.d : d.shared, { query: d.query || { mode: 'dep', date: '', time: '' }, origin, restore: !!want });
  };
  if (d.from || userLngLat || (d.origin && d.origin.label !== 'Your location')) { go(); return; }
  setField('to', to.title);
  destMarker.setLngLat(to.lngLat).addTo(map);
  setPlanOpen(true);
  map.jumpTo({ center: to.lngLat, zoom: Math.max(map.getZoom(), 13) });
  void whenLocated(5000).then(go);
}

function reopenJourney(d: JourneyData | undefined, follow: boolean) {
  if (!d || typeof d.rides !== 'string') return false;
  if (journey.options && !wanted) {
    const conn = find(d);
    if (!conn) return false;
    if (conn !== journey.conn || journey.list) showPicked(conn);
    if (follow) startFollowing();
    return true;
  }
  wanted = { d: wanted && !follow ? wanted.d : d, follow: follow || !!wanted?.follow };
  return true;
}

export const restoring = (): SharedJourney | undefined => (wanted?.saved || tripLayer.isOpen() || followLayer.isOpen() ? wanted?.d : undefined);

export function restoreDropped() {
  if (!wanted) return;
  wanted = null;
  tripLayer.closed();
  followLayer.closed();
}

export function restored(found: boolean, quiet = false) {
  const want = wanted;
  wanted = null;
  if (!want) return;
  if (found) {
    if (want.follow && followLayer.isOpen() && nowMs() > journeyEnd() + ENDED_MS) followLayer.closed();
    else if (want.follow && followLayer.isOpen()) startFollowing();
    else if (want.saved) { if (optionCount() > 1 && LAYERS.top() === 'plan') tripOpened(); }
    else if (!tripLayer.isOpen() && !followLayer.isOpen()) showOptions();
    return;
  }
  tripLayer.closed();
  followLayer.closed();
  if (!quiet) showToast('That journey isn’t offered any more. These are the journeys for the same trip.', 6000);
}

export function openSaved(s: SharedJourney) {
  link = '';
  tripLayer.closed();
  stepLayer.closed();
  const d = { ...s, rides: ridesKey(s.rides), core: undefined };
  wanted = { d, follow: false, saved: true };
  if (!chooseTrip(s.from, s.to, d, true)) wanted = null;
}

function openLink(hash: string): boolean {
  const open = (s: SharedJourney) => {
    link = hash.slice(1);
    chooseTrip(s.from, s.to, s);
    if (!journey.dest) planLayer.closed();
  };
  const id = shareId(hash);
  if (id) {
    const req = journey.req;
    const stale = () => !planLayer.isOpen() || journey.req !== req || !!journey.dest;
    KANTE.shareGet(id).then((raw) => {
      if (stale()) return;
      const shared = sharedFromRecord(raw);
      if (shared) open(shared);
      else { planLayer.closed(); showToast('This shared journey could not be read.'); }
    }, (e) => {
      if (stale()) return;
      planLayer.closed();
      const why = KANTE.failure(e);
      showToast(why === 'refused' ? 'This shared journey is not kept any more.'
        : why === 'off' ? 'The journey planner is switched off, so the shared journey cannot be opened.'
        : 'The shared journey could not be loaded. Check your internet connection and open the link again.', 6000);
    });
    link = hash.slice(1);
    return true;
  }
  const shared = readSharedJourney(hash);
  if (!shared) return false;
  link = hash.slice(1);
  queueMicrotask(() => { if (planLayer.isOpen() && !journey.dest) open(shared); });
  return true;
}

export const linkInAddress = () => /^#(s|r|journey)=/.test(location.hash);

export function start() {
  LAYERS.readAddress(0, (url) => (/^#(s|r|journey)=/.test(url.hash) ? [{ k: 'plan', part: { d: { link: url.hash } satisfies PlanData, h: url.hash.slice(1) } }] : []));
}
