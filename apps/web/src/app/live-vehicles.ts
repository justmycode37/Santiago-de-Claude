// What the map's engine is told for the live vehicles (docs/map-engine.md, "The vehicles"): that somebody sees the map, what is open and which trips
// are followed. When they are asked for, which are shown and where each is, it decides. Here is the card of one that is tapped.
import { Card } from '../map-engine/marks.ts';
import type { LiveTold, Within } from '../map-engine/map-engine.ts';
import { mk } from '../dom.ts';
import { map } from './map.ts';
import { addMapTap, platformPopup } from './platforms.ts';
import { isRide, lineLabel, lineVars, type JourneyRideStep, type LineLike } from './journey-steps.ts';
import { cap, compassWord, levelShort, nounOf, platformOf, platformWord, splitPlatform } from './line-ui.ts';
import { h, kBadge, kBtn, kSeen, nameSpan } from './sheet.ts';
import { journey, popup } from './state.ts';
import { KANTE } from '../engine.ts';
import { ll, type StopCall, type Trip, type Vehicle } from '../kante-api.ts';
import { KANTE_LIVE } from '../live.ts';
import { SETTINGS } from '../settings.ts';
import { popupLayer } from '../layers.ts';
import { CLOCK, engineNow, nowMs } from '../now.ts';
import { hasWords, loadWords, readVehicle, tripWords } from '../told.ts';
import { lookIs13 } from '../shell/look.ts';
import { isCovered } from './map13-pace.ts';
import { isDear } from './map-keep.ts';
import { tripKey } from '../own.ts';

export { cap, compassWord, levelShort, nounOf, platformOf, platformWord, splitPlatform };
export const badge = (j: LineLike) => lineVars(mk('span', 'j-badge', lineLabel(j)), j);

/** One the map knows. `stale`: no answer has had it for a while; `length`: in metres. */
export interface Known {
  vehicle: Vehicle;
  stale: boolean;
  at: LngLat;
  length: number;
}
export function vehicleOf(key: string): Known | null {
  const told = hasWords() && map.hit(`vehicles.${key}`, 0, 0);
  if (!told) return null;
  const { vehicle, at, ...more } = JSON.parse(told) as Omit<Known, 'at' | 'vehicle'> & {
    vehicle: string;
    at: number[];
  };
  return { ...more, vehicle: readVehicle(vehicle), at: [at[1], at[0]] };
}
/** Those of the only line that is shown; null: nothing is known of them yet. */
export function vehiclesOfLine(): Vehicle[] | null {
  const told = hasWords() && map.hit('vehicles.line', 0, 0),
    { answered, vehicles } = told ? (JSON.parse(told) as { answered: boolean; vehicles: string[] }) : {};
  return answered ? vehicles!.map(readVehicle) : null;
}

const words = new WeakMap<Trip, string>();
const wordsOf = (trip: Trip) => words.get(trip) ?? words.set(trip, tripWords(trip)).get(trip)!;
/** Where a ride goes through; none: nobody knows where its stops are. */
function boxOf(stops: readonly StopCall[]): Within[] {
  const at = stops.flatMap((c) => (c.quay?.pos ? [ll(c.quay.pos)] : [])),
    [xs, ys] = [0, 1].map((i) => at.map((p) => p[i]));
  return at.length ? [[Math.min(...ys), Math.min(...xs), Math.max(...ys), Math.max(...xs)]] : [];
}
/** The rides of the journey that is open, the one under way or next first. */
function trips(): LiveTold['trips'] {
  if (!journey.dest || !journey.conn) return null;
  const now = nowMs(),
    steps = journey.steps.filter((st): st is JourneyRideStep => st.type === 'ride'),
    rides = journey.conn.parts.filter(isRide),
    next = Math.max(
      0,
      rides.findIndex((ride) => (steps.find((st) => st.s === ride)?.t1 ?? 0) > now),
    );
  return {
    ids: rides.flatMap((ride) => ride.legs.map(tripKey)),
    ways: [...rides.slice(next), ...rides.slice(0, next)].flatMap((ride) => boxOf(ride.stops)),
  };
}
/** The trip that is followed without a journey (vehicle-follow.ts). */
let followed: Trip | null = null;
export function tellTrip(trip: Trip | null) {
  if (trip === followed) return;
  followed = trip;
  vehUpdate();
}
function told(): string[] {
  const rides = (journey.dest && journey.conn?.parts.filter(isRide)) || [],
    all = [...rides.flatMap((ride) => ride.live.map((leg) => leg.trip)), followed].filter((trip) => !!trip);
  if (hasWords()) return [...new Set(all)].map(wordsOf);
  if (all.length) void loadWords().then(vehUpdate, () => {});
  return [];
}
const contrast = matchMedia('(prefers-contrast: more)');
function seen(): LiveTold['seen'] {
  const isHidden = document.hidden || !KANTE.available();
  return isHidden || (lookIs13() && isCovered(document.documentElement.dataset)) ? 'no' : 'yes';
}
/** Something has happened that the map goes by. */
export function vehUpdate() {
  map.tellLive({
    on: SETTINGS.prefs().liveVehicles !== false,
    seen: seen(),
    trips: trips(),
    told: told(),
    strong: contrast.matches,
    dear: isDear(),
  });
}
/** Only the vehicles of this line are shown. */
export const vehLine = (line: { key: string; box: KanteBbox } | null) =>
  map.tellLive({
    line: line && { key: line.key, box: [line.box[1], line.box[0], line.box[3], line.box[2]] },
  });

