import * as maplibregl from 'maplibre-gl';
import { bindSheet, dismissSheet, enterSheet, h, moveSheet, restoreSheet } from './sheet.ts';
import type { Detent } from '../util.ts';
import { mk } from '../dom.ts';
import { map } from './map.ts';
import { KIND, inputs, type SearchIcon, type SearchResult } from './search.ts';
import { areaChip, clearPlacePins, drawPlacePins } from './search-pins.ts';
import { choose, setField, topUiBottom, tripLabel } from './trip-ends.ts';
import { fitCoords, mapPadding } from './pill.ts';
import { mapBarSpace } from './map-bar.ts';
import { SETTINGS } from '../settings.ts';
import { endJourney } from './routing.ts';
import { rememberPlace } from './search-history-ui.ts';
import { cardSaveButton } from './saved-places-ui.ts';
import { journey, placeView, searchState } from './state.ts';
import { todayLine, type OpenState } from '../opening-hours.ts';
import { PlaceSearch, firstValue, openFirst, telHref, type PlaceDetails, type PlacePhoto } from '../places.ts';
import { LAYERS } from '../layers.ts';
import { SLOTS } from '../extensions/slots.ts';
import { focusOn } from '../announce.ts';
import { TRIP } from '../shell/trip-seam.ts';
export interface PlaceList {
  title: string;
  text: string;
  places: SearchResult[];
  openNow?: boolean;
  field?: string;
}
const bodyCls = document.body.classList,
  asWritten = (text: string) => Object.assign(mk('span', null, text), { translate: false });
const svg = (inner: string) => `<svg viewBox="0 0 24 24" aria-hidden="true">${inner}</svg>`;
const attr = <T extends Element>(el: T, k: string, v: string | null) => (
  v == null ? el.removeAttribute(k) : el.setAttribute(k, v), el
);
const on = <E extends Event = Event>(el: EventTarget, ev: string, fn: (e: E) => void) =>
  el.addEventListener(ev, fn as EventListener);
const ICON = {
  back: svg('<path d="M15 5l-7 7 7 7"/>'),
  close: svg('<path d="M6 6l12 12M18 6L6 18"/>'),
  go: svg('<path d="M12 3l8 8-8 8M20 11H4"/>'),
  start: svg('<circle cx="12" cy="12" r="3.5"/><path d="M12 2.5v3M12 18.5v3M2.5 12h3M18.5 12h3"/>'),
  phone: svg('<path d="M5 4h4l2 5-2.5 1.5a11 11 0 0 0 5 5L15 13l5 2v4a2 2 0 0 1-2 2A16 16 0 0 1 3 6a2 2 0 0 1 2-2z"/>'),
  web: svg(
    '<circle cx="12" cy="12" r="9"/><path d="M3 12h18M12 3c2.5 2.6 3.8 5.6 3.8 9s-1.3 6.4-3.8 9c-2.5-2.6-3.8-5.6-3.8-9S9.5 5.6 12 3z"/>',
  ),
  clock: svg('<circle cx="12" cy="12" r="9"/><path d="M12 7v5l3 2"/>'),
  pin: svg('<path d="M12 21s-6.5-6-6.5-11a6.5 6.5 0 0 1 13 0c0 5-6.5 11-6.5 11z"/><circle cx="12" cy="10" r="2.3"/>'),
  wheel: svg('<circle cx="11" cy="4.5" r="1.6"/><path d="M11 7.5v6h5l2.5 5M11 10.5h5M8 11.5a5 5 0 1 0 6.5 6.3"/>'),
};
const mkBtn = (cls: string, label: string, html?: string) =>
  attr(
    Object.assign(mk('button', cls) as HTMLButtonElement, { type: 'button', ...(html && { innerHTML: html }) }),
    'aria-label',
    label,
  );
const mkImg = (src: string | undefined, cls: string, onErr?: () => void) =>
  ((i) => (on(i, 'error', onErr || (() => i.remove())), src && (i.src = src), i))(
    Object.assign(document.createElement('img'), {
      className: cls,
      alt: '',
      decoding: 'async',
      referrerPolicy: 'no-referrer',
    }),
  );
