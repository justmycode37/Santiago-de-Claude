// The page's state that more than one part of it changes. A module's own `let` can only be assigned inside that
// module, so what several parts set lives here, as properties of a few objects (journey.conn = …). State that
// only one part sets stays in that part (and is exported from there when others read it).
// Nothing here touches the page: the tests import it as it is.
import type { SearchCategory } from './categories.ts';
import type { Journey, JourneyOptions } from '../engine-journey.ts';
import type { MapGroupKey } from '../map-layers.ts';
import type { JourneyStep } from './journey-steps.ts';
import type { FieldSearch, SearchField, SearchResult } from './search.ts';
import type { JourneyFocus } from './sheet.ts';
import type { JourneyQuery } from './time-picker.ts';
import type { SharedJourney, SharedOptions } from '../shared-journey.ts';
import type { TrackState } from './tracking.ts';

// ---------------------------------------------------------------- the two ends

/** Where a trip goes to, or starts: a search result, a place or an event picked on the map, or a dropped pin.
 *  This is what the journey reads of it; a search result (SearchResult) has more. */
export interface JourneyDest {
  title: string;
  subtitle?: string;
  lngLat: LngLat;
  /** Where a search result comes from ('address', 'gg25', 'gazetteer', 'kante', 'place', 'pin', …); a place or event of the map has none. */
  origin?: string;
  /** A result of the Kante engine's search: its id ('st:…' is a station, planned to as such). */
  kanteId?: string;
  /** The place a trip planned to this stop in its place is for (the ski add-on's Ski there): ownEnds(). */
  own?: JourneyDest;
  /** …and the trip's via it set aside, at this stop (Ski there's, its stay spent there): planned again with it (ownEnds()). */
  ownVia?: JourneyVia;
}
/** A place the trip goes through (the "+ Via" chip: trip-ends.ts setVia()), and the least time to stay there
 *  (seconds; 0: you may stay seated through a station). A station ('st:…' kanteId), or with an engine that has the
 *  "via_place" feature any place: a stop, an address, a place, a dropped pin. */
export interface JourneyVia extends JourneyDest {
  stayS: number;
  /** When its stay counts from, ms: GPS had you there (tracking.ts keepVia(): a confirmed arrival, never the
   *  timetable's guess). Kept with the via (a reload, Earlier / Later, another journey through it, a journey saved
   *  here); none: not there yet, as far as the app knows. */
  at?: number;
  /** A trip planned from the via place itself (a few metres from it: the engine takes no via there) with no arrival
   *  kept: when its whole stay counts from, ms, set by the first such plan, so that one planned again (a Replan, a
   *  reload) leaves no sooner than then and the stay (tracking.ts viaAtStart()). Never shortens a stay asked through it. */
  since?: number;
  /** The destination of the trip `at` / `since` are for (its own, an add-on's stand-in's: tracking.ts stampVia()):
   *  planned to another, they go (forgetVia()), whatever was on show meanwhile (a place card opened first). */
  to?: JourneyDest;
}
/** Where a plan starts from (startJourney()): the place, and its name in the sheet ("Your location", "Map centre", a
 *  start). `you`: where you were (planOrigin()). `query`: when to leave from there, in place of the trip's own time
 *  (journey.query, which the time chip shows): a start you get to some other way first (the ski add-on's Ski down);
 *  `own`, where that trip really starts (ownEnds()). */
export interface JourneyOrigin { ll: LngLat; label: string; you?: boolean; query?: JourneyQuery; own?: JourneyOrigin }
/** A trip's own ends, as its history entry keeps them (journey-nav.ts): an add-on's stand-ins (Ski down's valley stop
 *  at its own time, Ski there's lift station, the via it set aside) give way to what they stand in for, so a reload plans the plain trip,
 *  the add-on on or off. */
export const ownEnds = (dest: JourneyDest, origin: JourneyOrigin | null) =>
  ({ to: dest.own || dest, origin: origin?.query ? origin.own || null : origin, ...(dest.ownVia ? { via: dest.ownVia } : {}) });
/** Where a plan starts with none given: the picked start, else your position, else the map centre. The trip planned
 *  again (`prev`: its last origin) keeps where it started (its map centre, or where you were without a fix now):
 *  the first plan has moved the map since. */
export function planOrigin(prev: JourneyOrigin | null, start: JourneyDest | null, you: LngLat | null, centre: () => LngLat): JourneyOrigin {
  if (start) return { ll: start.lngLat, label: start.title };
  if (you) return { ll: you, label: 'Your location', you: true };
  return prev || { ll: centre(), label: 'Map centre' };
}
/** The same start for a trip planned again: from you both times (wherever you are now), or the same place (planOrigin()
 *  makes a new origin for a picked start at every plan). */
export const sameOrigin = (a: JourneyOrigin | null, b: JourneyOrigin | null) =>
  a === b || (!!a && !!b && (a.you || b.you ? !!a.you && !!b.you : a.ll[0] === b.ll[0] && a.ll[1] === b.ll[1]));
/** The list's two tabs: by public transport, or on foot all the way. */
export type JourneyTab = 'pt' | 'walk';
/** Which way the list is being extended (`journeyMore`). */
export type JourneyMoreDir = 'earlier' | 'later';

