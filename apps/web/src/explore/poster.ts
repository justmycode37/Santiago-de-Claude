// A photo that fills its place with its focus in sight, and white words on it. Behind them, and only there, it sinks into a deep colour of its own (shade.ts), as far as
// white needs on this very part of it. Until it is there, and without one, the place has the photo's own colour.
import { h, kBtn } from '../app/sheet.ts';
import { LANGUAGE } from '../storage-names.ts';
import { textKey } from '../store.ts';
import type { Data } from './data.ts';
import { isExample, SHELF, sourcesOf, type Photo, type Pick } from './photos.ts';
import type { Suggestion } from './rules.ts';
import {
  crop,
  css,
  hazeOf,
  hueOf,
  luminance,
  ofHex,
  pixelsIn,
  shadeFor,
  step,
  STRONG,
  times,
  WORDS,
  type Ground,
  type Rgb,
} from './shade.ts';
import { symbolOf, toneOf } from './symbols.ts';
import { kicker, lineOf, nameOf, noteOf, plainText, promise, type Line } from './words.ts';
const KEY = textKey(LANGUAGE);
export const language = () => window.APP_LANG?.code ?? KEY.get() ?? 'en';
export const nodes = (line: Line) =>
  line.map((p) =>
    typeof p === 'string' ? document.createTextNode(p) : Object.assign(h('span', null, p.name), { translate: false }),
  );
