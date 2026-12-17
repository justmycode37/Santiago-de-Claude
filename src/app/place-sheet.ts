import * as maplibregl from 'maplibre-gl';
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
import { todayLine } from '../opening-hours.ts';
import { PlaceSearch, openFirst, type PlaceDetails, type PlacePhoto, type PlaceRef } from '../places.ts';
import { LAYERS } from '../layers.ts';
import { SLOTS } from '../extensions/slots.ts';
import { focusOn } from '../announce.ts';

export interface PlaceList { title: string; text: string; places: SearchResult[]; openNow?: boolean; field?: string }
type Detent = 'peek' | 'mid' | 'full';

const asWritten = (text: string) => Object.assign(mk('span', null, text), { translate: false });
const svg = (inner: string) => `<svg viewBox="0 0 24 24" aria-hidden="true">${inner}</svg>`;
const ICON = {
  back: svg('<path d="M15 5l-7 7 7 7"/>'), close: svg('<path d="M6 6l12 12M18 6L6 18"/>'),
  go: svg('<path d="M12 3l8 8-8 8M20 11H4"/>'),
  start: svg('<circle cx="12" cy="12" r="3.5"/><path d="M12 2.5v3M12 18.5v3M2.5 12h3M18.5 12h3"/>'),
  phone: svg('<path d="M5 4h4l2 5-2.5 1.5a11 11 0 0 0 5 5L15 13l5 2v4a2 2 0 0 1-2 2A16 16 0 0 1 3 6a2 2 0 0 1 2-2z"/>'),
  web: svg('<circle cx="12" cy="12" r="9"/><path d="M3 12h18M12 3c2.5 2.6 3.8 5.6 3.8 9s-1.3 6.4-3.8 9c-2.5-2.6-3.8-5.6-3.8-9S9.5 5.6 12 3z"/>'),
  clock: svg('<circle cx="12" cy="12" r="9"/><path d="M12 7v5l3 2"/>'),
  pin: svg('<path d="M12 21s-6.5-6-6.5-11a6.5 6.5 0 0 1 13 0c0 5-6.5 11-6.5 11z"/><circle cx="12" cy="10" r="2.3"/>'),
  wheel: svg('<circle cx="11" cy="4.5" r="1.6"/><path d="M11 7.5v6h5l2.5 5M11 10.5h5M8 11.5a5 5 0 1 0 6.5 6.3"/>'),
};
function mkBtn(cls: string, label: string, html?: string) {
  const b = Object.assign(mk('button', cls) as HTMLButtonElement, { type: 'button' });
  b.setAttribute('aria-label', label);
  if (html) b.innerHTML = html;
  return b;
}
function mkImg(src: string | undefined, cls: string, onErr?: () => void) {
  const i = Object.assign(document.createElement('img'), { className: cls, alt: '', decoding: 'async', referrerPolicy: 'no-referrer' });
  i.addEventListener('error', onErr || (() => i.remove()));
  if (src) i.src = src;
  return i;
}

const sheetEl = Object.assign(mk('section', 'kj psheet'), { id: 'placeSheet' });
sheetEl.setAttribute('aria-label', 'Places');
const top = mk('div', 'ps-top'), headRow = mk('div', 'ps-head'), headTitle = mk('div', 'ps-title'), body = mk('div', 'ps-body');
const handle = mkBtn('sheet-handle', 'Show more of the list');
handle.append(mk('span'));
const backBtn = mkBtn('ps-btn', 'Back to the list', ICON.back);
const closeBtn = mkBtn('ps-btn', 'Close', ICON.close);
headRow.append(backBtn, headTitle, closeBtn);
top.append(handle, headRow);
sheetEl.append(top, body);
const mapFoot = document.querySelector('body > .map-foot');
if (mapFoot) sheetEl.prepend(mapFoot.cloneNode(true));
document.body.append(sheetEl);

