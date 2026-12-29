// On from Explore into the rest of the app: the journey that was promised, the ski area or the hike on the map, the place, the event; and the engine's answers.
import { recoverWatch } from '../app/location.ts';
import { map } from '../app/map.ts';
import { openPlaceResult, showDestinationJourney, startHere } from '../app/trip-ends.ts';
import { modeOf, type LineMode } from '../app/journey-steps.ts';
import { KANTE } from '../engine.ts';
import { KanteJourney, runs, type Journey } from '../engine-journey.ts';
import type { EventFeature } from '../extensions/events/index.ts';
import { EXTENSIONS } from '../extensions/runtime.ts';
import { LAYERS } from '../layers.ts';
import { load } from '../lazy.ts';
import { nowMs } from '../now.ts';
import { publicPoint } from '../public-points.ts';
import { SETTINGS } from '../settings.ts';
import { fromSwiss, swissDate, swissHm } from '../swiss-time.ts';
import { showToast } from '../toast.ts';
import { showEvents } from '../shell/menu.ts';
import { go } from '../shell/pages.ts';
import type { Data, Trip } from './data.ts';
import {
  askTravel,
  directions,
  keyOf,
  type Happening,
  type Kind,
  type Plan,
  type Suggestion,
  type When,
} from './rules.ts';
import type { Ask } from './store.ts';
import { placeKind } from './words.ts';
/** The add-on behind a kind; day trips are always there. */
export const ADDON: Record<Exclude<Kind, 'trip'>, string> = {
  event: 'events',
  ski: 'ski',
  bike: 'mtb',
  hike: 'hiking',
};
const query = (q: When) =>
  q.at === null
    ? { mode: 'dep' as const, date: '', time: '' }
    : { mode: q.arrive ? ('arr' as const) : ('dep' as const), date: swissDate(q.at), time: swissHm(q.at) };
/** What one rides the longest; null: on foot all the way. */
function longest(j: Journey): LineMode | null {
  let most = -Infinity,
    by: LineMode | null = null;
  for (const p of j.parts)
    if (p.type === 'ride')
      ((s) => {
        if (s > most) [most, by] = [s, modeOf(p.line.category)];
      })((p.to.aimedArr ?? p.to.arr ?? 0) - (p.from.aimedDep ?? p.from.dep ?? 0));
  return by;
}
const planOf = (j: Journey): Plan => ({
  minutes: Math.round((j.t1 - j.t0) / 60_000),
  departure: j.t0,
  arrival: j.t1,
  by: longest(j),
  runs: runs(j),
});
export const ask: Ask = (to, from, at) =>
  askTravel(at, nowMs(), async (q) => {
    const o = await KanteJourney.plans(from, { lngLat: to.at }, query(q));
    return o && planOf(o.best);
  });
/** The engine does not take this question (a place it does not reach); anything else is a bad connection. */
export const isRefused = (e: unknown) => KANTE.failure(e) === 'refused';

export const eventsOn = () => EXTENSIONS.isOn('events');
/** Those of the add-on "Events for you", as its settings choose them. */
export async function happenings(): Promise<Happening[]> {
  const m = await load(import.meta.url, () => import('../extensions/events/index.ts'));
  return m.visibleEvents().map(happening);
}
function happening({ geometry, properties: p }: EventFeature): Happening {
  const { date, time } = p.start ?? {},
    start = date && time ? fromSwiss(date, time) : NaN,
    m = /· \d{1,2}:\d{2}\s*[–-]\s*(\d{1,2}):(\d{2})(?: Uhr)?$/.exec(p.when);
  const same = m && date ? fromSwiss(date, `${m[1].padStart(2, '0')}:${m[2]}`) : NaN,
    end = same > start ? same : same + 864e5;
  return {
    id: p.id,
    title: p.title,
    at: geometry.coordinates,
    venue: p.venue,
    tags: p.tags,
    start: Number.isFinite(start) ? start : null,
    end: Number.isFinite(end) ? end : null,
    areaOnly: !!p.areaOnly,
  };
}
/** (it is free and part of the app: who wants to go skiing need not get anything first) */
export async function ready(id: string): Promise<boolean> {
  if (EXTENSIONS.isOn(id)) return true;
  try {
    const known = EXTENSIONS.get(id);
    await (known?.installed ? EXTENSIONS.setEnabled(id, true) : EXTENSIONS.install(id));
  } catch (e) {
    console.warn(e);
  }
  if (!EXTENSIONS.isOn(id)) showToast('That could not be loaded. Check the connection and try again.');
  return EXTENSIONS.isOn(id);
}
export const openEvents = async () => {
  if (await ready('events')) showEvents();
};
interface Box {
  id: string;
  b: [number, number, number, number];
}
/** The area over the map, where its lifts and runs can be tapped. */
export async function openArea(sport: 'ski' | 'mtb', id: string, door: LngLat | null): Promise<void> {
  if (!(await ready(sport))) return;
  const box = await fetch(new URL(`${sport}/areas.json`, document.baseURI))
    .then((r) => r.json() as Promise<Box[]>)
    .then(
      (l) => l.find((a) => a.id === id)?.b,
      () => undefined,
    );
  go('map');
  if (box)
    map.fitBounds(
      [
        [box[0], box[1]],
        [box[2], box[3]],
      ],
      { padding: { top: 90, bottom: 170, left: map.getPadding().left ? 0 : 24, right: 24 }, maxZoom: 14 },
      { sport, sportArea: id },
    );
  else if (door) map.easeTo({ center: door, zoom: 13 });
}
export const openHike = async (id: string) => {
  if (await ready('hiking')) LAYERS.openAddress('#hike/' + encodeURIComponent('s:' + id));
};
/** The add-on's own page for a day in that area, which finds its times itself; `day`: for another day than today. */
export const openSkiDay = async (id: string, day: number | null) => {
  if (await ready('ski'))
    LAYERS.openAddress(`#skiday/${encodeURIComponent(id)}${day === null ? '' : '/' + swissDate(day)}`);
};
const openEvent = async (id: string) => {
  if (await ready('events')) LAYERS.openAddress('#event/' + encodeURIComponent(id));
};
export const openTrip = (t: Trip) =>
  openPlaceResult({
    title: t.name,
    subtitle: t.town,
    kind: 'other',
    origin: 'place',
    lngLat: publicPoint(t.at),
    category: placeKind(t.kind),
    info: Object.fromEntries(
      Object.entries({ openingHours: t.hours, website: t.website, wheelchair: t.wheelchair }).filter(([, v]) => v),
    ),
  });
/** Everything there is on what was suggested. */
export function openMore(s: Suggestion, data: Data): void {
  const key = keyOf(s),
    trip = data.trips.find((t) => t.id === key);
  if (s.kind === 'event') void openEvent(key);
  else if (s.kind === 'hike') void openHike(key);
  else if (s.kind === 'trip') trip && openTrip(trip);
  else void openArea(s.kind === 'ski' ? 'ski' : 'mtb', key, s.at);
}
export function plan(s: Suggestion, data: Data): void {
  const hike = s.kind === 'hike' ? data.hikes.find((h) => h.id === keyOf(s)) : undefined;
  if (!startHere()) return;
  showDestinationJourney({ title: hike?.from ?? s.name, lngLat: publicPoint(s.at) }, false, undefined, {
    query: query(directions(s, nowMs())),
  });
}
export const locate = () => recoverWatch();
export const settingsWord = () =>
  ((p) => JSON.stringify([p.stepFree, p.wheelchair, p.fewerStairs, p.noEscalators, p.walkKmh, p.lessOutside]))(
    SETTINGS.prefs(),
  );
