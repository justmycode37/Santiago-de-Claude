// The map goes along with your own dot, and turned the way you face, as on the phones (#locateBtn). A step of the journey that is followed has a
// camera of its own (follow-cam.ts), and so has a vehicle (vehicle-follow.ts).
import { angDiff, onCompass, sensorNeedsAsking } from '../compass.ts';
import { currentSize, onPage } from '../shell/pages.ts';
import { askForCompass, headingFor, hereNow, isOutside, onFix, userMarker } from './location.ts';
import { follow as goAlong, letGo, map } from './map.ts';
import { mapPadding } from './pill.ts';
import { vehicleFollowing } from './vehicle-follow.ts';

/** `place`: as the map is turned. `facing`: the way you face is up. */
export type Mode = 'off' | 'place' | 'facing';
const OURS = { hereFollow: true },
  /** Fixes come about once a second: until the next one, the map is on its way to this one. */
  STEP = 1000,
  /** A compass is never still: degrees that do not turn the map. */
  STILL = 2,
  /** What a compass that was just allowed has to say something: ms. */
  WAKES = 2000;
const LABEL: Record<Mode, string> = {
  off: 'Show my location',
  place: 'Turn the map the way I face',
  facing: 'Turn the map north up',
};
const S = {
  mode: 'off' as Mode,
  // (on the way to you it is not hurried)
  comes: false,
  northUp: false,
  waitsUntil: 0,
  at: null as LngLat | null,
  arrives: 0,
  bearing: null as number | null,
  frame: 0,
};
let button: HTMLElement | undefined;

export const hereFollowing = (): Mode => S.mode;
function show(mode: Mode) {
  S.mode = mode;
  if (mode !== 'facing') S.bearing = null;
  document.body.classList.toggle('following-here', mode !== 'off'); // (the position is asked for more often)
  button?.classList.toggle('on', mode !== 'off');
  button?.classList.toggle('facing', mode === 'facing');
  say();
}
/** The compass has said something, may do so once it is allowed, or you are under way. */
const canTurn = () => !!headingFor(false) || sensorNeedsAsking('orientation');
const say = () => button?.setAttribute('aria-label', LABEL[S.mode === 'place' && !canTurn() ? 'off' : S.mode]);
function step() {
  S.frame = 0;
  if (S.mode === 'off' || S.comes || document.hidden) return;
  if (isOutside() || !hereNow()) return stop();
  const at = userMarker.getLngLat().toArray() as LngLat,
    now = performance.now(),
    heading = S.mode === 'facing' ? headingFor(false) : null,
    turns = !!heading && (S.bearing == null || Math.abs(angDiff(S.bearing, heading.deg)) > STILL),
    moves = !S.at || at.some((x, i) => x !== S.at![i]);
  if (!moves && !turns && !S.northUp) return;
  if (moves) [S.at, S.arrives] = [at, now + STEP];
  if (turns) S.bearing = heading!.deg;
  goAlong(
    {
      center: at,
      bearing: S.bearing ?? (S.northUp ? 0 : undefined),
      padding: mapPadding(),
      seconds: Math.max(S.arrives - now, 300) / 1000,
    },
    OURS,
  );
  // (said again with every fix until it is up, or that would stop it on the way)
  if (Math.abs(map.getBearing()) < 0.5) S.northUp = false;
}
const soon = () => void (S.mode !== 'off' && (S.frame ||= requestAnimationFrame(step)));

/** From wherever the map is to you, and along with you. */
export function begin(at: LngLat) {
  Object.assign(S, { comes: true, northUp: false, at: null, bearing: null });
  show('place');
  map.flyTo({ center: at, zoom: Math.max(map.getZoom(), 16), padding: mapPadding(), speed: 1.4 }, OURS);
}
/** The way you face up, and north again. On a computer, which cannot know it, back to you. */
export async function turn() {
  if (S.mode === 'facing') {
    S.northUp = true;
    show('place');
    return soon();
  }
  const at = hereNow();
  if (!canTurn()) return void (at && begin(at));
  if (!headingFor(false)) {
    S.waitsUntil = Infinity;
    const may = await askForCompass(true);
    S.waitsUntil = may ? performance.now() + WAKES : 0;
    if (!headingFor(false)) return; // (`heard`)
  }
  face();
}
function face() {
  S.waitsUntil = 0;
  if (S.mode !== 'place') return;
  S.northUp = false;
  show('facing');
  soon();
}
function heard() {
  if (S.waitsUntil > performance.now() && headingFor(false)) face();
  else if (S.mode === 'facing') soon();
  else if (S.mode === 'place') say();
}
export function stop() {
  if (S.mode === 'off') return;
  cancelAnimationFrame(S.frame);
  Object.assign(S, { comes: false, northUp: false, waitsUntil: 0, frame: 0 });
  show('off');
  if (!vehicleFollowing()) letGo();
}

export function start(locate: HTMLElement) {
  button = locate;
  onFix(soon);
  onCompass(heard);
  let resizedAt = -1;
  type Moved = { originalEvent?: Event; hereFollow?: boolean; vehicleFollow?: boolean };
  const several = (e: Event) => 'touches' in e && (e as TouchEvent).touches.length > 1;
  for (const [ev, fn] of [
    // (fingers that zoom or tilt it only hold it up: the engine goes back to you by itself)
    ['dragstart', (e: Moved) => e.originalEvent && !several(e.originalEvent) && stop()],
    ['rotatestart', (e: Moved) => e.originalEvent && stop()],
    ['moveend', () => S.comes && ((S.comes = false), soon())],
    ['resize', () => ((resizedAt = performance.now()), (S.at = null), soon())],
    [
      'movestart',
      (e: Moved) => {
        // (`vehicleFollow` is also said by the map that settles in 3D: map13-camera.ts)
        if (S.mode === 'off' || e.originalEvent || e.hereFollow || (e.vehicleFollow && !vehicleFollowing())) return;
        const at = performance.now();
        setTimeout(() => resizedAt < at && stop(), 0);
      },
    ],
  ] as const)
    map.on(ev as never, fn as never);
  onPage((page) => page !== 'map' && currentSize() !== 'desktop' && stop());
  document.addEventListener('visibilitychange', () => !document.hidden && ((S.at = null), soon()));
}