const ps = {
  detent: 'mid' as Detent, isOpen: false, req: 0,
  listState: null as { list: PlaceList; scroll: number } | null,
  current: null as SearchResult | null,
  pinEls: [] as HTMLElement[],
  cardMarker: null as maplibregl.Marker | null,
  cardExtra: null as { at: Text; nodes: HTMLElement[]; draw: () => HTMLElement[] } | null,
};
let resetDrag = () => { document.body.classList.remove('sheet-high'); };
const wide = () => window.innerWidth >= 700;

function heights() {
  const h = window.innerHeight, full = Math.max(260, h - topUiBottom() - 10), peek = Math.min(full, 168 + mapBarSpace());
  return { peek, mid: Math.max(peek, Math.min(full, Math.round(h * 0.46))), full };
}
const handleLabel = () => handle.setAttribute(
  'aria-label',
  ps.detent === 'full' ? 'Show more of the map' : `Show more of the ${sheetEl.classList.contains('card') ? 'place' : 'list'}`,
);
function setDetent(d: Detent, animate = true) {
  ps.detent = d;
  document.body.classList.remove('sheet-high');
  sheetEl.dataset.detent = d;
  placeView.side = wide();
  document.body.classList.toggle('places-full', ps.isOpen && d === 'full' && !placeView.side);
  if (placeView.side) {
    sheetEl.style.height = '';
    placeView.covered = 0;
    return;
  }
  const px = heights()[d];
  sheetEl.style.transition = animate ? '' : 'none';
  sheetEl.style.height = `${px}px`;
  placeView.covered = px;
  handleLabel();
}
function openPanel(fieldText?: string) {
  if (journey.dest) {
    const category = searchState.category, text = fieldText ?? inputs.to.value;
    endJourney(true);
    searchState.category = category;
    setField('to', text);
  } else if (fieldText != null) setField('to', fieldText);
  if (ps.isOpen) return;
  ps.isOpen = true;
  placesLayer.open();
  document.body.classList.add('places-open');
  sheetEl.classList.add('open');
  setDetent('mid', false);
}
function hidePanel() {
  if (!ps.isOpen) return;
  Object.assign(ps, { isOpen: false, req: ps.req + 1, current: null, cardExtra: null, listState: null });
  placesLayer.closed();
  resetDrag();
  document.body.classList.remove('places-open', 'places-full', 'sheet-high');
  sheetEl.classList.remove('open');
  Object.assign(placeView, { covered: 0, side: false, directions: null });
  tripLabel();
  setSelected(null);
}
placeView.close = hidePanel;

const placesLayer = LAYERS.kind('places', { close: () => { clearPlacePins(); if (!journey.dest) setField('to', ''); } });
const placeLayer = LAYERS.kind('place', {
  within: ['places'],
  close: () => renderList(true),
  reopen: (p) => {
    const [i, title, lng, lat] = Array.isArray(p.d) ? p.d : [];
    const r = ps.listState && typeof i === 'number' ? ps.listState.list.places[i] : null;
    if (!r || r.title !== title || r.lngLat[0] !== lng || r.lngLat[1] !== lat) return false;
    void showPlace(r, true);
    return true;
  },
});
closeBtn.addEventListener('click', () => placesLayer.close());
backBtn.addEventListener('click', () => { if (ps.listState) renderList(true); });
handle.addEventListener('click', () => setDetent(ps.detent === 'full' ? 'peek' : ps.detent === 'peek' ? 'mid' : 'full'));

