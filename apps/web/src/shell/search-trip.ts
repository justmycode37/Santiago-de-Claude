// The timetable: the trip's two ends, when and by what, and under them the connections (TimetablePage.swift, JourneysScreen.swift). It draws what the planner
// has (src/app/state.ts) in place of the app's sheet; a connection opened goes to trip.ts. On a phone a page of its own, on a desktop in the column beside the map.
import { routeDefaults, type Journey, type JourneyOptions } from '../engine-journey.ts';
import { LAYERS } from '../layers.ts';
import { nowMs } from '../now.ts';
import { SAVED_JOURNEYS, SAVED_PLACES } from '../saved-places.ts';
import { isOn, list as historyList, recent, samePlace, type HistoryPlace } from '../search-history.ts';
import { SETTINGS } from '../settings.ts';
import { chainVias, viasOf, type JourneyVia } from '../shared-journey.ts';
import { announce } from '../announce.ts';
import { KIND, inputs, type SearchField, type SearchIcon, type SearchResult } from '../app/search-dom.ts';
import { setRoute } from '../app/journey-map.ts';
import { fmtTime, kDur } from '../app/journey-steps.ts';
import { openSaved, planLayer } from '../app/journey-nav.ts';
import { fitJourney } from '../app/pill.ts';
import { endJourney, rowSteps } from '../app/routing.ts';
import { savedResult } from '../app/saved-places-ui.ts';
import { historyResult } from '../app/search-history-ui.ts';
import { fillSubtitle } from '../app/search-pins.ts';
import { h, kBtn, kIcon, kSaid, nameSpan } from '../app/sheet.ts';
import {
  buildBody,
  buildHead,
  connSecs,
  connStart,
  renderSheet,
  rowConn,
  setJourneyTab,
  sheetPage,
  updateItems,
} from '../app/sheet-content.ts';
import { journey, searchState, sheet, type JourneyTab } from '../app/state.ts';
import {
  applyQuery,
  chooseTrip,
  dropVia,
  openField,
  setStart,
  setVia,
  showDestinationJourney,
  whenWords,
} from '../app/trip-ends.ts';
import { placeNames } from '../app/via-host.ts';
import { icon, type IconName } from './icons.ts';
import { BUSY, currentPage, currentSize, onPage } from './pages.ts';
import { SWAP, drawing, pin } from './search-art.ts';
import { openCard } from './search-card.ts';
import { connectionRow } from './search-row.ts';
const root = document.documentElement,
  body = document.body,
  NONE = {} as JourneyOptions,
  HOVER_MS = 60;
/** What of the app takes the page's place: the search, a spot picked on the map, a place, a vehicle, a trip under way. */
const AWAY = '.searching,.pin-armed,.pin-dragging,.following,.places-open,.vehicle-following,.sim-mode';
export const STAYS = [0, 300, 600, 900, 1200, 1800, 2700, 3600, 5400, 7200, 10800];
let onMap = false,
  shown = false,
  opened: Journey | null = null,
  said: JourneyOptions | null = null,
  pressed = false,
  owed = false,
  lastField: string | null = null;
const page = h('main', 'look-trip kj'),
  content = h('div', 'look-trip-list');
const mapLayer = LAYERS.kind('trip-map', {
  within: ['plan'],
  close: () => setOnMap(false),
  reopen: () => ((onMap = true), sync(), true),
});
/** The page is there from "Where to?" to a connection opened. Over the map (the page Map, or the button at its top) the app's sheet has the list. */
const wanted = () =>
  body.matches('.plan-open') &&
  !body.matches(AWAY) &&
  !journey.shared &&
  !(journey.conn && !journey.list) &&
  (currentSize() === 'desktop' || (currentPage() !== 'map' && !onMap));
