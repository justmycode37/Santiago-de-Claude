// How the map is moved, in a few words at the top right: once in a lifetime, with the first touch, click or scroll on it. It goes by itself.
// With a mouse or trackpad the same words stand in the keyboard's overview too (keys.ts).
import { whenMap } from '../app/app-bridge.ts';
import { h, kBtn } from '../app/ui-bits.ts';
import { flagKey } from '../store.ts';
import { icon } from './icons.ts';
const SEEN = flagKey('look-map-hint'),
  STAYS_MS = 9000,
  GOES_MS = 300,
  root = document.documentElement;
const mapIsSeen = (d: { page?: string; size?: string; busy?: string }, hidden: boolean) =>
  !hidden && (d.page === 'map' || d.busy != null || (d.size === 'desktop' && d.page !== 'explore'));
type Way = [what: string, how: string];
/** What the hand does with a finger, on a Mac (its trackpad has no right button to hold), or with a mouse. */
export const waysFor = (by: 'touch' | 'mac' | 'mouse'): Way[] =>
  by === 'touch'
    ? [
        ['Move', 'One finger'],
        ['Zoom', 'Pinch'],
        ['Turn', 'Twist two fingers'],
        ['Tilt', 'Two fingers up'],
      ]
    : [
        ['Move', 'Drag'],
        ['Zoom', 'Scroll'],
        ['Turn', 'Scroll sideways'],
        ['Tilt', by === 'mac' ? 'Ctrl + drag' : 'Drag with the right button'],
      ];
export const pointerWays = () => waysFor(/^Mac/.test(navigator.platform) ? 'mac' : 'mouse');
export const waysList = (ways: Way[]) =>
  h('dl', 'look-ways', ...ways.map(([what, how]) => h('div', null, h('dt', null, what), h('dd', null, how))));
export function start(host: HTMLElement) {
  if (SEEN.get()) return;
  whenMap((m) => {
    if (SEEN.get()) return;
    const box = m.getCanvasContainer(),
      EVENTS = ['pointerdown', 'wheel'] as const;
    const first = (e: PointerEvent | WheelEvent) => {
      // (on a phone only over the map itself: beside a journey there is no room for it)
      if (!mapIsSeen(root.dataset, document.hidden) || (root.dataset.busy != null && root.dataset.size !== 'desktop'))
        return;
      for (const k of EVENTS) box.removeEventListener(k, first as EventListener);
      if (SEEN.get()) return; // (in another tab)
      SEEN.set(true);
      show(host, 'pointerType' in e && e.pointerType === 'touch' ? waysFor('touch') : pointerWays());
    };
    for (const k of EVENTS) box.addEventListener(k, first as EventListener, { passive: true });
  });
}
function show(host: HTMLElement, ways: Way[]) {
  let timer = 0;
  const go = () => {
      card.classList.add('gone');
      setTimeout(() => card.remove(), GOES_MS);
    },
    wait = () => {
      clearTimeout(timer);
      timer = window.setTimeout(go, STAYS_MS);
    };
  const card = h('div', 'look-hint look-glass', waysList(ways), kBtn('look-hint-x', 'Close', go, icon('close', 16)));
  card.setAttribute('role', 'note');
  card.addEventListener('pointerenter', () => clearTimeout(timer));
  card.addEventListener('pointerleave', wait);
  host.append(card);
  wait();
}
