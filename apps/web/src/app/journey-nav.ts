// Journey Back-stack layers (plan / trip / step / follow), reload restoration, and shared-link opening.
import { LAYERS, type Layer } from '../layers.ts';
import {
  namedForAll,
  readSharedJourney,
  ridesKey,
  sameRides,
  sharedFromRecord,
  sharedJourneyUrl,
  shareId,
  viasOf,
  type SharedJourney,
} from '../shared-journey.ts';
import { KANTE } from '../engine.ts';
import { KanteJourney, ridesOf } from '../engine-journey.ts';
import { ll } from '../kante-api.ts';
import { showToast } from '../toast.ts';
import { nowMs } from '../now.ts';
import { journeyEnd } from './journey-steps.ts';
import { map } from './map.ts';
import { destMarker, inputs, startMarker } from './search.ts';
import { hereLately, hereNow, onceHere, whenLocated } from './location.ts';
import {
  chooseTrip,
  setField,
  setFollowing,
  setPlanOpen,
  setStart,
  setVia,
  showDestinationJourney,
  type JourneyQuery,
} from './trip-ends.ts';
import { swissParts } from '../swiss-time.ts';
import { distM } from '../geo.ts';
import { setDetent } from './sheet.ts';
import { endJourney } from './routing.ts';
import {
  copyGone,
  copyLoaded,
  onboardStart,
  overview,
  reopening,
  shownJourney,
  startFollowing,
} from './journey-actions.ts';
import { chosenOnboard, endOnboard, optionCount, showOptions, showPicked } from './sheet-content.ts';
import {
  journey,
  keptOrigin,
  ownEnds,
  searchState,
  type JourneyDest,
  type JourneyOrigin,
  type JourneyVia,
} from './state.ts';
import { TRIP } from '../shell/trip-seam.ts';
interface PlanData {
  to?: JourneyDest;
  from?: JourneyDest | null;
  origin?: JourneyOrigin | null;
  via?: JourneyVia | null;
  query?: JourneyQuery;
  shared?: SharedJourney;
  link?: string;
}
type JourneyData = SharedJourney;
const ENDED_MS = 30 * 60_000,
  HASH_RE = /^#(s|r|journey)=/;
const linkOf = (s: SharedJourney) => new URL(sharedJourneyUrl(location.href, s)).hash.slice(1);
const allOf = () =>
  ((o, ob) => (o ? [...o.list, ...(o.walk ? [o.walk] : []), ...(ob ? [ob] : [])] : []))(
    journey.options,
    chosenOnboard(),
  );
const find = (d: JourneyData) => allOf().find((c) => sameRides(ridesOf(c), d.rides)) || null;
const dataOf = (s: SharedJourney): JourneyData => ({
  ...s,
  description: undefined,
  options: journey.sharedBySender ? s.options : undefined,
});
const closeAll = (...ls: Layer[]) => ls.forEach((l) => l.closed());
let link = '',
  wanted: { d: JourneyData; follow: boolean; saved?: boolean } | null = null,
  reading: PlanData | null = null;
export const planLayer = LAYERS.kind('plan', {
  close: () => endJourney(),
  reopen: (p) => reopenPlan((p.d || {}) as PlanData),
});
export const tripLayer = LAYERS.kind('trip', {
  within: ['plan'],
  close: () => showOptions(),
  reopen: (p) => reopenJourney(p.d as JourneyData, false),
});
export const stepLayer = LAYERS.kind('step', { within: ['plan', 'trip'], close: () => overview() });
export const followLayer = LAYERS.kind('follow', {
  within: ['plan'],
  close: () => (setFollowing(false), journey.conn && (setDetent('mid'), overview())),
  reopen: (p) => reopenJourney(p.d as JourneyData, true),
  back: () => !!TRIP.look?.leave(true),
  // Another journey's link asks before it ends this one. Anything else opens while this one goes on.
  address: (hash) =>
    !TRIP.look ? null : HASH_RE.test(hash) ? (TRIP.look.keeps() ? 'kept' : null) : TRIP.look.leave() ? 'beside' : null,
});
const joinLayer = LAYERS.kind('join', { within: ['plan'], close: () => leaveJoin() });
function leaveJoin() {
  const join = journey.join;
  journey.join = null;
  if (join && !join.asking)
    join.shared ? void chooseTrip(join.back.from, join.back.to, join.back) : openSaved(join.back);
}
/** Plans again from where you are (or a start you pick) onto the rides of the journey on show. */
export const joinTrip = () =>
  ((conn) =>
    onceHere(() => {
      if (journey.conn === conn) joinNow();
    }))(journey.conn);