(function drag() {
  const d = { startY: 0, startH: 0, touch: false, on: false, hideAt: 176, hs: { peek: 0, mid: 0, full: 0 } };
  resetDrag = () => {
    Object.assign(d, { touch: false, on: false });
    document.body.classList.remove('sheet-high');
  };
  top.addEventListener('touchstart', (e) => {
    if (!ps.isOpen || wide() || e.touches.length !== 1) return;
    Object.assign(d, { touch: true, startY: e.touches[0].clientY, startH: sheetEl.getBoundingClientRect().height, on: false });
  }, { passive: true });
  top.addEventListener('touchmove', (e) => {
    if (!d.touch || !ps.isOpen || wide() || e.touches.length !== 1) return;
    const dy = e.touches[0].clientY - d.startY;
    if (!d.on && Math.abs(dy) < 6) return;
    if (!d.on) {
      d.hs = heights();
      d.hideAt = Math.max(176, topUiBottom() + 56, areaChip.hidden ? 0 : Math.ceil(areaChip.getBoundingClientRect().bottom) + 24);
      sheetEl.style.transition = 'none';
    }
    d.on = true;
    if (e.cancelable) e.preventDefault();
    const h = Math.max(d.hs.peek - 40, Math.min(d.hs.full, d.startH - dy));
    sheetEl.style.height = `${h}px`;
    document.body.classList.toggle('sheet-high', window.innerHeight - h < d.hideAt);
  }, { passive: false });
  const end = () => {
    d.touch = false;
    if (!d.on || !ps.isOpen) return resetDrag();
    resetDrag();
    const h = sheetEl.getBoundingClientRect().height;
    d.hs = heights();
    setDetent((['peek', 'mid', 'full'] as Detent[]).reduce((a, b) => (Math.abs(d.hs[b] - h) < Math.abs(d.hs[a] - h) ? b : a)));
  };
  top.addEventListener('touchend', end);
  top.addEventListener('touchcancel', end);
  addEventListener('resize', () => {
    if (!ps.isOpen) return resetDrag();
    if (wide()) resetDrag();
    if (d.on) d.hs = heights();
    else setDetent(ps.detent, false);
  });
  SETTINGS.onChange((patch) => { if ('alternativeSettings' in patch && ps.isOpen && !wide()) setDetent(ps.detent, false); });
})();

const fmtDist = (m: number) => PlaceSearch.formatDistance(m);
const iconOf = (r: SearchResult): SearchIcon => r.icon || KIND[r.kind] || KIND.other;
function iconEl(r: SearchResult, cls: string) {
  const k = iconOf(r), i = mk('span', cls);
  i.style.background = k.color;
  if (k.fg) i.style.color = k.fg;
  i.innerHTML = svg(k.svg);
  return i;
}
const openOf = (r: SearchResult) => (r.openText ? { open: !!r.openNow, text: r.openText } : null);
function openLine(o: { open: boolean; text: string }) {
  const s = mk('span', o.open ? 'ps-open' : 'ps-closed'), [state, ...rest] = o.text.split(' · ');
  s.append(mk('b', null, state));
  if (rest.length) s.append(` · ${rest.join(' · ')}`);
  return s;
}
function attribution(photoFromCommons = false) {
  const p = mk('p', 'ps-attr', PlaceSearch.attribution);
  if (photoFromCommons) p.append(' · Photo: Wikimedia Commons');
  return p;
}
SLOTS.onChange('place.actions', () => {
  if (!ps.cardExtra) return;
  if (!ps.cardExtra.at.isConnected) return void (ps.cardExtra = null);
  const nodes = ps.cardExtra.draw();
  ps.cardExtra.nodes.forEach((n) => n.remove());
  ps.cardExtra.at.after(...nodes);
  ps.cardExtra.nodes = nodes;
});

function shown(places: SearchResult[], openNow?: boolean) {
  const near = places.filter((r) => r.distance == null || r.distance <= 30000);
  const all = near.length >= 5 ? near : places;
  return openNow ? openFirst(all) : all;
}
export function showResults(list: PlaceList, fit = true): object {
  openPanel(list.field);
  const places = shown(list.places, list.openNow);
  ps.listState = { list: { ...list, places }, scroll: 0 };
  ps.pinEls = drawPlacePins(places, list.text, 'to', (r) => showPlace(r, true));
  renderList(false);
  if (fit && places.length && !places.slice(0, 5).some((r) => map.getBounds().contains(r.lngLat))) {
    requestAnimationFrame(() => fitCoords(places.slice(0, 8).map((r) => r.lngLat), 16));
  }
  return ps.listState;
}
export function updateResults(list: object | null, places: SearchResult[]) {
  if (!ps.listState || (list && list !== ps.listState)) return;
  const before = ps.listState.list.places, kept = shown(places, ps.listState.list.openNow);
  ps.listState.list.places = kept;
  if (ps.current && !kept.includes(ps.current)) {
    ps.current = kept.find((x) => x.title === ps.current!.title && x.lngLat[0] === ps.current!.lngLat[0] && x.lngLat[1] === ps.current!.lngLat[1]) || ps.current;
  }
  if (kept.length !== before.length || kept.some((r, i) => r !== before[i])) {
    ps.pinEls = drawPlacePins(kept, ps.listState.list.text, 'to', (r) => showPlace(r, true));
  }
  if (!ps.current) {
    const s = body.scrollTop;
    renderList(false, 'keep');
    body.scrollTop = s;
  } else setSelected(ps.current);
}

