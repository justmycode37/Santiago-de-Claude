// Shared mutable page state accessed across app modules (DOM-free for offline tests).
import type { SearchCategory } from './categories.ts';
import type { Journey, JourneyOptions } from '../engine-journey.ts';
import type { MapGroupKey } from '../map-layers.ts';
import type { JourneyStep } from './journey-steps.ts';
import type { FieldSearch, SearchResult, TripField } from './search.ts';
import type { JourneyFocus } from './sheet.ts';
import type { JourneyQuery } from './time-picker.ts';
import type { SharedJourney, SharedOptions } from '../shared-journey.ts';
import type { TrackState } from './tracking.ts';

export interface JourneyDest {
  title: string;
  subtitle?: string;
  lngLat: LngLat;
  origin?: string;
  kanteId?: string;
  own?: JourneyDest;
}

export interface JourneyOrigin { ll: LngLat; label: string; you?: boolean; query?: JourneyQuery; own?: JourneyOrigin }

export const ownEnds = (dest: JourneyDest, origin: JourneyOrigin | null) =>
  ({ to: dest.own || dest, origin: origin?.query ? origin.own || null : origin });

export function planOrigin(prev: JourneyOrigin | null, start: JourneyDest | null, you: LngLat | null, centre: () => LngLat): JourneyOrigin {
  if (start) return { ll: start.lngLat, label: start.title };
  if (you) return { ll: you, label: 'Your location', you: true };
  return prev || { ll: centre(), label: 'Map centre' };
}

export const sameOrigin = (a: JourneyOrigin | null, b: JourneyOrigin | null) =>
  a === b || (!!a && !!b && (a.you || b.you ? !!a.you && !!b.you : a.ll[0] === b.ll[0] && a.ll[1] === b.ll[1]));

export type JourneyTab = 'pt' | 'walk';
export type JourneyMoreDir = 'earlier' | 'later';

export const journey = {
  step: 0,
  steps: [] as JourneyStep[],
  req: 0,
  conn: null as Journey | null,
  from: 'Your location',
  origin: null as JourneyOrigin | null,
  dest: null as JourneyDest | null,
  shared: null as SharedJourney | null,
  sharedBySender: null as SharedOptions | null,
  query: { mode: 'dep', date: '', time: '' } as JourneyQuery,
  options: null as JourneyOptions | null,
  list: false,
  tab: 'pt' as JourneyTab,
  more: null as JourneyMoreDir | null,
  progressTimer: null as number | null,
  liveTimer: null as number | null,
  overview: true,
  routeKey: '',
  platKey: '',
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
  geoVersion: 1,
  track: null as TrackState | null,
  arrivedAt: null as JourneyStep[] | null,
  autoStep: 0,
  fixAt: 0,
  jump: null as { km: number; at: number; n: number } | null,
  userPickedAt: 0,
};

export const searchState = {
  field: 'to' as TripField,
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

export const popup = {
  req: 0,
  place: null as MapGroupKey | null,
};
