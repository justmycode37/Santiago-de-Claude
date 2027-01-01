// What the page itself has on the map (map-engine.ts): an element at a place, and a card that belongs to one.
import { mk } from '../dom.ts';
import type { MapEngine, Point } from './map-engine.ts';

/** On the map they lie on, each is put where its place is, in every frame that moves it. */
abstract class Placed {
  readonly element: HTMLElement;
  protected map: MapEngine | undefined;
  protected spot: LngLat = [0, 0];
  private off: (() => void)[] = [];
  protected constructor(element: HTMLElement) {
    this.element = element;
  }
  get at(): LngLat {
    return this.spot;
  }
  get isOn(): boolean {
    return !!this.map;
  }
  /** Where it was on the map it stays. */
  move(to: LngLat): this {
    this.spot = to;
    this.lay();
    return this;
  }
  protected on(map: MapEngine, host: HTMLElement): void {
    if (this.map === map) return this.lay();
    this.drop();
    this.map = map;
    host.append(this.element);
    this.off = (['moves', 'resized'] as const).map((e) => map.hear(e, () => this.lay()));
    this.lay();
  }
  protected drop(): boolean {
    const was = !!this.map;
    this.off.splice(0).forEach((fn) => fn());
    this.map = undefined;
    this.element.remove();
    return was;
  }
  private lay(): void {
    if (!this.map) return;
    const p = this.map.spot(this.spot),
      isSeen = Number.isFinite(p.x) && Number.isFinite(p.y);
    this.element.style.visibility = isSeen ? '' : 'hidden'; // (it is behind the eye)
    if (isSeen) this.element.style.transform = this.lies(p, this.map);
  }
  protected abstract lies(p: Point, map: MapEngine): string;
}

/** An element whose middle, or foot, is at a place. */
export class Mark extends Placed {
  private readonly foot: string;
  private readonly up: number;
  /** @param up px over its place */
  constructor(element: HTMLElement, by: 'middle' | 'foot' = 'middle', up = 0) {
    element.classList.add('map-mark');
    super(element);
    this.foot = by === 'foot' ? '-100%' : '-50%';
    this.up = up;
  }
  show(map: MapEngine, at: LngLat = this.spot): this {
    this.spot = at;
    this.on(map, map.face);
    return this;
  }
  remove(): void {
    this.drop();
  }
  protected lies({ x, y }: Point): string {
    return `translate(-50%, ${this.foot}) translate(${x}px, ${y - this.up}px)`;
  }
}

/** A card over its place, or on that side of it where it has room. */
export class Card extends Placed {
  private readonly away: number;
  private readonly inner = mk('div', 'map-card-in');
  private readonly ears = { open: new Set<() => void>(), close: new Set<() => void>() };
  /** @param away px between it and its place */
  constructor(cls: string, away: number) {
    super(mk('div', `map-card ${cls}`));
    this.element.append(this.inner);
    this.away = away;
  }
  hear(event: 'open' | 'close', fn: () => void): () => void {
    this.ears[event].add(fn);
    return () => void this.ears[event].delete(fn);
  }
  private tell(event: 'open' | 'close'): void {
    [...this.ears[event]].forEach((fn) => fn());
  }
  /** (one that is open closes first: whoever opened it hears of it) */
  show(map: MapEngine, at: LngLat, content: Node): this {
    this.remove();
    this.spot = at;
    this.inner.replaceChildren(content);
    this.on(map, map.face.parentElement!);
    this.tell('open');
    this.inner
      .querySelector<HTMLElement>(
        'a[href], button:not([disabled]), input:not([disabled]), [tabindex]:not([tabindex="-1"])',
      )
      ?.focus({ preventScroll: true });
    return this;
  }
  remove(): void {
    if (this.drop()) this.tell('close');
  }
  protected lies({ x, y }: Point, map: MapEngine): string {
    const { offsetWidth: w, offsetHeight: h } = this.element,
      // (over it if that fits, else below, else wherever there is more)
      isOver = y - h >= 0 || y > map.height / 2,
      left = x < w / 2 ? '0%' : x > map.width - w / 2 ? '-100%' : '-50%';
    return `translate(${left}, ${isOver ? '-100%' : '0%'}) translate(${x}px, ${y + (isOver ? -this.away : this.away)}px)`;
  }
}