function setHead(card: boolean, showBack: boolean, ...titleNodes: HTMLElement[]) {
  sheetEl.classList.toggle('card', card);
  handleLabel();
  backBtn.hidden = !showBack;
  headRow.classList.toggle('bare', card && !showBack);
  headTitle.replaceChildren(...titleNodes);
  if (card) {
    headTitle.removeAttribute('role');
    headTitle.removeAttribute('aria-level');
  } else {
    headTitle.setAttribute('role', 'heading');
    headTitle.setAttribute('aria-level', '2');
  }
}

function renderList(restore: boolean, focus: 'head' | 'keep' = restore ? 'keep' : 'head') {
  if (!ps.listState) return;
  const onRow = [...body.querySelectorAll('.ps-row-btn')].indexOf(document.activeElement as Element), backFrom = ps.current;
  Object.assign(ps, { req: ps.req + 1, current: null, cardExtra: null });
  placeLayer.closed();
  placeView.directions = null;
  tripLabel();
  setSelected(null);
  const { list } = ps.listState;
  setHead(false, false, mk('b', null, list.title), mk('small', null, list.places.length === 1 ? '1 place' : `${list.places.length} places`));
  const ul = mk('ul', 'ps-list');
  ul.setAttribute('role', 'list');
  if (!list.places.length) ul.append(mk('li', 'ps-empty', list.openNow ? 'Nothing open found here right now.' : 'Nothing found here.'));
  list.places.forEach((r, i) => {
    const li = mk('li', 'ps-row'), btn = Object.assign(mk('button', 'ps-row-btn') as HTMLButtonElement, { type: 'button' });
    const open = openOf(r), text = mk('span', 'ps-row-text'), l2 = mk('span', 'ps-line'), l3 = mk('span', 'ps-line');
    text.append(mk('b', 'ps-name', r.title));
    const kind = r.category || r.subtitle.split(' · ')[0];
    if (kind) l2.append(kind);
    if (open) l3.append(openLine(open));
    const dist = r.distance != null ? fmtDist(r.distance) : '';
    if (dist) l3.append(`${open ? ' · ' : ''}${dist}`);
    if (r.address) l3.append(open || dist ? ' · ' : '', asWritten(r.address));
    text.append(l2);
    if (l3.childNodes.length) text.append(l3);
    btn.append(text, r.photo ? mkImg(r.photo, r.photoIsLogo ? 'ps-thumb logo' : 'ps-thumb') : iconEl(r, 'ps-thumb ps-thumb-icon'));
    btn.addEventListener('click', () => {
      ps.listState!.scroll = body.scrollTop;
      void showPlace(r, true);
    });
    btn.addEventListener('mouseenter', () => ps.pinEls[i]?.classList.add('hover'));
    btn.addEventListener('mouseleave', () => ps.pinEls[i]?.classList.remove('hover'));
    li.append(btn);
    ul.append(li);
  });
  body.replaceChildren(ul, attribution());
  body.scrollTop = restore ? ps.listState.scroll : 0;
  const rows = body.querySelectorAll<HTMLElement>('.ps-row-btn'), back = backFrom ? list.places.indexOf(backFrom) : -1;
  if (onRow >= 0 && rows.length) rows[Math.min(onRow, rows.length - 1)].focus({ preventScroll: true });
  else if (restore && back >= 0 && rows[back]) focusOn(rows[back], sheetEl);
  else if (focus === 'head' || onRow >= 0 || restore) focusOn(headTitle, sheetEl);
}