export const named = <T extends HTMLElement>(el: T) => Object.assign(el, { translate: false });
/** Told when a photo could not be had: the page chooses anew. */
export const LOST = { on: () => {} };
/** `height`: how far down what one is to see comes to lie, 0…1; `kind`: of the place, whose symbol and colour stand there without a photo. */
export interface PosterOptions {
  sizes: string;
  isWide?: boolean;
  isFirst?: boolean;
  height?: number;
  kind?: string;
}
const SIDE = 96;
/** The photo in few pixels; null: the browser does not let one read it. */
function groundOf(img: HTMLImageElement): Ground | null {
  const f = SIDE / Math.max(img.naturalWidth, img.naturalHeight, 1),
    width = Math.max(1, Math.round(img.naturalWidth * f)),
    height = Math.max(1, Math.round(img.naturalHeight * f));
  const c = Object.assign(document.createElement('canvas'), { width, height }).getContext('2d', {
    willReadFrequently: true,
  });
  try {
    c!.drawImage(img, 0, 0, width, height);
    const b = c!.getImageData(0, 0, width, height).data;
    return {
      width,
      height,
      pixels: Array.from(
        { length: width * height },
        (_, i) => [b[i * 4] / 255, b[i * 4 + 1] / 255, b[i * 4 + 2] / 255] as Rgb,
      ),
    };
  } catch {
    return null;
  }
}
export class Poster {
  readonly el = h('div', 'ex-photo');
  /** The colour it goes over into the page in. */
  haze: string | null = null;
  onHaze: () => void = () => {};
  private shown: string | null = null;
  private readonly words: HTMLElement;
  private seen: { ground: Ground | null; ratio: number; focus: [number, number]; height: number } | null = null;
  /** `words`: what stands on it, at its foot, or at its head where they are a tile's name. */
  constructor(words: HTMLElement) {
    this.words = words;
    const sizes = new ResizeObserver(() => this.tint());
    sizes.observe(this.el);
    sizes.observe(words, { box: 'border-box' });
  }
  show(photo: Photo | null, tone: Photo | null, o: PosterOptions): void {
    const name = photo?.name ?? null,
      own = ofHex((photo ?? tone)?.tone ?? (o.kind ? toneOf(o.kind) : '#4d5c66')),
      plain = times(own, shadeFor([own], asked()) ?? [1, 1, 1]);
    this.el.style.setProperty('--plain', css(plain));
    this.el.style.setProperty('--plain-foot', css(plain.map((v) => v * 0.62) as Rgb));
    if (name === this.shown && (photo || this.el.dataset.kind === (o.kind ?? ''))) return;
    const isChange = this.shown !== null;
    this.shown = name;
    if (!photo)
      return (
        (this.seen = null),
        this.tint(),
        (this.el.dataset.kind = o.kind ?? ''),
        this.el.replaceChildren(...(o.kind ? [symbolOf(o.kind)] : []))
      );
    delete this.el.dataset.kind;
    const { sources, src, isRemote } = sourcesOf(photo, !!o.isWide),
      img = Object.assign(h('img'), {
        alt: '',
        decoding: 'async',
        loading: o.isFirst ? 'eager' : 'lazy',
        draggable: false,
      });
    if (o.isFirst) img.fetchPriority = 'high';
    // (without cookies, and so that its light may be read)
    img.crossOrigin = 'anonymous';
    if (isRemote || o.isWide) img.referrerPolicy = 'no-referrer';
    const picture = h(
        'picture',
        null,
        sources.map((s) => Object.assign(h('source'), { sizes: o.sizes, ...s })),
        img,
      ),
      old = [...this.el.children];
    let isBare = false;
    img.addEventListener('load', () => {
      const isWhole =
        !isRemote && (img.currentSrc.includes('-wide-') || new URL(img.currentSrc).origin !== location.origin);
      this.seen = {
        ground: groundOf(img),
        ratio: img.naturalWidth / img.naturalHeight,
        focus: isWhole ? (photo.wide ?? photo.focus) : photo.focus,
        height: o.height ?? 0.5,
      };
      const { ratio, focus, height } = this.seen;
      for (const [k, v] of Object.entries({ ratio, x: focus[0], y: focus[1], to: height }))
        img.style.setProperty('--' + k, String(v));
      this.tint();
      picture.classList.add('there');
      setTimeout(() => old.forEach((e) => e.remove()), 800);
    });
    img.addEventListener('error', () => {
      if (!img.isConnected) return;
      // (its wide one is on Commons: without that, its own files)
      if (!isRemote && !isBare)
        return (
          (isBare = true),
          void picture.querySelectorAll('source').forEach((s) => s.srcset.startsWith('https') && s.remove()),
          void (img.src = src)
        );
      picture.remove();
      if (this.shown === name) this.shown = null;
      SHELF.missing.add(photo.name);
      SHELF.doubtful.add(photo.name);
      LOST.on();
    });
    if (isChange) picture.classList.add('next');
    img.src = src;
    this.el.append(picture);
  }
  /** The shade under its words, as they stand on it now. */
  tint(): void {
    const { words, seen, el } = this,
      width = el.clientWidth,
      height = el.clientHeight,
      high = words.offsetHeight;
    let shade: Rgb | null = null,
      haze: string | null = null;
    if (seen && width && height && high) {
      const isTop = words.matches('.ex-tile-name'),
        hasEnd = !!el.closest('.ex-cover, .ex-hero'),
        end = hasEnd ? parseFloat(getComputedStyle(words).paddingBottom) * 0.85 : 0;
      if (seen.ground) {
        const lies = crop(seen.ratio, seen.focus, { width, height }, seen.height),
          { ground } = seen,
          wide = words.offsetWidth;
        shade = shadeFor(
          pixelsIn(
            ground,
            lies,
            isTop
              ? { x: 0, y: 0, width: wide, height: high }
              : { x: 0, y: height - high, width: wide, height: high - end },
          ),
          asked(),
        );
        if (hasEnd) haze = css(hazeOf(hueOf(pixelsIn(ground, lies, { x: 0, y: height - end, width, height: end }))));
      } else shade = step(0.62, 0.58);
    }
    words.style.setProperty('--shade', css(shade ?? [1, 1, 1]));
    // (on a desktop the sidebar's words stand on it too: as deep as the lightest part of it needs)
    let beside: Rgb | null = null;
    if (
      seen?.ground &&
      el.closest('.ex-cover, .ex-hero') &&
      document.documentElement.matches('[data-size="desktop"][data-sidebar="open"]')
    ) {
      const lies = crop(seen.ratio, seen.focus, { width, height }, seen.height),
        part = Math.max(1, height - high) / 4;
      for (let i = 0; i < 4; i++) {
        const own = shadeFor(pixelsIn(seen.ground, lies, { x: 0, y: i * part, width: 200, height: part }), asked());
        if (own && (!beside || luminance(own) < luminance(beside))) beside = own;
      }
    }
    el.style.setProperty('--beside', css(beside ?? [1, 1, 1]));
    el.style.setProperty('--high', `${high}px`);
    words.style.setProperty('--high', high + 'px');
    if (haze !== this.haze) (this.haze = haze), this.onHaze();
  }
}
/** The end of a photo from edge to edge: out of focus first, then lighter and lighter in a haze of its own colour, and that goes over into the page. */
export const softEnd = () => h('div', 'ex-soft', h('i'), h('i'), h('i'), h('i', 'light'), h('i', 'haze'));
const asked = () => (matchMedia('(prefers-contrast: more)').matches ? STRONG : WORDS);
/** Its words: what it is and when, its name, a line that makes one look forward, and when to leave. */
export function wordsOf(
  s: Suggestion,
  pick: Pick | undefined,
  data: Data,
  now: number,
  o: { hasPromise?: boolean } = {},
): HTMLElement[] {
  const p = o.hasPromise === false ? null : promise(s, now),
    line = lineOf(s, pick, data, now, language()),
    note = noteOf(s);
  return [
    h('span', 'ex-kicker', ...nodes(kicker(s, now))),
    h('strong', 'ex-name', ...nodes(nameOf(s))),
    ...(plainText(line) ? [h('span', 'ex-line', ...nodes(line))] : []),
    ...(note ? [h('span', 'ex-note', note)] : []),
    ...(p
      ? [h('span', 'ex-promise', p.leave ? h('b', null, p.leave) : null, ' ', h(p.leave ? 'span' : 'b', null, p.there))]
      : []),
    ...(isExample(pick) && !s.isAsked ? [h('small', 'ex-example', 'Example photo')] : []),
  ];
}
/** The kind of what has no photo: a place's own; of what one does, the mountains. */
export const symbolKind = (s: Suggestion) => ('kind' in s.why ? s.why.kind : s.kind === 'event' ? 'other' : 'mountain');
/** The name on one line where it can be, a little smaller for that; else on up to three. */
export function fitName(card: HTMLElement): void {
  const name = card.querySelector<HTMLElement>('.ex-name'),
    promised = card.querySelector<HTMLElement>('.ex-promise');
  if (promised?.clientWidth)
    for (let size = 17; size > 11; size--) {
      promised.style.fontSize = size + 'px';
      if (promised.lastElementChild!.getBoundingClientRect().right <= promised.getBoundingClientRect().right - 17)
        break;
    }
  if (!name?.clientWidth) return;
  name.classList.add('one');
  for (const by of ['1', '.86', '.74']) {
    name.style.setProperty('--fit', by);
    if (name.scrollWidth <= name.clientWidth + 1) return;
  }
  name.classList.remove('one');
  name.style.setProperty('--fit', '.86');
}
/** Tells the frame up to where a photo lies under its sidebar, whose words are white there. */
export const photoArea = () => h('i', 'look-cover');
/** A suggestion on its photo; a tap opens it. It stays the same element while its words and its photo change, so that nothing flickers. */
export class Card {
  readonly el: HTMLButtonElement;
  readonly words = h('span', 'ex-words');
  readonly poster = new Poster(this.words);
  /** The how-manieth of how many, for a screen reader: the dots are not read. */
  readonly count = h('span', 'sr-only');
  s!: Suggestion;
  private said = '';
  constructor(cls: string, open: (card: Card) => void) {
    this.el = kBtn(
      'ex-card ' + cls,
      null,
      () => {
        if (!this.s.isAsked) open(this);
      },
      this.poster.el,
      this.words,
      this.count,
    );
  }
  show(s: Suggestion, pick: Pick | undefined, data: Data, now: number, o: PosterOptions): void {
    this.s = s;
    this.poster.show(pick?.photo ?? null, pick?.tone ?? null, { ...o, kind: symbolKind(s) });
    const words = wordsOf(s, pick, data, now),
      said = words.map((w) => w.outerHTML).join('') + !!s.isAsked;
    if (said === this.said) return;
    this.said = said;
    this.el.classList.toggle('asked', !!s.isAsked);
    if (s.isAsked) this.el.setAttribute('aria-label', 'Loading…');
    else this.el.removeAttribute('aria-label');
    this.words.replaceChildren(...words);
    fitName(this.el);
  }
}