const headTitle = mk('div', 'ps-title'),
  body = mk('div', 'ps-body'),
  handle = mkBtn('sheet-handle', 'Show more of the list', '<span></span>');
const backBtn = mkBtn('ps-btn', 'Back to the list', ICON.back),
  closeBtn = mkBtn('ps-btn', 'Close', ICON.close),
  headRow = h('div', 'ps-head', backBtn, headTitle, closeBtn);
const sheetEl = attr(
  Object.assign(h('section', 'kj psheet', h('div', 'ps-top', handle, headRow), body), { id: 'placeSheet' }),
  'aria-label',
  'Places',
);
((f) => f && sheetEl.prepend(f.cloneNode(true)))(document.querySelector('body > .map-foot'));
document.body.append(sheetEl);
const ps = {
  detent: 'mid' as Detent,
  isOpen: false,
  req: 0,
  fullTop: 0,
  listState: null as { list: PlaceList; scroll: number } | null,
  current: null as SearchResult | null,
  pinEls: [] as HTMLElement[],
  cardMarker: null as maplibregl.Marker | null,
  cardExtra: null as { at: Text; nodes: HTMLElement[]; draw: () => HTMLElement[] } | null,
};
const wide = () => window.innerWidth >= 700,
  setDirs = (r: SearchResult | null) => (
    (placeView.directions = r && { to: r.title, go: () => choose(r, 'to') }), tripLabel()
  );
const drawPins = (places: SearchResult[], text: string) =>
  (ps.pinEls = drawPlacePins(places, text, 'to', (r) => showPlace(r, true)));
function heights() {
  const hgt = window.innerHeight,
    full = Math.max(260, hgt - topUiBottom() - 10),
    peek = Math.min(full, 168 + mapBarSpace());
  return { low: hgt - peek, mid: hgt - Math.max(peek, Math.min(full, Math.round(hgt * 0.46))), full: hgt - full };
}
const handleLabel = () =>
  attr(
    handle,
    'aria-label',
    ps.detent === 'full'
      ? 'Show more of the map'
      : `Show more of the ${sheetEl.classList.contains('card') ? 'place' : 'list'}`,
  );