/** The journey on show, and the plan it came from. */
export const journey = {
  /** The step the cards show. */
  step: 0,
  steps: [] as JourneyStep[],
  /** Bumped for every new plan, and when the journey ends: answers for an older one are dropped. */
  req: 0,
  /** The journey on show. */
  conn: null as Journey | null,
  /** Where the trip starts: your position, or the map centre without one. */
  from: 'Your location',
  /** …and its place, as the last plan asked for it. */
  origin: null as JourneyOrigin | null,
  dest: null as JourneyDest | null,
  /** The place it goes through on the way (null: none). */
  via: null as JourneyVia | null,
  shared: null as SharedJourney | null,
  /** The shared connection was found only with the sender's routing settings (walking speed, changes): theirs, as the
   *  link had them; its walks are timed for them. null: found with your own, or not a shared one. */
  sharedBySender: null as SharedOptions | null,
  /** Empty date and time: now. */
  query: { mode: 'dep', date: '', time: '' } as JourneyQuery,
  /** Every way on offer to make the trip: { list, walk, best, earlier, later }. */
  options: null as JourneyOptions | null,
  /** The sheet lists them to choose from (not the journey itself). */
  list: false,
  /** …those by public transport, or 'walk': on foot all the way. */
  tab: 'pt' as JourneyTab,
  /** 'earlier' | 'later' while more of them are being fetched. */
  more: null as JourneyMoreDir | null,
  progressTimer: null as number | null,
  liveTimer: null as number | null,
  /** The whole journey at once on the map: nothing dimmed until a step is picked. */
  overview: true,
  /** What the progress on the map was last drawn for (live-line.ts): '' draws it again. */
  routeKey: '',
  /** The live times and platforms the journey was last timed with (live-engine.ts). */
  platKey: '',
};

/** What the journey sheet says. */
export const sheet = {
  /** "Finding a connection…" and the like, while there is no trip to show. */
  msg: '',
  /** …with "Try again" beside it: the engine could not be reached. */
  retry: false,
  /** { step, dir }: a walking direction picked in the list; the header then steps through them. */
  focus: null as JourneyFocus | null,
  /** Where the sheet's top is (px from the top of the screen). */
  y: 0,
  /** What the header was last drawn for: '' draws it again. */
  headKey: '',
  /** The journey step the 3D view was opened from. */
  s3Step: null as JourneyStep | null,
};

/** Following the journey by GPS (tracking.ts). */
export const tracking = {
  /** The question "Have you been to the via?" on show (tracking.ts askViaDone()); bumped, it is answered no more (the
   *  journeys to choose from shown again: sheet-content.ts showOptions()). */
  viaAsk: 0,
  /** Bumped whenever a step's line changes (real walking paths and tracks arrive). */
  geoVersion: 1,
  /** GPS progress: { i (step), kmIn (km into it), km (into the trip), d (m off the line), off, missed, arrived }. */
  track: null as TrackState | null,
  /** The steps of the trip you have arrived at for good (trackOnce()): kept through a gap in GPS, until another trip
   *  is opened (its steps are new ones). */
  arrivedAt: null as JourneyStep[] | null,
  /** The step GPS last moved the cards to. */
  autoStep: 0,
  /** When the fix `track` was made from was taken (ms): how far you can have gone since is measured from it. */
  fixAt: 0,
  /** Fixes that put you somewhere on the trip you cannot have got to since the last one (a stray fix, or the line
   *  passing the same place twice): where (km into the trip), when the last of them was taken, how many in a row
   *  agree. Three that agree are believed (trackOnce()). */
  jump: null as { km: number; at: number; n: number } | null,
  /** When a step was last picked by hand. */
  userPickedAt: 0,
};

/** The search: its two fields and its list of results. */
export const searchState = {
  /** The field being searched in. */
  field: 'to' as SearchField,
  /** Where the trip starts: null = where you are, else a search result or a dropped pin ({ title, lngLat }). */
  tripStart: null as JourneyDest | null,
  results: [] as SearchResult[],
  /** "Restaurants" when the query names a kind of place: the nearest ones are listed. */
  placeCategory: null as string | null,
  /** The list shows all its results, not only the first few. */
  expanded: false,
  /** Neither stops nor addresses answered (no connection): the list holds our own places only, and says so. */
  partial: false,
  debounce: undefined as number | undefined,
  /** Bumped for every search: answers for an older one are dropped. */
  reqId: 0,
  /** { field, text }: what the list was last filled for. */
  last: null as FieldSearch | null,
  /** The category picked in the search (categories.ts): its events are the cards on the map, its places the list. */
  category: null as SearchCategory | null,
};

/** The place sheet (place-sheet.ts, loaded the first time a list of places or a place card opens): what the rest of
 *  the page needs to know of it without importing it. */
export const placeView = {
  /** How much of the map it covers: px from the bottom on a phone; on a wide screen it is a panel on the left. */
  covered: 0,
  /** Wide screen: it is the panel on the left. */
  side: false,
  /** Closes it (and the places' pins), set once it has loaded. */
  close: null as (() => void) | null,
  /** A place's card is open: its name, and planning the way there as its Directions button does (↱ beside the search
   *  does it, and says so: tripLabel() in trip-ends.ts). */
  directions: null as { to: string; go: () => void } | null,
};

/** The card open on the map. */
export const popup = {
  /** Bumped for every card opened: answers for an older one are dropped. */
  req: 0,
  /** The place (toilet, pharmacy…) whose card is open. */
  place: null as MapGroupKey | null,
};