function joinNow() {
  const { conn: friend, shared } = journey,
    back = shared || shownJourney();
  if (!friend || !back || !journey.dest) return;
  const { date, time } = swissParts(Math.ceil(friend.arr / 60) * 60000),
    you = hereLately(),
    here = !!you && distM(you, back.from.lngLat) > 500;
  setVia(null, false);
  const paths = friend.parts.flatMap((p) =>
    p.type === 'ride' ? [KanteJourney.ridePath(p)?.path || p.stops.map((c) => ll(c.quay?.pos))] : [],
  );
  const join = {
    friend,
    paths,
    back,
    query: { mode: 'arr' as const, date, time },
    shared: !!shared,
    asking: true,
    all: false,
  };
  if (here) return ((journey.join = join), void setStart(null));
  setField('from', '');
  setPlanOpen(true);
  inputs.from.placeholder = 'Where do you start?';
  inputs.from.blur();
  inputs.from.focus();
  journey.join = join;
}
export const joinPlanned = () => {
  if (journey.join && !joinLayer.isOpen()) joinLayer.open();
};
function planPart() {
  const shown = !journey.list && shownJourney(),
    on = shown && onboardStart();
  return {
    d: {
      ...ownEnds(journey.dest!, on ? { ll: on.lngLat, label: on.title } : journey.origin),
      from: on ? null : searchState.tripStart,
      via: journey.via || null,
      query: { ...journey.query },
      ...(journey.shared && { shared: journey.shared, link }),
    } as PlanData,
    h: journey.shared && link ? link : shown ? linkOf(shown) : undefined,
  };
}
const journeyPart = () => ((s) => (s ? { d: dataOf(s), h: linkOf(s) } : null))(shownJourney());
const syncJourneyLayers = (p: { d: JourneyData; h: string } | null) =>
  p && [tripLayer, followLayer].forEach((l) => l.isOpen() && l.open(p));
export const entriesNoted = () =>
  planLayer.isOpen() && journey.dest && (planLayer.open(planPart()), syncJourneyLayers(journeyPart()));
const syncPlan = () => {
  if (planLayer.isOpen()) planLayer.open(planPart());
};
export const planOpened = () =>
  void (
    journey.dest &&
    (!journey.shared && (link = ''),
    planLayer.open(planPart()),
    !wanted && !document.body.classList.contains('following') && closeAll(tripLayer, stepLayer))
  );
/** The first vias are gone; `rest`: those that stay. */
export function viaDropped(rest?: JourneyVia | null) {
  const via = rest ?? undefined,
    body = journey.options?.request.body;
  if (body) via ? (body.via = body.via?.slice(-viasOf(via).length)) : delete body.via;
  if (journey.shared?.via) [journey.shared, link] = [{ ...journey.shared, via }, ''];
  if (wanted) wanted.d = { ...wanted.d, via };
  if (reading && !journey.dest && planLayer.isOpen()) {
    Object.assign(reading, {
      via: rest ?? null,
      link: '',
      ...(reading.shared && { shared: { ...reading.shared, via } }),
    });
    link = '';
    planLayer.open({ d: reading });
    syncJourneyLayers(wanted && { d: wanted.d, h: linkOf(wanted.d) });
  }
  entriesNoted();
}
export const planClosed = (keepPlan = false) => (
  ([wanted, reading, link] = [null, null, '']), copyGone(), planLayer.closed(), keepPlan && planLayer.open()
);
export const tripOpened = () => (endOnboard(), ((p) => p && tripLayer.open(p))(journeyPart()), syncPlan());
export const tripClosed = () => (tripLayer.closed(), syncPlan());
export const followOpened = () => ((p) => p && (stepLayer.closed(), endOnboard(), followLayer.open(p)))(journeyPart());
export const journeyShown = () => (stepLayer.closed(), copyLoaded(), entriesNoted());
const reopenPlan = (d: PlanData) =>
  d.to ? (queueMicrotask(() => replan(d)), true) : d.link ? openLink(d.link) : (setPlanOpen(true), true);