export const tripShown = () => shown;
const plain = <T extends HTMLElement>(el: T) => Object.assign(el, { translate: false });
const attrs = <T extends Element>(el: T, map: Record<string, string>) => (
  Object.entries(map).forEach(([k, v]) => el.setAttribute(k, v)), el
);
function setOnMap(on: boolean) {
  onMap = on;
  sync();
  if (on) fitJourney();
}
/** The placeholder as the app set it: the page translates what it finds there. */
const placeholder = (f: SearchField) => window.APP_LANG?.source(inputs[f], 'placeholder') ?? inputs[f].placeholder;
const tap = (f: string, run: () => void) => () => ((lastField = f), run());
function endRow(
  kind: 'from' | 'via' | 'to',
  mark: Node,
  name: HTMLElement,
  sub: string | null,
  open: () => void,
  what: string,
  clear: [string, () => void] | null,
  key: string = kind,
) {
  const go = kBtn(
    'look-end-go',
    null,
    tap(key, open),
    ...(what ? [kSaid(what), kSaid(': ')] : []),
    name,
    sub ? h('small', null, sub) : null,
  );
  go.dataset.field = key;
  return h(
    'div',
    'look-end ' + kind,
    mark,
    go,
    clear ? kBtn('look-clear', clear[0], clear[1], icon('close', 17)) : null,
  );
}
/** As on the iPhone the next one is asked for at once. */
const clearDest = () => (endJourney(true), (lastField = 'to'), openField('to'));
const swap = () => document.getElementById('tripBtn')!.click(); // (with the plan open that is what it does)
function card() {
  const start = searchState.tripStart,
    { dest, origin } = journey,
    vias = viasOf(journey.via),
    rows = h('div', 'look-ends-rows');
  const from = start
    ? nameSpan(start.title)
    : origin && !['Your location', 'Map centre'].includes(origin.label)
      ? nameSpan(origin.label)
      : h('span', null, origin?.label ?? placeholder('from'));
  const without = (v: JourneyVia) =>
    vias.length > 1 ? void setVia(chainVias(vias.filter((x) => x !== v))) : dropVia();
  rows.append(
    endRow(
      'from',
      pin(17, 22, false),
      from,
      null,
      () => openField('from'),
      'Starting point',
      start ? ['Start from where you are', () => void setStart(null)] : null,
    ),
    ...vias.map((v, i) =>
      endRow(
        'via',
        h('i', 'look-ring'),
        nameSpan(v.title),
        vias.length < 2 ? null : v.stayS ? `Stay ${kDur(v.stayS)}` : 'No stay',
        () => openField('via', i),
        'Via',
        ['Remove the via stop', () => without(v)],
        `via${i}`,
      ),
    ),
    endRow(
      'to',
      pin(17, 22),
      dest ? nameSpan(dest.title) : h('span', 'look-ask', 'Where to?'),
      null,
      () => openField('to'),
      dest ? 'Destination' : '',
      dest ? ['Clear the destination', clearDest] : null,
    ),
  );
  const turn = Object.assign(kBtn('look-swap', 'Swap start and destination', swap, drawing(SWAP, 24)), {
    disabled: !dest && !start,
  });
  return h('div', 'look-ends', rows, turn);
}
const stayOptions = (stayS: number) =>
  [...new Set([...STAYS, stayS])]
    .sort((a, b) => a - b)
    .map((s) => new Option(s ? kDur(s) : 'No stay', String(s), s === stayS, s === stayS));
