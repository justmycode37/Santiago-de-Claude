// The head of Explore: what is good for today, and in the evening for tomorrow, each on a photo from edge to edge, one beside the other. While nothing is chosen, or
// where there is nothing at all, one photo of what the season is best for.
import { h, kBtn } from '../app/sheet.ts';
import { icon } from '../shell/icons.ts';
import type { Data } from './data.ts';
import type { Photo, Pick } from './photos.ts';
import { Card, fitName, Poster, photoArea, softEnd } from './poster.ts';
import type { Suggestion } from './rules.ts';
import type { Lack } from './store.ts';
const TURN_MS = 6000,
  SIZES = '100vw';
const still = () => matchMedia('(prefers-reduced-motion: reduce)').matches;
export interface CoverState {
  list: Suggestion[];
  picks: Map<string, Pick>;
  opening: Photo | null;
  data: Data;
  lack: Lack | null;
  isTodayOver: boolean;
  now: number;
  isShown: boolean;
}
export class Cover {
  readonly el: HTMLElement;
  onFront: (id: string | null) => void = () => {};
  private cards = new Map<string, Card>();
  private row = h('div', 'ex-row');
  private dots = h('div', 'ex-dots');
  private back = kBtn('ex-arrow back', 'Previous', () => this.by(-1), icon('back', 24));
  private next = kBtn('ex-arrow next', 'Next', () => this.by(1), icon('right', 24));
  private soft = softEnd();
  private lack = h('p');
  private title = h('strong', 'ex-name', 'Today');
  private emptyWords = h('div', 'ex-words', this.title, this.lack);
  private empty = new Poster(this.emptyWords);
  private emptyEl = h('div', 'ex-card large empty', this.empty.el, this.emptyWords);
  private front = 0;
  private turnTimer = 0;
  private hasTurned = false;
  private isTouched = false;
  private readonly open: (card: Card) => void;
  constructor(open: (card: Card) => void) {
    this.open = open;
    this.el = h(
      'header',
      'ex-cover',
      h('h1', 'sr-only', 'Explore'),
      photoArea(),
      this.row,
      this.soft,
      this.dots,
      this.back,
      this.next,
    );
    this.dots.setAttribute('aria-hidden', 'true');
    this.empty.onHaze = () => this.mark();
    this.row.addEventListener('scroll', () => this.scrolled(), { passive: true });
    for (const ev of ['pointerdown', 'wheel', 'keydown'] as const)
      this.el.addEventListener(
        ev,
        () => {
          this.isTouched = true;
          clearTimeout(this.turnTimer);
        },
        { passive: true },
      );
    this.row.addEventListener('keydown', (e) => {
      const by = e.key === 'ArrowRight' ? 1 : e.key === 'ArrowLeft' ? -1 : 0;
      if (!by) return;
      e.preventDefault();
      this.by(by)?.focus({ preventScroll: true });
    });
    new ResizeObserver(() => {
      this.go(this.front, false);
      this.cards.forEach((c) => fitName(c.el));
    }).observe(this.row);
  }
  private get list(): HTMLElement[] {
    return [...this.row.children] as HTMLElement[];
  }
  private go(i: number, isSoft = true): void {
    this.row.scrollTo({ left: i * this.row.clientWidth, behavior: isSoft && !still() ? 'smooth' : 'instant' });
  }
  by(n: number): HTMLElement | undefined {
    const i = Math.max(0, Math.min(this.list.length - 1, this.front + n));
    this.go(i);
    return this.list[i];
  }
  private scrolled(): void {
    const i = Math.round(this.row.scrollLeft / (this.row.clientWidth || 1));
    if (i !== this.front) (this.front = i), this.mark();
  }
  private mark(): void {
    const n = this.list.length,
      front = [...this.cards.values()].find((c) => c.el === this.list[this.front]);
    [...this.dots.children].forEach((d, k) => d.classList.toggle('on', k === this.front));
    this.back.hidden = n < 2 || this.front === 0;
    this.next.hidden = n < 2 || this.front >= n - 1;
    this.soft.style.setProperty('--haze', (front?.poster ?? this.empty).haze ?? 'var(--l-page)');
    this.onFront(front?.s.id ?? null);
  }
  draw(c: CoverState): void {
    const was = [...this.cards.values()].find((x) => x.el === this.list[this.front])?.s.id,
      ids = new Set(c.list.map((s) => s.id));
    for (const id of this.cards.keys()) if (!ids.has(id)) this.cards.delete(id);
    const els = c.list.map((s, i) => {
      const card = this.cards.get(s.id) ?? new Card('large', this.open);
      card.poster.onHaze = () => this.mark();
      this.cards.set(s.id, card);
      card.show(s, c.picks.get(s.id), c.data, c.now, { sizes: SIZES, isWide: true, isFirst: i === 0 });
      card.count.textContent = c.list.length > 1 ? `${i + 1} of ${c.list.length}` : '';
      return card.el as HTMLElement;
    });
    if (!els.length) {
      this.empty.show(c.opening, c.opening, { sizes: SIZES, isWide: true, isFirst: true });
      this.title.textContent = c.isTodayOver && c.lack !== 'ideas' ? 'Tomorrow' : 'Today';
      this.lack.textContent =
        c.lack === 'ideas'
          ? 'Nothing more near you today. The lists below have more.'
          : c.lack === 'photos'
            ? 'The ideas near you are further down.'
            : '';
      els.push(this.emptyEl);
    }
    if (els.length !== this.row.children.length || els.some((e, i) => e !== this.row.children[i])) {
      const had = document.activeElement;
      this.row.replaceChildren(...els);
      if (had instanceof HTMLElement && els.includes(had)) had.focus({ preventScroll: true });
      this.dots.replaceChildren(...(els.length > 1 ? els.map(() => h('i')) : []));
      // (where the one in front is no more, the first one is)
      this.front = Math.max(
        0,
        c.list.findIndex((s) => s.id === was),
      );
      this.go(this.front, false);
      els.forEach(fitName);
    }
    this.mark();
    this.turn(c);
  }
  /** Shows once that there is more: not after a touch, nor where moving things are in the way, and not while a card still waits for its answer. */
  private turn(c: CoverState): void {
    clearTimeout(this.turnTimer);
    if (
      !c.isShown ||
      this.isTouched ||
      this.hasTurned ||
      still() ||
      this.front !== 0 ||
      c.list.length < 2 ||
      c.list[0].isAsked ||
      c.list[1].isAsked
    )
      return;
    this.turnTimer = window.setTimeout(() => {
      this.hasTurned = true;
      this.go(1);
    }, TURN_MS);
  }
}
