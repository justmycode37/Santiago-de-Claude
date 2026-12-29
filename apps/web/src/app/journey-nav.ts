// Journey Back-stack layers (plan / trip / step / follow), reload restoration, and shared-link opening.
import { LAYERS, type Layer } from '../layers.ts';
import {
  chainVias,
  isLink,
  linkOf,
  namedForAll,
  sharedQuery,
  viasOf,
  type LinkEnd,
  type LinkTrip,
  type SharedJourney,
} from '../shared-journey.ts';
import { timetableIn, type SentTimetable } from '../sent-timetable.ts';
import { KANTE } from '../engine.ts';
import { incomingLink } from '../public-points.ts';
import { KanteJourney, ridesOf } from '../engine-journey.ts';
import { PlaceSearch } from '../places.ts';
import { loadRules, rulesNow } from '../rules.ts';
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
  journeyForAll,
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
const ENDED_MS = 30 * 60_000;
/** The address of the journey on show: the link Share sends. */
const addressOf = (s: SharedJourney) => linkOf(journeyForAll(s)) ?? undefined;
const allOf = () =>
  ((o, ob) => (o ? [...o.list, ...(o.walk ? [o.walk] : []), ...(ob ? [ob] : [])] : []))(
    journey.options,
    chosenOnboard(),
  );
const find = (d: JourneyData) => allOf().find((c) => ridesOf(c) === d.rides) || null;
const dataOf = (s: SharedJourney): JourneyData => ({ ...s, description: undefined });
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
    !TRIP.look ? null : isLink(hash) ? (TRIP.look.keeps() ? 'kept' : null) : TRIP.look.leave() ? 'beside' : null,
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
    h: journey.shared && link ? link : shown ? addressOf(shown) : undefined,
  };
}
const journeyPart = () => ((s) => (s ? { d: dataOf(s), h: addressOf(s) } : null))(shownJourney());
const syncJourneyLayers = (p: { d: JourneyData; h?: string } | null) =>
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
    syncJourneyLayers(wanted && { d: wanted.d });
  }
  entriesNoted();
}
export const planClosed = (keepPlan = false) => (
  ([wanted, reading, link] = [null, null, '']), copyGone(), planLayer.closed(), keepPlan && planLayer.open()
);
export const tripOpened = () => (endOnboard(), ((p) => p && tripLayer.open(p))(journeyPart()), syncPlan());
export const tripClosed = () => (tripLayer.closed(), syncPlan());
export const followOpened = () => ((p) => p && (stepLayer.closed(), endOnboard(), followLayer.open(p)))(journeyPart());
export const journeyShown = () => {
  stepLayer.closed();
  copyLoaded();
  entriesNoted();
  // (without them it has no address yet)
  if (!rulesNow()) loadRules().then(entriesNoted, () => {});
};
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
/** `gone`: which of its rides no longer runs, where that is known. */
export function restored(found: boolean, quiet = false, gone = '') {
  const want = wanted;
  wanted = null;
  if (!want) return;
  if (!found)
    return (
      closeAll(tripLayer, followLayer),
      void (
        !quiet &&
        showToast(gone || 'That journey isn’t offered any more. These are the journeys for the same trip.', 6000)
      )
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
  chooseTrip(s.from, s.to, (wanted = { d: s, follow: false, saved: true }).d, true) || ((wanted = null), false));
const CANNOT = 'This shared journey could not be read.';
/** An end of a link with its name, which only the links of before December 2026 say themselves. */
async function named(e: LinkEnd, unknown: string): Promise<JourneyDest> {
  if (e.id && e.lat == null) {
    const p = await KANTE.reverse(e.id);
    return { title: p.name, lngLat: ll(p.pos), kanteId: e.id };
  }
  const lngLat: LngLat = [e.lon!, e.lat!],
    title = e.title || (await PlaceSearch.reverse(lngLat).catch(() => null))?.title || unknown;
  return { title, lngLat, ...(e.id && { kanteId: e.id }) };
}
async function journeyIn(link: string): Promise<{ s: SharedJourney; old: boolean } | null> {
  const t = (await loadRules())<LinkTrip | null>('share', { read: { link, now: Math.floor(nowMs() / 1000) } });
  if (!t) return null;
  const [from, to, ...vias] = await Promise.all([
    named(t.from, 'Shared start'),
    named(t.to, 'Shared destination'),
    ...t.via.map(async (v) => ({ ...(await named(v, 'Dropped pin')), stayS: v.stay })),
  ]);
  const via = chainVias(vias as JourneyVia[]) ?? undefined,
    mode = t.arrive_by ? 'arr' : 'dep';
  return { s: namedForAll({ from, to, mode, at: t.at, rides: t.rides ?? '', via }), old: t.rides == null };
}
/** The link of the trip on show, where it has the timetable in it. */
export const longLink = () => (link.startsWith('j1.') ? link : null);
/** That timetable. */
export const sentTimetable = () => timetableIn(link);
/** What a link with the timetable says of its trip, where nobody else can. */
function journeySaid({ trip: t, schedule: { from, to, rides } }: SentTimetable): SharedJourney | null {
  const end = (e: LinkEnd, title: string, pos: SentTimetable['schedule']['rides'][number]['from']['pos']) => {
    const lngLat: LngLat | null = e.lat != null ? [e.lon!, e.lat] : pos && [pos[1] / 1e5, pos[0] / 1e5];
    return lngLat && { title, lngLat, ...(e.id && { kanteId: e.id }) };
  };
  const a = end(t.from, from, rides[0].from.pos),
    b = end(t.to, to, rides.at(-1)!.to.pos);
  return a && b && !t.via.length ? namedForAll({ from: a, to: b, mode: 'dep', at: t.at, rides: t.rides ?? '' }) : null;
}
function openLink(hash: string): boolean {
  const req = journey.req,
    stale = () => !planLayer.isOpen() || journey.req !== req || !!journey.dest;
  const open = ({ s, old }: { s: SharedJourney; old: boolean }) => {
    incomingLink(s);
    link = old ? '' : hash.slice(1);
    if (old) {
      setVia(s.via ?? null, false);
      if (setStart(s.from) && showDestinationJourney(s.to, true, undefined, { query: sharedQuery(s) }))
        showToast('This older link doesn’t say which trains. These leave around its time.', 6000);
    } else chooseTrip(s.from, s.to, s);
    if (!journey.dest) planLayer.closed();
  };
  const fail = (e?: unknown) => {
    const why = e && KANTE.failure(e),
      sent = e ? timetableIn(hash.slice(1)) : null,
      said = sent && journeySaid(sent);
    // (it cannot be planned either: then the page has the timetable)
    if (said) return open({ s: said, old: false });
    planLayer.closed();
    showToast(
      !e || why === 'refused'
        ? CANNOT
        : why === 'off'
          ? 'The journey planner is switched off, so the shared journey cannot be opened.'
          : 'The shared journey could not be loaded. Check your internet connection and open the link again.',
      6000,
    );
  };
  journeyIn(hash.slice(1)).then(
    (got) => !stale() && (got ? open(got) : fail()),
    (e) => !stale() && fail(e),
  );
  return ((link = hash.slice(1)), true);
}
export const linkInAddress = () => isLink(location.hash);
export const start = () =>
  LAYERS.readAddress(0, (url) =>
    isLink(url.hash) ? [{ k: 'plan', part: { d: { link: url.hash } satisfies PlanData, h: url.hash.slice(1) } }] : [],
  );