/** The least stay at a via, in the phone's own picker. */
function staySelect(at: number, label: string) {
  const vias = viasOf(journey.via),
    select = attrs(h('select'), { 'aria-label': label });
  select.append(...stayOptions(vias[at].stayS));
  select.addEventListener('change', () =>
    setVia(chainVias(viasOf(journey.via).map((v, i) => (i === at ? { ...v, stayS: +select.value } : v)))),
  );
  return select;
}
function chips() {
  const vias = viasOf(journey.via),
    more = !document.getElementById('viaChip')!.hidden,
    down = () => kIcon('down', 15);
  const when = attrs(
    kBtn(
      'look-chip',
      null,
      () => document.getElementById('whenChip')!.click(),
      h('span', null, whenWords(journey.query)),
      down(),
    ),
    { 'aria-haspopup': 'dialog' },
  );
  const stay =
    vias.length === 1
      ? h(
          'label',
          'look-chip look-stay',
          h('span', null, vias[0].stayS ? `Stay ${kDur(vias[0].stayS)}` : 'No stay'),
          down(),
          staySelect(0, 'Minimum stay at the via stop'),
        )
      : null;
  return h(
    'div',
    'look-chips',
    when,
    stay,
    more
      ? attrs(
          kBtn(
            'look-chip',
            'Add a via stop',
            tap('via', () => openField('via')),
            icon('plus', 15),
            h('span', null, 'Via'),
          ),
          { 'data-field': 'via' },
        )
      : null,
    attrs(kBtn('look-chip', null, openOptions, h('span', null, 'Options')), {
      'aria-haspopup': 'dialog',
      'data-field': 'options',
    }),
  );
}
/** Trip overrides live with the query and disappear when the trip closes. */
function openOptions() {
  const vias = viasOf(journey.via),
    before = journey.query.preferences ?? routeDefaults(),
    draft = { ...before };
  const labels = [
    ['lessWalking', 'Less walking'],
    ['flatter', 'Flatter routes'],
    ['fewerChanges', 'Fewer changes'],
    ['lessOutside', 'Less outside'],
  ] as const;
  const choices = labels.map(([key, label]) => {
    const button = attrs(
      kBtn(
        'look-option',
        null,
        () => {
          draft[key] = !draft[key];
          button.setAttribute('aria-checked', String(draft[key]));
        },
        h('span', null, h('b', null, label)),
        h('i'),
      ),
      { role: 'switch', 'aria-checked': String(draft[key]) },
    );
    return button;
  });
  const el = openCard('Options', [
    ...vias.map((v, i) =>
      h(
        'label',
        'look-option',
        h('span', null, h('b', null, nameSpan(v.title)), h('small', null, 'Minimum stay at the via stop')),
        staySelect(i, 'Minimum stay at the via stop'),
      ),
    ),
    ...choices,
    kBtn(
      'look-option',
      null,
      () => {
        el.addEventListener('close', () => SETTINGS.open('setAccessHead'), { once: true }); // (over the trip, once the card has gone)
        el.close();
      },
      h('span', null, h('b', null, 'Walking and accessibility')),
      icon('right', 18, 'end'),
    ),
  ]);
  el.addEventListener('close', () => {
    [lastField, endsBefore] = ['options', ends()];
    queueMicrotask(() => shown && focusBack());
    if (labels.some(([key]) => before[key] !== draft[key])) {
      const defaults = routeDefaults();
      const preferences = labels.every(([key]) => defaults[key] === draft[key]) ? undefined : draft;
      applyQuery({ ...journey.query, preferences });
    }
  });
}
function segments(): HTMLElement | null {
  const o = journey.options;
  if (!journey.list || !o?.walk || !o.list.length) return null;
  const tab = (key: JourneyTab, text: string, secs: number) =>
    attrs(
      kBtn('', null, () => setJourneyTab(key), h('span', null, text), h('b', null, ` · ${kDur(secs)}`)),
      { role: 'tab', 'aria-selected': String(journey.tab === key) },
    );
  return attrs(
    h(
      'div',
      'look-segments',
      tab('pt', 'Public transport', Math.min(...o.list.map((c) => connSecs(c)))),
      tab('walk', 'On foot', connSecs(o.walk)),
    ),
    { role: 'tablist', 'aria-label': 'How to travel' },
  );
}
const symbol = (ic: SearchIcon | IconName) => (typeof ic === 'string' ? icon(ic, 26) : drawing(ic.svg, 26));
const placeRow = (ic: SearchIcon | IconName, title: Node, sub: HTMLElement | null, run: () => void) =>
  kBtn('look-place', null, run, symbol(ic), h('span', null, h('b', null, title), sub?.textContent ? sub : null));
const small = (text: string) => plain(h('small', null, text));
const about = (p: HistoryPlace) =>
  ((el) => (fillSubtitle(el, { subtitle: p.sub, kind: p.kind, origin: p.origin }), el))(h('small'));