function setDetent(d: Detent, enter = false) {
  const pos = heights();
  if (d === 'mid' && pos.mid === pos.full) d = 'full';
  if (d !== ps.detent) body.scrollTop = 0;
  [ps.detent, sheetEl.dataset.detent, placeView.side] = [d, d, wide()];
  if (d !== 'full' || placeView.side) expanded.out();
  bodyCls.remove('sheet-high');
  bodyCls.toggle('places-full', ps.isOpen && d === 'full' && !placeView.side);
  if (placeView.side) return void ([sheetEl.style.height, sheetEl.style.transform, placeView.covered] = ['', '', 0]);
  [ps.fullTop, sheetEl.style.height, placeView.covered] = [
    pos.full,
    `${innerHeight - pos.full}px`,
    innerHeight - pos[d],
  ];
  (enter ? enterSheet : moveSheet)(sheetEl, pos[d] - ps.fullTop);
  handleLabel();
}
function openPanel(fieldText?: string) {
  if (journey.dest && !TRIP.look?.goesOn()) {
    const category = searchState.category,
      text = fieldText ?? inputs.to.value;
    endJourney(true);
    searchState.category = category;
    setField('to', text);
  } else if (fieldText != null) setField('to', fieldText);
  if (ps.isOpen) return;
  ps.isOpen = true;
  placesLayer.open();
  bodyCls.add('places-open');
  restoreSheet(sheetEl);
  sheetEl.classList.add('open');
  setDetent('mid', true);
}
function hidePanel() {
  if (!ps.isOpen) return;
  Object.assign(ps, { isOpen: false, req: ps.req + 1, current: null, cardExtra: null, listState: null });
  placesLayer.closed();
  motion.reset();
  dismissSheet(sheetEl, () => {});
  bodyCls.remove('places-open', 'places-full', 'sheet-high');
  sheetEl.classList.remove('open');
  Object.assign(placeView, { covered: 0, side: false });
  setDirs(null);
  setSelected(null);
}
placeView.close = hidePanel;
const placesLayer = LAYERS.kind('places', { close: () => (clearPlacePins(), !journey.dest && setField('to', '')) });
const placeLayer = LAYERS.kind('place', {
  within: ['places'],
  close: () => renderList(true),
  reopen: ({ d }) => {
    const [i, title, lng, lat] = Array.isArray(d) ? d : [],
      r = ps.listState && typeof i === 'number' ? ps.listState.list.places[i] : null;
    return !!r && r.title === title && r.lngLat[0] === lng && r.lngLat[1] === lat && (void showPlace(r, true), true);
  },
});
const expanded = LAYERS.kind('place-sheet', {
  within: ['places'],
  close: () => (motion.reset(), setDetent(((pos) => (pos.mid === pos.full ? 'low' : 'mid'))(heights()))),
});
const settle = (d: Detent) => (setDetent(d), ps.detent === 'full' && !wide() && expanded.open());
(
  [
    [closeBtn, () => placesLayer.close()],
    [backBtn, () => ps.listState && renderList(true)],
    [handle, () => settle(ps.detent === 'full' ? 'low' : ps.detent === 'low' ? 'mid' : 'full')],
  ] as const
).forEach(([b, fn]) => on(b, 'click', fn));
const motion = bindSheet({
  el: sheetEl,
  grip: handle,
  scroll: () => body,
  enabled: () => ps.isOpen && !wide(),
  current: () => ps.detent,
  positions: heights,
  drag: (y) => moveSheet(sheetEl, y - ps.fullTop, false),
  settle,
  hideAt: () => Math.max(176, topUiBottom() + 56, areaChip.hidden ? 0 : areaChip.getBoundingClientRect().bottom + 24),
});
on(
  window,
  'resize',
  () => ps.isOpen && (wide() && motion.reset(), motion.dragging() ? motion.remeasure() : setDetent(ps.detent)),
);
SETTINGS.onChange((patch) => 'alternativeSettings' in patch && ps.isOpen && !wide() && setDetent(ps.detent));
on(
  body,
  'focusin',
  (e) =>
    ps.isOpen &&
    !wide() &&
    ps.detent !== 'full' &&
    (e.target as HTMLElement).matches(':focus-visible') &&
    settle('full'),
);
const fmtDist = (m: number) => PlaceSearch.formatDistance(m);
const iconEl = (r: SearchResult, cls: string, k: SearchIcon = r.icon || KIND[r.kind] || KIND.other) =>
  ((i) => (Object.assign(i.style, { background: k.color, ...(k.fg && { color: k.fg }) }), i))(
    Object.assign(mk('span', cls), { innerHTML: svg(k.svg) }),
  );
const openOf = (r: SearchResult) => (r.openText ? { open: r.openNow ?? null, text: r.openText } : null);
const openLine = (o: OpenState, [state, ...rest] = o.text.split(' · ')) =>
  h(
    'span',
    o.open == null ? null : o.open ? 'ps-open' : 'ps-closed',
    h('b', null, state),
    rest.length ? ` · ${rest.join(' · ')}` : null,
  );
const attribution = (commons = false) =>
  h('p', 'ps-attr', PlaceSearch.attribution, commons && ' · Photo: Wikimedia Commons');
SLOTS.onChange('place.actions', () => {
  const ex = ps.cardExtra;
  if (!ex || !ex.at.isConnected) return void (ps.cardExtra = null);
  ex.nodes.forEach((n) => n.remove());
  ex.at.after(...(ex.nodes = ex.draw()));
});
const shown = (places: SearchResult[], openNow?: boolean) =>
  ((near) => ((all) => (openNow ? openFirst(all) : all))(near.length >= 5 ? near : places))(
    places.filter((r) => r.distance == null || r.distance <= 30000),
  );
