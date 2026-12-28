import { ll } from '../kante-api.ts';
import { distM, sameEnds } from '../geo.ts';
import { fold, wordsOf } from '../search-history.ts';
import { viasOf, type JourneyVia } from '../shared-journey.ts';
import { stopName, viaStep, type JourneyStep } from './journey-steps.ts';
import type { JourneyDest } from './state.ts';

// Where a journey changes, starts or ends at a via anyway, the via is said on that stop's own row, never in one beside it
// (ViaHost.swift of the iPhone app does the same).

/** What the timetable and the maps call a town's main station, beside the town's name: "Zürich HB", "Bern, Bahnhof", "Genève, gare Cornavin". */
const STATION = new Set([
  'bahnhof',
  'hauptbahnhof',
  'hb',
  'hbf',
  'bhf',
  'bf',
  'bahnhofplatz',
  'bahnhofquai',
  'station',
  'gare',
  'stazione',
  'staziun',
  'sbb',
  'cff',
  'ffs',
  'sbbcffffs',
  'cornavin',
  'centrale',
]);
const SMALL = new Set(['main', 'de', 'la', 'du', 'di']);
/** The most a station's own stops are apart: its platforms, the forecourt, the trams beside it. */
const STATION_M = 300;
type End = Pick<JourneyDest, 'title' | 'lngLat' | 'kanteId'>;
// ("Zürich, Sihlquai/HB": the side of the station the stop is on)
const core = (title: string) =>
  [...new Set(wordsOf(title.replace(/[^\s,/]+\/(?=HB\b)/, '')))]
    .filter((w) => !STATION.has(w) && !SMALL.has(w))
    .sort()
    .join(' ');
const isStop = (e: End) => !!e.kanteId?.startsWith('st:') || wordsOf(e.title).some((w) => STATION.has(w)); // (a town or a café beside the tracks is none)
/** The same stop, or another of the same station: "Bern" and "Bern, Bahnhof", but not "Bern, Bärenplatz". */
export const sameStation = (a: End, b: End) =>
  sameEnds(a, b) ||
  (isStop(a) && isStop(b) && distM(a.lngLat, b.lngLat) < STATION_M && core(a.title) === core(b.title));
/** The names of a trip's places in order, none that comes right after itself. */
export const placeNames = (places: End[]) =>
  places.filter((p, i) => !i || !sameStation(places[i - 1], p)).map((p) => p.title);

/** Whose row says the via: the start, the destination, or where the ride of step `i` is boarded or left. */
export type ViaHost = 'start' | 'end' | `board ${number}` | `alight ${number}`;
/** null where the via has a row of its own (reached on foot) or the ride goes through it. */
export function viaHost(steps: JourneyStep[], via: JourneyVia, origin = '', dest = ''): ViaHost | null {
  const at = viaStep(steps, via.kanteId, viasOf(via).length),
    st = at && steps[at.i];
  if (!st) return null;
  const stops: [ViaHost, End][] = [];
  const add = (i: number, side: 'board' | 'alight') => {
    const x = steps[i],
      c = x?.type === 'ride' ? (side === 'board' ? x.s.from : x.s.to) : null;
    if (c?.quay)
      stops.push([`${side} ${i}`, { title: stopName(c), lngLat: ll(c.quay.pos), kanteId: c.quay.stationId }]);
  };
  if (st.type === 'change') add(at.i - 1, 'alight'), add(at.i + 1, 'board');
  else if (st.type === 'ride') {
    if (at.k === 0) add(at.i, 'board');
    else if (at.k === st.s.stops.length - 1) add(at.i, 'alight');
  } else {
    // the walks to it and on from it: the rides right before and after them
    add(at.walk === 'from' && steps[at.i - 1]?.via === 'to' ? at.i - 2 : at.i - 1, 'alight');
    add(at.walk === 'to' && steps[at.i + 1]?.via === 'from' ? at.i + 2 : at.i + 1, 'board');
  }
  const here =
    stops.find(([, e]) => via.kanteId?.startsWith('st:') && e.kanteId === via.kanteId) ??
    stops.find(([, e]) => sameStation(e, via));
  if (here) return here[0];
  if (!at.walk) return null; // (the ends are known by their names only)
  const name = fold(via.title);
  if (!at.i && fold(origin) === name) return 'start';
  return fold(dest) === name &&
    steps.slice(at.i).some((x) => x.type === 'walk' && x.final) &&
    steps.slice(at.i).every((x) => x.type !== 'ride')
    ? 'end'
    : null;
}