/** Without a destination: the saved places, what was searched last and the saved journeys, each a tap away. */
function offers(): HTMLElement[] {
  const start = searchState.tripStart,
    to = (r: SearchResult) => () => void showDestinationJourney(r),
    head = (text: string) => h('h2', 'look-head', text);
  const saved = SAVED_PLACES.list().filter(
    (e) =>
      !start || !samePlace({ title: start.title, ll: start.lngLat, kanteId: start.kanteId, origin: start.origin }, e.p),
  );
  const last =
      isOn() && historyList().length
        ? recent(5, (e) => e.k === 'j' || (e.k === 'p' && !saved.some((s) => samePlace(s.p, e.p))))
        : [],
    trips = SAVED_JOURNEYS.list(nowMs());
  if (!saved.length && !last.length && !trips.length)
    return [h('div', 'look-note', h('b', null, 'Where to?'), h('p', null, 'Pick a destination above.'))];
  const role = { home: 'Home', work: 'Work', fav: '' },
    art = { home: 'now', work: 'work', fav: 'star' } as const;
  return [
    ...saved.map((e) =>
      placeRow(
        art[e.role],
        role[e.role] ? h('span', null, role[e.role]) : nameSpan(SAVED_PLACES.label(e)),
        role[e.role] || e.name ? small(e.p.title) : about(e.p),
        to(savedResult(e)),
      ),
    ),
    ...(last.length ? [head('Recent')] : []),
    ...last.map((e) =>
      e.k === 'j'
        ? placeRow(
            'turn',
            nameSpan(`${e.from.title} → ${e.to.title}`),
            null,
            () => void chooseTrip(historyResult(e.from), historyResult(e.to)),
          )
        : e.k === 'p'
          ? placeRow(
              KIND[e.p.kind as keyof typeof KIND] ?? KIND.other,
              nameSpan(e.p.title),
              about(e.p),
              to(historyResult(e.p)),
            )
          : h('span'),
    ),
    ...(trips.length ? [head('Saved journeys')] : []),
    ...trips.map((t) =>
      placeRow(
        'calendar',
        nameSpan(placeNames([t.j.from, ...viasOf(t.j.via), t.j.to]).join(' → ')),
        small(t.j.description!.split('\n')[0]),
        () => openSaved(t.j),
      ),
    ),
  ];
}
/** What the planner says while there is no list: that it looks, what went wrong, and what can be done. */
function message(): HTMLElement[] {
  if (journey.conn || !sheet.msg) return [];
  const act = buildHead().querySelector<HTMLElement>('.jhead-act'),
    busy = sheet.msg === 'Finding a connection…' || sheet.msg === 'Finding where you are…';
  if (!act) return [];
  act.className = busy ? 'look-busy' : 'look-note';
  if (act.firstElementChild) act.firstElementChild.className = '';
  act.querySelector('button')?.setAttribute('class', 'look-chip');
  return [act];
}
function list(): HTMLElement[] {
  if (!journey.dest) return offers();
  const kids = [...buildBody().children] as HTMLElement[];
  for (const b of kids.flatMap((k) => (k.matches('.more') ? [k] : [...k.querySelectorAll<HTMLElement>('.more')]))) {
    if (b.dataset.dir !== 'later') {
      // (it keeps its word while it loads: a longer one would wrap and push the list down)
      if (journey.more !== 'earlier') continue;
      b.classList.add('busy');
      b.setAttribute('aria-label', 'Loading earlier journeys…');
      b.replaceChildren(b.firstElementChild!, 'Earlier');
      continue;
    }
    b.className = `look-more${journey.more === 'later' ? ' busy' : ''}`; // the end of the list: one quiet word
    b.setAttribute('aria-label', journey.more === 'later' ? 'Loading later journeys…' : 'Later journeys');
    b.replaceChildren(h('span', null, 'More'));
  }
  return [...message(), ...kids];
}
/** The row that stays where it is while others come in above it, and while those grow a line as their words arrive in the reader's language. */
let held: { row: Element; at: number } | null = null,
  own = -1;
