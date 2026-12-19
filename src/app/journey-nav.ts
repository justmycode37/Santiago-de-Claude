// ---------- A journey's layers ----------
// A planned trip is four layers of the Back stack (src/layers.ts, docs/back.md), one on top of the other:
//   plan    the trip being planned: the journeys to choose from, or the one journey there is
//   trip    one journey opened from that list
//   step    one step of it shown close up on the map (Back: the whole journey again)
//   follow  under way, after Start (Back: the journey as it was before Start)
// so Back steps down them one at a time. A reload opens them again from the history entry: the same trip planned
// again, and the same journey found among its journeys by its rides (as a shared link's is: pill.ts). While one
// journey is on show the address is its link ('#r=…', src/shared-journey.ts), and a shared link ('#s=', '#r=',
// '#journey=') opens as the plan layer.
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
import { chooseTrip, setField, setFollowing, setPlanOpen, setVia, showDestinationJourney } from './trip-ends.ts';
import { setDetent } from './sheet.ts';
import { endJourney } from './routing.ts';
import { overview, shownJourney, startFollowing } from './journey-actions.ts';
import { chosenOnboard, optionCount, showOptions, showPicked } from './sheet-content.ts';
import { journey, ownEnds, searchState, type JourneyDest, type JourneyOrigin, type JourneyVia } from './state.ts';
import type { JourneyQuery } from './time-picker.ts';
import { copyGone, copyLoaded, reopening } from './journey-copy.ts';

/** What a plan's history entry keeps: enough to plan the same trip again. */
interface PlanData {
  to?: JourneyDest;
  /** The start picked (null: where you are, or the map centre) */
  from?: JourneyDest | null;
  /** Where it was planned from (your position then, the map centre) */
  origin?: JourneyOrigin | null;
  /** The station it goes through (null: none) */
  via?: JourneyVia | null;
  query?: JourneyQuery;
  /** Opened from a shared link: that journey, and the link ('#r=…', '#s=…') */
  shared?: SharedJourney;
  link?: string;
}
/** An open or followed journey as its entry keeps it: a link's fields, without the description. */
type JourneyData = SharedJourney;

const linkOf = (s: SharedJourney) => new URL(sharedJourneyUrl(location.href, s)).hash.slice(1);
const allOf = () => {
  const o = journey.options;
  const ob = chosenOnboard();
  return o ? [...o.list, ...(o.walk ? [o.walk] : []), ...(ob ? [ob] : [])] : [];
};
const find = (d: JourneyData) => allOf().find((c) => sameRides(ridesOf(c), d.rides)) || null;
// (what an entry keeps of a journey: the options only when they are not the rider's own, to find it again)
const dataOf = (s: SharedJourney): JourneyData => ({ ...s, description: undefined, options: journey.sharedBySender ? s.options : undefined });

/** The shared link the trip on show was opened from ('' none). */
let link = '';
/** What a reload asked for, done once the trip has been planned again: open this journey, follow it. (`saved`: a
 *  saved journey opened from the search, not a reload: openSaved().) */
let wanted: { d: JourneyData; follow: boolean; saved?: boolean } | null = null;
/** The plan's entry a reload has read, its trip not planned yet (a first fix waited for: replan()). */
let reading: PlanData | null = null;

export const planLayer = LAYERS.kind('plan', { close: () => endJourney(), reopen: (p) => reopenPlan((p.d || {}) as PlanData) });
export const tripLayer = LAYERS.kind('trip', { within: ['plan'], close: () => showOptions(), reopen: (p) => reopenJourney(p.d as JourneyData, false) });
export const stepLayer = LAYERS.kind('step', { within: ['plan', 'trip'], close: () => overview() });
export const followLayer = LAYERS.kind('follow', {
  within: ['plan'],
  close() {
    setFollowing(false);
    if (journey.conn) {
      setDetent('mid');
      overview();
    }
  },
  reopen: (p) => reopenJourney(p.d as JourneyData, true),
});

// The plan's entry: the trip; its address the link it came from, or the journey on show when there is no list
function planPart() {
  const own = ownEnds(journey.dest!, journey.origin);
  const d: PlanData = { ...own, from: searchState.tripStart, via: journey.via || null, query: { ...journey.query } };
  if (journey.shared) Object.assign(d, { shared: journey.shared, link });
  const shown = !journey.list && shownJourney();
  return { d, h: journey.shared && link ? link : shown ? linkOf(shown) : undefined };
}
function journeyPart() {
  const s = shownJourney();
  return s ? { d: dataOf(s), h: linkOf(s) } : null;
}