export function showResults(list: PlaceList, fit = true): object {
  openPanel(list.field);
  const places = shown(list.places, list.openNow);
  ps.listState = { list: { ...list, places }, scroll: 0 };
  drawPins(places, list.text);
  renderList(false);
  if (fit && places.length && !places.slice(0, 5).some((r) => map.getBounds().contains(r.lngLat)))
    requestAnimationFrame(() =>
      fitCoords(
        places.slice(0, 8).map((r) => r.lngLat),
        16,
      ),
    );
  return ps.listState;
}
export function updateResults(list: object | null, places: SearchResult[]) {
  if (!ps.listState || (list && list !== ps.listState)) return;
  const before = ps.listState.list.places,
    kept = (ps.listState.list.places = shown(places, ps.listState.list.openNow));
  if (ps.current && !kept.includes(ps.current))
    ps.current =
      kept.find(
        (x) =>
          x.title === ps.current!.title &&
          x.lngLat[0] === ps.current!.lngLat[0] &&
          x.lngLat[1] === ps.current!.lngLat[1],
      ) || ps.current;
  if (kept.length !== before.length || kept.some((r, i) => r !== before[i])) drawPins(kept, ps.listState.list.text);
  if (!ps.current) ((s) => (renderList(false, 'keep'), (body.scrollTop = s)))(body.scrollTop);
  else setSelected(ps.current);
}
function setHead(card: boolean, showBack: boolean, ...titleNodes: HTMLElement[]) {
  sheetEl.classList.toggle('card', card);
  handleLabel();
  backBtn.hidden = !showBack;
  headRow.classList.toggle('bare', card && !showBack);
  headTitle.replaceChildren(...titleNodes);
  attr(attr(headTitle, 'role', card ? null : 'heading'), 'aria-level', card ? null : '2');
}
function renderList(restore: boolean, focus: 'head' | 'keep' = restore ? 'keep' : 'head') {
  if (!ps.listState) return;
  const onRow = [...body.querySelectorAll('.ps-row-btn')].indexOf(document.activeElement as Element),
    backFrom = ps.current,
    { list } = ps.listState;
  Object.assign(ps, { req: ps.req + 1, current: null, cardExtra: null });
  placeLayer.closed();
  setDirs(null);
  setSelected(null);
  setHead(
    false,
    false,
    mk('b', null, list.title),
    mk('small', null, list.places.length === 1 ? '1 place' : `${list.places.length} places`),
  );
  const ul = attr(
    h(
      'ul',
      'ps-list',
      !list.places.length &&
        h('li', 'ps-empty', list.openNow ? 'Nothing open found here right now.' : 'Nothing found here.'),
      ...list.places.map((r, i) => {
        const open = openOf(r),
          dist = r.distance != null ? fmtDist(r.distance) : '';
        const l3 = h(
          'span',
          'ps-line',
          open && openLine(open),
          dist && `${open ? ' · ' : ''}${dist}`,
          r.address && [open || dist ? ' · ' : '', asWritten(r.address)],
        );
        const btn = Object.assign(
          h(
            'button',
            'ps-row-btn',
            h(
              'span',
              'ps-row-text',
              h('b', 'ps-name', r.title),
              h('span', 'ps-line', r.category || r.subtitle.split(' · ')[0]),
              l3.childNodes.length ? l3 : null,
            ),
            r.photo
              ? mkImg(r.photo, r.photoIsLogo ? 'ps-thumb logo' : 'ps-thumb')
              : iconEl(r, 'ps-thumb ps-thumb-icon'),
          ) as HTMLButtonElement,
          { type: 'button' },
        );
        on(btn, 'click', () => ((ps.listState!.scroll = body.scrollTop), void showPlace(r, true)));
        (['mouseenter', 'mouseleave'] as const).forEach((ev, k) =>
          on(btn, ev, () => ps.pinEls[i]?.classList.toggle('hover', !k)),
        );
        return h('li', 'ps-row', btn);
      }),
    ),
    'role',
    'list',
  );
  body.replaceChildren(ul, attribution());
  body.scrollTop = restore ? ps.listState.scroll : 0;
  const rows = body.querySelectorAll<HTMLElement>('.ps-row-btn'),
    back = backFrom ? list.places.indexOf(backFrom) : -1;
  if (onRow >= 0 && rows.length) rows[Math.min(onRow, rows.length - 1)].focus({ preventScroll: true });
  else if (restore && back >= 0 && rows[back]) focusOn(rows[back], sheetEl);
  else if (focus === 'head' || onRow >= 0 || restore) focusOn(headTitle, sheetEl);
}
function setSelected(r: SearchResult | null) {
  ps.pinEls.forEach((p) => p.classList.remove('sel'));
  ps.cardMarker = (ps.cardMarker?.remove(), null);
  if (!r) return;
  const open = openOf(r);
  ps.pinEls[ps.listState ? ps.listState.list.places.indexOf(r) : -1]?.classList.add('sel');
  const b = Object.assign(
    h(
      'button',
      r.photo ? 'ev-body' : 'ev-body no-photo',
      mkImg(r.photo, r.photoIsLogo ? 'logo' : '', () => b.classList.add('no-photo')),
      iconEl(r, 'pc-icon'),
      h(
        'span',
        'ev-caption',
        h('strong', null, r.title),
        r.category && h('small', null, r.category),
        open && h('small', null, open.text.split(' · ')[0]),
      ),
    ) as HTMLButtonElement,
    { type: 'button' },
  );
  on(b, 'click', (e) => (e.stopPropagation(), !wide() && ps.detent === 'low' && setDetent('mid')));
  ps.cardMarker = new maplibregl.Marker({
    element: h('div', 'ev-card place-card ps-mapcard', h('div', 'ev-inner', b)),
    anchor: 'bottom',
    offset: [0, -16],
  })
    .setLngLat(r.lngLat)
    .addTo(map);
}
function reveal(ll: LngLat) {
  const pad = mapPadding(),
    p = map.project(ll),
    c = map.getContainer();
  if (p.x > pad.left && p.x < c.clientWidth - pad.right && p.y > pad.top + 170 && p.y < c.clientHeight - pad.bottom)
    return;
  map.easeTo({
    center: ll,
    zoom: Math.max(map.getZoom(), 15.5),
    padding: { ...pad, top: pad.top + 170 },
    duration: 600,
  });
}
export async function showPlace(r: SearchResult, fromList = false) {
  openPanel(fromList ? undefined : r.title);
  if (!fromList) (ps.listState = null), placeLayer.closed(), (ps.pinEls = drawPlacePins([r], r.title, 'to', () => {}));
  else if (ps.listState)
    placeLayer.open({ d: [ps.listState.list.places.indexOf(r), r.title, r.lngLat[0], r.lngLat[1]] });
  const id = ++ps.req;
  setDirs((ps.current = r));
  rememberPlace(r);
  setHead(true, fromList && !!ps.listState, mk('b', null, fromList && ps.listState ? ps.listState.list.title : ''));
  setSelected(r);
  reveal(r.lngLat);
  if (!wide() && ps.detent === 'low') setDetent('mid');
  body.scrollTop = 0;
  renderCard(r, null);
  await PlaceSearch.showDetails(
    {
      title: r.title,
      category: r.category || r.subtitle.split(' · ')[0] || '',
      address: r.address || '',
      lngLat: r.lngLat,
      id: r.id,
      kanteId: r.kanteId,
      info: r.info ? { ...r.info } : undefined,
      photo: r.photo,
      photoIsLogo: r.photoIsLogo,
    },
    (d) => {
      if (id === ps.req) renderCard(r, d);
    },
  );
}
const hostOf = (u: string) => {
  try {
    return new URL(u).hostname.replace(/^www\./, '');
  } catch {
    return u;
  }
};
const linkProps = (href: string, ext = /^https?:/.test(href)) =>
  ext ? { href, target: '_blank', rel: 'noopener noreferrer' } : { href };
