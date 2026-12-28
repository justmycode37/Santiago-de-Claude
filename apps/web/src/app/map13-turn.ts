// The trackpad in the new look (?look=13): two fingers sideways turn the map round its middle, up and down zoom as ever (MapLibre's own scroll zoom takes no notice of sideways).
// One movement does one of the two: a hand never moves quite straight, and a map that zooms a little while it turns is hard to hold.
/** Degrees for a pixel: the near side of the map goes with the fingers, half a turn is about one long swipe. */
export const TURN = 0.25;
const PAUSE_MS = 180,
  CLEAR_PX = 4,
  OTHER = 3;
type Wheel = Pick<WheelEvent, 'deltaX' | 'deltaY' | 'deltaMode' | 'ctrlKey' | 'metaKey' | 'timeStamp'>;
/** What a movement of the fingers is for, from its first few pixels until it rests; `of(e)`: degrees to turn by, or null for everything else (zoom; two fingers apart, which comes with ctrlKey). */
export function swipes() {
  let last = -Infinity,
    x = 0,
    y = 0,
    is: 'turn' | 'zoom' | null = null;
  return (e: Wheel): number | null => {
    if (e.ctrlKey || e.metaKey || e.deltaMode !== 0) return null;
    if (e.timeStamp - last > PAUSE_MS) [x, y, is] = [0, 0, null];
    last = e.timeStamp;
    const dx = Math.abs(e.deltaX),
      dy = Math.abs(e.deltaY);
    // (a new swipe may begin while the one before still runs out)
    if (is && (is === 'turn' ? dy > OTHER * dx && dy > 2 * CLEAR_PX : dx > OTHER * dy && dx > 2 * CLEAR_PX))
      [x, y, is] = [0, 0, null];
    [x, y] = [x + dx, y + dy];
    if (!is && x + y >= CLEAR_PX) is = x > y ? 'turn' : 'zoom';
    return (is ?? (dx > dy ? 'turn' : 'zoom')) === 'turn' ? -e.deltaX * TURN : null;
  };
}
interface Turned {
  getCanvasContainer(): HTMLElement;
  getBearing(): number;
  easeTo(o: object, data?: object): unknown;
}
export function start(map: Turned, calm: () => boolean) {
  const of = swipes();
  let to = 0,
    until = 0;
  map.getCanvasContainer().addEventListener(
    'wheel',
    (e) => {
      const by = of(e);
      if (by === null) return;
      // (neither MapLibre's zoom nor the browser's way back, which is the same movement)
      e.preventDefault();
      e.stopPropagation();
      if (!by) return;
      const now = performance.now(),
        duration = calm() ? 0 : 140;
      to = (now < until ? to : map.getBearing()) + by;
      until = now + duration;
      map.easeTo({ bearing: to, duration, easing: (t: number) => t * (2 - t), easeId: 'swipe' }, { originalEvent: e });
    },
    { capture: true, passive: false },
  );
}