function setSelected(r: SearchResult | null) {
  ps.pinEls.forEach((p) => p.classList.remove('sel'));
  ps.cardMarker?.remove();
  ps.cardMarker = null;
  if (!r) return;
  const i = ps.listState ? ps.listState.list.places.indexOf(r) : -1;
  ps.pinEls[i]?.classList.add('sel');
  const open = openOf(r), card = mk('div', 'ev-card place-card ps-mapcard'), inner = mk('div', 'ev-inner');
  const b = Object.assign(mk('button', 'ev-body') as HTMLButtonElement, { type: 'button' });
  const photo = mkImg(r.photo, r.photoIsLogo ? 'logo' : '', () => b.classList.add('no-photo'));
  const caption = mk('span', 'ev-caption');
  caption.append(mk('strong', null, r.title));
  if (r.category) caption.append(mk('small', null, r.category));
  if (open) caption.append(mk('small', null, open.text.split(' · ')[0]));
  b.append(photo, iconEl(r, 'pc-icon'), caption);
  b.classList.toggle('no-photo', !r.photo);
  b.addEventListener('click', (e) => {
    e.stopPropagation();
    if (!wide() && ps.detent === 'peek') setDetent('mid');
  });
  inner.append(b);
  card.append(inner);
  ps.cardMarker = new maplibregl.Marker({ element: card, anchor: 'bottom', offset: [0, -16] }).setLngLat(r.lngLat).addTo(map);
}

function reveal(ll: LngLat) {
  const pad = mapPadding(), p = map.project(ll), c = map.getContainer();
  if (p.x > pad.left && p.x < c.clientWidth - pad.right && p.y > pad.top + 170 && p.y < c.clientHeight - pad.bottom) return;
  map.easeTo({ center: ll, zoom: Math.max(map.getZoom(), 15.5), padding: { ...pad, top: pad.top + 170 }, duration: 600 });
}

export async function showPlace(r: SearchResult, fromList = false) {
  openPanel(fromList ? undefined : r.title);
  if (!fromList) {
    ps.listState = null;
    placeLayer.closed();
    ps.pinEls = drawPlacePins([r], r.title, 'to', () => {});
  } else if (ps.listState) {
    placeLayer.open({ d: [ps.listState.list.places.indexOf(r), r.title, r.lngLat[0], r.lngLat[1]] });
  }
  ps.current = r;
  placeView.directions = { to: r.title, go: () => choose(r, 'to') };
  tripLabel();
  rememberPlace(r);
  const id = ++ps.req;
  setHead(true, fromList && !!ps.listState, mk('b', null, fromList && ps.listState ? ps.listState.list.title : ''));
  setSelected(r);
  reveal(r.lngLat);
  if (!wide() && ps.detent === 'peek') setDetent('mid');
  const loading = mk('p', 'ps-loading');
  loading.append('Loading ', asWritten(r.title), '…');
  body.replaceChildren(loading);
  body.scrollTop = 0;
  const ref: PlaceRef = {
    title: r.title, category: r.category || r.subtitle.split(' · ')[0] || '', address: r.address || '',
    lngLat: r.lngLat, id: r.id, info: r.info ? { ...r.info } : undefined, photo: r.photo, photoIsLogo: r.photoIsLogo,
  };
  const d = await PlaceSearch.details(ref).catch(() => null);
  if (id === ps.req) renderCard(r, d);
}

const hostOf = (u: string) => {
  try { return new URL(u).hostname.replace(/^www\./, ''); }
  catch { return u; }
};
const mkLink = (href: string, label: string, ext = false) =>
  Object.assign(mk('a', null, label) as HTMLAnchorElement, ext ? { href, target: '_blank', rel: 'noopener noreferrer' } : { href });