const mkLink = (href: string, label: string, ext = false) =>
  Object.assign(mk('a', null, label) as HTMLAnchorElement, linkProps(href, ext));
function renderCard(r: SearchResult, d: PlaceDetails | null) {
  const photos: PlacePhoto[] = d ? d.photos : r.photo ? [{ url: r.photo, logo: r.photoIsLogo }] : [];
  const title = h('h2', 'ps-card-title', d?.title || r.title),
    open = d ? d.open : openOf(r);
  const what = [d?.category || r.category || '', r.distance != null ? fmtDist(r.distance) : ''].filter(Boolean);
  const head = h(
    'div',
    'ps-card-head',
    title,
    what.length ? h('div', 'ps-line', what.join(' · ')) : null,
    open && h('div', 'ps-line', openLine(open)),
    d?.summary && h('p', 'ps-summary', d.summary),
  );
  const parts: HTMLElement[] = [
    ...(photos.length
      ? [
          attr(
            h('div', 'ps-photos', ...photos.map((p) => h('figure', 'ps-photo', mkImg(p.url, p.logo ? 'logo' : '')))),
            'aria-hidden',
            'true',
          ),
        ]
      : []),
    head,
  ];
  const existing = d && body.querySelector<HTMLElement>('.ps-actions'),
    actions = existing || mk('div', 'ps-actions');
  const action = (label: string, icon: string, primary: boolean, fn: (() => void) | string) => {
    const a = Object.assign(
      mk(typeof fn === 'string' ? 'a' : 'button', primary ? 'ps-action primary' : 'ps-action'),
      { innerHTML: icon },
      typeof fn === 'string' ? linkProps(fn) : { type: 'button' },
    );
    a.append(mk('span', null, label));
    if (typeof fn === 'function') on(a, 'click', fn);
    actions.append(a);
  };
  if (!existing) {
    const dest: SearchResult = { ...r, title: d?.title || r.title },
      save = cardSaveButton(dest),
      at = document.createTextNode('');
    const draw = () =>
      SLOTS.render('place.actions', (fn) => fn({ title: dest.title, lngLat: dest.lngLat, where: 'card' }));
    action('Directions', ICON.go, true, () => choose(dest, 'to'));
    if (ps.current === r) setDirs(dest);
    action('Start here', ICON.start, false, () => choose(dest, 'from'));
    actions.append(...(save ? [save] : []), at, ...(ps.cardExtra = { at, nodes: draw(), draw }).nodes);
  }
  const tel = telHref(d?.phone),
    address = d?.address || r.address,
    rows = mk('ul', 'ps-info');
  if (tel) action('Call', ICON.phone, false, tel);
  if (d?.website) action('Website', ICON.web, false, d.website);
  if (!existing) parts.push(actions);
  const addRow = (icon: string, content: Node | string) =>
    ((li) => (li.append(h('div', null, content)), rows.append(li)))(Object.assign(mk('li'), { innerHTML: icon }));
  for (const [ic, content] of [
    [ICON.pin, address && asWritten(address)],
    [
      ICON.clock,
      d?.weekHours.length
        ? h(
            'details',
            'ps-hours',
            h('summary', null, open ? openLine(open) : 'Opening hours'),
            h(
              'ul',
              null,
              ...d.weekHours.map((line, i) => h('li', i === todayLine(d.weekHours) ? 'today' : null, line)),
            ),
          )
        : d?.hoursText,
    ],
    [ICON.phone, tel && mkLink(tel, firstValue(d?.phone))],
    [ICON.web, d?.website && mkLink(d.website, hostOf(d.website), true)],
    [ICON.wheel, d?.wheelchair],
  ] as const)
    if (content) addRow(ic, content);
  parts.push(...(rows.children.length ? [rows] : []), attribution(photos.some((p) => p.url.includes('wikimedia'))));
  if (existing) {
    const top = body.scrollTop;
    [...body.childNodes].forEach((n) => n !== existing && n.remove());
    existing.before(...parts.splice(0, parts.indexOf(head) + 1));
    return (existing.after(...parts), void (body.scrollTop = top));
  }
  body.replaceChildren(...parts);
  focusOn(title, [
    sheetEl,
    document.activeElement instanceof HTMLElement ? document.activeElement.closest('.place-pin') : null,
  ]);
}