function hold() {
  const top = page.getBoundingClientRect().top,
    row = [...content.querySelectorAll('.journeys > li')].find((li) => li.getBoundingClientRect().bottom > top);
  held = row ? { row, at: row.getBoundingClientRect().top } : null;
}
function keep() {
  const off = held?.row.isConnected ? held.row.getBoundingClientRect().top - held.at : 0;
  if (Math.abs(off) >= 1) own = page.scrollTop = page.scrollTop + off;
}
/** The same again once the words are translated, unless someone has scrolled since. */
function settle() {
  if (Math.abs(page.scrollTop - own) < 1) keep();
}
let drawnFor: JourneyOptions | null = null,
  moreHad: string | null = null;
function paint() {
  if (pressed) return void (owed = true); // (a finger is down: the row under it must not go)
  owed = false;
  const o = journey.options,
    same = o === drawnFor;
  if (same) [settle(), hold()]; // (first what grew since the last time)
  const more = (document.activeElement as HTMLElement | null)?.closest<HTMLElement>('[data-dir]')?.dataset.dir;
  if (more && journey.more) moreHad = more;
  const kids = [card(), chips(), segments(), ...list()].filter((x): x is HTMLElement => !!x);
  updateItems(content, kids, o ?? NONE);
  if (same) [keep(), requestAnimationFrame(settle)];
  else [page.scrollTop, held] = [0, null];
  drawnFor = o;
  if (moreHad && !journey.more) {
    // (asleep while it loads, "Earlier" and "More" lose the focus)
    if (document.activeElement === body || !document.activeElement)
      (content.querySelector<HTMLElement>(`[data-dir="${moreHad}"]`) ?? title).focus({ preventScroll: true });
    moreHad = null;
  }
  mapBtn.hidden = !journey.conn || currentSize() === 'desktop'; // (there the map is beside it)
  if (o && journey.list && o !== said && o.list.length)
    announce(
      `${o.list.length} ${o.list.length === 1 ? 'journey' : 'journeys'} found, the first at ${fmtTime(connStart(o.list[0]))}`,
    );
  if (journey.list) said = o;
}
function apply(on: boolean) {
  shown = on;
  root.toggleAttribute('data-list', on);
  page.inert = !on;
  if (!on) endsBefore = ends();
  if (on) queueMicrotask(() => shown && focusBack());
}
/** Where the focus goes as the page comes: to the journey one was at; to the heading once an end was chosen (a screen reader then says it, and the number of
    journeys when they are there); back to the field when nothing was. Never by itself to the destination. */
export function focusAim(o: { row: boolean; field: string | null; chosen: boolean }): string {
  return o.row ? 'row' : (!o.chosen && o.field) || 'title';
}
/** The trip's ends, by which is seen whether the search chose something. */
const ends = () => [searchState.tripStart, ...viasOf(journey.via), journey.dest].map((x) => x?.title ?? '').join('\n');
let endsBefore = '';
function focusBack() {
  const a = document.activeElement,
    row = opened && [...content.querySelectorAll('.journeys > li')].find((li) => rowConn.get(li) === opened);
  if (
    a &&
    a !== body &&
    a !== inputs.from &&
    a !== inputs.to &&
    a !== inputs.via &&
    !a.closest('#journey, #jFoot, #searchWrap')
  )
    return;
  const aim = focusAim({ row: !!row, field: lastField, chosen: ends() !== endsBefore });
  const el =
    aim === 'row'
      ? row!.querySelector<HTMLElement>('.jt')
      : content.querySelector<HTMLElement>(`[data-field="${aim}"]`);
  (el || title).focus({ preventScroll: !row });
  [opened, lastField] = [null, null];
}
/** In place of the sheet's list, whenever the app draws it. */
function draw(): boolean {
  const on = wanted();
  if (on !== shown) apply(on);
  if (on) paint();
  else if (journey.conn && !journey.list) opened = journey.conn;
  return on;
}
function sync() {
  if (onMap && !body.matches('.plan-open') && !planLayer.isOpen()) onMap = false; // (reopened, the plan's own class comes a moment later)
  const was = shown,
    on = wanted();
  if (!on && !was) return tabStops();
  if (on === was) return tabStops();
  if (on) draw();
  else {
    apply(false);
    if (body.matches('.journey-mode')) renderSheet();
    if (
      !body.matches(BUSY) &&
      (!document.activeElement || document.activeElement === body || page.contains(document.activeElement))
    )
      queueMicrotask(() => document.querySelector<HTMLElement>('.look-strip-go')?.focus({ preventScroll: true }));
  }
  tabStops();
}
/** The app's own fields lie unseen under the page: they can be given the focus, but the keyboard need not meet them. */
function tabStops() {
  queueMicrotask(() =>
    Object.values(inputs).forEach((el) => {
      const off = !body.matches('.searching') && (shown || !body.matches('.plan-open'));
      el.tabIndex = off ? -1 : 0;
      off ? el.setAttribute('aria-hidden', 'true') : el.removeAttribute('aria-hidden');
    }),
  );
}
let hover = 0,
  traced: Journey | null = null;