function renderCard(r: SearchResult, d: PlaceDetails | null) {
  const parts: HTMLElement[] = [], photos: PlacePhoto[] = d ? d.photos : r.photo ? [{ url: r.photo, logo: r.photoIsLogo }] : [];
  if (photos.length) {
    const strip = mk('div', 'ps-photos');
    strip.setAttribute('aria-hidden', 'true');
    for (const p of photos) {
      const fig = mk('figure', 'ps-photo');
      fig.append(mkImg(p.url, p.logo ? 'logo' : ''));
      strip.append(fig);
    }
    parts.push(strip);
  }
  const head = mk('div', 'ps-card-head'), title = mk('h2', 'ps-card-title', d?.title || r.title);
  head.append(title);
  const what = [d?.category || r.category || '', r.distance != null ? fmtDist(r.distance) : ''].filter(Boolean);
  if (what.length) head.append(mk('div', 'ps-line', what.join(' · ')));
  const open = d ? d.open : openOf(r);
  if (open) {
    const l = mk('div', 'ps-line');
    l.append(openLine(open));
    head.append(l);
  }
  if (d?.summary) head.append(mk('p', 'ps-summary', d.summary));
  parts.push(head);

  const actions = mk('div', 'ps-actions');
  const action = (label: string, icon: string, primary: boolean, fn: (() => void) | string) => {
    const a = mk(typeof fn === 'string' ? 'a' : 'button', primary ? 'ps-action primary' : 'ps-action');
    a.innerHTML = icon;
    a.append(mk('span', null, label));
    if (typeof fn === 'string') {
      Object.assign(a as HTMLAnchorElement, /^https?:/.test(fn) ? { href: fn, target: '_blank', rel: 'noopener noreferrer' } : { href: fn });
    } else {
      (a as HTMLButtonElement).type = 'button';
      a.addEventListener('click', fn);
    }
    actions.append(a);
  };
  const dest: SearchResult = { ...r, title: d?.title || r.title };
  action('Directions', ICON.go, true, () => choose(dest, 'to'));
  if (ps.current === r) {
    placeView.directions = { to: dest.title, go: () => choose(dest, 'to') };
    tripLabel();
  }
  action('Start here', ICON.start, false, () => choose(dest, 'from'));
  const save = cardSaveButton(dest);
  if (save) actions.append(save);
  const at = document.createTextNode('');
  const draw = () => SLOTS.render('place.actions', (fn) => fn({ title: dest.title, lngLat: dest.lngLat, where: 'card' }));
  ps.cardExtra = { at, nodes: draw(), draw };
  actions.append(at, ...ps.cardExtra.nodes);
  const tel = d?.phone ? 'tel:' + d.phone.replace(/[^\d+]/g, '') : '';
  if (tel) action('Call', ICON.phone, false, tel);
  if (d?.website) action('Website', ICON.web, false, d.website);
  parts.push(actions);

  const rows = mk('ul', 'ps-info');
  const row = (icon: string, content: Node | string) => {
    const li = mk('li'), s = mk('div');
    li.innerHTML = icon;
    s.append(content);
    li.append(s);
    rows.append(li);
  };
  const address = d?.address || r.address;
  if (address) row(ICON.pin, asWritten(address));
  if (d?.weekHours.length) {
    const det = mk('details', 'ps-hours') as HTMLDetailsElement, sum = mk('summary'), ul = mk('ul'), today = todayLine(d.weekHours);
    sum.append(open ? openLine(open) : 'Opening hours');
    d.weekHours.forEach((line, i) => ul.append(mk('li', i === today ? 'today' : null, line)));
    det.append(sum, ul);
    row(ICON.clock, det);
  } else if (d?.hoursText) row(ICON.clock, d.hoursText);
  if (d?.phone) row(ICON.phone, mkLink(tel, d.phone));
  if (d?.website) row(ICON.web, mkLink(d.website, hostOf(d.website), true));
  if (d?.wheelchair) row(ICON.wheel, d.wheelchair);
  if (rows.children.length) parts.push(rows);
  parts.push(attribution(photos.some((p) => p.url.includes('wikimedia'))));
  body.replaceChildren(...parts);
  const pin = document.activeElement instanceof HTMLElement ? document.activeElement.closest('.place-pin') : null;
  focusOn(title, [sheetEl, pin]);
}
