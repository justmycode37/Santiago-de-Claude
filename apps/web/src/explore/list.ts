// The page behind a tile: everything of a kind, the nearest first, with a search. The photos are over its rows where a place has one of its own.
import { h, kBtn } from '../app/sheet.ts';
import { icon } from '../shell/icons.ts';
import type { Data } from './data.ts';
import { find, photoKind, pickOf, type List, type Row } from './find.ts';
import { openArea, openHike, openTrip } from './open.ts';
import { isExample, ofKind, type Photos } from './photos.ts';
import { fitName, nodes, Poster } from './poster.ts';
import { distance, dotted, snowNote } from './words.ts';
export const NAME: Record<List, string> = {
  ski: 'Skiing',
  mtb: 'Mountain biking',
  hikes: 'Hiking',
  trips: 'Day trips',
};
const PROMPT: Record<List, string> = {
  ski: 'Search ski areas',
  mtb: 'Search bike areas',
  hikes: 'Search hiking routes',
  trips: 'Search places and towns',
};
export const PLACES_BY = 'Places © OpenStreetMap contributors',
  HIKES_BY = 'Routes © FEDRO, cantons, SchweizMobil · heights © swisstopo';
const AT_A_TIME = 24,
  SIZES = '(min-width: 1000px) 30vw, (min-width: 700px) 46vw, 92vw';
export interface ListOptions {
  list: List;
  data: Data;
  photos: Photos;
  here: () => LngLat;
  now: () => number;
  isFree: boolean;
  back: () => void;
  credits: () => void;
}
export function listScreen(o: ListOptions): { el: HTMLElement; focus: () => void; redraw: () => void } {
  const { list } = o,
    field = Object.assign(h('input'), {
      type: 'search',
      placeholder: PROMPT[list],
      autocomplete: 'off',
      spellcheck: false,
      enterKeyHint: 'search' as const,
    });
  field.setAttribute('aria-label', PROMPT[list]);
  const back = kBtn('ex-back dark', 'Back', o.back, icon('back', 24)),
    bar = h('div', 'ex-bar', back, h('h1', null, NAME[list]));
  const free =
    list === 'hikes' || list === 'trips'
      ? kBtn(
          'ex-chip',
          null,
          () => {
            isFree = !isFree;
            void fill();
          },
          'Barrier-free',
        )
      : null;
  const banner = new Poster(h('span')),
    head = h('h2', null, 'Nearest first'),
    rows = h('div', 'ex-list'),
    none = h('p', 'ex-none', 'Nothing here'),
    end = h('div', 'ex-end'),
    snow = list === 'hikes' ? snowNote(o.now()) : null;
  banner.el.classList.add('ex-banner');
  const said = Object.assign(h('p', 'sr-only'), { role: 'status' });
  const foot = h(
    'div',
    'ex-foot',
    snow ? h('p', null, snow) : null,
    h('p', null, list === 'hikes' ? HIKES_BY : PLACES_BY),
    kBtn('ex-credits-btn', null, o.credits, 'Photo credits'),
  );
  const el = h(
    'section',
    'ex-list-page',
    bar,
    h('label', 'ex-search', icon('search', 20), field),
    free,
    banner.el,
    said,
    head,
    rows,
    none,
    end,
    foot,
  );
  let isFree = o.isFree,
    all: Row[] = [],
    shown = 0,
    timer = 0;
  const open = (r: Row) => {
    if (list === 'hikes') void openHike(r.id);
    else if (list === 'trips') openTrip(r.place!);
    else void openArea(list, r.id, o.data[list].find((a) => a.id === r.id)?.door ?? null);
  };
  function rowOf(r: Row): HTMLElement {
    const pick = field.value.trim() ? null : pickOf(o.photos, list, r, o.now()),
      name = Object.assign(h('strong', 'ex-name', r.title), { translate: false });
    if (!pick)
      return kBtn(
        'ex-line-row',
        null,
        () => open(r),
        h(
          'span',
          null,
          Object.assign(h('strong', null, r.title), { translate: false }),
          h('small', null, ...nodes(r.line)),
        ),
        r.km === null ? null : h('small', 'far', distance(r.km)),
      );
    const words = h(
        'span',
        'ex-words',
        name,
        h('span', 'ex-line', ...nodes(dotted(r.line, r.km === null ? null : distance(r.km)))),
        isExample(pick) ? h('small', 'ex-example', 'Example photo') : null,
      ),
      poster = new Poster(words);
    poster.show(pick.photo, pick.tone, { sizes: SIZES });
    return kBtn('ex-card ex-pic-row', null, () => open(r), poster.el, words);
  }
  function more() {
    const els = all.slice(shown, shown + AT_A_TIME).map(rowOf);
    shown += els.length;
    rows.append(...els);
    els.forEach(fitName);
    end.hidden = shown >= all.length;
  }
  function fill() {
    const query = field.value.trim(),
      photo = query ? null : ofKind(o.photos, photoKind(list), o.now(), 1);
    free?.setAttribute('aria-pressed', String(isFree));
    all = find(list, o.data, o.here(), query, isFree);
    shown = 0;
    rows.replaceChildren();
    banner.el.hidden = !photo;
    if (photo) banner.show(photo, photo, { sizes: '(min-width: 1000px) 80vw, 92vw', isWide: true });
    head.hidden = !all.length;
    none.hidden = !!all.length;
    none.textContent = query ? 'No results' : 'Nothing here';
    said.textContent = query ? (all.length === 1 ? '1 result' : `${all.length} results`) : '';
    more();
  }
  field.addEventListener('input', () => {
    clearTimeout(timer);
    timer = window.setTimeout(fill, 120);
  });
  field.addEventListener('keydown', (e) => {
    if (e.key === 'Escape' && field.value) e.stopPropagation(), (field.value = ''), fill();
  });
  // (hundreds of rows: the next ones as one comes near the end)
  new IntersectionObserver(
    (seen) => {
      if (seen.some((s) => s.isIntersecting) && shown < all.length) more();
    },
    { rootMargin: '900px' },
  ).observe(end);
  fill();
  return { el, focus: () => back.focus({ preventScroll: true }), redraw: fill };
}
