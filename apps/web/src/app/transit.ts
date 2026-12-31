// The traveller's map: stops, pins, places and the route go to the engine as plain records, and it says what was tapped.
// How they look, what makes way for what and where a finger hits them is in engine/rust/crates/map/src/transit.
import { map, mapBox } from './map.ts';

export type TransitKind = 'stop' | 'call' | 'search' | 'place' | 'event' | 'endpoint' | 'change' | 'sign' | 'zoom';
export interface TransitHit {
  kind: TransitKind;
  id: string;
  at: LngLat;
  name: string;
  /** What a screen reader says. */
  spoken: string;
  /** Which of the stop's edges, as in its file; null: the stop itself. */
  edge: number | null;
  platform: string;
  movable: boolean;
  /** Points of the screen: 0 on the sign or its name. */
  distance: number;
  rect: [left: number, top: number, right: number, bottom: number];
}
interface Point {
  x: number;
  y: number;
}
export const transit = (key: string, value: unknown) =>
  map.update(`transit.${key}`, JSON.stringify({ [key]: value ?? null }));
export const transitHit = ({ x, y }: Point): TransitHit | null =>
  ((found) => (found ? (JSON.parse(found) as TransitHit) : null))(map.hit('transit', x, y));
/** What the last frame shows. */
const allShown = () => JSON.parse(map.hit('transit', -1, -1) ?? '[]') as TransitHit[];

/** Where the rides of the route lie open on the ground, not in a tunnel; null until the engine is there. */
export function openRides(): LngLat[][] | null {
  const told = map.hit('transit.rides', 0, 0);
  if (!told) return null;
  return (JSON.parse(told) as { lines: number[][] }).lines.map((l) =>
    Array.from({ length: l.length / 2 }, (_, i): LngLat => [l[2 * i], l[2 * i + 1]]),
  );
}

/** Whether the journey is looked at as a whole, so that the map steps back. */
export const isQuiet = () => map.hit('transit.quiet', 0, 0) === 'true';

/** Whose signs they are goes before the bar of their id (shapes.ts). */
export const signTaps = new Map<string, (id: string, hit: TransitHit) => void>();
/** What a tap opens, told by whoever sent the record. */
export const transitTaps: Partial<Record<TransitKind, (hit: TransitHit) => void>> = {
  sign: (hit) => {
    const bar = hit.id.indexOf('/');
    signTaps.get(hit.id.slice(0, bar))?.(hit.id.slice(bar + 1), hit);
  },
};

const stops = { open: '', platform: '', hidden: [] as string[] };
/** The open board's stop and platform, and the stops whose platforms stand open as a level of their station. */
export const showStops = (now: Partial<typeof stops>) => transit('stops', Object.assign(stops, now));

/** An end of the trip on the map, or a stop on its way. */
export interface EndPin {
  readonly at: LngLat | null;
  /** `spoken`: what a screen reader says of it. */
  show(at: LngLat | null | undefined, spoken?: string): void;
}
const ends = new Map<string, { at: LngLat | null; spoken: string; moved?: (to: LngLat) => void }>();
const sendEnds = () =>
  transit(
    'endpoints',
    [...ends].flatMap(([id, { at, spoken, moved }]) => (at ? [{ id, at, spoken, movable: !!moved }] : [])),
  );
/** `moved`: it can be dragged, and says where it was let go; false: it goes back. */
export function endPin(id: string): EndPin {
  const pin = { at: null as LngLat | null, spoken: '' };
  ends.set(id, pin);
  return {
    get at() {
      return pin.at;
    },
    show(at, spoken = '') {
      if (!at && !pin.at) return;
      Object.assign(pin, { at: at ?? null, spoken });
      sendEnds();
    },
  };
}
export function onEndMoved(id: string, moved: (to: LngLat) => void) {
  ends.get(id)!.moved = moved;
  sendEnds();
}

const SLOP = 3;
let held: { id: string; pointer: number; from: Point; grip: Point; at: LngLat | null } | null = null;
/** A finger is on a pin that can be moved: no long press on the map. */
export const holdsPin = () => !!held;

