// The levels of the station the map is at. Which there are, which one is open and what is seen of it is decided and drawn by the engine (docs/map-engine.md, "Levels of a station");
// here it is told what the journey does there, and what it says goes to the picker (button.ts). Loaded once the map is at such a station (places.ts).
import { announce } from '../../announce.ts';
import { lengthKm } from '../../geo.ts';
import { rideLegs } from '../../engine-journey.ts';
import { platformKey } from '../../station-identity.ts';
import { showToast } from '../../toast.ts';
import { pauseFollowCam } from '../follow-cam.ts';
import { modeOf } from '../journey-steps.ts';
import { map, type Point } from '../map.ts';
import { PLATFORMS } from '../platform-store.ts';
import { addMapTap, openPlatform } from '../platforms.ts';
import { journey, tracking } from '../state.ts';
import { aboardNow, journeyProgress } from '../tracking.ts';
import { stopFollowing } from '../vehicle-follow.ts';
import * as button from './button.ts';
import { stations } from './places.ts';
import { nameOf, wordsIn, type Said } from './words.ts';

export interface Level {
  id: number;
  tag: string;
  name: Said;
}
export interface Shown {
  station: { key: string; name: string /** The uppermost first. */; floors: Level[] } | null;
  /** The level that is shown; null: the station as it is seen from outside. */
  level: number | null;
  /** The one the traveller is on. */
  here: number | null;
  byHand: boolean;
  /** Those whose levels could not be loaded. */
  none: string[];
}
let state: Shown = { station: null, level: null, here: null, byHand: false, none: [] },
  said = '',
  /** The station somebody chose in the list, until it is there. */
  sought: string | null = null,
  chosenAt = -Infinity,
  chosen = 0,
  started = false;
const told = new Set<(s: Shown) => void>();

export const levels = () => state;
/** Another station, another level, or another place of the traveller. */
export const onLevels = (fn: (s: Shown) => void) => (told.add(fn), () => void told.delete(fn));

function look() {
  const now = map.hit('levels.state', 0, 0);
  if (!now || now === said) return;
  const was = state;
  said = now;
  state = JSON.parse(now) as Shown;
  const { station, level, none } = state,
    floor = station?.floors.find((f) => f.id === level);
  if (floor && was.station?.key === station!.key && was.level !== level && performance.now() - chosenAt > 1000)
    announce([
      `Level ${floor.tag}`,
      ...wordsIn(nameOf(floor.name)).map((p) => (typeof p === 'string' ? p : { asIs: p.name })),
    ]);
  if (sought === station?.key) sought = null;
  else if (sought && none.includes(sought)) {
    seek(null);
    showToast('The levels of this station could not be loaded.');
  }
  told.forEach((fn) => fn(state));
}
function seek(key: string | null) {
  sought = key;
  button.openAt(key);
}
/** A level somebody tapped; null: the station from outside. */
export function choose(level: number | null) {
  if (!state.station) return;
  chosenAt = performance.now();
  // (`n`: the same one again is chosen again)
  map.update('levels.choice', JSON.stringify({ choice: { station: state.station.key, level, n: ++chosen } }));
}
/** Shows a station on the map, where its levels then are to be chosen. */
export async function goTo(key: string) {
  const p = (await stations()).find((x) => x.key === key);
  if (!p) return;
  // (the map stays where it is sent, and does not go back to the traveller or a vehicle)
  pauseFollowCam();
  stopFollowing();
  map.fly({ center: p.at, zoom: p.zoom });
  map.face.focus({ preventScroll: true });
  seek(key);
  said = '';
  look();
}

// The journey that is open

/** Another journey, and what was chosen by hand on the last one is over; the same one brought up to date stays what it is. */
const names = new WeakMap<object, string>();
function journeyName(): string {
  const { conn } = journey;
  if (!conn) return '';
  if (!names.has(conn))
    names.set(
      conn,
      rideLegs(conn)
        .map((l) => `${l.tripId}/${l.serviceDate}`)
        .join(' ') || `on foot at ${conn.dep}`,
    );
  return names.get(conn)!;
}
/** The lines of a walk, with the levels our own router has for them. */
function walkOf(i: number) {
  const st = journey.steps[i];
  if (!st || st.type === 'ride') return [];
  return (st.lines ?? []).map((line, k) => ({
    line,
    levels: st.walks?.[k]?.levels,
    of: st.walks?.[k]?.levelsOf,
  }));
}
/** What the traveller does, by the journey that is followed, or by the step of it that is looked at. */
function playNow() {
  const { steps } = journey;
  if (!steps.length || journey.list) return null;
  const followed = document.body.classList.contains('following'),
    place = followed ? journeyProgress() : null,
    i = place?.i ?? (journey.overview ? -1 : journey.step),
    st = steps[i];
  if (!st || (followed && !place)) return null;
  const step = `${i} of ${journeyName()}`;
  if (st.type !== 'ride') {
    const before = (st.walked ?? []).reduce((km, w) => km + lengthKm(w.coords), 0);
    return { step, followed, walk: walkOf(i), metres: Math.max(0, ((place?.kmIn || 0) - before) * 1000) };
  }
  const at = st.depAt?.ll ?? st.depLL;
  if (!at || (followed && aboardNow())) return null;
  const ride = { mode: modeOf(st.s.line.category), platform: st.depAt?.edge?.ref ?? '', at };
  return { step, followed, walk: walkOf(i - 1), ride };
}
const follow = () => {
  if (state.station) map.update('levels.play', JSON.stringify({ play: playNow() }));
};
/** A platform's sign opens its departures, as it does on the map from above. */
function tap({ x, y }: Point) {
  const hit = state.level !== null && map.hit('levels', x, y);
  if (!hit) return null;
  const { stop, platform } = JSON.parse(hit) as { stop: string; platform: string | null },
    i = platform ? (PLATFORMS.get(stop)?.edges.findIndex((e) => e.key === platformKey(platform)) ?? -1) : -1;
  return { d: 0, open: () => void openPlatform({ properties: { id: stop, i: i < 0 ? null : i } }) };
}

export function start() {
  if (started) return;
  started = true;
  button.start();
  addMapTap(tap);
  map.hear('drawn', look);
  onLevels(follow);
  setInterval(follow, 1000);
  // (somebody who goes on elsewhere does not wait for it any more)
  map.hear('starts', ({ hand }) => {
    if (sought && hand) seek(null);
  });
  look();
}
