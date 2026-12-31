// What a hand does with the map that its engine does not see (map-engine.ts has fingers, the mouse and the wheel): keys, a box drawn with Shift
// round what is wanted, and a long press, or the right button, on a place.
import { mk } from '../dom.ts';
import { LEAST_ZOOM, MOST_ZOOM, NO_ROOM, type MapEngine, type Point } from './map-engine.ts';

const STEP = 100,
  TURN = 15,
  TILT = 10,
  KEY_MS = 300,
  HOLD_MS = 550,
  SLOP = 10,
  MOST_PITCH = 60;
const inside = (map: MapEngine, e: { clientX: number; clientY: number }): Point => {
  const { left, top } = map.face.getBoundingClientRect();
  return { x: e.clientX - left, y: e.clientY - top };
};

/** Arrows move it, + and − zoom, and with Shift the arrows turn and tilt it (`turns`). */
export function keys(map: MapEngine, turns = true): void {
  map.face.addEventListener('keydown', (e) => {
    if (e.target !== map.face || e.altKey || e.ctrlKey || e.metaKey) return;
    const arrow = { ArrowLeft: [-1, 0], ArrowRight: [1, 0], ArrowUp: [0, -1], ArrowDown: [0, 1] }[e.key],
      nearer = e.key === '+' || e.key === '=' ? 1 : e.key === '-' || e.key === '_' ? -1 : 0;
    if (!arrow && !nearer) return;
    e.preventDefault();
    if (nearer) {
      const zoom = Math.min(MOST_ZOOM, Math.max(LEAST_ZOOM, Math.round(map.zoom) + nearer * (e.shiftKey ? 2 : 1)));
      return map.byHand(e, 'zooms', (who) => map.go({ zoom }, KEY_MS, who));
    }
    const [x, y] = arrow!;
    if (!e.shiftKey || !turns) map.byHand(e, 'drags', (who) => map.pan([x * STEP, y * STEP], KEY_MS, who));
    else if (x) map.byHand(e, 'turns', (who) => map.go({ bearing: map.bearing + x * TURN }, KEY_MS, who));
    else {
      const pitch = Math.min(MOST_PITCH, Math.max(0, map.pitch - y * TILT));
      map.byHand(e, 'tilts', (who) => map.go({ pitch }, KEY_MS, who));
    }
  });
}

/** With Shift and the mouse: what lies in the box then fills the map. */
export function box(map: MapEngine): void {
  map.face.addEventListener('pointerdown', (down) => {
    if (!down.shiftKey || down.button || down.pointerType !== 'mouse') return;
    down.preventDefault();
    const from = inside(map, down),
      drawn = mk('div', 'map-box'),
      ends = new AbortController(),
      { signal } = ends,
      end = () => (ends.abort(), drawn.remove());
    let to = from;
    const sides = () => [
      Math.min(from.x, to.x),
      Math.min(from.y, to.y),
      Math.max(from.x, to.x),
      Math.max(from.y, to.y),
    ];
    addEventListener(
      'pointermove',
      (e) => {
        to = inside(map, e);
        const [l, t, r, b] = sides();
        drawn.style.cssText = `left:${l}px;top:${t}px;width:${r - l}px;height:${b - t}px`;
        if (!drawn.isConnected) map.face.append(drawn);
      },
      { signal },
    );
    addEventListener(
      'pointerup',
      (e) => {
        end();
        const [l, t, r, b] = sides();
        if (r - l < 3 || b - t < 3) return;
        const corners = [l, r].flatMap((x) => [t, b].map((y) => map.place({ x, y }))),
          view = map.fitting(corners, { free: map.room, bearing: map.bearing });
        if (view) map.byHand(e, 'zooms', (who) => map.fly(view, undefined, who));
      },
      { signal },
    );
    addEventListener('keydown', (e) => e.key === 'Escape' && end(), { signal });
    addEventListener('pointercancel', end, { signal });
  });
}

/** A long press, or the right button. - `may`: whether the finger that is down may be one. `byFinger`: it is still down. */
export function holds(map: MapEngine, may: () => boolean, held: (at: LngLat, byFinger: boolean) => void): void {
  const { face } = map;
  let timer = 0,
    from: Point = { x: 0, y: 0 };
  const cancel = () => (clearTimeout(timer), void (timer = 0));
  // (the right button that turns the map is held down and moved; the system asks for a menu all the same, as it goes down or as it comes up)
  let pressed: Point | null = null,
    isDown = false,
    asked = false;
  const menu = (e: MouseEvent) => {
    const at = inside(map, e);
    if (!pressed || Math.hypot(at.x - pressed.x, at.y - pressed.y) <= SLOP) held(map.place(at), false);
  };
  face.addEventListener(
    'pointerdown',
    (e) => ([isDown, asked, pressed] = [e.button === 2, false, e.button === 2 ? inside(map, e) : null]),
    true,
  );
  face.addEventListener('pointerup', (e) => {
    isDown = false;
    if (asked) menu(e);
    asked = false;
  });
  face.addEventListener('contextmenu', (e) => {
    e.preventDefault();
    if (!e.isTrusted) return;
    if (isDown) asked = true;
    else menu(e);
  });
  const passive = { passive: true } as const;
  face.addEventListener(
    'touchstart',
    (e) => {
      cancel();
      if (e.touches.length !== 1 || e.target !== map.ground || !may()) return;
      from = inside(map, e.touches[0]);
      const at = map.place(from);
      timer = window.setTimeout(() => ((timer = 0), held(at, true)), HOLD_MS);
    },
    passive,
  );
  face.addEventListener(
    'touchmove',
    (e) => {
      if (!timer) return;
      const at = inside(map, e.touches[0]);
      if (e.touches.length !== 1 || Math.hypot(at.x - from.x, at.y - from.y) > SLOP) cancel();
    },
    passive,
  );
  for (const event of ['touchend', 'touchcancel'] as const) face.addEventListener(event, cancel, passive);
}