function replan(d: PlanData) {
  const to = (d = reading = { ...d }).to!;
  link = d.shared ? d.link || '' : '';
  reopening(to.title);
  searchState.tripStart = d.from || null;
  setField('from', d.from ? d.from.title : '');
  d.from ? startMarker.setLngLat(d.from.lngLat).addTo(map) : startMarker.remove();
  setVia(d.via || null, false);
  // A journey you follow is found again from where it began: from the train you are on by now it would not be.
  const here = () => d.origin?.label === 'Your location' && !wanted?.follow;
  const go = () => {
    if (!planLayer.isOpen() || journey.dest) return;
    const want = wanted,
      origin =
        d.from || !d.origin || (here() && hereLately())
          ? undefined
          : ((here() ? keptOrigin(d.origin) : d.origin) ?? undefined);
    showDestinationJourney(to, true, want ? want.d : d.shared, {
      query: d.query || { mode: 'dep', date: '', time: '' },
      origin,
      restore: !!want,
    });
  };
  if (d.from || hereNow() || (d.origin && !here())) return go();
  setField('to', to.title);
  destMarker.setLngLat(to.lngLat).addTo(map);
  setPlanOpen(true);
  map.jumpTo({ center: to.lngLat, zoom: Math.max(map.getZoom(), 13) });
  void whenLocated().then(go);
}
function reopenJourney(d: JourneyData | undefined, follow: boolean) {
  if (!d || typeof d.rides !== 'string') return false;
  if (!journey.options || wanted)
    return ((wanted = { d: wanted && !follow ? wanted.d : d, follow: follow || !!wanted?.follow }), true);
  const conn = find(d);
  if (!conn) return false;
  return ((conn !== journey.conn || journey.list) && showPicked(conn), follow && startFollowing(), true);
}
export const restoring = (): SharedJourney | undefined =>
  wanted?.saved || tripLayer.isOpen() || followLayer.isOpen() ? wanted?.d : undefined;
export const restoreDropped = () => {
  if (wanted) (wanted = null), closeAll(tripLayer, followLayer);
};
export function restored(found: boolean, quiet = false) {
  const want = wanted;
  wanted = null;
  if (!want) return;
  if (!found)
    return (
      closeAll(tripLayer, followLayer),
      void (!quiet && showToast('That journey isn’t offered any more. These are the journeys for the same trip.', 6000))
    );
  if (want.follow && followLayer.isOpen()) (nowMs() > journeyEnd() + ENDED_MS ? followLayer.closed : startFollowing)();
  else if (want.saved) {
    if (optionCount() > 1 && LAYERS.top() === 'plan') tripOpened();
  } else if (!tripLayer.isOpen() && !followLayer.isOpen()) showOptions();
}
/** False: a journey that is followed is kept. */
export const openSaved = (s: SharedJourney): boolean =>
  !TRIP.look?.keeps() &&
  ((link = ''),
  closeAll(tripLayer, stepLayer),
  chooseTrip(
    s.from,
    s.to,
    (wanted = { d: { ...s, rides: ridesKey(s.rides), core: undefined }, follow: false, saved: true }).d,
    true,
  ) || ((wanted = null), false));
function openLink(hash: string): boolean {
  const open = (got: SharedJourney) =>
      ((s) => ((link = hash.slice(1)), chooseTrip(s.from, s.to, s), !journey.dest && planLayer.closed()))(
        namedForAll(got),
      ),
    id = shareId(hash);
  if (id) {
    const req = journey.req,
      stale = () => !planLayer.isOpen() || journey.req !== req || !!journey.dest;
    KANTE.shareGet(id).then(
      (raw) =>
        !stale() &&
        ((s) => (s ? open(s) : (planLayer.closed(), showToast('This shared journey could not be read.'))))(
          sharedFromRecord(raw),
        ),
      (e) =>
        !stale() &&
        (planLayer.closed(),
        ((why) =>
          showToast(
            why === 'refused'
              ? 'This shared journey is not kept any more.'
              : why === 'off'
                ? 'The journey planner is switched off, so the shared journey cannot be opened.'
                : 'The shared journey could not be loaded. Check your internet connection and open the link again.',
            6000,
          ))(KANTE.failure(e))),
    );
    return ((link = hash.slice(1)), true);
  }
  const shared = readSharedJourney(hash);
  if (!shared) return (showToast('This shared journey could not be read.'), false);
  return ((link = hash.slice(1)), queueMicrotask(() => planLayer.isOpen() && !journey.dest && open(shared)), true);
}
export const linkInAddress = () => HASH_RE.test(location.hash);
export const start = () =>
  LAYERS.readAddress(0, (url) =>
    HASH_RE.test(url.hash)
      ? [{ k: 'plan', part: { d: { link: url.hash } satisfies PlanData, h: url.hash.slice(1) } }]
      : [],
  );
