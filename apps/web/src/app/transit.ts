// The traveller's map: stops, pins, places and the route go to the engine as plain records, and it says what was tapped.
// How they look, what makes way for what and where a finger hits them is in engine/rust/crates/map/src/transit.
import { engine, map } from './map.ts';

export type TransitKind = 'stop' | 'call' | 'search' | 'place' | 'event' | 'endpoint' | 'zoom';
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
  engine.update(`transit.${key}`, JSON.stringify({ [key]: value ?? null }));
export const transitHit = ({ x, y }: Point): TransitHit | null =>
  ((found) => (found ? (JSON.parse(found) as TransitHit) : null))(engine.hit('transit', x, y));
/** What the last frame shows. */
const allShown = () => JSON.parse(engine.hit('transit', -1, -1) ?? '[]') as TransitHit[];

/** Where the rides of the route lie open on the ground, not in a tunnel; null until the engine is there. */
export function openRides(): LngLat[][] | null {
  const told = engine.hit('transit.rides', 0, 0);
  if (!told) return null;
  return (JSON.parse(told) as { lines: number[][] }).lines.map((l) =>
    Array.from({ length: l.length / 2 }, (_, i): LngLat => [l[2 * i], l[2 * i + 1]]),
  );
}

/** What a tap opens, told by whoever sent the record. */
export const transitTaps: Partial<Record<TransitKind, (hit: TransitHit) => void>> = {};

const stops = { open: '', platform: '', hidden: [] as string[] };
/** The open board's stop and platform, and the stops whose platforms stand open as a level of their station. */
export const showStops = (now: Partial<typeof stops>) => transit('stops', Object.assign(stops, now));

/** An end of the trip on the map, or a stop on its way. */
export interface EndPin {
  readonly at: LngLat | null;
  show(at: LngLat | null | undefined): void;
}
const ends = new Map<string, { at: LngLat | null; moved?: (to: LngLat) => void }>();
const sendEnds = () =>
  transit(
    'endpoints',
    [...ends].flatMap(([id, { at, moved }]) => (at ? [{ id, at, movable: !!moved }] : [])),
  );
/** `moved`: it can be dragged, and says where it was let go; false: it goes back. */
export function endPin(id: string): EndPin {
  const pin = { at: null as LngLat | null };
  ends.set(id, pin);
  return {
    get at() {
      return pin.at;
    },
    show(at) {
      if (!at && !pin.at) return;
      pin.at = at ?? null;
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
  const box = map.getCanvasContainer(),
    canvas = map.getCanvas();
  const pointOf = (e: PointerEvent): Point =>
    ((r) => ({ x: e.clientX - r.left, y: e.clientY - r.top }))(canvas.getBoundingClientRect());
  const cursor = (name: string) => canvas.style.cursor !== name && (canvas.style.cursor = name);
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
        if (e.button || e.ctrlKey || e.target !== canvas) return;
        const from = pointOf(e),
          hit = transitHit(from);
        if (hit?.kind === 'search') transit('press', hit.id);
        if (!hit?.movable) return;
        e.stopPropagation();
        canvas.setPointerCapture(e.pointerId);
        const tip = map.project(hit.at);
        held = { id: hit.id, pointer: e.pointerId, from, grip: { x: tip.x - from.x, y: tip.y - from.y }, at: null };
      },
    ],
    [
      'pointermove',
      (e) => {
        const p = pointOf(e);
        if (held?.pointer !== e.pointerId) {
          if (e.pointerType === 'mouse' && !e.buttons && e.target === canvas) cursor(transitHit(p) ? 'pointer' : '');
          return;
        }
        e.stopPropagation();
        if (!held.at && Math.hypot(p.x - held.from.x, p.y - held.from.y) <= SLOP) return;
        if (!held.at) grabbed();
        held.at = map.unproject([p.x + held.grip.x, p.y + held.grip.y]).toArray() as LngLat;
        transit('drag', { id: held.id, at: held.at });
      },
    ],
    ['pointerup', (e) => (transit('press', null), end(e, false))],
    ['pointercancel', (e) => (transit('press', null), end(e, true))],
  ] as [string, (e: PointerEvent) => void][])
    box.addEventListener(event, fn as EventListener, true);
}

/** The places looked for, for a keyboard and a screen reader: a button over each one that is on the map. */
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
          .filter((h) => h.kind === 'search')
          .map((hit) => {
            const b =
                old.get(hit.id) ??
                Object.assign(document.createElement('button'), { type: 'button', className: 'place-pin' }),
              [left, top, right, bottom] = hit.rect;
            b.dataset.id = hit.id;
            b.setAttribute('aria-label', hit.spoken);
            b.onclick = () => transitTaps.search?.(hit);
            b.style.cssText = `left:${left}px;top:${top}px;width:${right - left}px;height:${bottom - top}px`;
            return b;
          });
        if (now.length !== old.size || now.some((b) => b.parentNode !== spoken)) spoken.replaceChildren(...now);
      })),
  );
}

export function start(grabbed: () => void) {
  map.getContainer().append(spoken);
  listen(grabbed);
  map.on('moveend', speakPins);
}