/** A trip is being planned (startJourney()): its entry, or its entry rewritten (another time, another start). */
export function planOpened() {
  if (!journey.dest) return;
  if (!journey.shared) link = '';
  planLayer.open(planPart());
  // a new plan: the journey and step of the one before are gone (under way, the journey being followed stays; a
  // reload's are opened once it is planned)
  if (!wanted && !document.body.classList.contains('following')) { tripLayer.closed(); stepLayer.closed(); }
}
/** The via taken away (trip-ends.ts dropVia()): from the request Earlier / Later ask with, a link's, every entry. */
export function viaDropped() {
  if (journey.options) delete journey.options.request.body.via;
  if (journey.shared?.via) { journey.shared = { ...journey.shared, via: undefined }; link = ''; }
  if (wanted) wanted.d = { ...wanted.d, via: undefined };
  // (a reload's trip not planned yet: its entries as they were read, without it; planned so once there is a fix)
  if (reading && !journey.dest && planLayer.isOpen()) {
    Object.assign(reading, { via: null, link: '', ...(reading.shared ? { shared: { ...reading.shared, via: undefined } } : {}) });
    link = '';
    planLayer.open({ d: reading });
    const p = wanted && { d: wanted.d, h: linkOf(wanted.d) };
    if (p && tripLayer.isOpen()) tripLayer.open(p);
    if (p && followLayer.isOpen()) followLayer.open(p);
  }
  entriesNoted();
}
/** The plan's entry, the journey's and the one followed rewritten, as they are now. */
function entriesNoted() {
  if (!planLayer.isOpen() || !journey.dest) return;
  planLayer.open(planPart());
  const p = journeyPart();
  if (p && tripLayer.isOpen()) tripLayer.open(p);
  if (p && followLayer.isOpen()) followLayer.open(p);
}
/** The trip has ended (endJourney()). */
export function planClosed(keepPlan = false) {
  wanted = null;
  reading = null;
  link = '';
  copyGone(); // (the copy kept of its journey: journey-copy.ts)
  planLayer.closed();
  if (keepPlan) planLayer.open();
}
/** A journey of the list opened (a row tapped). */
export function tripOpened() {
  const p = journeyPart();
  if (p) tripLayer.open(p);
  if (planLayer.isOpen()) planLayer.open(planPart());
}
/** The list again (its button, or Back). */
export function tripClosed() {
  tripLayer.closed();
  if (planLayer.isOpen()) planLayer.open(planPart());
}
/** Following the journey on show (Start). */
export function followOpened() {
  const p = journeyPart();
  if (!p) return;
  stepLayer.closed(); // the map follows you, not a step you picked
  followLayer.open(p);
}
/** Another journey is on show (renderJourney()): the step picked before is gone, and the entries name this one. */
export function journeyShown() {
  stepLayer.closed();
  copyLoaded(); // (a trip opened again has come: its copy is for it no longer, journey-copy.ts)
  entriesNoted();
}

// ---------------------------------------------------------------- a reload, Forward, a link

function reopenPlan(d: PlanData) {
  if (d.to) {
    // (after the journey and following above it have said what they want: they are reopened just after this)
    queueMicrotask(() => replan(d));
    return true;
  }
  if (d.link) return openLink(d.link);
  setPlanOpen(true);
  return true;
}
function replan(d: PlanData) {
  // (a copy: rewritten without the via, viaDropped(), its entry is seen to change, also with no journey's address)
  d = reading = { ...d };
  const to = d.to!;
  link = d.shared ? d.link || '' : '';
  reopening(to.title); // (offline, the copy kept of its journey is shown: journey-copy.ts)
  searchState.tripStart = d.from || null;
  setField('from', d.from ? d.from.title : '');
  if (d.from) startMarker.setLngLat(d.from.lngLat).addTo(map);
  else startMarker.remove();
  setVia(d.via || null, false); // (as it was planned: also where the trip starts, a link's)
  const go = () => {
    if (!planLayer.isOpen() || journey.dest) return; // (closed, or another trip, meanwhile)
    const want = wanted;
    // from where you are: where you are now (without a fix, from where you were); the map centre it was planned
    // from stays that place (the map has moved since)
    const origin = d.from || !d.origin || (d.origin.label === 'Your location' && userLngLat) ? undefined : d.origin;
    showDestinationJourney(to, true, want ? want.d : d.shared, { query: d.query || { mode: 'dep', date: '', time: '' }, origin, restore: !!want });
  };
  // (planned from the map centre, or a place: from there again at once)
  if (d.from || userLngLat || (d.origin && d.origin.label !== 'Your location')) { go(); return; }
  // from where you are: the first fix of this visit first (else, after a while, from where it was planned before)
  setField('to', to.title);
  destMarker.setLngLat(to.lngLat).addTo(map);
  setPlanOpen(true);
  map.jumpTo({ center: to.lngLat, zoom: Math.max(map.getZoom(), 13) });
  whenLocated(5000).then(go);
}
// A journey of the trip again (the open one, or the one followed): now if the trip's journeys are there, else once
// it has been planned again
function reopenJourney(d: JourneyData | undefined, follow: boolean) {
  if (!d || typeof d.rides !== 'string') return false;
  if (journey.options && !wanted) {
    const conn = find(d);
    if (!conn) return false;
    if (conn !== journey.conn || journey.list) showPicked(conn);
    if (follow) startFollowing();
    return true;
  }
  wanted = { d: wanted && !follow ? wanted.d : d, follow: follow || !!(wanted && wanted.follow) };
  return true;
}
/** The journey a reload is still to open (its trip could not be planned yet: "Try again" asks for it again), unless
 * Back has left it meanwhile */
