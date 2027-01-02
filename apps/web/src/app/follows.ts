// Who the map goes along with: the trip that is followed, a vehicle, or the traveller. The engine decides it, and how (docs/map-engine.md, "Along with
// somebody"). It is told here where they are and which way their phone points, and what it follows is shown on the button that leads to them (#locateBtn).
import { compassNow, onCompass, sensorNeedsAsking } from '../compass.ts';
import { lookIs13 } from '../shell/look.ts';
import { currentSize, onPage } from '../shell/pages.ts';
import { askForCompass, hereNow, isOutside, onFix, onForgotten, takenFix, userLngLat } from './location.ts';
import { FOLLOWS, LIES, map, type Room } from './map.ts';
import { lngLat } from '../geo.ts';
import { lastView } from './follow.ts';
import { mapCover } from './map-cover.ts';

/** What a compass that was just allowed has to say something: ms. */
const WAKES = 2000,
  LABEL = ['Show my location', 'Turn the map the way I face', 'Turn the map north up'];
const northBtn = document.getElementById('northBtn')!;
let button: HTMLElement | undefined,
  waitsUntil = 0,
  frame = 0,
  /** What lay over the map before it went along with somebody, and what was said since. */
  was: [Room, Room] | null = null;

const is = (...any: number[]) => any.includes(map.follows);
export const followsTrip = () => is(FOLLOWS.trip, FOLLOWS.start);
export const followsHere = () => is(FOLLOWS.here, FOLLOWS.facing);
/** It goes along with nobody any more, and stays where it is. */
export const letGo = () => map.follows !== FOLLOWS.nothing && map.goAlong({ follow: { who: 'nobody' } });
export const northUp = () => map.go({ bearing: 0, pitch: LIES }, 500);

function tellHere() {
  const fix = takenFix(),
    // (on the trip that is followed they are on its way)
    dot = lastView()?.dot,
    here =
      hereNow() && !isOutside() && fix
        ? { at: (dot ?? lngLat(userLngLat!)) as [number, number], acc: fix.acc, speed: fix.speed }
        : null;
  map.goAlong({ here });
}
function tellCompass() {
  const c = compassNow();
  map.goAlong({ compass: c && { deg: Math.round(c.deg * 2) / 2, spread: Math.round(c.spread) } });
}
/** What lies over the map counts while it goes along; then it is as before, unless something else has come. */
function cover() {
  const now = map.room;
  if (map.follows && map.follows !== FOLLOWS.away) {
    map.cover(mapCover());
    was = [was?.[0] ?? now, map.room];
  } else if (was) {
    if (JSON.stringify(was[1]) === JSON.stringify(now) && !document.body.classList.contains('journey-mode'))
      map.cover(was[0]);
    was = null;
  }
}
/** (once in a frame, after the dot has moved) */
const soon = () => void (frame ||= requestAnimationFrame(() => ((frame = 0), followsHere() && tellHere())));

/** The compass has said something, or may do so once it is allowed. */
const canTurn = () => !!compassNow() || sensorNeedsAsking('orientation');
function show() {
  const here = followsHere() ? map.follows : 0;
  button?.classList.toggle('on', here > 0);
  button?.classList.toggle('facing', here === FOLLOWS.facing);
  button?.setAttribute('aria-label', LABEL[here === FOLLOWS.here && !canTurn() ? 0 : here]);
}
function showNorth() {
  const turned = Math.abs(map.bearing) > 0.5 || (!lookIs13() && map.pitch > 0.5); // (the new look's map lies tilted by itself)
  if (turned && northBtn.hidden && map.moves) return;
  northBtn.hidden = !turned || followsTrip();
  if (!northBtn.hidden) northBtn.querySelector('svg')!.style.transform = `rotate(${-map.bearing}deg)`;
}

/** The button was pressed, and it is known where they are. */
export async function press() {
  if (map.follows === FOLLOWS.here) {
    // (on a computer, which cannot know which way they face, back to them)
    if (!canTurn()) return void map.goAlong({ follow: { who: 'here' } });
    if (!compassNow()) {
      waitsUntil = Infinity;
      waitsUntil = (await askForCompass(true)) ? performance.now() + WAKES : 0;
      if (!compassNow()) return; // (`heard`)
    }
  }
  turn();
}
function turn() {
  waitsUntil = 0;
  tellHere();
  tellCompass();
  map.goAlong('press');
}
function heard() {
  if (waitsUntil > performance.now() && compassNow() && map.follows === FOLLOWS.here) turn();
  else if (is(FOLLOWS.facing) || followsTrip()) tellCompass();
  else if (map.follows === FOLLOWS.here) show();
}

export function start(locate: HTMLElement) {
  button = locate;
  onFix(soon);
  onForgotten(soon);
  onCompass(heard);
  map.hear('follows', () => {
    const { classList } = document.body;
    classList.toggle('following-position', followsTrip());
    classList.toggle('following-here', followsHere()); // (the position is asked for more often)
    if (!map.follows) waitsUntil = 0;
    cover();
    show();
    showNorth();
    heard();
  });
  map.hear('resized', cover);
  map.hear('moves', showNorth);
  map.hear('rests', showNorth);
  northBtn.addEventListener('click', () => {
    if (map.follows === FOLLOWS.facing) return map.goAlong({ follow: { who: 'here' } });
    if (!lookIs13()) map.tilt(false);
    northUp();
  });
  onPage((page) => (page !== 'map' && currentSize() !== 'desktop' ? followsHere() && letGo() : cover()));
  document.addEventListener('visibilitychange', () => !document.hidden && (soon(), heard()));
}
