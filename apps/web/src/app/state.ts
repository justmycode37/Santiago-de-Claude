// Shared mutable page state accessed across app modules (DOM-free for offline tests).
import type { SearchCategory } from './categories.ts';
import type { Journey, JourneyOptions, JourneyRide } from '../engine-journey.ts';
import type { MapGroupKey } from '../map-layers.ts';
import type { JourneyStep } from './journey-steps.ts';
import type { FieldSearch, SearchField, SearchResult } from './search.ts';
import type { JourneyFocus } from './sheet.ts';
import type { JourneyQuery } from './trip-ends.ts';
import type { JourneyDest, JourneyVia, SharedJourney } from '../shared-journey.ts';
import type { TrackState } from './tracking.ts';

export type { JourneyDest, JourneyVia };
export const homeView = { returning: false };

/** `at`: when you were there, with `you`. */
export interface JourneyOrigin {
  ll: LngLat;
  label: string;
  you?: boolean;
  at?: number;
  query?: JourneyQuery;
  own?: JourneyOrigin;
}
/** A friend's journey whose rides the trip joins from another start (src/join-trip.ts); `asking` until that start is picked. */
export interface JoinTarget {
  friend: Journey;
  paths: LngLat[][];
  back: SharedJourney;
  query: JourneyQuery;
  shared: boolean;
  asking: boolean;
  all: boolean;
}
export type JourneyTab = 'pt' | 'walk';
export type JourneyMoreDir = 'earlier' | 'later';

/** How old a position may be and still count as where you are, when no newer one comes. */
export const YOU_MS = 15 * 60000;
export const ownEnds = (dest: JourneyDest, origin: JourneyOrigin | null) => ({
  to: dest.own || dest,
  origin: origin?.query ? origin.own || null : origin,
});
export const planOrigin = (
  prev: JourneyOrigin | null,
  start: JourneyDest | null,
  you: LngLat | null,
  centre: () => LngLat,
  at = Date.now(),
): JourneyOrigin =>
  start
    ? { ll: start.lngLat, label: start.title }
    : you
      ? { ll: you, label: 'Your location', you: true, at }
      : prev || { ll: centre(), label: 'Map centre' };
/** A start to plan from again; null for a "Your location" by now too old to be where you are. */
export const keptOrigin = (o: JourneyOrigin | null) => (o?.you && Date.now() - (o.at ?? 0) >= YOU_MS ? null : o);
export const sameOrigin = (a: JourneyOrigin | null, b: JourneyOrigin | null) =>
  a === b || (!!a && !!b && (a.you || b.you ? !!a.you && !!b.you : a.ll[0] === b.ll[0] && a.ll[1] === b.ll[1]));

export const journey = {
  step: 0,
  steps: [] as JourneyStep[],
  req: 0,
  conn: null as Journey | null,
  from: 'Your location',
  origin: null as JourneyOrigin | null,
  dest: null as JourneyDest | null,
  via: null as JourneyVia | null,
  shared: null as SharedJourney | null,
  query: { mode: 'dep', date: '', time: '' } as JourneyQuery,
  options: null as JourneyOptions | null,
  join: null as JoinTarget | null,
  list: false,
  tab: 'pt' as JourneyTab,
  more: null as JourneyMoreDir | null,
  progressTimer: null as number | null,
  liveTimer: null as number | null,
  overview: true,
  routeKey: '',
};
export const sheet = {
  msg: '',
  retry: false,
  focus: null as JourneyFocus | null,
  y: 0,
  headKey: '',
  s3Step: null as JourneyStep | null,
};
export const tracking = {
  viaAsk: 0,
  geoVersion: 1,
  track: null as TrackState | null,
  arrivedAt: null as JourneyStep[] | null,
  /** The last position good enough to tell on the trip of these steps; `astray`: it had you off the way, or your ride gone without you. Only here, never stored. */
  sure: null as { steps: JourneyStep[]; ll: LngLat; acc: number; t: number; astray: boolean } | null,
  autoStep: 0,
  fixAt: 0,
  jump: null as { km: number; at: number; n: number } | null,
  userPickedAt: 0,
  /** The ride they have got off, by the vehicle's place and theirs, and the one they have to get off now (own-ride.ts). */
  gotOff: null as JourneyRide | null,
  getOff: null as JourneyRide | null,
  /** How often that has been said: said anew it buzzes and speaks again. */
  getOffNo: 0,
  hooks: {
    destCoord: null as (() => LngLat | null) | null,
    gpsPlace: null as (() => { p: { i: number; kmIn: number } | null }) | null,
    journeyProgress: null as (() => { i: number; kmIn: number; walkedKmIn?: number } | null) | null,
  },
};
export const searchState = {
  field: 'to' as SearchField,
  tripStart: null as JourneyDest | null,
  results: [] as SearchResult[],
  placeCategory: null as string | null,
  expanded: false,
  partial: false,
  debounce: undefined as number | undefined,
  reqId: 0,
  last: null as FieldSearch | null,
  category: null as SearchCategory | null,
};
export const placeView = {
  covered: 0,
  side: false,
  close: null as (() => void) | null,
  directions: null as { to: string; go: () => void } | null,
};
export const popup = { req: 0, place: null as MapGroupKey | null };