export const restoring = (): SharedJourney | undefined => (wanted?.saved || tripLayer.isOpen() || followLayer.isOpen() ? wanted?.d : undefined);
/** Another trip is planned, not the reload's: what the reload wanted is given up, with its entries (as restored(false)). */
export function restoreDropped() {
  if (!wanted) return;
  wanted = null;
  tripLayer.closed();
  followLayer.closed();
}
/** A followed trip that ended longer ago than this is opened again, but not followed. */
const ENDED_MS = 30 * 60_000;
/** The trip a reload asked for has been planned (startJourney()): `found` whether its journey was among it. `quiet`:
 *  the sheet already says why not (the engine is off, the day not in its timetable). */
export function restored(found: boolean, quiet = false) {
  const want = wanted;
  wanted = null;
  if (!want) return;
  if (found) {
    // (only what Back has not closed meanwhile)
    // (a trip that ended a while ago is not followed again: the app reopened hours later)
    if (want.follow && followLayer.isOpen() && nowMs() > journeyEnd() + ENDED_MS) followLayer.closed();
    else if (want.follow && followLayer.isOpen()) startFollowing();
    // as a journey opened from the trip's list: Back leads to it (not over a layer opened meanwhile, the time picker:
    // Back would close the journey under it)
    else if (want.saved) { if (optionCount() > 1 && LAYERS.top() === 'plan') tripOpened(); }
    else if (!tripLayer.isOpen() && !followLayer.isOpen()) showOptions();
    return;
  }
  tripLayer.closed();
  followLayer.closed();
  if (!quiet) showToast('That journey isn’t offered any more. These are the journeys for the same trip.', 6000);
}
/** A saved journey (saved-journeys-ui.ts): opened as a reload opens the journey it had, its trip planned again at its
 *  time and the same rides picked (not as a shared one: it is yours). Not offered any more: the trip's journeys. */
export function openSaved(s: SharedJourney) {
  link = '';
  tripLayer.closed(); // (the journey and step of the trip on show before)
  stepLayer.closed();
  // its rides by their key, as a '#r=' link has them: only the very same rides are it (sameRides()), not another bus
  // to the same train, also on "Try again" and on the next pages
  const d = { ...s, rides: ridesKey(s.rides), core: undefined };
  wanted = { d, follow: false, saved: true }; // (before: planning it reads it)
  if (!chooseTrip(s.from, s.to, d, true)) wanted = null; // refused (both ends the same place): nothing pending
}

// A shared journey's link: '#s=<id>' (the engine keeps it: asked for, and opened when it comes, unless the trip has
// been closed or another opened meanwhile), or the journey in the link itself ('#r=', '#journey=')
function openLink(hash: string): boolean {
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
  function open(s: SharedJourney) {
    link = hash.slice(1);
    chooseTrip(s.from, s.to, s);
    if (!journey.dest) planLayer.closed(); // refused (both ends the same place): no entry left behind
  }
}
/** Whether the address names a shared journey (main.ts: then nothing else is opened at start). */
export const linkInAddress = () => /^#(s|r|journey)=/.test(location.hash);

/** What this part of the page does when it starts (main.ts calls it, in the order the parts start). */
export function start() {
  LAYERS.readAddress(0, (url) => (/^#(s|r|journey)=/.test(url.hash) ? [{ k: 'plan', part: { d: { link: url.hash } satisfies PlanData, h: url.hash.slice(1) } }] : []));
}