// ---- The card of one

let follow: ((v: Vehicle) => void) | null = null;
export const onFollowVehicle = (fn: (v: Vehicle) => void) => {
  follow = fn;
};
const card = new Card('pf-pop vh-pop', 12);
popupLayer(card, 'vehicle-popup');
// (before platforms.ts opens another for the same tap)
map.hear('tap', () => card.remove());
/** The one whose card is open: its badge has room first, and says where it goes. */
let open: string | null = null;
function setOpen(key: string | null) {
  open = key;
  map.tellLive({ open });
}
card.hear('close', () => setOpen(null));

function cardOf({ vehicle: v, stale }: Known) {
  const line = KANTE_LIVE.journeyLike(v.line, v.headsign),
    info = KANTE_LIVE.liveInfoOf(v),
    measured = !stale && KANTE_LIVE.vehicleLeftMeasured(v),
    paused = { text: 'Live updates paused' },
    how = stale
      ? paused
      : KANTE_LIVE.liveText(info, {
          basis: v.basis,
          from: measured ? 'its last stop' : null,
          leftS: measured ? Math.max(0, engineNow() - v.dep) : null,
        }),
    status = stale ? paused : KANTE_LIVE.liveText(info, { basis: v.basis }, false),
    detail = h('p', 'vh-how', how.text);
  detail.dataset.devOnly = '';
  return h(
    'div',
    null,
    h(
      'div',
      'pf-head',
      kBadge(line),
      h('span', 'pf-name', h('b', null, `to ${v.headsign}`), h('small', null, 'Next stop: ', nameSpan(v.nextStop))),
    ),
    v.extra ? h('p', 'pf-note vh-extra', 'Extra journey, not in the timetable') : null,
    detail,
    status.text ? h('p', 'vh-how rider-only', status.text) : null,
    follow
      ? kBtn(
          'vh-follow',
          null,
          () => {
            card.remove();
            follow!(v);
          },
          kSeen('Follow'),
          h('span', 'sr-only', `Follow ${lineLabel(line)} to `, nameSpan(v.headsign)),
        )
      : null,
  );
}

export function start() {
  addMapTap(({ x, y }) => {
    const hits = JSON.parse(map.hit('vehicles', x, y) || '[]') as { id: string; distance: number }[];
    for (const { id, distance } of hits) {
      const known = vehicleOf(id);
      if (!known) continue;
      return {
        d: distance,
        open: () => {
          popup.req++;
          platformPopup.remove();
          card.show(map, known.at, cardOf(known));
          setOpen(id);
        },
      };
    }
    return null;
  });
  map.hear('vehicles', () => open && !vehicleOf(open) && card.remove());
  new MutationObserver(vehUpdate).observe(document.documentElement, {
    attributes: true,
    attributeFilter: ['data-page', 'data-size', 'data-busy'],
  });
  document.addEventListener('visibilitychange', vehUpdate);
  addEventListener('online', vehUpdate);
  addEventListener('offline', vehUpdate);
  (navigator as { connection?: EventTarget }).connection?.addEventListener?.('change', vehUpdate);
  contrast.addEventListener?.('change', vehUpdate);
  let era = CLOCK.era();
  CLOCK.onChange(() => era !== (era = CLOCK.era()) && map.beginAnew());
  vehUpdate();
}