function listen(grabbed: () => void) {
  const box = map.face,
    isMap = (e: Event) => e.target === map.ground;
  const pointOf = (e: PointerEvent): Point =>
    ((r) => ({ x: e.clientX - r.left, y: e.clientY - r.top }))(box.getBoundingClientRect());
  const cursor = (name: string) => box.style.cursor !== name && (box.style.cursor = name);
  const end = (e: PointerEvent, cancelled: boolean) => {
    const h = held;
    if (h?.pointer !== e.pointerId) return;
    held = null;
    transit('drag', null);
    if (h.at && !cancelled) ends.get(h.id)?.moved?.(h.at);
  };
  // (before the map's own listeners: a finger that holds a pin does not move the map)
  for (const [event, fn] of [
    [
      'pointerdown',
      (e) => {
        if (held) return void (held.pointer !== e.pointerId && end({ pointerId: held.pointer } as PointerEvent, true));
        if (e.button || e.ctrlKey || !isMap(e)) return;
        const from = pointOf(e),
          hit = transitHit(from);
        if (!hit?.movable) return;
        e.stopPropagation();
        box.setPointerCapture(e.pointerId);
        const tip = map.spot(hit.at);
        held = { id: hit.id, pointer: e.pointerId, from, grip: { x: tip.x - from.x, y: tip.y - from.y }, at: null };
      },
    ],
    [
      'pointermove',
      (e) => {
        const p = pointOf(e);
        if (held?.pointer !== e.pointerId) {
          if (e.pointerType === 'mouse' && !e.buttons && isMap(e)) cursor(transitHit(p) ? 'pointer' : '');
          return;
        }
        e.stopPropagation();
        if (!held.at && Math.hypot(p.x - held.from.x, p.y - held.from.y) <= SLOP) return;
        if (!held.at) grabbed();
        held.at = map.place({ x: p.x + held.grip.x, y: p.y + held.grip.y });
        transit('drag', { id: held.id, at: held.at });
      },
    ],
    ['pointerup', (e) => end(e, false)],
    ['pointercancel', (e) => end(e, true)],
  ] as [string, (e: PointerEvent) => void][])
    box.addEventListener(event, fn as EventListener, true);
}

/** What the map shows, for a screen reader: something over each mark that is there. The keyboard stops at the places looked for. */
const spoken = Object.assign(document.createElement('div'), { className: 'map-spoken' });
let speaking = 0;
export function speakPins() {
  cancelAnimationFrame(speaking);
  // (the engine draws in this frame: what it shows is known in the next)
  speaking = requestAnimationFrame(
    () =>
      (speaking = requestAnimationFrame(() => {
        const old = new Map([...spoken.children].map((b) => [(b as HTMLElement).dataset.id!, b as HTMLElement]));
        const now = allShown()
          .filter((h) => h.spoken)
          .map((hit) => {
            const key = [hit.kind, hit.id, hit.edge ?? hit.platform, hit.at].join(),
              open = transitTaps[hit.kind as TransitKind],
              b =
                old.get(key) ??
                (open
                  ? Object.assign(document.createElement('button'), { type: 'button', className: 'place-pin' })
                  : Object.assign(document.createElement('div'), { className: 'place-pin', role: 'img' })),
              [left, top, right, bottom] = hit.rect;
            // (a ride's first stop and its board are two of one key)
            old.delete(key);
            b.dataset.id = key;
            b.tabIndex = hit.kind === 'search' ? 0 : -1;
            b.setAttribute('aria-label', hit.spoken);
            b.onclick = () => open?.(hit);
            b.style.cssText = `left:${left}px;top:${top}px;width:${right - left}px;height:${bottom - top}px`;
            return b;
          });
        if (old.size || now.some((b, i) => spoken.children[i] !== b)) spoken.replaceChildren(...now);
      })),
  );
}

/** The credits and the clock lie over the map, and what an add-on puts there: it writes no names under them. */
type Box = [left: number, top: number, right: number, bottom: number];
const feet = [...document.querySelectorAll<HTMLElement>('.map-foot > *')],
  covers = new Map<string, () => Box[]>();
let avoided = '[]',
  still: Box[] = [];
/** `boxes`: where in the view something of the owner's lies now that moves with the map; null: nothing any more. */
export function keepNamesClear(owner: string, boxes: (() => Box[]) | null) {
  if (boxes) covers.set(owner, boxes);
  else if (!covers.delete(owner)) return;
  sendAvoided();
}
function sendAvoided() {
  const boxes = [...still, ...[...covers.values()].flatMap((of) => of())],
    now = JSON.stringify(boxes);
  if (now !== avoided) transit('avoid', { boxes });
  avoided = now;
}
function avoid() {
  const { left, top } = map.face.getBoundingClientRect();
  still = feet.flatMap((el) => {
    const r = el.getBoundingClientRect();
    return r.width && el.checkVisibility?.({ opacityProperty: true, visibilityProperty: true }) !== false
      ? [[r.left - left, r.top - top, r.right - left, r.bottom - top] as Box]
      : [];
  });
  sendAvoided();
}

export function start(grabbed: () => void) {
  mapBox.append(spoken);
  listen(grabbed);
  map.hear('rests', speakPins);
  for (const event of ['rests', 'resized', 'whole'] as const) map.hear(event, avoid);
  map.hear('moves', () => covers.size && sendAvoided());
  // (they go once they were read, and with the page that is open)
  for (const el of feet) el.addEventListener('transitionend', avoid);
  new MutationObserver(avoid).observe(document.documentElement, { attributes: true });
  new MutationObserver(avoid).observe(document.body, { attributes: true, attributeFilter: ['class'] });
}