/** On a desktop the connection under the mouse, or with the focus, is the one on the map; the camera stays. */
function trace(conn: Journey | null) {
  clearTimeout(hover);
  if (conn === traced || currentSize() !== 'desktop') return;
  hover = window.setTimeout(() => {
    if (!shown && conn) return;
    traced = conn;
    if (journey.options)
      setRoute(conn && conn !== journey.conn ? rowSteps(conn, journey.dest?.title || '') : journey.steps);
  }, HOVER_MS);
}
const connAt = (t: EventTarget | null) =>
  ((li) => (li && rowConn.get(li)) || null)(t instanceof Element ? t.closest('.journeys > li') : null);
const title = Object.assign(h('h1', null, 'Timetable'), { tabIndex: -1 });
const mapBtn = kBtn(
  'look-round look-glass',
  'Show on the map',
  () => (setOnMap(true), mapLayer.open()),
  icon('map', 23),
);
export function start(host: HTMLElement) {
  const back = kBtn(
    'look-round look-glass',
    'Back',
    () => (planLayer.isOpen() ? planLayer.close() : endJourney()),
    icon('back', 24),
  );
  page.append(h('div', 'look-trip-bar', back, mapBtn), title, content);
  page.setAttribute('aria-label', 'Timetable');
  page.inert = true;
  host.append(page);
  sheetPage.draw = draw;
  sheetPage.row = connectionRow;
  const up = () => {
    pressed = false;
    if (owed && shown) paint();
  };
  page.addEventListener('pointerdown', (e) => {
    if (!e.button) pressed = true;
  });
  for (const t of ['pointerup', 'pointercancel'])
    addEventListener(t, () => {
      if (pressed) setTimeout(up, 300);
    }); // (the click comes after)
  page.addEventListener(
    'click',
    () => {
      pressed = false;
    },
    true,
  );
  page.addEventListener('pointerover', (e) => {
    if (e.pointerType === 'mouse') trace(connAt(e.target));
  });
  page.addEventListener('pointerleave', () => trace(connAt(document.activeElement)));
  page.addEventListener(
    'scroll',
    () => {
      if (Math.abs(page.scrollTop - own) >= 1) [own] = [-1, hold()];
    },
    { passive: true },
  ); // (not for its own)
  new ResizeObserver(() => {
    if (page.scrollTop) keep();
  }).observe(content);
  page.addEventListener('focusin', (e) => trace(connAt(e.target)));
  page.addEventListener('focusout', (e) => {
    if (!connAt(e.relatedTarget)) trace(null);
  });
  new MutationObserver(sync).observe(body, { attributes: true, attributeFilter: ['class'] });
  LAYERS.onChange(sync);
  onPage(sync);
  addEventListener('resize', sync);
  sync();
}
